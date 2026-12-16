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
#include "stage/canvas/canvas_edge.h"
#include "stage/canvas/canvas_extrude.h"
#include "stage/canvas/canvas_vector.h"
#include "stage/effects/screen_pool.h"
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
constexpr float kIdentityH[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};

template <typename... Ts>
void mix_vals(uint64_t& h, const Ts&... vs) { (fnv1a64_mix(h, &vs, sizeof(vs)), ...); }
void mix_str(uint64_t& h, std::string_view sv) { fnv1a64_mix(h, sv.data(), sv.size()); }
void norm_rect(const double r[4], const double w[4], double out[4]) {
  const double ww = w[2] - w[0], wh = w[3] - w[1];
  out[0] = (r[0] - w[0]) / ww, out[1] = (r[1] - w[1]) / wh;
  out[2] = (r[2] - r[0]) / ww, out[3] = (r[3] - r[1]) / wh;
}
bool is_visible_non_null(Doc& d, int id) {
  const std::string kind = doc_word(d, id, "kind");
  return doc_among(doc_visible_kinds, kind) &&
         !(kind == "shape" && doc_word(d, id, "shape") == "null");
}
DocShownLayer* shown_of(Doc& d, int layer) {
  const auto it = d.on_stage.shown.find(layer);
  return it != d.on_stage.shown.end() ? &it->second : nullptr;
}
bool fx_has_other(const ScreenFx* fx, const char* name) {
  return fx && std::find(fx->others.begin(), fx->others.end(), name) != fx->others.end();
}
void moment_fx_refresh_matte_picture(Doc& d, int layer, Texture* pic) {
  if (!pic) return;
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  for (auto& [cutLayer, cut] : d.on_stage.cuts) {
    if (cut.from == layer && cut.matte >= 0 && cut.tex != pic) {
      matte_picture(*d.stage, cut.matte, pic);
      cut.tex = pic;
    }
    for (DocOnStage::CutSlot& extra : cut.extra)
      if (extra.from == layer && extra.matte >= 0 && extra.tex != pic) {
        matte_picture(*d.stage, extra.matte, pic);
        extra.tex = pic;
      }
  }
}
int fx_param_layer(const ThingFx& e, const std::string& file, int fallback) {
  const auto it = e.fxOwnerByFile.find(file);
  return it != e.fxOwnerByFile.end() ? it->second : fallback;
}
template <typename T>
T match_word(std::string_view w,
             std::initializer_list<std::pair<const char*, T>> table, T def) {
  for (const auto& [k, v] : table)
    if (w == k) return v;
  return def;
}
struct FrameAimCache {
  std::unordered_map<int, int> belowMap;
  std::unordered_set<int> maskSources;
};
}  // namespace

namespace {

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
        mix_vals(h, n);
        if (n) fnv1a64_mix(h, ring.data(), n * sizeof(float));
      }
      e.contoursKey = h;
    }
    thing_fx_solid(s, e, false);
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
      thing_fx_work(*d.stage, work), norm_rect(e.box, work, norm);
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

void try_flat_bypass(Doc& d, int layer, ThingFx& e, const DocShownLayer& sh, double now) {
  const int parentLayer = (int)std::lround(doc_number(d, layer, "parent", 0, 0));
  const std::string pm = parentLayer > 0 ? doc_word(d, parentLayer, "group_mask") : "";
  if (e.ownGrading || e.shell || !e.solidFile.empty() || e.st.rack.empty() ||
      e.st.needsDepth() || doc_holds_fx(d, layer) || pm == "mask" ||
      pm == "exclude" || doc_members(d, layer) != 1 ||
      !doc_sheet_material(d, layer).empty() ||
      doc_word(d, layer, "fill") == "behind" ||
      doc_number(d, layer, "emissive", now, 0.0) > 1e-4 ||
      !stage_mi_has_param(e.look, "opacity") || sh.sketch || sh.solid ||
      sh.shape || sh.look || !sh.customMatFile.empty() || sh.grains ||
      !sh.deep.empty() || sh.clipped)
    return;
  Stage& s = *d.stage;
  const math::mat4 place = doc_shown_at(d, layer, now);
  const auto bindDawnDraw = [&](Canvas2D* cPtr, Video* vPtr) {
    e.flatBypass = true;
    e.flatDawnDraw = [&s, cPtr, vPtr, world = mat4f(place), cam = e.camera,
                      view = e.view](WGPUTexture t, uint32_t w, uint32_t h) {
      return doc_dawn_draw_single_layer(s, cPtr, vPtr, world, cam, view, t, w, h);
    };
  };
  if (sh.video && !sh.drawn) {
    if (!sh.video->hasAlpha && !sh.video->inLight && sh.video->sheet &&
        sh.video->sheet->pos.size() >= 4 && video_current_wgpu(sh.video))
      bindDawnDraw(nullptr, sh.video);
    return;
  }
  if (!sh.drawn || sh.video) return;
  const Canvas2D& c = *sh.drawn;
  if (c.cut || c.inLight || c.boxed.z != 0.f || !c.fx.wear.empty() ||
      c.fx.bevel || c.fx.thick || c.fx.split || c.edgeLook ||
      !c.letters.empty() || !c.sheet || c.sheet->pos.size() < 4 || !c.target)
    return;
  if (e.world && !c.vector) {
    const double sx = length(place[0].xyz), sy = length(place[1].xyz),
                 across = e.ortho[0] + e.ortho[1], tall = e.ortho[2] + e.ortho[3];
    float2 shHalf{0.f};
    if (sx > 1e-6 && sy > 1e-6 && across > 1e-9 && tall > 1e-9 &&
        std::fabs(dot(place[0].xyz, place[1].xyz)) <= 1e-5 * sx * sy &&
        moment_fx_mesh_half_extents(c.sheet, shHalf)) {
      const double hx = shHalf.x * sx, hy = shHalf.y * sy,
                   uw = (2.0 * hx) / across, vh = (2.0 * hy) / tall;
      if (uw > 1e-6 && vh > 1e-6) {
        e.flatBypass = true, e.flatWgpu = c.target;
        e.flatRect[0] = (float)((e.ortho[0] - hx) / across),
        e.flatRect[1] = (float)((e.ortho[3] - hy) / tall);
        e.flatRect[2] = (float)(1.0 / uw), e.flatRect[3] = (float)(1.0 / vh);
        for (int i = 0; i < 4; ++i) e.flatWash[i] = c.wash[i];
        return;
      }
    }
  }
  if (c.wash.w <= 1e-4f) bindDawnDraw(sh.drawn, nullptr);
}

bool aim_layer_fx_composites(Stage& s, Doc& d, int layer, ThingFx& e,
                             const FrameAimCache& aimCache) {
  bool hasExternalEffectMask = false;
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  const double now = d.stage->now;
  for (size_t si = 0; si < e.st.stepComposites.size(); ++si) {
    StepComposite& c = e.st.stepComposites[si];
    if (c.maskAuto || c.maskMode != StepComposite::MaskExternal) continue;
    const std::string& sid = si < e.st.stepIds.size() ? e.st.stepIds[si] : std::string();
    const int ref = moment_fx_resolve_mask_layer(d, layer, sid, now, aimCache.belowMap);
    c.externalMaskWgpu = nullptr;
    c.externalMaskCanvas = nullptr, c.externalMaskStack = nullptr, c.externalMaskMesh = nullptr;
    if (ref <= 0 || ref == layer) continue;
    const DocShownLayer* refSh = shown_of(d, ref);
    // Rasterize textureless cut shapes directly through e.camera for crisp masks.
    if (!d.effects.layerFx.count(ref) && refSh && refSh->drawn && refSh->drawn->cut &&
        !refSh->drawn->target && !refSh->drawn->texture && refSh->drawn->sheet &&
        refSh->drawn->sheet->vb && refSh->drawn->sheet->ib) {
      c.externalMaskMesh = refSh->drawn->sheet;
      c.externalMaskPlace = mat4f(doc_shown_at(d, ref, now));
      std::copy(kIdentityH, kIdentityH + 12, c.maskHomography);
      hasExternalEffectMask = true;
    } else if (moment_fx_mask_homography(d, e, ref, now, c.externalMaskWgpu, c.externalMaskCanvas,
                                   c.externalMaskStack, c.maskHomography)) {
      hasExternalEffectMask = true;
    }
  }
  const double layerNow = doc_layer_time(d, layer, now);
  e.cachedLayerTime = layerNow;
  e.cachedClipTime = layerNow - doc_number(d, layer, "start", 0, 0);
  e.cachedClipLength = doc_lasts(d, layer);
  double frame[8];
  if ((e.hasCachedLayerRect = doc_fx_frame(d, layer, e, frame))) {
    const double ppp = e.world ? 1.0 : e.aimScale;
    e.cachedLayerRect[0] = ppp * (frame[0] - frame[2] / 2 - e.box[0]);
    e.cachedLayerRect[1] = ppp * (frame[1] - frame[3] / 2 - e.box[1]);
    e.cachedLayerRect[2] = ppp * frame[2], e.cachedLayerRect[3] = ppp * frame[3];
  }
  e.st.hasLayerRectPx = e.hasCachedLayerRect;
  std::copy(e.cachedLayerRect, e.cachedLayerRect + 4, e.st.layerRectPx);
  e.st.splitPieces.clear();
  e.st.layerText = doc_word(d, layer, "kind") == "text" ? doc_word(d, layer, "text") : "";
  e.flatBypass = false, e.flatWgpu = nullptr, e.flatDawnDraw = nullptr;
  if (const DocShownLayer* sh = shown_of(d, layer)) {
    if (sh->drawn && sh->drawn->letters.size() > 1) {
      const Canvas2D& c = *sh->drawn;
      e.st.splitPieces.reserve(c.letters.size());
      for (const float2& cut : c.letters)
        e.st.splitPieces.push_back(c.lettersDown ? std::array<float, 4>{0.f, cut.x, 1.f, cut.y}
                                                 : std::array<float, 4>{cut.x, 0.f, cut.y, 1.f});
    }
    try_flat_bypass(d, layer, e, *sh, now);
  }
  return hasExternalEffectMask;
}

void aim_layer_fx_cache_and_sheet(Doc& d, Stage& s, int layer, ThingFx& e,
                                  bool hasExternalEffectMask) {
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const DocShownLayer* sh = shown_of(d, layer);
    const bool fxCacheable =
        !e.st.rack.empty() && e.st.allExternalCacheable() && !e.st.readsBehind &&
        std::all_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* f) {
          return f && f->historyFrames == 0 && f->others.empty() &&
                 std::none_of(f->targets.begin(), f->targets.end(),
                              [](const auto& t) { return t.persistent; });
        });
    const bool dagFxClean =
        !d.dag_state.dirty_sources.count(layer) && !d.dag_state.dirty_fx.count(layer);
    const bool workerCarrier =
        !e.st.rack.empty() && e.st.rack[0] && e.st.rack[0]->caps().opaqueGenerator;
    const Canvas2D* c = sh ? sh->drawn : nullptr;
    const bool layerCacheable =
        fxCacheable && !hasExternalEffectMask && !doc_holds_fx(d, layer) &&
        e.solidFile.empty() && !e.shell &&
        (!d.held.touches(layer) || (e.world && dagFxClean)) &&
        sh && doc_members(d, layer) == 1 && doc_sheet_material(d, layer).empty() &&
        doc_word(d, layer, "fill") != "behind" &&
        !sh->video && !sh->sketch && (!sh->solid || workerCarrier) && !sh->grains &&
        sh->deep.empty() && !sh->wordsMove && !sh->stylesMove && !sh->celMove &&
        (!c || (c->seconds <= 0.f && !c->lottie && !c->sketchLines && !c->redraw &&
                !c->film && !c->inLight && c->boxed.z == 0.f && c->fx.wear.empty()));
    e.workerMesh = nullptr;
    if (e.st.needsMesh()) {
      int meshLayer = 0;
      if (e.solid) {
        e.workerMesh = e.solid, meshLayer = layer;
      } else if (filament::Scene* ownScene = stage_view_get_scene(e.view)) {
        for (const auto& [cid, cfx] : d.effects.layerFx)
          if (cfx.in == ownScene && cfx.solid) { e.workerMesh = cfx.solid, meshLayer = cid; break; }
        for (const auto& [cid, csh] : d.on_stage.shown)
          if (!e.workerMesh && csh.scene == ownScene && csh.shape && !csh.shape->pos.empty())
            e.workerMesh = csh.shape, meshLayer = cid;
      }
      if (e.workerMesh && meshLayer > 0) e.workerMeshModel = doc_place(d, meshLayer, d.stage->now);
    }
    e.cacheEligible = layerCacheable;
    e.cacheNeedsGeneratorHead = layerCacheable && sh->solid;
    if (layerCacheable) {
      uint64_t h = kFnv1aOffset;
      mix_vals(h, sh->drawn, sh->shape, sh->in), mix_str(h, sh->of);
      if (c) {
        const uint64_t bc =
            s.bent ? s.bent->changes.load(std::memory_order_acquire) : 0;
        mix_vals(h, c->target, c->sheet, c->wash, c->trimmed, c->bent,
                 c->bentSteps.size(), c->bentVoxel, c->joined.how,
                 c->joined.much, c->joined.at.size(), c->morphed.how,
                 c->morphed.much, c->morphed.at.size(), c->traced.how,
                 c->traced.at.size(), bc, vector_content_version(c),
                 c->outlineRev);
        for (const PathOpStep& ps : c->bentSteps) mix_vals(h, ps);
      }
      mix_vals(h, doc_dag_fx_version(d, layer));
      for (const int owner : e.stepOwners)
        if (owner != layer)
          mix_vals(h, doc_dag_fx_version(d, owner), uint8_t(d.held.touches(owner) ? 1 : 0));
      const math::mat4 worldAt = doc_shown_at(d, layer, d.stage->now);
      float ap = 0.f, shutter = 0.f, sens = 0.f;
      stage_cam_exposure(e.camera, &ap, &shutter, &sens);
      mix_vals(h, e.world ? (stage_cam_view(e.camera) * worldAt) : worldAt,
               doc_number(d, layer, "opacity", d.stage->now, 1) *
                   doc_group_opacity(d, layer, d.stage->now),
               stage_cam_proj(e.camera), ap, shutter, sens, stage_view_viewport(e.view),
               e.st.frame, e.st.own, e.st.ground, e.ownGrading);
      if (!e.world) mix_vals(h, stage_cam_model(e.camera));
      mix_str(h, doc_word(d, layer, "color")), mix_str(h, e.st.files), mix_str(h, e.gradedKey);
      e.cacheBaseKey = h;
    } else {
      e.cacheValid = false;
    }
  }
  if (e.st.outSlot && !e.st.between[0]) {
    s.beforeFilament[&e] = [&s, &d, layer, &e] {
      if (!e.st.outSlot) return;
      if (!e.st.between[0] && screen_pool_ensure_filament(s, *e.st.outSlot, false))
        e.st.between[0] = e.st.outSlot->tex, e.st.betweenTarget[0] = e.st.outSlot->colorTarget;
      if (!e.st.between[0]) return;
      moment_fx_refresh_matte_picture(d, layer, e.st.between[0]);
      if (e.look) doc_bind_texture(e.look, "image", e.st.between[0], !e.shell);
    };
  } else {
    s.beforeFilament.erase(&e);
    if (Texture* seen = thing_fx_seen(e.st)) {
      moment_fx_refresh_matte_picture(d, layer, seen);
      if (e.look) doc_bind_texture(e.look, "image", seen, !e.shell);
    }
  }
  if (!e.look) return;
  // Keep offscreen unlit renderables linear (toneKeep=0) and apply toneKeep once on sheet.
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  stage_param_float(e.look, "glowing", (float)doc_number(d, layer, "emissive", d.stage->now, 0));
  const DocShownLayer* sh = shown_of(d, layer);
  if (sh)
    doc_material_instances(s, *sh, [](MaterialInstance* mi) {
      if (stage_mi_has_param(mi, "toneKeep")) stage_param_float(mi, "toneKeep", 0.f);
    });
  if (stage_mi_has_param(e.look, "toneKeep")) {
    const bool lit3d = sh && (sh->solid || sh->shape || (sh->drawn && sh->drawn->inLight));
    const bool wantPost =
        doc_number(d, layer, "post_process", d.stage->now, (sh && sh->space == 2) ? 0.0 : 1.0) > 0.5;
    // 2.0 encodes a lit 3D foreground on a tone-mapped stage: normal blend stays HDR,
    // while blend_way.glsl undoes/reapplies stage tone-mapping for both backdrop and source.
    stage_param_float(e.look, "toneKeep",
                      wantPost ? ((e.ownGrading || !lit3d) ? s.toneKeep : 2.f * s.toneKeep) : 0.f);
  }
}

void compute_layer_fx_bounds(Stage& s, Doc& d, int layer, ThingFx& e,
                             const double work[4], double box[4]) {
  double seen[4];
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  const bool found =
      !doc_holds_fx(d, layer) && doc_seen_box(d, layer, d.stage->now, seen);
  if (found) {
    const double m = 128.0 / thing_fx_ppp(s);
    for (int i = 0; i < 2; ++i) {
      box[i] = std::max(work[i], seen[i] - m);
      box[i + 2] = std::min(work[i + 2], seen[i + 2] + m);
    }
  }
  if (box[2] - box[0] < 1 || box[3] - box[1] < 1) std::copy(work, work + 4, box);
  e.st.frame[0] = 0, e.st.frame[1] = 0, e.st.frame[2] = 1, e.st.frame[3] = 1;
  const bool clipToBox = !e.shell && !e.st.wide;
  if (clipToBox) {
    norm_rect(box, work, e.st.frame);
    std::copy(work, work + 4, box);
  }
  if (found && clipToBox)
    norm_rect(seen, work, e.st.own);
  else
    std::copy(e.st.frame, e.st.frame + 4, e.st.own);
  if (e.st.wide) {
    const double* src = found ? seen : box;
    std::copy(src, src + 4, e.st.thingSeen);
    std::copy(work, work + 4, box);
  }
}

void sync_single_fx_step(Stage& s, Doc& d, int layer, ThingFx& e, size_t si,
                         double now, const std::string& fxWord, bool& bounded,
                         bool& anyFrame, double& totalPadPx) {
  const int stepOwner = si < e.stepOwners.size() ? e.stepOwners[si] : layer;
  const EvalCtx stepCtx = doc_each_eval_ctx(d, stepOwner, layer, now);
  const std::string& sid =
      si < e.st.stepIds.size() ? e.st.stepIds[si] : std::string();
  const auto sw = [&](const char* prop) {
    return doc_word(d, stepOwner, moment_fx_step_prop_key(sid, prop).c_str());
  };
  const auto sn = [&](const char* prop, double def) {
    return doc_number(d, stepOwner, moment_fx_step_prop_key(sid, prop).c_str(), stepCtx,
                      def);
  };
  using SC = StepComposite;
  SC& c = e.st.stepComposites[si];
  const std::string mw = moment_fx_step_word_fallback(d, stepOwner, sid, "effect_mask");
  c.maskAuto = mw.empty() || mw == "auto";
  c.maskMode = c.maskAuto ? SC::MaskNone
                          : match_word(mw,
                                       {{"self", SC::MaskSelf},
                                        {"below", SC::MaskExternal},
                                        {"layer", SC::MaskExternal}},
                                       SC::MaskNone);
  c.maskEdgeMode =
      moment_fx_step_word_fallback(d, stepOwner, sid, "effect_mask_mode") == "solid" ? 1
                                                                           : 0;
  c.maskInvert = sn("effect_mask_invert", 0) > 0.5;
  c.outputMode = match_word(sw("effect_output"),
                            {{"luma_mask", SC::OutputLumaMask},
                             {"alpha_mask", SC::OutputAlphaMask},
                             {"key_black", SC::OutputKeyBlack}},
                            SC::OutputEffect);
  c.outputInvert = sn("effect_output_invert", 0) > 0.5;
  moment_fx_parse_hex_rgb(sw("effect_background"), c.bgColor);
  c.bgOpacity = (float)std::clamp(sn("effect_background_opacity", 0), 0.0, 1.0);
  c.blendMode = match_word(sw("effect_blend"),
                           {{"add", SC::BlendAdd},
                            {"screen", SC::BlendScreen},
                            {"multiply", SC::BlendMultiply},
                            {"overlay", SC::BlendOverlay}},
                           SC::BlendNormal);
  c.opacity = (float)std::clamp(sn("effect_opacity", 1.0), 0.0, 1.0);
  ScreenFx* fx = e.st.rack[si] ? e.st.rack[si]->gpuFx() : nullptr;
  if (!fx) return;
  screen_fresh(s, *fx);
  anyFrame |= fx->hasFrameRect;
  const bool synthMotionBlur =
      fx->file.ends_with("am_directionalblur.wgsl") &&
      fxWord.find("am_directionalblur.wgsl") == std::string::npos;
  for (ScreenFx::Field& f : fx->fields) {
    if (f.kind != ScreenFx::FieldKind::Param) continue;
    if (f.hasDynamicKey ||
        (synthMotionBlur && (f.name == "blurLength" || f.name == "angle"))) {
      f.useCachedVal = false;
      continue;
    }
    for (uint32_t i = 0; i < f.floats && i < 4; ++i)
      f.paramVal[i] = (float)doc_number(d, stepOwner, f.docParamKeys[i].c_str(),
                                        stepCtx, f.usual[i]);
    f.useCachedVal = true;
  }
  fx->paramValsFrame = s.frameCount;
  if (!bounded) return;
  const StepComposite::MaskMode effMask = c.resolvedMask(
      !e.st.isAdjustmentLayer && (c.bgOpacity > 1e-4f || fx->fillsAlpha));
  if (c.bgOpacity > 1e-4f && effMask == StepComposite::MaskNone) {
    bounded = false;
    return;
  }
  if ((effMask == StepComposite::MaskSelf && !c.maskInvert) ||
      fx_has_other(fx, "endImage") ||
      fx->spillKind == ScreenFx::SpillKind::Zero)
    return;
  double pad =
      fx->spillKind == ScreenFx::SpillKind::FixedPx ? fx->spillBase : -1.0;
  if (fx->spillKind == ScreenFx::SpillKind::ParamPx && fx->spillField >= 0 &&
      (size_t)fx->spillField < fx->fields.size() &&
      fx->fields[(size_t)fx->spillField].useCachedVal)
    pad = std::fabs((double)fx->fields[(size_t)fx->spillField].paramVal[0]) *
              fx->spillScale +
          fx->spillBase;
  if (pad < 0.0)
    bounded = false;
  else
    totalPadPx += fx->spillCap > 0.f ? std::min(pad, (double)fx->spillCap) : pad;
}

void sync_layer_fx_steps_and_cull(Stage& s, Doc& d, int layer, ThingFx& e,
                                  const FrameAimCache& aimCache,
                                  const double work[4]) {
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  e.st.ground = -1;
  if (d.look.backdropIs.rfind("col:", 0) == 0) {
    const size_t sep = d.look.backdropIs.find('|', 4);
    const std::string hex = d.look.backdropIs.substr(
        4, sep == std::string::npos ? std::string::npos : sep - 4);
    if (hex.size() == 6)
      e.st.ground = (int)std::strtol(hex.c_str(), nullptr, 16);
  }
  const std::string fxWord = doc_word(d, layer, "fx");
  const double now = d.stage->now;
  const bool baseBounded = !e.st.rack.empty() && !e.st.hasExternalSteps() &&
                           !e.st.readsBackdropDirect && !e.st.wide;
  bool bounded = baseBounded, anyFrame = false;
  double totalPadPx = 0.0;
  e.st.isAdjustmentLayer = doc_holds_fx(d, layer);
  e.st.stepComposites.assign(e.st.rack.size(), StepComposite{});
  for (size_t si = 0; si < e.st.rack.size(); ++si)
    sync_single_fx_step(s, d, layer, e, si, now, fxWord, bounded, anyFrame,
                        totalPadPx);
  // Pure pointwise chains end in toLinear which zeroes a<=0 pixels.
  if (baseBounded && !e.st.fx.empty() && bounded &&
      std::all_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* fx) {
        return fx && fx->pointwise &&
               (fx->preservesZeroAlpha || fx->preservesAlpha);
      }))
    totalPadPx = 0.0;
  e.st.boundPadPx = bounded ? totalPadPx : -1.0;
  e.st.anyHasFrameRect = anyFrame;
  bool cull = false;
  if (!aimCache.maskSources.count(layer) && !e.shell && e.solidFile.empty() &&
      !d.held.touches(layer)) {
    if (doc_number(d, layer, "opacity", now, 1.0) <= 0.0) {
      cull = true;
    } else if (bounded && !doc_holds_fx(d, layer)) {
      if (double seenNow[4]; doc_seen_box(d, layer, now, seenNow)) {
        const double padPts = (totalPadPx + 16.0) / thing_fx_ppp(s);
        cull = seenNow[2] + padPts < work[0] || seenNow[0] - padPts > work[2] ||
               seenNow[3] + padPts < work[1] || seenNow[1] - padPts > work[3];
      }
    }
  }
  e.culled = cull;
  if (!cull && std::any_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* fx) {
        return fx_has_other(fx, "sdf");
      }))
    edge_prepare(s);
}

void aim_layer_fx(Stage& s, Doc& d, int layer, ThingFx& e,
                  const FrameAimCache& aimCache) {
  double work[4], box[4];
  thing_fx_work(s, work);
  std::copy(work, work + 4, box);
  compute_layer_fx_bounds(s, d, layer, e, work, box);
  if (!e.solidFile.empty()) return doc_layer_solid_aim(d, layer, e);
  if (e.st.readsBehind) {
    s.backdropRead = true;
    for (const Stage::Renderable& made : s.renderables)
      if (made.of == e.sheet)
        stage_entity_set_layer_mask(s, made.thing, 0xFF, 0x02);
  }
  sync_layer_fx_steps_and_cull(s, d, layer, e, aimCache, work);
  if (e.culled) {
    if (e.world && e.sheet)
      move(s, e.sheet,
           [](int, const mat4f&) { return mat4f::scaling(float3{0.f}); });
    else if (!e.world && e.look)
      stage_param_mat4(e.look, "place", mat4f::scaling(float3{0.f}));
    return;
  }
  e.world ? doc_layer_stand(d, layer, e)
          : thing_fx_aim(s, e, box, doc_comp_high(d));
  e.st.hasBackdropHomography = false;
  if (e.world && e.st.readsBehind) {
    const Camera* cam =
        s.view_behind ? stage_view_get_camera(s.view_behind) : s.camera;
    if (math::mat4 dstModel; cam && moment_fx_ortho_model(e, dstModel)) {
      const math::mat4 m = stage_cam_proj(cam) * stage_cam_view(cam) * dstModel;
      moment_fx_pack_homography(e.st.backdropHomography, m[0][0], m[1][0], m[3][0],
                      m[0][1], m[1][1], m[3][1], m[0][3], m[1][3], m[3][3]);
      e.st.hasBackdropHomography = true;
    }
  }
  const bool hasExternalEffectMask =
      aim_layer_fx_composites(s, d, layer, e, aimCache);
  thing_fx_textures(s, e.st, e.view, !e.flatBypass);
  aim_layer_fx_cache_and_sheet(d, s, layer, e, hasExternalEffectMask);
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
      for (const auto& [cutLayer, cut] : d.on_stage.cuts) {
        if (cut.from > 0) aimCache->maskSources.insert(cut.from);
        for (const DocOnStage::CutSlot& extra : cut.extra)
          if (extra.from > 0) aimCache->maskSources.insert(extra.from);
      }
      int prev = 0;
      for (int id : doc_laid(d)) {
        aimCache->belowMap[id] = prev;
        if (is_visible_non_null(d, id)) prev = id;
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
    s.aim.push_back([&s, &d, layer, &e, aimCache] { aim_layer_fx(s, d, layer, e, *aimCache); });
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
