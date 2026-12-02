// Site format detection and lightweight JS/GLSL wrappers (zero regex).
#include "community/sites/site_adapter.h"

#include <algorithm>
#include <cctype>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <string_view>
#include <system_error>
#include <vector>

#include "base/file_read.h"
#include "community/sites/adapter_shadertoy.h"
#include "community/subtitles/subtitles.h"
#include "third_party/js/twigl/noise.h"

namespace motolii {

namespace {

bool is_ident_start(char c) {
  return std::isalpha((unsigned char)c) || c == '_';
}
bool is_ident_char(char c) {
  return std::isalnum((unsigned char)c) || c == '_';
}
size_t skip_ws(std::string_view s, size_t i) {
  while (i < s.size() && std::isspace((unsigned char)s[i])) ++i;
  return i;
}
size_t skip_hws(std::string_view s, size_t i) {
  while (i < s.size() && (s[i] == ' ' || s[i] == '\t')) ++i;
  return i;
}

std::string adapter_quoted(const std::string& t) {
  std::string out = "\"";
  for (const char c : t)
    out += c == '"'    ? "\\\""
           : c == '\\' ? "\\\\"
           : c == '\n' ? "\\n"
           : c == '\r' ? ""
                       : std::string(1, c);
  return out + "\"";
}

// Reads a JS single/double/backtick quoted string literal starting at `p`.
bool read_quoted(std::string_view s, size_t& p, std::string& out,
                 bool allowBacktick = false) {
  if (p >= s.size()) return false;
  const char q = s[p];
  if (q != '\'' && q != '"' && !(allowBacktick && q == '`')) return false;
  const size_t start = p + 1;
  const size_t end = s.find(q, start);
  if (end == std::string_view::npos) return false;
  out = std::string(s.substr(start, end - start));
  p = end + 1;
  return true;
}

// Rewrites `a as b` inside `{ ... }` into `a:b` (or `b: a` when `swap` is true).
std::string rewrite_as_pairs(std::string_view list, bool swap) {
  std::string out;
  for (size_t i = 0; i < list.size();) {
    if (is_ident_start(list[i])) {
      const size_t aStart = i;
      while (i < list.size() && is_ident_char(list[i])) ++i;
      const std::string_view a = list.substr(aStart, i - aStart);
      size_t p = skip_ws(list, i);
      if (list.substr(p, 2) == "as" && p + 2 < list.size() &&
          std::isspace((unsigned char)list[p + 2])) {
        p = skip_ws(list, p + 2);
        const size_t bStart = p;
        while (p < list.size() && is_ident_char(list[p])) ++p;
        if (p > bStart) {
          const std::string_view b = list.substr(bStart, p - bStart);
          if (swap) {
            out.append(b.data(), b.size());
            out += ": ";
            out.append(a.data(), a.size());
          } else {
            out.append(a.data(), a.size());
            out += ":";
            out.append(b.data(), b.size());
          }
          i = p;
          continue;
        }
      }
      out.append(a.data(), a.size());
    } else {
      out.push_back(list[i++]);
    }
  }
  return out;
}

// Rewrites ES `import` statements of a three.js program to `var` bindings from
// `globalThis.THREE` or `__any_names` without regex.
std::string adapter_three_imports(const std::string& src) {
  std::string out;
  out.reserve(src.size() + 64);
  for (size_t i = 0; i < src.size();) {
    if (src.compare(i, 6, "import") == 0 &&
        (i == 0 || !is_ident_char(src[i - 1])) &&
        (i + 6 < src.size() &&
         (std::isspace((unsigned char)src[i + 6]) || src[i + 6] == '{'))) {
      size_t p = skip_ws(src, i + 6);
      auto finish_from = [&](std::string& mod) -> bool {
        p = skip_ws(src, p);
        if (src.compare(p, 4, "from") != 0 ||
            (p + 4 < src.size() && is_ident_char(src[p + 4])))
          return false;
        p = skip_ws(src, p + 4);
        if (!read_quoted(src, p, mod)) return false;
        size_t q = skip_ws(src, p);
        if (q < src.size() && src[q] == ';') p = q + 1;
        return true;
      };
      if (p < src.size() && src[p] == '*') {
        p = skip_ws(src, p + 1);
        if (src.compare(p, 2, "as") == 0 &&
            (p + 2 < src.size() && std::isspace((unsigned char)src[p + 2]))) {
          p = skip_ws(src, p + 2);
          const size_t nStart = p;
          while (p < src.size() && is_ident_char(src[p])) ++p;
          const std::string name = src.substr(nStart, p - nStart);
          std::string mod;
          if (!name.empty() && finish_from(mod)) {
            out += mod == "three" ? ("var " + name + "=globalThis.THREE;")
                                  : ("var " + name + "=__any_names." + name + ";");
            i = p;
            continue;
          }
        }
      } else if (p < src.size() && src[p] == '{') {
        const size_t close = src.find('}', p + 1);
        if (close != std::string::npos) {
          const std::string_view list(src.data() + p + 1, close - p - 1);
          p = close + 1;
          std::string mod;
          if (finish_from(mod)) {
            out += "var {" + rewrite_as_pairs(list, false) + "}=" +
                   (mod == "three" ? "THREE;" : "__any_names;");
            i = p;
            continue;
          }
        }
      } else if (p < src.size() && is_ident_start(src[p])) {
        const size_t nStart = p;
        while (p < src.size() && is_ident_char(src[p])) ++p;
        const std::string name = src.substr(nStart, p - nStart);
        std::string mod;
        if (finish_from(mod)) {
          out += mod == "three" ? ("var " + name + "=globalThis.THREE;")
                                : ("var " + name + "=__any_names." + name + ";");
          i = p;
          continue;
        }
      }
    }
    out.push_back(src[i++]);
  }
  return out;
}

bool has_word(std::string_view s, const std::set<std::string_view>& words) {
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      if (words.count(s.substr(start, i - start))) return true;
    } else {
      ++i;
    }
  }
  return false;
}

bool has_call_of(std::string_view s, const std::set<std::string_view>& fns) {
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      if (fns.count(s.substr(start, i - start))) {
        const size_t p = skip_ws(s, i);
        if (p < s.size() && s[p] == '(') return true;
      }
    } else {
      ++i;
    }
  }
  return false;
}

bool has_void_main(std::string_view s) {
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      if (s.substr(start, i - start) == "void") {
        size_t p = skip_ws(s, i);
        if (s.substr(p, 4) == "main" &&
            (p + 4 == s.size() || !is_ident_char(s[p + 4]))) {
          p = skip_ws(s, p + 4);
          if (p < s.size() && s[p] == '(') return true;
        }
      }
    } else {
      ++i;
    }
  }
  return false;
}

// Replaces `void main([void])` with `replacement`. Returns true if any replaced.
bool replace_void_main_sig(std::string& s, const std::string& replacement) {
  bool found = false;
  std::string out;
  out.reserve(s.size() + 16);
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      if (std::string_view(s.data() + start, i - start) == "void") {
        size_t p = skip_ws(s, i);
        if (std::string_view(s).substr(p, 4) == "main" &&
            (p + 4 == s.size() || !is_ident_char(s[p + 4]))) {
          p = skip_ws(s, p + 4);
          if (p < s.size() && s[p] == '(') {
            size_t q = skip_ws(s, p + 1);
            if (std::string_view(s).substr(q, 4) == "void" &&
                (q + 4 == s.size() || !is_ident_char(s[q + 4])))
              q = skip_ws(s, q + 4);
            if (q < s.size() && s[q] == ')') {
              out += replacement;
              i = q + 1;
              found = true;
              continue;
            }
          }
        }
      }
      out.append(s.data() + start, i - start);
    } else {
      out.push_back(s[i++]);
    }
  }
  if (found) s = std::move(out);
  return found;
}

// Rewrites calls matching `fn(arg, ...)` where `fn` is in `fns` and `arg`
// satisfies `argMatches` to `replacement` (which ends with `(` or `,`).
bool rewrite_texture_first_arg(
    std::string& s, const std::set<std::string_view>& fns,
    const std::function<bool(std::string_view)>& argMatches,
    const std::string& replacement) {
  bool hit = false;
  std::string out;
  out.reserve(s.size() + 32);
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      const std::string_view fn(s.data() + start, i - start);
      if (fns.count(fn)) {
        size_t p = skip_ws(s, i);
        if (p < s.size() && s[p] == '(') {
          size_t a = skip_ws(s, p + 1), aEnd = a;
          while (aEnd < s.size() && is_ident_char(s[aEnd])) ++aEnd;
          size_t comma = skip_ws(s, aEnd);
          if (aEnd > a && argMatches(std::string_view(s.data() + a, aEnd - a)) &&
              comma < s.size() && s[comma] == ',') {
            out += replacement;
            i = comma + 1;
            hit = true;
            continue;
          }
        }
      }
      out.append(fn.data(), fn.size());
    } else {
      out.push_back(s[i++]);
    }
  }
  if (hit) s = std::move(out);
  return hit;
}

// Explicitly zero-initializes uninitialized scalar/vector declarations inside
// GLSL `for(...)` init clauses (e.g. `for(float j; j++<9.;)`), matching WebGL
// ANGLE semantics so glslang -> SPIR-V -> Tint resets inner loop counters on
// every outer iteration.
void zero_init_for_decls(std::string& s) {
  static const std::set<std::string_view> kGlslTypes = {
      "float", "int",   "uint",  "bool",  "vec2",  "vec3",  "vec4", "ivec2",
      "ivec3", "ivec4", "uvec2", "uvec3", "uvec4", "bvec2", "bvec3", "bvec4"};
  bool changed = false;
  std::string out;
  out.reserve(s.size() + 64);
  for (size_t i = 0; i < s.size();) {
    if (i + 1 < s.size() && s[i] == '/' && s[i + 1] == '/') {
      const size_t start = i;
      while (i < s.size() && s[i] != '\n') ++i;
      out.append(s.data() + start, i - start);
      continue;
    }
    if (i + 1 < s.size() && s[i] == '/' && s[i + 1] == '*') {
      const size_t start = i;
      i += 2;
      while (i + 1 < s.size() && !(s[i] == '*' && s[i + 1] == '/')) ++i;
      if (i + 1 < s.size()) i += 2;
      out.append(s.data() + start, i - start);
      continue;
    }
    if (is_ident_start(s[i])) {
      const size_t kwStart = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      const std::string_view kw(s.data() + kwStart, i - kwStart);
      if (kw == "for") {
        size_t p = skip_ws(s, i);
        if (p < s.size() && s[p] == '(') {
          size_t tStart = skip_ws(s, p + 1), tEnd = tStart;
          while (tEnd < s.size() && is_ident_char(s[tEnd])) ++tEnd;
          const std::string_view ty(s.data() + tStart, tEnd - tStart);
          if (tEnd > tStart && kGlslTypes.count(ty) && tEnd < s.size() &&
              std::isspace((unsigned char)s[tEnd])) {
            out.append(s.data() + kwStart, tEnd - kwStart);
            size_t cur = tEnd;
            while (cur < s.size()) {
              const size_t wsEnd = skip_ws(s, cur);
              out.append(s.data() + cur, wsEnd - cur);
              cur = wsEnd;
              if (cur >= s.size() || !is_ident_start(s[cur])) break;
              const size_t nStart = cur;
              while (cur < s.size() && is_ident_char(s[cur])) ++cur;
              out.append(s.data() + nStart, cur - nStart);
              const size_t afterName = skip_ws(s, cur);
              out.append(s.data() + cur, afterName - cur);
              cur = afterName;
              if (cur >= s.size()) break;
              if (s[cur] == ',' || s[cur] == ';') {
                out += "=";
                out.append(ty.data(), ty.size());
                out += "(0)";
                changed = true;
                const char sep = s[cur++];
                out.push_back(sep);
                if (sep == ';') break;
              } else if (s[cur] == '=' || s[cur] == '[') {
                int paren = 0, bracket = 0;
                while (cur < s.size()) {
                  if (cur + 1 < s.size() && s[cur] == '/' && s[cur + 1] == '/') {
                    while (cur < s.size() && s[cur] != '\n')
                      out.push_back(s[cur++]);
                    continue;
                  }
                  if (cur + 1 < s.size() && s[cur] == '/' && s[cur + 1] == '*') {
                    out.push_back(s[cur++]);
                    out.push_back(s[cur++]);
                    while (cur + 1 < s.size() &&
                           !(s[cur] == '*' && s[cur + 1] == '/'))
                      out.push_back(s[cur++]);
                    if (cur + 1 < s.size()) {
                      out.push_back(s[cur++]);
                      out.push_back(s[cur++]);
                    }
                    continue;
                  }
                  const char c = s[cur];
                  if (c == '(')
                    ++paren;
                  else if (c == ')' && paren > 0)
                    --paren;
                  else if (c == '[')
                    ++bracket;
                  else if (c == ']' && bracket > 0)
                    --bracket;
                  else if (paren == 0 && bracket == 0 &&
                           (c == ',' || c == ';')) {
                    out.push_back(s[cur++]);
                    if (c == ';') goto done_for_init;
                    break;
                  } else if (paren == 0 && bracket == 0 && c == ')') {
                    goto done_for_init;
                  }
                  out.push_back(s[cur++]);
                }
              } else {
                break;
              }
            }
          done_for_init:
            i = cur;
            continue;
          }
        }
      }
      out.append(kw.data(), kw.size());
    } else {
      out.push_back(s[i++]);
    }
  }
  if (changed) s = std::move(out);
}

std::string adapter_called(const std::string& name, std::string body,
                           const std::set<std::string_view>& pastNames,
                           const std::string& before, const std::string& start,
                           const std::string& done) {
  const bool persistent = rewrite_texture_first_arg(
      body, {"texture", "texture2D"},
      [&](std::string_view a) { return pastNames.count(a) > 0; },
      "texture(isf_img_adapter_last,");
  if (!replace_void_main_sig(body, "void adapter_main()"))
    body = "void adapter_main(){\n" + body + "\n}";
  return "/*{\"ISFVSN\":\"2\",\"DESCRIPTION\":\"" + name +
         "\",\"CATEGORIES\":[\"Shadertoy\"],\"INPUTS\":[]" +
         (persistent ? ",\"PASSES\":[{\"TARGET\":\"adapter_last\","
                       "\"PERSISTENT\":true},{}]"
                     : "") +
         "}*/\n" + before + body + "\nvoid main(){" +
         (persistent ? "if(PASSINDEX==1){gl_FragColor=IMG_NORM_PIXEL(adapter_"
                       "last,gl_FragCoord.xy/RENDERSIZE);return;}"
                     : "") +
         start + "adapter_main();" + done + "}\n";
}

// Strips `#version` / `#extension` lines and matching top-level declarations
// (`precision`, `uniform`, `varying`, `out`, `layout(...) out`).
std::string strip_glsl_lines(
    const std::string& src, bool stripVersion, bool stripExtension,
    bool stripPrecision,
    const std::function<bool(std::string_view, std::string_view,
                             std::string_view)>& dropDecl) {
  // First strip #version / #extension lines.
  std::string step1;
  step1.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    const size_t end = src.find('\n', i);
    const size_t next = end == std::string::npos ? src.size() : end + 1;
    const std::string_view line(src.data() + i, next - i);
    const size_t p = skip_hws(line, 0);
    bool drop = false;
    if (p < line.size() && line[p] == '#') {
      if (stripVersion && line.substr(p + 1, 7) == "version") drop = true;
      if (stripExtension && line.substr(p + 1, 9) == "extension") drop = true;
    }
    if (!drop)
      step1.append(line.data(), line.size());
    else if (end != std::string::npos)
      step1.push_back('\n');
    i = next;
  }

  // Next strip matching declarations (`[layout(...)] kw type name ;`).
  std::string out;
  out.reserve(step1.size());
  for (size_t i = 0; i < step1.size();) {
    if (is_ident_start(step1[i])) {
      const size_t start = i;
      size_t p = i;
      while (p < step1.size() && is_ident_char(step1[p])) ++p;
      std::string_view kw(step1.data() + start, p - start);
      if (kw == "layout") {
        size_t q = skip_ws(step1, p);
        if (q < step1.size() && step1[q] == '(') {
          const size_t rp = step1.find(')', q + 1);
          if (rp != std::string::npos) {
            size_t kStart = skip_ws(step1, rp + 1), kEnd = kStart;
            while (kEnd < step1.size() && is_ident_char(step1[kEnd])) ++kEnd;
            const std::string_view k2(step1.data() + kStart, kEnd - kStart);
            if (k2 == "out") {
              size_t tStart = skip_ws(step1, kEnd), tEnd = tStart;
              while (tEnd < step1.size() && is_ident_char(step1[tEnd])) ++tEnd;
              size_t nStart = skip_ws(step1, tEnd), nEnd = nStart;
              while (nEnd < step1.size() && is_ident_char(step1[nEnd])) ++nEnd;
              size_t semi = skip_ws(step1, nEnd);
              if (semi < step1.size() && step1[semi] == ';' &&
                  dropDecl("layout_out",
                           std::string_view(step1.data() + tStart, tEnd - tStart),
                           std::string_view(step1.data() + nStart,
                                            nEnd - nStart))) {
                i = semi + 1;
                continue;
              }
            }
          }
        }
      }
      if (stripPrecision && kw == "precision") {
        size_t tStart = skip_ws(step1, p), tEnd = tStart;
        while (tEnd < step1.size() && is_ident_char(step1[tEnd])) ++tEnd;
        size_t nStart = skip_ws(step1, tEnd), nEnd = nStart;
        while (nEnd < step1.size() && is_ident_char(step1[nEnd])) ++nEnd;
        size_t semi = skip_ws(step1, nEnd);
        if (tEnd > tStart && nEnd > nStart && semi < step1.size() &&
            step1[semi] == ';') {
          i = semi + 1;
          continue;
        }
      }
      if (kw == "uniform" || kw == "varying" || kw == "out") {
        size_t tStart = skip_ws(step1, p), tEnd = tStart;
        while (tEnd < step1.size() && is_ident_char(step1[tEnd])) ++tEnd;
        size_t nStart = skip_ws(step1, tEnd), nEnd = nStart;
        while (nEnd < step1.size() && is_ident_char(step1[nEnd])) ++nEnd;
        size_t semi = skip_ws(step1, nEnd);
        if (tStart > p && tEnd > tStart && nStart > tEnd && nEnd > nStart &&
            semi < step1.size() && step1[semi] == ';' &&
            dropDecl(kw,
                     std::string_view(step1.data() + tStart, tEnd - tStart),
                     std::string_view(step1.data() + nStart, nEnd - nStart))) {
          i = semi + 1;
          continue;
        }
      }
      out.append(kw.data(), kw.size());
      i = p;
    } else {
      out.push_back(step1[i++]);
    }
  }
  return out;
}

bool is_bundled_library_name(std::string_view base) {
  static const std::set<std::string_view> kOurs = {
      "p5.js",           "p5.min.js",       "p5.sound.js",     "p5.sound.min.js",
      "p5.dom.js",       "p5.dom.min.js",   "three.js",        "three.min.js",
      "three.module.js", "three.module.min.js", "three.core.js", "three.core.min.js"};
  return kOurs.count(base) > 0;
}

bool has_uniform_matching(
    std::string_view s,
    const std::function<bool(std::string_view, std::string_view)>& pred) {
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      if (s.substr(start, i - start) == "uniform") {
        size_t tStart = skip_ws(s, i), tEnd = tStart;
        while (tEnd < s.size() && is_ident_char(s[tEnd])) ++tEnd;
        size_t nStart = skip_ws(s, tEnd), nEnd = nStart;
        while (nEnd < s.size() && is_ident_char(s[nEnd])) ++nEnd;
        if (tStart > i && tEnd > tStart && nStart > tEnd && nEnd > nStart &&
            pred(s.substr(tStart, tEnd - tStart),
                 s.substr(nStart, nEnd - nStart)))
          return true;
      }
    } else {
      ++i;
    }
  }
  return false;
}

bool has_dweet_member(std::string_view s) {
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      const std::string_view tok = s.substr(start, i - start);
      if ((tok == "x" || tok == "c") && i + 1 < s.size() && s[i] == '.' &&
          is_ident_char(s[i + 1]))
        return true;
      if (tok == "with") {
        size_t p = skip_ws(s, i);
        if (p < s.size() && s[p] == '(') {
          p = skip_ws(s, p + 1);
          if (p < s.size() && s[p] == 'x') {
            p = skip_ws(s, p + 1);
            if (p < s.size() && s[p] == ')') return true;
          }
        }
      }
    } else {
      ++i;
    }
  }
  return false;
}

bool has_paper_markers(std::string_view s) {
  static const std::set<std::string_view> kPaperClasses = {
      "Path", "Point", "Group", "Raster", "PointText", "Layer", "Size"};
  for (size_t i = 0; i < s.size();) {
    if (is_ident_start(s[i])) {
      const size_t start = i;
      while (i < s.size() && is_ident_char(s[i])) ++i;
      const std::string_view tok = s.substr(start, i - start);
      if (tok == "new") {
        size_t p = skip_ws(s, i), pEnd = p;
        while (pEnd < s.size() && is_ident_char(s[pEnd])) ++pEnd;
        if (p > i && kPaperClasses.count(s.substr(p, pEnd - p))) return true;
      } else if (tok == "function") {
        size_t p = skip_ws(s, i), pEnd = p;
        while (pEnd < s.size() && is_ident_char(s[pEnd])) ++pEnd;
        if (p > i && s.substr(p, pEnd - p) == "onFrame") return true;
      } else if ((tok == "view" || tok == "project") && i < s.size() &&
                 s[i] == '.') {
        return true;
      }
    } else {
      ++i;
    }
  }
  return false;
}

}  // namespace

std::string adapter_name(const std::string& form) {
  static const std::map<std::string, std::string> names = {
      {"", "p5.js"},
      {"shadertoy", "Shadertoy"},
      {"sandbox", "GLSL Sandbox"},
      {"three", "three.js"},
      {"hydra", "Hydra"},
      {"dweet", "Dwitter"},
      {"after_effects", "After Effects"},
      {"webgpu", "WebGPU"},
      {"tsl", "TSL"},
      {"tixy", "tixy"},
      {"turtle", "Turtletoy"},
      {"two", "Two.js"},
      {"paper", "Paper.js"},
      {"canvas", "Canvas"},
      {"twigl", "twigl"},
      {"bonzomatic", "Bonzomatic"},
      {"subtitles", "Subtitles"},
      {"css", "CSS"},
      {"svg", "SVG"}};
  const auto at = names.find(form);
  return at == names.end() ? form : at->second;
}

std::string adapter_form(const std::string& t) {
  if (!subtitles_format(t).empty()) return "subtitles";
  const size_t first = t.find_first_not_of(" \t\r\n\xEF\xBB\xBF");
  if (first != std::string::npos &&
      (t.compare(first, 4, "<svg") == 0 || t.compare(first, 5, "<?xml") == 0) &&
      adapter_has(t, "</svg>"))
    return "svg";
  if (adapter_has(t, "@keyframes") && !adapter_has(t, "function") &&
      !adapter_has(t, "=>"))
    return "css";
  if (adapter_has(t, "\"ISFVSN\"") || adapter_has(t, "\"INPUTS\"") ||
      adapter_has(t, "\"CATEGORIES\"") || adapter_has(t, "function each"))
    return "";
  const bool isAe =
      has_call_of(t, {"wiggle", "loopOut", "loopIn", "valueAtTime",
                      "seedRandom", "posterizeTime"}) ||
      has_word(t, {"thisComp", "thisLayer"}) || adapter_has(t, "--property:");
  if (isAe && !adapter_has(t, "AE.compile") &&
      !adapter_has(t, "function relate") && !adapter_has(t, "function force") &&
      !adapter_has(t, "function draw") && !adapter_has(t, "function setup"))
    return "after_effects";
  if (adapter_has(t, "three/webgpu") || adapter_has(t, "WebGPURenderer") ||
      adapter_has(t, "navigator.gpu") ||
      adapter_has(t, "createRenderPipeline") ||
      adapter_has(t, "createComputePipeline") ||
      adapter_has(t, "createShaderModule"))
    return "webgpu";
  if (adapter_has(t, "three/tsl") || adapter_has(t, "NodeMaterial") ||
      adapter_has(t, "colorNode") || adapter_has(t, "positionNode"))
    return "tsl";
  if (adapter_has(t, "void mainImage") &&
      !adapter_has(t, "function draw") && !adapter_has(t, "function setup") &&
      !adapter_has(t, "createCanvas"))
    return "shadertoy";
  if (adapter_has(t, "gl_FragColor") && adapter_has(t, "void main") &&
      has_uniform_matching(t, [](std::string_view, std::string_view n) {
        return n == "time" || n == "u_time" || n == "resolution" ||
               n == "u_resolution";
      }))
    return "sandbox";
  if (adapter_has(t, ".out(") &&
      has_call_of(t, {"osc", "noise", "voronoi", "shape", "gradient", "solid",
                      "src"}))
    return "hydra";
  // Strip comments and string literals before token heuristics like `THREE.`
  // so p5.js sketches displaying text such as "THREE.JS" aren't misclassified.
  auto strip_strings_and_comments = [](std::string_view src) {
    std::string out;
    out.reserve(src.size());
    for (size_t i = 0; i < src.size();) {
      if (i + 1 < src.size() && src[i] == '/' && src[i + 1] == '/') {
        while (i < src.size() && src[i] != '\n') ++i;
        out.push_back(' ');
      } else if (i + 1 < src.size() && src[i] == '/' && src[i + 1] == '*') {
        i += 2;
        while (i + 1 < src.size() && !(src[i] == '*' && src[i + 1] == '/')) ++i;
        if (i + 1 < src.size()) i += 2;
        out.push_back(' ');
      } else if (src[i] == '\'' || src[i] == '"' || src[i] == '`') {
        const char q = src[i++];
        while (i < src.size() && src[i] != q) {
          if (src[i] == '\\' && i + 1 < src.size()) ++i;
          ++i;
        }
        if (i < src.size()) ++i;
        out.push_back(' ');
      } else {
        out.push_back(src[i++]);
      }
    }
    return out;
  };
  const std::string codeOnly = strip_strings_and_comments(t);
  if (adapter_has(codeOnly, "THREE.") || adapter_has(t, "from 'three'") ||
      adapter_has(t, "from \"three\""))
    return "three";
  if (adapter_has(t, "new Two(")) return "two";
  if (adapter_has(t, "new Turtle(") || adapter_has(t, "extends Turtle") ||
      adapter_has(t, "Canvas.setpenopacity("))
    return "turtle";
  if (adapter_has(t, "function draw") || adapter_has(t, "function setup") ||
      adapter_has(t, "createCanvas"))
    return "";
  if (adapter_has(t, "fGlobalTime") || adapter_has(t, "v2Resolution"))
    return "bonzomatic";
  const bool isTwigl =
      has_word(t, {"FC"}) ||
      has_uniform_matching(t, [](std::string_view ty, std::string_view n) {
        return ty == "vec2" && n == "r";
      });
  if (adapter_has(t, "vec") && !adapter_has(t, "=>") &&
      !adapter_has(t, "function") &&
      (isTwigl || adapter_has(t, "gl_FragCoord") ||
       adapter_has(t, "gl_FragColor")))
    return "twigl";
  if (has_paper_markers(t)) return "paper";
  if (adapter_has(t, "getContext")) return "canvas";
  if (t.size() <= 900 &&
      (adapter_has(t, "unescape(escape`") || has_dweet_member(t)))
    return "dweet";
  const size_t firstNonWs = t.find_first_not_of(" \t\r\n");
  if (t.size() <= 120 && t.find('\n') == t.rfind('\n') &&
      (firstNonWs == std::string::npos || t[firstNonWs] != '{') &&
      !adapter_has(t, ";") && !adapter_has(t, "function") &&
      has_word(t, {"t", "i", "x", "y"}))
    return "tixy";
  return "";
}

std::string adapter_library(const std::string& form) {
  return form == "two"      ? "two/two.min.js"
         : form == "paper"  ? "paper/paper-full.min.js"
         : form == "turtle" ? "turtletoy/turtletoy.umd.cjs"
         : form == "three"  ? "three/three.core.js"
                            : "";
}

std::string adapter_page(
    const std::string& t, const std::filesystem::path& beside,
    const std::function<std::string(const std::string&)>& fetched) {
  std::string out, needs;
  for (size_t at = t.find("<script"); at != std::string::npos;
       at = t.find("<script", at)) {
    const size_t head = t.find('>', at),
                 end = head == std::string::npos ? head
                                                 : t.find("</script>", head);
    if (end == std::string::npos) break;
    const std::string tag = t.substr(at, head - at);
    std::string src;
    bool told = false;
    for (size_t i = 0; i < tag.size();) {
      if (is_ident_start(tag[i])) {
        const size_t start = i;
        while (i < tag.size() && is_ident_char(tag[i])) ++i;
        if (std::string_view(tag.data() + start, i - start) == "src") {
          size_t p = skip_ws(tag, i);
          if (p < tag.size() && tag[p] == '=') {
            p = skip_ws(tag, p + 1);
            if (read_quoted(tag, p, src)) {
              told = true;
              break;
            }
          }
        }
      } else {
        ++i;
      }
    }
    const std::string base =
        std::filesystem::path(src.substr(0, src.find('?')))
            .filename()
            .generic_string();
    if (std::error_code wrong; told && adapter_has(src, "://")) {
      if (const std::string got = fetched && !adapter_has(tag, "module") &&
                                          !is_bundled_library_name(base)
                                      ? fetched(src)
                                      : "";
          !got.empty())
        needs += "//! needs " + got + "\n";
    } else if (told && !beside.empty() && !is_bundled_library_name(base)) {
      const std::filesystem::path rel(src);
      bool escapes = rel.is_absolute();
      for (const auto& part : rel.lexically_normal())
        if (part == "..") escapes = true;
      if (!escapes && std::filesystem::is_regular_file(beside / rel, wrong))
        out += read_text(beside / rel) + "\n";
    } else if (!told &&
               (!adapter_has(tag, "type=") || adapter_has(tag, "module") ||
                adapter_has(tag, "javascript")))
      out += t.substr(head + 1, end - head - 1) + "\n";
    at = end;
  }
  return out.empty() ? t : needs + out;
}

std::vector<std::string> adapter_needs(const std::string& text) {
  std::vector<std::string> out;
  for (size_t at = 0; text.compare(at, 10, "//! needs ") == 0;) {
    const size_t end = text.find('\n', at);
    if (end == std::string::npos) break;
    std::string item = text.substr(at + 10, end - at - 10);
    while (!item.empty() && (item.back() == '\r' || item.back() == ' '))
      item.pop_back();
    if (!item.empty()) out.push_back(std::move(item));
    at = end + 1;
  }
  return out;
}

std::string adapter_shader_files(const std::string& text,
                                 const std::filesystem::path& beside) {
  const auto file = [&](const std::string& name) -> std::string {
    const std::filesystem::path rel(name);
    if (rel.is_absolute()) return "";
    for (const auto& part : rel.lexically_normal())
      if (part == "..") return "";
    return read_text(beside / rel);
  };
  std::string out;
  out.reserve(text.size());
  for (size_t i = 0; i < text.size();) {
    if (is_ident_start(text[i])) {
      const size_t start = i;
      while (i < text.size() && is_ident_char(text[i])) ++i;
      if (std::string_view(text.data() + start, i - start) == "loadShader") {
        size_t p = skip_ws(text, i);
        if (p < text.size() && text[p] == '(') {
          p = skip_ws(text, p + 1);
          std::string vPath, fPath;
          if (read_quoted(text, p, vPath, true)) {
            p = skip_ws(text, p);
            if (p < text.size() && text[p] == ',') {
              p = skip_ws(text, p + 1);
              if (read_quoted(text, p, fPath, true)) {
                const size_t rp = text.find(')', p);
                if (rp != std::string::npos) {
                  const std::string vert = file(vPath), frag = file(fPath);
                  if (!vert.empty() && !frag.empty()) {
                    out += "createShader(" + adapter_quoted(vert) + "," +
                           adapter_quoted(frag) + ")";
                    i = rp + 1;
                    continue;
                  }
                }
              }
            }
          }
        }
      }
      out.append(text.data() + start, i - start);
    } else {
      out.push_back(text[i++]);
    }
  }
  return out;
}

void adapter_files(const std::string& text, const std::filesystem::path& beside,
                   const std::filesystem::path& saved) {
  static const std::set<std::string_view> kLoadFns = {
      "loadImage", "loadTable", "loadJSON", "loadStrings",
      "loadXML",   "loadBytes", "fetch"};
  static const std::set<std::string_view> kD3Fns = {"csv", "tsv", "json",
                                                    "text"};
  std::error_code wrong;
  for (size_t i = 0; i < text.size();) {
    if (is_ident_start(text[i])) {
      const size_t start = i;
      while (i < text.size() && is_ident_char(text[i])) ++i;
      const std::string_view tok(text.data() + start, i - start);
      bool matched = kLoadFns.count(tok) > 0;
      size_t p = i;
      if (!matched && tok == "d3" && p < text.size() && text[p] == '.') {
        ++p;
        const size_t mStart = p;
        while (p < text.size() && is_ident_char(text[p])) ++p;
        matched = kD3Fns.count(std::string_view(text.data() + mStart, p - mStart)) > 0;
      }
      if (matched) {
        p = skip_ws(text, p);
        if (p < text.size() && text[p] == '(') {
          p = skip_ws(text, p + 1);
          std::string rel;
          if (read_quoted(text, p, rel, true)) {
            const std::filesystem::path relPath(rel);
            bool escapes = relPath.is_absolute();
            for (const auto& part : relPath.lexically_normal())
              if (part == "..") escapes = true;
            const std::filesystem::path from = escapes ? std::filesystem::path{} : (beside / relPath),
                                        to = saved.parent_path() / saved.stem();
            if (!from.empty() && std::filesystem::is_regular_file(from, wrong)) {
              std::filesystem::create_directories(to, wrong);
              std::filesystem::copy_file(
                  from, to / from.filename(),
                  std::filesystem::copy_options::overwrite_existing, wrong);
            }
            i = p;
            continue;
          }
        }
      }
    } else {
      ++i;
    }
  }
}

std::string adapter_library_text(const std::string& form, std::string text) {
  if (form != "three") return text;
  const size_t at = text.rfind("export {");
  if (at == std::string::npos) return text;
  const size_t close = text.rfind('}');
  if (close == std::string::npos || close <= at + 8) return text;
  const std::string_view names(text.data() + at + 8, close - at - 8);
  return text.substr(0, at) + "globalThis.THREE = {" +
         rewrite_as_pairs(names, true) + "};\n";
}

std::string adapter_js(const std::string& src, const std::string& form) {
  const std::string body = "function __adapter_body(){" + src +
                           "\n;return typeof walk=='function'?walk:null}\n";
  if (form == "subtitles")
    return "function setup(){const "
           "w=__subtitles_size[0],h=__subtitles_size[1];createCanvas(w,h);"
           "pixelDensity(Math.max(1,1920/Math.max(w,h)));__paints=f=>{__"
           "canvas.take();const "
           "o=__subtitles_frame(f*1000/60,pixelDensity());if(o)drawingContext."
           "putImageData({width:o.w,height:o.h,data:new "
           "Uint8ClampedArray(o.data)},o.x,o.y);const "
           "p=__canvas.take()[1],a=new "
           "Float64Array(p.length+1);a[0]=1;a.set(p,1);return a}}function "
           "draw(){}\n";
  if (form == "after_effects") {
    std::string text = "\"";
    for (const char c : src) {
      if (c == '\\' || c == '"') text += '\\';
      if (c == '\n')
        text += "\\n";
      else if (c != '\r')
        text += c;
    }
    text += '"';
    std::string property;
    for (size_t p = 0; (p = src.find("--property:", p)) != std::string::npos;
         p += 11) {
      size_t q = skip_hws(src, p + 11), qEnd = q;
      while (qEnd < src.size() && is_ident_char(src[qEnd])) ++qEnd;
      if (qEnd > q) {
        property = src.substr(q, qEnd - q);
        break;
      }
    }
    const std::string each =
        has_word(src, {"index", "textIndex", "textTotal"}) ? "i" : "-1";
    return "const __ae=AE.compile(" + text + "),__ae_on='" + property +
           "';\n"
           "function each(i,n,t,k){const px=k.px||1,W=k.wide||1920,"
           "H=k.high||1080,copy=" +
           each +
           ",at=(name,or)=>layerValue(k.id,name,k.time,or,copy),"
           "x=at('x',0),y=at('y',0),turn=at('rotate',0),seen=at('opacity',1),"
           "sx0=at('scale_x',1),sy0=at('scale_y',1);\n"
           "const c={id:k.id,copy,fps:k.fps||60,index:copy+1||k.index||1,"
           "count:k.numLayers||n,textIndex:i+1,textTotal:n,time:k.time,k,"
           "effect:name=>param=>{const v=k[AE.name(name).toLowerCase()];"
           "return v!==undefined?v:undefined}};\n"
           "const keep=v=>{globalThis.__ae_last=v;const a=globalThis.__ae_at||"
           "(globalThis.__ae_at=new Map());a.set(Math.round(v.time*1000),v);"
           "if(a.size>3600)a.delete(a.keys().next().value)};\n"
           "const run=(prop,value)=>{c.propertyName=prop;c.value=value;try{"
           "const r=AE.run(__ae,c);keep({on:prop,time:k.time,value:r});return "
           "r}"
           "catch(e){keep({on:prop,time:k.time,error:String(e)});throw e}},"
           "one=r=>Array.isArray(r)?r[0]:r;\n"
           "let on=__ae_on;if(!on)on=Array.isArray(run('position',"
           "[W/2+x/px,H/2-y/px]))?'position':'rotation';\n"
           "if(on==='position'){const r=run('position',[W/2+x/px,H/2-y/px]);"
           "return{x:(r[0]-W/2)*px-x,y:(H/2-r[1])*px-y}}\n"
           "const ox=layerValue(k.id,'x',k.time,0,i)-x,"
           "oy=layerValue(k.id,'y',k.time,0,i)-y;\n"
           "if(on==='rotation'){const d=-one(run('rotation',-turn))-turn,"
           "a=d*Math.PI/180,co=Math.cos(a),si=Math.sin(a);"
           "return{rotate:d,x:ox*co-oy*si-ox,y:ox*si+oy*co-oy}}\n"
           "if(on==='scale'){const r=run('scale',[100*sx0,100*sy0]),"
           "sx=(Array.isArray(r)?r[0]:r)/100,"
           "sy=(Array.isArray(r)&&r.length>1?r[1]:Array.isArray(r)?r[0]:r)/100,"
           "rx=sx0?sx/sx0:sx,ry=sy0?sy/sy0:sy;"
           "return{scale_x:rx,scale_y:ry,x:ox*(rx-1),y:oy*(ry-1)}}\n"
           "if(on==='opacity')return{opacity:seen?one(run('opacity',100*seen))/"
           "(100*seen):1};\n"
           "return{}}\n";
  }
  if (form == "dweet")
    return "var "
           "c,x,S=Math.sin,C=Math.cos,T=Math.tan,R=(r,g,b,a)=>'rgba('+(r|0)+','"
           "+(g|0)+','+(b|0)+','+(a===undefined?1:a)+')',time=0,frame=0;"
           "function "
           "setup(){createCanvas(1920,1080);__adapter_canvas();x="
           "drawingContext;c=x.canvas;c.sheet='#fff';c.width=1920}function "
           "draw(){time=(frame=frameCount-1)/60;u(time)}function u(t){" +
           src + "\n}\n";
  if (form == "tixy")
    return "function setup(){createCanvas(1024,1024);noStroke()}function "
           "draw(){background(0);const t=(frameCount-1)/60;for(let "
           "i=0,y=0;y<16;y++)for(let x=0;x<16;x++,i++){const "
           "v=Math.max(-1,Math.min(1,Number(__tixy(t,i,x,y))||0));fill(v<0?'#"
           "f24':'#fff');circle(x*64+32,y*64+32,Math.abs(v)*62)}}function "
           "__tixy(t,i,x,y){with(Math){return(" +
           src + "\n)}}\n";
  if (form == "turtle")
    return "var Canvas,Turtle,__walk,__i=0;function "
           "setup(){createCanvas(1080,1080);noFill();background(255);stroke(0);"
           "Canvas=turtletoy.Canvas,Turtle=turtletoy.Turtle;Canvas."
           "setpenopacity=v=>{background(v<0?0:255);stroke(v<0?255:0,Math.abs("
           "v)*255)};turtletoy.turtleDraw(()=>{},{onDrawLine:(a,b,p,q)=>line(("
           "a+100)*5.4,(b+100)*5.4,(p+100)*5.4,(q+100)*5.4)});__walk=__adapter_"
           "body()}function draw(){for(let "
           "n=0;n<400&&__walk;++n)if(__walk(__i++,1)===false)__walk=null}" +
           body;
  if (form == "two")
    return "function setup(){createCanvas(1920,1080);__adapter_canvas();const "
           "W=Two;Two=class extends "
           "W{constructor(o){o=Object.assign({},o,{type:W.Types.canvas});if(o."
           "width&&o.height&&!o.fullscreen&&!o.fitted)resizeCanvas(o.width,o."
           "height);super(o)}};__adapter_body()}" +
           body;
  if (form == "canvas")
    return "function "
           "setup(){createCanvas(1920,1080);__adapter_canvas();__adapter_body()"
           ";const "
           "e=drawingContext.canvas;if(e.width!==width||e.height!==height)"
           "resizeCanvas(e.width,e.height,true)}" +
           body;
  if (form == "three")
    return "function "
           "setup(){createCanvas(1920,1080,WEBGL);__adapter_canvas();__three_"
           "stand();__adapter_body()}function draw(){}function "
           "__adapter_body(){" +
           adapter_three_imports(src) + "\n}\n";
  if (form == "paper")
    return "function "
           "setup(){createCanvas(1920,1080);__adapter_canvas();paper.setup("
           "drawingContext.canvas);paper.PaperScript.execute(" +
           adapter_quoted(src) +
           ",paper);paper.view.play&&paper.view.play()}\n";
  return src;
}

std::string adapter_isf(const std::string& text) {
  const std::string form = adapter_form(text);
  if (form == "shadertoy") {
    AdapterTab tab;
    tab.name = "Image", tab.code = adapter_toy_clean(text);
    zero_init_for_decls(tab.code);
    const bool reads = adapter_has(text, "iChannel");
    if (reads) std::fill(tab.channel, tab.channel + 4, 0);
    return adapter_tabs_isf("", {tab}, reads);
  }
  if (form == "bonzomatic") {
    std::string out = "out_color";
    std::set<std::string> noneSamplers;
    std::string body = strip_glsl_lines(
        text, true, false, false,
        [&](std::string_view kw, std::string_view ty, std::string_view n) {
          if (kw == "layout_out" && ty == "vec4") {
            out = std::string(n);
            return true;
          }
          if (kw == "uniform" && (ty == "sampler1D" || ty == "sampler2D")) {
            if (n != "texPreviousFrame") noneSamplers.insert(std::string(n));
            return true;
          }
          if (kw == "uniform" &&
              (n == "fGlobalTime" || n == "fFrameTime" || n == "v2Resolution"))
            return true;
          return false;
        });
    zero_init_for_decls(body);
    rewrite_texture_first_arg(
        body, {"texture", "texture2D", "texture1D", "textureLod", "texelFetch"},
        [&](std::string_view a) {
          return a.rfind("texFFT", 0) == 0 ||
                 noneSamplers.count(std::string(a)) > 0;
        },
        "adapter_none(");
    return adapter_called(
        "Bonzomatic", body, {"texPreviousFrame"},
        "float fGlobalTime,fFrameTime;vec2 v2Resolution;float "
        "adapter_now(){return TIME;}vec2 adapter_size(){return "
        "RENDERSIZE;}\nvec4 " +
            out +
            ";\nvec4 adapter_none(float a){return vec4(0.);}\nvec4 "
            "adapter_none(float a,float b){return vec4(0.);}\nvec4 "
            "adapter_none(vec2 a){return vec4(0.);}\nvec4 adapter_none(vec2 "
            "a,float b){return vec4(0.);}\n",
        "fGlobalTime=adapter_now();v2Resolution=adapter_size();fFrameTime=1./"
        "60.;",
        "gl_FragColor=vec4(" + out + ".rgb,1.);");
  }
  if (form == "twigl") {
    static const std::set<std::string_view> kTwiglUniforms = {
        "r", "m", "t", "f", "s", "b", "resolution", "mouse", "time", "backbuffer"};
    std::string body = strip_glsl_lines(
        text, true, false, true,
        [&](std::string_view kw, std::string_view ty, std::string_view n) {
          if (kw == "uniform" && kTwiglUniforms.count(n)) return true;
          if (kw == "out" && ty == "vec4" && (n == "o" || n == "outColor"))
            return true;
          return false;
        });
    zero_init_for_decls(body);
    const std::string given =
        has_void_main(text) && !has_word(text, {"FC"}) ? "" : twigl_noise;
    return adapter_called(
        "twigl", body, {"b", "backbuffer"},
        "#define FC gl_FragCoord\nvec2 r,m,mouse;float t,f,s;vec4 "
        "o,outColor;\n" +
            given + "\n",
        "r=RENDERSIZE;m=mouse=vec2(0.);t=TIME;f=float(FRAMEINDEX);s=0.;",
        adapter_has(body, "gl_FragColor")
            ? ""
            : std::string("gl_FragColor=vec4(") +
                  (adapter_has(body, "outColor") ? "outColor" : "o") +
                  ".rgb,1.);");
  }
  if (form == "sandbox") {
    static const std::set<std::string_view> kSandboxUniforms = {
        "time", "u_time", "resolution", "u_resolution", "mouse", "u_mouse"};
    std::string body = strip_glsl_lines(
        text, false, true, false,
        [&](std::string_view kw, std::string_view ty, std::string_view n) {
          if (kw == "uniform" && kSandboxUniforms.count(n)) return true;
          if (kw == "varying" && ty == "vec2" && n.rfind("surface", 0) == 0)
            return true;
          return false;
        });
    zero_init_for_decls(body);
    replace_void_main_sig(body, "void main()");
    if (adapter_has(body, "backbuffer")) {
      body = strip_glsl_lines(
          body, false, false, false,
          [](std::string_view kw, std::string_view ty, std::string_view n) {
            return kw == "uniform" && ty == "sampler2D" && n == "backbuffer";
          });
      return adapter_called(
          "GLSL Sandbox", body, {"backbuffer"},
          "#define u_time TIME\n#define u_resolution RENDERSIZE\n#define mouse "
          "vec2(.5)\n#define u_mouse vec2(.5)\n",
          "", "");
    }
    return "/*{\"ISFVSN\":\"2\",\"DESCRIPTION\":\"GLSL "
           "Sandbox\",\"CATEGORIES\":[\"Shadertoy\"],\"INPUTS\":[]}*/\n#define "
           "u_time TIME\n#define u_resolution RENDERSIZE\n#define mouse "
           "vec2(.5)\n#define u_mouse vec2(.5)\n" +
           body;
  }
  return text;
}

}  // namespace motolii
