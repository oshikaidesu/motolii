#include "document/evaluate/evaluate.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <mutex>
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
#include "document/evaluate/evaluate_camera.h"
#include "document/evaluate/evaluate_clipping.h"
#include "document/evaluate/evaluate_layers.h"
#include "document/evaluate/evaluate_lights.h"
#include "document/evaluate/evaluate_scenes.h"
#include "document/evaluate/evaluate_shape.h"
#include "document/evaluate/fx_list.h"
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
#include "stage/render/render_stage.h"

namespace motolii {

namespace {

// Rebuilds, with doc_match, one layer whose content changed in a way that
// cannot be shown in place. Returns true when it did: the stage is then already
// rebuilt and the evaluation stops.
bool rebuilt_changed_layer(Doc& d, double now) {
  // Guard against doc_match -> doc_evaluate -> doc_match infinite recursion if
  // a build-time dependency ever evaluates inconsistently.
  static thread_local bool in_rebuild = false;
  if (in_rebuild) return false;
  struct Guard {
    bool& flag;
    explicit Guard(bool& f) : flag(f) { flag = true; }
    ~Guard() { flag = false; }
  };
  auto match_once = [&]() {
    Guard g(in_rebuild);
    doc_match(d);
    return true;
  };
  Stage& s = *d.stage;
  // A text layer whose words change with time, such as the Timecode and Count
  // Up text effects of AbsentMotion, is updated in place with words_at. If the
  // new words no longer fit the canvas, or the update fails, only that layer is
  // rebuilt with doc_match and evaluation stops.
  if (now == s.now)
    for (auto& [layer, t] : d.on_stage.shown)
      if (t.wordsMove)
        if (const std::string w = doc_text_shown(d, layer, now);
            w != t.words || (t.drawn && t.drawn->outgrown)) {
          if (t.drawn && words_at(s, t.drawn, w))
            t.words = w;
          else
            return match_once();
        }
  // A text layer whose expression-driven text_styles changed is rebuilt.
  if (now == s.now)
    for (auto& [layer, t] : d.on_stage.shown)
      if (t.stylesMove && doc_text_styles_shown(d, layer, now) != t.styles)
        return match_once();
  // A text layer whose keyframed typesetting numbers changed is rebuilt.
  if (now == s.now)
    for (auto& [layer, t] : d.on_stage.shown)
      if (t.textMove && doc_text_metrics_sig(d, layer, now) != t.textSig)
        return match_once();
  // Any build-time dependency (numeric or discrete/word) whose evaluated value
  // changed at `now` (via keyframes or `signals`) triggers doc_match generically.
  if (now == s.now)
    for (auto& [layer, t] : d.on_stage.shown)
      if (doc_deps_stale(d, layer, t, now)) return match_once();
  // A cel layer whose keyframes now select a different drawing is rebuilt on
  // its own with doc_match.
  if (now == s.now)
    for (auto& [layer, t] : d.on_stage.shown)
      if (t.celMove && doc_cel(d, layer, now) != t.cel)
        return match_once();
  return false;
}

// Returns true if the layer is solo, or if a Null above it in the parent
// chain is solo. A Null's solo applies to the layers under it. The walk stops
// after 64 levels to guard against parent cycles.
bool solo_of(Doc& d, int layer) {
  for (int up = layer, n = 0; up > 0 && n < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++n)
    if (doc_number(d, up, "solo", 0, 0) > 0.5 &&
        (up == layer || doc_word(d, up, "shape") == "null"))
      return true;
  return false;
}

// Returns true if `layer` belongs to the currently isolated group subtree (or
// if group isolation is inactive / video export is running).
bool in_isolated(Doc& d, int layer) {
  const int iso = d.isolated_group;
  if (iso <= 0 || d.video_export.writing) return true;
  for (int up = layer, n = 0; up > 0 && n < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++n)
    if (up == iso) return true;
  return false;
}

// Fills `lie` and `lies` of the evaluation: the layers in stacking order, and
// the state at this time of each layer that is on the stage and is not a
// camera.
void evaluate_layer_states(Evaluation& evaluation) {
  Doc& d = evaluation.d;
  const double now = evaluation.now;
  if (d.isolated_group > 0 && doc_word(d, d.isolated_group, "kind").empty())
    d.isolated_group = 0;
  evaluation.lie = doc_laid(d);
  const std::vector<int>& lie = evaluation.lie;
  std::vector<EvaluatedLayer>& lies = evaluation.lies;
  // While any visual layer is solo, only solo visual layers are shown. Scene
  // lights stay on unless a light layer itself is explicitly soloed.
  bool soloVisual = false;
  bool soloLight = false;
  for (int layer : lie) {
    if (doc_number(d, layer, "solo", 0, 0) <= 0.5) continue;
    const auto f = d.on_stage.shown.find(layer);
    const bool isLight = f != d.on_stage.shown.end() && !f->second.light.isNull();
    if (isLight)
      soloLight = true;
    else
      soloVisual = true;
  }
  for (int layer : lie) {
    const auto found = d.on_stage.shown.find(layer);
    if (found == d.on_stage.shown.end() || found->second.camera ||
        found->second.environment)
      continue;
    const bool isLight = !found->second.light.isNull();
    const double since = doc_element_now(d, layer, now) -
                         doc_number(d, layer, "start", 0, 0);
    // The box is open when the layer has depth and its Scale Z is not 0. At
    // Scale Z 0 the box is shut and the layer is one flat sheet; see
    // engine/materials/deep.glsl.
    const bool open = found->second.drawn &&
                      found->second.drawn->boxed.z > 0.f &&
                      doc_literal(d, layer, "scale_z", now, 1) != 0.0;
    const bool allowBySoloAndFocus =
        isLight ? (!soloLight || solo_of(d, layer))
                : ((!soloVisual || solo_of(d, layer)) && in_isolated(d, layer));
    // A layer is on when it is within its time range, visible, and not excluded
    // by solo. A layer that is not a 2D layer, or whose box is open, or is
    // itself a solid, takes part in depth sorting with the solid layers. A
    // solid keeps its depth in every space; the space only decides where it is
    // placed.
    EvaluatedLayer one{layer,
                       &found->second,
                       doc_layer_active_at(d, layer, now) && allowBySoloAndFocus,
                       !doc_holds_fx(d, layer) && found->second.space != 2,
                       since,
                       open};
    lies.push_back(one);
  }
}

// Returns true when any active worker in `st.rack` declares NEEDS_SCENE.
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
    const bool needs =
        worker_fx_is(path) && worker_fx_describe(path).needs_scene;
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

// Publishes a compact snapshot of every active layer/copy (including post-Jolt
// poses, velocities, and collision impacts) to `Stage::sceneBodies` so any
// worker declaring NEEDS_SCENE can read live stage + physics state directly.
void populate_scene_bodies(Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  s.sceneBodies.clear();
  if (!any_worker_needs_scene(d)) return;
  constexpr double kDegToRad = 3.14159265358979323846 / 180.0;
  for (const EvaluatedLayer& item : evaluation.lies) {
    if (!item.on) continue;
    const int layer = item.layer;
    const std::string kind = doc_word(d, layer, "kind");
    if (kind == "light" || kind == "environment" || kind == "camera")
      continue;
    const std::string name = doc_word(d, layer, "name");
    const std::string shape = doc_word(d, layer, "shape");
    const std::string fill = doc_word(d, layer, "fill");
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
      sb.layerId = layer;
      sb.copy = i;
      sb.name = name;
      sb.kind = kind;
      sb.shape = shape;
      sb.x = (float)m[3].x;
      sb.y = (float)m[3].y;
      sb.z = (float)m[3].z;
      const float sx = (float)length(m[0].xyz);
      const float sy = (float)length(m[1].xyz);
      const float sz = (float)length(m[2].xyz);
      sb.hx = std::max(1e-3f, half.x * sx);
      sb.hy = std::max(1e-3f, half.y * sy);
      sb.hz = std::max(1e-3f, std::min(sb.hx, sb.hy) * std::max(0.1f, sz));
      sb.rz = (float)((doc_literal(d, layer, "rotate", now, 0) + c.rotate) *
                      kDegToRad);
      sb.rx = (float)((doc_literal(d, layer, "rotate_x", now, 0) + c.rotate_x) *
                      kDegToRad);
      sb.ry = (float)((doc_literal(d, layer, "rotate_y", now, 0) + c.rotate_y) *
                      kDegToRad);
      sb.opacity = (float)std::clamp(baseOpacity * c.opacity, 0.0, 1.0);
      sb.mass = (float)c.mass;
      if (c.colour >= 0) {
        const uint32_t col = (uint32_t)std::llround(c.colour);
        sb.color[0] = (float)((col >> 16) & 255) / 255.f;
        sb.color[1] = (float)((col >> 8) & 255) / 255.f;
        sb.color[2] = (float)(col & 255) / 255.f;
      } else {
        sb.color[0] = baseCol[0];
        sb.color[1] = baseCol[1];
        sb.color[2] = baseCol[2];
      }
      const DocBodyTelemetry tb = doc_body_telemetry(d, layer, i, now);
      if (tb.valid) {
        sb.x = (float)tb.x;
        sb.y = (float)tb.y;
        sb.z = (float)tb.z;
        sb.rz = (float)(tb.rotate * kDegToRad);
        sb.rx = (float)(tb.rotate_x * kDegToRad);
        sb.ry = (float)(tb.rotate_y * kDegToRad);
        sb.vx = (float)tb.vx;
        sb.vy = (float)tb.vy;
        sb.vz = (float)tb.vz;
        sb.impact = (float)tb.impact;
      }
      s.sceneBodies.push_back(std::move(sb));
    }
  }
}

DocEvalBodyTelemetry eval_host_body_telemetry(Doc& d, int layer, int copy,
                                              double said) {
  const DocBodyTelemetry tb = doc_body_telemetry(d, layer, copy, said);
  return {tb.valid,     tb.x,         tb.y,         tb.z,
          tb.rotate,    tb.rotate_x,  tb.rotate_y,  tb.vx,
          tb.vy,        tb.vz,        tb.omega,     tb.impact,
          tb.contact_x, tb.contact_y};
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
    host.place = &doc_place;
    host.stage_pixel = &doc_stage_pixel;
    host.literal = &doc_literal;
    host.literal_word = &doc_literal_word;
    host.letter_middle = &doc_letter_middle;
    host.line_middle = &doc_line_middle;
    host.relate_names = doc_relate_names;
    host.relate_name_count = std::size(doc_relate_names);
    host.half = &doc_half;
    host.layers = &doc_layers;
    host.frame = &doc_frame;
    host.seen = &doc_seen;
    host.visible = &doc_visible;
    host.body_telemetry = &eval_host_body_telemetry;
    host.view_camera = &eval_host_view_camera;
    host.path_deform = &doc_path_deform;
    host.fx_list = &doc_fx_list;
    host.fx_entries = &doc_fx_entries;
    host.fx_expand = &doc_fx_expand;
    host.fx_values_id = &doc_fx_values_id;
    host.vism_pack_is = &vism_pack_is;
    host.vism_pack_info = &eval_host_vism_pack_info;
    doc_set_eval_host(host);
  });
}

namespace {
const bool kEvalHostAutoRegistered = (doc_register_eval_host(), true);
}  // namespace

void doc_evaluate(Doc& d, double now) {
  doc_register_eval_host();
  Stage& s = *d.stage;
  // Differential document revision for temporal GPU feedback caches:
  // constant while scrubbing the playhead, bumped whenever SQLite keyframes,
  // external scripts, or interactive drags mutate the document.
  {
    static uint64_t liveDragNonce = 0;
    const uint64_t sqlChanges =
        d.file ? (uint64_t)sqlite3_total_changes(d.file) : 0ull;
    const uint64_t scriptsGen = (uint64_t)doc_scripts_made(d);
    const uint64_t dragTag = d.held.active() ? ++liveDragNonce : 0ull;
    const uint64_t rev =
        (sqlChanges * kFnv1aPrime) ^ (scriptsGen * kFnv1aOffset) ^
        (dragTag * 2654435761ull);
    s.docFeedbackRev = rev ? rev : 1ull;
  }
  // Cleared and rebuilt on demand. A flat layer's sheet is now as large as its
  // canvas.
  d.place_cache.halves.clear(), d.place_cache.talls.clear();
  // Nothing in the document changes during an evaluation, so what each copy of
  // a layer asks for is computed once and cached in d.place_cache.placing until
  // the evaluation ends.
  d.place_cache.placing.clear(), d.place_cache.evaluating = true;
  // Clears the evaluating state on every exit path, including the early returns
  // below.
  struct Told {
    Doc& d;
    ~Told() { d.place_cache.evaluating = false, d.place_cache.placing.clear(); }
  } told{d};
  if (rebuilt_changed_layer(d, now)) return;
  Evaluation evaluation{d, s, now};
  evaluate_layer_states(evaluation);
  // Synchronize CoreDocument & Reactive DAG before FX/layer evaluation so
  // topological producer->consumer order and differential versions are current.
  doc_core_sync(d, now, d.held.layer > 0 ? d.held.layer : 0);
  evaluate_camera(evaluation);
  doc_look(d);
  d.on_stage.round = doc_seconds(d);
  evaluate_runs(evaluation);
  evaluate_scenes(evaluation);
  evaluate_effects_released(evaluation);
  // Draw each layer that has effects of its own into its view first; see
  // moment_fx.h. Build racks before checking NEEDS_SCENE workers.
  doc_layers_fx(d);
  populate_scene_bodies(evaluation);
  evaluate_layers_read(evaluation);
  evaluate_depth_of_field(evaluation);
  evaluate_layers(evaluation);
  evaluate_shadow_type(evaluation);
  evaluate_lights(evaluation);
  evaluate_clipping(evaluation);
  evaluate_composition_layers(evaluation);
}

}  // namespace motolii
