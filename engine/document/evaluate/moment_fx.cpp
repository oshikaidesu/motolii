#include "document/evaluate/moment_fx.h"

#include <filament/ColorGrading.h>
#include <filament/ColorSpace.h>
#include <filament/TextureSampler.h>
#include <filament/ToneMapper.h>
#include <filament/Viewport.h>
#include <viewer/Settings.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <memory>
#include <set>
#include <sstream>
#include <tuple>
#include <unordered_map>
#include <unordered_set>

#include "base/hash.h"
#include "community/three/solid_three.h"
#include "document/card_table.h"
#include "document/core_bridge.h"
#include "document/edit/arrange.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/shown.h"
#include "document/kinds.h"
#include "document/marks.h"
#include "document/scripts/scripts.h"
#include "media/video_layer.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/canvas/canvas_extrude.h"
#include "stage/effects/screen_pool.h"
#include "stage/effects/viewer_settings.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_layers.h"

namespace motolii {

namespace math = filament::math;
using filament::Camera;
using filament::MaterialInstance;
using filament::RenderableManager;
using filament::RenderTarget;
using filament::Texture;
using filament::TextureSampler;
using filament::math::float2;
using filament::math::float3;
using filament::math::mat4f;

namespace {
// Parses a 6-digit hex colour prefix (ignoring optional gradient stop suffixes
// like "@0") into [0, 1] sRGB floats.
void parse_hex_rgb(const std::string& word, float out[3]) {
  out[0] = out[1] = out[2] = 0.f;
  const size_t sp = word.find_first_of(" @");
  const std::string tok = sp == std::string::npos ? word : word.substr(0, sp);
  const std::string hex =
      (!tok.empty() && tok[0] == '#') ? tok.substr(1) : tok;
  if (hex.size() < 6) return;
  char* end = nullptr;
  const unsigned long v = std::strtoul(hex.substr(0, 6).c_str(), &end, 16);
  if (!end || *end != '\0') return;
  out[0] = (float)((v >> 16) & 0xFF) / 255.f;
  out[1] = (float)((v >> 8) & 0xFF) / 255.f;
  out[2] = (float)(v & 0xFF) / 255.f;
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
  // Adjugate is transpose of cofactor matrix.
  outH[0] = (float)(c00 * inv);
  outH[1] = (float)(c10 * inv);
  outH[2] = (float)(c20 * inv);
  outH[3] = 0.f;
  outH[4] = (float)(c01 * inv);
  outH[5] = (float)(c11 * inv);
  outH[6] = (float)(c21 * inv);
  outH[7] = 0.f;
  outH[8] = (float)(c02 * inv);
  outH[9] = (float)(c12 * inv);
  outH[10] = (float)(c22 * inv);
  outH[11] = 0.f;
  return true;
}

// Finds the nearest visible layer drawn directly below `layer` in stack order.
int doc_layer_below(Doc& d, int layer) {
  const std::vector<int> laid = doc_laid(d);
  int prev = 0;
  for (int id : laid) {
    if (id == layer) return prev;
    const std::string kind = doc_word(d, id, "kind");
    if (doc_among(doc_visible_kinds, kind) &&
        !(kind == "shape" && doc_word(d, id, "shape") == "null"))
      prev = id;
  }
  return 0;
}

// Per-frame cache computed once at the start of `s.aim` under `d.lock`.
struct FrameAimCache {
  std::unordered_map<int, int> belowMap;
  std::unordered_set<int> maskSources;
};

// Resolves an effect step's external mask source layer ID (0 if none).
int resolve_effect_mask_layer(
    Doc& d, int layer, const std::string& sid, double now,
    const std::unordered_map<int, int>* belowMap = nullptr) {
  const std::string mk =
      sid.empty() ? std::string("effect_mask") : sid + ":effect_mask";
  std::string mw = doc_word(d, layer, mk.c_str());
  bool usedFallback = false;
  if (mw.empty() && !sid.empty()) {
    mw = doc_word(d, layer, "effect_mask");
    usedFallback = !mw.empty();
  }
  if (mw == "below") {
    if (belowMap) {
      const auto it = belowMap->find(layer);
      return it != belowMap->end() ? it->second : 0;
    }
    return doc_layer_below(d, layer);
  }
  if (mw == "layer") {
    const std::string lk =
        (sid.empty() || usedFallback) ? std::string("effect_mask_layer")
                                      : sid + ":effect_mask_layer";
    int ref = (int)std::lround(doc_number(d, layer, lk.c_str(), now, 0));
    if (ref <= 0 && !sid.empty() && !usedFallback)
      ref = (int)std::lround(doc_number(d, layer, "effect_mask_layer", now, 0));
    return ref;
  }
  return 0;
}

// Builds the world-space model matrix for a standing ThingFx ortho plane.
bool thing_fx_ortho_model(const ThingFx& fx, math::mat4& outModel) {
  const double across = fx.ortho[0] + fx.ortho[1],
               tall = fx.ortho[2] + fx.ortho[3];
  if (across <= 1e-9 || tall <= 1e-9) return false;
  outModel = fx.square *
             math::mat4::translation(math::double3{
                 (fx.ortho[1] - fx.ortho[0]) / 2.0,
                 (fx.ortho[3] - fx.ortho[2]) / 2.0, 0.0}) *
             math::mat4::scaling(math::double3{across / 2.0, tall / 2.0, 1.0});
  return true;
}

// Resolves `refLayer`'s picture texture and 3x3 inverse homography mapping
// `dst`'s effect NDC (x, y, 1) to `refLayer`'s local [-1, 1]^2 plane.
bool doc_mask_homography(Doc& d, const ThingFx& dst, int refLayer, double now,
                         Texture*& outTex, float outH[12]) {
  outTex = nullptr;
  if (refLayer <= 0 || !dst.camera || !d.stage) return false;
  const Stage& s = *d.stage;
  math::mat4 refModel;
  bool haveModel = false;
  if (const auto fxIt = d.effects.layerFx.find(refLayer);
      fxIt != d.effects.layerFx.end()) {
    const ThingFx& refFx = fxIt->second;
    Texture* pic = thing_fx_seen(refFx.st);
    if (pic) {
      outTex = pic;
      if (refFx.world) {
        if (!thing_fx_ortho_model(refFx, refModel)) return false;
        haveModel = true;
      } else {
        // Screen-space effect layer: map through stage NDC.
        const double rw = refFx.box[2] - refFx.box[0],
                     rh = refFx.box[3] - refFx.box[1];
        if (rw <= 1e-9 || rh <= 1e-9) return false;
        const double rx0 = 2.0 * refFx.box[0] / s.w - 1.0,
                     rx1 = 2.0 * refFx.box[2] / s.w - 1.0,
                     ry0 = 1.0 - 2.0 * refFx.box[3] / s.h,
                     ry1 = 1.0 - 2.0 * refFx.box[1] / s.h;
        if (!dst.world) {
          const double dx0 = 2.0 * dst.box[0] / s.w - 1.0,
                       dx1 = 2.0 * dst.box[2] / s.w - 1.0,
                       dy0 = 1.0 - 2.0 * dst.box[3] / s.h,
                       dy1 = 1.0 - 2.0 * dst.box[1] / s.h;
          const double sx = (dx1 - dx0) / (rx1 - rx0),
                       sy = (dy1 - dy0) / (ry1 - ry0);
          const double tx = ((dx0 + dx1) - (rx0 + rx1)) / (rx1 - rx0),
                       ty = ((dy0 + dy1) - (ry0 + ry1)) / (ry1 - ry0);
          outH[0] = (float)sx, outH[1] = 0.f, outH[2] = (float)tx, outH[3] = 0.f;
          outH[4] = 0.f, outH[5] = (float)sy, outH[6] = (float)ty, outH[7] = 0.f;
          outH[8] = 0.f, outH[9] = 0.f, outH[10] = 1.f, outH[11] = 0.f;
          return true;
        }
        math::mat4 dstModel;
        if (!s.camera || !thing_fx_ortho_model(dst, dstModel)) return false;
        const math::mat4 mStage =
            s.camera->getProjectionMatrix() * s.camera->getViewMatrix() * dstModel;
        const double ax = 2.0 / (rx1 - rx0), bx = -(rx0 + rx1) / (rx1 - rx0);
        const double ay = 2.0 / (ry1 - ry0), by = -(ry0 + ry1) / (ry1 - ry0);
        outH[0] = (float)(ax * mStage[0][0] + bx * mStage[0][3]);
        outH[1] = (float)(ax * mStage[1][0] + bx * mStage[1][3]);
        outH[2] = (float)(ax * mStage[3][0] + bx * mStage[3][3]);
        outH[3] = 0.f;
        outH[4] = (float)(ay * mStage[0][1] + by * mStage[0][3]);
        outH[5] = (float)(ay * mStage[1][1] + by * mStage[1][3]);
        outH[6] = (float)(ay * mStage[3][1] + by * mStage[3][3]);
        outH[7] = 0.f;
        outH[8] = (float)mStage[0][3];
        outH[9] = (float)mStage[1][3];
        outH[10] = (float)mStage[3][3];
        outH[11] = 0.f;
        return true;
      }
    }
  }
  if (!haveModel) {
    const auto shIt = d.on_stage.shown.find(refLayer);
    if (shIt == d.on_stage.shown.end()) return false;
    outTex = doc_layer_picture_texture(d, refLayer);
    // Solid-color rect shapes skip allocating a Canvas2D texture and shade
    // their quad directly; white_point gives alpha=1 inside the quad's [0,1] UV.
    if (!outTex && shIt->second.drawn && shIt->second.drawn->sheet)
      outTex = white_point(*d.stage);
    if (!outTex) return false;
    const Mesh* mesh = shIt->second.drawn   ? shIt->second.drawn->sheet
                       : shIt->second.video ? shIt->second.video->sheet
                                            : nullptr;
    if (!mesh || mesh->pos.empty()) return false;
    float2 shHalf{0.f};
    for (const float3& p : mesh->pos) {
      shHalf.x = std::max(shHalf.x, std::fabs(p.x));
      shHalf.y = std::max(shHalf.y, std::fabs(p.y));
    }
    if (shHalf.x <= 1e-6f || shHalf.y <= 1e-6f) return false;
    refModel = doc_shown_at(d, refLayer, now) *
               math::mat4::scaling(math::double3{shHalf.x, shHalf.y, 1.0});
  }
  const math::mat4 m =
      dst.camera->getProjectionMatrix() * dst.camera->getViewMatrix() * refModel;
  const double h[3][3] = {
      {m[0][0], m[1][0], m[3][0]},
      {m[0][1], m[1][1], m[3][1]},
      {m[0][3], m[1][3], m[3][3]},
  };
  return invert_3x3(h, outH);
}

// Rebinds any clipping matte sampling `layer`'s post-effect image after
// thing_fx_textures recreates its textures in s.aim (before render).
void refresh_matte_picture(Doc& d, int layer, Texture* pic) {
  if (!pic) return;
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  for (auto& [cutLayer, cut] : d.on_stage.cuts) {
    if (cut.from == layer && cut.matte >= 0 && cut.tex != pic) {
      matte_picture(*d.stage, cut.matte, pic);
      cut.tex = pic;
    }
  }
}
// Returns true when a non-environment object layer defines its own tone mapping
// (`tone_mapping` property) or carries a Filament viewer `.json` effect
// (colorGrading, bloom, fog, vignette, ssao, ssr, taa, dof), so it renders
// through its own ThingFx::view with post-processing on.
bool doc_layer_grade_spec(Doc& d, int layer, std::string& tmWord,
                          std::vector<std::string>& told) {
  tmWord.clear();
  told.clear();
  if (doc_word(d, layer, "kind") == "environment") return false;
  tmWord = doc_word(d, layer, "tone_mapping");
  const double now = d.stage ? d.stage->now : 0.0;
  for (const std::string& file : doc_fx_list(d, layer)) {
    if (DocScript* sc = doc_script_of(d, file); sc && sc->viewer) {
      told.push_back(viewer_said(file, sc->parameters, [&](size_t k) {
        return doc_number(d, layer, sc->names[k].c_str(), now,
                          sc->parameters[k].usual);
      }));
    }
  }
  return !tmWord.empty() || !told.empty();
}
}  // namespace

Texture* doc_layer_picture_texture(Doc& d, int refLayer) {
  if (refLayer <= 0) return nullptr;
  if (const auto fxIt = d.effects.layerFx.find(refLayer);
      fxIt != d.effects.layerFx.end()) {
    if (Texture* pic = thing_fx_seen(fxIt->second.st)) return pic;
  }
  const auto shIt = d.on_stage.shown.find(refLayer);
  if (shIt == d.on_stage.shown.end()) return nullptr;
  const DocShownLayer& sh = shIt->second;
  if (sh.drawn && sh.drawn->texture) return sh.drawn->texture;
  if (sh.video) {
    if (const auto p = sh.video->seen.find(sh.video->shown);
        p != sh.video->seen.end() && p->second.light)
      return p->second.light;
    if (sh.video->cpuLight) return sh.video->cpuLight;
  }
  return nullptr;
}

bool doc_holds_fx(Doc& d, int layer) {
  if (doc_word(d, layer, "shape") != "null") return false;
  if (doc_group_is_each(d, layer)) return false;
  return doc_fx_any_screen(d, layer);
}
bool doc_layer_has_temporal(Doc& d, int layer) {
  const std::string tm = doc_word(d, layer, "temporal_mode");
  return !tm.empty() && tm != "none";
}

bool doc_layer_has_deposit(Doc& d, int layer) {
  return !doc_word(d, layer, "deposit_field").empty();
}

bool doc_layer_reads_field(Doc& d, int layer) {
  if (doc_word(d, layer, "effect_mask") == "field") return true;
  for (const std::string& entry : doc_fx_entries(d, layer)) {
    const std::string id = doc_fx_values_id(d, entry);
    if (!id.empty() && doc_word(d, layer, (id + ":effect_mask").c_str()) == "field")
      return true;
  }
  if (const core::Layer* cl = d.core.layer(layer)) {
    for (const auto& [pname, prop] : cl->properties) {
      if (prop.hasWord && prop.word.rfind("field:", 0) == 0) return true;
    }
  }
  return false;
}

bool doc_layer_own_lighting(Doc& d, int layer) {
  if (doc_word(d, layer, "kind") == "environment") return false;
  if (!doc_word(d, layer, "hdr_file").empty() ||
      !doc_word(d, layer, "room").empty())
    return true;
  const double now = d.stage ? d.stage->now : 0.0;
  if (doc_number(d, layer, "use_scene_lights", now, 1.0) < 0.5) return true;
  return false;
}

bool doc_own_fx(Doc& d, int layer) {
  if (doc_group_is_each(d, layer)) return false;
  if (doc_layer_has_temporal(d, layer) || doc_layer_has_deposit(d, layer) ||
      doc_layer_own_lighting(d, layer))
    return true;
  {
    std::string tmWord;
    std::vector<std::string> told;
    if (doc_layer_grade_spec(d, layer, tmWord, told)) return true;
  }
  const auto shown = d.on_stage.shown.find(layer);
  const bool has_direct_mesh =
      shown != d.on_stage.shown.end() && shown->second.shape &&
      shown->second.shape->objects;
  const std::vector<std::string> steps = doc_fx_steps(d, layer);
  if (has_direct_mesh) {
    // Direct 3D meshes deform in-place via mesh_points_deform; only non-points
    // effects (pixel shaders or solid_is overrides) need an offscreen pass.
    for (const std::string& w : steps)
      if (!points_is(w) && doc_fx_files({w})) return true;
  } else if (doc_fx_any_screen(d, layer)) {
    return true;
  }
  for (const int g : doc_each_groups_for(d, layer)) {
    if (doc_fx_any_screen(d, g)) return true;
  }
  // A 3D solid or extruded layer placed in `2d` space renders in its own
  // depth-tested offscreen pass and composites in strict timeline order so
  // spinning 3D overlays never penetrate the 3D scene behind.
  if (shown != d.on_stage.shown.end() && shown->second.space == 2) {
    if (shown->second.solid || shown->second.shape) return true;
    if (shown->second.drawn && shown->second.drawn->boxed.z > 0.f &&
        doc_literal(d, layer, "scale_z", d.stage ? d.stage->now : 0.0, 1) !=
            0.0)
      return true;
  }
  return false;
}

std::vector<PointsStep> doc_points_steps(Doc& d, int layer) {
  std::vector<PointsStep> out;
  const double now = d.stage ? d.stage->now : 0.0;
  const auto collectFrom = [&](int owner) {
    const EvalCtx ctx = doc_each_eval_ctx(d, owner, layer, now);
    for (const std::string& entry : doc_fx_entries(d, owner)) {
      const std::string path = fx_entry_path(entry);
      if (!points_is(path)) continue;
      const DocScript* sc = doc_script_of(d, path);
      if (!sc) continue;
      const std::string id = doc_fx_values_id(d, entry);
      PointsStep st;
      st.file = path;
      st.knobs.reserve(sc->parameters.size());
      for (size_t i = 0; i < sc->parameters.size(); ++i) {
        if (sc->parameters[i].kind == "select") continue;
        const std::string key =
            id.empty() ? sc->names[i] : id + ":" + sc->names[i];
        st.knobs.push_back((float)doc_number(d, owner, key.c_str(), ctx,
                                             sc->parameters[i].usual));
      }
      out.push_back(std::move(st));
    }
  };
  collectFrom(layer);
  for (const int g : doc_each_groups_for(d, layer)) collectFrom(g);
  return out;
}
// Returns the effective FX step list string for `layer` at `now`, matching
// `doc_layers_fx` so `doc_layer_stands`/`doc_layer_shows` never thrash the rack
// (e.g. rebuilding AviUtl2 scripts every frame during a dual/cascade transition).
static std::string doc_fx_active_files(Doc& d, int layer, double now) {
  const DocFxDual dual = doc_fx_dual_steps(d, layer, now);
  if (dual.active && dual.cascade) return doc_fx_join(dual.steps);
  if (dual.active) {
    std::vector<std::string> both = dual.a;
    both.insert(both.end(), dual.b.begin(), dual.b.end());
    return doc_fx_join(both);
  }
  return doc_fx_join(doc_fx_steps_with_ids(d, layer));
}
bool doc_layer_stands(Doc& d, int layer, ThingFx& e) {
  if (doc_layer_has_temporal(d, layer) || doc_layer_has_deposit(d, layer) ||
      doc_layer_reads_field(d, layer) || doc_layer_own_lighting(d, layer) ||
      doc_word(d, layer, "depth_composite") == "z_merge")
    return false;
  {
    std::string tmWord;
    std::vector<std::string> told;
    if (doc_layer_grade_spec(d, layer, tmWord, told)) return false;
  }
  thing_effects(*d.stage, e.st, doc_fx_active_files(d, layer, d.stage->now));
  if (e.st.readsBackdropDirect || e.st.wide || e.st.hasExternalSteps() ||
      doc_holds_fx(d, layer))
    return false;
  for (const std::string& w : doc_fx_list(d, layer))
    if (solid_is(w) || points_is(w)) return false;
  const auto shown = d.on_stage.shown.find(layer);
  float2 half{0.f};
  float deep = 0.f;
  return shown != d.on_stage.shown.end() && !shown->second.solid &&
         !shown->second.shape && doc_members(d, layer) == 1 &&
         doc_half(d, layer, &half, &deep) && deep == 0.f;
}
bool doc_layer_shows(Doc& d, int layer, ThingFx& e) {
  if (doc_layer_has_temporal(d, layer) || doc_layer_has_deposit(d, layer) ||
      doc_layer_reads_field(d, layer))
    return false;
  const std::string dc = doc_word(d, layer, "depth_composite");
  if (dc == "layer") return false;
  const bool zMerge = (dc == "z_merge");
  const bool ownLight = doc_layer_own_lighting(d, layer);
  {
    std::string tmWord;
    std::vector<std::string> told;
    if (!zMerge && !ownLight && doc_layer_grade_spec(d, layer, tmWord, told))
      return false;
  }
  thing_effects(*d.stage, e.st, doc_fx_active_files(d, layer, d.stage->now));
  for (const std::string& w : doc_fx_list(d, layer))
    if (solid_is(w)) return false;
  const auto shown = d.on_stage.shown.find(layer);
  float2 half{0.f};
  float deep = 0.f;
  const bool is3dMesh =
      shown != d.on_stage.shown.end() &&
      (shown->second.solid ||
       (shown->second.shape && !shown->second.grains &&
        !shown->second.sketch) ||
       (doc_half(d, layer, &half, &deep) && deep > 0.f));
  return is3dMesh && shown->second.space != 2 && !e.st.readsBehind &&
         !e.st.wide && !e.st.hasExternalSteps();
}

namespace {

// Orders layer FX passes by the Reactive DAG's topological dependency order
// (producers before consumers, cycle-safe), breaking ties deepest-first so a
// group's children render before the group itself.
std::vector<std::pair<int, int>> sort_layer_fx_order(Doc& d) {
  std::vector<std::pair<int, int>> order;
  for (const auto& [layer, e] : d.effects.layerFx) {
    int deep = 0;
    for (int up = (int)doc_number(d, layer, "parent", 0, 0);
         up > 0 && deep < 64; up = (int)doc_number(d, up, "parent", 0, 0))
      ++deep;
    order.emplace_back(-deep, layer);
  }
  // Order layer FX passes by the Reactive DAG's topological dependency order
  // (producers before consumers, cycle-safe), breaking ties by depth.
  std::map<int, size_t> dagRank;
  for (size_t i = 0; i < d.dag_state.layer_fx_order.size(); ++i)
    dagRank[d.dag_state.layer_fx_order[i]] = i;
  const auto sortKey = [&](const std::pair<int, int>& p) {
    const auto it = dagRank.find(p.second);
    return std::tuple<int, size_t, int>(
        it != dagRank.end() ? 1 : 0, it != dagRank.end() ? it->second : 0,
        p.first);
  };
  std::stable_sort(order.begin(), order.end(),
                   [&](const auto& a, const auto& b) {
                     return sortKey(a) < sortKey(b);
                   });
  return order;
}

// Per-object ColorGrading / tone_mapping on e.view. Outputs linear Rec.709
// into st.shot so downstream WGSL effects and effected.mat (with toneKeep)
// composite onto the stage without double tone mapping.
void sync_layer_fx_grading(Doc& d, Stage& s, int layer, ThingFx& e) {
  std::string tmWord;
  std::vector<std::string> told;
  e.ownGrading = doc_layer_grade_spec(d, layer, tmWord, told);
  if (e.ownGrading) {
    const bool hasJsonGrade =
        std::any_of(told.begin(), told.end(), [](const std::string& t) {
          return t.find("\"colorGrading\"") != std::string::npos;
        });
    const std::string effTm =
        tmWord.empty() ? (doc_word(d, 0, "tone_mapping").empty()
                              ? std::string("pbr_neutral")
                              : doc_word(d, 0, "tone_mapping"))
                       : tmWord;
    std::string key = hasJsonGrade ? "json:" : "tm:" + effTm;
    if (hasJsonGrade)
      for (const std::string& t : told) key += t;
    if (e.gradedKey != key || !e.grading) {
      using namespace filament::color;
      filament::ColorGrading* next = nullptr;
      if (hasJsonGrade) {
        filament::viewer::Settings in;
        filament::viewer::JsonSerializer read;
        for (const std::string& t : told)
          read.readJson(t.c_str(), t.size(), &in);
        in.view.colorGrading.colorspace = Rec709 - Linear - D65;
        next = filament::viewer::createColorGrading(in.view.colorGrading,
                                                    s.engine);
      } else {
        next = filament::ColorGrading::Builder()
                   .quality(filament::ColorGrading::QualityLevel::HIGH)
                   .toneMapper(viewer_tone_mapper(effTm))
                   .outputColorSpace(Rec709 - Linear - D65)
                   .build(*s.engine);
      }
      e.view->setColorGrading(next);
      if (e.grading) s.engine->destroy(e.grading);
      e.grading = next;
      e.gradedKey = key;
    }
    e.view->setPostProcessingEnabled(true);
    e.view->setAntiAliasing(filament::View::AntiAliasing::NONE);
    filament::View::MultiSampleAntiAliasingOptions msaa{};
    msaa.enabled = true;
    msaa.sampleCount = 4;
    e.view->setMultiSampleAntiAliasingOptions(msaa);
    e.view->setAmbientOcclusionOptions(
        s.view->getAmbientOcclusionOptions());
    e.view->setScreenSpaceReflectionsOptions(
        s.view->getScreenSpaceReflectionsOptions());
    e.view->setBloomOptions({});
    e.view->setFogOptions({});
    e.view->setVignetteOptions({});
    e.view->setTemporalAntiAliasingOptions({});
    e.view->setDepthOfFieldOptions({});
    viewer_apply_view(e.view, told);
  } else {
    e.view->setPostProcessingEnabled(false);
    e.view->setAmbientOcclusionOptions({});
    e.view->setScreenSpaceReflectionsOptions({});
    if (e.grading) {
      e.view->setColorGrading(nullptr);
      s.engine->destroy(e.grading);
      e.grading = nullptr;
      e.gradedKey.clear();
    }
  }
}

// Resolves any Three.js solid shape and stacked points deformers in the layer's fx list.
void sync_layer_fx_solid(Doc& d, Stage& s, int layer, ThingFx& e) {
  e.solidFile.clear();
  // Last solid shape in the fx list wins.
  for (const std::string& w : doc_fx_list(d, layer))
    if (solid_is(w)) e.solidFile = w;
  const auto shownIt = d.on_stage.shown.find(layer);
  const bool has_direct_mesh =
      shownIt != d.on_stage.shown.end() &&
      ((shownIt->second.shape && shownIt->second.shape->objects) ||
       (shownIt->second.drawn && shownIt->second.drawn->cut &&
        shownIt->second.drawn->boxed.z > 0.f && shownIt->second.drawn->open &&
        shownIt->second.drawn->sheet &&
        shownIt->second.drawn->sheet->objects));
  e.pointsSteps = doc_points_steps(d, layer);
  // A flat layer with points deformers and no solid uses the shelf's Plane.
  // A 3D solid layer (or extruded 3D vector shape) deforms its own mesh
  // directly in evaluate_layers.
  if (e.solidFile.empty() && !e.pointsSteps.empty() && !has_direct_mesh) {
    std::string plane;
    for (const std::filesystem::path& folder : doc_folders("solids"))
      if (std::error_code wrong;
          std::filesystem::exists(folder / "Plane.js", wrong))
        plane = (folder / "Plane.js").generic_string();
    e.solidFile = plane;
  }
  // Build the solid with current parameters; remove it if no longer named.
  if (const DocScript* sc =
          e.solidFile.empty() ? nullptr : doc_script_of(d, e.solidFile)) {
    e.parameters.clear(), e.words.clear();
    for (size_t i = 0; i < sc->parameters.size(); ++i) {
      const ScriptParameter& k = sc->parameters[i];
      const std::string w = doc_word(d, layer, sc->names[i].c_str());
      if (k.kind != "select")
        e.parameters[k.name] =
            doc_number(d, layer, sc->names[i].c_str(), d.stage->now, k.usual);
      else
        e.words[k.name] =
            w.empty() ? k.words.substr(0, k.words.find(' ')) : w;
    }
    float2 half{0.5f};
    doc_half(d, layer, &half);
    e.size = 2.f * half;
    e.contours.clear(), e.contoursKey = 0;
    if (solid_reads(e.solidFile) && shownIt != d.on_stage.shown.end() &&
        shownIt->second.drawn &&
        canvas_vector_contours(shownIt->second.drawn, e.contours)) {
      uint64_t h = 14695981039346656037ull;
      for (const auto& ring : e.contours) {
        const size_t n = ring.size();
        h = fnv1a64(&n, sizeof n, h);
        if (n) h = fnv1a64(ring.data(), n * sizeof(float), h);
      }
      e.contoursKey = h;
    }
    thing_fx_solid(s, e, false);
  } else if (e.solid)
    take_off(s, e.solid), delete e.solid, e.solid = nullptr,
                                          e.solidSaid.clear();
  // Run stacked points deformers on e.solid (flat layers / solid_is).
  if (e.solid && !e.pointsSteps.empty()) {
    thing_fx_points(s, e);
  } else if (e.solid && e.points) {
    mesh_points_restore(s, e.solid, e.points);
  }
}

// Per-parameter numeric lookup callback for GPU effects (locks Doc only when needed).
ScreenNumbers make_layer_fx_numbers(Doc& d, int layer, ThingFx& e) {
  return [&d, layer = layer, &e = e](
                                  const std::string& file,
                                  const std::string& name, double usual) {
  // Fast lock-free paths using values cached once per frame in `s.aim`.
  if (name == "clip_time") return e.cachedClipTime;
  if (name == "clip_length") return e.cachedClipLength;
  if (name.rfind("layerRect_", 0) == 0) {
    if (!e.hasCachedLayerRect) return 0.0;
    const size_t i = std::string("xyzw").find(name.back());
    return i < 4 ? e.cachedLayerRect[i] : 0.0;
  }
  // Layer's box on the stage as shares, by last letter (xyzw).
  if (name.rfind("backdropBox_", 0) == 0) {
    const Stage& s = *d.stage;
    double work[4];
    thing_fx_work(s, work);
    const size_t i = std::string("xyzw").find(name.back());
    return i == 0   ? (e.box[0] - work[0]) / (work[2] - work[0])
           : i == 1 ? (e.box[1] - work[1]) / (work[3] - work[1])
           : i == 2 ? (e.box[2] - e.box[0]) / (work[2] - work[0])
                    : (e.box[3] - e.box[1]) / (work[3] - work[1]);
  }
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  // Time-sampled AviUtl2 track lookup: "aviutl.track.<var>@<clipSec>".
  if (name.rfind("aviutl.track.", 0) == 0) {
    const size_t atPos = name.find('@', 13);
    if (atPos != std::string::npos) {
      const std::string varName = name.substr(13, atPos - 13);
      const double sec = std::strtod(name.c_str() + atPos + 1, nullptr);
      const auto ownerIt = e.fxOwnerByFile.find(file);
      const int paramLayer =
          ownerIt != e.fxOwnerByFile.end() ? ownerIt->second : layer;
      const double start = doc_number(d, layer, "start", 0, 0);
      const std::string paramKey = doc_screen_parameter(
          fx_entry_path(file), varName, fx_entry_id(file));
      const EvalCtx ctx =
          doc_each_eval_ctx(d, paramLayer, layer, start + sec);
      return doc_number(d, paramLayer, paramKey.c_str(), ctx, usual);
    }
  }
  // An AviUtl2 script asking about the other layers.
  if (name.rfind("aviutl.", 0) == 0)
    return doc_aviutl_asked(d, layer, e.box, name, usual);
  // Position on image, rotation, extent — relative to the effect's box.
  if (name == "origin_x" || name == "origin_y" || name == "turn" ||
      name == "extent") {
    double frame[8];
    if (!doc_fx_frame(d, layer, e, frame)) return usual;
    return name == "origin_x"   ? frame[0] - e.box[0]
           : name == "origin_y" ? frame[1] - e.box[1]
           : name == "turn"     ? frame[4]
                                : std::max(frame[2], frame[3]);
  }
  if ((name == "blurLength" || name == "angle") &&
      file.ends_with("am_directionalblur.wgsl") &&
      doc_word(d, layer, "fx").find("am_directionalblur.wgsl") ==
          std::string::npos) {
    // Motion Blur: length and angle from the layer's movement while the
    // shutter is open. Only when the effect is from the setting, not fx.
    double open = 0.0, was[8], is[8];
    bool moves = false;
    const double now = d.stage->now;
    if (!doc_shutter(d, layer, now, &open, &moves) || !moves ||
        !doc_frame(d, layer, now - 0.5 * open, was) ||
        !doc_frame(d, layer, now + 0.5 * open, is))
      return 0.0;
    const double ppp = thing_fx_ppp(*d.stage);
    const math::double3 way = (doc_shown_at(d, layer, now + 0.5 * open)[3] -
                               doc_shown_at(d, layer, now - 0.5 * open)[3])
                                  .xyz;
    // Project movement onto the image's axes for a standing layer.
    const double dx = e.world ? dot(way, e.square[0].xyz) * e.own[4]
                              : is[0] - was[0],
                 dy = e.world ? -dot(way, e.square[1].xyz) * e.own[4]
                              : is[1] - was[1];
    // Angle points opposite to travel so blur trails behind the layer.
    return name == "blurLength" ? ppp * std::hypot(dx, dy)
                                : std::atan2(-dy, -dx) * 180.0 / M_PI;
  }
  // `file` is the numbers_key() — either "id:path" or just "path".
  // Extract the instance ID so the parameter is looked up under the
  // instance-keyed name ("a1b2c3:js_blur_intensity") when present.
  const auto ownerIt = e.fxOwnerByFile.find(file);
  const int paramLayer =
      ownerIt != e.fxOwnerByFile.end() ? ownerIt->second : layer;
  const std::string srcPath = fx_entry_path(file);
  const std::string paramKey =
      doc_screen_parameter(srcPath, name, fx_entry_id(file));
  // Select parameters are stored as words via doc_say (store.words), not as
  // numeric keyframes (store.keys); map the chosen word back to its index.
  if (const std::string chosen = doc_word(d, paramLayer, paramKey.c_str());
      !chosen.empty()) {
    if (const DocScript* sc = doc_script_of(d, srcPath)) {
      for (const ScriptParameter& sp : sc->parameters) {
        if (sp.name != name || sp.kind != "select" || sp.words.empty())
          continue;
        std::istringstream ws(sp.words);
        std::string tok;
        int idx = 0;
        while (ws >> tok) {
          if (tok == chosen) return (double)idx;
          ++idx;
        }
        break;
      }
    }
  }
  const EvalCtx ctx = doc_each_eval_ctx(d, paramLayer, layer, d.stage->now);
  return doc_number(d, paramLayer, paramKey.c_str(), ctx, usual);
};
}

// Projects standing-layer transitions onto the exact region behind the
// object's gizmo rectangle in `view_behind` clip space.
void aim_layer_fx_backdrop_homography(Stage& s, ThingFx& e) {
  e.st.hasBackdropHomography = false;
  if (e.world && e.st.readsBehind) {
    const filament::Camera* cam =
        s.view_behind ? &s.view_behind->getCamera() : s.camera;
    math::mat4 dstModel;
    if (cam && thing_fx_ortho_model(e, dstModel)) {
      const math::mat4 m =
          cam->getProjectionMatrix() * cam->getViewMatrix() * dstModel;
      e.st.backdropHomography[0] = (float)m[0][0];
      e.st.backdropHomography[1] = (float)m[1][0];
      e.st.backdropHomography[2] = (float)m[3][0];
      e.st.backdropHomography[3] = 0.f;
      e.st.backdropHomography[4] = (float)m[0][1];
      e.st.backdropHomography[5] = (float)m[1][1];
      e.st.backdropHomography[6] = (float)m[3][1];
      e.st.backdropHomography[7] = 0.f;
      e.st.backdropHomography[8] = (float)m[0][3];
      e.st.backdropHomography[9] = (float)m[1][3];
      e.st.backdropHomography[10] = (float)m[3][3];
      e.st.backdropHomography[11] = 0.f;
      e.st.hasBackdropHomography = true;
    }
  }
}

// Populates cached layerRect, clip timing, external effect mask homographies,
// and flat-bypass state once under lock (after `e.camera` is aimed).
bool aim_layer_fx_composites(Stage& s, Doc& d, int layer, ThingFx& e,
                             const FrameAimCache& aimCache) {
  bool hasExternalEffectMask = false;
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const double now = d.stage->now;
    for (size_t si = 0; si < e.st.stepComposites.size(); ++si) {
      StepComposite& c = e.st.stepComposites[si];
      if (c.maskAuto || c.maskMode != StepComposite::MaskExternal) continue;
      if (!c.maskFieldName.empty()) {
        c.externalMask = nullptr;
        c.externalMaskMesh = nullptr;
        const float eye[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
        std::copy(eye, eye + 12, c.maskHomography);
        hasExternalEffectMask = true;
        continue;
      }
      const std::string& sid =
          si < e.st.stepIds.size() ? e.st.stepIds[si] : std::string();
      const int ref =
          resolve_effect_mask_layer(d, layer, sid, now, &aimCache.belowMap);
      c.externalMask = nullptr;
      c.externalMaskMesh = nullptr;
      if (ref > 0 && ref != layer) {
        const auto shIt = d.on_stage.shown.find(ref);
        const bool refHasFx = d.effects.layerFx.count(ref) > 0;
        // Triangulated vector shapes & text (`Canvas2D::cut` with no
        // texture) are rasterized directly through `e.camera` so circles,
        // stars, paths, and text mask pixel-for-pixel.
        if (!refHasFx && shIt != d.on_stage.shown.end() &&
            shIt->second.drawn && shIt->second.drawn->cut &&
            !shIt->second.drawn->texture && shIt->second.drawn->sheet &&
            shIt->second.drawn->sheet->vb &&
            shIt->second.drawn->sheet->ib) {
          c.externalMaskMesh = shIt->second.drawn->sheet;
          c.externalMaskPlace = mat4f(doc_shown_at(d, ref, now));
          const float eye[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
          std::copy(eye, eye + 12, c.maskHomography);
          hasExternalEffectMask = true;
        } else if (doc_mask_homography(d, e, ref, now, c.externalMask,
                                       c.maskHomography)) {
          hasExternalEffectMask = true;
        }
      }
    }
    // Populate layer-level Temporal Field state (feedback / slitscan / datamosh).
    const std::string tMode = doc_word(d, layer, "temporal_mode");
    e.st.temporalMode = tMode == "feedback"   ? 1
                        : tMode == "slitscan" ? 2
                        : tMode == "datamosh" ? 3
                                              : 0;
    e.st.temporalAmount = (float)std::clamp(
        doc_number(d, layer, "temporal_amount", now, 0.85), 0.0, 1.0);
    e.st.temporalSeek = doc_word(d, layer, "temporal_seek") == "keep" ? 1 : 0;
    e.st.depositField = doc_word(d, layer, "deposit_field");
    const std::string dMode = doc_word(d, layer, "deposit_mode");
    e.st.depositMode = dMode == "max"       ? 1
                       : dMode == "replace" ? 2
                       : dMode == "alpha"   ? 3
                                            : 0;
    const std::string dSem = doc_word(d, layer, "deposit_semantics");
    e.st.depositSemantics = dSem == "linear" ? 1 : dSem == "data" ? 2 : 0;
    e.st.depositHide = doc_number(d, layer, "deposit_hide", now, 0.0) > 0.5;
    e.st.temporalFieldTex = nullptr;
    e.st.temporalFieldMesh = nullptr;
    if (e.st.temporalMode > 0) {
      const int tfRef =
          (int)std::lround(doc_number(d, layer, "temporal_field", now, 0));
      if (tfRef > 0 && tfRef != layer) {
        const auto shIt = d.on_stage.shown.find(tfRef);
        const bool refHasFx = d.effects.layerFx.count(tfRef) > 0;
        if (!refHasFx && shIt != d.on_stage.shown.end() &&
            shIt->second.drawn && shIt->second.drawn->cut &&
            !shIt->second.drawn->texture && shIt->second.drawn->sheet &&
            shIt->second.drawn->sheet->vb &&
            shIt->second.drawn->sheet->ib) {
          e.st.temporalFieldMesh = shIt->second.drawn->sheet;
          e.st.temporalFieldPlace = mat4f(doc_shown_at(d, tfRef, now));
          const float eye[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
          std::copy(eye, eye + 12, e.st.temporalFieldH);
          hasExternalEffectMask = true;
        } else if (doc_mask_homography(d, e, tfRef, now, e.st.temporalFieldTex,
                                       e.st.temporalFieldH)) {
          hasExternalEffectMask = true;
        }
      }
    }
    const double start = doc_number(d, layer, "start", 0, 0),
                 lasts = doc_number(d, layer, "duration", 0, -1);
    e.cachedClipTime = d.stage->now - start;
    e.cachedClipLength =
        lasts >= 0 ? lasts : std::max(0.0, doc_seconds(d) - start);
    double frame[8];
    if (doc_fx_frame(d, layer, e, frame)) {
      const double ppp = thing_fx_ppp(s);
      e.cachedLayerRect[0] = ppp * (frame[0] - frame[2] / 2 - e.box[0]);
      e.cachedLayerRect[1] = ppp * (frame[1] - frame[3] / 2 - e.box[1]);
      e.cachedLayerRect[2] = ppp * frame[2];
      e.cachedLayerRect[3] = ppp * frame[3];
      e.hasCachedLayerRect = true;
    } else {
      e.hasCachedLayerRect = false;
    }
    e.st.hasLayerRectPx = e.hasCachedLayerRect;
    std::copy(e.cachedLayerRect, e.cachedLayerRect + 4, e.st.layerRectPx);
    e.st.splitPieces.clear();
    e.st.layerText = doc_word(d, layer, "kind") == "text"
                         ? doc_word(d, layer, "text")
                         : std::string();
    // Flat 2D single-layer renderLayer bypass: when a standing flat
    // Canvas2D layer has no 3D/lit/wear/cut/copy/emissive/scissor/mask-top
    // modifiers, feed its straight-sRGB Canvas2D::texture directly into
    // the effect chain, skipping Filament's 3D Renderer::render(v) and
    // per-layer st.shot allocation.
    e.flatBypass = false;
    e.flatTex = nullptr;
    const auto shownIt = d.on_stage.shown.find(layer);
    if (shownIt != d.on_stage.shown.end() && shownIt->second.drawn &&
        shownIt->second.drawn->letters.size() > 1) {
      const Canvas2D& c = *shownIt->second.drawn;
      e.st.splitPieces.reserve(c.letters.size());
      for (const float2& cut : c.letters) {
        if (c.lettersDown)
          e.st.splitPieces.push_back({0.f, cut.x, 1.f, cut.y});
        else
          e.st.splitPieces.push_back({cut.x, 0.f, cut.y, 1.f});
      }
    }
    const int parentLayer =
        (int)std::lround(doc_number(d, layer, "parent", 0, 0));
    const std::string parentMask =
        parentLayer > 0 ? doc_word(d, parentLayer, "group_mask")
                        : std::string();
    const bool isGroupMask =
        parentMask == "mask" || parentMask == "exclude";
    if (!e.ownGrading && e.world && !e.shell && e.solidFile.empty() &&
        !e.st.rack.empty() && !isGroupMask &&
        shownIt != d.on_stage.shown.end() &&
        doc_members(d, layer) == 1 &&
        doc_sheet_material(d, layer).empty() &&
        doc_word(d, layer, "fill") != "behind" &&
        doc_number(d, layer, "emissive", d.stage->now, 0) == 0.0 &&
        e.look && e.look->getMaterial()->hasParameter("opacity")) {
      const DocShownLayer& sh = shownIt->second;
      if (sh.drawn && sh.drawn->texture && sh.drawn->sheet &&
          sh.drawn->sheet->pos.size() >= 4 && !sh.video && !sh.sketch &&
          !sh.solid && !sh.grains && sh.deep.empty() && !sh.clipped) {
        const Canvas2D& c = *sh.drawn;
        if (!c.cut && !c.vector && !c.inLight && c.boxed.z == 0.f &&
            c.fx.wear.empty() && !c.edgeLook && c.letters.empty()) {
          const math::mat4 place = doc_shown_at(d, layer, d.stage->now);
          const double sx = length(place[0].xyz), sy = length(place[1].xyz);
          const double across = e.ortho[0] + e.ortho[1],
                       tall = e.ortho[2] + e.ortho[3];
          if (sx > 1e-6 && sy > 1e-6 && across > 1e-9 && tall > 1e-9 &&
              std::fabs(dot(place[0].xyz, place[1].xyz)) <=
                  1e-5 * sx * sy) {
            float2 shHalf{0.f};
            for (const float3& p : c.sheet->pos) {
              shHalf.x = std::max(shHalf.x, std::fabs(p.x));
              shHalf.y = std::max(shHalf.y, std::fabs(p.y));
            }
            const double hx = shHalf.x * sx, hy = shHalf.y * sy;
            const double u0 = (e.ortho[0] - hx) / across;
            const double v0 = (e.ortho[3] - hy) / tall;
            const double uw = (2.0 * hx) / across;
            const double vh = (2.0 * hy) / tall;
            if (uw > 1e-6 && vh > 1e-6) {
              e.flatBypass = true;
              e.flatTex = c.texture;
              e.flatRect[0] = (float)u0;
              e.flatRect[1] = (float)v0;
              e.flatRect[2] = (float)(1.0 / uw);
              e.flatRect[3] = (float)(1.0 / vh);
              e.flatWash[0] = c.wash.x;
              e.flatWash[1] = c.wash.y;
              e.flatWash[2] = c.wash.z;
              e.flatWash[3] = c.wash.w;
            }
          }
        }
      }
    }
  }
  return hasExternalEffectMask;
}

// Computes static-layer cache eligibility/fingerprint, updates matte/sheet
// textures, and sets sheet toneKeep for the composited output.
void aim_layer_fx_cache_and_sheet(Doc& d, Stage& s, int layer, ThingFx& e,
                                  bool hasExternalEffectMask) {
  // Compute static-layer cache eligibility and base fingerprint under lock
  // so `thing_effects_draw` can skip re-rendering unchanged layers safely.
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const auto found = d.on_stage.shown.find(layer);
    const bool fxCacheable =
        !e.st.rack.empty() && e.st.temporalMode == 0 &&
        e.st.depositField.empty() && e.st.allExternalCacheable() &&
        !e.st.readsBehind &&
        std::all_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* f) {
          if (!f || f->historyFrames != 0 || !f->others.empty())
            return false;
          for (const auto& t : f->targets)
            if (t.persistent) return false;
          return true;
        });
    // When object-local (`e.world`) and DAG reports Source + Effect nodes
    // clean, allow static caching even while the layer's x/y is dragged.
    const bool dagFxClean = !d.dag_state.dirty_sources.count(layer) &&
                            !d.dag_state.dirty_fx.count(layer);
    bool layerCacheable =
        fxCacheable && !hasExternalEffectMask && !doc_holds_fx(d, layer) &&
        e.solidFile.empty() && !e.shell &&
        (!d.held.touches(layer) || (e.world && dagFxClean)) &&
        found != d.on_stage.shown.end() && doc_members(d, layer) == 1 &&
        doc_sheet_material(d, layer).empty();
    bool needsGeneratorHead = false;
    if (layerCacheable) {
      const DocShownLayer& sh = found->second;
      const bool workerCarrier = !e.st.rack.empty() && e.st.rack[0] &&
                                 e.st.rack[0]->caps().opaqueGenerator;
      if (sh.video || sh.sketch || (sh.solid && !workerCarrier) || sh.grains ||
          !sh.deep.empty() || sh.wordsMove || sh.stylesMove || sh.textMove ||
          sh.celMove)
        layerCacheable = false;
      if (layerCacheable && sh.solid) needsGeneratorHead = true;
      if (layerCacheable && sh.drawn) {
        const Canvas2D& c = *sh.drawn;
        if (c.seconds > 0.f || c.lottie || c.sketchLines || c.redraw ||
            c.film || c.inLight || c.boxed.z != 0.f || !c.fx.wear.empty())
          layerCacheable = false;
      }
    }
    e.workerMesh = nullptr;
    if (e.st.needsMesh()) {
      int meshLayer = 0;
      if (e.solid) {
        e.workerMesh = e.solid;
        meshLayer = layer;
      } else if (e.view && e.view->getScene()) {
        filament::Scene* ownScene = e.view->getScene();
        for (const auto& [cid, cfx] : d.effects.layerFx) {
          if (cfx.in == ownScene && cfx.solid) {
            e.workerMesh = cfx.solid;
            meshLayer = cid;
            break;
          }
        }
        if (!e.workerMesh) {
          for (const auto& [cid, csh] : d.on_stage.shown) {
            if (csh.scene == ownScene && csh.shape && !csh.shape->pos.empty()) {
              e.workerMesh = csh.shape;
              meshLayer = cid;
              break;
            }
          }
        }
      }
      if (e.workerMesh && meshLayer > 0)
        e.workerMeshModel = doc_place(d, meshLayer, d.stage->now);
    }
    e.cacheEligible = layerCacheable;
    e.cacheNeedsGeneratorHead = layerCacheable && needsGeneratorHead;
    if (layerCacheable) {
      uint64_t h = 14695981039346656037ull;
      const auto mix = [&](const void* p, size_t n) {
        const auto* b = static_cast<const uint8_t*>(p);
        for (size_t i = 0; i < n; ++i) h = (h ^ b[i]) * 1099511628211ull;
      };
      const DocShownLayer& sh = found->second;
      mix(&sh.drawn, sizeof(sh.drawn));
      mix(&sh.shape, sizeof(sh.shape));
      mix(&sh.in, sizeof(sh.in));
      mix(sh.of.data(), sh.of.size());
      if (sh.drawn) {
        const Canvas2D& c = *sh.drawn;
        mix(&c.texture, sizeof(c.texture));
        mix(&c.sheet, sizeof(c.sheet));
        mix(&c.wash, sizeof(c.wash));
        mix(&c.trimmed, sizeof(c.trimmed));
        mix(c.bent.data(), sizeof(c.bent));
        const size_t nSteps = c.bentSteps.size();
        mix(&nSteps, sizeof(nSteps));
        for (const PathOpStep& ps : c.bentSteps) mix(&ps, sizeof(ps));
        mix(&c.bentVoxel, sizeof(c.bentVoxel));
        mix(&c.joined.how, sizeof(c.joined.how));
        mix(&c.joined.much, sizeof(c.joined.much));
        const size_t jn = c.joined.at.size(), mn = c.morphed.at.size(),
                     tn = c.traced.at.size();
        mix(&jn, sizeof(jn));
        mix(&c.morphed.how, sizeof(c.morphed.how));
        mix(&c.morphed.much, sizeof(c.morphed.much));
        mix(&mn, sizeof(mn));
        mix(&c.traced.how, sizeof(c.traced.how));
        mix(&tn, sizeof(tn));
        const uint64_t bc =
            s.bent ? s.bent->changes.load(std::memory_order_acquire) : 0;
        mix(&bc, sizeof(bc));
      }
      const uint64_t dagVer = doc_dag_fx_version(d, layer);
      mix(&dagVer, sizeof(dagVer));
      for (const int owner : e.stepOwners) {
        if (owner == layer) continue;
        const uint64_t oVer = doc_dag_fx_version(d, owner);
        mix(&oVer, sizeof(oVer));
        const uint8_t oHeld = d.held.touches(owner) ? 1 : 0;
        mix(&oHeld, sizeof(oHeld));
      }
      const math::mat4 worldAt = doc_shown_at(d, layer, d.stage->now);
      const math::mat4 relModel =
          e.world ? (e.camera->getViewMatrix() * worldAt) : worldAt;
      mix(&relModel, sizeof(relModel));
      const double opacity =
          doc_number(d, layer, "opacity", d.stage->now, 1) *
          doc_group_opacity(d, layer, d.stage->now);
      mix(&opacity, sizeof(opacity));
      const std::string col = doc_word(d, layer, "color");
      mix(col.data(), col.size());
      const math::mat4 proj = e.camera->getProjectionMatrix();
      mix(&proj, sizeof(proj));
      if (!e.world) {
        const math::mat4 model = e.camera->getModelMatrix();
        mix(&model, sizeof(model));
      }
      const float ap = e.camera->getAperture(),
                  shutter = e.camera->getShutterSpeed(),
                  sens = e.camera->getSensitivity();
      mix(&ap, sizeof(ap));
      mix(&shutter, sizeof(shutter));
      mix(&sens, sizeof(sens));
      const filament::Viewport vp = e.view->getViewport();
      mix(&vp, sizeof(vp));
      mix(e.st.files.data(), e.st.files.size());
      mix(e.st.frame, sizeof(e.st.frame));
      mix(e.st.own, sizeof(e.st.own));
      mix(&e.st.ground, sizeof(e.st.ground));
      // Animated Filament ColorGrading / tone_mapping must invalidate the cache.
      mix(&e.ownGrading, sizeof(e.ownGrading));
      mix(e.gradedKey.data(), e.gradedKey.size());
      e.cacheBaseKey = h;
    } else {
      e.cacheValid = false;
    }
  }
  refresh_matte_picture(d, layer, thing_fx_seen(e.st));
  if (e.look)
    e.look->setParameter(
        "image", thing_fx_seen(e.st),
        e.shell ? TextureSampler(TextureSampler::MinFilter::NEAREST,
                                 TextureSampler::MagFilter::NEAREST)
                : TextureSampler(TextureSampler::MinFilter::LINEAR,
                                 TextureSampler::MagFilter::LINEAR));
  // Feed emissive to bloom (see evaluate_glow), keep offscreen unlit
  // renderables linear (toneKeep = 0) so RGBA8 st.shot never clips, and
  // apply stage toneKeep once on the composited sheet when appropriate.
  if (e.look) {
    if (e.st.depositHide) {
      if (e.world && e.sheet)
        move(s, e.sheet,
             [](int, const mat4f&) { return mat4f::scaling(float3{0.f}); });
      else
        e.look->setParameter("place", mat4f::scaling(float3{0.f}));
    }
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    e.look->setParameter("glowing", (float)doc_number(d, layer, "emissive",
                                                      d.stage->now, 0));
    const auto shIt = d.on_stage.shown.find(layer);
    if (shIt != d.on_stage.shown.end()) {
      doc_material_instances(s, shIt->second, [](MaterialInstance* mi) {
        if (mi && mi->getMaterial()->hasParameter("toneKeep"))
          mi->setParameter("toneKeep", 0.f);
      });
    }
    if (e.look->getMaterial()->hasParameter("toneKeep")) {
      const bool lit3d =
          shIt != d.on_stage.shown.end() &&
          (shIt->second.solid || shIt->second.shape ||
           (shIt->second.drawn && shIt->second.drawn->inLight));
      const double defPost =
          (shIt != d.on_stage.shown.end() && shIt->second.space == 2) ? 0.0
                                                                      : 1.0;
      const bool wantPost =
          doc_number(d, layer, "post_process", d.stage->now, defPost) > 0.5;
      e.look->setParameter(
          "toneKeep",
          (wantPost && (e.ownGrading || !lit3d)) ? s.toneKeep : 0.f);
    }
  }
}

// Pre-frame aim pass: computes work box, bounded effect spill margins, camera
// aim, backdrop/mask homographies, cache fingerprint, and composited sheet.
void aim_layer_fx(Stage& s, Doc& d, int layer, ThingFx& e,
                  const FrameAimCache& aimCache) {
  // The effect image covers the work box (see thing_fx_work).
  double work[4], box[4], seen[4];
  thing_fx_work(s, work);
  std::copy(work, work + 4, box);
  {
    std::lock_guard<std::recursive_timed_mutex> hold(
        d.lock);  // (asked while the picture is drawn)
    // A group's image is the whole stage.
    const bool found = !doc_holds_fx(d, layer) &&
                       doc_seen_box(d, layer, d.stage->now, seen);
    // 128-pixel margin around the visible box for effects that draw
    // outside.
    if (found) {
      const double m = 128.0 / thing_fx_ppp(s);
      box[0] = std::max(work[0], seen[0] - m),
      box[1] = std::max(work[1], seen[1] - m),
      box[2] = std::min(work[2], seen[2] + m),
      box[3] = std::min(work[3], seen[3] + m);
    }
    // Fall back to the whole work box if nothing is visible.
    if (box[2] - box[0] < 1 || box[3] - box[1] < 1)
      std::copy(work, work + 4, box);
    e.st.frame[0] = 0, e.st.frame[1] = 0, e.st.frame[2] = 1,
    e.st.frame[3] = 1;
    const bool shown = found && !e.shell && !e.st.wide;
    // Frame = layer's visible box as shares of the stage.
    if (!e.shell && !e.st.wide) {
      e.st.frame[0] = (box[0] - work[0]) / (work[2] - work[0]),
      e.st.frame[1] = (box[1] - work[1]) / (work[3] - work[1]),
      e.st.frame[2] = (box[2] - box[0]) / (work[2] - work[0]),
      e.st.frame[3] = (box[3] - box[1]) / (work[3] - work[1]);
      std::copy(work, work + 4, box);
    }
    std::copy(e.st.frame, e.st.frame + 4, e.st.own);
    if (shown)
      e.st.own[0] = (seen[0] - work[0]) / (work[2] - work[0]),
      e.st.own[1] = (seen[1] - work[1]) / (work[3] - work[1]),
      e.st.own[2] = (seen[2] - seen[0]) / (work[2] - work[0]),
      e.st.own[3] = (seen[3] - seen[1]) / (work[3] - work[1]);
    // AviUtl2 scripts use the whole stage as their frame.
    if (e.st.wide) {
      std::copy(found ? seen : box, (found ? seen : box) + 4,
                e.st.thingSeen);
      std::copy(work, work + 4, box);
    }
  }
  if (!e.solidFile.empty()) return doc_layer_solid_aim(d, layer, e);
  // Hide the sheet from the backdrop image (same as glass self-exclusion).
  if (e.st.readsBehind) {
    s.backdropRead = true;
    for (const Stage::Renderable& made : s.renderables)
      if (made.of == e.sheet)
        s.engine->getRenderableManager().setLayerMask(
            s.engine->getRenderableManager().getInstance(made.thing), 0xFF,
            0x02);
  }
  // Batch-evaluate all GPU effect user parameters under one `d.lock` using
  // precomputed keys (avoiding per-parameter mutex + path stem parsing) and
  // compute the stack's exact bounded spill margin before aiming the view.
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    // -1 when transparent; parse solid hex from either "RRGGBB" or "col:RRGGBB|...".
    e.st.ground = -1;
    if (d.look.backdropIs.size() == 6) {
      e.st.ground = (int)std::strtol(d.look.backdropIs.c_str(), nullptr, 16);
    } else if (d.look.backdropIs.rfind("col:", 0) == 0) {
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
    bool bounded = baseBounded;
    bool anyFrame = false;
    double totalPadPx = 0.0;
    e.st.isAdjustmentLayer = doc_holds_fx(d, layer);
    // Evaluate per-step Composite controls first so steps clipped to the
    // object's own alpha stay bounded to the object's gizmo rectangle.
    e.st.stepComposites.assign(e.st.rack.size(), StepComposite{});
    for (size_t si = 0; si < e.st.rack.size(); ++si) {
      const int stepOwner =
          si < e.stepOwners.size() ? e.stepOwners[si] : layer;
      const EvalCtx stepCtx = doc_each_eval_ctx(d, stepOwner, layer, now);
      const std::string& sid =
          si < e.st.stepIds.size() ? e.st.stepIds[si] : std::string();
      const auto k = [&](const char* prop) {
        return sid.empty() ? std::string(prop) : sid + ":" + prop;
      };
      StepComposite& c = e.st.stepComposites[si];
      std::string mw = doc_word(d, stepOwner, k("effect_mask").c_str());
      if (mw.empty() && !sid.empty())
        mw = doc_word(d, stepOwner, "effect_mask");
      if (mw.empty() || mw == "auto") {
        c.maskAuto = true;
        c.maskMode = StepComposite::MaskNone;
      } else {
        c.maskAuto = false;
        if (mw == "self")
          c.maskMode = StepComposite::MaskSelf;
        else if (mw == "below" || mw == "layer" || mw == "field")
          c.maskMode = StepComposite::MaskExternal;
        else
          c.maskMode = StepComposite::MaskNone;
      }
      if (mw == "field") {
        c.maskFieldName =
            doc_word(d, stepOwner, k("effect_mask_field").c_str());
        if (c.maskFieldName.empty() && !sid.empty())
          c.maskFieldName = doc_word(d, stepOwner, "effect_mask_field");
      } else {
        c.maskFieldName.clear();
      }
      std::string em = doc_word(d, stepOwner, k("effect_mask_mode").c_str());
      if (em.empty() && !sid.empty())
        em = doc_word(d, stepOwner, "effect_mask_mode");
      c.maskEdgeMode = em == "solid"     ? 1
                       : em == "quantum" ? 2
                       : em == "ising"   ? 3
                       : em == "cell"    ? 4
                                         : 0;
      std::string ea = doc_word(d, stepOwner, k("effect_mask_apply").c_str());
      if (ea.empty() && !sid.empty())
        ea = doc_word(d, stepOwner, "effect_mask_apply");
      c.maskLift = (ea == "lift");
      c.maskInvert =
          doc_number(d, stepOwner, k("effect_mask_invert").c_str(), stepCtx, 0) >
          0.5;
      const std::string ow = doc_word(d, stepOwner, k("effect_output").c_str());
      c.outputMode = ow == "luma_mask"  ? StepComposite::OutputLumaMask
                     : ow == "alpha_mask"
                         ? StepComposite::OutputAlphaMask
                     : ow == "key_black" ? StepComposite::OutputKeyBlack
                                         : StepComposite::OutputEffect;
      c.outputInvert =
          doc_number(d, stepOwner, k("effect_output_invert").c_str(), stepCtx,
                     0) > 0.5;
      parse_hex_rgb(doc_word(d, stepOwner, k("effect_background").c_str()),
                    c.bgColor);
      c.bgOpacity = (float)std::clamp(
          doc_number(d, stepOwner, k("effect_background_opacity").c_str(),
                     stepCtx, 0),
          0.0, 1.0);
      const std::string bw = doc_word(d, stepOwner, k("effect_blend").c_str());
      c.blendMode = bw == "add"        ? StepComposite::BlendAdd
                    : bw == "screen"   ? StepComposite::BlendScreen
                    : bw == "multiply" ? StepComposite::BlendMultiply
                    : bw == "overlay"  ? StepComposite::BlendOverlay
                                       : StepComposite::BlendNormal;
      c.opacity = (float)std::clamp(
          doc_number(d, stepOwner, k("effect_opacity").c_str(), stepCtx, 1.0),
          0.0, 1.0);
    }
    for (size_t si = 0; si < e.st.rack.size(); ++si) {
      const int stepOwner =
          si < e.stepOwners.size() ? e.stepOwners[si] : layer;
      const EvalCtx stepCtx = doc_each_eval_ctx(d, stepOwner, layer, now);
      ScreenFx* fx = e.st.rack[si] ? e.st.rack[si]->gpuFx() : nullptr;
      if (!fx) continue;
      screen_fresh(s, *fx);
      anyFrame |= fx->hasFrameRect;
      const bool synthMotionBlur =
          fx->file.ends_with("am_directionalblur.wgsl") &&
          fxWord.find("am_directionalblur.wgsl") == std::string::npos;
      for (ScreenFx::Field& f : fx->fields) {
        if (f.kind != ScreenFx::FieldKind::Param) continue;
        if (f.hasDynamicKey ||
            (synthMotionBlur &&
             (f.name == "blurLength" || f.name == "angle"))) {
          f.useCachedVal = false;
          continue;
        }
        for (uint32_t i = 0; i < f.floats && i < 4; ++i) {
          f.paramVal[i] = (float)doc_number(
              d, stepOwner, f.docParamKeys[i].c_str(), stepCtx, f.usual[i]);
        }
        f.useCachedVal = true;
      }
      fx->paramValsFrame = s.frameCount;
      if (!bounded) continue;
      const StepComposite& c = e.st.stepComposites[si];
      const bool autoSelf =
          !e.st.isAdjustmentLayer && (c.bgOpacity > 1e-4f || fx->fillsAlpha);
      const StepComposite::MaskMode effMask = c.resolvedMask(autoSelf);
      // Unmasked background fills paint outside the object's tight box.
      if (c.bgOpacity > 1e-4f && effMask == StepComposite::MaskNone) {
        bounded = false;
        continue;
      }
      // Steps clipped to the object's own alpha or transitions confined to
      // the object's gizmo rectangle do not spill past the box.
      const bool clippedToSelf =
          effMask == StepComposite::MaskSelf && !c.maskInvert;
      const bool isTransition =
          std::find(fx->others.begin(), fx->others.end(), "endImage") !=
          fx->others.end();
      if (clippedToSelf || isTransition) continue;
      if (fx->spillKind == ScreenFx::SpillKind::Zero) {
        continue;
      } else if (fx->spillKind == ScreenFx::SpillKind::FixedPx) {
        double pad = fx->spillBase;
        if (fx->spillCap > 0.f) pad = std::min(pad, (double)fx->spillCap);
        totalPadPx += pad;
      } else if (fx->spillKind == ScreenFx::SpillKind::ParamPx &&
                 fx->spillField >= 0 &&
                 (size_t)fx->spillField < fx->fields.size() &&
                 fx->fields[(size_t)fx->spillField].useCachedVal) {
        double pad =
            std::fabs(
                (double)fx->fields[(size_t)fx->spillField].paramVal[0]) *
                fx->spillScale +
            fx->spillBase;
        if (fx->spillCap > 0.f) pad = std::min(pad, (double)fx->spillCap);
        totalPadPx += pad;
      } else {
        bounded = false;
      }
    }
    // Pure pointwise chains whose steps all preserve input alpha end in
    // `toLinear` (which zeroes every `a <= 0` pixel), so tight bounds are
    // exact even for straight-alpha ISF color shaders.
    const bool purePointwiseAlpha =
        baseBounded && !e.st.fx.empty() && bounded &&
        std::all_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* fx) {
          return fx && fx->pointwise &&
                 (fx->preservesZeroAlpha || fx->preservesAlpha);
        });
    if (purePointwiseAlpha) bounded = true, totalPadPx = 0.0;
    e.st.boundPadPx = bounded ? totalPadPx : -1.0;
    e.st.anyHasFrameRect = anyFrame;
    // Domain culling: skip all offscreen rendering & effect passes when the
    // layer is invisible (opacity <= 0) or its bounded effect footprint
    // lies completely outside the visible stage work box (unless used as
    // matte or external effect mask).
    const bool isMatteSource = aimCache.maskSources.count(layer) > 0;
    bool cull = false;
    if (!isMatteSource && !e.shell && e.solidFile.empty() &&
        !d.held.touches(layer)) {
      const double op = doc_number(d, layer, "opacity", now, 1.0);
      if (op <= 0.0) {
        cull = true;
      } else if (bounded) {
        double seenNow[4];
        if (!doc_holds_fx(d, layer) &&
            doc_seen_box(d, layer, now, seenNow)) {
          const double padPts = (totalPadPx + 16.0) / thing_fx_ppp(s);
          if (seenNow[2] + padPts < work[0] ||
              seenNow[0] - padPts > work[2] ||
              seenNow[3] + padPts < work[1] ||
              seenNow[1] - padPts > work[3])
            cull = true;
        }
      }
    }
    e.culled = cull;
    // Compile the 3 Jump-Flood SDF shaders ahead of beginFrame whenever an
    // effect in the stack declares `// --sdf`.
    const bool needsSdf = std::any_of(
        e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* fx) {
          return fx && std::find(fx->others.begin(), fx->others.end(),
                                 "sdf") != fx->others.end();
        });
    if (needsSdf && !cull) edge_prepare(s);
  }
  if (e.culled) {
    // Hide the layer's result sheet so culled layers draw nothing even
    // before their first on-screen frame.
    if (e.world && e.sheet)
      move(s, e.sheet,
           [](int, const mat4f&) { return mat4f::scaling(float3{0.f}); });
    else if (!e.world && e.look)
      e.look->setParameter("place", mat4f::scaling(float3{0.f}));
    return;
  }
  if (e.world)
    doc_layer_stand(d, layer, e);
  else
    thing_fx_aim(s, e, box);
  aim_layer_fx_backdrop_homography(s, e);
  const bool hasExternalEffectMask =
      aim_layer_fx_composites(s, d, layer, e, aimCache);
  thing_fx_textures(s, e.st, e.view, !e.flatBypass);
  aim_layer_fx_cache_and_sheet(d, s, layer, e, hasExternalEffectMask);
}

// Resolves `// --picture@<name>`, `// --field@<name>`, and `// --sdf` inputs.
ScreenTextures make_layer_fx_textures(Doc& d, int layer, ThingFx& e) {
  return [&d, layer = layer, &e = e](
                                    const std::string& file,
                                    const std::string& name) -> Texture* {
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  if (name == "sdf") {
    const auto shIt = d.on_stage.shown.find(layer);
    if (shIt != d.on_stage.shown.end() && shIt->second.drawn)
      return shIt->second.drawn->edge[2];
    return nullptr;
  }
  if (name.rfind("field:", 0) == 0)
    return screen_read_deposited_field_tex(*d.stage, name.substr(6));
  const std::string paramKey =
      doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
  if (const std::string wordRef = doc_word(d, layer, paramKey.c_str());
      wordRef.rfind("field:", 0) == 0) {
    return screen_read_deposited_field_tex(*d.stage, wordRef.substr(6));
  }
  const int ref = (int)std::lround(
      doc_number(d, layer, paramKey.c_str(), d.stage->now, 0));
  if (name == "endImage" && ref < 0)
    return screen_clear_texture(*d.stage, e.st);
  return doc_layer_picture_texture(d, ref);
};
}

struct LayerPass {
  int layer = 0;
  std::function<void()> run;
};

struct PendingLayerPasses {
  const Doc* doc = nullptr;
  std::vector<LayerPass> passes;
};

PendingLayerPasses& pending_layer_passes() {
  thread_local PendingLayerPasses pending;
  return pending;
}

}  // namespace

void doc_layers_fx(Doc& d) {
  Stage& s = *d.stage;
  s.before.clear(), s.aim.clear(), s.after.clear(), d.effects.beforeOf.clear();
  PendingLayerPasses& pending = pending_layer_passes();
  pending.doc = &d;
  pending.passes.clear();
  const auto order = sort_layer_fx_order(d);
  std::shared_ptr<FrameAimCache> aimCache;
  if (!order.empty()) {
    aimCache = std::make_shared<FrameAimCache>();
    // Precompute layer-below lookup and matte/effect-mask sources once per frame.
    s.aim.push_back([&d, aimCache] {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      aimCache->belowMap.clear();
      aimCache->maskSources.clear();
      for (const auto& [cutLayer, cut] : d.on_stage.cuts)
        if (cut.from > 0) aimCache->maskSources.insert(cut.from);
      int prev = 0;
      for (int id : doc_laid(d)) {
        aimCache->belowMap[id] = prev;
        const std::string kind = doc_word(d, id, "kind");
        if (doc_among(doc_visible_kinds, kind) &&
            !(kind == "shape" && doc_word(d, id, "shape") == "null"))
          prev = id;
      }
      const double now = d.stage ? d.stage->now : 0.0;
      for (const auto& [otherLayer, otherFx] : d.effects.layerFx) {
        for (const std::string& entry : doc_fx_entries(d, otherLayer)) {
          const int ref = resolve_effect_mask_layer(
              d, otherLayer, doc_fx_values_id(d, entry), now,
              &aimCache->belowMap);
          if (ref > 0 && ref != otherLayer) aimCache->maskSources.insert(ref);
        }
        if (doc_layer_has_temporal(d, otherLayer)) {
          const int tfRef = (int)std::lround(
              doc_number(d, otherLayer, "temporal_field", now, 0));
          if (tfRef > 0 && tfRef != otherLayer)
            aimCache->maskSources.insert(tfRef);
        }
        if (doc_layer_has_deposit(d, otherLayer))
          aimCache->maskSources.insert(otherLayer);
      }
    });
  }
  pending.passes.reserve(order.size());
  for (const auto& [deep, layer] : order) {
    ThingFx& e = d.effects.layerFx.at(layer);
    e.stepOwners.clear();
    e.fxOwnerByFile.clear();
    const std::vector<int> eachGroups = doc_each_groups_for(d, layer);
    const DocFxDual dual = doc_fx_dual_steps(d, layer, s.now);
    if (dual.active && dual.cascade) {
      std::vector<std::string> allSteps = dual.steps;
      std::vector<float> allWeights = dual.weights;
      e.stepOwners.assign(allSteps.size(), layer);
      for (const std::string& st : allSteps) e.fxOwnerByFile[st] = layer;
      for (const int g : eachGroups) {
        for (const std::string& st : doc_fx_steps_with_ids(d, g)) {
          allSteps.push_back(st);
          allWeights.push_back(1.0f);
          e.stepOwners.push_back(g);
          e.fxOwnerByFile[st] = g;
        }
      }
      thing_effects(s, e.st, doc_fx_join(allSteps));
      e.st.stepWeights = std::move(allWeights);
      e.st.dualActive = false;
      e.st.dualSplit = 0;
      e.st.dualU = 0.f;
      e.st.dualCollapseMode = 0;
    } else if (dual.active) {
      std::vector<std::string> both = dual.a;
      both.insert(both.end(), dual.b.begin(), dual.b.end());
      e.stepOwners.assign(both.size(), layer);
      for (const std::string& st : both) e.fxOwnerByFile[st] = layer;
      thing_effects(s, e.st, doc_fx_join(both));
      e.st.stepWeights.clear();
      e.st.dualActive = true;
      e.st.dualSplit = dual.a.size();
      e.st.dualU = (float)dual.u;
      e.st.dualCollapseMode = dual.collapseMode;
    } else {
      std::vector<std::string> allSteps = doc_fx_steps_with_ids(d, layer);
      e.stepOwners.assign(allSteps.size(), layer);
      for (const std::string& st : allSteps) e.fxOwnerByFile[st] = layer;
      for (const int g : eachGroups) {
        for (const std::string& st : doc_fx_steps_with_ids(d, g)) {
          allSteps.push_back(st);
          e.stepOwners.push_back(g);
          e.fxOwnerByFile[st] = g;
        }
      }
      thing_effects(s, e.st, doc_fx_join(allSteps));
      e.st.stepWeights.clear();
      e.st.dualActive = false;
      e.st.dualSplit = 0;
      e.st.dualU = 0.f;
      e.st.dualCollapseMode = 0;
    }
    sync_layer_fx_grading(d, s, layer, e);
    sync_layer_fx_solid(d, s, layer, e);
    e.st.sounds = [&d, layer = layer](const std::string& file,
                                      const std::string& name, bool fft,
                                      int wide) {
      return doc_sound_now(d, layer, file, name, fft, wide);
    };
    e.st.words = [&d, layer = layer, &e = e](const std::string& file,
                                             const std::string& name,
                                             const std::string& def) {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      const auto ownerIt = e.fxOwnerByFile.find(file);
      const int paramLayer =
          ownerIt != e.fxOwnerByFile.end() ? ownerIt->second : layer;
      const std::string key = doc_screen_parameter(
          fx_entry_path(file), name, fx_entry_id(file));
      std::string stored;
      if (doc_word_stored(d, paramLayer, key.c_str(), stored)) return stored;
      return def;
    };
    const ScreenNumbers numbers = make_layer_fx_numbers(d, layer, e);
    s.aim.push_back([&s, &d, layer = layer, &e = e, aimCache] {
      aim_layer_fx(s, d, layer, e, *aimCache);
    });
    d.effects.beforeOf.push_back(layer);
    const ScreenTextures textures = make_layer_fx_textures(d, layer, e);
    pending.passes.push_back(
        {layer, [&d, layer = layer, &e = e, numbers, textures] {
           if (!e.solidFile.empty())
             return doc_layer_solid(d, layer, e, numbers, textures);
           thing_effects_draw(*d.stage, e.st, e.view, numbers, textures, &e);
           if (e.shell) doc_layer_shell(d, layer, e, true);
         }});
    if (e.shell)
      s.after.push_back(
          [&d, layer = layer, &e = e] { doc_layer_shell(d, layer, e, false); });
  }
}

void doc_layers_read(Doc& d,
                     const std::vector<std::pair<int, DocShownLayer*>>& laid) {
  Stage& s = *d.stage;
  std::vector<LayerPass> passes;
  if (PendingLayerPasses& pending = pending_layer_passes();
      pending.doc == &d) {
    passes = std::move(pending.passes);
    pending.passes.clear();
    pending.doc = nullptr;
  }
  // Glass, blend-mode layers, and effects reading what lies behind (e.g.
  // transitions defaulting `endImage` to the live backdrop) capture the scene
  // behind them in stack order.
  const auto reads = [&](int layer) {
    const auto fxIt = d.effects.layerFx.find(layer);
    const bool fxBehind =
        fxIt != d.effects.layerFx.end() && fxIt->second.st.readsBehind;
    return fxBehind || doc_blend_way_sample(d, layer, s.now) > 0.5f ||
           doc_word(d, layer, "fill") == "behind" ||
           doc_sheet_material(d, layer) == "glass";
  };
  // Release backdrops of layers that stopped reading or were removed.
  for (auto r = d.effects.reads.begin(); r != d.effects.reads.end();) {
    if (d.on_stage.shown.count(r->first) && reads(r->first)) {
      ++r;
      continue;
    }
    if (const auto fxIt = d.effects.layerFx.find(r->first);
        fxIt != d.effects.layerFx.end())
      fxIt->second.st.backdropTex = nullptr;
    if (const auto t = d.on_stage.shown.find(r->first);
        t != d.on_stage.shown.end())
      doc_reading(s, t->second, 0.f, 0.f, white_point(s));
    doc_sheet_reads(d, r->first, 0.f, white_point(s));
    stage_destroy_rt(s, r->second.into);
    stage_destroy_texture(s, r->second.seen);
    if (s.dawn) s.dawn->release_texture(r->second.seenWgpu);
    if (r->second.deep) s.engine->destroy(r->second.deep);
    r = d.effects.reads.erase(r);
  }
  // Fast path when no layer reads a backdrop: emit topologically sorted passes once.
  if (std::none_of(laid.begin(), laid.end(),
                   [&](const auto& l) { return reads(l.first); })) {
    s.before.reserve(s.before.size() + passes.size());
    for (LayerPass& pass : passes) s.before.push_back(std::move(pass.run));
    return;
  }

  std::vector<uint8_t> emitted(passes.size(), 0);
  std::unordered_map<int, size_t> passIdx;
  passIdx.reserve(passes.size());
  for (size_t k = 0; k < passes.size(); ++k) passIdx[passes[k].layer] = k;

  const auto& finalImgs = d.dag.sync_cache().finalImgByLayer;
  std::vector<size_t> needed;
  std::vector<int> layerStack;
  std::set<int> visitedLayers;
  const auto emit_fx_for = [&](int rootLayer) {
    if (!passIdx.count(rootLayer) && !d.on_stage.cuts.count(rootLayer)) return;
    needed.clear();
    visitedLayers.clear();
    layerStack.clear();
    layerStack.push_back(rootLayer);
    while (!layerStack.empty()) {
      const int lid = layerStack.back();
      layerStack.pop_back();
      if (!visitedLayers.insert(lid).second) continue;
      if (const auto kIt = passIdx.find(lid);
          kIt != passIdx.end() && !emitted[kIt->second])
        needed.push_back(kIt->second);
      if (const auto it = finalImgs.find(lid); it != finalImgs.end()) {
        std::vector<uint32_t> nodeStack = {it->second};
        std::set<uint32_t> seenNodes;
        while (!nodeStack.empty()) {
          const uint32_t nid = nodeStack.back();
          nodeStack.pop_back();
          if (!seenNodes.insert(nid).second) continue;
          const core::DagNode* node = d.dag.node(nid);
          if (!node) continue;
          if (node->layerId > 0 && node->layerId != lid)
            layerStack.push_back(node->layerId);
          for (uint32_t inId : node->inputs) nodeStack.push_back(inId);
        }
      }
      if (const auto cutIt = d.on_stage.cuts.find(lid);
          cutIt != d.on_stage.cuts.end() && cutIt->second.from > 0)
        layerStack.push_back(cutIt->second.from);
      if (const auto eIt = d.effects.layerFx.find(lid);
          eIt != d.effects.layerFx.end() && eIt->second.view &&
          eIt->second.view->getScene()) {
        filament::Scene* const ownScene = eIt->second.view->getScene();
        for (const auto& [cid, cfx] : d.effects.layerFx)
          if (cid != lid && cfx.in == ownScene) layerStack.push_back(cid);
      }
    }
    std::sort(needed.begin(), needed.end());
    for (size_t k : needed) {
      if (!emitted[k]) {
        emitted[k] = 1;
        s.before.push_back(std::move(passes[k].run));
      }
    }
  };

  std::vector<utils::Entity> parts;
  std::vector<size_t> from(laid.size());
  for (size_t i = 0; i < laid.size(); ++i) {
    from[i] = parts.size();
    doc_entities(s, *laid[i].second,
                 [&](utils::Entity e) { parts.push_back(e); });
    if (const auto own = d.effects.layerFx.find(laid[i].first);
        own != d.effects.layerFx.end())
      for (const Stage::Renderable& made : s.renderables)
        if (made.of == own->second.sheet) parts.push_back(made.thing);
  }
  for (size_t i = 0; i < laid.size(); ++i) {
    const int layer = laid[i].first;
    if (reads(layer)) {
      DocEffects::Read& r = d.effects.reads[layer];
      // Sized to the view (desk in editor, comp on export). Already aimed by
      // desk_lay; see thing_fx_work and backdropBox_.
      const uint32_t rw = s.desk.w ? s.desk.w : (uint32_t)s.w,
                     rh = s.desk.w ? s.desk.h : (uint32_t)s.h;
      if (!r.seen || r.w != rw || r.h != rh) {
        stage_destroy_rt(s, r.into);
        stage_destroy_texture(s, r.seen);
        if (s.dawn) s.dawn->release_texture(r.seenWgpu);
        if (r.deep) s.engine->destroy(r.deep), r.deep = nullptr;
        r.w = rw, r.h = rh;
        r.seenWgpu = s.dawn->create_texture(
            rw, rh, WGPUTextureFormat_RGBA16Float,
            WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
                WGPUTextureUsage_CopySrc,
            "layer_backdrop");
        r.seen = stage_import_texture(
            s, r.seenWgpu, Texture::InternalFormat::RGBA16F,
            Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
        r.deep = Texture::Builder()
                     .width(rw)
                     .height(rh)
                     .levels(1)
                     .usage(Texture::Usage::DEPTH_ATTACHMENT)
                     .format(Texture::InternalFormat::DEPTH24)
                     .build(*s.engine);
        r.into = stage_make_rt(s, r.seen, r.deep);
      }
      const float way = doc_blend_way_sample(d, layer, s.now);
      if (const auto fxIt = d.effects.layerFx.find(layer);
          fxIt != d.effects.layerFx.end())
        fxIt->second.st.backdropTex = r.seen;
      doc_reading(s, *laid[i].second,
                  d.effects.layerFx.count(layer) ? 0.f : way,
                  doc_word(d, layer, "fill") == "behind" ? 1.f : 0.f, r.seen);
      doc_sheet_reads(d, layer, way, r.seen);
      s.before.push_back([&s,
                          over = std::vector<utils::Entity>(
                              parts.begin() + (long)from[i], parts.end()),
                          into = r.into] {
        if (!s.view_behind) return;
        auto& faces = s.engine->getRenderableManager();
        std::vector<uint8_t> masks;
        for (utils::Entity e : over)
          masks.push_back(faces.getLayerMask(faces.getInstance(e))),
              faces.setLayerMask(faces.getInstance(e), 0xFF, 0x02);
        RenderTarget* const was = s.view_behind->getRenderTarget();
        s.view_behind->setRenderTarget(into);
        filament_render_offscreen(s, s.view_behind);
        filament_sync_submit(s);
        s.view_behind->setRenderTarget(was);
        for (size_t k = 0; k < over.size(); ++k)
          faces.setLayerMask(faces.getInstance(over[k]), 0xFF, masks[k]);
      });
    }
    emit_fx_for(layer);
  }
  // Never drop FX passes for layers absent from `laid` (e.g. matte/off-stack).
  for (size_t k = 0; k < passes.size(); ++k) {
    if (!emitted[k]) s.before.push_back(std::move(passes[k].run));
  }
}

// -- per-layer effect parts --

// Prepares a solid layer: draws square to its face, runs effects, maps to
// solid.
void doc_layer_solid_aim(Doc& d, int layer, ThingFx& e) {
  Stage& s = *d.stage;
  math::mat4 place;
  float2 half{0.5f};
  {
    // Render callback runs mid-draw; lock first.
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    place = doc_place(d, layer, d.stage->now), doc_half(d, layer, &half);
    const double start = doc_number(d, layer, "start", 0, 0),
                 lasts = doc_number(d, layer, "duration", 0, -1);
    e.cachedClipTime = d.stage->now - start;
    e.cachedClipLength =
        lasts >= 0 ? lasts : std::max(0.0, doc_seconds(d) - start);
    e.hasCachedLayerRect = false;
  }
  thing_fx_face(s, e, place, half);
  thing_fx_textures(s, e.st, e.view);
  refresh_matte_picture(d, layer, thing_fx_seen(e.st));
  // Hide the layer's own sheet.
  if (e.look) e.look->setParameter("place", mat4f::scaling(float3{0.f}));
  if (!e.solid || !e.solidLook) return;
  move(s, e.solid, [&](int, const mat4f&) { return mat4f(place); });
  const auto wrap = e.solidRepeat ? TextureSampler::WrapMode::REPEAT
                                  : TextureSampler::WrapMode::CLAMP_TO_EDGE;
  e.solidLook->setParameter(
      "image", thing_fx_seen(e.st),
      TextureSampler(TextureSampler::MinFilter::LINEAR,
                     TextureSampler::MagFilter::LINEAR, wrap));
}
// Swaps the faces' materials to/from the effect image. No-op if already set.
void doc_layer_shell(Doc& d, int layer, ThingFx& e, bool on) {
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  const auto t = d.on_stage.shown.find(layer);
  if (t == d.on_stage.shown.end() || on != e.looks.empty()) return;
  size_t n = 0;
  doc_parts(*d.stage, t->second,
            [&](RenderableManager& faces, RenderableManager::Instance one) {
              for (size_t part = 0; part < faces.getPrimitiveCount(one);
                   ++part, ++n) {
                if (on)
                  e.looks.push_back(faces.getMaterialInstanceAt(one, part)),
                      faces.setMaterialInstanceAt(one, part, e.look);
                else if (n < e.looks.size() &&
                         faces.getMaterialInstanceAt(one, part) == e.look)
                  faces.setMaterialInstanceAt(one, part, e.looks[n]);
              }
            });
  if (!on) e.looks.clear();
}
// How far the stage extends from a standing layer along its face axes, in layer
// units. Rounded to 256-point steps so the image is reused across small moves.
// Capped at 3× the stage's longer side for edge-on faces.
void doc_fx_sides(Doc& d, const math::mat4& place, double seen, double* sides) {
  const math::double3 x = normalize(place[0].xyz),
                      y = normalize(place[1].xyz - dot(place[1].xyz, x) * x);
  const math::double2 at = doc_seen(d, place[3].xyz),
                      across = doc_seen(d, place[3].xyz + x) - at,
                      up = doc_seen(d, place[3].xyz + y) - at;
  const double det = across.x * up.y - across.y * up.x, w = d.stage->w,
               h = d.stage->h;
  std::fill(sides, sides + 4, 0.0);
  if (std::fabs(det) < 1e-9 || seen <= 0.0) return;
  const math::double2 corners[4] = {{0, 0}, {w, 0}, {0, h}, {w, h}};
  for (const math::double2& q : corners) {
    const math::double2 v = q - at;
    const double a = (v.x * up.y - v.y * up.x) / det,
                 b = (across.x * v.y - across.y * v.x) / det;
    sides[0] = std::max(sides[0], -a), sides[1] = std::max(sides[1], a),
    sides[2] = std::max(sides[2], -b), sides[3] = std::max(sides[3], b);
  }
  const double most = 3.0 * std::max(w, h) / seen, step = 256.0 / seen;
  for (int i = 0; i < 4; ++i)
    sides[i] = std::ceil(std::min(sides[i], most) / step) * step;
}
// Prepares a standing layer: reads placement under lock, sets up effect image.
void doc_layer_stand(Doc& d, int layer, ThingFx& e) {
  math::mat4 place;
  float2 half{0.5f};
  double seen = 0.0;
  {
    // Render callback runs mid-draw; lock first.
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    place = doc_shown_at(d, layer, d.stage->now), doc_half(d, layer, &half);
    const math::double2 a = doc_seen(d, place[3].xyz),
                        b = doc_seen(d, place[3].xyz +
                                            normalize(d.camera.facing[0].xyz));
    seen = length(b - a);
    if (e.st.boundPadPx >= 0.0) {
      double stageSides[4];
      doc_fx_sides(d, place, seen, stageSides);
      if (e.st.boundPadPx <= 0.0) {
        std::fill(e.sides, e.sides + 4, 0.0);
      } else {
        // Quantize spill margin to 64px steps so smoothly animating blur/glow
        // radii keep stable texture dimensions without reallocations.
        const double padPx = std::ceil((e.st.boundPadPx + 8.0) / 64.0) * 64.0;
        const double padWorld = padPx / std::max(seen, 1.0);
        const double hx = half.x * length(place[0].xyz),
                     hy = half.y * length(place[1].xyz);
        e.sides[0] = std::min(stageSides[0], hx + padWorld);
        e.sides[1] = std::min(stageSides[1], hx + padWorld);
        e.sides[2] = std::min(stageSides[2], hy + padWorld);
        e.sides[3] = std::min(stageSides[3], hy + padWorld);
      }
    } else if (e.st.allPointwiseTight) {
      std::fill(e.sides, e.sides + 4, 0.0);
    } else {
      doc_fx_sides(d, place, seen, e.sides);
    }
  }
  thing_fx_stand(*d.stage, e, place, half, seen);
}
// Where the layer lies on its effect image. false if no frame.
bool doc_fx_frame(Doc& d, int layer, const ThingFx& e, double* frame) {
  if (!e.world) return doc_frame(d, layer, d.stage->now, frame);
  std::copy(e.own, e.own + 4, frame), frame[4] = 0;
  return true;
}
// Draws a solid layer's effects; updates the solid from the image if needed.
void doc_layer_solid(Doc& d, int layer, ThingFx& e,
                     const ScreenNumbers& numbers,
                     const ScreenTextures& textures) {
  Stage& s = *d.stage;
  thing_effects_draw(s, e.st, e.view, numbers, textures, &e);
  const bool moves = solid_moves(e.solidFile);
  if (moves) e.parameters["time"] = e.cachedClipTime;
  if (solid_reads(e.solidFile))
    thing_fx_cover(
        s, e,
        (int)(e.parameters.count("precision") ? e.parameters["precision"]
                                              : 160)),
        thing_fx_solid(s, e, true);
  else if (moves)
    thing_fx_solid(s, e, true);
}
// AviUtl2 script queries about other layers (see aviutl_fx.h). Layers are in
// stacking order, 1 = furthest back (doc_laid). Returns NaN for missing layers.
// Names: aviutl.layer, aviutl.layer_max, aviutl.layerN[.prop][@seconds],
// aviutl.groupN.
double doc_aviutl_asked(Doc& d, int layer, const double* box,
                        const std::string& name, double usual) {
  const std::vector<int>& laid = doc_laid(d);
  const auto layerOf = [&](int t) {
    const auto at = std::find(laid.begin(), laid.end(), t);
    return at == laid.end() ? NAN : (double)(at - laid.begin() + 1);
  };
  if (name == "aviutl.layer")
    return std::isnan(layerOf(layer)) ? usual : layerOf(layer);
  if (name == "aviutl.layer_max")
    return (double)std::max<size_t>(1, laid.size());
  // Time-sampled self transform delta relative to current frame so Motolii's
  // outer layer transform is not double-applied while velocity/delay scripts
  // (e.g. Auto Elastic, @TA_mim#Delay) observe exact motion curves.
  if (name.rfind("aviutl.self.", 0) == 0) {
    const size_t atPos = name.find('@', 12);
    if (atPos != std::string::npos) {
      const std::string what = name.substr(12, atPos - 12);
      const double start = doc_number(d, layer, "start", 0, 0);
      const double now = d.stage->now;
      const double target =
          start + std::strtod(name.c_str() + atPos + 1, nullptr);
      const double ppp =
          (double)d.stage->view->getViewport().width / std::max(1, d.stage->w);
      if (what == "x" || what == "y") {
        double fNow[8], fAt[8];
        if (!doc_frame(d, layer, now, fNow) ||
            !doc_frame(d, layer, target, fAt))
          return usual;
        const int idx = what == "x" ? 0 : 1;
        return usual + (fAt[idx] - fNow[idx]) * ppp;
      }
      if (what == "z")
        return (doc_number(d, layer, "z", target, 0) -
                doc_number(d, layer, "z", now, 0)) *
               ppp;
      if (what == "rx" || what == "ry" || what == "rz") {
        const char* k = what == "rx"   ? "rotate_x"
                        : what == "ry" ? "rotate_y"
                                       : "rotate";
        return doc_number(d, layer, k, target, 0) -
               doc_number(d, layer, k, now, 0);
      }
      if (what == "zoom") {
        const double sNow = doc_number(d, layer, "scale_x", now, 1);
        const double sAt = doc_number(d, layer, "scale_x", target, 1);
        return std::abs(sNow) > 1e-6 ? 100.0 * sAt / sNow : 100.0;
      }
      if (what == "alpha") {
        const double aNow = doc_number(d, layer, "opacity", now, 1);
        const double aAt = doc_number(d, layer, "opacity", target, 1);
        return std::abs(aNow) > 1e-6 ? aAt / aNow : 1.0;
      }
    }
    return usual;
  }
  if (name.rfind("aviutl.group", 0) == 0 && name.size() > 12 &&
      std::all_of(name.begin() + 12, name.end(),
                  [](unsigned char c) { return std::isdigit(c); })) {
    int in = layer;
    const int steps = std::min(std::atoi(name.c_str() + 12), 64);
    for (int n = steps; in && n >= 0; --n)
      in = (int)doc_number(d, in, "parent", d.stage->now, 0);
    return in ? layerOf(in) : NAN;
  }
  if (name.rfind("aviutl.layer", 0) != 0) return NAN;
  size_t p = 12;
  while (p < name.size() && std::isdigit((unsigned char)name[p])) ++p;
  if (p == 12) return NAN;
  const std::string digits = name.substr(12, p - 12);
  char* endp = nullptr;
  errno = 0;
  const unsigned long long parsed =
      std::strtoull(digits.c_str(), &endp, 10);
  if (errno == ERANGE || endp != digits.c_str() + digits.size() ||
      parsed < 1 || parsed > laid.size())
    return NAN;
  const size_t n = (size_t)parsed;
  const int other = laid[n - 1];
  std::string what, atSpec;
  if (p < name.size() && name[p] == '.') {
    const size_t wStart = ++p;
    while (p < name.size() &&
           (std::isalnum((unsigned char)name[p]) || name[p] == '_'))
      ++p;
    if (p == wStart) return NAN;
    what = name.substr(wStart, p - wStart);
  }
  if (p < name.size() && name[p] == '@') {
    if (p + 1 >= name.size()) return NAN;
    atSpec = name.substr(p + 1);
    p = name.size();
  }
  if (p != name.size()) return NAN;
  if (what.empty()) return 1;
  const double start = doc_number(d, other, "start", 0, 0),
               now = !atSpec.empty() ? start + std::atof(atSpec.c_str())
                                     : d.stage->now;
  if (what == "time") return now - start;
  double frame[8];
  if (!doc_frame(d, other, now, frame)) return NAN;
  const double ppp =
      (double)d.stage->view->getViewport().width / std::max(1, d.stage->w);
  if (what == "x") return (frame[0] - (box[0] + box[2]) / 2) * ppp;
  if (what == "y") return (frame[1] - (box[1] + box[3]) / 2) * ppp;
  if (what == "z" || what == "rx" || what == "ry" || what == "cx" ||
      what == "cy" || what == "cz")
    return 0;
  if (what == "rz") return frame[4];
  if (what == "alpha") return doc_number(d, other, "opacity", now, 1);
  if (what == "zoom") return 100;
  return NAN;
}

// Sets backdrop reading on every material that has a blendWay parameter.
void doc_reading(Stage& s, DocShownLayer& t, float way, float behind,
                 Texture* picture) {
  const Camera& eye = s.view->getCamera();
  const mat4f seen = mat4f(eye.getProjectionMatrix() * eye.getViewMatrix());
  doc_parts(
      s, t, [&](RenderableManager& faces, RenderableManager::Instance one) {
        for (size_t part = 0; part < faces.getPrimitiveCount(one); ++part)
          if (MaterialInstance* look = faces.getMaterialInstanceAt(one, part);
              look && look->getMaterial()->hasParameter("blendWay"))
            look->setParameter("blendWay", way),
                look->setParameter("behind", behind),
                look->setParameter("behindEye", seen),
                look->setParameter(
                    "backdrop", picture,
                    TextureSampler(TextureSampler::MinFilter::NEAREST,
                                   TextureSampler::MagFilter::NEAREST));
      });
}
// doc_reading for a layer with effects: blend mode is applied after effects.
void doc_sheet_reads(Doc& d, int layer, float way, Texture* picture) {
  const auto own = d.effects.layerFx.find(layer);
  if (own == d.effects.layerFx.end() || !own->second.look ||
      !own->second.look->getMaterial()->hasParameter("blendWay"))
    return;
  own->second.look->setParameter("blendWay", way);
  own->second.look->setParameter(
      "backdrop", picture,
      TextureSampler(TextureSampler::MinFilter::NEAREST,
                     TextureSampler::MagFilter::NEAREST));
}

}  // namespace motolii
