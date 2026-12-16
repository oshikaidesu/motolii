#include "document/evaluate/passes/evaluate_lights.h"

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <sqlite3.h>
#include <utils/Entity.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <filesystem>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "base/color.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/value_at.h"
#include "shelf/shelf_folders.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::IndirectLight;
using filament::Scene;

namespace {

long long cached_hdr_mtime(const std::string& path) {
  struct Entry {
    int gen = -1;
    std::chrono::steady_clock::time_point checked{};
    long long stamp = 0;
  };
  static std::mutex mu;
  static std::unordered_map<std::string, Entry> cache;
  const int gen = files_changed().load(std::memory_order_acquire);
  const auto now = std::chrono::steady_clock::now();
  {
    std::lock_guard<std::mutex> lock(mu);
    if (const auto it = cache.find(path);
        it != cache.end() && it->second.gen == gen &&
        now - it->second.checked < std::chrono::milliseconds(250)) {
      return it->second.stamp;
    }
  }
  std::error_code ec;
  const auto mt = std::filesystem::last_write_time(path, ec);
  const long long stamp = ec ? 0LL : (long long)mt.time_since_epoch().count();
  std::lock_guard<std::mutex> lock(mu);
  if (cache.size() > 256) cache.clear();
  cache[path] = {gen, now, stamp};
  return stamp;
}

// Resolves a per-object environment map for an offscreen layer/group scene.
// Returns nullptr when the layer chooses to inherit the stage's environment.
IndirectLight* layer_own_environment(Doc& d, Stage& s, int layer, double now) {
  std::string rawHdr = doc_resolve_file(d, doc_word(d, layer, "hdr_file"));
  std::string rawRoom = doc_word(d, layer, "room");
  if (rawHdr.empty() && rawRoom.empty()) return nullptr;

  auto resolveFile = [&](const std::string& raw) -> std::string {
    if (raw.empty()) return "";
    std::filesystem::path p(raw);
    if (p.is_relative() && d.file) {
      if (const char* db = sqlite3_db_filename(d.file, "main"); db && *db)
        p = std::filesystem::path(db).parent_path() / p;
    }
    return p.generic_string();
  };

  const std::string hdrFile = resolveFile(rawHdr);

  const float baseLight = d.look.roomLight > 0.f ? d.look.roomLight : 30000.f;
  IndirectLight* ibl = nullptr;
  if (!hdrFile.empty()) {
    const std::string key =
        "layer:" + std::to_string(layer) + ":hdr:" + hdrFile + "@" +
        std::to_string(cached_hdr_mtime(hdrFile));
    auto it = d.look.hdrRooms.find(key);
    if (it == d.look.hdrRooms.end()) {
      HdrRoom hr;
      if (hdr_room(s, hdrFile.c_str(), baseLight, &hr, HdrRoomOptions{}))
        it = d.look.hdrRooms.emplace(key, hr).first;
    }
    if (it != d.look.hdrRooms.end()) ibl = it->second.light;
  } else {
    const std::string roomName =
        rawRoom == "studio_small_02_2k" ? "small_studio" : rawRoom;
    const std::string ktx = "out/" + roomName + "/" + roomName + "_ibl.ktx";
    const std::string cacheKey =
        "layer:" + std::to_string(layer) + ":room:" + roomName;
    ibl = room_light(s, ktx.c_str(), baseLight, cacheKey.c_str());
  }
  if (ibl) {
    IndirectLight* prev = stage_scene_get_ibl(s.scene);
    stage_scene_set_ibl(s.scene, ibl);
    stage_set_indirect_light_params(
        s,
        baseLight * 0.48f *
            (float)doc_number(d, layer, "environment", now, 1.0),
        (float)(doc_number(d, layer, "environment_rotate", now, 0.0) *
                (double)TAU / 360.0));
    stage_scene_set_ibl(s.scene, prev);
  }
  return ibl;
}

}  // namespace

// Keep shadow filtering continuous across shadow_softness 0 -> eps by using
// PCSS whenever any active light casts shadows (no PCF <-> PCSS pop at 0).
void evaluate_shadow_type(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  if (s.viewerShadowOverride) return;
  const std::vector<EvaluatedLayer>& lies = evaluation.lies;
  bool anyShadow = false;
  for (const EvaluatedLayer& one : lies)
    anyShadow = anyShadow ||
                (one.on && !one.shown->light.isNull() &&
                 doc_number(d, one.layer, "shadows", evaluation.now, 0) > 0.5);
  stage_view_set_shadow_pcss(s.view, anyShadow);
}

// The lights. Each is in every scene of the stage while it is on, where it
// is, shining in the direction it is turned, as strong as it is now. An
// intensity of 1 is as bright as the stage's own light.
void evaluate_lights(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  const std::vector<EvaluatedLayer>& lies = evaluation.lies;
  // First sync all layer light entities against `s.scene` and update live
  // transforms, intensities, colors, and cones in one pass.
  for (const EvaluatedLayer& one : lies) {
    const utils::Entity e = one.shown->light;
    if (e.isNull()) continue;
    if (one.on) {
      if (!stage_scene_has(s.scene, e)) stage_scene_add(s.scene, e);
    } else {
      stage_scene_remove(s.scene, e);
    }
    if (!one.on) continue;
    const std::string lfile = doc_word(d, one.layer, "file");
    const bool isSun = lfile == "sun";
    const bool isSpot = lfile == "spot";
    DocBuildTrackScope used_track(d.build_track, one.layer, nullptr,
                                  &one.shown->used);
    one.shown->eval_used = true;
    // Pass member=true so scripts attached to a Light layer drive its pose.
    const math::mat4 place = doc_place(d, one.layer, now, 0, 0, true);
    StageLightState st;
    st.position = math::float3((place * math::double4{0, 0, 0, 1}).xyz);
    st.direction =
        normalize(math::float3((place * math::double4{0, 0, -1, 0}).xyz));
    const std::string fill = doc_word_at(d, one.layer, "fill", now);
    float rgba[4] = {1.f, 1.f, 1.f, 1.f};
    if (!fill.empty()) parse_hex_rgba(fill, rgba);
    st.color = math::float3{srgb_to_linear_channel(rgba[0]),
                            srgb_to_linear_channel(rgba[1]),
                            srgb_to_linear_channel(rgba[2])};
    st.colorLinear = true;
    st.intensity = (float)doc_number(d, one.layer, "intensity", now, 1);
    if (!isSun)
      st.falloff = (float)doc_number(d, one.layer, "falloff", now, 10);
    st.castShadows = doc_number(d, one.layer, "shadows", now, 0) > 0.5;
    st.shadowSoftness =
        (float)doc_number(d, one.layer, "shadow_softness", now, 0);
    st.contactShadows =
        doc_number(d, one.layer, "contact_shadows", now, 0) > 0.5;
    st.lightGroup =
        (int)std::lround(doc_number(d, one.layer, "light_group", now, 0));
    if (isSun) {
      st.sunAngularDeg =
          (float)doc_number(d, one.layer, "sun_size", now, 1.09);
      st.sunHalo = (float)doc_number(d, one.layer, "sun_halo", now, 10);
    }
    if (isSpot)
      st.spotConeDeg = (float)doc_number(d, one.layer, "cone", now, 30);
    stage_update_light(s, e, st);
  }
  // Then synchronize the up-to-date stage lights and per-layer IBL into every
  // offscreen layerFx scene once (eliminating the previous 2-pass stale sync).
  for (const auto& [layer, fx] : d.effects.layerFx) {
    Scene* fxScene = stage_view_get_scene(fx.view);
    if (!fxScene) continue;
    IndirectLight* ownIbl = layer_own_environment(d, s, layer, now);
    const bool share =
        doc_number(d, layer, "use_scene_lights", now, 1.0) >= 0.5;
    stage_sync_scene_lights(s, fxScene, ownIbl, share);
  }
}

void doc_copy_stage_lights(Stage& s, Scene* into) {
  stage_copy_scene_lights(s, into);
}

}  // namespace motolii
