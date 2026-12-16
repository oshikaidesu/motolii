// Per-layer frame evaluation: media playback, path ops, sketches, and AE 3D comps.
#include "document/evaluate/passes/evaluate_layers.h"

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <sqlite3.h>
#include <thorvg.h>
#include <utils/Entity.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <map>
#include <string>
#include <vector>

#include "base/color.h"
#include "community/after_effects/lottie_slots.h"
#include "community/script_runner/script_runner.h"
#include "document/document.h"
#include "document/edit/stroke_put.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/passes/evaluate_copies.h"
#include "document/evaluate/passes/evaluate_materials.h"
#include "document/evaluate/passes/evaluate_shape.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/sketch.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/scripts.h"
#include "media/midi/midi_notes.h"
#include "media/midi/midi_roll.h"
#include "media/video/video_layer.h"
#include "motion/easing_godot.h"
#include "motion/lottie_motion.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Scene;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

void video_shown(Doc& d, int layer, DocShownLayer& t, double now, double since) {
  if (!t.video) return;
  Stage& s = *d.stage;
  double own = doc_own_time(d, layer, now, since);
  // `time_remap` stores file-absolute seconds; `video_at` expects clip-relative seconds scaled by |speed|.
  const bool hasTimeRemap =
      !doc_keys_of(d, layer, "time_remap").at.empty() ||
      (doc_has_signals(d, layer) &&
       doc_number(d, layer, "time_remap", now, -1.0) >= 0.0);
  if (hasTimeRemap) {
    // Allow live-added time_remap to address full file without reopen or 0-speed div0.
    t.video->from = 0.f;
    t.video->to = -1.f;
    t.video->speed = 1.f;
    own = std::max(0.0, own);
  }
  if (s.later)
    s.later->push_back([&s, video = t.video, own = (float)own] { video_at(s, video, own); });
  else
    video_at(s, t.video, (float)own);
}

void solid_animated(Doc& d, int layer, DocShownLayer& t, double since) {
  if (!t.solid || t.solid->moves.empty()) return;
  for (size_t nth = 0; nth < stage_solid_instance_count(t.solid); ++nth)
    solid_at(t.solid, doc_word(d, layer, "animation"),
             (since - doc_delay(d, layer, (int)nth)) *
                 doc_number(d, layer, "speed", doc_stage_now(d), 1),
             nth);
}

void lottie_slots_set(Doc& d, int layer, DocShownLayer& t, double now) {
  if (!t.drawn || !t.drawn->lottie) return;
  DocScript* sc = doc_script_of(d, doc_word(d, layer, "file"));
  if (!sc || sc->parameters.empty()) return;
  std::vector<double> v;
  std::vector<std::string> texts;
  v.reserve(sc->parameters.size());
  texts.reserve(sc->parameters.size());
  for (size_t k = 0; k < sc->parameters.size(); ++k) {
    if (sc->parameters[k].kind == "text") {
      v.push_back(0.0);
      texts.push_back(doc_word_at(d, layer, sc->names[k].c_str(), now));
    } else {
      v.push_back(doc_number(d, layer, sc->names[k].c_str(), now, sc->parameters[k].usual));
      texts.emplace_back();
    }
  }
  slots_at(*d.stage, t.drawn, lottie_slots_json(sc->parameters, v, texts));
}

// Animate MIDI roll notes matching ALMaMPlayer timing (sine in/out lit/grow/dip about left-mid).
void midi_roll_lit(Doc& d, int layer, DocShownLayer& t, double since) {
  if (!t.drawn) return;
  const std::string file = doc_word(d, layer, "file");
  if (std::filesystem::path(file).extension() != ".mid") return;
  const double speed = doc_number(d, layer, "speed", doc_stage_now(d), 1);
  std::string why;
  static std::map<std::string, std::vector<MidiRollNote>> read;
  const std::string roll =
      midi_roll_file(file, speed == 1.0 ? 0.0 : midi_bpm(file.c_str()) * speed, why);
  if (!read.count(roll)) read[roll] = midi_roll_notes(roll);
  const auto ease = [](double x) {
    return godot::Sine::in_out(std::clamp(x, 0.0, 1.0), 0.0, 1.0, 1.0);
  };
  std::vector<float> lit;
  std::vector<tvg::Matrix> moves;
  for (const MidiRollNote& n : read[roll]) {
    const double hold = n.off - n.on > 0.4 ? n.off - n.on : n.off - n.on + 0.2;
    const double up = since < n.on ? 0.0
                      : since < n.on + hold ? ease((since - n.on) / 0.17)
                                            : 1.0 - ease((since - n.on - hold) / 0.27);
    const float grow =
                    (float)(1.0 + 0.03 * (since < n.on ? 0.0 : ease((since - n.on) / 0.2))),
                dip = (float)(up * (0.25 + n.velocity * 0.2 * 0.7));
    const float x0 = (float)n.x, y0 = (float)(n.y + 0.5 * n.high);
    lit.push_back((float)up);
    moves.push_back(tvg::Matrix{grow, 0.f, x0 * (1.f - grow), 0.f, grow,
                                y0 * (1.f - grow) + dip, 0.f, 0.f, 1.f});
  }
  lit_at(*d.stage, t.drawn, lit, moves, float3{0xed, 0x9e, 0x85} / 255.f);
}

void sketch_lines_set(Doc& d, int layer, DocShownLayer& t, double now) {
  if (!t.drawn || !t.drawn->sketchLines) return;
  bool moved = false;
  for (auto& [line, strong] : *t.drawn->sketchLines) {
    const double is =
        doc_number(d, layer, ("js_line_" + std::to_string(line)).c_str(), now, 1);
    moved = moved || is != strong, strong = is;
  }
  if (moved) t.drawn->shownAt = t.drawn->sketchAt = -1;
}

// Feed live document context/params to p5.js sketches and invalidate when tracked state changes.
void sketch_host_sync(Doc& d, int layer, DocShownLayer& t, double now) {
  if (!t.drawn || !t.drawn->sketchRun) return;
  const double layerFps = doc_number(d, layer, "frame_rate", 0, 0);
  const double fps =
      std::max(1.0, layerFps > 0.0 ? layerFps : doc_number(d, 0, "frame_rate", 0, 60));
  if (t.drawn->sketch && t.drawn->seconds > 0.f)
    t.drawn->frames = (float)(t.drawn->seconds * fps);
  t.drawn->sketchNow = now;
  t.drawn->sketchRun->set_host_context(
      layer, now, doc_number(d, layer, "start", 0, 0), fps, doc_comp_wide(d),
      doc_comp_high(d), doc_seconds(d), doc_stage_pixel(d, layer, now));
  std::map<std::string, double> numbers;
  std::map<std::string, std::string> words;
  if (DocScript* sc = doc_script_of(d, doc_word(d, layer, "file"), false);
      sc && !sc->parameters.empty()) {
    for (size_t i = 0; i < sc->parameters.size() && i < sc->names.size(); ++i) {
      const ScriptParameter& k = sc->parameters[i];
      if (k.name.rfind("line_", 0) == 0) continue;
      if (k.kind == "select") {
        std::string w = doc_word(d, layer, sc->names[i].c_str());
        if (w.empty() && !k.words.empty()) {
          const size_t sp = k.words.find(' ');
          w = sp == std::string::npos ? k.words : k.words.substr(0, sp);
        }
        words[k.name] = std::move(w);
      } else {
        numbers[k.name] = doc_number(d, layer, sc->names[i].c_str(), now, k.usual);
      }
    }
    if (!numbers.empty() || !words.empty()) {
      t.drawn->sketchRun->set_host_params(numbers, words);
      t.drawn->sketchLive = true;
    }
  }
  if (!t.drawn->sketchLive) return;
  uint64_t h = kFnv1aOffset;
  const auto mix = [&](uint64_t v) { fnv1a64_mix_u64(h, v); };
  const auto mix_d = [&](double v) {
    uint64_t bits = 0;
    std::memcpy(&bits, &v, sizeof(bits));
    mix(bits);
  };
  for (const auto& [_, v] : numbers) mix_d(v);
  for (const auto& [_, s] : words)
    for (unsigned char c : s) mix(c);
  mix(d.file ? (uint64_t)sqlite3_total_changes(d.file) : 0ull);
  mix((uint64_t)(int64_t)d.held.layer);
  for (const auto& p : d.held.peers) mix((uint64_t)(int64_t)p.layer);
  mix((uint64_t)std::llround(now * 1000.0));
  for (const auto& [other, _] : d.on_stage.shown) {
    if (other == layer) continue;
    mix((uint64_t)other);
    for (const char* prop :
         {"x", "y", "z", "size", "scale_x", "scale_y", "rotate", "opacity",
          "trim", "trim_begin", "round", "bloat", "zigzag", "offset", "rough"})
      mix_d(doc_number(d, other, prop, now, 0));
  }
  if (h != t.drawn->sketchLiveStamp) {
    t.drawn->sketchLiveStamp = h;
    t.drawn->shownAt = t.drawn->sketchAt = -1;
  }
}

void drawing_shown(Doc& d, int layer, DocShownLayer& t, double now, double since) {
  sketch_host_sync(d, layer, t, now);
  if (t.drawn && t.drawn->seconds > 0.f)
    canvas_at(*d.stage, t.drawn,
              std::fmod((float)doc_own_time(d, layer, now, since), t.drawn->seconds));
}

void update_drawn_shape_ops(Doc& d, Stage& s, int layer, DocShownLayer& t, double now) {
  if (!t.drawn || !t.drawn->shape) return;
  float3 trim{};
  if (!t.drawn->cut && !t.drawn->vector) {
    const PathDeform deform = doc_path_deform(d, layer, now, &trim);
    trim_at(s, t.drawn, trim.x, trim.y, trim.z);
    bend_at(s, t.drawn, deform.round, deform.bloat, deform.zigzag,
            deform.ridges, deform.smooth, deform.offset, deform.steps);
  } else {
    (void)doc_path_op_steps(d, layer, now, trim);
    trim_at(s, t.drawn, trim.x, trim.y, trim.z);
  }
  // Live-update primary & extra stroke widths without rebuilding the canvas.
  if (t.drawn->strokeScale <= 0.f || t.units <= 0.0 || t.drawn->fx.overHigh <= 0.f)
    return;
  const float primaryW =
      (float)(std::max(0.0, doc_number(d, layer, "stroke_width", now, 0)) /
              (t.units * t.drawn->fx.overHigh));
  std::vector<float> rimW;
  if (!t.drawn->fx.rims.empty()) {
    for (const std::string& entry : doc_stroke_list(d, layer)) {
      const std::string id = fx_entry_id(entry);
      if (id.empty()) continue;
      const std::string word = doc_word(d, layer, (id + ":stroke").c_str());
      // Match look_material's valid-color filter so rim indices align 1:1.
      const size_t sp = word.find_first_of(" \t\r\n");
      std::string first = sp == std::string::npos ? word : word.substr(0, sp);
      if (const size_t at = first.find('@'); at != std::string::npos) first.resize(at);
      if (!is_hex_color(first)) continue;
      rimW.push_back((float)(std::max(
          0.0, doc_number(d, layer, (id + ":stroke_width").c_str(), now, 0)) / t.units));
    }
  }
  stroke_at(s, t.drawn, primaryW, rimW);
}

void layer_evaluated(const Evaluation& evaluation, size_t i) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  const EvaluatedLayer& lie = evaluation.lies[i];
  const int layer = lie.layer;
  DocShownLayer& t = *lie.shown;
  const bool in = lie.on;
  const Mesh* m = t.video ? t.video->sheet : t.drawn ? t.drawn->sheet : t.shape;
  if (t.sketch && in) doc_sketch_mesh(d, layer, t, now);
  if (in != t.in) {
    Scene* sc = t.scene ? t.scene : s.scene;
    doc_entities(s, t, [&](utils::Entity e) {
      if (in) stage_scene_add(sc, e);
      else stage_scene_remove(sc, e);
    });
    t.in = in;
  }
  if (!in) return;
  DocBuildTrackScope used_track(d.build_track, layer, nullptr, &t.used);
  t.eval_used = true;
  const double layerNow = doc_layer_time(d, layer, now);
  const double layerSince = std::max(0.0, lie.since + (layerNow - now));
  video_shown(d, layer, t, layerNow, layerSince);
  solid_animated(d, layer, t, layerSince);
  lottie_slots_set(d, layer, t, layerNow);
  midi_roll_lit(d, layer, t, layerSince);
  evaluate_box(d, t, lie.open, lie.solid);
  evaluate_bevel(d, layer, t, now);
  evaluate_lit_surface(d, layer, t, now);
  evaluate_sheet_material(d, layer, t, now);
  evaluate_part_colours(d, layer, t, now);
  sketch_lines_set(d, layer, t, layerNow);
  drawing_shown(d, layer, t, layerNow, layerSince);
  evaluate_cut_shape(d, layer, t, now);
  update_drawn_shape_ops(d, s, layer, t, now);
  const CopyPlaces places = evaluate_copy_places(d, layer, now);
  evaluate_splat(d, layer, t, now);
  // GPU vertex-deformer stack for 3D meshes and extruded 3D vector shapes.
  Mesh* deformMesh =
      (t.shape && t.shape->objects) ? t.shape
      : (t.drawn && t.drawn->cut && t.drawn->boxed.z > 0.f && t.drawn->open &&
         t.drawn->sheet && t.drawn->sheet->objects)
          ? t.drawn->sheet
          : nullptr;
  if (deformMesh) {
    const auto fxIt = d.effects.layerFx.find(layer);
    if (fxIt == d.effects.layerFx.end() || fxIt->second.solidFile.empty()) {
      const std::vector<PointsStep> psteps = doc_points_steps(d, layer);
      if (!psteps.empty())
        mesh_points_deform(s, deformMesh, psteps, t.pointsFx);
      else if (t.pointsFx)
        mesh_points_restore(s, deformMesh, t.pointsFx);
    }
  }
  evaluate_copies_placed(d, layer, t, m, now, lie.solid, places);
  evaluate_scripted_copy_colours(d, layer, t, m);
  const LayerOpacity layer_opacity = evaluate_opacity(d, layer, t, now);
  evaluate_copy_looks(d, layer, t, m, now, layer_opacity);
  evaluate_glow(d, layer, t, now);
}

}  // namespace

void evaluate_layers(const Evaluation& evaluation) {
  // Run non-sketch layers first so script sketches see current-frame deformations.
  for (const bool wantSketch : {false, true})
    for (size_t i = 0; i < evaluation.lies.size(); ++i) {
      const DocShownLayer* sh = evaluation.lies[i].shown;
      const bool isSketch = sh && sh->drawn && sh->drawn->sketchRun;
      if (isSketch == wantSketch) layer_evaluated(evaluation, i);
    }
}

// Place 3D sub-layers of an AE composition over its sheet (top-left origin, px = 1/h).
void evaluate_composition_layers(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  for (auto& [layer, t] : d.on_stage.shown) {
    if (t.deep.empty() || !t.drawn || !t.motion) continue;
    const double since = now - doc_number(d, layer, "start", 0, 0);
    const float sec = t.drawn->seconds > 0.f
                          ? std::fmod((float)std::max(since, 0.0), t.drawn->seconds)
                          : 0.f;
    const float frame =
        t.drawn->fromFrame +
        std::min(sec / std::max(t.drawn->seconds, 1e-6f) * t.drawn->frames,
                 std::max(t.drawn->frames - 1.f, 0.f));
    motion_at(*t.motion, frame);
    mat4f sheetAt;
    bool found = false;
    for (const Stage::Renderable& made : s.renderables)
      if (made.of == t.drawn->sheet && !made.matte && made.nth == 0) {
        sheetAt = doc_entity_world_transform(s, made.thing);
        found = true;
        break;
      }
    const float px = 1.f / t.motion->h;
    const float3 corner{-0.5f * t.motion->w * px, 0.5f, 0.f},
        right{px, 0.f, 0.f}, down{0.f, -px, 0.f};
    for (const auto& deep : t.deep) {
      layer_at(s, deep.sheet, frame);
      tvg::Matrix flat;
      float seen = 0.f;
      const bool there =
          t.in && found && motion_flat(*t.motion, deep.id, &flat, &seen) && seen > 0.f;
      const mat4f at = motion_built(*t.motion, deep.id);
      move(s, deep.sheet->sheet, [&](int, const mat4f&) {
        return there ? sheetAt * motion_in_scene(at, corner, right, down) *
                           mat4f::translation(float3{
                               (deep.box.x + 0.5f * deep.box.z) * px,
                               (deep.box.y + 0.5f * deep.box.w) * px, 0.f}) *
                           mat4f::scaling(float3{1, -1, 1})
                     : mat4f::scaling(0.f);
      });
    }
  }
}

}  // namespace motolii
