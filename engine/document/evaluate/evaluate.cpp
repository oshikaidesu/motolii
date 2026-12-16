#include "document/evaluate/evaluate.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include <math/mat4.h>
#include <math/vec3.h>
#include <sqlite3.h>

#include "community/worker/worker_fx.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/evaluate/bodies.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/passes/evaluate_camera.h"
#include "document/evaluate/passes/evaluate_clipping.h"
#include "document/evaluate/passes/evaluate_dawn.h"
#include "document/evaluate/passes/evaluate_layers.h"
#include "document/evaluate/passes/evaluate_lights.h"
#include "document/evaluate/passes/evaluate_scenes.h"
#include "document/evaluate/passes/evaluate_shape.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/match/match_layers.h"
#include "document/scripts/script_reads.h"
#include "document/scripts/scripts.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"

namespace motolii {

namespace {

using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

// Rebuilds via doc_match when a layer's content cannot update in place; guards recursion.
bool rebuilt_changed_layer(Doc& d, double now) {
  static thread_local bool in_rebuild = false;
  if (in_rebuild) return false;
  Stage& s = *d.stage;
  if (now != s.now) return false;
  struct Guard {
    bool& flag;
    explicit Guard(bool& f) : flag(f) { flag = true; }
    ~Guard() { flag = false; }
  };
  auto match_once = [&]() { Guard g(in_rebuild); doc_match(d); return true; };
  for (auto& [layer, t] : d.on_stage.shown) {
    if (t.wordsMove) {
      if (const std::string w = doc_text_shown(d, layer, now);
          w != t.words || (t.drawn && t.drawn->outgrown)) {
        if (t.drawn && words_at(s, t.drawn, w)) t.words = w;
        else return match_once();
      }
    } else if (t.drawn && t.drawn->outgrown) {
      return match_once();
    }
  }
  for (auto& [layer, t] : d.on_stage.shown)
    if (t.stylesMove && doc_text_styles_shown(d, layer, now) != t.styles)
      return match_once();
  for (auto& [layer, t] : d.on_stage.shown)
    if (doc_deps_stale(d, layer, t, now)) return match_once();
  for (auto& [layer, t] : d.on_stage.shown)
    if (t.celMove && doc_cel(d, layer, now) != t.cel) return match_once();
  return false;
}

bool solo_of(Doc& d, int layer) {
  for (int up = layer, n = 0; up > 0 && n < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++n)
    if (doc_number(d, up, "solo", 0, 0) > 0.5 &&
        (up == layer || doc_word(d, up, "shape") == "null"))
      return true;
  return false;
}

bool in_isolated(Doc& d, int layer) {
  const int iso = d.isolated_group;
  if (iso <= 0 || d.video_export.writing) return true;
  for (int up = layer, n = 0; up > 0 && n < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++n)
    if (up == iso) return true;
  return false;
}

void evaluate_layer_states(Evaluation& evaluation) {
  Doc& d = evaluation.d;
  const double now = evaluation.now;
  if (d.isolated_group > 0 && doc_word(d, d.isolated_group, "kind").empty())
    d.isolated_group = 0;
  evaluation.lie = doc_laid(d);
  bool soloVisual = false, soloLight = false;
  for (int layer : evaluation.lie) {
    if (doc_number(d, layer, "solo", 0, 0) <= 0.5) continue;
    const auto f = d.on_stage.shown.find(layer);
    const bool isLight = f != d.on_stage.shown.end() && !f->second.light.isNull();
    (isLight ? soloLight : soloVisual) = true;
  }
  for (int layer : evaluation.lie) {
    const auto found = d.on_stage.shown.find(layer);
    if (found == d.on_stage.shown.end() || found->second.camera ||
        found->second.environment)
      continue;
    const bool isLight = !found->second.light.isNull();
    const double since =
        doc_element_now(d, layer, now) - doc_number(d, layer, "start", 0, 0);
    // Scale Z == 0 shuts the extruded box back to a flat sheet (deep.glsl).
    const bool open = found->second.drawn && found->second.drawn->boxed.z > 0.f &&
                      doc_extruded(d, layer, now);
    const bool allow =
        isLight ? (!soloLight || solo_of(d, layer))
                : ((!soloVisual || solo_of(d, layer)) && in_isolated(d, layer));
    evaluation.lies.push_back(
        {layer, &found->second, doc_layer_active_at(d, layer, now) && allow,
         !doc_holds_fx(d, layer) && found->second.space != 2, since, open});
  }
}

bool stack_needs_scene(const ScreenStack& st) {
  if (st.rack.empty()) return false;
  const int gen = files_changed().load(std::memory_order_acquire);
  thread_local std::unordered_map<std::string, std::pair<int, bool>> cache;
  if (cache.size() > 256) cache.clear();
  for (const auto& p : st.rack) {
    if (!p || p->caps().gpuShader) continue;
    const std::string path = fx_entry_path(p->key());
    if (path.empty()) continue;
    if (const auto it = cache.find(path);
        it != cache.end() && it->second.first == gen) {
      if (it->second.second) return true;
      continue;
    }
    const bool needs = worker_fx_is(path) && worker_fx_describe(path).needs_scene;
    cache[path] = {gen, needs};
    if (needs) return true;
  }
  return false;
}

bool any_worker_needs_scene(const Doc& d) {
  if (stack_needs_scene(d.effects.screen)) return true;
  for (const auto& [_, fx] : d.effects.layerFx)
    if (stack_needs_scene(fx.st)) return true;
  return false;
}

void populate_scene_bodies(Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  s.sceneBodies.clear();
  if (!any_worker_needs_scene(d)) return;
  for (const EvaluatedLayer& item : evaluation.lies) {
    if (!item.on) continue;
    const int layer = item.layer;
    const std::string kind = doc_word(d, layer, "kind");
    if (kind == "light" || kind == "environment" || kind == "camera") continue;
    const std::string name = doc_word(d, layer, "name"),
                      shape = doc_word(d, layer, "shape"),
                      fill = doc_word(d, layer, "fill");
    float baseCol[3] = {1.f, 1.f, 1.f};
    if (fill.size() == 6) {
      const long hex = std::strtol(fill.c_str(), nullptr, 16);
      baseCol[0] = (float)((hex >> 16) & 255) / 255.f;
      baseCol[1] = (float)((hex >> 8) & 255) / 255.f;
      baseCol[2] = (float)(hex & 255) / 255.f;
    }
    filament::math::float2 half{0.5f, 0.5f};
    doc_half(d, layer, &half);
    const int n = std::min(doc_members(d, layer), 128);
    const std::vector<ScriptCopy> copies = doc_copies_laid(d, layer, n, now);
    const double baseOpacity = doc_number(d, layer, "opacity", now, 1.0);
    for (int i = 0; i < n; ++i) {
      const ScriptCopy c =
          (size_t)i < copies.size() ? copies[(size_t)i] : ScriptCopy{};
      const filament::math::mat4 m = doc_place(d, layer, now, 1, i, true);
      Stage::SceneBody sb;
      sb.layerId = layer; sb.copy = i;
      sb.name = name; sb.kind = kind; sb.shape = shape;
      sb.x = (float)m[3].x; sb.y = (float)m[3].y; sb.z = (float)m[3].z;
      const float sx = (float)length(m[0].xyz), sy = (float)length(m[1].xyz),
                  sz = (float)length(m[2].xyz);
      sb.hx = std::max(1e-3f, half.x * sx);
      sb.hy = std::max(1e-3f, half.y * sy);
      sb.hz = std::max(1e-3f, std::min(sb.hx, sb.hy) * std::max(0.1f, sz));
      sb.rz = (float)((doc_literal(d, layer, "rotate", now, 0) + c.rotate) * kDegToRad);
      sb.rx = (float)((doc_literal(d, layer, "rotate_x", now, 0) + c.rotate_x) * kDegToRad);
      sb.ry = (float)((doc_literal(d, layer, "rotate_y", now, 0) + c.rotate_y) * kDegToRad);
      sb.opacity = (float)std::clamp(baseOpacity * c.opacity, 0.0, 1.0);
      sb.mass = (float)c.mass;
      if (c.colour >= 0) {
        const uint32_t col = (uint32_t)std::llround(c.colour);
        sb.color[0] = (float)((col >> 16) & 255) / 255.f;
        sb.color[1] = (float)((col >> 8) & 255) / 255.f;
        sb.color[2] = (float)(col & 255) / 255.f;
      } else {
        std::memcpy(sb.color, baseCol, sizeof(baseCol));
      }
      if (const DocBodyTelemetry tb = doc_body_telemetry(d, layer, i, now); tb.valid) {
        sb.x = (float)tb.x; sb.y = (float)tb.y; sb.z = (float)tb.z;
        sb.rz = (float)(tb.rotate * kDegToRad);
        sb.rx = (float)(tb.rotate_x * kDegToRad);
        sb.ry = (float)(tb.rotate_y * kDegToRad);
        sb.vx = (float)tb.vx; sb.vy = (float)tb.vy; sb.vz = (float)tb.vz;
        sb.impact = (float)tb.impact;
      }
      s.sceneBodies.push_back(std::move(sb));
    }
  }
}

DocEvalBodyTelemetry eval_host_body_telemetry(Doc& d, int layer, int copy,
                                              double said) {
  const DocBodyTelemetry tb = doc_body_telemetry(d, layer, copy, said);
  return {tb.valid, tb.x, tb.y, tb.z, tb.rotate, tb.rotate_x, tb.rotate_y,
          tb.vx, tb.vy, tb.vz, tb.omega, tb.impact, tb.contact_x, tb.contact_y};
}

DocEvalViewCamera eval_host_view_camera(Doc& d, int camera, double now) {
  const DocViewCamera v = doc_view_camera_of(d, camera, now);
  return {v.look, v.eye, v.up, v.far, v.fov};
}

bool eval_host_vism_pack_info(const std::string& file, std::string* name,
                              std::string* about) {
  const auto pack = doc_vism_pack(file);
  if (!pack || pack->steps.empty()) return false;
  if (name) *name = pack->name;
  if (about) *about = pack->about;
  return true;
}

}  // namespace

void doc_register_eval_host() {
  static std::once_flag once;
  std::call_once(once, [] {
    if (doc_eval_host().place) return;
    DocEvalHost host;
    host.place = &doc_place; host.stage_pixel = &doc_stage_pixel;
    host.literal = &doc_literal; host.literal_word = &doc_literal_word;
    host.letter_middle = &doc_letter_middle;
    host.line_middle = +[](Doc &d, int l, int c) { return doc_line_middle(d, l, c); };
    host.relate_names = doc_relate_names;
    host.relate_name_count = std::size(doc_relate_names);
    host.half = &doc_half; host.layers = &doc_layers;
    host.frame = &doc_frame; host.seen = &doc_seen; host.visible = &doc_visible;
    host.body_telemetry = &eval_host_body_telemetry;
    host.view_camera = &eval_host_view_camera;
    host.path_deform = &doc_path_deform;
    host.fx_list = &doc_fx_list; host.fx_entries = &doc_fx_entries;
    host.fx_expand = &doc_fx_expand; host.fx_values_id = &doc_fx_values_id;
    host.vism_pack_is = &vism_pack_is; host.vism_pack_info = &eval_host_vism_pack_info;
    doc_set_eval_host(host);
  });
}

namespace {
const bool kEvalHostAutoRegistered = (doc_register_eval_host(), true);
}  // namespace

void doc_evaluate(Doc& d, double now) {
  doc_register_eval_host();
  Stage& s = *d.stage;
  s.duration = doc_seconds(d);
  // Constant while scrubbing; bumped on SQLite, script, or live drag mutations.
  {
    static uint64_t liveDragNonce = 0;
    const uint64_t sqlChanges = d.file ? (uint64_t)sqlite3_total_changes(d.file) : 0ull;
    const uint64_t scriptsGen = (uint64_t)doc_scripts_made(d);
    const uint64_t dragTag = d.held.active() ? ++liveDragNonce : 0ull;
    const uint64_t rev = (sqlChanges * kFnv1aPrime) ^ (scriptsGen * kFnv1aOffset) ^
                         (dragTag * 2654435761ull);
    s.docFeedbackRev = rev ? rev : 1ull;
  }
  d.place_cache.halves.clear(), d.place_cache.talls.clear();
  d.place_cache.placing.clear(), d.place_cache.evaluating = true;
  struct Told {
    Doc& d;
    ~Told() { d.place_cache.evaluating = false, d.place_cache.placing.clear(); }
  } told{d};
  if (rebuilt_changed_layer(d, now)) return;
  Evaluation evaluation{d, s, now};
  evaluate_layer_states(evaluation);
  doc_core_sync(d, now, d.held.layer > 0 ? d.held.layer : 0);
  evaluate_camera(evaluation);
  doc_look(d);
  d.on_stage.round = doc_seconds(d);
  evaluate_runs(evaluation);
  evaluate_scenes(evaluation);
  evaluate_effects_released(evaluation);
  // Build per-layer FX racks before checking NEEDS_SCENE workers.
  doc_layers_fx(d);
  populate_scene_bodies(evaluation);
  evaluate_depth_of_field(evaluation);
  evaluate_layers(evaluation);
  for (const auto& [layer, t] : d.on_stage.shown) {
    if (t.drawn && t.drawn->outgrown) {
      if (rebuilt_changed_layer(d, now)) return;
      break;
    }
  }
  evaluate_shadow_type(evaluation);
  evaluate_lights(evaluation);
  evaluate_clipping(evaluation);
  evaluate_composition_layers(evaluation);
  prepare_dawn_compose(evaluation);
  evaluate_layers_read(evaluation, /*includeBlendReads=*/!s.dawnCompose);
}

void doc_attach_stage(Doc& d, Stage& s) {
  d.stage = &s;
  Doc* dp = &d;
  s.playing[dp] = [dp](double now) { doc_evaluate(*dp, now); };
  // Causal roll-up for NEEDS_FEEDBACK effects so seeks match sequential playback.
  s.causalRollup = [dp]() {
    if (!dp || !dp->stage || dp->stage->rollingUp) return;
    Stage& st = *dp->stage;
    const double fps = screen_rate(st);
    if (fps <= 0.0) return;
    const int target_frame = (int)std::llround(std::max(0.0, st.now) * fps);
    if (target_frame <= 0) return;

    int min_start = target_frame;
    bool need_rollup = false;
    bool need_stage_viz = false;

    auto inspect_stack = [&](const ScreenStack& stack, int layer_start,
                             bool is_stage) {
      for (const auto& plugin : stack.rack) {
        if (!plugin) continue;
        const FxCaps caps = plugin->caps();
        if (!caps.needsFeedback) continue;
        if (plugin->hasCachedFrame(st, target_frame)) continue;
        const int last_f = plugin->lastFeedbackFrame(st);
        if (last_f == target_frame - 1) continue;
        int start_f = layer_start;
        if (caps.feedbackWindow > 0)
          start_f = std::max(layer_start, target_frame - caps.feedbackWindow);
        if (last_f >= start_f && last_f < target_frame) start_f = last_f + 1;
        if (start_f < target_frame) {
          need_rollup = true;
          min_start = std::min(min_start, start_f);
          if (is_stage) need_stage_viz = true;
        }
      }
    };

    {
      std::lock_guard<std::recursive_timed_mutex> hold(dp->lock);
      for (const auto& [layer, e] : dp->effects.layerFx) {
        if (e.st.rack.empty()) continue;
        const double lstart = doc_number(*dp, layer, "start", 0, 0);
        const double ldur = doc_lasts(*dp, layer);
        if (!core::range_contains_sec(core::make_finite_range(lstart, ldur),
                                      st.now))
          continue;
        if (doc_number(*dp, layer, "visible", 0, 1) <= 0.5) continue;
        const int layer_start =
            (int)std::llround(std::max(0.0, lstart) * fps);
        inspect_stack(e.st, layer_start, false);
      }
      if (!dp->effects.screen.rack.empty()) {
        inspect_stack(dp->effects.screen, 0, true);
      }
    }

    if (!need_rollup || min_start >= target_frame) return;

    // Cap interactive preview roll-up while keeping exports and exact mode unbounded.
    int max_steps = 1800;
    if (const char* env = std::getenv("MOTOLII_FEEDBACK_MAX_ROLLUP");
        env && *env) {
      char* end = nullptr;
      const long v = std::strtol(env, &end, 10);
      if (end != env && v > 0) max_steps = (int)v;
    } else if (st.desk.w > 0 && !dp->solver.exact &&
               !dp->video_export.writing) {
      max_steps = 180;
    }
    if (target_frame - min_start > max_steps) {
      min_start = target_frame - max_steps;
    }

    stage_render_causal_rollup(st, min_start, target_frame, fps,
                               need_stage_viz);
  };
}

void doc_detach_stage(Doc& d) {
  if (d.stage) d.stage->causalRollup = nullptr;
}

}  // namespace motolii
