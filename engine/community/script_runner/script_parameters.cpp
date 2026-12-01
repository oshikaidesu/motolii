// Reads the parameters of a script of any dialect: an AviUtl2 script's by its
// adapter, a sketch's as its lines that draw, a three.js scene's as its part,
// and for the rest the header lines, which leva's object form is turned into.
#include "community/script_runner/script_parameters.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <istream>
#include <set>
#include <sstream>
#include <string>
#include <string_view>
#include <vector>

#include "community/after_effects_plugin/ae_plugin.h"
#include "community/aviutl/aviutl.h"
#include "community/quickjs/script.h"
#include "community/quickjs/script_leva.h"
#include "community/quickjs/wgsl_attributes.h"
#include "community/sites/site_adapter.h"
#include "community/three/solid_three.h"
#include "community/worker/worker_fx.h"

namespace motolii {

namespace {

// Turns a human-readable name into a snake_case identifier that fits
// ScriptParameter::name (which the inspector uses as a key).
std::string snake_name(const std::string& human) {
  std::string n = human;
  for (char& c : n)
    c = std::isalnum(static_cast<unsigned char>(c))
            ? static_cast<char>(std::tolower(static_cast<unsigned char>(c)))
            : '_';
  return n;
}

// Pulls every CSS custom property declaration (`--name: 2s;`, `--name: 10px;`)
// out of `css` and emits one track parameter per unique property that has
// a numeric default. CSS units (s, ms, px, %, deg, rem, em) are read but
// dropped; the slider sees the number. Range defaults to [0, max(1, 2*value)]
// so the user can push the value up or down from where the pen started it.
// The parameter's label is `--name`, which is what the user sees in the CSS.
void append_css_variable_params(const std::string& css,
                                std::vector<ScriptParameter>& out) {
  std::set<std::string> seen;
  for (size_t i = 0; (i = css.find("--", i)) != std::string::npos;) {
    size_t p = i + 2;
    if (p >= css.size() || !std::isalpha((unsigned char)css[p])) {
      i += 2;
      continue;
    }
    const size_t nStart = p;
    while (p < css.size() && (std::isalnum((unsigned char)css[p]) ||
                              css[p] == '_' || css[p] == '-'))
      ++p;
    const std::string cssName = css.substr(nStart, p - nStart);
    while (p < css.size() && std::isspace((unsigned char)css[p])) ++p;
    if (p >= css.size() || css[p] != ':') {
      i = p;
      continue;
    }
    ++p;
    while (p < css.size() && std::isspace((unsigned char)css[p])) ++p;
    if (p >= css.size() ||
        !(std::isdigit((unsigned char)css[p]) ||
          (css[p] == '-' && p + 1 < css.size() &&
           std::isdigit((unsigned char)css[p + 1])))) {
      i = p;
      continue;
    }
    char* numEnd = nullptr;
    const double value = std::strtod(css.c_str() + p, &numEnd);
    if (!numEnd || numEnd == css.c_str() + p) {
      i = p + 1;
      continue;
    }
    p = (size_t)(numEnd - css.c_str());
    while (p < css.size() && std::isspace((unsigned char)css[p])) ++p;
    std::string unit;
    for (const char* u : {"ms", "rem", "deg", "px", "em", "s", "%"}) {
      const size_t ulen = std::strlen(u);
      if (css.compare(p, ulen, u) == 0 &&
          (u[0] == '%' || p + ulen >= css.size() ||
           !(std::isalnum((unsigned char)css[p + ulen]) ||
             css[p + ulen] == '_'))) {
        unit = u;
        p += ulen;
        break;
      }
    }
    i = p;
    if (!std::isfinite(value)) continue;
    if (!seen.insert(cssName).second) continue;
    const double unitScale = unit == "ms" ? 0.001 : 1.0;
    const double seed = value * unitScale;
    ScriptParameter param;
    param.kind = "track";
    param.name = snake_name(cssName);
    param.label = "--" + cssName;
    param.low = std::min(0.0, seed);
    param.high = std::max(1.0, std::abs(seed) * 2.0);
    param.usual = seed;
    param.step = 0;
    param.unit = unit == "ms" ? std::string("s") : unit;
    out.push_back(std::move(param));
  }
}

void append_ae_expression_params(const std::string& js,
                                 std::vector<ScriptParameter>& out) {
  auto readQuoted = [](std::string_view s, size_t& p, std::string& val) {
    while (p < s.size() && std::isspace((unsigned char)s[p])) ++p;
    if (p >= s.size() || (s[p] != '"' && s[p] != '\'')) return false;
    const char q = s[p++];
    const size_t end = s.find(q, p);
    if (end == std::string_view::npos || end == p) return false;
    val = std::string(s.substr(p, end - p));
    p = end + 1;
    while (p < s.size() && std::isspace((unsigned char)s[p])) ++p;
    return true;
  };
  std::set<std::string> seen;
  for (size_t c = 0; (c = js.find("AE.compile(", c)) != std::string::npos;) {
    size_t p = c + 11;
    while (p < js.size() && std::isspace((unsigned char)js[p])) ++p;
    if (p >= js.size() || js[p] != '`') {
      c = p;
      continue;
    }
    const size_t endTick = js.find('`', p + 1);
    if (endTick == std::string::npos) break;
    const std::string_view inside(js.data() + p + 1, endTick - p - 1);
    c = endTick + 1;
    for (size_t e = 0; (e = inside.find("effect(", e)) != std::string_view::npos;) {
      size_t q = e + 7;
      std::string effectName, propName;
      if (readQuoted(inside, q, effectName) && q < inside.size() &&
          inside[q] == ')') {
        ++q;
        while (q < inside.size() && std::isspace((unsigned char)inside[q])) ++q;
        if (q < inside.size() && inside[q] == '(') {
          ++q;
          if (readQuoted(inside, q, propName) && q < inside.size() &&
              inside[q] == ')') {
            const std::string key = effectName + "/" + propName;
            if (seen.insert(key).second) {
              ScriptParameter param;
              param.kind = "track";
              const std::string baseName = snake_name(effectName);
              const bool nameTaken = std::any_of(
                  out.begin(), out.end(),
                  [&](const ScriptParameter& p) { return p.name == baseName; });
              param.name =
                  nameTaken ? snake_name(effectName + "_" + propName) : baseName;
              param.label = nameTaken ? (effectName + " " + propName) : effectName;
              param.low = 0;
              param.high = 1;
              param.usual = 0;
              param.step = 0;
              out.push_back(std::move(param));
            }
            e = q + 1;
            continue;
          }
        }
      }
      e += 7;
    }
  }
}

}  // namespace

std::vector<ScriptParameter> script_parameters(const std::string& file) {
  if (aviutl_is(file))
    return aviutl_parameters(file);  // (an AviUtl2 script's head: aviutl.cpp)
  if (ae_plugin_is(file)) return ae_plugin_parameters(file);
  if (worker_fx_is(file)) return worker_fx_parameters(file);
  std::vector<ScriptParameter> parameters;
  std::ifstream in(file);
  std::stringstream told_head;
  std::istream* from = &in;
  const std::string ext = std::filesystem::path(file).extension().generic_string();
  if (ext == ".wgsl") {
    std::stringstream wgsl_all;
    wgsl_all << in.rdbuf();
    const std::string wgsl_src = wgsl_all.str();
    std::istringstream wgsl_head(wgsl_src);
    auto headerParams = script_header_parameters(wgsl_head);
    parameters.insert(parameters.end(), headerParams.begin(), headerParams.end());
    auto attrParams = wgsl_attribute_parameters(wgsl_src);
    parameters.insert(parameters.end(), attrParams.begin(), attrParams.end());
    return parameters;
  }
  if (ext == ".css") {
    std::stringstream all;
    all << in.rdbuf();
    append_css_variable_params(all.str(), parameters);
    in.clear(), in.seekg(0);
    auto headerParams = script_header_parameters(in);
    parameters.insert(parameters.end(), headerParams.begin(),
                      headerParams.end());
    return parameters;
  }
  if (ext == ".js") {
    std::stringstream all;
    all << in.rdbuf();
    const std::string src = all.str();
    const std::string form = adapter_form(src);
    const std::string told = adapter_js(src, form);
    if (script_is_sketch(told) &&
        told.find("function relate") == std::string::npos &&
        !script_pushes(told) && !solid_is(file)) {
      if (form == "three") {
        ScriptParameter part;
        part.kind = "track", part.name = "part", part.label = "Part",
        part.high = 9999, part.step = 1;
        return {part};
      }
      // Explicit --track@ / --check@ / --select@ parameters declared in the
      // sketch header appear first on the Inspector Script card.
      std::istringstream sketch_head(src);
      parameters = script_header_parameters(sketch_head);
      std::vector<SketchLine> lines;
      sketch_marked(told, &lines);
      for (const SketchLine& l : lines) {
        ScriptParameter k;
        k.kind = "track", k.name = "line_" + std::to_string(l.line),
        k.label = l.what + " " + std::to_string(l.line), k.high = 1,
        k.usual = 1;
        parameters.push_back(k);
      }
      return parameters;
    }
    if (src.find("AE.compile") != std::string::npos) {
      append_ae_expression_params(src, parameters);
    }
    if (form == "css") {
      append_css_variable_params(src, parameters);
    }
    in.clear(), in.seekg(0);
    if (const std::string head = leva_head(src); !head.empty())
      told_head.str(head), from = &told_head;
  }
  auto headerParams = script_header_parameters(*from);
  parameters.insert(parameters.end(), headerParams.begin(), headerParams.end());
  return parameters;
}

}  // namespace motolii
