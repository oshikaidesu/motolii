// Building the GLSL of an ISF file and the header the app reads: the ISF
// built-ins become GLSL macros, each image a texture and a sampler, the
// parameters one uniform struct, the passes and inputs "// --..." lines.
#include "community/isf/isf_translate.h"

#include <algorithm>
#include <cctype>
#include <cstdio>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <vector>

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

// Advances past a `//` or `/* */` comment when at one, appending it unchanged.
bool copy_comment(std::string_view s, size_t& i, std::string& out) {
  if (i + 1 < s.size() && s[i] == '/' && s[i + 1] == '/') {
    const size_t start = i;
    while (i < s.size() && s[i] != '\n') ++i;
    out.append(s.data() + start, i - start);
    return true;
  }
  if (i + 1 < s.size() && s[i] == '/' && s[i + 1] == '*') {
    const size_t start = i;
    i += 2;
    while (i + 1 < s.size() && !(s[i] == '*' && s[i + 1] == '/')) ++i;
    if (i + 1 < s.size()) i += 2;
    out.append(s.data() + start, i - start);
    return true;
  }
  return false;
}

// Replaces whole-word identifier tokens (outside comments and not preceded by
// `.`), without regex.
std::string replace_switch_idents(const std::string& src,
                                  const std::vector<std::string>& switches) {
  if (switches.empty()) return src;
  std::set<std::string> set(switches.begin(), switches.end());
  std::string out;
  out.reserve(src.size() + 64);
  for (size_t i = 0; i < src.size();) {
    if (copy_comment(src, i, out)) continue;
    if (is_ident_start(src[i])) {
      const bool afterDot = i > 0 && src[i - 1] == '.';
      const size_t start = i;
      while (i < src.size() && is_ident_char(src[i])) ++i;
      const std::string tok(src.data() + start, i - start);
      if (!afterDot && set.count(tok))
        out += "(" + tok + "_on != 0)";
      else
        out += tok;
    } else {
      out.push_back(src[i++]);
    }
  }
  return out;
}

// Prefixes the first identifier argument of ISF `IMG_*` macros with `isf_img_`.
std::string prefix_img_macro_args(const std::string& src) {
  std::string out;
  out.reserve(src.size() + 64);
  for (size_t i = 0; i < src.size();) {
    if (copy_comment(src, i, out)) continue;
    if (is_ident_start(src[i])) {
      const size_t start = i;
      while (i < src.size() && is_ident_char(src[i])) ++i;
      const std::string_view fn(src.data() + start, i - start);
      if (fn == "IMG_NORM_PIXEL" || fn == "IMG_PIXEL" ||
          fn == "IMG_THIS_PIXEL" || fn == "IMG_THIS_NORM_PIXEL" ||
          fn == "IMG_SIZE") {
        const size_t p = skip_ws(src, i);
        if (p < src.size() && src[p] == '(') {
          const size_t a = skip_ws(src, p + 1);
          if (a < src.size() && is_ident_start(src[a])) {
            size_t aEnd = a;
            while (aEnd < src.size() && is_ident_char(src[aEnd])) ++aEnd;
            const std::string_view arg(src.data() + a, aEnd - a);
            out.append(src.data() + start, a - start);
            if (arg.rfind("isf_img_", 0) != 0) out += "isf_img_";
            out.append(arg.data(), arg.size());
            i = aEnd;
            continue;
          }
        }
      }
      out.append(fn.data(), fn.size());
    } else {
      out.push_back(src[i++]);
    }
  }
  return out;
}

// Rewrites single-pass self-pixel reads (`fn(tex, coord)`) to `replacement`.
std::string rewrite_self_sample(const std::string& src,
                                const std::set<std::string>& fns,
                                const std::set<std::string>& texNames,
                                const std::set<std::string>& coordNames,
                                const std::string& replacement) {
  std::string out;
  out.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    if (copy_comment(src, i, out)) continue;
    if (is_ident_start(src[i])) {
      const size_t start = i;
      while (i < src.size() && is_ident_char(src[i])) ++i;
      const std::string fn(src.data() + start, i - start);
      if (fns.count(fn)) {
        size_t p = skip_ws(src, i);
        if (p < src.size() && src[p] == '(') {
          size_t a1 = skip_ws(src, p + 1), a1End = a1;
          while (a1End < src.size() && is_ident_char(src[a1End])) ++a1End;
          const std::string t1(src.data() + a1, a1End - a1);
          size_t comma = skip_ws(src, a1End);
          if (texNames.count(t1) && comma < src.size() && src[comma] == ',') {
            size_t a2 = skip_ws(src, comma + 1), a2End = a2;
            while (a2End < src.size() && is_ident_char(src[a2End])) ++a2End;
            const std::string t2(src.data() + a2, a2End - a2);
            size_t close = skip_ws(src, a2End);
            if (coordNames.count(t2) && close < src.size() &&
                src[close] == ')') {
              out += replacement;
              i = close + 1;
              continue;
            }
          }
        }
      }
      out += fn;
    } else {
      out.push_back(src[i++]);
    }
  }
  return out;
}

// Renames `void main(` to `void <newName>(`.
std::string rename_void_main(const std::string& src,
                             const std::string& newName) {
  std::string out;
  out.reserve(src.size() + 16);
  for (size_t i = 0; i < src.size();) {
    if (copy_comment(src, i, out)) continue;
    if (is_ident_start(src[i])) {
      const size_t start = i;
      while (i < src.size() && is_ident_char(src[i])) ++i;
      const std::string_view tok(src.data() + start, i - start);
      if (tok == "void") {
        const size_t p = skip_ws(src, i);
        if (p < src.size() && is_ident_start(src[p])) {
          size_t nEnd = p;
          while (nEnd < src.size() && is_ident_char(src[nEnd])) ++nEnd;
          if (std::string_view(src.data() + p, nEnd - p) == "main") {
            const size_t paren = skip_ws(src, nEnd);
            if (paren < src.size() && src[paren] == '(') {
              out += "void " + newName + "(";
              i = paren + 1;
              continue;
            }
          }
        }
      }
      out.append(tok.data(), tok.size());
    } else {
      out.push_back(src[i++]);
    }
  }
  return out;
}

// Strips top-level lines starting with `varying`/`out`/`in <type> <name>[...];`
// and records each variable in `handed`.
std::string extract_and_strip_varyings(
    const std::string& src, std::map<std::string, std::string>& handed) {
  std::string out;
  out.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    const size_t lineEnd = src.find('\n', i);
    const size_t next = lineEnd == std::string::npos ? src.size() : lineEnd + 1;
    const std::string_view line(src.data() + i, next - i);
    size_t p = skip_hws(line, 0);
    bool matched = false;
    if (p < line.size() && is_ident_start(line[p])) {
      size_t kEnd = p;
      while (kEnd < line.size() && is_ident_char(line[kEnd])) ++kEnd;
      const std::string_view kw = line.substr(p, kEnd - p);
      if (kw == "varying" || kw == "out" || kw == "in") {
        size_t tStart = skip_hws(line, kEnd);
        if (tStart > kEnd && tStart < line.size() &&
            is_ident_start(line[tStart])) {
          size_t tEnd = tStart;
          while (tEnd < line.size() && is_ident_char(line[tEnd])) ++tEnd;
          const std::string type(line.substr(tStart, tEnd - tStart));
          size_t nStart = skip_hws(line, tEnd);
          if (nStart > tEnd && nStart < line.size() &&
              is_ident_start(line[nStart])) {
            size_t nEnd = nStart;
            while (nEnd < line.size() && is_ident_char(line[nEnd])) ++nEnd;
            std::string name(line.substr(nStart, nEnd - nStart));
            size_t q = skip_hws(line, nEnd);
            if (q < line.size() && line[q] == '[') {
              const size_t rb = line.find(']', q);
              if (rb != std::string_view::npos) {
                name += std::string(line.substr(nEnd, rb - nEnd + 1));
                q = skip_hws(line, rb + 1);
              }
            }
            if (q < line.size() && line[q] == ';') {
              handed[name] = type;
              // Preserve anything after `;` on the same line (e.g. newline).
              out.append(line.data() + q + 1, line.size() - (q + 1));
              matched = true;
            }
          }
        }
      }
    }
    if (!matched) out.append(line.data(), line.size());
    i = next;
  }
  return out;
}

// Removes `#version ...` lines.
std::string strip_version_lines(const std::string& src) {
  std::string out;
  out.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    const size_t end = src.find('\n', i);
    const size_t next = end == std::string::npos ? src.size() : end + 1;
    const std::string_view line(src.data() + i, next - i);
    const size_t p = skip_hws(line, 0);
    if (line.substr(p, 8) == "#version") {
      if (end != std::string::npos) out.push_back('\n');
    } else {
      out.append(line.data(), line.size());
    }
    i = next;
  }
  return out;
}

// Handles custom `#define texelFetch(t, p, l) texelFetch...` and rewrites all
// `texelFetch(` calls to `isf_turned(` or `isf_fetch(`.
std::string rewrite_texel_fetch(const std::string& src) {
  // Detect `#define texelFetch(t, p, l) texelFetch` and rewrite that macro line.
  bool turns = false;
  std::string step1;
  step1.reserve(src.size());
  for (size_t i = 0; i < src.size();) {
    const size_t end = src.find('\n', i);
    const size_t next = end == std::string::npos ? src.size() : end + 1;
    const std::string_view line(src.data() + i, next - i);
    size_t p = skip_hws(line, 0);
    bool replacedLine = false;
    if (p < line.size() && line[p] == '#') {
      size_t d = skip_hws(line, p + 1);
      if (line.substr(d, 6) == "define" && d + 6 < line.size() &&
          std::isspace((unsigned char)line[d + 6])) {
        size_t n = skip_hws(line, d + 6);
        if (line.substr(n, 10) == "texelFetch") {
          size_t lp = skip_hws(line, n + 10);
          if (lp < line.size() && line[lp] == '(') {
            size_t a1 = skip_hws(line, lp + 1);
            size_t c1 = skip_hws(line, a1 + 1);
            size_t a2 = c1 < line.size() && line[c1] == ','
                            ? skip_hws(line, c1 + 1)
                            : line.size();
            size_t c2 = skip_hws(line, a2 + 1);
            size_t a3 = c2 < line.size() && line[c2] == ','
                            ? skip_hws(line, c2 + 1)
                            : line.size();
            size_t rp = skip_hws(line, a3 + 1);
            if (a1 < line.size() && line[a1] == 't' && a2 < line.size() &&
                line[a2] == 'p' && a3 < line.size() && line[a3] == 'l' &&
                rp < line.size() && line[rp] == ')') {
              size_t rhs = skip_hws(line, rp + 1);
              if (line.substr(rhs, 10) == "texelFetch" &&
                  (rhs + 10 == line.size() || !is_ident_char(line[rhs + 10]))) {
                turns = true;
                step1.append(line.data(), p);
                step1 += "#define isf_turned(t, p, l) isf_fetch";
                step1.append(line.data() + rhs + 10, line.size() - (rhs + 10));
                replacedLine = true;
              }
            }
          }
        }
      }
    }
    if (!replacedLine) step1.append(line.data(), line.size());
    i = next;
  }

  const char* target = turns ? "isf_turned(" : "isf_fetch(";
  std::string out;
  out.reserve(step1.size());
  for (size_t i = 0; i < step1.size();) {
    if (copy_comment(step1, i, out)) continue;
    if (is_ident_start(step1[i])) {
      const size_t start = i;
      while (i < step1.size() && is_ident_char(step1[i])) ++i;
      const std::string_view tok(step1.data() + start, i - start);
      if (tok == "texelFetch") {
        const size_t p = skip_ws(step1, i);
        if (p < step1.size() && step1[p] == '(') {
          out += target;
          i = p + 1;
          continue;
        }
      }
      out.append(tok.data(), tok.size());
    } else {
      out.push_back(step1[i++]);
    }
  }
  return out;
}

// Rewrites image reads targeting non-frame images (`apart`) to pass their
// explicit rect expression `r` to `isf_in*`.
std::string rewrite_apart_reads(const std::string& src,
                                const std::map<std::string, std::string>& apart) {
  if (apart.empty()) return src;
  std::string out;
  out.reserve(src.size() + 64);
  for (size_t i = 0; i < src.size();) {
    if (copy_comment(src, i, out)) continue;
    if (is_ident_start(src[i])) {
      const size_t start = i;
      while (i < src.size() && is_ident_char(src[i])) ++i;
      const std::string_view fn(src.data() + start, i - start);
      const char* repl = nullptr;
      bool allowBare = false;
      if (fn == "IMG_NORM_PIXEL") repl = "isf_in";
      else if (fn == "IMG_PIXEL") repl = "isf_in_pixel";
      else if (fn == "IMG_THIS_PIXEL" || fn == "IMG_THIS_NORM_PIXEL")
        repl = "isf_in_here";
      else if (fn == "texture" || fn == "texture2D")
        repl = "isf_in", allowBare = true;
      if (repl) {
        const size_t p = skip_ws(src, i);
        if (p < src.size() && src[p] == '(') {
          const size_t a = skip_ws(src, p + 1);
          size_t aEnd = a;
          while (aEnd < src.size() && is_ident_char(src[aEnd])) ++aEnd;
          const std::string_view arg(src.data() + a, aEnd - a);
          std::string key;
          if (arg.rfind("isf_img_", 0) == 0)
            key = std::string(arg.substr(8));
          else if (allowBare)
            key = std::string(arg);
          if (const auto it = apart.find(key); !key.empty() && it != apart.end()) {
            out += std::string(repl) + "(" + it->second + ", isf_img_" + key;
            i = aEnd;
            continue;
          }
        }
      }
      out.append(fn.data(), fn.size());
    } else {
      out.push_back(src[i++]);
    }
  }
  return out;
}

}  // namespace

std::string isf_wgsl(const std::string& text, const std::string& name,
                     std::string& why, std::string vertex) {
  IsfHead parsed;
  if (!isf_read_head(text, parsed))
    return why = "no ISF head (a JSON comment at the top)", "";
  const rapidjson::Value& head = parsed.json;
  std::string body = parsed.body;

  std::vector<std::string> targets, passLines;
  std::map<std::string, std::pair<bool, bool>> setSize;
  if (head.HasMember("PASSES") && head["PASSES"].IsArray())
    for (const auto& p : head["PASSES"].GetArray()) {
      const std::string t = isf_str(p, "TARGET");
      std::string w, h;
      if (!isf_pass_size(p, "WIDTH", "WIDTH", w) ||
          !isf_pass_size(p, "HEIGHT", "HEIGHT", h))
        return why = "a pass's size it cannot say", "";
      if (!t.empty() &&
          std::find(targets.begin(), targets.end(), t) == targets.end())
        targets.push_back(t);
      if (!t.empty()) setSize[t] = {w.rfind("a", 0) == 0, h.rfind("a", 0) == 0};
      const bool persistent =
                     p.HasMember("PERSISTENT") && isf_num(p["PERSISTENT"], 0),
                 fine = p.HasMember("FLOAT") && isf_num(p["FLOAT"], 0);
      passLines.push_back("// --pass@" + t + ":" + (persistent ? "1" : "0") +
                          "," + (fine ? "1" : "0") + "," + w + "," + h);
    }

  const rapidjson::Value& inputs = *parsed.inputs;
  const std::vector<std::string>& imageNames = parsed.images;
  const std::string inputName =
      imageNames.empty() ? "inputImage"
      : std::find(imageNames.begin(), imageNames.end(), "inputImage") !=
              imageNames.end()
          ? "inputImage"
          : imageNames[0];
  std::vector<std::string> others;
  for (const std::string& other : imageNames)
    if (other != inputName) others.push_back(other);
  for (const auto& i : inputs.GetArray())
    if (const std::string t = isf_str(i, "TYPE");
        t == "audio" || t == "audioFFT" || t == "audioLink")
      others.push_back(isf_str(i, "NAME"));

  const std::map<std::string, std::string> kinds = {
      {"float", "float"}, {"bool", "int"},     {"long", "int"},
      {"event", "int"},   {"point2D", "vec2"}, {"color", "vec4"}};
  std::string glsl = "#version 450\n";
  std::vector<std::string> read = {inputName};
  read.insert(read.end(), targets.begin(), targets.end());
  for (size_t k = 0; k < read.size(); ++k)
    glsl += "layout(set = 0, binding = " + std::to_string(2 * k) +
            ") uniform texture2D isf_tex_" + read[k] +
            ";\nlayout(set = 0, binding = " + std::to_string(2 * k + 1) +
            ") uniform sampler isf_smp_" + read[k] + ";\n";
  for (size_t k = 0; k < others.size(); ++k)
    glsl +=
        "layout(set = 0, binding = " + std::to_string(2 * (read.size() + k)) +
        ") uniform texture2D isf_tex_" + others[k] +
        ";\nlayout(set = 0, binding = " +
        std::to_string(2 * (read.size() + k) + 1) +
        ") uniform sampler isf_smp_" + others[k] + ";\n";
  glsl += "layout(set = 0, binding = " +
          std::to_string(2 * (read.size() + others.size())) +
          ") uniform Parameters {\n  float time;\n  vec2 resolution;\n  float "
          "frame;\n  float isf_rate;\n  float passindex;\n  float clip_time;\n "
          " float clip_length;\n  vec4 frameRect;\n  vec4 passRect;\n";
  std::vector<std::string> switches;
  std::string lines;
  for (const auto& k : inputs.GetArray()) {
    const std::string t = isf_str(k, "TYPE"), n = isf_str(k, "NAME");
    if (!kinds.count(t)) continue;
    const bool onoff = t == "bool" || t == "event";
    glsl += "  " + kinds.at(t) + " " + n + (onoff ? "_on" : "") + ";\n";
    if (onoff) switches.push_back(n);
    std::string label = isf_str(k, "LABEL", n);
    std::replace(label.begin(), label.end(), ',', ' ');
    const auto at = [&](const char* key, int i, double fallback) {
      if (!k.HasMember(key)) return fallback;
      const rapidjson::Value& v = k[key];
      return v.IsArray() ? (i < (int)v.Size()
                                ? isf_num(v[(rapidjson::SizeType)i], fallback)
                                : fallback)
                         : isf_num(v, fallback);
    };
    char line[256];
    if (onoff)
      std::snprintf(line, sizeof line, "// --check@%s_on:%s,%d\n", n.c_str(),
                    label.c_str(), (int)at("DEFAULT", 0, 0)),
          lines += line;
    else if (t == "float" || t == "long") {
      double lo = at("MIN", 0, 0), hi = at("MAX", 0, 1);
      if (t == "long" && k.HasMember("VALUES") && k["VALUES"].IsArray() &&
          !k["VALUES"].Empty()) {
        lo = hi = isf_num(k["VALUES"][0], 0);
        for (const auto& v : k["VALUES"].GetArray())
          lo = std::min(lo, isf_num(v, lo)), hi = std::max(hi, isf_num(v, hi));
      }
      std::snprintf(line, sizeof line, "// --track@%s:%s,%g,%g,%g,%g\n",
                    n.c_str(), label.c_str(), lo, hi, at("DEFAULT", 0, 0),
                    t == "long" ? 1.0 : 0.001),
          lines += line;
    } else
      for (int i = 0; i < (t == "point2D" ? 2 : 4); ++i)
        std::snprintf(line, sizeof line,
                      "// --track@%s_%c:%s %c,%g,%g,%g,0.001\n", n.c_str(),
                      "xyzw"[i], label.c_str(),
                      (t == "point2D" ? "xyzw" : "rgba")[i], at("MIN", i, 0),
                      at("MAX", i, 1), at("DEFAULT", i, 0)),
            lines += line;
  }
  for (const std::string& n : others) glsl += "  vec4 isf_other_" + n + ";\n";
  glsl += "};\n";
  body = replace_switch_idents(body, switches);
  vertex = replace_switch_idents(vertex, switches);

  glsl +=
      "layout(location = 0) in vec2 isf_FragNormCoord_down;\nlayout(location = "
      "0) out vec4 isf_FragColor;\n";
  glsl +=
      "#define isf_here ((isf_FragNormCoord_down - passRect.xy) / "
      "passRect.zw)\n#define isf_FragNormCoord vec2(isf_here.x, 1.0 - "
      "isf_here.y)\n#define isf_up(c) vec2((c).x, 1.0 - (c).y)\n";
  glsl +=
      "#define isf_in(r, i, c) textureLod(i, isf_up(c) * (r).zw + (r).xy, "
      "0.0)\n#define isf_in_pixel(r, i, c) isf_in(r, i, (c) / "
      "RENDERSIZE)\n#define isf_in_here(r, i) isf_in(r, i, "
      "isf_FragNormCoord)\n";
  for (const std::string& n : others) {
    std::string label = n;
    std::string sound;
    for (const auto& i : inputs.GetArray())
      if (isf_str(i, "NAME") == n)
        label = isf_str(i, "LABEL", n),
        sound = isf_str(i, "TYPE") == "audioFFT"    ? ",fft,"
                : isf_str(i, "TYPE") == "audio"     ? ",wave,"
                : isf_str(i, "TYPE") == "audioLink" ? ",audiolink,"
                                                    : "",
        sound += sound.empty()
                     ? ""
                     : std::to_string((
                           int)(i.HasMember("MAX")
                                    ? isf_num(i["MAX"], 0)
                                    : (isf_str(i, "TYPE") == "audioLink" ? 128
                                                                         : 0)));
    std::replace(label.begin(), label.end(), ',', ' ');
    lines += (sound.empty() ? "// --picture@" : "// --sound@") + n + ":" +
             label + sound + "\n";
    read.push_back(n);
  }
  for (const std::string& n : others)
    glsl +=
        "#define " + n + " sampler2D(isf_tex_" + n + ", isf_smp_" + n + ")\n";
  glsl += "#define " + inputName + " sampler2D(isf_tex_" + inputName +
          ", isf_smp_" + inputName + ")\n";
  glsl +=
      "#define TIME time\n#define RENDERSIZE resolution\n#define TIMEDELTA "
      "(1.0 / isf_rate)\n#define FRAMEINDEX int(frame)\n#define PASSINDEX "
      "int(passindex)\n#define DATE vec4(0.0, 0.0, 0.0, TIME)\n";
  for (const std::string& n : read)
    glsl += "#define isf_img_" + n + " sampler2D(isf_tex_" + n + ", isf_smp_" +
            n + ")\n#define _" + n +
            "_imgRect vec4(0.0, 0.0, RENDERSIZE)\n#define _" + n +
            "_imgSize RENDERSIZE\n#define _" + n + "_flip false\n";
  glsl += "#define vv_FragNormCoord isf_FragNormCoord\n";

  const bool directSelf = !imageNames.empty() && passLines.empty();
  glsl +=
      "#define IMG_NORM_PIXEL(i, c) texture(i, c)\n#define IMG_PIXEL(i, c) "
      "texture(i, (c) / RENDERSIZE)\n";
  if (directSelf) {
    glsl +=
        "#define IMG_THIS_NORM_PIXEL(i) textureLod(i, "
        "isf_FragNormCoord_down, 0.0)\n#define IMG_THIS_PIXEL(i) "
        "textureLod(i, isf_FragNormCoord_down, 0.0)\n#define IMG_SIZE(i) "
        "RENDERSIZE\n";
  } else {
    glsl +=
        "#define IMG_THIS_NORM_PIXEL(i) texture(i, isf_FragNormCoord)\n#define "
        "IMG_THIS_PIXEL(i) texture(i, isf_FragNormCoord)\n#define IMG_SIZE(i) "
        "RENDERSIZE\n";
  }
  body = prefix_img_macro_args(body);
  if (directSelf) {
    body = rewrite_self_sample(
        body, {"IMG_NORM_PIXEL", "texture2D", "texture"},
        {inputName, "isf_img_" + inputName},
        {"isf_FragNormCoord", "vv_FragNormCoord"},
        "IMG_THIS_PIXEL(isf_img_" + inputName + ")");
    if (body.find("#define u_texture " + inputName) != std::string::npos &&
        body.find("#define v_uv isf_FragNormCoord") != std::string::npos) {
      body = rewrite_self_sample(
          body, {"texture", "texture2D"}, {"u_texture"}, {"v_uv"},
          "IMG_THIS_PIXEL(isf_img_" + inputName + ")");
    }
  }
  glsl +=
      "#define gl_FragColor isf_FragColor\n#define texture2D texture\n#define "
      "varying //\n";
  glsl +=
      "#define texture(i, c) textureLod(i, isf_up(c) * frameRect.zw + "
      "frameRect.xy, 0.0)\n#define gl_FragCoord vec4(isf_here.x * "
      "RENDERSIZE.x, (1.0 - isf_here.y) * RENDERSIZE.y, gl_FragCoord.zw)\n";
  glsl +=
      "#define textureSize(i, l) ivec2(vec2(textureSize(i, l)) * frameRect.zw "
      "+ 0.5)\n#define isf_fetch(i, p, l) texelFetch(i, ivec2(int((p).x), "
      "int(RENDERSIZE.y) - 1 - int((p).y)) + "
      "ivec2(frameRect.xy * RENDERSIZE / passRect.zw + 0.5), l)\n";

  if (!vertex.empty()) {
    std::map<std::string, std::string> handed;
    vertex = extract_and_strip_varyings(vertex, handed);
    body = extract_and_strip_varyings(body, handed);
    vertex = rename_void_main(vertex, "isf_vs_main");
    body = rename_void_main(body, "isf_fs_main");
    glsl +=
        "#define isf_vertShaderInit()\nvec4 isf_vs_position;\n#define "
        "gl_Position isf_vs_position\n";
    for (const auto& [n, type] : handed) glsl += type + " " + n + ";\n";
    vertex = prefix_img_macro_args(vertex);
    body = strip_version_lines(vertex) + "\n" + body +
           "\nvoid main() { isf_vs_main(); isf_fs_main(); }\n";
  }

  body = rewrite_texel_fetch(body);

  std::map<std::string, std::string> apart;
  for (const std::string& n : others) apart[n] = "isf_other_" + n;
  for (const auto& [n, set] : setSize)
    if (set.first || set.second)
      apart[n] = std::string("vec4(") + (set.first ? "0.0" : "frameRect.x") +
                 ", " + (set.second ? "0.0" : "frameRect.y") + ", " +
                 (set.first ? "1.0" : "frameRect.z") + ", " +
                 (set.second ? "1.0" : "frameRect.w") + ")";
  body = rewrite_apart_reads(body, apart);

  if (imageNames.empty())
    body = rename_void_main(body, "isf_source_main") +
           "\nvoid main() { isf_source_main(); if (PASSINDEX == " +
           std::to_string(std::max<int>((int)passLines.size() - 1, 0)) +
           ") isf_FragColor.a *= texture(" + inputName +
           ", isf_FragNormCoord).a; }\n";
  glsl += "#line 1\n" + strip_version_lines(body);

  const std::string wgsl = isf_compile(glsl, why);
  if (wgsl.empty()) return "";

  const std::string credit = isf_str(head, "CREDIT");
  std::string top = "// " + name + ": " + name + ".fs, ISF" +
                    (credit.empty() ? "" : ", " + credit) +
                    ", made WGSL in Motolii (glslang, Tint)\n";
  if (const auto shelf = isf_shelf(parsed))
    top += "// --label:" + *shelf + "\n";
  if (std::string about = isf_str(head, "DESCRIPTION"); !about.empty()) {
    std::replace(about.begin(), about.end(), '\n', ' ');
    top += "// --about:" + about + "\n";
  }
  if (std::string pad = isf_str(head, "PAD"); !pad.empty())
    top += "// --pad:" + pad + "\n";
  if (std::string bypass = isf_str(head, "BYPASS"); !bypass.empty())
    top += "// --bypass:" + bypass + "\n";
  for (const std::string& p : passLines) lines += p + "\n";
  return top + lines + "\n" + wgsl;
}

}  // namespace motolii
