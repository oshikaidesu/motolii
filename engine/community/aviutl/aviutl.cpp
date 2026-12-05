// Reads AviUtl2 script files and headers and converts their shaders from HLSL
// to WGSL using glslang (HLSL) + Tint (SPIR-V/WGSL AST), with zero regex.
#include "community/aviutl/aviutl.h"

#include <algorithm>
#include <cctype>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <string_view>
#include <vector>
#ifdef _WIN32
#include <windows.h>
#else
#include <iconv.h>
#endif

#include "SPIRV/GlslangToSpv.h"
#include "base/file_read.h"
#include "glslang/Public/ShaderLang.h"
#include "sca/builtinResource.h"
#include "spirv-tools/optimizer.hpp"
#include "src/tint/lang/core/ir/module.h"
#include "src/tint/lang/core/type/array.h"
#include "src/tint/lang/core/type/i32.h"
#include "src/tint/lang/core/type/matrix.h"
#include "src/tint/lang/core/type/sampler.h"
#include "src/tint/lang/core/type/struct.h"
#include "src/tint/lang/core/type/u32.h"
#include "src/tint/lang/core/type/vector.h"
#include "src/tint/lang/spirv/reader/reader.h"
#include "src/tint/lang/wgsl/ast/binding_attribute.h"
#include "src/tint/lang/wgsl/ast/call_expression.h"
#include "src/tint/lang/wgsl/ast/function.h"
#include "src/tint/lang/wgsl/ast/group_attribute.h"
#include "src/tint/lang/wgsl/ast/identifier.h"
#include "src/tint/lang/wgsl/ast/identifier_expression.h"
#include "src/tint/lang/wgsl/ast/module.h"
#include "src/tint/lang/wgsl/ast/var.h"
#include "src/tint/lang/wgsl/program/program.h"
#include "src/tint/lang/wgsl/reader/reader.h"
#include "src/tint/lang/wgsl/sem/builtin_fn.h"
#include "src/tint/lang/wgsl/sem/call.h"
#include "src/tint/lang/wgsl/sem/variable.h"
#include "src/tint/lang/wgsl/writer/writer.h"

namespace motolii {
namespace {

bool is_ident_char(char c) {
  return std::isalnum((unsigned char)c) || c == '_';
}

std::string trim_ws(std::string_view s) {
  size_t b = 0, e = s.size();
  while (b < e && std::isspace((unsigned char)s[b])) ++b;
  while (e > b && std::isspace((unsigned char)s[e - 1])) --e;
  return std::string(s.substr(b, e - b));
}

// Parses `--<kind>(@<ident>|<digit>):<rest>` directive header without regex.
bool parse_aviutl_directive(const std::string& line,
                            const std::vector<std::string_view>& allowedKinds,
                            std::string& kind, std::string& varName,
                            bool& named, std::string& rest) {
  if (line.size() < 4 || line[0] != '-' || line[1] != '-') return false;
  std::string_view sv(line);
  if (!sv.empty() && sv.back() == '\r') sv.remove_suffix(1);
  for (std::string_view k : allowedKinds) {
    if (sv.size() <= 2 + k.size() || sv.substr(2, k.size()) != k) continue;
    size_t p = 2 + k.size();
    if (sv[p] == '@') {
      ++p;
      const size_t start = p;
      while (p < sv.size() && is_ident_char(sv[p])) ++p;
      if (p == start || p >= sv.size() || sv[p] != ':') continue;
      kind = std::string(k);
      varName = std::string(sv.substr(start, p - start));
      named = true;
      rest = std::string(sv.substr(p + 1));
      return true;
    }
    if (std::isdigit((unsigned char)sv[p]) && p + 1 < sv.size() &&
        sv[p + 1] == ':') {
      kind = std::string(k);
      varName = std::string(k) + sv[p];
      named = false;
      rest = std::string(sv.substr(p + 2));
      return true;
    }
  }
  return false;
}

// Strips trailing `(_\d+)+` suffixes that Tint appends to unique struct names.
std::string strip_numeric_suffixes(std::string name) {
  while (true) {
    const size_t u = name.rfind('_');
    if (u == std::string::npos || u + 1 >= name.size()) break;
    bool allDigits = true;
    for (size_t i = u + 1; i < name.size(); ++i)
      if (!std::isdigit((unsigned char)name[i])) {
        allDigits = false;
        break;
      }
    if (!allDigits) break;
    name.resize(u);
  }
  return name;
}

struct LineIndex {
  std::vector<size_t> starts;
  size_t len = 0;

  explicit LineIndex(const std::string& s) : len(s.size()) {
    starts.push_back(0);
    for (size_t i = 0; i < s.size(); ++i)
      if (s[i] == '\n') starts.push_back(i + 1);
  }

  size_t offset(const tint::Source::Location& loc) const {
    if (loc.line == 0 || loc.line > starts.size()) return len;
    const size_t col = loc.column > 0 ? loc.column - 1 : 0;
    return std::min(len, starts[loc.line - 1] + col);
  }

  std::pair<size_t, size_t> span(const tint::Source::Range& r) const {
    return {offset(r.begin), offset(r.end)};
  }
};

struct Edit {
  size_t begin = 0;
  size_t end = 0;
  std::string text;
};

std::string apply_edits(const std::string& src, std::vector<Edit> edits) {
  std::sort(edits.begin(), edits.end(), [](const Edit& a, const Edit& b) {
    if (a.begin != b.begin) return a.begin > b.begin;
    return a.end > b.end;
  });
  std::string out = src;
  size_t lastBegin = std::string::npos;
  for (const Edit& e : edits) {
    if (e.begin > out.size() || e.end > out.size() || e.begin > e.end) continue;
    if (lastBegin != std::string::npos && e.end > lastBegin) continue;
    out.replace(e.begin, e.end - e.begin, e.text);
    lastBegin = e.begin;
  }
  return out;
}

std::pair<size_t, size_t> attr_span(const std::string& src,
                                    const LineIndex& idx,
                                    const tint::ast::Attribute* attr) {
  auto [b, e] = idx.span(attr->source.range);
  while (b > 0 && src[b] != '@') --b;
  if (e < src.size() && src[e] != ')') {
    const size_t paren = src.find('(', b);
    if (paren != std::string::npos && paren <= e + 2) {
      int d = 0;
      for (size_t i = paren; i < src.size(); ++i) {
        if (src[i] == '(') ++d;
        else if (src[i] == ')' && --d == 0) {
          e = i + 1;
          break;
        }
      }
    }
  }
  while (e < src.size() && (src[e] == ' ' || src[e] == '\t')) ++e;
  return {b, e};
}

bool is_valid_utf8(const std::string& s) {
  const auto* p = (const unsigned char*)s.data();
  const size_t n = s.size();
  for (size_t i = 0; i < n;) {
    const unsigned char c = p[i];
    if (c < 0x80) {
      ++i;
      continue;
    }
    size_t len = 0;
    uint32_t cp = 0;
    if ((c & 0xE0) == 0xC0)
      len = 2, cp = c & 0x1F;
    else if ((c & 0xF0) == 0xE0)
      len = 3, cp = c & 0x0F;
    else if ((c & 0xF8) == 0xF0)
      len = 4, cp = c & 0x07;
    else
      return false;
    if (i + len > n) return false;
    for (size_t k = 1; k < len; ++k) {
      if ((p[i + k] & 0xC0) != 0x80) return false;
      cp = (cp << 6) | (p[i + k] & 0x3F);
    }
    if ((len == 2 && cp < 0x80) || (len == 3 && cp < 0x800) ||
        (len == 4 && (cp < 0x10000 || cp > 0x10FFFF)) ||
        (cp >= 0xD800 && cp <= 0xDFFF))
      return false;
    i += len;
  }
  return true;
}

bool is_plain_number(const std::string& s, double* out) {
  if (s.empty()) return false;
  char* end = nullptr;
  const double v = std::strtod(s.c_str(), &end);
  if (end == s.c_str() || !std::isfinite(v)) return false;
  while (*end && std::isspace((unsigned char)*end)) ++end;
  if (*end != '\0') return false;
  if (out) *out = v;
  return true;
}

}  // namespace

std::string aviutl_read_file(const std::string& path) {
  std::string raw = read_text(path);
  if (raw.empty() || raw.rfind("\xEF\xBB\xBF", 0) == 0 || is_valid_utf8(raw))
    return raw;
#ifdef _WIN32
  const int wlen = MultiByteToWideChar(932, 0, raw.data(), (int)raw.size(),
                                       nullptr, 0);
  if (wlen <= 0) return raw;
  std::wstring wide((size_t)wlen, L'\0');
  MultiByteToWideChar(932, 0, raw.data(), (int)raw.size(), wide.data(), wlen);
  const int ulen = WideCharToMultiByte(CP_UTF8, 0, wide.data(), wlen, nullptr,
                                       0, nullptr, nullptr);
  if (ulen <= 0) return raw;
  std::string out((size_t)ulen, '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), wlen, out.data(), ulen, nullptr,
                      nullptr);
  return out;
#else
  iconv_t cd = iconv_open("UTF-8//IGNORE", "CP932");
  if (cd == (iconv_t)-1) cd = iconv_open("UTF-8", "SHIFT_JIS");
  if (cd == (iconv_t)-1) return raw;
  std::string out;
  out.resize(raw.size() * 3 + 16);
  char* inPtr = raw.data();
  size_t inLeft = raw.size();
  char* outPtr = out.data();
  size_t outLeft = out.size();
  while (inLeft > 0) {
    const size_t r = iconv(cd, &inPtr, &inLeft, &outPtr, &outLeft);
    if (r == (size_t)-1) {
      if (errno == E2BIG) {
        const size_t used = (size_t)(outPtr - out.data());
        out.resize(out.size() * 2);
        outPtr = out.data() + used;
        outLeft = out.size() - used;
        continue;
      }
      // Skip one undecodable byte so malformed comments never truncate a script.
      ++inPtr;
      --inLeft;
    }
  }
  out.resize((size_t)(outPtr - out.data()));
  iconv_close(cd);
  return out;
#endif
}

bool aviutl_is(const std::string& file) {
  for (const char* e : {".anm2", ".obj2", ".anm", ".obj"}) {
    const size_t elen = std::strlen(e);
    if (const size_t at = file.rfind(e);
        at != std::string::npos &&
        (at + elen == file.size() || file[at + elen] == '#'))
      return true;
  }
  return false;
}

bool aviutl_text(const std::string& file, std::string& own, std::string& all,
                 std::string& why) {
  const size_t hash = file.find('#', file.rfind('/') + 1);
  std::error_code wrong;
  if (!std::filesystem::is_regular_file(aviutl_path(file), wrong))
    return why = "there is no such file: " + file, false;
  own = all = aviutl_read_file(aviutl_path(file));
  if (std::filesystem::path(aviutl_path(file)).filename().generic_string()[0] !=
      '@')
    return true;
  // An "@" file holds several scripts, each starting at a line "@name" (lua.txt).
  const std::string name =
      hash == std::string::npos ? "" : aviutl_unword(file.substr(hash + 1));
  size_t from = std::string::npos;
  for (size_t i = 0; i < all.size();) {
    const size_t lineEnd = all.find('\n', i);
    const size_t next = lineEnd == std::string::npos ? all.size() : lineEnd + 1;
    std::string_view line(all.data() + i,
                          (lineEnd == std::string::npos ? all.size() : lineEnd) -
                              i);
    if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
    if (!line.empty() && line[0] == '@') {
      if (name.empty()) {
        from = lineEnd == std::string::npos ? all.size() : lineEnd;
        break;
      }
      std::string_view header = line.substr(1);
      while (!header.empty() && (header.back() == ' ' || header.back() == '\t'))
        header.remove_suffix(1);
      if (header == name && lineEnd != std::string::npos) {
        from = next;
        break;
      }
    }
    i = next;
  }
  if (from == std::string::npos)
    return why = "no script @" + name + " in " + file, false;
  const size_t next = all.find("\n@", from);
  own = all.substr(from,
                   next == std::string::npos ? std::string::npos : next - from);
  return true;
}

std::vector<AviutlVar> aviutl_vars(const std::string& text) {
  static const std::vector<std::string_view> kAllKinds = {
      "track", "checksection", "check",  "color",  "select", "value",
      "file",  "folder",       "font",   "figure", "text",   "string"};
  std::vector<AviutlVar> vars;
  std::istringstream lines(text);
  for (std::string line; std::getline(lines, line);) {
    if (line.rfind("--dialog:", 0) == 0) {
      const std::string body = line.substr(9);
      std::vector<std::string> items(1);
      for (size_t i = 0; i < body.size(); ++i) {
        const char c = body[i];
        if (c == '"' || c == '\'') {
          const size_t end = [&] {
            size_t j = i + 1;
            while (j < body.size() && body[j] != c)
              j += body[j] == '\\' ? 2 : 1;
            return std::min(j, body.size() - 1);
          }();
          items.back() += body.substr(i, end - i + 1), i = end;
        } else if (body.compare(i, 2, "[[") == 0) {
          const size_t end = body.find("]]", i);
          items.back() += body.substr(
              i, end == std::string::npos ? std::string::npos : end + 2 - i),
              i = end == std::string::npos ? body.size() : end + 1;
        } else if (c == ';')
          items.emplace_back();
        else if (c != '\r')
          items.back() += c;
      }
      for (const std::string& item : items) {
        const size_t comma = item.find(','), eq = comma == std::string::npos
                                                      ? comma
                                                      : item.find('=', comma);
        if (eq == std::string::npos) continue;
        AviutlVar v;
        std::string rawVar = trim_ws(
            std::string_view(item).substr(comma + 1, eq - comma - 1));
        if (rawVar.rfind("local", 0) == 0 && rawVar.size() > 5 &&
            std::isspace((unsigned char)rawVar[5]))
          rawVar = trim_ws(std::string_view(rawVar).substr(5));
        v.var = rawVar;
        v.expr = trim_ws(std::string_view(item).substr(eq + 1));
        if (v.var.empty() || v.expr.empty() || v.expr == "nil") continue;
        v.named = true;
        const std::string label = item.substr(0, comma);
        v.label = label.substr(0, label.find('/'));
        if (label.find("/chk") != std::string::npos)
          v.kind = "check", v.usual = std::atof(v.expr.c_str()) != 0;
        else if (label.find("/col") != std::string::npos &&
                 (v.expr.empty() || v.expr[0] != '{')) {
          std::string rawCol = v.expr;
          if (rawCol.size() >= 2 &&
              ((rawCol.front() == '"' && rawCol.back() == '"') ||
               (rawCol.front() == '\'' && rawCol.back() == '\'')))
            rawCol = rawCol.substr(1, rawCol.size() - 2);
          v.kind = "color";
          v.usual = std::strtod(rawCol.c_str(), nullptr);
        }
        else if (double numVal = 0; is_plain_number(v.expr, &numVal))
          v.kind = "track", v.usual = numVal,
          v.step = v.expr.find('.') != std::string::npos ? 0.01 : 1;
        else
          v.kind = "value";
        vars.push_back(v);
      }
      continue;
    }
    std::string kind, varName, rest;
    bool named = false;
    if (!parse_aviutl_directive(line, kAllKinds, kind, varName, named, rest))
      continue;
    AviutlVar v;
    v.kind = kind == "checksection" ? "check" : kind;
    v.var = varName;
    v.named = named;
    std::vector<std::string> parts;
    std::stringstream ss(rest);
    for (std::string one; std::getline(ss, one, ',');)
      parts.push_back(trim_ws(one));
    if (parts.empty()) continue;
    v.label = parts[0].substr(0, parts[0].find('='));
    if (v.kind == "track" && parts.size() >= 4)
      v.usual = std::atof(parts[3].c_str()),
      v.step = parts.size() >= 5 && std::atof(parts[4].c_str()) > 0
                   ? std::atof(parts[4].c_str())
                   : 1;
    else if (v.kind == "check")
      v.truth = parts.size() > 1 && (parts[1] == "true" || parts[1] == "false"),
      v.usual = parts.size() > 1 &&
                (parts[1] == "true" || std::atof(parts[1].c_str()) != 0);
    else if (v.kind == "color")
      v.unset = parts.size() < 2 || parts[1] == "nil",
      v.usual = v.unset ? 0xffffff : std::strtod(parts[1].c_str(), nullptr);
    else if (v.kind == "select") {
      const size_t eq = parts[0].find('=');
      const double usual =
          eq == std::string::npos ? 0 : std::atof(parts[0].c_str() + eq + 1);
      for (size_t i = 1; i < parts.size(); ++i) {
        const size_t e = parts[i].find('=');
        v.values.push_back(e == std::string::npos
                               ? (double)(i - 1)
                               : std::atof(parts[i].c_str() + e + 1));
        v.choices.push_back(parts[i].substr(0, e));
        if (v.values.back() == usual) v.usual = (double)(i - 1);
      }
    } else if (v.kind == "value") {
      const size_t c = rest.find(',');
      v.expr = c == std::string::npos ? "nil" : rest.substr(c + 1);
    } else if (v.kind == "text" || v.kind == "string" || v.kind == "font") {
      const size_t c = rest.find(',');
      v.kind = "text";
      v.expr = c == std::string::npos ? "" : rest.substr(c + 1);
      if (!v.expr.empty() && v.expr.back() == '\r') v.expr.pop_back();
    } else {
      const size_t c = rest.find(',');
      v.kind = "value",
      v.expr = "[==[" + (c == std::string::npos ? "" : rest.substr(c + 1)) +
               "]==]";
    }
    vars.push_back(v);
  }
  return vars;
}

std::vector<ScriptParameter> aviutl_parameters(const std::string& file) {
  static const std::vector<std::string_view> kParamKinds = {
      "track", "checksection", "check", "color", "select",
      "text",  "string",       "font"};
  std::string own, all, why;
  std::vector<ScriptParameter> parameters;
  if (!aviutl_text(file, own, all, why)) return parameters;
  std::string curGroup;
  bool seenGroup = false;
  auto pushColor = [&](const AviutlVar& v, const std::string& lbl) {
    if (v.unset)
      parameters.push_back(
          {v.var + "_on", lbl, "check", 0, 1, 0, 1, "", curGroup});
    // Emit _x/_y/_z in 0..1 with " R"/" G"/" B" suffix so the Inspector
    // collapses the three channels into one native color picker (colourBaseOf).
    for (int c = 0; c < 3; ++c) {
      const double ch = (double)(((int)v.usual >> (16 - 8 * c)) & 255) / 255.0;
      parameters.push_back({v.var + "_" + "xyz"[c],
                            lbl + " " + std::string(1, "RGB"[c]), "track", 0, 1,
                            ch, 1.0 / 255.0, "", curGroup});
    }
  };
  std::istringstream lines(own);
  for (std::string line; std::getline(lines, line);) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line == "--group" || line.rfind("--group:", 0) == 0) {
      const std::string rest =
          line.size() > 8 ? trim_ws(std::string_view(line).substr(8)) : std::string();
      if (rest.empty()) {
        curGroup.clear();
      } else {
        const size_t comma = rest.find(',');
        const std::string gname =
            trim_ws(comma == std::string::npos ? std::string_view(rest)
                                               : std::string_view(rest).substr(0, comma));
        const std::string flag =
            comma == std::string::npos
                ? std::string()
                : trim_ws(std::string_view(rest).substr(comma + 1));
        // Keep the first non-closed group expanded at the top of the card;
        // fold secondary groups and any explicitly closed (,false) group.
        const bool explicitFalse = (flag == "false" || flag == "0");
        const bool keepOpen =
            !explicitFalse && (!seenGroup && parameters.empty());
        seenGroup = true;
        curGroup = keepOpen ? std::string() : gname;
      }
      continue;
    }
    if (line.rfind("--dialog:", 0) == 0) {
      for (const AviutlVar& v : aviutl_vars(line)) {
        if (v.kind == "check") {
          parameters.push_back(
              {v.var, trim_ws(v.label), "check", 0, 1, v.usual, 1, "", curGroup});
        } else if (v.kind == "color") {
          pushColor(v, trim_ws(v.label));
        } else if (v.kind == "track") {
          const double span = std::max(1000.0, std::abs(v.usual) * 10.0);
          parameters.push_back({v.var, trim_ws(v.label), "track", -span, span,
                                v.usual, v.step, "", curGroup});
        }
      }
      continue;
    }
    std::string kind, varName, rest;
    bool named = false;
    if (!parse_aviutl_directive(line, kParamKinds, kind, varName, named, rest))
      continue;
    const auto parsed = aviutl_vars(line);
    if (parsed.empty()) continue;
    const AviutlVar& v = parsed[0];
    const size_t comma = rest.find(',');
    std::string label =
        trim_ws(comma == std::string::npos ? std::string_view(rest)
                                           : std::string_view(rest).substr(0, comma));
    if (const size_t eq = label.find('='); eq != std::string::npos)
      label.resize(eq);
    label = trim_ws(label);
    const std::string tail =
        comma == std::string::npos ? "" : rest.substr(comma + 1);
    ScriptParameter k;
    k.name = v.var, k.label = label, k.group = curGroup;
    if (v.kind == "track") {
      k.kind = "track";
      std::vector<double> n;
      std::stringstream ss(tail);
      for (std::string one; std::getline(ss, one, ',');)
        n.push_back(std::atof(one.c_str()));
      if (n.size() < 3) continue;
      k.low = n[0], k.high = n[1], k.usual = n[2],
      k.step = n.size() > 3 ? n[3] : 1;
    } else if (v.kind == "check") {
      k.kind = "check", k.high = 1, k.usual = v.usual, k.step = 1;
    } else if (v.kind == "select") {
      k.kind = "select", k.usual = v.usual;
      // Encode spaces inside each choice label as U+00A0 so space-delimited
      // DocValue::words keeps multi-word choice labels intact.
      for (size_t i = 0; i < v.choices.size(); ++i) {
        std::string tok = v.choices[i].empty() ? std::to_string(i) : v.choices[i];
        std::string enc;
        for (char c : tok) {
          if (c == ' ' || c == '\t') enc += "\xC2\xA0";
          else enc += c;
        }
        if (i) k.words += ' ';
        k.words += enc;
      }
      if (k.words.empty()) {
        k.kind = "track", k.high = std::max<double>(0, (double)v.values.size() - 1),
        k.step = 1;
      }
    } else if (v.kind == "text") {
      k.kind = "text", k.words = v.expr;
    } else {
      pushColor(v, label);
      continue;
    }
    parameters.push_back(k);
  }
  return parameters;
}

namespace {

using AviutlOffsets = std::map<std::string, std::vector<uint32_t>>;
bool aviutl_place(const tint::core::type::Type* t, uint32_t from, uint32_t to,
                  const AviutlOffsets& hlsl, AviutlShader& sh) {
  using namespace tint::core::type;
  if (t->Is<Vector>() || t->IsScalar()) {
    sh.from.push_back(from), sh.to.push_back(to),
        sh.count.push_back(t->Is<Vector>() ? t->As<Vector>()->Width() : 1);
    return true;
  }
  if (const auto* m = t->As<Matrix>()) {
    for (uint32_t c = 0; c < m->Columns(); ++c)
      aviutl_place(m->ColumnType(), from + 16 * c, to + m->ColumnStride() * c,
                   hlsl, sh);
    return true;
  }
  if (const auto* a = t->As<Array>(); a && a->ConstantCount()) {
    for (uint32_t i = 0; i < *a->ConstantCount(); ++i)
      if (!aviutl_place(a->ElemType(), from + 16 * i,
                        to + a->ImplicitStride() * i, hlsl, sh))
        return false;
    return true;
  }
  if (const auto* st = t->As<Struct>()) {
    const std::string name = st->Name().Name();
    if (name.rfind("tint_", 0) == 0 && st->Members().Length() == 1)
      return aviutl_place(st->Members()[0]->Type(), from,
                          to + st->Members()[0]->Offset(), hlsl, sh);
    auto at = hlsl.find(name);
    if (at == hlsl.end()) at = hlsl.find(strip_numeric_suffixes(name));
    if (at == hlsl.end() || at->second.size() != st->Members().Length())
      return false;
    for (const auto* m : st->Members())
      if (!aviutl_place(m->Type(), from + at->second[m->Index()],
                        to + m->Offset(), hlsl, sh))
        return false;
    return true;
  }
  return false;
}

AviutlShader aviutl_make(const std::string& hlsl, const std::string& entry,
                         bool clip) {
  AviutlShader sh;
  static std::once_flag once;
  std::call_once(once, [] { glslang::InitializeProcess(); });
  glslang::TShader s(EShLangFragment);
  const char* src = hlsl.c_str();
  s.setStrings(&src, 1);
  s.setEntryPoint(entry.c_str());
  s.setSourceEntryPoint(entry.c_str());
  s.setEnvInput(glslang::EShSourceHlsl, EShLangFragment,
                glslang::EShClientVulkan, 100);
  s.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_1);
  s.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_3);
  s.setShiftBinding(glslang::EResTexture, 0),
      s.setShiftBinding(glslang::EResSampler, 128),
      s.setShiftBinding(glslang::EResUbo, 144);
  s.setAutoMapBindings(true), s.setAutoMapLocations(true);
  const EShMessages msg =
      EShMessages(EShMsgSpvRules | EShMsgVulkanRules | EShMsgReadHlsl);
  if (!s.parse(&DefaultTBuiltInResource, 100, false, msg))
    return sh.why = std::string("HLSL: ") + s.getInfoLog(), sh;
  glslang::TProgram program;
  program.addShader(&s);
  if (!program.link(msg) || !program.mapIO())
    return sh.why = std::string("HLSL: ") + program.getInfoLog(), sh;
  std::vector<uint32_t> spv;
  glslang::GlslangToSpv(*program.getIntermediate(EShLangFragment), spv);
  {
    spvtools::SpirvTools check(SPV_ENV_VULKAN_1_1);
    std::string said;
    check.SetMessageConsumer([&](spv_message_level_t, const char*,
                                 const spv_position_t&, const char* m) {
      if (said.empty()) said = m;
    });
    spvtools::ValidatorOptions before;
    before.SetBeforeHlslLegalization(true);
    if (!check.Validate(spv.data(), spv.size(), before))
      return sh.why = "SPIR-V: " + said.substr(0, said.find('\n')), sh;
  }
  {
    spvtools::Optimizer legal(SPV_ENV_VULKAN_1_1);
    legal.RegisterLegalizationPasses();
    spvtools::OptimizerOptions unchecked;
    unchecked.set_run_validator(false);
    std::vector<uint32_t> built;
    if (legal.Run(spv.data(), spv.size(), &built, unchecked)) spv.swap(built);
  }
  std::map<uint32_t, std::string> names;
  std::map<uint32_t, std::map<uint32_t, uint32_t>> offsets;
  for (size_t i = 5; i < spv.size() && spv[i] >> 16;) {
    const uint32_t n = spv[i] >> 16, op = spv[i] & 0xffff;
    if (i + n > spv.size()) break;
    if (op == 5 && n > 2)
      names[spv[i + 1]] =
          std::string((const char*)&spv[i + 2],
                      strnlen((const char*)&spv[i + 2], 4 * (n - 2)));
    if (op == 72 && n > 4 && spv[i + 3] == 35)
      offsets[spv[i + 1]][spv[i + 2]] = spv[i + 4];
    if (op == 30 && n == 2) return sh.why = "not yet: an empty struct", sh;
    i += n;
  }
  AviutlOffsets hlslAt;
  for (const auto& [id, at] : offsets)
    for (const auto& [k, o] : at)
      hlslAt[names[id]].resize(k + 1), hlslAt[names[id]][k] = o;
  auto ir = tint::spirv::reader::ReadIR(spv);
  if (ir != tint::Success) return sh.why = "SPIR-V: " + ir.Failure().reason, sh;
  tint::wgsl::writer::Options o;
  o.allow_non_uniform_derivatives = true;
  auto built = tint::wgsl::writer::ProgramFromIR(ir.Get(), o);
  if (built != tint::Success)
    return sh.why = "WGSL: " + built.Failure().reason, sh;
  const tint::Program& p = built.Get();
  for (const auto* g : p.AST().GlobalVariables()) {
    const auto* v = p.Sem().Get<tint::sem::GlobalVariable>(g);
    if (!v || v->AddressSpace() != tint::core::AddressSpace::kUniform ||
        !v->Attributes().binding_point ||
        v->Attributes().binding_point->binding != 144)
      continue;
    const auto* st = v->Type()->UnwrapRef()->As<tint::core::type::Struct>();
    sh.bytes = st ? st->Size() : 0;
    if (!st || !aviutl_place(st, 0, 0, hlslAt, sh))
      return sh.why = "not yet: constants of their kind", sh;
  }
  auto wgsl = tint::wgsl::writer::Generate(p, o);
  if (wgsl != tint::Success)
    return sh.why = "WGSL: " + wgsl.Failure().reason, sh;

  // Rewrite generated WGSL via Tint's WGSL parser/AST (zero regex).
  const std::string& code = wgsl->wgsl;
  tint::Source::File file("aviutl.wgsl", code);
  tint::Program wp = tint::wgsl::reader::Parse(&file);
  if (!wp.IsValid())
    return sh.why = "WGSL: " + wp.Diagnostics().Str(), sh;
  const LineIndex idx(code);

  int most = 0;
  for (const auto* g : wp.AST().GlobalVariables()) {
    const auto* v = wp.Sem().Get<tint::sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point) continue;
    const bool isUniform =
        v->AddressSpace() == tint::core::AddressSpace::kUniform;
    const int b = (int)v->Attributes().binding_point->binding;
    if (!isUniform) {
      if (b >= 144)
        return sh.why = "not yet: a resource of its kind (binding " +
                        std::to_string(b) + ")",
               sh;
      most = std::max(most, b % 128 + 1);
    }
  }
  sh.textureCount = std::max(1, most);
  if (sh.textureCount > 16)
    return sh.why = "not yet: " + std::to_string(sh.textureCount) +
                    " textures read at once, Filament's WebGPU takes 16",
           sh;

  std::vector<Edit> edits;
  for (const auto* g : wp.AST().GlobalVariables()) {
    const auto* v = wp.Sem().Get<tint::sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point) continue;
    const bool isUniform =
        v->AddressSpace() == tint::core::AddressSpace::kUniform;
    const int b = (int)v->Attributes().binding_point->binding;
    if (isUniform && b != 144) {
      // Unbound secondary cbuffer (e.g. $Global) -> zero-initialized private var.
      for (const auto* attr : g->attributes) {
        if (attr->Is<tint::ast::GroupAttribute>() ||
            attr->Is<tint::ast::BindingAttribute>()) {
          auto [ab, ae] = attr_span(code, idx, attr);
          edits.push_back({ab, ae, ""});
        }
      }
      auto [vb, ve] = idx.span(g->source.range);
      const size_t uPos = code.find("uniform", vb);
      if (uPos != std::string::npos && uPos < ve)
        edits.push_back({uPos, uPos + 7, "private"});
      continue;
    }
    const int newBinding = isUniform ? 2 * sh.textureCount
                           : b < 128 ? 2 * b
                                     : 2 * (b - 128) + 1;
    for (const auto* attr : g->attributes) {
      if (attr->Is<tint::ast::GroupAttribute>()) {
        auto [ab, ae] = attr_span(code, idx, attr);
        edits.push_back({ab, ae, "@group(0) "});
      } else if (attr->Is<tint::ast::BindingAttribute>()) {
        auto [ab, ae] = attr_span(code, idx, attr);
        edits.push_back(
            {ab, ae, "@binding(" + std::to_string(newBinding) + ") "});
      }
    }
  }

  for (const auto* fn : wp.AST().Functions()) {
    if (fn->PipelineStage() == tint::ast::PipelineStage::kFragment) {
      auto [fb, fe] = idx.span(fn->name->source.range);
      edits.push_back({fb, fe, "main"});
      break;
    }
  }

  if (clip) {
    for (const auto* node : wp.ASTNodes().Objects()) {
      const auto* call = node->As<tint::ast::CallExpression>();
      if (!call || !call->target) continue;
      const auto* semCall = wp.Sem().Get<tint::sem::Call>(call);
      if (!semCall) continue;
      const auto* bi = semCall->Target()->As<tint::sem::BuiltinFn>();
      if (!bi) continue;
      if (bi->Fn() == tint::wgsl::BuiltinFn::kTextureSample) {
        auto [tb, te] = idx.span(call->target->source.range);
        edits.push_back({tb, te, "aviutl_clip"});
      } else if (bi->Fn() == tint::wgsl::BuiltinFn::kTextureSampleLevel) {
        auto [tb, te] = idx.span(call->target->source.range);
        edits.push_back({tb, te, "aviutl_clipLevel"});
      }
    }
  }

  std::string out = apply_edits(code, std::move(edits));
  if (clip) {
    out +=
        "\nfn aviutl_clipLevel(t: texture_2d<f32>, s: sampler, c: vec2f, l: "
        "f32) -> vec4f {\n"
        "  let n = vec2f(textureDimensions(t, 0));\n"
        "  let w = clamp(c * n + 0.5, vec2f(0.0), vec2f(1.0)) * clamp((1.0 - "
        "c) * n + 0.5, vec2f(0.0), vec2f(1.0));\n"
        "  return textureSampleLevel(t, s, c, l) * w.x * w.y;\n}\n"
        "fn aviutl_clip(t: texture_2d<f32>, s: sampler, c: vec2f) -> vec4f { "
        "return aviutl_clipLevel(t, s, c, 0.0); }\n";
  }
  sh.wgsl = out;
  return sh;
}

}  // namespace

const AviutlShader& aviutl_shader(const std::string& hlsl,
                                  const std::string& entry, bool clip) {
  static std::mutex lock;
  static std::map<std::string, AviutlShader> built;
  std::lock_guard<std::mutex> hold(lock);
  const std::string key = entry + (clip ? "|clip|" : "||") + hlsl;
  if (auto m = built.find(key); m != built.end()) return m->second;
  return built[key] = aviutl_make(hlsl, entry, clip);
}

namespace {

// Rewrites an OpenGL desktop GLSL 460 fragment shader (GLShaderKit format) into
// Vulkan-compatible GLSL 460 by grouping bare non-sampler uniforms into one
// std140 uniform block (binding=144) and assigning explicit bindings/locations.
std::string glsk_to_vulkan_glsl(const std::string& raw) {
  std::string src = raw;
  if (src.rfind("\xEF\xBB\xBF", 0) == 0) src.erase(0, 3);
  std::string out;
  out.reserve(src.size() + 256);
  std::vector<std::string> uboDecls;
  int nextTexBinding = 0;
  int braceDepth = 0;
  size_t versionInsertPos = std::string::npos;

  auto skipWs = [&](size_t i) {
    while (i < src.size() && std::isspace((unsigned char)src[i])) ++i;
    return i;
  };
  auto isWord = [&](size_t i, std::string_view w) {
    return i + w.size() <= src.size() && src.compare(i, w.size(), w) == 0 &&
           (i == 0 || !is_ident_char(src[i - 1])) &&
           (i + w.size() == src.size() || !is_ident_char(src[i + w.size()]));
  };

  for (size_t i = 0; i < src.size();) {
    // Preserve comments verbatim.
    if (i + 1 < src.size() && src[i] == '/' && src[i + 1] == '/') {
      const size_t e = src.find('\n', i);
      const size_t end = e == std::string::npos ? src.size() : e + 1;
      out.append(src, i, end - i);
      i = end;
      continue;
    }
    if (i + 1 < src.size() && src[i] == '/' && src[i + 1] == '*') {
      const size_t e = src.find("*/", i + 2);
      const size_t end = e == std::string::npos ? src.size() : e + 2;
      out.append(src, i, end - i);
      i = end;
      continue;
    }
    // Track #version line so we can insert the UBO right after it.
    if (src[i] == '#' && (i == 0 || src[i - 1] == '\n')) {
      const size_t e = src.find('\n', i);
      const size_t end = e == std::string::npos ? src.size() : e + 1;
      const std::string line = src.substr(i, end - i);
      out += line;
      if (line.find("#version") != std::string::npos &&
          versionInsertPos == std::string::npos) {
        versionInsertPos = out.size();
      }
      i = end;
      continue;
    }
    if (src[i] == '{') {
      ++braceDepth;
      out.push_back(src[i++]);
      continue;
    }
    if (src[i] == '}') {
      braceDepth = std::max(0, braceDepth - 1);
      out.push_back(src[i++]);
      continue;
    }
    // Top-level `in vec2 TexCoord;` without layout(location=...) -> add location 0.
    if (braceDepth == 0 && isWord(i, "in")) {
      const size_t semi = src.find(';', i);
      const size_t open = src.find('{', i);
      if (semi != std::string::npos &&
          (open == std::string::npos || semi < open)) {
        const std::string stmt = src.substr(i, semi - i + 1);
        if (stmt.find("TexCoord") != std::string::npos &&
            out.rfind("layout") < (out.size() > 32 ? out.size() - 32 : 0)) {
          out += "layout(location = 0) " + stmt;
          i = semi + 1;
          continue;
        }
      }
    }
    // Top-level `uniform ...;` (optionally preceded by `layout(...)`).
    if (braceDepth == 0 && (isWord(i, "uniform") || isWord(i, "layout"))) {
      size_t start = i;
      int explicitBinding = -1;
      bool isLayoutUniform = false;
      if (isWord(i, "layout")) {
        size_t p = skipWs(i + 6);
        if (p < src.size() && src[p] == '(') {
          const size_t close = src.find(')', p);
          if (close != std::string::npos) {
            const std::string lay = src.substr(p + 1, close - p - 1);
            if (const size_t bp = lay.find("binding"); bp != std::string::npos) {
              const size_t eq = lay.find('=', bp);
              if (eq != std::string::npos)
                explicitBinding = std::atoi(lay.c_str() + eq + 1);
            }
            size_t after = skipWs(close + 1);
            if (isWord(after, "uniform")) {
              isLayoutUniform = true;
              i = after;
            }
          }
        }
      }
      if (isWord(i, "uniform")) {
        const size_t semi = src.find(';', i);
        const size_t open = src.find('{', i);
        // Leave uniform blocks alone; rewrite bare `uniform <type> <name>;`.
        if (semi != std::string::npos &&
            (open == std::string::npos || semi < open)) {
          const std::string body = trim_ws(src.substr(i + 7, semi - (i + 7)));
          if (body.find("sampler") != std::string::npos ||
              body.find("image2D") != std::string::npos) {
            int bind = explicitBinding >= 0 ? explicitBinding : nextTexBinding;
            // Honor conventional texture0..texture7 names when no explicit binding.
            if (explicitBinding < 0) {
              const size_t tp = body.find("texture");
              if (tp != std::string::npos && tp + 7 < body.size() &&
                  std::isdigit((unsigned char)body[tp + 7])) {
                bind = body[tp + 7] - '0';
              }
            }
            nextTexBinding = std::max(nextTexBinding, bind + 1);
            out += "layout(binding = " + std::to_string(bind) + ") uniform " +
                   body + ";";
            i = semi + 1;
            continue;
          }
          // Uniforms with default initializers (e.g. gaussianBlur offset/weight)
          // become `const` so Vulkan GLSL accepts them directly.
          if (body.find('=') != std::string::npos) {
            out += "const " + body + ";";
          } else {
            uboDecls.push_back("  " + body + ";");
          }
          i = semi + 1;
          continue;
        }
      }
      if (isLayoutUniform) i = start;
    }
    out.push_back(src[i++]);
  }

  if (versionInsertPos == std::string::npos) {
    out = "#version 460 core\n" + out;
    versionInsertPos = std::string("#version 460 core\n").size();
  }
  if (!uboDecls.empty()) {
    std::string block = "\nlayout(std140, binding = 144) uniform _GlskUbo {\n";
    for (const auto& d : uboDecls) block += d + "\n";
    block += "};\n";
    out.insert(versionInsertPos, block);
  }
  return out;
}

AviutlGlslShader aviutl_glsl_make(const std::string& rawGlsl) {
  AviutlGlslShader sh;
  static std::once_flag once;
  std::call_once(once, [] { glslang::InitializeProcess(); });
  const std::string vkGlsl = glsk_to_vulkan_glsl(rawGlsl);
  glslang::TShader s(EShLangFragment);
  const char* src = vkGlsl.c_str();
  s.setStrings(&src, 1);
  s.setEntryPoint("main");
  s.setSourceEntryPoint("main");
  s.setEnvInput(glslang::EShSourceGlsl, EShLangFragment,
                glslang::EShClientVulkan, 460);
  s.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_1);
  s.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_3);
  s.setAutoMapBindings(true), s.setAutoMapLocations(true);
  const EShMessages msg = EShMessages(EShMsgSpvRules | EShMsgVulkanRules);
  if (!s.parse(&DefaultTBuiltInResource, 460, false, msg))
    return sh.why = std::string("GLSL: ") + s.getInfoLog(), sh;
  glslang::TProgram program;
  program.addShader(&s);
  if (!program.link(msg) || !program.mapIO())
    return sh.why = std::string("GLSL: ") + program.getInfoLog(), sh;
  std::vector<uint32_t> spv;
  glslang::GlslangToSpv(*program.getIntermediate(EShLangFragment), spv);
  {
    spvtools::Optimizer legal(SPV_ENV_VULKAN_1_1);
    legal.RegisterLegalizationPasses();
    spvtools::OptimizerOptions unchecked;
    unchecked.set_run_validator(false);
    std::vector<uint32_t> built;
    if (legal.Run(spv.data(), spv.size(), &built, unchecked)) spv.swap(built);
  }
  auto ir = tint::spirv::reader::ReadIR(spv);
  if (ir != tint::Success) return sh.why = "SPIR-V: " + ir.Failure().reason, sh;
  tint::wgsl::writer::Options o;
  o.allow_non_uniform_derivatives = true;
  auto built = tint::wgsl::writer::ProgramFromIR(ir.Get(), o);
  if (built != tint::Success)
    return sh.why = "WGSL: " + built.Failure().reason, sh;
  const tint::Program& p = built.Get();
  for (const auto* g : p.AST().GlobalVariables()) {
    const auto* v = p.Sem().Get<tint::sem::GlobalVariable>(g);
    if (!v || v->AddressSpace() != tint::core::AddressSpace::kUniform ||
        !v->Attributes().binding_point ||
        v->Attributes().binding_point->binding != 144)
      continue;
    const auto* st = v->Type()->UnwrapRef()->As<tint::core::type::Struct>();
    if (!st) continue;
    sh.uboBytes = (st->Size() + 15u) & ~15u;
    for (const auto* m : st->Members()) {
      AviutlGlslUniform u;
      u.name = m->Name().Name();
      u.offset = m->Offset();
      u.bytes = m->Size();
      const auto* ty = m->Type();
      const auto classifyScalar = [](const tint::core::type::Type* t) -> uint8_t {
        if (t->Is<tint::core::type::I32>()) return 1;
        if (t->Is<tint::core::type::U32>()) return 2;
        return 0;
      };
      if (const auto* mat = ty->As<tint::core::type::Matrix>()) {
        u.kind = classifyScalar(mat->Type());
        u.cols = (uint8_t)mat->Columns();
        u.rows = (uint8_t)mat->Rows();
        u.colStride = mat->ColumnStride();
      } else if (const auto* vec = ty->As<tint::core::type::Vector>()) {
        u.kind = classifyScalar(vec->Type());
        u.cols = 1;
        u.rows = (uint8_t)vec->Width();
        u.colStride = vec->Size();
      } else if (const auto* arr = ty->As<tint::core::type::Array>()) {
        const tint::core::type::Type* elem = arr->ElemType();
        // Tint wraps std140 strided matrix columns (e.g. mat2) and array
        // elements in a single-member struct `tint_padded_array_element`.
        if (const auto* wrap = elem->As<tint::core::type::Struct>();
            wrap && wrap->Members().Length() == 1) {
          elem = wrap->Members()[0]->Type();
        }
        u.cols = (uint8_t)std::min<uint32_t>(
            64u, arr->ConstantCount().value_or(1u));
        u.colStride = arr->ImplicitStride();
        if (const auto* ev = elem->As<tint::core::type::Vector>()) {
          u.kind = classifyScalar(ev->Type());
          u.rows = (uint8_t)ev->Width();
        } else {
          u.kind = classifyScalar(elem);
          u.rows = 1;
        }
      } else {
        u.kind = classifyScalar(ty);
        u.cols = 1;
        u.rows = 1;
        u.colStride = 4;
      }
      sh.uniforms.push_back(std::move(u));
    }
  }
  auto wgsl = tint::wgsl::writer::Generate(p, o);
  if (wgsl != tint::Success)
    return sh.why = "WGSL: " + wgsl.Failure().reason, sh;

  const std::string& code = wgsl->wgsl;
  tint::Source::File file("glshaderkit.wgsl", code);
  tint::Program wp = tint::wgsl::reader::Parse(&file);
  if (!wp.IsValid())
    return sh.why = "WGSL: " + wp.Diagnostics().Str(), sh;
  const LineIndex idx(code);

  // Pair each split combined sampler2D (e.g. texture0_image + texture0_sampler)
  // onto DawnPass's (2*unit, 2*unit+1) layout, with the UBO at 2*textureCount.
  struct TexEntry {
    int origBinding;
    const tint::ast::Variable* var;
    std::string baseName;
  };
  std::vector<TexEntry> texVars, smpVars;
  auto stripSuffix = [](std::string s, const char* suf) {
    const size_t n = std::strlen(suf);
    if (s.size() > n && s.compare(s.size() - n, n, suf) == 0)
      s.resize(s.size() - n);
    return s;
  };
  for (const auto* g : wp.AST().GlobalVariables()) {
    const auto* v = wp.Sem().Get<tint::sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point) continue;
    if (v->AddressSpace() == tint::core::AddressSpace::kUniform) continue;
    const int b = (int)v->Attributes().binding_point->binding;
    const std::string vname = g->name->symbol.Name();
    if (v->Type()->UnwrapRef()->Is<tint::core::type::Sampler>())
      smpVars.push_back({b, g, stripSuffix(vname, "_sampler")});
    else
      texVars.push_back({b, g, stripSuffix(vname, "_image")});
  }
  auto byOrig = [](const TexEntry& a, const TexEntry& b) {
    return a.origBinding < b.origBinding;
  };
  std::sort(texVars.begin(), texVars.end(), byOrig);
  std::sort(smpVars.begin(), smpVars.end(), byOrig);
  sh.textureCount = (int)texVars.size();
  if (sh.textureCount > 16)
    return sh.why = "too many textures in GLShaderKit shader", sh;

  std::map<const tint::ast::Variable*, int> assignedBinding;
  std::map<std::string, int> unitByBase;
  for (int i = 0; i < (int)texVars.size(); ++i) {
    assignedBinding[texVars[i].var] = 2 * i;
    unitByBase[texVars[i].baseName] = i;
  }
  for (int i = 0; i < (int)smpVars.size(); ++i) {
    const auto it = unitByBase.find(smpVars[i].baseName);
    const int unit = it != unitByBase.end() ? it->second : i;
    assignedBinding[smpVars[i].var] = 2 * unit + 1;
  }

  std::vector<Edit> edits;
  for (const auto* g : wp.AST().GlobalVariables()) {
    const auto* v = wp.Sem().Get<tint::sem::GlobalVariable>(g);
    if (!v || !v->Attributes().binding_point) continue;
    const bool isUniform =
        v->AddressSpace() == tint::core::AddressSpace::kUniform;
    int newBinding = 2 * sh.textureCount;
    if (!isUniform) {
      const auto it = assignedBinding.find(g);
      if (it == assignedBinding.end()) continue;
      newBinding = it->second;
    }
    for (const auto* attr : g->attributes) {
      if (attr->Is<tint::ast::GroupAttribute>()) {
        auto [ab, ae] = attr_span(code, idx, attr);
        edits.push_back({ab, ae, "@group(0) "});
      } else if (attr->Is<tint::ast::BindingAttribute>()) {
        auto [ab, ae] = attr_span(code, idx, attr);
        edits.push_back(
            {ab, ae, "@binding(" + std::to_string(newBinding) + ") "});
      }
    }
  }
  for (const auto* fn : wp.AST().Functions()) {
    if (fn->PipelineStage() == tint::ast::PipelineStage::kFragment) {
      auto [fb, fe] = idx.span(fn->name->source.range);
      edits.push_back({fb, fe, "main"});
      break;
    }
  }
  sh.wgsl = apply_edits(code, std::move(edits));
  return sh;
}

}  // namespace

const AviutlGlslShader& aviutl_glsl_shader(const std::string& path,
                                           bool forceReload) {
  static std::mutex lock;
  static std::map<std::string, AviutlGlslShader> built;
  std::lock_guard<std::mutex> hold(lock);
  if (!forceReload) {
    if (auto it = built.find(path); it != built.end()) return it->second;
  }
  const std::string raw = aviutl_read_file(path);
  if (raw.empty()) {
    AviutlGlslShader err;
    err.why = "cannot read shader file: " + path;
    return built[path] = std::move(err);
  }
  return built[path] = aviutl_glsl_make(raw);
}

}  // namespace motolii
