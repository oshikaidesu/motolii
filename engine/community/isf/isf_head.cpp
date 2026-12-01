// Reading the JSON head of an ISF file: its strings and numbers, the size of a
// pass, and the shelf an effect goes on.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <optional>
#include <cctype>
#include <cstdlib>

#include "base/math_expr.h"
#include "community/isf/isf_translate.h"

namespace motolii {

std::string isf_str(const rapidjson::Value& o, const char* k,
                    std::string fallback) {
  return o.IsObject() && o.HasMember(k) && o[k].IsString()
             ? std::string(o[k].GetString())
             : fallback;
}

double isf_num(const rapidjson::Value& v, double fallback) {
  return v.IsNumber() ? v.GetDouble()
         : v.IsBool() ? (double)v.GetBool()
                      : fallback;
}

// Passes are drawn in turn, each into an image of its own, except the last,
// which is drawn to the output. A pass image keeps its contents from frame to
// frame when PERSISTENT is set and uses a float format when FLOAT is set. Its
// size is a share of the frame size or a number of pixels.
//
// Reads one side of a pass size (`k` is WIDTH or HEIGHT; `side` names the
// frame side it may refer to) and stores it in `said`. The result is
// "s<share>" for a share of the frame side or "a<pixels>" for an absolute
// size. Returns false if the size cannot be expressed.
bool isf_pass_size(const rapidjson::Value& p, const char* k, const char* side,
                   std::string& said) {
  std::string e =
      p.HasMember(k) ? (p[k].IsString() ? p[k].GetString()
                                        : std::to_string((int)isf_num(p[k], 0)))
                     : std::string("$") + side;
  e.erase(std::remove(e.begin(), e.end(), ' '), e.end());
  char out[32];
  // Pure numeric absolute size (e.g. `512` or `512.0`).
  if (!e.empty() &&
      std::all_of(e.begin(), e.end(),
                  [](unsigned char c) { return std::isdigit(c) || c == '.'; }))
    return said = "a" + std::to_string((int)std::strtod(e.c_str(), nullptr)),
           true;
  // Evaluate $WIDTH / $HEIGHT expressions with distinct probes for each axis
  // so linear scale along `side` is separated from constant/cross-axis expressions.
  const std::string ownVar = std::string("$") + side;
  double v1 = -1.0, v2 = -1.0;
  bool usedVar = false;
  auto probe = [&](double ownVal, double otherVal, double& res) {
    return eval_math_expr(
        e.c_str(), res,
        [&](const std::string& name, double& val) {
          if (name == ownVar) {
            val = ownVal;
            return true;
          }
          if (name == "$WIDTH" || name == "$HEIGHT") {
            val = otherVal;
            return true;
          }
          return false;
        },
        &usedVar);
  };
  if (!probe(1000.0, 1000.0, v1) || v1 <= 0) return false;
  if (!usedVar) return said = "a" + std::to_string((int)v1), true;
  if (probe(2000.0, 1000.0, v2) && std::abs(v2 - 2.0 * v1) < 1e-3)
    return std::snprintf(out, sizeof out, "s%g", v1 / 1000.0), said = out, true;
  // Cross-axis or affine expression (e.g. `min($WIDTH, 512)`): if doubling `ownVar`
  // did not change the result, treat as absolute pixel size; otherwise scale ratio.
  if (v2 > 0 && std::abs(v2 - v1) < 1e-3)
    return said = "a" + std::to_string((int)v1), true;
  return std::snprintf(out, sizeof out, "s%g", v1 / 1000.0), said = out, true;
}

bool isf_read_head(const std::string& text, IsfHead& h) {
  const size_t open = text.find("/*"), close = text.find("*/");
  if (open == std::string::npos || close == std::string::npos ||
      h.json.Parse(text.c_str() + open + 2, close - open - 2).HasParseError() ||
      !h.json.IsObject())
    return false;
  h.body = text.substr(close + 2);
  static const rapidjson::Value none(rapidjson::kArrayType);
  const auto array = [&](const char* k) -> const rapidjson::Value* {
    return h.json.HasMember(k) && h.json[k].IsArray() ? &h.json[k] : &none;
  };
  h.inputs = array("INPUTS");
  h.passes = array("PASSES");
  bool progress = false;
  for (const auto& i : h.inputs->GetArray()) {
    if (isf_str(i, "TYPE") == "image") h.images.push_back(isf_str(i, "NAME"));
    // Shadertoy's Sound Input.
    h.sound = h.sound || isf_str(i, "TYPE") == "audio" ||
              isf_str(i, "TYPE") == "audioFFT";
    progress = progress || isf_str(i, "NAME") == "progress";
  }
  const auto has = [&](const char* n) {
    return std::find(h.images.begin(), h.images.end(), n) != h.images.end();
  };
  h.transition = has("startImage") && has("endImage") && progress;
  return true;
}

std::optional<std::string> isf_shelf(const IsfHead& h) {
  const rapidjson::Value& head = h.json;
  // Shelf: uses the shelf's own category names where the ISF categories say the
  // same thing.
  if (head.HasMember("CATEGORIES") && head["CATEGORIES"].IsArray() &&
      !head["CATEGORIES"].Empty() && head["CATEGORIES"][0].IsString()) {
    std::string all, shelf = head["CATEGORIES"][0].GetString();
    for (const auto& c : head["CATEGORIES"].GetArray())
      if (c.IsString()) all += std::string(c.GetString()) + " ";
    for (const char* own :
         {"Glitch", "Distort", "Color", "Film", "Light", "Time", "Stylize"})
      if (all.find(own) != std::string::npos) {
        shelf = own;
        break;
      }
    // Vidvox names such as "Geometry Adjustment" and "Halftone Effect" are
    // shortened to "Geometry" and "Halftone", like the other names. The shelf
    // mapping above already turns "Distortion Effect" into Distort. Tabs are
    // removed so that each kind is one chip.
    shelf.erase(0, shelf.find_first_not_of(" \t")),
        shelf.erase(shelf.find_last_not_of(" \t") + 1);
    for (const std::string tail : {" Effect", " Adjustment"})
      if (shelf.size() > tail.size() &&
          shelf.compare(shelf.size() - tail.size(), tail.size(), tail) == 0)
        shelf.resize(shelf.size() - tail.size());
    // A transition (ISF_Spec: it has startImage, endImage and progress) goes on
    // one shelf whatever its wipe or dissolve style, as After Effects keeps its
    // transitions under Transition. Once applied, it runs from the playhead
    // (doc_fx_file).
    if (h.transition) shelf = "Transition";
    return shelf;
  }
  return std::nullopt;
}

}  // namespace motolii
