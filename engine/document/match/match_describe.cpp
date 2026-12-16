#include "document/match/match_describe.h"

#include <cmath>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <string>
#include <system_error>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "document/card_table.h"
#include "document/cards.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/match/match_video.h"
#include "document/match/rebuild.h"
#include "shelf/shelf_folders.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace {

// Flat layers evaluate metallic/roughness/reflectance live without rebuild.
bool doc_sheet_told(Doc& d, int layer, const std::string& name) {
  return doc_among("metallic roughness reflectance", name.c_str()) &&
         doc_word(d, layer, "kind") != "solid";
}

const std::unordered_set<std::string>& making_prop_set() {
  static const std::unordered_set<std::string> kSet = [] {
    std::unordered_set<std::string> s;
    const char* p = doc_making;
    while (*p) {
      const char* q = std::strchr(p, '\'');
      if (!q) break;
      const char* e = std::strchr(q + 1, '\'');
      if (!e) break;
      s.emplace(q + 1, (size_t)(e - (q + 1)));
      p = e + 1;
    }
    return s;
  }();
  return kSet;
}

bool ends_with(const std::string& s, const char* suffix, size_t len) {
  return s.size() >= len && s.compare(s.size() - len, len, suffix) == 0;
}

bool is_told_property(const std::string& name, bool nonSolidKind) {
  if (nonSolidKind && (name == "metallic" || name == "roughness" ||
                       name == "reflectance"))
    return false;
  if (making_prop_set().count(name)) return true;
  if (name.find(":stroke") != std::string::npos &&
      !ends_with(name, ":stroke_width", 13))
    return true;
  if (ends_with(name, ":cap", 4) || ends_with(name, ":join", 5)) return true;
  if (name.find(":dash") != std::string::npos) return true;
  return false;
}

long long cached_glb_mtime(const std::string& file) {
  static std::mutex mu;
  static std::unordered_map<std::string, std::pair<int, long long>> cache;
  const int gen = files_changed().load(std::memory_order_acquire);
  {
    std::lock_guard<std::mutex> lock(mu);
    if (const auto it = cache.find(file);
        it != cache.end() && it->second.first == gen)
      return it->second.second;
  }
  std::error_code wrong;
  const long long stamp =
      (long long)std::filesystem::last_write_time(file, wrong)
          .time_since_epoch()
          .count();
  std::lock_guard<std::mutex> lock(mu);
  if (cache.size() > 256) cache.clear();
  cache[file] = {gen, stamp};
  return stamp;
}

void told_properties(Rebuild& rebuild) {
  Doc& d = rebuild.d;
  std::map<int, std::string>& told = rebuild.told;
  doc_core_refresh(d);
  for (const auto& [lid, _] : d.core.layers()) {
    if (lid <= 0) continue;
    const core::Layer* l = doc_core_committed_layer(d, lid);
    if (!l) continue;
    bool nonSolidKind = false;
    if (const auto k = l->properties.find("kind");
        k != l->properties.end() && k->second.hasWord &&
        k->second.word != "solid")
      nonSolidKind = true;
    std::string out;
    for (const auto& [name, prop] : l->properties) {
      if ((!prop.hasWord && !prop.hasNumeric) ||
          !is_told_property(name, nonSolidKind))
        continue;
      if (prop.hasWord) {
        if (!out.empty()) out.push_back(' ');
        out += name + "=" + prop.word;
      } else {
        for (size_t i = 0; i < prop.key_count(); ++i) {
          if (!out.empty()) out.push_back(' ');
          char buf[64];
          std::snprintf(buf, sizeof(buf), "%.17g", prop.key_value(i));
          out += name + "=" + buf;
        }
      }
    }
    if (!out.empty()) told[lid] = std::move(out);
  }
}

void told_blend_modes_alike(Rebuild& rebuild) {
  // Unlit layers run all blend modes in blend_way.glsl (zero rebuild on switch);
  // PBR-lit sheets still use dedicated flat_lit_{add,multiply,screen} hardware variants.
  for (auto& [layer, of] : rebuild.told)
    if (const size_t at = of.find("blend="); at != std::string::npos) {
      const size_t end = of.find(' ', at);
      const size_t len = (end == std::string::npos ? of.size() : end) - at - 6;
      const std::string val = of.substr(at + 6, len);
      const bool litHardware =
          of.find(" lit") != std::string::npos &&
          (val == "add" || val == "multiply" || val == "screen");
      if (!litHardware && (val == "normal" || doc_blend_way(val)))
        of.replace(at + 6, len, "*");
    }
}

void told_files_written(Rebuild& rebuild) {
  Doc& d = rebuild.d;
  for (auto& [layer, of] : rebuild.told) {
    if (of.find("kind=image") != std::string::npos)
      if (const std::string file = doc_word(d, layer, "file");
          std::filesystem::path(file).extension() == ".js")
        of += " written=" + std::to_string(doc_sketch_written(d, file));
    if (of.find("kind=solid") != std::string::npos)
      if (const std::string file = doc_word(d, layer, "file");
          std::filesystem::path(file).extension() == ".glb")
        of += " written=" + std::to_string(cached_glb_mtime(file));
  }
}

void told_effects(Rebuild& rebuild) {
  Doc& d = rebuild.d;
  Stage& s = rebuild.s;
  bool hasLight = false;
  for (const int t : doc_laid(d))
    if (doc_word_ref(d, t, "kind") == "light") {
      hasLight = true;
      break;
    }
  for (auto& [layer, of] : rebuild.told) {
    if (doc_on(d, layer, "mosh")) of += " moshed=" + doc_mosh(d, layer);
    if (doc_extruded(d, layer, s.now)) of += " deep";
    if (doc_bevel(d, layer, s.now)) of += " bevel";
    const std::string& kind = doc_word_ref(d, layer, "kind");
    const std::string& space = doc_word_ref(d, layer, "space");
    if (hasLight && doc_among("video text image shape", kind.c_str()) &&
        (space == "3d" || space == "2.5d"))
      of += " lit";
    if (of.find("kind=text") != std::string::npos) {
      of += " shown=" + doc_text_shown(d, layer, s.now);
      of += " styles=" + doc_text_styles_shown(d, layer, s.now);
    }
    if (of.find("kind=image") != std::string::npos &&
        !doc_keys_of(d, layer, "cel").at.empty())
      of += " cel=" + std::to_string(std::llround(doc_cel(d, layer, s.now)));
    if ((of.find("kind=shape") != std::string::npos ||
         of.find("kind=text") != std::string::npos) &&
        doc_number(d, layer, "stroke_width", s.now, 0) > 0.0)
      of += " edged";
    of += " order=" + doc_fx_join(doc_fx_list(d, layer));
  }
}

void told_held_values(Rebuild& rebuild) {
  Doc& d = rebuild.d;
  std::map<int, std::string>& told = rebuild.told;
  const auto applyHeld = [&](int lid, const std::map<std::string, double>& tried,
                             const std::map<std::string, std::string>& said) {
    const auto held = told.find(lid);
    if (held == told.end()) return;
    for (const auto& [name, is] : said)
      if (name[0] != ' ') held->second += " " + name + "~" + is;
    for (const auto& [name, is] : tried)
      if (doc_is_making(name) && !doc_sheet_told(d, lid, doc_prop_base(name)))
        held->second += " " + name + "~" + std::to_string(is);
  };
  if (d.held.layer >= 0) applyHeld(d.held.layer, d.held.tried, d.held.said);
  for (const auto& p : d.held.peers) applyHeld(p.layer, p.tried, p.said);
}

}  // namespace

void match_describe_layers(Rebuild& rebuild) {
  told_properties(rebuild);
  told_files_written(rebuild);
  told_effects(rebuild);
  told_blend_modes_alike(rebuild);
  told_held_values(rebuild);
}

}  // namespace motolii
