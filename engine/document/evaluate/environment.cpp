// Stage look and environment evaluation: color grading, IBL rooms, skybox,
// backdrop ramps/images, and stage-level screen effects.
#include "document/evaluate/camera.h"

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <sqlite3.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <mutex>
#include <sstream>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "base/color.h"
#include "base/file_read.h"
#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/scripts.h"
#include "shelf/fx_entry.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/effects/viewer_settings.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::Skybox;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

// Throttle stat() to 250ms per files_changed() generation.
long long cached_file_mtime(const std::string& path) {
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

std::string env_word_on(Doc& d, int envLayer, const char* name) {
  const std::string w = doc_word(d, envLayer, name);
  return (w.empty() && envLayer > 0) ? doc_word(d, 0, name) : w;
}

double env_number_on(Doc& d, int envLayer, const char* name, double now,
                     double def) {
  return envLayer > 0
             ? doc_number(d, envLayer, name, now, doc_number(d, 0, name, now, def))
             : doc_number(d, 0, name, now, def);
}

std::string canonical_room_name(const std::string& raw) {
  if (raw.empty()) return "lightroom";
  if (raw == "studio_small_02_2k") return "small_studio";
  return raw;
}

std::string resolve_doc_path(Doc& d, const std::string& raw) {
  if (raw.empty()) return "";
  std::filesystem::path p(raw);
  if (p.is_relative() && d.file)
    if (const char* db = sqlite3_db_filename(d.file, "main"); db && *db)
      p = std::filesystem::path(db).parent_path() / p;
  return p.generic_string();
}

void sync_look_grading_and_view(Doc& d, int envLayer) {
  Stage& s = *d.stage;
  std::vector<std::string> told;
  if (!d.look.jsonHoldersValid) {
    d.look.jsonHolders = {0};
    doc_core_refresh(d);
    for (const auto& [lid, _] : d.core.layers()) {
      const core::Layer* l = lid > 0 ? doc_core_committed_layer(d, lid) : nullptr;
      if (!l) continue;
      if (const auto fxIt = l->properties.find("fx");
          fxIt != l->properties.end() && fxIt->second.hasWord &&
          fxIt->second.word.find(".json") != std::string::npos)
        d.look.jsonHolders.push_back(lid);
    }
    std::sort(d.look.jsonHolders.begin() + 1, d.look.jsonHolders.end());
    d.look.jsonHoldersValid = true;
  }
  for (const int h : d.look.jsonHolders) {
    if (h > 0 && (doc_word(d, h, "kind") != "environment" ||
                  !doc_layer_active_at(d, h, s.now)))
      continue;
    for (const std::string& file :
         h == 0 ? script_files(doc_word(d, 0, "script"))
                : doc_fx_list(d, h, true))
      if (DocScript* sc = doc_script_of(d, file); sc && sc->viewer)
        told.push_back(viewer_said(file, sc->parameters, [&](size_t k) {
          return doc_number(d, h, sc->names[k].c_str(), s.now,
                            sc->parameters[k].usual);
        }));
  }
  const bool theirs = std::any_of(told.begin(), told.end(), [](const std::string& t) {
    return t.find("\"colorGrading\"") != std::string::npos;
  });
  std::string tmWord = env_word_on(d, envLayer, "tone_mapping");
  if (tmWord.empty()) tmWord = "pbr_neutral";
  std::string key = theirs ? "json:" : "tm:" + tmWord;
  if (theirs)
    for (const std::string& t : told) key += t;
  if (d.look.graded != key) {
    d.look.stageIsPbrNeutral = stage_apply_color_grading(s, tmWord, told);
    d.look.graded = key;
  }
  stage_set_tone_keep(s, d.look.stageIsPbrNeutral ? 1.f : 0.f);
  if (!d.look.viewInit || d.look.viewApplied != told) {
    stage_apply_view_options(s, told);
    d.look.viewApplied = told;
    d.look.viewInit = true;
  }
}

void sync_look_room_ibl(Doc& d, int envLayer, const std::string& hdrFile,
                        const std::string& which) {
  Stage& s = *d.stage;
  if (d.look.roomLight <= 0.f)
    d.look.roomLight = stage_indirect_light_intensity(s);
  const std::string roomKey =
      hdrFile.empty() ? which
                      : "hdr:" + hdrFile + "@" +
                            std::to_string(cached_file_mtime(hdrFile));
  if (roomKey != d.look.roomIs) {
    auto& made = d.look.rooms;
    if (!d.look.roomIs.empty() || made.empty())
      made.emplace(d.look.roomIs.empty() ? "lightroom" : d.look.roomIs,
                   stage_scene_get_ibl(s.scene));
    if (!hdrFile.empty()) {
      auto it = d.look.hdrRooms.find(roomKey);
      if (it == d.look.hdrRooms.end()) {
        HdrRoom hr;
        if (hdr_room(s, hdrFile.c_str(), d.look.roomLight, &hr, HdrRoomOptions{})) {
          it = d.look.hdrRooms.emplace(roomKey, hr).first;
          made[roomKey] = hr.light;
          d.look.skies[roomKey] = hr.sky;
        }
      }
      if (it != d.look.hdrRooms.end() && it->second.light)
        stage_scene_set_ibl(s.scene, it->second.light);
    } else if (const auto found = made.find(roomKey); found != made.end()) {
      stage_scene_set_ibl(s.scene, found->second);
    } else if (room(s, ("out/" + which + "/" + which + "_ibl.ktx").c_str(),
                    d.look.roomLight)) {
      made[roomKey] = stage_scene_get_ibl(s.scene);
    }
    d.look.roomIs = roomKey;
  }
  if (stage_scene_get_ibl(s.scene))
    stage_set_indirect_light_params(
        s,
        d.look.roomLight * 0.48f *
            (float)env_number_on(d, envLayer, "environment", s.now, 1.0),
        (float)(env_number_on(d, envLayer, "environment_rotate", s.now, 0.0) *
                (double)TAU / 360.0));
}

void sync_look_screen_fx(Doc& d) {
  Stage& s = *d.stage;
  d.effects.screen.sounds = [&d](const std::string& file, const std::string& name,
                                 bool fft, int wide) {
    return doc_sound_now(d, 0, file, name, fft, wide);
  };
  d.effects.screen.words = [&d](const std::string& file, const std::string& name,
                                const std::string& def) {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const std::string key =
        doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
    std::string stored;
    return doc_word_stored(d, 0, key.c_str(), stored) ? stored : def;
  };
  d.effects.screen.compH = (uint32_t)std::lround(std::max(1.0, doc_comp_high(d)));
  stage_effects(
      s, d.effects.screen, doc_word(d, 0, "script"),
      [&d](const std::string& file, const std::string& name, double usual) {
        // Runs mid-draw without d.lock held.
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        if (name == "clip_time") return d.stage->now;
        if (name == "clip_length") return doc_seconds(d);
        const std::string srcPath = fx_entry_path(file);
        const std::string paramKey =
            doc_screen_parameter(srcPath, name, fx_entry_id(file));
        static const char* const mice[] = {"pointer", "center", "mouse", "point"};
        const core::Property* explicitProp =
            doc_core_prop(d, 0, std::string_view(paramKey));
        if (const int t = (int)doc_number(d, 0, "follow", 0, 0);
            (!explicitProp || !explicitProp->hasNumeric) && t > 0 &&
            name.size() > 2 && name[name.size() - 2] == '_')
          for (const char* mouse : mice)
            if (name.compare(0, name.size() - 2, mouse) == 0) {
              double frame[8];
              if (!doc_knows(d, t, nullptr, nullptr, nullptr, false) ||
                  !doc_frame(d, t, d.stage->now, frame))
                break;
              const bool across = name.back() == 'x';
              const StageSpace sp = stage_space(*d.stage);
              const double at = across ? frame[0] / sp.w : frame[1] / sp.h;
              return !strcmp(mouse, "pointer")
                         ? (across ? 2.0 * at - 1.0 : 1.0 - 2.0 * at)
                         : at;
            }
        if (const std::string chosen = doc_word(d, 0, paramKey.c_str());
            !chosen.empty())
          if (const DocScript* sc = doc_script_of(d, srcPath))
            for (const ScriptParameter& sp : sc->parameters) {
              if (sp.name != name || sp.kind != "select" || sp.words.empty())
                continue;
              std::istringstream ws(sp.words);
              std::string tok;
              for (int idx = 0; ws >> tok; ++idx)
                if (tok == chosen) return (double)idx;
              break;
            }
        return doc_number(d, 0, paramKey.c_str(), d.stage->now, usual);
      },
      [&d](const std::string& file, const std::string& name) -> WGPUTexture {
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        const std::string key =
            doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
        return doc_layer_picture_wgpu(
            d, (int)std::lround(doc_number(d, 0, key.c_str(), d.stage->now, 0)));
      });
}

void drop_flat_backdrop(Doc& d) {
  if (d.look.backdrop)
    canvas_off(*d.stage, d.look.backdrop), d.look.backdrop = nullptr;
}

void drop_shader_backdrop(Doc& d) {
  if (!d.look.backdropMesh) return;
  take_off(*d.stage, d.look.backdropMesh);
  delete d.look.backdropMesh;
  d.look.backdropMesh = nullptr;
  d.look.backdropLook = nullptr;
  d.look.backdropAspect = 0.f;
}

void make_flat_backdrop(Doc& d, float stageAspect, float rigHigh,
                        float3 baseColor, const Canvas2DFx& fx) {
  Stage& s = *d.stage;
  drop_shader_backdrop(d);
  drop_flat_backdrop(d);
  if ((d.look.backdrop =
           flat(s, "rect", stageAspect, mat4f{}, rigHigh, baseColor, "opaque",
                float4{0.f}, fx))) {
    stage_set_backdrop_order(s, d.look.backdrop->sheet);
    stage_mi_set_depth(d.look.backdrop->look, false, false);
    d.look.backdropHigh = rigHigh;
  }
}

bool parse_backdrop_ramp(const std::string& behind, std::vector<float4>& ramp,
                         std::vector<float>& rampAt) {
  std::istringstream tokens(behind);
  for (std::string tok; tokens >> tok;) {
    const size_t mark = tok.find('@');
    const std::string_view hex =
        mark == std::string::npos ? std::string_view(tok)
                                  : std::string_view(tok).substr(0, mark);
    float rgba[4];
    if (!parse_hex_rgba(hex, rgba)) continue;
    ramp.push_back({rgba[0], rgba[1], rgba[2], rgba[3]});
    rampAt.push_back(
        mark == std::string::npos
            ? -1.f
            : std::clamp(std::strtof(tok.c_str() + mark + 1, nullptr), 0.f,
                         1.f));
  }
  const bool hasExplicit = std::any_of(
      rampAt.begin(), rampAt.end(), [](float v) { return v >= 0.f; });
  for (size_t i = 0; i < rampAt.size(); ++i) {
    if (ramp.size() == 1)
      rampAt[i] = 0.f;
    else if (!hasExplicit || rampAt[i] < 0.f)
      rampAt[i] = (float)i / (float)(ramp.size() - 1);
    if (i > 0) rampAt[i] = std::max(rampAt[i], rampAt[i - 1]);
  }
  return hasExplicit;
}

void apply_shader_backdrop(Doc& d, float stageAspect, float rigHigh,
                           const std::vector<float4>& ramp,
                           const std::vector<float>& rampAt,
                           const std::string& bgGrad, double bgAngle,
                           int blendIdx) {
  Stage& s = *d.stage;
  drop_flat_backdrop(d);
  if (!d.look.backdropMesh ||
      std::fabs(d.look.backdropAspect - stageAspect) > 1e-4f) {
    drop_shader_backdrop(d);
    Mesh* m = new Mesh;
    for (float2 c : {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}}) {
      m->pos.push_back({0.5f * rigHigh * stageAspect * c.x, 0.5f * rigHigh * c.y, 0.f});
      m->nrm.push_back({0, 0, 1});
      m->uv.push_back(c * 0.5f + 0.5f);
    }
    m->idx = {0, 1, 2, 0, 2, 3};
    if (auto* look = add(s, m, "backdrop.filamat", {mat4f{}}, 1, false, 1, 4, false)) {
      stage_set_backdrop_order(s, m);
      stage_mi_set_depth(look, false, false);
      d.look.backdropMesh = m;
      d.look.backdropLook = look;
      d.look.backdropAspect = stageAspect;
      d.look.backdropHigh = rigHigh;
    } else {
      delete m;
    }
  }
  if (!d.look.backdropLook) return;
  float4 stops[8]{};
  for (size_t i = 0; i < ramp.size(); ++i)
    stops[i] = {ramp[i].x, ramp[i].y, ramp[i].z, rampAt[i]};
  stage_param_float4s(d.look.backdropLook, "stops", stops, 8);
  stage_param_float4(d.look.backdropLook, "info",
                     {(float)ramp.size(), bgGrad == "radial" ? 1.f : 0.f,
                      (float)(bgAngle * (TAU / 360.0)), stageAspect});
  stage_param_float(d.look.backdropLook, "blend", (float)blendIdx);
}

void sync_look_sky_and_backdrop(Doc& d, int envLayer, const std::string& hdrFile,
                                const std::string& which) {
  Stage& s = *d.stage;
  const std::string behindMode = env_word_on(d, envLayer, "behind");
  const bool behindHdr = behindMode == "hdr", behindImage = behindMode == "image";
  const std::string behind = env_word_on(d, envLayer, "background"),
                    bgGrad = env_word_on(d, envLayer, "background_gradient"),
                    bgBlend = env_word_on(d, envLayer, "gradient_blend"),
                    bgMedia = resolve_doc_path(d, env_word_on(d, envLayer, "background_media"));
  const double bgAngle = env_number_on(d, envLayer, "background_angle", s.now, 0.0);

  if (!s.transparentStage && behindHdr) {
    Skybox*& sky = d.look.skies[d.look.roomIs];
    if (!sky && hdrFile.empty()) {
      std::vector<uint8_t> bytes = read_bytes("out/" + which + "/" + which + "_skybox.ktx");
      if (bytes.empty()) bytes = read_bytes("../" + which + "/" + which + "_skybox.ktx");
      d.look.skyBytes.push_back(std::move(bytes));
      if (const auto& stored = d.look.skyBytes.back(); !stored.empty())
        sky = stage_create_ktx_skybox(s, stored.data(), (uint32_t)stored.size(),
                                      d.look.roomLight, true);
    }
    stage_set_scene_skybox(s, sky);
  } else {
    stage_set_scene_skybox(s, nullptr);
  }

  const bool wantBackdrop = !s.transparentStage && !behindHdr &&
                            (behindImage ? !bgMedia.empty() : !behind.empty());
  const float stageAspect = (float)stage_space(s).aspect();
  const std::string backdropKey =
      !wantBackdrop ? std::string{}
      : behindImage ? "img:" + bgMedia + "@" + std::to_string(cached_file_mtime(bgMedia))
                    : "col:" + behind + "|" + bgGrad + "|" + bgBlend + "|" +
                          std::to_string(std::llround(bgAngle * 10.0)) + "|" +
                          std::to_string(std::llround(stageAspect * 1000.0));
  constexpr float kRigBackdropHigh =
      (float)(2.0 * kStageBack * kCameraBaseTanHalf * 1.002);
  if (backdropKey != d.look.backdropIs) {
    if (!wantBackdrop) {
      drop_flat_backdrop(d);
      drop_shader_backdrop(d);
    } else if (behindImage) {
      Canvas2DFx fx{};
      fx.media = bgMedia;
      make_flat_backdrop(d, stageAspect, kRigBackdropHigh, float3{0.f}, fx);
    } else {
      std::vector<float4> ramp;
      std::vector<float> rampAt;
      const bool hasExplicit = parse_backdrop_ramp(behind, ramp, rampAt);
      const int blendIdx = bgBlend == "oklab"   ? 1
                           : bgBlend == "hue"   ? 2
                           : bgBlend == "steps" ? 3
                                                : 0;
      if (ramp.size() >= 1 && ramp.size() <= 8) {
        apply_shader_backdrop(d, stageAspect, kRigBackdropHigh, ramp, rampAt,
                              bgGrad, bgAngle, blendIdx);
      } else if (ramp.size() > 8) {
        Canvas2DFx fx{};
        const float3 baseColor = ramp[0].xyz;
        fx.ramp = std::move(ramp);
        if (hasExplicit) fx.rampAt = std::move(rampAt);
        fx.radial = bgGrad == "radial";
        fx.rampAngle = (float)bgAngle;
        fx.rampBlend = blendIdx;
        make_flat_backdrop(d, stageAspect, kRigBackdropHigh, baseColor, fx);
      } else {
        drop_flat_backdrop(d);
        drop_shader_backdrop(d);
      }
    }
    d.look.backdropIs = backdropKey;
  }
  Mesh* bm = d.look.backdropMesh
                 ? d.look.backdropMesh
                 : (d.look.backdrop ? d.look.backdrop->sheet : nullptr);
  s.backdropMesh = bm;
  s.backdropHigh = bm ? d.look.backdropHigh : 0.f;
  s.backdropAspect = bm ? stageAspect : 0.f;
  if (bm) stage_fit_backdrop(s, s.camera);
}

}  // namespace

int doc_active_environment(Doc& d, double now) {
  int envLayer = 0;
  for (int layer : doc_layers(d))
    if (doc_word(d, layer, "kind") == "environment" &&
        doc_layer_active_at(d, layer, now))
      envLayer = layer;
  return envLayer;
}

std::string doc_env_word(Doc& d, const char* name, double now) {
  return env_word_on(d, doc_active_environment(d, now), name);
}

double doc_env_number(Doc& d, const char* name, double now, double def) {
  return env_number_on(d, doc_active_environment(d, now), name, now, def);
}

void doc_look(Doc& d) {
  Stage& s = *d.stage;
  const int envLayer = doc_active_environment(d, s.now);
  sync_look_grading_and_view(d, envLayer);
  const std::string hdrFile = resolve_doc_path(d, env_word_on(d, envLayer, "hdr_file"));
  const std::string which = canonical_room_name(env_word_on(d, envLayer, "room"));
  sync_look_room_ibl(d, envLayer, hdrFile, which);
  sync_look_screen_fx(d);
  sync_look_sky_and_backdrop(d, envLayer, hdrFile, which);
}

}  // namespace motolii
