#include "document/evaluate/moment_fx.h"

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

#include "base/color.h"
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
using filament::RenderTarget;
using filament::Texture;
using filament::math::float2;
using filament::math::float3;
using filament::math::mat4f;

namespace {
constexpr float kIdentityH[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};

void pack_homography(float out[12], double r00, double r01, double r02,
                     double r10, double r11, double r12, double r20, double r21,
                     double r22) {
  out[0] = (float)r00, out[1] = (float)r01, out[2] = (float)r02, out[3] = 0.f;
  out[4] = (float)r10, out[5] = (float)r11, out[6] = (float)r12, out[7] = 0.f;
  out[8] = (float)r20, out[9] = (float)r21, out[10] = (float)r22, out[11] = 0.f;
}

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

bool mesh_half_extents(const Mesh* mesh, float2& half) {
  if (!mesh || mesh->pos.empty()) return false;
  half = {0.f, 0.f};
  for (const float3& p : mesh->pos)
    half.x = std::max(half.x, std::fabs(p.x)), half.y = std::max(half.y, std::fabs(p.y));
  return true;
}

int fx_param_layer(const ThingFx& e, const std::string& file, int fallback) {
  const auto it = e.fxOwnerByFile.find(file);
  return it != e.fxOwnerByFile.end() ? it->second : fallback;
}

std::string step_word_fallback(Doc& d, int owner, const std::string& sid,
                               const char* prop, bool* usedFallback = nullptr) {
  if (usedFallback) *usedFallback = false;
  std::string w = doc_word(d, owner, (sid.empty() ? std::string(prop) : sid + ":" + prop).c_str());
  if (w.empty() && !sid.empty()) {
    w = doc_word(d, owner, prop);
    if (usedFallback) *usedFallback = !w.empty();
  }
  return w;
}

void parse_hex_rgb(const std::string& word, float out[3]) {
  out[0] = out[1] = out[2] = 0.f;
  const size_t sp = word.find_first_of(" @");
  const std::string_view tok =
      sp == std::string::npos ? std::string_view(word) : std::string_view(word).substr(0, sp);
  float rgba[4];
  if (parse_hex_rgba(tok, rgba, /*allow_alpha=*/true, /*allow_hash=*/true))
    out[0] = rgba[0], out[1] = rgba[1], out[2] = rgba[2];
}

bool invert_3x3(const double h[3][3], float outH[12]) {
  const double c00 = h[1][1] * h[2][2] - h[1][2] * h[2][1],
               c01 = -(h[1][0] * h[2][2] - h[1][2] * h[2][0]),
               c02 = h[1][0] * h[2][1] - h[1][1] * h[2][0];
  const double det = h[0][0] * c00 + h[0][1] * c01 + h[0][2] * c02;
  if (std::fabs(det) < 1e-12) return false;
  const double inv = 1.0 / det;
  const double c10 = -(h[0][1] * h[2][2] - h[0][2] * h[2][1]),
               c11 = h[0][0] * h[2][2] - h[0][2] * h[2][0],
               c12 = -(h[0][0] * h[2][1] - h[0][1] * h[2][0]);
  const double c20 = h[0][1] * h[1][2] - h[0][2] * h[1][1],
               c21 = -(h[0][0] * h[1][2] - h[0][2] * h[1][0]),
               c22 = h[0][0] * h[1][1] - h[0][1] * h[1][0];
  pack_homography(outH, c00 * inv, c10 * inv, c20 * inv, c01 * inv, c11 * inv,
                  c21 * inv, c02 * inv, c12 * inv, c22 * inv);
  return true;
}

int doc_layer_below(Doc& d, int layer) {
  int prev = 0;
  for (int id : doc_laid(d)) {
    if (id == layer) return prev;
    if (is_visible_non_null(d, id)) prev = id;
  }
  return 0;
}

struct FrameAimCache {
  std::unordered_map<int, int> belowMap;
  std::unordered_set<int> maskSources;
};

int resolve_effect_mask_layer(
    Doc& d, int layer, const std::string& sid, double now,
    const std::unordered_map<int, int>* belowMap = nullptr) {
  bool usedFallback = false;
  const std::string mw =
      step_word_fallback(d, layer, sid, "effect_mask", &usedFallback);
  if (mw == "below") {
    if (!belowMap) return doc_layer_below(d, layer);
    const auto it = belowMap->find(layer);
    return it != belowMap->end() ? it->second : 0;
  }
  if (mw != "layer") return 0;
  const std::string lk = (sid.empty() || usedFallback)
                             ? std::string("effect_mask_layer")
                             : sid + ":effect_mask_layer";
  int ref = (int)std::lround(doc_number(d, layer, lk.c_str(), now, 0));
  if (ref <= 0 && !sid.empty() && !usedFallback)
    ref = (int)std::lround(doc_number(d, layer, "effect_mask_layer", now, 0));
  return ref;
}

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
    if (Texture* pic = thing_fx_seen(refFx.st)) {
      outTex = pic;
      if (refFx.world) {
        if (!thing_fx_ortho_model(refFx, refModel)) return false;
        haveModel = true;
      } else {
        if (refFx.box[2] - refFx.box[0] <= 1e-9 || refFx.box[3] - refFx.box[1] <= 1e-9)
          return false;
        const auto toNdc = [&](const double b[4], double out[4]) {
          out[0] = 2.0 * b[0] / s.w - 1.0, out[1] = 2.0 * b[2] / s.w - 1.0;
          out[2] = 1.0 - 2.0 * b[3] / s.h, out[3] = 1.0 - 2.0 * b[1] / s.h;
        };
        double r[4];
        toNdc(refFx.box, r);
        const double rw = r[1] - r[0], rh = r[3] - r[2];
        if (!dst.world) {
          double q[4];
          toNdc(dst.box, q);
          pack_homography(outH, (q[1] - q[0]) / rw, 0.0,
                          ((q[0] + q[1]) - (r[0] + r[1])) / rw, 0.0, (q[3] - q[2]) / rh,
                          ((q[2] + q[3]) - (r[2] + r[3])) / rh, 0.0, 0.0, 1.0);
          return true;
        }
        math::mat4 dstModel;
        if (!s.camera || !thing_fx_ortho_model(dst, dstModel)) return false;
        const math::mat4 m = stage_cam_proj(s.camera) * stage_cam_view(s.camera) * dstModel;
        const double ax = 2.0 / rw, bx = -(r[0] + r[1]) / rw;
        const double ay = 2.0 / rh, by = -(r[2] + r[3]) / rh;
        pack_homography(outH, ax * m[0][0] + bx * m[0][3], ax * m[1][0] + bx * m[1][3],
                        ax * m[3][0] + bx * m[3][3], ay * m[0][1] + by * m[0][3],
                        ay * m[1][1] + by * m[1][3], ay * m[3][1] + by * m[3][3],
                        m[0][3], m[1][3], m[3][3]);
        return true;
      }
    }
  }
  if (!haveModel) {
    const auto shIt = d.on_stage.shown.find(refLayer);
    if (shIt == d.on_stage.shown.end()) return false;
    outTex = doc_layer_picture_texture(d, refLayer);
    // Solid-color rect shapes have no texture; use white_point for alpha=1.
    if (!outTex && shIt->second.drawn && shIt->second.drawn->sheet)
      outTex = white_point(*d.stage);
    if (!outTex) return false;
    const Mesh* mesh = shIt->second.drawn   ? shIt->second.drawn->sheet
                       : shIt->second.video ? shIt->second.video->sheet
                                            : nullptr;
    float2 shHalf{0.f};
    if (!mesh_half_extents(mesh, shHalf) || shHalf.x <= 1e-6f ||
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

void refresh_matte_picture(Doc& d, int layer, Texture* pic) {
  if (!pic) return;
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  for (auto& [cutLayer, cut] : d.on_stage.cuts)
    if (cut.from == layer && cut.matte >= 0 && cut.tex != pic)
      matte_picture(*d.stage, cut.matte, pic), cut.tex = pic;
}

bool doc_layer_grade_spec(Doc& d, int layer, std::string& tmWord,
                          std::vector<std::string>& told) {
  tmWord.clear(), told.clear();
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

bool doc_layer_has_grade(Doc& d, int layer) {
  std::string tmWord;
  std::vector<std::string> told;
  return doc_layer_grade_spec(d, layer, tmWord, told);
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

// Unified step list builder shared by doc_layer_stands/shows and doc_layers_fx.
std::string build_layer_fx_steps(Doc& d, int layer, double now, ThingFx* outFx = nullptr) {
  const DocFxDual dual = doc_fx_dual_steps(d, layer, now);
  const bool dualBranch = dual.active && !dual.cascade;
  std::vector<std::string> steps =
      (dual.active && dual.cascade) ? dual.steps
      : dualBranch                  ? dual.a
                                    : doc_fx_steps_with_ids(d, layer);
  if (dualBranch) steps.insert(steps.end(), dual.b.begin(), dual.b.end());
  std::vector<float> weights = (dual.active && dual.cascade) ? dual.weights : std::vector<float>{};
  if (outFx) {
    outFx->stepOwners.assign(steps.size(), layer);
    outFx->fxOwnerByFile.clear();
    for (const std::string& st : steps) outFx->fxOwnerByFile[st] = layer;
  }
  if (!dualBranch) {
    for (const int g : doc_each_groups_for(d, layer)) {
      for (const std::string& st : doc_fx_steps_with_ids(d, g)) {
        steps.push_back(st);
        if (dual.active && dual.cascade) weights.push_back(1.0f);
        if (outFx) outFx->stepOwners.push_back(g), outFx->fxOwnerByFile[st] = g;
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
}  // namespace

Texture* doc_layer_picture_texture(Doc& d, int refLayer) {
  if (refLayer <= 0) return nullptr;
  if (const auto fxIt = d.effects.layerFx.find(refLayer);
      fxIt != d.effects.layerFx.end())
    if (Texture* pic = thing_fx_seen(fxIt->second.st)) return pic;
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
  return doc_word(d, layer, "shape") == "null" &&
         !doc_group_is_each(d, layer) && doc_fx_any_screen(d, layer);
}

bool doc_layer_own_lighting(Doc& d, int layer) {
  if (doc_word(d, layer, "kind") == "environment") return false;
  if (!doc_word(d, layer, "hdr_file").empty() ||
      !doc_word(d, layer, "room").empty())
    return true;
  return doc_number(d, layer, "use_scene_lights", d.stage ? d.stage->now : 0.0,
                    1.0) < 0.5;
}

bool doc_own_fx(Doc& d, int layer) {
  if (doc_group_is_each(d, layer)) return false;
  if (doc_layer_own_lighting(d, layer) || doc_layer_has_grade(d, layer))
    return true;
  const auto shown = d.on_stage.shown.find(layer);
  const bool has_direct_mesh =
      shown != d.on_stage.shown.end() && shown->second.shape &&
      shown->second.shape->objects;
  if (has_direct_mesh) {
    // Direct 3D meshes deform in-place; only non-points FX need offscreen passes.
    for (const std::string& w : doc_fx_steps(d, layer))
      if (!points_is(w) && doc_fx_files({w})) return true;
  } else if (doc_fx_any_screen(d, layer)) {
    return true;
  }
  for (const int g : doc_each_groups_for(d, layer))
    if (doc_fx_any_screen(d, g)) return true;
  // Render 2d-space 3D layers offscreen so they composite in timeline order.
  if (shown != d.on_stage.shown.end() && shown->second.space == 2) {
    if (shown->second.solid || shown->second.shape) return true;
    if (shown->second.drawn && shown->second.drawn->boxed.z > 0.f &&
        doc_literal(d, layer, "scale_z", d.stage ? d.stage->now : 0.0, 1) != 0.0)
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
      PointsStep st{path, {}};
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

bool doc_layer_stands(Doc& d, int layer, ThingFx& e) {
  if (doc_layer_own_lighting(d, layer) ||
      doc_word(d, layer, "depth_composite") == "z_merge" ||
      doc_layer_has_grade(d, layer))
    return false;
  thing_effects(*d.stage, e.st, build_layer_fx_steps(d, layer, d.stage->now));
  if (e.st.readsBackdropDirect || e.st.wide || e.st.hasExternalSteps() ||
      doc_holds_fx(d, layer) ||
      any_layer_fx_matches(d, layer, [](const std::string& w) {
        return solid_is(w) || points_is(w);
      }))
    return false;
  const auto shown = d.on_stage.shown.find(layer);
  float2 half{0.f};
  float deep = 0.f;
  return shown != d.on_stage.shown.end() && !shown->second.solid &&
         !shown->second.shape && doc_members(d, layer) == 1 &&
         doc_half(d, layer, &half, &deep) && deep == 0.f;
}

bool doc_layer_shows(Doc& d, int layer, ThingFx& e) {
  const std::string dc = doc_word(d, layer, "depth_composite");
  if (dc == "layer") return false;
  if (dc != "z_merge" && !doc_layer_own_lighting(d, layer) &&
      doc_layer_has_grade(d, layer))
    return false;
  thing_effects(*d.stage, e.st, build_layer_fx_steps(d, layer, d.stage->now));
  if (any_layer_fx_matches(d, layer, solid_is)) return false;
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
  std::map<int, size_t> dagRank;
  for (size_t i = 0; i < d.dag_state.layer_fx_order.size(); ++i)
    dagRank[d.dag_state.layer_fx_order[i]] = i;
  const auto sortKey = [&](const std::pair<int, int>& p) {
    const auto it = dagRank.find(p.second);
    return std::tuple<int, size_t, int>(it != dagRank.end() ? 1 : 0,
                                        it != dagRank.end() ? it->second : 0, p.first);
  };
  std::stable_sort(order.begin(), order.end(),
                   [&](const auto& a, const auto& b) { return sortKey(a) < sortKey(b); });
  return order;
}

// Output linear Rec.709 into st.shot so effected.mat avoids double tone mapping.
void sync_layer_fx_grading(Doc& d, Stage& s, int layer, ThingFx& e) {
  std::string tmWord;
  std::vector<std::string> told;
  e.ownGrading = doc_layer_grade_spec(d, layer, tmWord, told);
  if (!e.ownGrading) {
    stage_view_configure_layer_post(s, e.view, false, {});
    if (e.grading) {
      stage_view_set_grading(e.view, nullptr);
      stage_destroy_grading(s, e.grading);
      e.grading = nullptr, e.gradedKey.clear();
    }
    return;
  }
  const bool hasJsonGrade =
      std::any_of(told.begin(), told.end(), [](const std::string& t) {
        return t.find("\"colorGrading\"") != std::string::npos;
      });
  if (tmWord.empty() && (tmWord = doc_env_word(d, "tone_mapping", s.now)).empty())
    tmWord = "pbr_neutral";
  std::string key = hasJsonGrade ? "json:" : "tm:" + tmWord;
  if (hasJsonGrade)
    for (const std::string& t : told) key += t;
  if (e.gradedKey != key || !e.grading) {
    filament::ColorGrading* next =
        stage_build_linear_grading(s, tmWord, told, hasJsonGrade);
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
  const auto shownIt = d.on_stage.shown.find(layer);
  const bool has_direct_mesh =
      shownIt != d.on_stage.shown.end() &&
      ((shownIt->second.shape && shownIt->second.shape->objects) ||
       (shownIt->second.drawn && shownIt->second.drawn->cut &&
        shownIt->second.drawn->boxed.z > 0.f && shownIt->second.drawn->open &&
        shownIt->second.drawn->sheet && shownIt->second.drawn->sheet->objects));
  e.pointsSteps = doc_points_steps(d, layer);
  // Flat layers with points deformers use Plane.js; 3D meshes deform in-place.
  if (e.solidFile.empty() && !e.pointsSteps.empty() && !has_direct_mesh)
    for (const std::filesystem::path& folder : doc_folders("solids"))
      if (std::error_code wrong; std::filesystem::exists(folder / "Plane.js", wrong))
        e.solidFile = (folder / "Plane.js").generic_string();
  if (const DocScript* sc =
          e.solidFile.empty() ? nullptr : doc_script_of(d, e.solidFile)) {
    e.parameters.clear(), e.words.clear();
    for (size_t i = 0; i < sc->parameters.size(); ++i) {
      const ScriptParameter& k = sc->parameters[i];
      if (k.kind != "select") {
        e.parameters[k.name] =
            doc_number(d, layer, sc->names[i].c_str(), d.stage->now, k.usual);
      } else {
        const std::string w = doc_word(d, layer, sc->names[i].c_str());
        e.words[k.name] = w.empty() ? k.words.substr(0, k.words.find(' ')) : w;
      }
    }
    float2 half{0.5f};
    doc_half(d, layer, &half);
    e.size = 2.f * half, e.contours.clear(), e.contoursKey = 0;
    if (solid_reads(e.solidFile) && shownIt != d.on_stage.shown.end() &&
        shownIt->second.drawn &&
        canvas_vector_contours(shownIt->second.drawn, e.contours)) {
      uint64_t h = kFnv1aOffset;
      for (const auto& ring : e.contours) {
        const size_t n = ring.size();
        h = fnv1a64(&n, sizeof n, h);
        if (n) h = fnv1a64(ring.data(), n * sizeof(float), h);
      }
      e.contoursKey = h;
    }
    thing_fx_solid(s, e, false);
  } else if (e.solid) {
    take_off(s, e.solid), delete e.solid, e.solid = nullptr, e.solidSaid.clear();
  }
  if (e.solid && !e.pointsSteps.empty())
    thing_fx_points(s, e);
  else if (e.solid && e.points)
    mesh_points_restore(s, e.solid, e.points);
}

ScreenNumbers make_layer_fx_numbers(Doc& d, int layer, ThingFx& e) {
  return [&d, layer, &e](const std::string& file, const std::string& name, double usual) {
    if (name == "clip_time") return e.cachedClipTime;
    if (name == "clip_length") return e.cachedClipLength;
    if (name.rfind("layerRect_", 0) == 0) {
      if (!e.hasCachedLayerRect) return 0.0;
      const size_t i = std::string_view("xyzw").find(name.back());
      return i < 4 ? e.cachedLayerRect[i] : 0.0;
    }
    if (name.rfind("backdropBox_", 0) == 0) {
      double work[4], norm[4];
      thing_fx_work(*d.stage, work), norm_rect(e.box, work, norm);
      const size_t i = std::string_view("xyzw").find(name.back());
      return i < 4 ? norm[i] : norm[3];
    }
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    if (name.rfind("aviutl.track.", 0) == 0) {
      if (const size_t atPos = name.find('@', 13); atPos != std::string::npos) {
        const int paramLayer = fx_param_layer(e, file, layer);
        const double t = doc_number(d, layer, "start", 0, 0) +
                         std::strtod(name.c_str() + atPos + 1, nullptr);
        const std::string key = doc_screen_parameter(
            fx_entry_path(file), name.substr(13, atPos - 13), fx_entry_id(file));
        return doc_number(d, paramLayer, key.c_str(),
                          doc_each_eval_ctx(d, paramLayer, layer, t), usual);
      }
    }
    if (name.rfind("aviutl.", 0) == 0)
      return doc_aviutl_asked(d, layer, e.box, name, usual);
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
      if (!doc_shutter(d, layer, now, &open, &moves) || !moves ||
          !doc_frame(d, layer, now - 0.5 * open, was) ||
          !doc_frame(d, layer, now + 0.5 * open, is))
        return 0.0;
      const math::double3 way = (doc_shown_at(d, layer, now + 0.5 * open)[3] -
                                 doc_shown_at(d, layer, now - 0.5 * open)[3]).xyz;
      const double dx = e.world ? dot(way, e.square[0].xyz) * e.own[4] : is[0] - was[0],
                   dy = e.world ? -dot(way, e.square[1].xyz) * e.own[4] : is[1] - was[1];
      // Point opposite to travel so blur trails behind the layer.
      return name == "blurLength" ? thing_fx_ppp(*d.stage) * std::hypot(dx, dy)
                                  : std::atan2(-dy, -dx) * 180.0 / M_PI;
    }
    const int paramLayer = fx_param_layer(e, file, layer);
    const std::string srcPath = fx_entry_path(file);
    const std::string paramKey = doc_screen_parameter(srcPath, name, fx_entry_id(file));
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

void aim_layer_fx_backdrop_homography(Stage& s, ThingFx& e) {
  e.st.hasBackdropHomography = false;
  if (!e.world || !e.st.readsBehind) return;
  const Camera* cam =
      s.view_behind ? stage_view_get_camera(s.view_behind) : s.camera;
  math::mat4 dstModel;
  if (!cam || !thing_fx_ortho_model(e, dstModel)) return;
  const math::mat4 m = stage_cam_proj(cam) * stage_cam_view(cam) * dstModel;
  pack_homography(e.st.backdropHomography, m[0][0], m[1][0], m[3][0], m[0][1],
                  m[1][1], m[3][1], m[0][3], m[1][3], m[3][3]);
  e.st.hasBackdropHomography = true;
}

void try_flat_bypass(Doc& d, int layer, ThingFx& e, const DocShownLayer& sh,
                     double now) {
  const int parentLayer = (int)std::lround(doc_number(d, layer, "parent", 0, 0));
  const std::string pm = parentLayer > 0 ? doc_word(d, parentLayer, "group_mask") : "";
  if (e.ownGrading || !e.world || e.shell || !e.solidFile.empty() || e.st.rack.empty() ||
      pm == "mask" || pm == "exclude" || doc_members(d, layer) != 1 ||
      !doc_sheet_material(d, layer).empty() || doc_word(d, layer, "fill") == "behind" ||
      doc_number(d, layer, "emissive", now, 0) != 0.0 || !stage_mi_has_param(e.look, "opacity"))
    return;
  if (!sh.drawn || !sh.drawn->texture || !sh.drawn->sheet || sh.drawn->sheet->pos.size() < 4 ||
      sh.video || sh.sketch || sh.solid || sh.grains || !sh.deep.empty() || sh.clipped)
    return;
  const Canvas2D& c = *sh.drawn;
  if (c.cut || c.vector || c.inLight || c.boxed.z != 0.f || !c.fx.wear.empty() ||
      c.edgeLook || !c.letters.empty())
    return;
  const math::mat4 place = doc_shown_at(d, layer, now);
  const double sx = length(place[0].xyz), sy = length(place[1].xyz),
               across = e.ortho[0] + e.ortho[1], tall = e.ortho[2] + e.ortho[3];
  float2 shHalf{0.f};
  if (sx <= 1e-6 || sy <= 1e-6 || across <= 1e-9 || tall <= 1e-9 ||
      std::fabs(dot(place[0].xyz, place[1].xyz)) > 1e-5 * sx * sy ||
      !mesh_half_extents(c.sheet, shHalf))
    return;
  const double hx = shHalf.x * sx, hy = shHalf.y * sy;
  const double uw = (2.0 * hx) / across, vh = (2.0 * hy) / tall;
  if (uw <= 1e-6 || vh <= 1e-6) return;
  e.flatBypass = true, e.flatTex = c.texture;
  e.flatRect[0] = (float)((e.ortho[0] - hx) / across),
  e.flatRect[1] = (float)((e.ortho[3] - hy) / tall);
  e.flatRect[2] = (float)(1.0 / uw), e.flatRect[3] = (float)(1.0 / vh);
  e.flatWash[0] = c.wash.x, e.flatWash[1] = c.wash.y;
  e.flatWash[2] = c.wash.z, e.flatWash[3] = c.wash.w;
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
    const int ref = resolve_effect_mask_layer(d, layer, sid, now, &aimCache.belowMap);
    c.externalMask = nullptr, c.externalMaskMesh = nullptr;
    if (ref <= 0 || ref == layer) continue;
    const auto shIt = d.on_stage.shown.find(ref);
    // Rasterize textureless cut shapes directly through e.camera for crisp masks.
    if (!d.effects.layerFx.count(ref) && shIt != d.on_stage.shown.end() &&
        shIt->second.drawn && shIt->second.drawn->cut && !shIt->second.drawn->texture &&
        shIt->second.drawn->sheet && shIt->second.drawn->sheet->vb &&
        shIt->second.drawn->sheet->ib) {
      c.externalMaskMesh = shIt->second.drawn->sheet;
      c.externalMaskPlace = mat4f(doc_shown_at(d, ref, now));
      std::copy(kIdentityH, kIdentityH + 12, c.maskHomography);
      hasExternalEffectMask = true;
    } else if (doc_mask_homography(d, e, ref, now, c.externalMask, c.maskHomography)) {
      hasExternalEffectMask = true;
    }
  }
  e.cachedClipTime = now - doc_number(d, layer, "start", 0, 0);
  e.cachedClipLength = doc_lasts(d, layer);
  double frame[8];
  if ((e.hasCachedLayerRect = doc_fx_frame(d, layer, e, frame))) {
    const double ppp = thing_fx_ppp(s);
    e.cachedLayerRect[0] = ppp * (frame[0] - frame[2] / 2 - e.box[0]);
    e.cachedLayerRect[1] = ppp * (frame[1] - frame[3] / 2 - e.box[1]);
    e.cachedLayerRect[2] = ppp * frame[2], e.cachedLayerRect[3] = ppp * frame[3];
  }
  e.st.hasLayerRectPx = e.hasCachedLayerRect;
  std::copy(e.cachedLayerRect, e.cachedLayerRect + 4, e.st.layerRectPx);
  e.st.splitPieces.clear();
  e.st.layerText = doc_word(d, layer, "kind") == "text" ? doc_word(d, layer, "text") : "";
  // Bypass Filament 3D render for simple standing Canvas2D layers.
  e.flatBypass = false, e.flatTex = nullptr;
  if (const auto shownIt = d.on_stage.shown.find(layer); shownIt != d.on_stage.shown.end()) {
    if (shownIt->second.drawn && shownIt->second.drawn->letters.size() > 1) {
      const Canvas2D& c = *shownIt->second.drawn;
      e.st.splitPieces.reserve(c.letters.size());
      for (const float2& cut : c.letters)
        e.st.splitPieces.push_back(c.lettersDown ? std::array<float, 4>{0.f, cut.x, 1.f, cut.y}
                                                 : std::array<float, 4>{cut.x, 0.f, cut.y, 1.f});
    }
    try_flat_bypass(d, layer, e, shownIt->second, now);
  }
  return hasExternalEffectMask;
}

void aim_layer_fx_cache_and_sheet(Doc& d, Stage& s, int layer, ThingFx& e,
                                  bool hasExternalEffectMask) {
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const auto found = d.on_stage.shown.find(layer);
    const bool fxCacheable =
        !e.st.rack.empty() && e.st.allExternalCacheable() && !e.st.readsBehind &&
        std::all_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* f) {
          return f && f->historyFrames == 0 && f->others.empty() &&
                 std::none_of(f->targets.begin(), f->targets.end(),
                              [](const auto& t) { return t.persistent; });
        });
    // Allow static caching during x/y drags when local-space and DAG nodes are clean.
    const bool dagFxClean =
        !d.dag_state.dirty_sources.count(layer) && !d.dag_state.dirty_fx.count(layer);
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
          !sh.deep.empty() || sh.wordsMove || sh.stylesMove || sh.celMove)
        layerCacheable = false;
      needsGeneratorHead = layerCacheable && sh.solid;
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
        e.workerMesh = e.solid, meshLayer = layer;
      } else if (filament::Scene* ownScene = stage_view_get_scene(e.view)) {
        for (const auto& [cid, cfx] : d.effects.layerFx)
          if (cfx.in == ownScene && cfx.solid) { e.workerMesh = cfx.solid, meshLayer = cid; break; }
        if (!e.workerMesh)
          for (const auto& [cid, csh] : d.on_stage.shown)
            if (csh.scene == ownScene && csh.shape && !csh.shape->pos.empty()) {
              e.workerMesh = csh.shape, meshLayer = cid; break;
            }
      }
      if (e.workerMesh && meshLayer > 0)
        e.workerMeshModel = doc_place(d, meshLayer, d.stage->now);
    }
    e.cacheEligible = layerCacheable;
    e.cacheNeedsGeneratorHead = layerCacheable && needsGeneratorHead;
    if (layerCacheable) {
      uint64_t h = kFnv1aOffset;
      const DocShownLayer& sh = found->second;
      mix_vals(h, sh.drawn, sh.shape, sh.in), mix_str(h, sh.of);
      if (sh.drawn) {
        const Canvas2D& c = *sh.drawn;
        mix_vals(h, c.texture, c.sheet, c.wash, c.trimmed, c.bent, c.bentSteps.size());
        for (const PathOpStep& ps : c.bentSteps) mix_vals(h, ps);
        const uint64_t bc = s.bent ? s.bent->changes.load(std::memory_order_acquire) : 0;
        mix_vals(h, c.bentVoxel, c.joined.how, c.joined.much, c.joined.at.size(),
                 c.morphed.how, c.morphed.much, c.morphed.at.size(), c.traced.how,
                 c.traced.at.size(), bc);
      }
      mix_vals(h, doc_dag_fx_version(d, layer));
      for (const int owner : e.stepOwners)
        if (owner != layer)
          mix_vals(h, doc_dag_fx_version(d, owner), uint8_t(d.held.touches(owner) ? 1 : 0));
      const math::mat4 worldAt = doc_shown_at(d, layer, d.stage->now);
      mix_vals(h, e.world ? (stage_cam_view(e.camera) * worldAt) : worldAt,
               doc_number(d, layer, "opacity", d.stage->now, 1) *
                   doc_group_opacity(d, layer, d.stage->now));
      mix_str(h, doc_word(d, layer, "color"));
      mix_vals(h, stage_cam_proj(e.camera));
      if (!e.world) mix_vals(h, stage_cam_model(e.camera));
      float ap = 0.f, shutter = 0.f, sens = 0.f;
      stage_cam_exposure(e.camera, &ap, &shutter, &sens);
      mix_vals(h, ap, shutter, sens, stage_view_viewport(e.view));
      mix_str(h, e.st.files);
      mix_vals(h, e.st.frame, e.st.own, e.st.ground, e.ownGrading);
      mix_str(h, e.gradedKey);
      e.cacheBaseKey = h;
    } else {
      e.cacheValid = false;
    }
  }
  refresh_matte_picture(d, layer, thing_fx_seen(e.st));
  if (!e.look) return;
  doc_bind_texture(e.look, "image", thing_fx_seen(e.st), !e.shell);
  // Keep offscreen unlit renderables linear (toneKeep=0) and apply toneKeep once on sheet.
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  stage_param_float(e.look, "glowing",
                    (float)doc_number(d, layer, "emissive", d.stage->now, 0));
  const auto shIt = d.on_stage.shown.find(layer);
  if (shIt != d.on_stage.shown.end()) {
    doc_material_instances(s, shIt->second, [](MaterialInstance* mi) {
      if (stage_mi_has_param(mi, "toneKeep"))
        stage_param_float(mi, "toneKeep", 0.f);
    });
  }
  if (stage_mi_has_param(e.look, "toneKeep")) {
    const bool lit3d = shIt != d.on_stage.shown.end() &&
                       (shIt->second.solid || shIt->second.shape ||
                        (shIt->second.drawn && shIt->second.drawn->inLight));
    const double defPost =
        (shIt != d.on_stage.shown.end() && shIt->second.space == 2) ? 0.0 : 1.0;
    const bool wantPost =
        doc_number(d, layer, "post_process", d.stage->now, defPost) > 0.5;
    stage_param_float(e.look, "toneKeep",
                      (wantPost && (e.ownGrading || !lit3d)) ? s.toneKeep : 0.f);
  }
}

void aim_layer_fx(Stage& s, Doc& d, int layer, ThingFx& e,
                  const FrameAimCache& aimCache) {
  double work[4], box[4], seen[4];
  thing_fx_work(s, work);
  std::copy(work, work + 4, box);
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const bool found =
        !doc_holds_fx(d, layer) && doc_seen_box(d, layer, d.stage->now, seen);
    if (found) {
      const double m = 128.0 / thing_fx_ppp(s);
      box[0] = std::max(work[0], seen[0] - m),
      box[1] = std::max(work[1], seen[1] - m);
      box[2] = std::min(work[2], seen[2] + m),
      box[3] = std::min(work[3], seen[3] + m);
    }
    if (box[2] - box[0] < 1 || box[3] - box[1] < 1)
      std::copy(work, work + 4, box);
    e.st.frame[0] = 0, e.st.frame[1] = 0, e.st.frame[2] = 1, e.st.frame[3] = 1;
    const bool shown = found && !e.shell && !e.st.wide;
    if (!e.shell && !e.st.wide) {
      norm_rect(box, work, e.st.frame);
      std::copy(work, work + 4, box);
    }
    if (shown)
      norm_rect(seen, work, e.st.own);
    else
      std::copy(e.st.frame, e.st.frame + 4, e.st.own);
    if (e.st.wide) {
      std::copy(found ? seen : box, (found ? seen : box) + 4, e.st.thingSeen);
      std::copy(work, work + 4, box);
    }
  }
  if (!e.solidFile.empty()) return doc_layer_solid_aim(d, layer, e);
  // Exclude sheet from backdrop capture.
  if (e.st.readsBehind) {
    s.backdropRead = true;
    for (const Stage::Renderable& made : s.renderables)
      if (made.of == e.sheet)
        stage_entity_set_layer_mask(s, made.thing, 0xFF, 0x02);
  }
  {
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
    for (size_t si = 0; si < e.st.rack.size(); ++si) {
      const int stepOwner = si < e.stepOwners.size() ? e.stepOwners[si] : layer;
      const EvalCtx stepCtx = doc_each_eval_ctx(d, stepOwner, layer, now);
      const std::string& sid = si < e.st.stepIds.size() ? e.st.stepIds[si] : std::string();
      const auto sw = [&](const char* prop) {
        return doc_word(d, stepOwner, (sid.empty() ? std::string(prop) : sid + ":" + prop).c_str());
      };
      const auto sn = [&](const char* prop, double def) {
        return doc_number(d, stepOwner,
                          (sid.empty() ? std::string(prop) : sid + ":" + prop).c_str(),
                          stepCtx, def);
      };
      StepComposite& c = e.st.stepComposites[si];
      const std::string mw = step_word_fallback(d, stepOwner, sid, "effect_mask");
      c.maskAuto = mw.empty() || mw == "auto";
      c.maskMode = c.maskAuto                         ? StepComposite::MaskNone
                   : mw == "self"                     ? StepComposite::MaskSelf
                   : (mw == "below" || mw == "layer") ? StepComposite::MaskExternal
                                                      : StepComposite::MaskNone;
      c.maskEdgeMode = step_word_fallback(d, stepOwner, sid, "effect_mask_mode") == "solid" ? 1 : 0;
      c.maskInvert = sn("effect_mask_invert", 0) > 0.5;
      const std::string ow = sw("effect_output");
      c.outputMode = ow == "luma_mask"    ? StepComposite::OutputLumaMask
                     : ow == "alpha_mask" ? StepComposite::OutputAlphaMask
                     : ow == "key_black"  ? StepComposite::OutputKeyBlack
                                          : StepComposite::OutputEffect;
      c.outputInvert = sn("effect_output_invert", 0) > 0.5;
      parse_hex_rgb(sw("effect_background"), c.bgColor);
      c.bgOpacity = (float)std::clamp(sn("effect_background_opacity", 0), 0.0, 1.0);
      const std::string bw = sw("effect_blend");
      c.blendMode = bw == "add"        ? StepComposite::BlendAdd
                    : bw == "screen"   ? StepComposite::BlendScreen
                    : bw == "multiply" ? StepComposite::BlendMultiply
                    : bw == "overlay"  ? StepComposite::BlendOverlay
                                       : StepComposite::BlendNormal;
      c.opacity = (float)std::clamp(sn("effect_opacity", 1.0), 0.0, 1.0);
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
      if (!bounded) continue;
      const bool autoSelf = !e.st.isAdjustmentLayer && (c.bgOpacity > 1e-4f || fx->fillsAlpha);
      const StepComposite::MaskMode effMask = c.resolvedMask(autoSelf);
      if (c.bgOpacity > 1e-4f && effMask == StepComposite::MaskNone) {
        bounded = false;
        continue;
      }
      const bool clippedToSelf = effMask == StepComposite::MaskSelf && !c.maskInvert;
      const bool isTransition =
          std::find(fx->others.begin(), fx->others.end(), "endImage") != fx->others.end();
      if (clippedToSelf || isTransition || fx->spillKind == ScreenFx::SpillKind::Zero)
        continue;
      double pad = -1.0;
      if (fx->spillKind == ScreenFx::SpillKind::FixedPx)
        pad = fx->spillBase;
      else if (fx->spillKind == ScreenFx::SpillKind::ParamPx && fx->spillField >= 0 &&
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
    // Pure pointwise chains end in toLinear which zeroes a<=0 pixels.
    if (baseBounded && !e.st.fx.empty() && bounded &&
        std::all_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* fx) {
          return fx && fx->pointwise && (fx->preservesZeroAlpha || fx->preservesAlpha);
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
    // Prepare Jump-Flood SDF shaders before beginFrame.
    if (!cull && std::any_of(e.st.fx.begin(), e.st.fx.end(), [](const ScreenFx* fx) {
          return fx && std::find(fx->others.begin(), fx->others.end(), "sdf") != fx->others.end();
        }))
      edge_prepare(s);
  }
  if (e.culled) {
    if (e.world && e.sheet)
      move(s, e.sheet, [](int, const mat4f&) { return mat4f::scaling(float3{0.f}); });
    else if (!e.world && e.look)
      stage_param_mat4(e.look, "place", mat4f::scaling(float3{0.f}));
    return;
  }
  e.world ? doc_layer_stand(d, layer, e) : thing_fx_aim(s, e, box);
  aim_layer_fx_backdrop_homography(s, e);
  const bool hasExternalEffectMask = aim_layer_fx_composites(s, d, layer, e, aimCache);
  thing_fx_textures(s, e.st, e.view, !e.flatBypass);
  aim_layer_fx_cache_and_sheet(d, s, layer, e, hasExternalEffectMask);
}

ScreenTextures make_layer_fx_textures(Doc& d, int layer, ThingFx& e) {
  return [&d, layer, &e](const std::string& file,
                         const std::string& name) -> Texture* {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    if (name == "sdf") {
      const auto shIt = d.on_stage.shown.find(layer);
      return (shIt != d.on_stage.shown.end() && shIt->second.drawn)
                 ? shIt->second.drawn->edge[2]
                 : nullptr;
    }
    const std::string paramKey =
        doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
    const int ref = (int)std::lround(
        doc_number(d, layer, paramKey.c_str(), d.stage->now, 0));
    if (name == "endImage" && ref < 0)
      return screen_clear_texture(*d.stage, e.st);
    return doc_layer_picture_texture(d, ref);
  };
}

void destroy_read_resources(Stage& s, DocEffects::Read& r) {
  stage_destroy_rt(s, r.into);
  const bool hadSeen = r.seen != nullptr;
  stage_destroy_texture(s, r.seen);
  if (hadSeen && r.seenWgpu) filament_sync_submit(s);
  if (s.dawn) s.dawn->release_texture(r.seenWgpu);
  stage_destroy_texture(s, r.deep);
}

void ensure_read_target(Stage& s, DocEffects::Read& r, uint32_t rw, uint32_t rh) {
  if (r.seen && r.w == rw && r.h == rh) return;
  destroy_read_resources(s, r);
  r.w = rw, r.h = rh;
  r.seenWgpu = s.dawn->create_texture(
      rw, rh, WGPUTextureFormat_RGBA16Float,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
          WGPUTextureUsage_CopySrc,
      "layer_backdrop");
  r.seen = stage_tex_import_native(
      s, rw, rh, 1, StageTexFormat::Rgba16f,
      (uint32_t)StageTexUsage::ColorAttachment | (uint32_t)StageTexUsage::Sampleable,
      (intptr_t)r.seenWgpu);
  if (r.seen) stage_register_wgpu(s, r.seen, r.seenWgpu);
  r.deep = stage_tex_create_2d(s, rw, rh, 1, StageTexFormat::Depth24,
                               (uint32_t)StageTexUsage::DepthAttachment);
  r.into = stage_make_rt(s, r.seen, r.deep);
}

struct LayerPass { int layer = 0; std::function<void()> run; };
struct PendingLayerPasses { const Doc* doc = nullptr; std::vector<LayerPass> passes; };
PendingLayerPasses& pending_layer_passes() { thread_local PendingLayerPasses p; return p; }

}  // namespace

void doc_layers_fx(Doc& d) {
  Stage& s = *d.stage;
  s.before.clear(), s.aim.clear(), s.after.clear(), d.effects.beforeOf.clear();
  PendingLayerPasses& pending = pending_layer_passes();
  pending.doc = &d, pending.passes.clear();
  const auto order = sort_layer_fx_order(d);
  std::shared_ptr<FrameAimCache> aimCache;
  if (!order.empty()) {
    aimCache = std::make_shared<FrameAimCache>();
    s.aim.push_back([&d, aimCache] {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      aimCache->belowMap.clear(), aimCache->maskSources.clear();
      for (const auto& [cutLayer, cut] : d.on_stage.cuts)
        if (cut.from > 0) aimCache->maskSources.insert(cut.from);
      int prev = 0;
      for (int id : doc_laid(d)) {
        aimCache->belowMap[id] = prev;
        if (is_visible_non_null(d, id)) prev = id;
      }
      const double now = d.stage ? d.stage->now : 0.0;
      for (const auto& [otherLayer, otherFx] : d.effects.layerFx) {
        for (const std::string& entry : doc_fx_entries(d, otherLayer)) {
          const int ref = resolve_effect_mask_layer(
              d, otherLayer, doc_fx_values_id(d, entry), now,
              &aimCache->belowMap);
          if (ref > 0 && ref != otherLayer) aimCache->maskSources.insert(ref);
        }
      }
    });
  }
  pending.passes.reserve(order.size());
  for (const auto& [deep, layer] : order) {
    ThingFx& e = d.effects.layerFx.at(layer);
    build_layer_fx_steps(d, layer, s.now, &e);
    sync_layer_fx_grading(d, s, layer, e);
    sync_layer_fx_solid(d, s, layer, e);
    e.st.sounds = [&d, layer](const std::string& file, const std::string& name, bool fft, int wide) {
      return doc_sound_now(d, layer, file, name, fft, wide);
    };
    e.st.words = [&d, layer, &e](const std::string& file, const std::string& name,
                                 const std::string& def) {
      std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
      const int paramLayer = fx_param_layer(e, file, layer);
      const std::string key = doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
      std::string stored;
      return doc_word_stored(d, paramLayer, key.c_str(), stored) ? stored : def;
    };
    const ScreenNumbers numbers = make_layer_fx_numbers(d, layer, e);
    const ScreenTextures textures = make_layer_fx_textures(d, layer, e);
    s.aim.push_back([&s, &d, layer, &e, aimCache] { aim_layer_fx(s, d, layer, e, *aimCache); });
    d.effects.beforeOf.push_back(layer);
    pending.passes.push_back({layer, [&d, layer, &e, numbers, textures] {
                                if (!e.solidFile.empty())
                                  return doc_layer_solid(d, layer, e, numbers, textures);
                                thing_effects_draw(*d.stage, e.st, e.view, numbers, textures, &e);
                                if (e.shell) doc_layer_shell(d, layer, e, true);
                              }});
    if (e.shell)
      s.after.push_back([&d, layer, &e] { doc_layer_shell(d, layer, e, false); });
  }
}

void doc_layers_read(Doc& d,
                     const std::vector<std::pair<int, DocShownLayer*>>& laid) {
  Stage& s = *d.stage;
  std::vector<LayerPass> passes;
  if (PendingLayerPasses& pending = pending_layer_passes();
      pending.doc == &d) {
    passes = std::move(pending.passes);
    pending.passes.clear(), pending.doc = nullptr;
  }
  const auto reads = [&](int layer) {
    const auto fxIt = d.effects.layerFx.find(layer);
    return (fxIt != d.effects.layerFx.end() && fxIt->second.st.readsBehind) ||
           doc_blend_way_sample(d, layer, s.now) > 0.5f ||
           doc_word(d, layer, "fill") == "behind" ||
           doc_sheet_material(d, layer) == "glass";
  };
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
    destroy_read_resources(s, r->second);
    r = d.effects.reads.erase(r);
  }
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
    needed.clear(), visitedLayers.clear(), layerStack.clear();
    layerStack.push_back(rootLayer);
    while (!layerStack.empty()) {
      const int lid = layerStack.back();
      layerStack.pop_back();
      if (!visitedLayers.insert(lid).second) continue;
      if (const auto kIt = passIdx.find(lid); kIt != passIdx.end() && !emitted[kIt->second])
        needed.push_back(kIt->second);
      if (const auto it = finalImgs.find(lid); it != finalImgs.end()) {
        std::vector<uint32_t> nodeStack = {it->second};
        std::set<uint32_t> seenNodes;
        while (!nodeStack.empty()) {
          const uint32_t nid = nodeStack.back();
          nodeStack.pop_back();
          if (!seenNodes.insert(nid).second) continue;
          if (const core::DagNode* node = d.dag.node(nid)) {
            if (node->layerId > 0 && node->layerId != lid) layerStack.push_back(node->layerId);
            for (uint32_t inId : node->inputs) nodeStack.push_back(inId);
          }
        }
      }
      if (const auto cutIt = d.on_stage.cuts.find(lid);
          cutIt != d.on_stage.cuts.end() && cutIt->second.from > 0)
        layerStack.push_back(cutIt->second.from);
      if (const auto eIt = d.effects.layerFx.find(lid); eIt != d.effects.layerFx.end())
        if (filament::Scene* const ownScene = stage_view_get_scene(eIt->second.view))
          for (const auto& [cid, cfx] : d.effects.layerFx)
            if (cid != lid && cfx.in == ownScene) layerStack.push_back(cid);
    }
    std::sort(needed.begin(), needed.end());
    for (size_t k : needed)
      if (!emitted[k]) emitted[k] = 1, s.before.push_back(std::move(passes[k].run));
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
      const uint32_t rw = s.desk.w ? s.desk.w : (uint32_t)s.w,
                     rh = s.desk.w ? s.desk.h : (uint32_t)s.h;
      ensure_read_target(s, r, rw, rh);
      const float way = doc_blend_way_sample(d, layer, s.now);
      if (const auto fxIt = d.effects.layerFx.find(layer); fxIt != d.effects.layerFx.end())
        fxIt->second.st.backdropTex = r.seen;
      doc_reading(s, *laid[i].second, d.effects.layerFx.count(layer) ? 0.f : way,
                  doc_word(d, layer, "fill") == "behind" ? 1.f : 0.f, r.seen);
      doc_sheet_reads(d, layer, way, r.seen);
      s.before.push_back(
          [&s, over = std::vector<utils::Entity>(parts.begin() + (long)from[i], parts.end()),
           into = r.into, rw, rh] {
            if (!s.view_behind) return;
            std::vector<uint8_t> masks;
            masks.reserve(over.size());
            for (utils::Entity e : over)
              masks.push_back(stage_entity_layer_mask(s, e)),
                  stage_entity_set_layer_mask(s, e, 0xFF, 0x02);
            RenderTarget* const was = stage_view_get_rt(s.view_behind);
            const StageViewport wasVp = stage_view_viewport(s.view_behind);
            stage_view_set_rt(s.view_behind, into);
            stage_set_view_viewport(s.view_behind, {0, 0, rw, rh});
            filament_render_offscreen(s, s.view_behind), filament_sync_submit(s);
            stage_view_set_rt(s.view_behind, was);
            stage_set_view_viewport(s.view_behind, wasVp);
            for (size_t k = 0; k < over.size(); ++k)
              stage_entity_set_layer_mask(s, over[k], 0xFF, masks[k]);
          });
    }
    emit_fx_for(layer);
  }
  // Never drop FX passes for layers absent from `laid` (e.g. matte/off-stack).
  for (size_t k = 0; k < passes.size(); ++k)
    if (!emitted[k]) s.before.push_back(std::move(passes[k].run));
}

void doc_layer_solid_aim(Doc& d, int layer, ThingFx& e) {
  Stage& s = *d.stage;
  math::mat4 place;
  float2 half{0.5f};
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    place = doc_place(d, layer, d.stage->now), doc_half(d, layer, &half);
    e.cachedClipTime = d.stage->now - doc_number(d, layer, "start", 0, 0);
    e.cachedClipLength = doc_lasts(d, layer);
    e.hasCachedLayerRect = false;
  }
  thing_fx_face(s, e, place, half);
  thing_fx_textures(s, e.st, e.view);
  refresh_matte_picture(d, layer, thing_fx_seen(e.st));
  if (e.look) stage_param_mat4(e.look, "place", mat4f::scaling(float3{0.f}));
  if (!e.solid || !e.solidLook) return;
  move(s, e.solid, [&](int, const mat4f&) { return mat4f(place); });
  doc_bind_texture(e.solidLook, "image", thing_fx_seen(e.st), true,
                   e.solidRepeat ? 1 : 0);
}

void doc_layer_shell(Doc& d, int layer, ThingFx& e, bool on) {
  std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
  const auto t = d.on_stage.shown.find(layer);
  if (t == d.on_stage.shown.end() || on != e.looks.empty()) return;
  size_t n = 0;
  doc_entities(*d.stage, t->second, [&](utils::Entity ent) {
    size_t part = 0;
    stage_entity_for_each_material(*d.stage, ent, [&](MaterialInstance* cur) {
      if (on)
        e.looks.push_back(cur),
            stage_entity_set_material_at(*d.stage, ent, part, e.look);
      else if (n < e.looks.size() && cur == e.look)
        stage_entity_set_material_at(*d.stage, ent, part, e.looks[n]);
      ++part, ++n;
    });
  });
  if (!on) e.looks.clear();
}

// Quantize to 256pt steps to reuse textures across small moves; cap at 3x stage.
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
  for (const math::double2& q : {math::double2{0, 0}, {w, 0}, {0, h}, {w, h}}) {
    const math::double2 v = q - at;
    const double a = (v.x * up.y - v.y * up.x) / det,
                 b = (across.x * v.y - across.y * v.x) / det;
    sides[0] = std::max(sides[0], -a), sides[1] = std::max(sides[1], a);
    sides[2] = std::max(sides[2], -b), sides[3] = std::max(sides[3], b);
  }
  const double most = 3.0 * std::max(w, h) / seen, step = 256.0 / seen;
  for (int i = 0; i < 4; ++i)
    sides[i] = std::ceil(std::min(sides[i], most) / step) * step;
}

void doc_layer_stand(Doc& d, int layer, ThingFx& e) {
  math::mat4 place;
  float2 half{0.5f};
  double seen = 0.0;
  {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    place = doc_shown_at(d, layer, d.stage->now), doc_half(d, layer, &half);
    const math::double2 a = doc_seen(d, place[3].xyz),
                        b = doc_seen(d, place[3].xyz +
                                            normalize(d.camera.facing[0].xyz));
    seen = length(b - a);
    if (e.st.boundPadPx >= 0.0) {
      if (e.st.boundPadPx <= 0.0) {
        std::fill(e.sides, e.sides + 4, 0.0);
      } else {
        double stageSides[4];
        doc_fx_sides(d, place, seen, stageSides);
        // Quantize spill margin to 64px steps to avoid reallocations while animating.
        const double padWorld =
            std::ceil((e.st.boundPadPx + 8.0) / 64.0) * 64.0 /
            std::max(seen, 1.0);
        const double hx = half.x * length(place[0].xyz) + padWorld,
                     hy = half.y * length(place[1].xyz) + padWorld;
        e.sides[0] = std::min(stageSides[0], hx),
        e.sides[1] = std::min(stageSides[1], hx);
        e.sides[2] = std::min(stageSides[2], hy),
        e.sides[3] = std::min(stageSides[3], hy);
      }
    } else if (e.st.allPointwiseTight) {
      std::fill(e.sides, e.sides + 4, 0.0);
    } else {
      doc_fx_sides(d, place, seen, e.sides);
    }
  }
  thing_fx_stand(*d.stage, e, place, half, seen);
}

bool doc_fx_frame(Doc& d, int layer, const ThingFx& e, double* frame) {
  if (!e.world) return doc_frame(d, layer, d.stage->now, frame);
  std::copy(e.own, e.own + 4, frame), frame[4] = 0;
  return true;
}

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

double doc_aviutl_asked(Doc& d, int layer, const double* box,
                        const std::string& name, double usual) {
  const std::vector<int>& laid = doc_laid(d);
  const auto layerOf = [&](int t) {
    const auto at = std::find(laid.begin(), laid.end(), t);
    return at == laid.end() ? NAN : (double)(at - laid.begin() + 1);
  };
  const auto viewPpp = [&]() {
    return (double)stage_view_viewport(d.stage->view).width / std::max(1, d.stage->w);
  };
  if (name == "aviutl.layer") return std::isnan(layerOf(layer)) ? usual : layerOf(layer);
  if (name == "aviutl.layer_max") return (double)std::max<size_t>(1, laid.size());
  // Return delta relative to current frame so outer layer transform is not double-applied.
  if (name.rfind("aviutl.self.", 0) == 0) {
    const size_t atPos = name.find('@', 12);
    if (atPos == std::string::npos) return usual;
    const std::string what = name.substr(12, atPos - 12);
    const double now = d.stage->now,
                 target = doc_number(d, layer, "start", 0, 0) +
                          std::strtod(name.c_str() + atPos + 1, nullptr);
    const auto num = [&](const char* k, double t, double def) {
      return doc_number(d, layer, k, t, def);
    };
    if (what == "x" || what == "y") {
      double fNow[8], fAt[8];
      if (!doc_frame(d, layer, now, fNow) || !doc_frame(d, layer, target, fAt)) return usual;
      const int idx = what == "x" ? 0 : 1;
      return usual + (fAt[idx] - fNow[idx]) * viewPpp();
    }
    if (what == "z") return (num("z", target, 0) - num("z", now, 0)) * viewPpp();
    if (what == "rx" || what == "ry" || what == "rz") {
      const char* k = what == "rx" ? "rotate_x" : what == "ry" ? "rotate_y" : "rotate";
      return num(k, target, 0) - num(k, now, 0);
    }
    if (what == "zoom") {
      const double sNow = num("scale_x", now, 1);
      return std::abs(sNow) > 1e-6 ? 100.0 * num("scale_x", target, 1) / sNow : 100.0;
    }
    if (what == "alpha") {
      const double aNow = num("opacity", now, 1);
      return std::abs(aNow) > 1e-6 ? num("opacity", target, 1) / aNow : 1.0;
    }
    return usual;
  }
  if (name.rfind("aviutl.group", 0) == 0 && name.size() > 12 &&
      std::all_of(name.begin() + 12, name.end(), [](unsigned char c) { return std::isdigit(c); })) {
    int in = layer;
    for (int n = std::min(std::atoi(name.c_str() + 12), 64); in && n >= 0; --n)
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
  const unsigned long long parsed = std::strtoull(digits.c_str(), &endp, 10);
  if (errno == ERANGE || endp != digits.c_str() + digits.size() || parsed < 1 ||
      parsed > laid.size())
    return NAN;
  const int other = laid[(size_t)parsed - 1];
  std::string what, atSpec;
  if (p < name.size() && name[p] == '.') {
    const size_t wStart = ++p;
    while (p < name.size() && (std::isalnum((unsigned char)name[p]) || name[p] == '_')) ++p;
    if (p == wStart) return NAN;
    what = name.substr(wStart, p - wStart);
  }
  if (p < name.size() && name[p] == '@') {
    if (p + 1 >= name.size()) return NAN;
    atSpec = name.substr(p + 1), p = name.size();
  }
  if (p != name.size()) return NAN;
  if (what.empty()) return 1;
  const double start = doc_number(d, other, "start", 0, 0),
               now = !atSpec.empty() ? start + std::atof(atSpec.c_str()) : d.stage->now;
  if (what == "time") return now - start;
  double frame[8];
  if (!doc_frame(d, other, now, frame)) return NAN;
  if (what == "x") return (frame[0] - (box[0] + box[2]) / 2) * viewPpp();
  if (what == "y") return (frame[1] - (box[1] + box[3]) / 2) * viewPpp();
  if (what == "z" || what == "rx" || what == "ry" || what == "cx" || what == "cy" || what == "cz")
    return 0;
  if (what == "rz") return frame[4];
  if (what == "alpha") return doc_number(d, other, "opacity", now, 1);
  return what == "zoom" ? 100 : NAN;
}

void doc_reading(Stage& s, DocShownLayer& t, float way, float behind,
                 Texture* picture) {
  const Camera* eye = stage_view_get_camera(s.view);
  const mat4f seen = mat4f(stage_cam_proj(eye) * stage_cam_view(eye));
  doc_entities(s, t, [&](utils::Entity ent) {
    stage_entity_for_each_material(s, ent, [&](MaterialInstance* look) {
      if (stage_mi_has_param(look, "blendWay")) {
        stage_param_float(look, "blendWay", way);
        stage_param_float(look, "behind", behind);
        stage_param_mat4(look, "behindEye", seen);
        doc_bind_texture(look, "backdrop", picture);
      }
    });
  });
}

void doc_sheet_reads(Doc& d, int layer, float way, Texture* picture) {
  const auto own = d.effects.layerFx.find(layer);
  if (own == d.effects.layerFx.end() ||
      !stage_mi_has_param(own->second.look, "blendWay"))
    return;
  stage_param_float(own->second.look, "blendWay", way);
  doc_bind_texture(own->second.look, "backdrop", picture);
}

}  // namespace motolii
