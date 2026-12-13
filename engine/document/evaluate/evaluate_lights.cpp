#include "document/evaluate/evaluate_lights.h"

#include <filament/IndirectLight.h>
#include <filament/LightManager.h>
#include <math/mat3.h>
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
#include "stage/canvas/canvas_renderables.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::IndirectLight;
using filament::LightManager;
using filament::Scene;
using filament::View;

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
  std::string rawHdr = doc_word(d, layer, "hdr_file");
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
    const std::string ktx = "out/" + rawRoom + "/" + rawRoom + "_ibl.ktx";
    const std::string cacheKey =
        "layer:" + std::to_string(layer) + ":room:" + rawRoom;
    ibl = room_light(s, ktx.c_str(), baseLight, cacheKey.c_str());
  }
  if (ibl) {
    ibl->setIntensity(baseLight * 0.48f *
                      (float)doc_number(d, layer, "environment", now, 1.0));
    ibl->setRotation(math::mat3f::rotation(
        (float)(doc_number(d, layer, "environment_rotate", now, 0.0) *
                (double)TAU / 360.0),
        math::float3{0, 1, 0}));
  }
  return ibl;
}

}  // namespace

// Soft shadows, Filament's PCSS, are used on the stage's own view while any
// light that is on asks for them. Otherwise crisp shadows are used.
void evaluate_shadow_type(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  if (s.viewerShadowOverride) return;
  const std::vector<EvaluatedLayer>& lies = evaluation.lies;
  bool soft = false;
  for (const EvaluatedLayer& one : lies)
    soft = soft || (one.on && !one.shown->light.isNull() &&
                    doc_number(d, one.layer, "shadow_softness", evaluation.now,
                               0) > 0.0);
  s.view->setShadowType(soft ? View::ShadowType::PCSS : View::ShadowType::PCF);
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
    one.on ? (s.scene->hasEntity(e) ? void() : s.scene->addEntity(e))
           : s.scene->remove(e);
    if (!one.on) continue;
    DocBuildTrackScope used_track(d.build_track, one.layer, nullptr,
                                  &one.shown->used);
    one.shown->eval_used = true;
    auto& lights = s.engine->getLightManager();
    const auto it = lights.getInstance(e);
    // Pass member=true so scripts attached to a Light layer drive its pose.
    const math::mat4 place = doc_place(d, one.layer, now, 0, 0, true);
    lights.setPosition(it,
                       math::float3((place * math::double4{0, 0, 0, 1}).xyz));
    lights.setDirection(
        it, normalize(math::float3((place * math::double4{0, 0, -1, 0}).xyz)));
    const std::string fill = doc_word_at(d, one.layer, "fill", now);
    float rgba[4] = {1.f, 1.f, 1.f, 1.f};
    if (!fill.empty()) parse_hex_rgba(fill, rgba);
    lights.setColor(
        it, canvas_srgb_to_linear(math::float3{rgba[0], rgba[1], rgba[2]}));
    const auto ltype = lights.getType(it);
    const float strong = (float)doc_number(d, one.layer, "intensity", now, 1);
    // A sun light is in lux, like the stage's own light. Other lights are in
    // candela, chosen so that at six units, where the stage's own camera
    // stands, they are as bright as that light.
    if (ltype == LightManager::Type::SUN)
      lights.setIntensity(it, 42000.f * strong);
    else {
      lights.setIntensityCandela(it, 42000.f * 36.f * strong);
      lights.setFalloff(it, (float)doc_number(d, one.layer, "falloff", now, 10));
    }
    const bool castShadows = doc_number(d, one.layer, "shadows", now, 0) > 0.5;
    if (lights.isShadowCaster(it) != castShadows)
      lights.setShadowCaster(it, castShadows);
    const float soft = (float)doc_number(d, one.layer, "shadow_softness", now, 0);
    const bool contact =
        doc_number(d, one.layer, "contact_shadows", now, 0) > 0.5;
    const float bulb =
        soft > 0.f ? (ltype == LightManager::Type::SUN ? 0.05f * soft
                                                       : 0.5f * soft)
                   : -1.f;
    const LightManager::ShadowOptions& curShade = lights.getShadowOptions(it);
    if (curShade.screenSpaceContactShadows != contact ||
        std::fabs(curShade.shadowBulbRadius - bulb) > 1e-4f) {
      LightManager::ShadowOptions nextShade = curShade;
      nextShade.mapSize = 2048;
      nextShade.screenSpaceContactShadows = contact;
      nextShade.shadowBulbRadius = bulb;
      lights.setShadowOptions(it, nextShade);
    }
    const int group =
        std::clamp((int)std::lround(doc_number(d, one.layer, "light_group", now, 0)),
                   0, 7);
    lights.setLightChannel(it, 0, group == 0);
    for (unsigned ch = 1; ch <= 7; ++ch)
      lights.setLightChannel(it, ch, (int)ch == group);
    if (ltype == LightManager::Type::SUN)
      lights.setSunAngularRadius(
          it, (float)doc_number(d, one.layer, "sun_size", now, 1.09) / 2.f),
          lights.setSunHaloSize(
              it, (float)doc_number(d, one.layer, "sun_halo", now, 10));
    if (ltype == LightManager::Type::FOCUSED_SPOT) {
      const float cone = (float)(doc_number(d, one.layer, "cone", now, 30) *
                                 (double)TAU / 360.0);
      lights.setSpotLightCone(it, 0.8f * cone, cone);
    }
  }
  // Then synchronize the up-to-date stage lights and per-layer IBL into every
  // offscreen layerFx scene once (eliminating the previous 2-pass stale sync).
  std::vector<utils::Entity> stageLights;
  s.scene->forEach([&](utils::Entity e) {
    if (s.engine->getLightManager().hasComponent(e)) stageLights.push_back(e);
  });
  for (const auto& [layer, fx] : d.effects.layerFx) {
    if (!fx.view || !fx.view->getScene()) continue;
    Scene* sc = fx.view->getScene();
    IndirectLight* ownIbl = layer_own_environment(d, s, layer, now);
    sc->setIndirectLight(ownIbl ? ownIbl : s.scene->getIndirectLight());
    const bool share =
        doc_number(d, layer, "use_scene_lights", now, 1.0) >= 0.5;
    std::vector<utils::Entity> existing;
    sc->forEach([&](utils::Entity e) {
      if (s.engine->getLightManager().hasComponent(e)) existing.push_back(e);
    });
    for (utils::Entity le : existing) {
      const bool keep = share && std::find(stageLights.begin(),
                                           stageLights.end(),
                                           le) != stageLights.end();
      if (!keep) sc->remove(le);
    }
    if (share) {
      for (utils::Entity le : stageLights)
        if (!sc->hasEntity(le)) sc->addEntity(le);
    }
  }
}

void doc_copy_stage_lights(Stage& s, Scene* into) {
  s.scene->forEach([&](utils::Entity e) {
    if (s.engine->getLightManager().hasComponent(e)) into->addEntity(e);
  });
}

}  // namespace motolii
