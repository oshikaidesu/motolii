#include "stage/effects/viewer_settings.h"

#include <filament/ToneMapper.h>
#include <filament/View.h>
#include <viewer/Settings.h>

#include <sstream>
#include <algorithm>
#include <cmath>
#include <functional>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include "base/file_read.h"
#include "base/json.h"
#include "community/quickjs/script.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {
// Returns the text of the settings file. It is read again only after the window
// reports that a file changed (see files_changed).
std::string viewer_text(const std::string& file) {
  static std::mutex lock;
  std::lock_guard<std::mutex> hold(lock);
  struct CachedSettings {
    int seen = -1;
    std::string text;
  };
  static std::map<std::string, CachedSettings> cache;
  CachedSettings& one = cache[file];
  if (one.seen != files_changed()) {
    one.text = read_text(file), one.seen = files_changed();
  }
  return one.text;
}

// Parses `text` into `doc`. Returns true if it is a viewer settings file: a
// JSON object with a "view" object and no "layers" (an After Effects file has
// layers).
// The text is first adjusted to what Filament's own writer produces and its
// reader accepts (jsmn, not strict, numbers by strtof): a comma before a
// closing brace (its agxToneMapper), none after a list (its
// cascadeSplitPositions), a color space written bare ("colorspace":
// Rec709-sRGB-D65), and a fog that never ends written as inf (writeJson in
// Settings.cpp).
bool viewer_read(std::string text, rapidjson::Document& doc) {
  // Replaces every occurrence of `was` in the text with `as`.
  const auto say = [&](const std::string& was, const std::string& as) {
    for (size_t at = text.find(was); at != std::string::npos;
         at = text.find(was, at + as.size()))
      text.replace(at, was.size(), as);
  };
  for (const char* bare : {"Rec709-sRGB-D65", "Rec709-Linear-D65"})
    say(std::string(": ") + bare, std::string(": \"") + bare + "\"");
  say(": inf", ": Infinity"), say(": -inf", ": -Infinity"),
      say("]\n\"", "],\n\"");
  constexpr unsigned loose =
      rapidjson::kParseTrailingCommasFlag | rapidjson::kParseNanAndInfFlag;
  return !doc.Parse<loose>(text.c_str()).HasParseError() && doc.IsObject() &&
         doc.HasMember("view") && doc["view"].IsObject() &&
         !doc.HasMember("layers");
}
}  // namespace

bool viewer_is(const std::string& file) {
  rapidjson::Document doc;
  return viewer_read(viewer_text(file), doc);
}

namespace {
// Appends to `parameters` one parameter for each boolean, number, or array of
// up to four numbers found under `v`, descending through objects. `at` is the
// JSON Pointer of `v` in the file, starting with "/view". Each parameter's
// `words` is "viewer <JSON Pointer> <index of the number in its array, or -1
// for a single value>". Other values, such as strings and longer arrays, are
// skipped.
void viewer_walk(const rapidjson::Value& v, const std::string& at,
                 std::vector<ScriptParameter>& parameters) {
  if (v.IsObject()) {
    for (auto& m : v.GetObject())
      viewer_walk(m.value, at + "/" + m.name.GetString(), parameters);
    return;
  }
  // Drop the leading "/view/" from the name.
  std::string name = at.substr(6), label = name;
  for (char& c : name)
    if (c == '/') c = '_';
  for (char& c : label)
    if (c == '/') c = ' ';
  if (v.IsBool()) {
    ScriptParameter one;
    one.kind = "check", one.name = name, one.label = label,
    one.usual = v.GetBool() ? 1 : 0, one.words = "viewer " + at + " -1";
    parameters.push_back(one);
    return;
  }
  std::vector<double> n;
  if (v.IsNumber() && std::isfinite(v.GetDouble()))
    n.push_back(v.GetDouble());
  else if (v.IsArray() && v.Size() <= 4)
    for (auto& e : v.GetArray()) {
      if (!e.IsNumber() || !std::isfinite(e.GetDouble())) return;
      n.push_back(e.GetDouble());
    }
  static const char* const xyzw[] = {"x", "y", "z", "w"};
  const bool folded = v.IsArray() && n.size() >= 2;
  for (size_t i = 0; i < n.size(); ++i) {
    ScriptParameter one;
    one.kind = "track";
    one.name = v.IsArray() ? name + "_" + xyzw[i] : name;
    one.label = v.IsArray() ? xyzw[i] : label;
    one.usual = n[i];
    // The range follows the rule of lottie_slots.h for a value with no stated
    // range.
    one.low = n[i] < 0 ? 4 * n[i] : 0,
    one.high = std::max(1.0, 4 * std::fabs(n[i]));
    one.step = 0.001;
    if (folded) one.group = label;
    one.words =
        "viewer " + at + " " + std::to_string(v.IsArray() ? (int)i : -1);
    parameters.push_back(one);
  }
}
}  // namespace

std::vector<ScriptParameter> viewer_parameters(const std::string& file) {
  std::vector<ScriptParameter> parameters;
  rapidjson::Document doc;
  if (viewer_read(viewer_text(file), doc))
    viewer_walk(doc["view"], "/view", parameters);
  return parameters;
}

std::string viewer_said(const std::string& file,
                        const std::vector<ScriptParameter>& parameters,
                        const std::function<double(size_t)>& now) {
  struct CachedDoc {
    int seen = -1;
    bool ok = false;
    rapidjson::Document doc;
  };
  static std::mutex cacheLock;
  static std::map<std::string, CachedDoc> docCache;
  std::lock_guard<std::mutex> hold(cacheLock);
  CachedDoc& entry = docCache[file];
  if (entry.seen != files_changed()) {
    entry.seen = files_changed();
    rapidjson::Document().Swap(entry.doc);
    entry.ok = viewer_read(viewer_text(file), entry.doc);
  }
  if (!entry.ok) return "";
  for (size_t k = 0; k < parameters.size(); ++k) {
    std::istringstream words(parameters[k].words);
    std::string viewer, at;
    int i = -1;
    words >> viewer >> at >> i;
    rapidjson::Value* v = rapidjson::Pointer(at.c_str()).Get(entry.doc);
    if (!v) continue;
    const double val = now(k);
    if (!std::isfinite(val)) continue;
    if (v->IsBool())
      v->SetBool(val > 0.5);
    else if (v->IsNumber() && i < 0)
      v->SetDouble(val);
    else if (v->IsArray() && i >= 0 && i < (int)v->Size())
      (*v)[i].SetDouble(val);
  }
  rapidjson::StringBuffer out;
  // Infinity is written as such, because strtof reads it.
  rapidjson::Writer<rapidjson::StringBuffer, rapidjson::UTF8<>,
                    rapidjson::UTF8<>, rapidjson::CrtAllocator,
                    rapidjson::kWriteNanAndInfFlag>
      write(out);
  entry.doc.Accept(write);
  return out.GetString();
}

const filament::ToneMapper* viewer_tone_mapper(const std::string& name) {
  static filament::PBRNeutralToneMapper pbrNeutral;
  static filament::AgxToneMapper agxNone(
      filament::AgxToneMapper::AgxLook::NONE);
  static filament::AgxToneMapper agxPunchy(
      filament::AgxToneMapper::AgxLook::PUNCHY);
  static filament::ACESToneMapper aces;
  static filament::LinearToneMapper linear;
  if (name == "linear") return &linear;
  if (name == "agx") return &agxNone;
  if (name == "agx_punchy") return &agxPunchy;
  if (name == "aces") return &aces;
  return &pbrNeutral;
}

void viewer_apply_view(filament::View* view,
                       const std::vector<std::string>& told,
                       bool* shadowOverride, bool* dofOverride) {
  if (!view || told.empty()) return;
  filament::viewer::Settings in;
  in.view.antiAliasing = view->getAntiAliasing();
  in.view.dithering = view->getDithering();
  in.view.shadowType = view->getShadowType();
  in.view.bloom = view->getBloomOptions();
  in.view.vignette = view->getVignetteOptions();
  in.view.fog = view->getFogOptions();
  in.view.ssao = view->getAmbientOcclusionOptions();
  in.view.screenSpaceReflections = view->getScreenSpaceReflectionsOptions();
  in.view.dof = view->getDepthOfFieldOptions();
  in.view.taa = view->getTemporalAntiAliasingOptions();
  in.view.msaa = view->getMultiSampleAntiAliasingOptions();
  in.view.vsmShadowOptions = view->getVsmShadowOptions();
  in.view.guardBand = view->getGuardBandOptions();
  in.view.renderQuality = view->getRenderQuality();
  filament::viewer::JsonSerializer read;
  for (const std::string& t : told) {
    read.readJson(t.c_str(), t.size(), &in);
    if (shadowOverride && t.find("\"shadowType\"") != std::string::npos)
      *shadowOverride = true;
    if (dofOverride && t.find("\"dof\"") != std::string::npos)
      *dofOverride = true;
  }
  view->setAntiAliasing(in.view.antiAliasing);
  view->setDithering(in.view.dithering);
  view->setShadowType(in.view.shadowType);
  view->setBloomOptions(in.view.bloom);
  view->setVignetteOptions(in.view.vignette);
  view->setFogOptions(in.view.fog);
  view->setAmbientOcclusionOptions(in.view.ssao);
  view->setScreenSpaceReflectionsOptions(in.view.screenSpaceReflections);
  view->setDepthOfFieldOptions(in.view.dof);
  view->setTemporalAntiAliasingOptions(in.view.taa);
  view->setMultiSampleAntiAliasingOptions(in.view.msaa);
  view->setVsmShadowOptions(in.view.vsmShadowOptions);
  view->setGuardBandOptions(in.view.guardBand);
  view->setRenderQuality(in.view.renderQuality);
}

}  // namespace motolii
