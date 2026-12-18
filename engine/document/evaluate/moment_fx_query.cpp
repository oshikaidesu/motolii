// Per-layer FX queries: homography, grade specs, step building, and placement checks.
#include "document/evaluate/moment_fx_internal.h"

#include <algorithm>
#include <cmath>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "base/color.h"
#include "community/three/solid_three.h"
#include "core/layer_traits.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/scripts/scripts.h"
#include "media/audio/sound_level.h"
#include "media/video/video_layer.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/effects/viewer_settings.h"

namespace motolii {

namespace math = filament::math;
using filament::Texture;
using filament::math::float2;
using filament::math::float3;

namespace {

DocShownLayer* shown_of(Doc& d, int layer) {
  const auto it = d.on_stage.shown.find(layer);
  return it != d.on_stage.shown.end() ? &it->second : nullptr;
}

ThingFx* layer_fx_of(Doc& d, int layer) {
  const auto it = d.effects.layerFx.find(layer);
  return it != d.effects.layerFx.end() ? &it->second : nullptr;
}

bool invert_3x3(const double h[3][3], float outH[12]) {
  const double c00 = h[1][1] * h[2][2] - h[1][2] * h[2][1];
  const double c01 = -(h[1][0] * h[2][2] - h[1][2] * h[2][0]);
  const double c02 = h[1][0] * h[2][1] - h[1][1] * h[2][0];
  const double det = h[0][0] * c00 + h[0][1] * c01 + h[0][2] * c02;
  if (std::fabs(det) < 1e-12) return false;
  const double inv = 1.0 / det;
  const double c10 = -(h[0][1] * h[2][2] - h[0][2] * h[2][1]);
  const double c11 = h[0][0] * h[2][2] - h[0][2] * h[2][0];
  const double c12 = -(h[0][0] * h[2][1] - h[0][1] * h[2][0]);
  const double c20 = h[0][1] * h[1][2] - h[0][2] * h[1][1];
  const double c21 = -(h[0][0] * h[1][2] - h[0][2] * h[1][0]);
  const double c22 = h[0][0] * h[1][1] - h[0][1] * h[1][0];
  moment_fx_pack_homography(outH, c00 * inv, c10 * inv, c20 * inv, c01 * inv,
                            c11 * inv, c21 * inv, c02 * inv, c12 * inv,
                            c22 * inv);
  return true;
}

template <typename Pred>
bool any_layer_fx_matches(Doc& d, int layer, Pred&& pred) {
  for (const std::string& w : doc_fx_list(d, layer))
    if (pred(w)) return true;
  for (const int g : doc_each_groups_for(d, layer))
    for (const std::string& w : doc_fx_list(d, g))
      if (pred(w)) return true;
  return false;
}

bool screen_ref_mask_homography(const Stage& s, const ThingFx& dst,
                                const ThingFx& refFx, float outH[12]) {
  if (refFx.box[2] - refFx.box[0] <= 1e-9 ||
      refFx.box[3] - refFx.box[1] <= 1e-9)
    return false;
  const StageSpace sp = stage_space(s);
  if (!sp.valid()) return false;
  const auto toNdc = [&](const double b[4], double out[4]) {
    const math::double2 tl = sp.px_to_ndc(b[0], b[1]);
    const math::double2 br = sp.px_to_ndc(b[2], b[3]);
    out[0] = tl.x;
    out[1] = br.x;
    out[2] = br.y;
    out[3] = tl.y;
  };
  double r[4];
  toNdc(refFx.box, r);
  const double rw = r[1] - r[0], rh = r[3] - r[2];
  if (!dst.world) {
    double q[4];
    toNdc(dst.box, q);
    moment_fx_pack_homography(
        outH, (q[1] - q[0]) / rw, 0.0, ((q[0] + q[1]) - (r[0] + r[1])) / rw,
        0.0, (q[3] - q[2]) / rh, ((q[2] + q[3]) - (r[2] + r[3])) / rh, 0.0,
        0.0, 1.0);
    return true;
  }
  math::mat4 dstModel;
  if (!s.camera || !moment_fx_ortho_model(dst, dstModel)) return false;
  const math::mat4 m =
      stage_base_proj(s, s.camera) * stage_cam_view(s.camera) * dstModel;
  const double ax = 2.0 / rw, bx = -(r[0] + r[1]) / rw;
  const double ay = 2.0 / rh, by = -(r[2] + r[3]) / rh;
  moment_fx_pack_homography(
      outH, ax * m[0][0] + bx * m[0][3], ax * m[1][0] + bx * m[1][3],
      ax * m[3][0] + bx * m[3][3], ay * m[0][1] + by * m[0][3],
      ay * m[1][1] + by * m[1][3], ay * m[3][1] + by * m[3][3], m[0][3],
      m[1][3], m[3][3]);
  return true;
}

// Semi-transparent or blended 3D extruded vector meshes composite via an offscreen
// Z-buffered pass so concave/side-wall overdraw never double-darkens against backdrop.
bool extruded_needs_flat_sheet(Doc& d, int layer, const DocShownLayer* sh,
                               double now) {
  if (!sh || !sh->drawn || !sh->drawn->cut || sh->drawn->boxed.z <= 0.f ||
      !doc_extruded(d, layer, now))
    return false;
  if (doc_blend_way_sample(d, layer, now) > 0.5f) return true;
  const double op = doc_number(d, layer, "opacity", now, 1.0) *
                    doc_group_opacity(d, layer, now);
  return op < 0.999;
}

}  // namespace

bool moment_fx_mesh_half_extents(const Mesh* mesh, float2& half) {
  if (!mesh || mesh->pos.empty()) return false;
  half = {0.f, 0.f};
  for (const float3& p : mesh->pos) {
    half.x = std::max(half.x, std::fabs(p.x));
    half.y = std::max(half.y, std::fabs(p.y));
  }
  return true;
}

void moment_fx_pack_homography(float out[12], double r00, double r01,
                               double r02, double r10, double r11, double r12,
                               double r20, double r21, double r22) {
  const float v[12] = {(float)r00, (float)r01, (float)r02, 0.f,
                       (float)r10, (float)r11, (float)r12, 0.f,
                       (float)r20, (float)r21, (float)r22, 0.f};
  std::copy(v, v + 12, out);
}

std::string moment_fx_step_prop_key(const std::string& sid, const char* prop) {
  return sid.empty() ? std::string(prop) : sid + ":" + prop;
}

std::string moment_fx_step_word_fallback(Doc& d, int owner,
                                         const std::string& sid,
                                         const char* prop,
                                         bool* usedFallback) {
  if (usedFallback) *usedFallback = false;
  std::string w = doc_word(d, owner, moment_fx_step_prop_key(sid, prop).c_str());
  if (w.empty() && !sid.empty()) {
    w = doc_word(d, owner, prop);
    if (usedFallback) *usedFallback = !w.empty();
  }
  return w;
}

void moment_fx_parse_hex_rgb(const std::string& word, float out[3]) {
  out[0] = out[1] = out[2] = 0.f;
  const size_t sp = word.find_first_of(" @");
  const std::string_view tok = sp == std::string::npos
                                   ? std::string_view(word)
                                   : std::string_view(word).substr(0, sp);
  float rgba[4];
  if (parse_hex_rgba(tok, rgba, /*allow_alpha=*/true, /*allow_hash=*/true)) {
    out[0] = rgba[0];
    out[1] = rgba[1];
    out[2] = rgba[2];
  }
}

int moment_fx_resolve_mask_layer(Doc& d, int layer, const std::string& sid,
                                 double now,
                                 const std::unordered_map<int, int>& belowMap) {
  bool usedFallback = false;
  const std::string mw =
      moment_fx_step_word_fallback(d, layer, sid, "effect_mask", &usedFallback);
  if (mw == "below") {
    const auto it = belowMap.find(layer);
    return it != belowMap.end() ? it->second : 0;
  }
  if (mw != "layer") return 0;
  const std::string lk =
      (sid.empty() || usedFallback)
          ? "effect_mask_layer"
          : moment_fx_step_prop_key(sid, "effect_mask_layer");
  int ref = (int)std::lround(doc_number(d, layer, lk.c_str(), now, 0));
  if (ref <= 0 && !sid.empty() && !usedFallback)
    ref = (int)std::lround(doc_number(d, layer, "effect_mask_layer", now, 0));
  return ref;
}

bool moment_fx_ortho_model(const ThingFx& fx, math::mat4& outModel) {
  const double across = fx.ortho[0] + fx.ortho[1];
  const double tall = fx.ortho[2] + fx.ortho[3];
  if (across <= 1e-9 || tall <= 1e-9) return false;
  outModel = fx.square *
             math::mat4::translation(math::double3{
                 (fx.ortho[1] - fx.ortho[0]) / 2.0,
                 (fx.ortho[3] - fx.ortho[2]) / 2.0, 0.0}) *
             math::mat4::scaling(math::double3{across / 2.0, tall / 2.0, 1.0});
  return true;
}

bool moment_fx_mask_homography(Doc& d, const ThingFx& dst, int refLayer,
                               double now, WGPUTexture& outWgpu,
                               const Canvas2D*& outCanvas,
                               const ScreenStack*& outStack, float outH[12]) {
  outWgpu = nullptr;
  outCanvas = nullptr;
  outStack = nullptr;
  if (refLayer <= 0 || !dst.camera || !d.stage) return false;
  const Stage& s = *d.stage;
  math::mat4 refModel;
  bool haveModel = false;
  if (ThingFx* refFx = layer_fx_of(d, refLayer)) {
    if (thing_fx_seen_wgpu(refFx->st) ||
        stage_wgpu_of(s, thing_fx_seen(refFx->st))) {
      outStack = &refFx->st;
      if (refFx->world) {
        if (!moment_fx_ortho_model(*refFx, refModel)) return false;
        haveModel = true;
      } else {
        return screen_ref_mask_homography(s, dst, *refFx, outH);
      }
    }
  }
  if (!haveModel) {
    const DocShownLayer* sh = shown_of(d, refLayer);
    if (!sh) return false;
    if (sh->drawn && sh->drawn->target) {
      outCanvas = sh->drawn;
    } else {
      outWgpu = doc_layer_picture_wgpu(d, refLayer);
      if (!outWgpu && sh->drawn && sh->drawn->sheet)
        outWgpu = d.stage->whiteWgpu
                      ? d.stage->whiteWgpu
                      : stage_wgpu_of(*d.stage, white_point(*d.stage));
      if (!outWgpu) return false;
    }
    const Mesh* mesh = sh->drawn
                           ? sh->drawn->sheet
                           : (sh->video ? sh->video->sheet : nullptr);
    float2 shHalf{0.f};
    if (!moment_fx_mesh_half_extents(mesh, shHalf) || shHalf.x <= 1e-6f ||
        shHalf.y <= 1e-6f)
      return false;
    refModel = doc_shown_at(d, refLayer, now) *
               math::mat4::scaling(math::double3{shHalf.x, shHalf.y, 1.0});
  }
  const math::mat4 m =
      stage_cam_proj(dst.camera) * stage_cam_view(dst.camera) * refModel;
  const double h[3][3] = {{m[0][0], m[1][0], m[3][0]},
                          {m[0][1], m[1][1], m[3][1]},
                          {m[0][3], m[1][3], m[3][3]}};
  return invert_3x3(h, outH);
}

bool moment_fx_layer_grade_spec(Doc& d, int layer, std::string& tmWord,
                                std::vector<std::string>& told) {
  tmWord.clear();
  told.clear();
  if (doc_word(d, layer, "kind") == "environment") return false;
  tmWord = doc_word(d, layer, "tone_mapping");
  const double now = d.stage ? d.stage->now : 0.0;
  for (const std::string& file : doc_fx_list(d, layer))
    if (DocScript* sc = doc_script_of(d, file); sc && sc->viewer)
      told.push_back(viewer_said(file, sc->parameters, [&](size_t k) {
        return doc_number(d, layer, sc->names[k].c_str(), now,
                          sc->parameters[k].usual);
      }));
  return !tmWord.empty() || !told.empty();
}

bool moment_fx_layer_has_grade(Doc& d, int layer) {
  std::string tmWord;
  std::vector<std::string> told;
  return moment_fx_layer_grade_spec(d, layer, tmWord, told);
}

std::string moment_fx_build_steps(Doc& d, int layer, double now,
                                  ThingFx* outFx) {
  const DocFxDual dual = doc_fx_dual_steps(d, layer, now);
  const bool dualBranch = dual.active && !dual.cascade;
  std::vector<std::string> steps = (dual.active && dual.cascade) ? dual.steps
                                   : dualBranch                  ? dual.a
                                                                 : doc_fx_steps_with_ids(d, layer);
  if (dualBranch) steps.insert(steps.end(), dual.b.begin(), dual.b.end());
  std::vector<float> weights =
      (dual.active && dual.cascade) ? dual.weights : std::vector<float>{};
  if (outFx) {
    outFx->stepOwners.assign(steps.size(), layer);
    outFx->fxOwnerByFile.clear();
    for (const std::string& st : steps) outFx->fxOwnerByFile[st] = layer;
  }
  if (!dualBranch) {
    for (const int g : doc_each_groups_for(d, layer))
      for (const std::string& st : doc_fx_steps_with_ids(d, g)) {
        steps.push_back(st);
        if (dual.active && dual.cascade) weights.push_back(1.0f);
        if (outFx) {
          outFx->stepOwners.push_back(g);
          outFx->fxOwnerByFile[st] = g;
        }
      }
  }
  const std::string joined = doc_fx_join(steps);
  if (outFx) {
    thing_effects(*d.stage, outFx->st, joined);
    outFx->st.stepWeights = std::move(weights);
    outFx->st.dualActive = dualBranch;
    outFx->st.dualSplit = dualBranch ? dual.a.size() : 0;
    outFx->st.dualU = dualBranch ? (float)dual.u : 0.f;
  }
  return joined;
}

WGPUTexture doc_layer_picture_wgpu(Doc& d, int refLayer) {
  if (refLayer <= 0) return nullptr;
  if (ThingFx* fx = layer_fx_of(d, refLayer)) {
    if (WGPUTexture w = thing_fx_seen_wgpu(fx->st)) return w;
    if (Texture* pic = thing_fx_seen(fx->st); pic && d.stage)
      if (WGPUTexture w = stage_wgpu_of(*d.stage, pic)) return w;
  }
  const DocShownLayer* sh = shown_of(d, refLayer);
  if (!sh) return nullptr;
  if (sh->drawn)
    return sh->drawn->target
               ? sh->drawn->target
               : (d.stage ? stage_wgpu_of(*d.stage, sh->drawn->texture)
                          : nullptr);
  if (!sh->video || !sh->video->shown) return nullptr;
  if (const auto p = sh->video->seen.find(sh->video->shown);
      p != sh->video->seen.end() && p->second.inAccess)
    if (WGPUTexture w = p->second.shared.load(std::memory_order_acquire))
      return w;
  return (d.stage && sh->video->cpuLight)
             ? stage_wgpu_of(*d.stage, sh->video->cpuLight)
             : nullptr;
}

bool doc_holds_fx(Doc& d, int layer) {
  return doc_word(d, layer, "shape") == "null" &&
         !doc_group_is_each(d, layer) && doc_fx_any_screen(d, layer);
}

bool doc_layer_own_lighting(Doc& d, int layer) {
  if (doc_word(d, layer, "kind") == "environment") return false;
  return !doc_word(d, layer, "hdr_file").empty() ||
         !doc_word(d, layer, "room").empty() ||
         doc_number(d, layer, "use_scene_lights", d.stage ? d.stage->now : 0.0,
                    1.0) < 0.5;
}

bool doc_own_fx(Doc& d, int layer) {
  if (doc_group_is_each(d, layer)) return false;
  if (doc_layer_own_lighting(d, layer) || moment_fx_layer_has_grade(d, layer))
    return true;
  const DocShownLayer* sh = shown_of(d, layer);
  if (sh && sh->shape && sh->shape->objects) {
    // Direct 3D meshes deform in-place; only non-points FX need offscreen passes.
    for (const std::string& w : doc_fx_steps(d, layer))
      if (!points_is(w) && doc_fx_files({w})) return true;
  } else if (doc_fx_any_screen(d, layer)) {
    return true;
  }
  for (const int g : doc_each_groups_for(d, layer))
    if (doc_fx_any_screen(d, g)) return true;
  // Render 2d-space 3D layers and translucent/blended extruded shapes offscreen
  // so hardware Z-buffering resolves self-occlusion before flat sheet compositing.
  const double now = d.stage ? d.stage->now : 0.0;
  if (extruded_needs_flat_sheet(d, layer, sh, now)) return true;
  return sh && sh->space == 2 &&
         (sh->solid || sh->shape ||
          (sh->drawn && sh->drawn->boxed.z > 0.f &&
           doc_extruded(d, layer, now)));
}

namespace {

// Samples live 4-band audio + beat onset across active audio layers for GPU
// vertex deformers (`@auto audio: vec4f`, `@auto beat: f32`).
void sample_stage_audio_for_points(Doc& d, double now, float audio[4],
                                   float& beat) {
  audio[0] = audio[1] = audio[2] = audio[3] = 0.f;
  beat = 0.f;
  for (const int t : doc_laid(d)) {
    if (!core::is_audio_kind(doc_word(d, t, "kind"))) continue;
    double sampleAt = 0.0, vol = 0.0;
    if (!doc_audio_sample_time(d, t, now, &sampleAt, &vol) || vol <= 0.0)
      continue;
    const std::string heard = doc_resolve_file(d, doc_word(d, t, "file"));
    const SoundRead* read = heard.empty() ? nullptr : sound_of(heard);
    if (!read) continue;
    const SoundAudioBands b = sound_audio_bands(read, sampleAt);
    const SoundAudioBands prev =
        sound_audio_bands(read, std::max(0.0, sampleAt - 0.04));
    const float v = (float)vol;
    audio[0] = std::max(audio[0], b.bass * v);
    audio[1] = std::max(audio[1], b.low_mid * v);
    audio[2] = std::max(audio[2], b.high_mid * v);
    audio[3] = std::max(audio[3], b.treble * v);
    const float onset =
        std::clamp((b.energy - prev.energy) * 5.0f, 0.0f, 1.0f) * v;
    beat = std::max(beat, onset);
  }
}

}  // namespace

std::vector<PointsStep> doc_points_steps(Doc& d, int layer) {
  std::vector<PointsStep> out;
  const double now = d.stage ? d.stage->now : 0.0;
  float stageAudio[4] = {0.f, 0.f, 0.f, 0.f};
  float stageBeat = 0.f;
  bool audioSampled = false;
  const auto collectFrom = [&](int owner) {
    const EvalCtx ctx = doc_each_eval_ctx(d, owner, layer, now);
    for (const std::string& entry : doc_fx_entries(d, owner)) {
      const std::string path = fx_entry_path(entry);
      const DocScript* sc = points_is(path) ? doc_script_of(d, path) : nullptr;
      if (!sc) continue;
      if (!audioSampled) {
        sample_stage_audio_for_points(d, now, stageAudio, stageBeat);
        audioSampled = true;
      }
      const std::string id = doc_fx_values_id(d, entry);
      PointsStep st;
      st.file = path;
      std::copy(stageAudio, stageAudio + 4, st.audio);
      st.beat = stageBeat;
      st.knobs.reserve(sc->parameters.size());
      for (size_t i = 0; i < sc->parameters.size(); ++i)
        if (sc->parameters[i].kind != "select") {
          const float val = (float)doc_number(
              d, owner, moment_fx_step_prop_key(id, sc->names[i].c_str()).c_str(),
              ctx, sc->parameters[i].usual);
          st.knobs.push_back(val);
          st.namedKnobs[sc->parameters[i].name] = val;
        }
      out.push_back(std::move(st));
    }
  };
  collectFrom(layer);
  for (const int g : doc_each_groups_for(d, layer)) collectFrom(g);
  return out;
}

bool layer_uses_comp_camera(Doc& d, int layer) {
  const double now = d.stage ? d.stage->now : 0.0;
  for (const std::string& entry : doc_fx_entries(d, layer)) {
    const std::string key = doc_screen_parameter(
        fx_entry_path(entry), "sync_camera", fx_entry_id(entry));
    if (doc_number(d, layer, key.c_str(), now, 0.0) > 0.5) return true;
  }
  return false;
}

bool doc_layer_stands(Doc& d, int layer, ThingFx& e) {
  std::string fxSpace = doc_word(d, layer, "effect_space");
  if (fxSpace.empty()) {
    for (const std::string& entry : doc_fx_entries(d, layer)) {
      const std::string sid = doc_fx_values_id(d, entry);
      if (sid.empty()) continue;
      fxSpace = doc_word(
          d, layer, moment_fx_step_prop_key(sid, "effect_space").c_str());
      if (!fxSpace.empty()) break;
    }
  }
  if (fxSpace == "screen") return false;
  const bool forceObject = fxSpace == "object";
  if (!forceObject &&
      (doc_layer_own_lighting(d, layer) ||
       doc_word(d, layer, "depth_composite") == "z_merge" ||
       moment_fx_layer_has_grade(d, layer)))
    return false;
  thing_effects(*d.stage, e.st,
                moment_fx_build_steps(d, layer, d.stage->now));
  const bool externalBlocked =
      e.st.hasExternalSteps() &&
      (!e.st.externalStepsWorldEligible() || layer_uses_comp_camera(d, layer));
  if (e.st.readsBackdropDirect || (!forceObject && e.st.wide) ||
      externalBlocked || doc_holds_fx(d, layer) ||
      any_layer_fx_matches(d, layer, [](const std::string& w) {
        return solid_is(w) || points_is(w);
      }))
    return false;
  const DocShownLayer* sh = shown_of(d, layer);
  float2 half{0.f};
  float deep = 0.f;
  return sh && !sh->solid && !sh->shape && doc_members(d, layer) == 1 &&
         doc_half(d, layer, &half, &deep) && deep == 0.f;
}

bool doc_layer_shows(Doc& d, int layer, ThingFx& e) {
  const std::string dc = doc_word(d, layer, "depth_composite");
  if (dc == "layer" ||
      (dc != "z_merge" && !doc_layer_own_lighting(d, layer) &&
       moment_fx_layer_has_grade(d, layer)))
    return false;
  thing_effects(*d.stage, e.st,
                moment_fx_build_steps(d, layer, d.stage->now));
  if (any_layer_fx_matches(d, layer, solid_is)) return false;
  const DocShownLayer* sh = shown_of(d, layer);
  if (dc != "z_merge" &&
      extruded_needs_flat_sheet(d, layer, sh, d.stage ? d.stage->now : 0.0))
    return false;
  float2 half{0.f};
  float deep = 0.f;
  const bool is3dMesh =
      sh && (sh->solid || (sh->shape && !sh->grains && !sh->sketch) ||
             (doc_half(d, layer, &half, &deep) && deep > 0.f));
  return is3dMesh && sh->space != 2 && !e.st.readsBehind && !e.st.wide &&
         !e.st.hasExternalSteps();
}

}  // namespace motolii
