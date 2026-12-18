#include "document/evaluate/moment_fx.h"
#include "document/evaluate/moment_fx_internal.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <initializer_list>
#include <memory>
#include <sstream>
#include <tuple>
#include <unordered_map>
#include <unordered_set>

#include "base/color.h"
#include "base/hash.h"
#include "community/three/solid_three.h"
#include "document/card_table.h"
#include "document/edit/arrange.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/shown.h"
#include "document/kinds.h"
#include "document/marks.h"
#include "document/scripts/scripts.h"
#include "media/video/video_layer.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_extrude.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_layers.h"

namespace motolii {

namespace math = filament::math;
using filament::Camera;
using filament::MaterialInstance;
using filament::RenderTarget;
using filament::Texture;
using filament::math::float2;
using filament::math::float3;
using filament::math::mat4f;


namespace {

bool is_visible_non_null(Doc& d, int id) {
  return core::layer_traits(doc_word_ref(d, id, "kind")).isVisual &&
         !doc_is_group(d, id);
}
DocShownLayer* shown_of(Doc& d, int layer) {
  const auto it = d.on_stage.shown.find(layer);
  return it != d.on_stage.shown.end() ? &it->second : nullptr;
}
int fx_param_layer(const ThingFx& e, const std::string& file, int fallback) {
  const auto it = e.fxOwnerByFile.find(file);
  return it != e.fxOwnerByFile.end() ? it->second : fallback;
}

// Order by DAG topological rank, breaking ties deepest-first for nested groups.
std::vector<std::pair<int, int>> sort_layer_fx_order(Doc& d) {
  std::vector<std::pair<int, int>> order;
  for (const auto& [layer, e] : d.effects.layerFx) {
    int deep = 0;
    for (int up = (int)doc_number(d, layer, "parent", 0, 0); up > 0 && deep < 64;
         up = (int)doc_number(d, up, "parent", 0, 0))
      ++deep;
    order.emplace_back(-deep, layer);
  }
  std::unordered_map<int, size_t> dagRank;
  for (size_t i = 0; i < d.dag_state.layer_fx_order.size(); ++i)
    dagRank[d.dag_state.layer_fx_order[i]] = i;
  const auto sortKey = [&](const std::pair<int, int>& p) {
    const auto it = dagRank.find(p.second);
    return std::tuple<int, size_t, int>(
        it != dagRank.end() ? 1 : 0, it != dagRank.end() ? it->second : 0, p.first);
  };
  std::stable_sort(order.begin(), order.end(),
                   [&](const auto& a, const auto& b) { return sortKey(a) < sortKey(b); });
  return order;
}

// Output linear Rec.709 into st.shot so effected.mat avoids double tone mapping.
void sync_layer_fx_grading(Doc& d, Stage& s, int layer, ThingFx& e) {
  std::string tmWord;
  std::vector<std::string> told;
  e.ownGrading = moment_fx_layer_grade_spec(d, layer, tmWord, told);
  if (!e.ownGrading) {
    stage_view_configure_layer_post(s, e.view, false, {});
    if (e.grading) {
      stage_view_set_grading(e.view, nullptr), stage_destroy_grading(s, e.grading);
      e.grading = nullptr, e.gradedKey.clear();
    }
    return;
  }
  const bool hasJsonGrade = std::any_of(told.begin(), told.end(), [](const std::string& t) {
    return t.find("\"colorGrading\"") != std::string::npos;
  });
  if (tmWord.empty() && (tmWord = doc_env_word(d, "tone_mapping", s.now)).empty())
    tmWord = "pbr_neutral";
  std::string key = hasJsonGrade ? "json:" : "tm:" + tmWord;
  if (hasJsonGrade)
    for (const std::string& t : told) key += t;
  if (e.gradedKey != key || !e.grading) {
    filament::ColorGrading* next = stage_build_linear_grading(s, tmWord, told, hasJsonGrade);
    stage_view_set_grading(e.view, next);
    if (e.grading) stage_destroy_grading(s, e.grading);
    e.grading = next, e.gradedKey = key;
  }
  stage_view_configure_layer_post(s, e.view, true, told);
}

void sync_layer_fx_solid(Doc& d, Stage& s, int layer, ThingFx& e) {
  e.solidFile.clear();
  for (const std::string& w : doc_fx_list(d, layer))
    if (solid_is(w)) e.solidFile = w;
  const DocShownLayer* sh = shown_of(d, layer);
  const bool hasDirectMesh =
      sh && ((sh->shape && sh->shape->objects) ||
             (sh->drawn && sh->drawn->cut && sh->drawn->boxed.z > 0.f &&
              sh->drawn->open && sh->drawn->sheet && sh->drawn->sheet->objects));
  e.pointsSteps = doc_points_steps(d, layer);
  // Flat layers with points deformers use Plane.js; 3D meshes deform in-place.
  if (e.solidFile.empty() && !e.pointsSteps.empty() && !hasDirectMesh)
    for (const std::filesystem::path& folder : doc_folders("solids"))
      if (std::error_code wrong; std::filesystem::exists(folder / "Plane.js", wrong))
        e.solidFile = (folder / "Plane.js").generic_string();
  if (const DocScript* sc = e.solidFile.empty() ? nullptr : doc_script_of(d, e.solidFile)) {
    e.parameters.clear(), e.words.clear();
    for (size_t i = 0; i < sc->parameters.size(); ++i) {
      const ScriptParameter& k = sc->parameters[i];
      if (k.kind != "select")
        e.parameters[k.name] = doc_number(d, layer, sc->names[i].c_str(), d.stage->now, k.usual);
      else {
        const std::string w = doc_word(d, layer, sc->names[i].c_str());
        e.words[k.name] = w.empty() ? k.words.substr(0, k.words.find(' ')) : w;
      }
    }
    float2 half{0.5f};
    doc_half(d, layer, &half);
    e.size = 2.f * half, e.contours.clear(), e.contoursKey = 0;
    if (solid_reads(e.solidFile) && sh && sh->drawn &&
        canvas_vector_contours(sh->drawn, e.contours)) {
      uint64_t h = kFnv1aOffset;
      for (const auto& ring : e.contours) {
        const size_t n = ring.size();
        fnv1a64_mix_vals(h, n);
        if (n) fnv1a64_mix(h, ring.data(), n * sizeof(float));
      }
      e.contoursKey = h;
    }
    thing_fx_solid(s, e, false);
    if (const auto ac = e.parameters.find("across"),
        dn = e.parameters.find("down");
        ac != e.parameters.end() && dn != e.parameters.end()) {
      const float cols = (float)(std::max(1, (int)std::lround(ac->second)) + 1);
      const float rows = (float)(std::max(1, (int)std::lround(dn->second)) + 1);
      for (PointsStep& ps : e.pointsSteps) ps.grid[0] = cols, ps.grid[1] = rows;
    }
  } else if (e.solid) {
    take_off(s, e.solid), delete e.solid, e.solid = nullptr, e.solidSaid.clear();
  }
  if (e.solid && !e.pointsSteps.empty()) thing_fx_points(s, e);
  else if (e.solid && e.points) mesh_points_restore(s, e.solid, e.points);
}

ScreenNumbers make_layer_fx_numbers(Doc& d, int layer, ThingFx& e) {
  return [&d, layer, &e](const std::string& file, const std::string& name, double usual) {
    if (name == "stage_time") return e.cachedLayerTime;
    if (name == "clip_time") return e.cachedClipTime;
    if (name == "clip_length") return e.cachedClipLength;
    if (name.rfind("layerRect_", 0) == 0) {
      const size_t i = std::string_view("xyzw").find(name.back());
      return (e.hasCachedLayerRect && i < 4) ? e.cachedLayerRect[i] : 0.0;
    }
    if (name.rfind("backdropBox_", 0) == 0) {
      double work[4], norm[4];
      thing_fx_work(*d.stage, work), moment_fx_norm_rect(e.box, work, norm);
      const size_t i = std::string_view("xyzw").find(name.back());
      return norm[i < 4 ? i : 3];
    }
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    if (name.rfind("aviutl.track.", 0) == 0)
      if (const size_t atPos = name.find('@', 13); atPos != std::string::npos) {
        const int paramLayer = fx_param_layer(e, file, layer);
        const double t = doc_number(d, layer, "start", 0, 0) +
                         std::strtod(name.c_str() + atPos + 1, nullptr);
        const std::string key = doc_screen_parameter(
            fx_entry_path(file), name.substr(13, atPos - 13), fx_entry_id(file));
        return doc_number(d, paramLayer, key.c_str(),
                          doc_each_eval_ctx(d, paramLayer, layer, t), usual);
      }
    if (name.rfind("aviutl.", 0) == 0) return doc_aviutl_asked(d, layer, e.box, name, usual);
    if (name == "origin_x" || name == "origin_y" || name == "turn" || name == "extent") {
      double frame[8];
      if (!doc_fx_frame(d, layer, e, frame)) return usual;
      return name == "origin_x"   ? frame[0] - e.box[0]
             : name == "origin_y" ? frame[1] - e.box[1]
             : name == "turn"     ? frame[4]
                                  : std::max(frame[2], frame[3]);
    }
    if ((name == "blurLength" || name == "angle") &&
        file.ends_with("am_directionalblur.wgsl") &&
        doc_word(d, layer, "fx").find("am_directionalblur.wgsl") == std::string::npos) {
      double open = 0.0, was[8], is[8];
      bool moves = false;
      const double now = d.stage->now;
      if (!doc_shutter(d, layer, now, &open, &moves) || !moves) return 0.0;
      const double t0 = now - 0.5 * open, t1 = now + 0.5 * open;
      if (!doc_frame(d, layer, t0, was) || !doc_frame(d, layer, t1, is)) return 0.0;
      const math::double3 way = (doc_shown_at(d, layer, t1)[3] - doc_shown_at(d, layer, t0)[3]).xyz;
      const double dx = e.world ? dot(way, e.square[0].xyz) * e.own[4] : is[0] - was[0],
                   dy = e.world ? -dot(way, e.square[1].xyz) * e.own[4] : is[1] - was[1];
      return name == "blurLength"
                 ? (e.world ? 1.0 : e.aimScale) * std::hypot(dx, dy)
                 : std::atan2(-dy, -dx) * 180.0 / M_PI;
    }
    const int paramLayer = fx_param_layer(e, file, layer);
    const std::string srcPath = fx_entry_path(file),
                      paramKey = doc_screen_parameter(srcPath, name, fx_entry_id(file));
    // Select parameters are stored as words, not numeric keys.
    if (const std::string chosen = doc_word(d, paramLayer, paramKey.c_str()); !chosen.empty())
      if (const DocScript* sc = doc_script_of(d, srcPath))
        for (const ScriptParameter& sp : sc->parameters) {
          if (sp.name != name || sp.kind != "select" || sp.words.empty()) continue;
          std::istringstream ws(sp.words);
          std::string tok;
          for (int idx = 0; ws >> tok; ++idx)
            if (tok == chosen) return (double)idx;
          break;
        }
    return doc_number(d, paramLayer, paramKey.c_str(),
                      doc_each_eval_ctx(d, paramLayer, layer, d.stage->now), usual);
  };
}

ScreenTextures make_layer_fx_textures(Doc& d, int layer, ThingFx& e) {
  return [&d, layer, &e](const std::string& file, const std::string& name) -> WGPUTexture {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    if (name == "sdf") {
      const DocShownLayer* sh = shown_of(d, layer);
      return (sh && sh->drawn) ? sh->drawn->edgeWgpu[2] : nullptr;
    }
    const std::string paramKey =
        doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
    const int ref = (int)std::lround(
        doc_number(d, layer, paramKey.c_str(), d.stage->now, 0));
    return (name == "endImage" && ref < 0) ? screen_clear_wgpu(*d.stage, e.st)
                                           : doc_layer_picture_wgpu(d, ref);
  };
}

}  // namespace

void doc_layers_fx(Doc& d) {
  Stage& s = *d.stage;
  s.before.clear();
  s.aim.clear();
  s.after.clear();
  d.effects.beforeOf.clear();
  PendingLayerPassStore& pending = doc_pending_layer_passes();
  pending.doc = &d;
  pending.passes.clear();
  const auto order = sort_layer_fx_order(d);
  std::shared_ptr<FrameAimCache> aimCache;
  if (!order.empty()) {
    aimCache = std::make_shared<FrameAimCache>();
    s.aim.push_back([&d, aimCache] {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      aimCache->belowMap.clear(), aimCache->maskSources.clear();
      aimCache->parentLayers.clear();
      for (const auto& [cutLayer, cut] : d.on_stage.cuts) {
        if (cut.from > 0) aimCache->maskSources.insert(cut.from);
        for (const DocOnStage::CutSlot& extra : cut.extra)
          if (extra.from > 0) aimCache->maskSources.insert(extra.from);
      }
      int prev = 0;
      for (int id : doc_laid(d)) {
        aimCache->belowMap[id] = prev;
        if (is_visible_non_null(d, id)) prev = id;
        if (const int p = (int)std::lround(doc_number(d, id, "parent", 0, 0));
            p > 0)
          aimCache->parentLayers.insert(p);
      }
      const double now = d.stage ? d.stage->now : 0.0;
      for (const auto& [otherLayer, otherFx] : d.effects.layerFx)
        for (const std::string& entry : doc_fx_entries(d, otherLayer))
          if (const int ref = moment_fx_resolve_mask_layer(
                  d, otherLayer, doc_fx_values_id(d, entry), now, aimCache->belowMap);
              ref > 0 && ref != otherLayer)
            aimCache->maskSources.insert(ref);
    });
  }
  pending.passes.reserve(order.size());
  for (const auto& [deep, layer] : order) {
    ThingFx& e = d.effects.layerFx.at(layer);
    moment_fx_build_steps(d, layer, s.now, &e);
    sync_layer_fx_grading(d, s, layer, e);
    sync_layer_fx_solid(d, s, layer, e);
    e.st.sounds = [&d, layer](const std::string& file, const std::string& name, bool fft, int wide) {
      return doc_sound_now(d, layer, file, name, fft, wide);
    };
    e.st.words = [&d, layer, &e](const std::string& file, const std::string& name,
                                 const std::string& def) {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      const std::string key = doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
      std::string stored;
      return doc_word_stored(d, fx_param_layer(e, file, layer), key.c_str(), stored) ? stored : def;
    };
    const ScreenNumbers numbers = make_layer_fx_numbers(d, layer, e);
    const ScreenTextures textures = make_layer_fx_textures(d, layer, e);
    s.aim.push_back([&s, &d, layer, &e, aimCache] {
      moment_fx_aim_layer(s, d, layer, e, *aimCache);
    });
    d.effects.beforeOf.push_back(layer);
    pending.passes.push_back({layer, [&d, layer, &e, numbers, textures] {
      if (!e.solidFile.empty()) return doc_layer_solid(d, layer, e, numbers, textures);
      thing_effects_draw(*d.stage, e.st, e.view, numbers, textures, &e);
      if (e.shell) doc_layer_shell(d, layer, e, true);
    }});
    if (e.shell) s.after.push_back([&d, layer, &e] { doc_layer_shell(d, layer, e, false); });
  }
}

void doc_layer_solid_aim(Doc& d, int layer, ThingFx& e) {
  Stage& s = *d.stage;
  e.flatBypass = false;
  e.flatWgpu = nullptr;
  e.flatDawnDraw = nullptr;
  math::mat4 place;
  float2 half{0.5f};
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    place = doc_place(d, layer, d.stage->now);
    doc_half(d, layer, &half);
    const double layerNow = doc_layer_time(d, layer, d.stage->now);
    e.cachedLayerTime = layerNow;
    e.cachedClipTime = layerNow - doc_number(d, layer, "start", 0, 0);
    e.cachedClipLength = doc_lasts(d, layer);
    e.hasCachedLayerRect = false;
  }
  thing_fx_face(s, e, place, half);
  thing_fx_textures(s, e.st, e.view);
  moment_fx_refresh_matte_picture(d, layer, thing_fx_seen(e.st));
  if (e.look) stage_param_mat4(e.look, "place", mat4f::scaling(float3{0.f}));
  if (!e.solid || !e.solidLook) return;
  move(s, e.solid, [&](int, const mat4f&) { return mat4f(place); });
  doc_bind_texture(e.solidLook, "image", thing_fx_seen(e.st), true,
                   e.solidRepeat ? 1 : 0);
}

void doc_layer_solid(Doc& d, int layer, ThingFx& e,
                     const ScreenNumbers& numbers,
                     const ScreenTextures& textures) {
  Stage& s = *d.stage;
  thing_effects_draw(s, e.st, e.view, numbers, textures, &e);
  const bool moves = solid_moves(e.solidFile);
  const bool reads = solid_reads(e.solidFile);
  if (moves) e.parameters["time"] = e.cachedClipTime;
  if (reads) {
    const auto it = e.parameters.find("precision");
    thing_fx_cover(s, e, (int)(it != e.parameters.end() ? it->second : 160));
  }
  if (reads || moves) thing_fx_solid(s, e, true);
}

}  // namespace motolii
