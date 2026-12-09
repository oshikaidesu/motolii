#include "document/evaluate/evaluate_shape.h"

#include <filament/Engine.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <thorvg.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <sstream>
#include <string>
#include <tuple>
#include <utility>
#include <vector>

#include "community/absent_motion/absent_motion.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/scripts/scripts.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::MaterialInstance;
using filament::math::float3;
using filament::math::float4;

namespace {

// Returns another shape's path at this time, placed in this layer's units
// as shape_cut lays it out. With `all` true the path of every copy of the
// other layer is included.
Canvas2D::Other other_path(Doc& d, int layer, DocShownLayer& t, double now,
                           int with, bool all) {
  Canvas2D::Other o;
  const auto found = d.on_stage.shown.find(with);
  if (with == layer || found == d.on_stage.shown.end()) return o;
  const Canvas2D* a = t.drawn;
  const Canvas2D* b = found->second.drawn;
  if (!a || a->plainHigh <= 0.f || a->sheetHigh <= 0.f) return o;
  const float aW = a->cut ? a->cutW : a->canvasWide;
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  float bCutW = 0.f;
  if (!canvas_outline_path(b, &cmds, &cmdsCnt, &pts, &ptsCnt, &bCutW) ||
      !cmdsCnt || !ptsCnt)
    return o;
  const math::mat4 back = inverse(doc_place(d, layer, now));
  const int many = all ? doc_members(d, with) : 1;
  // A plate can be cut by a whole grid of copies.
  for (int copy = 0; copy < many; ++copy) {
    const math::mat4 to =
        back * (many > 1 ? doc_place(d, with, now, 0, copy, true)
                         : doc_place(d, with, now));
    o.by.insert(o.by.end(), cmds, cmds + cmdsCnt);
    for (uint32_t k = 0; k < ptsCnt; ++k) {
      const math::double4 on =
          to *
          math::double4{
              (pts[k].x - 0.5 * bCutW) / b->plainHigh * b->sheetHigh,
              (0.5 * b->plainHigh - pts[k].y) / b->plainHigh * b->sheetHigh,
              0.0, 1.0};
      o.at.push_back(
          {(float)(on.x / a->sheetHigh * a->plainHigh + 0.5 * aW),
           (float)(0.5 * a->plainHigh - on.y / a->sheetHigh * a->plainHigh)});
    }
  }
  return o;
}

// Returns the track of another layer over the last trail_length seconds, as in
// Cavalry's Trails, or an empty path when the layer trails none. It follows
// the middle of that layer and is expressed in this layer's path units.
Canvas2D::Other trail_of(Doc& d, int layer, DocShownLayer& t, double now) {
  Canvas2D::Other trace;
  if (const int with = (int)doc_number(d, layer, "trail", 0, 0);
      with && with != layer && d.on_stage.shown.count(with)) {
    const math::mat4 back = inverse(doc_place(d, layer, now));
    const double length =
        std::max(1e-3, doc_number(d, layer, "trail_length", now, 1));
    const Canvas2D* a = t.drawn;
    if (!a || a->plainHigh <= 0.f || a->sheetHigh <= 0.f) return trace;
    const float aW = a->cut ? a->cutW : a->canvasWide;
    // The track is sampled on a grid of 64 ticks over its length, fixed in
    // time. A tick is computed once and cached in d.place_cache.tracks, so
    // each evaluation computes only the ticks that are new. The two ends
    // are where the other layer was at the start of the window and where it
    // is now.
    const double step = length / 64.0, last = std::floor(now / step);
    if (d.place_cache.tracks.size() > 200000) d.place_cache.tracks.clear();
    const auto was = [&](double t, long long tick) {
      if (tick < 0)
        return (doc_shown_at(d, with, t) * math::double4{0, 0, 0, 1}).xyz;
      auto found = d.place_cache.tracks.find({with, step, tick});
      if (found == d.place_cache.tracks.end())
        found =
            d.place_cache.tracks
                .emplace(
                    std::make_tuple(with, step, tick),
                    (doc_shown_at(d, with, t) * math::double4{0, 0, 0, 1}).xyz)
                .first;
      return found->second;
    };
    const auto put = [&](math::double3 world) {
      const math::double4 on = back * math::double4{world, 1.0};
      trace.by.push_back(trace.by.empty() ? tvg::PathCommand::MoveTo
                                          : tvg::PathCommand::LineTo);
      trace.at.push_back(
          {(float)(on.x / a->sheetHigh * a->plainHigh + 0.5 * aW),
           (float)(0.5 * a->plainHigh - on.y / a->sheetHigh * a->plainHigh)});
    };
    put(was(now - length, -1));
    for (long long k = (long long)last - 63; k <= (long long)last; ++k)
      if ((double)k * step > now - length) put(was((double)k * step, k));
    put(was(now, -1));
  }
  return trace;
}

// A freehand stroke with AbsentMotion drawing effects such as Stroke
// Taper and Drawing Progress. Its outline is regenerated as those effects
// make it now with absent_drawing and converted to the path's own units.
// It is regenerated only when the effect parameters change.
void drawing_traced(Doc& d, int layer, DocShownLayer& t, double now,
                    Canvas2D::Other& trace) {
  if (const std::string drawn =
          trace.by.empty() ? doc_word(d, layer, "drawing") : std::string();
      !drawn.empty() &&
      doc_word(d, layer, "fx").find(".am") != std::string::npos) {
    std::vector<AbsentEffect> on = doc_absent_on(d, layer, now);
    std::erase_if(on, [](const AbsentEffect& e) {
      return e.id != "stroketaper" && e.id != "drawingprogress";
    });
    std::string key = std::to_string(std::hash<std::string>{}(drawn));
    for (const AbsentEffect& e : on)
      for (const auto& [name, v] : e.params)
        for (const float one : v) key += " " + std::to_string(one);
    auto& kept = d.on_stage.drawingKept[layer];
    if (!on.empty() && kept.first != key) {
      kept = {key, absent_drawing(drawn, on, layer, 0.0, 1000.0, 0.0, false)};
    }
    std::vector<tvg::PathCommand> c;
    std::vector<tvg::Point> p;
    if (!on.empty() && sk_svg(kept.second.c_str(), c, p)) {
      const Canvas2D* a = t.drawn;
      const float aW = a->cut ? a->cutW : a->canvasWide;
      for (tvg::Point& at : p)
        at = {0.5f * aW + at.x * a->plainHigh,
              0.5f * a->plainHigh + at.y * a->plainHigh};
      trace.by = std::move(c), trace.at = std::move(p);
    }
  }
}

}  // namespace

std::vector<PathOpStep> doc_path_op_steps(Doc& d, int layer, double now,
                                          float3& trimOut) {
  const auto num = [&](const std::string& name, double otherwise) {
    return (float)doc_number(d, layer, name.c_str(), now, otherwise);
  };
  trimOut = float3{num("trim", 0), num("trim_begin", 0), num("trim_offset", 0)};
  const std::string ops = doc_word(d, layer, "path_ops");
  if (ops.empty()) return {};
  std::vector<PathOpStep> steps;
  bool seenTrim = false;
  std::istringstream in(ops);
  for (std::string entry; in >> entry;) {
    const std::string id = fx_entry_id(entry);
    const std::string op = fx_entry_path(entry);
    const std::string pfx = id.empty() ? std::string() : id + ":";
    if (op == "round") {
      const float v = num(pfx + "round", 0);
      if (v > 0.f) steps.push_back({0, v, 0.f, 0.f});
    } else if (op == "bloat") {
      const float v = num(pfx + "bloat", 0);
      if (v != 0.f) steps.push_back({1, v, 0.f, 0.f});
    } else if (op == "zigzag") {
      const float v = num(pfx + "zigzag", 0);
      if (v != 0.f)
        steps.push_back({2, v, num(pfx + "zigzag_ridges", 5),
                         num(pfx + "zigzag_smooth", 0)});
    } else if (op == "offset") {
      const float v = num(pfx + "offset", 0);
      if (v != 0.f) steps.push_back({3, v, 0.f, 0.f});
    } else if (op == "rough") {
      const float v = num(pfx + "rough", 0);
      if (v > 0.f)
        steps.push_back({4, v, num(pfx + "rough_detail", 0.03),
                         num(pfx + "rough_seed", 0)});
    } else if (op == "resample") {
      const float v = std::round(num(pfx + "resample", 0));
      if (v >= 2.f) steps.push_back({5, v, 0.f, 0.f});
    } else if (op == "voxel") {
      const float v = num(pfx + "voxel", 0);
      if (v > 0.f) steps.push_back({6, v, 0.f, 0.f});
    } else if (op == "path_smooth") {
      const float v = num(pfx + "path_smooth", 0);
      if (v > 0.f) steps.push_back({7, v, 0.f, 0.f});
    } else if (op == "trim") {
      const float3 tr{num(pfx + "trim", 0), num(pfx + "trim_begin", 0),
                      num(pfx + "trim_offset", 0)};
      if (!seenTrim) {
        trimOut = tr;
        seenTrim = true;
      } else {
        // Compose stacked trims by narrowing the remaining interval.
        const float from = std::clamp(trimOut.y, 0.f, 1.f);
        const float to = 1.f - std::clamp(trimOut.x, 0.f, 1.f);
        const float span = std::max(0.f, to - from);
        const float nf = from + span * std::clamp(tr.y, 0.f, 1.f);
        const float nt = from + span * (1.f - std::clamp(tr.x, 0.f, 1.f));
        trimOut = float3{1.f - nt, nf, trimOut.z + tr.z};
      }
    }
  }
  return steps;
}

PathDeform doc_path_deform(Doc& d, int layer, double at, float3* trimOut) {
  PathDeform out;
  float3 trim{};
  out.steps = doc_path_op_steps(d, layer, at, trim);
  if (trimOut) *trimOut = trim;
  out.round = (float)doc_number(d, layer, "round", at, 0);
  out.bloat = (float)doc_number(d, layer, "bloat", at, 0);
  out.zigzag = (float)doc_number(d, layer, "zigzag", at, 0);
  out.ridges = (float)doc_number(d, layer, "zigzag_ridges", at, 5);
  out.smooth = (float)doc_number(d, layer, "zigzag_smooth", at, 0);
  out.offset = (float)doc_number(d, layer, "offset", at, 0);
  const float rgh = (float)doc_number(d, layer, "rough", at, 0);
  const float rgd = (float)doc_number(d, layer, "rough_detail", at, 0.03);
  const float rgs = (float)doc_number(d, layer, "rough_seed", at, 0);
  const float rsp = std::round((float)doc_number(d, layer, "resample", at, 0));
  const float vox = (float)doc_number(d, layer, "voxel", at, 0);
  const float psm = (float)doc_number(d, layer, "path_smooth", at, 0);
  if (out.steps.empty() &&
      (out.round > 0.f || out.bloat != 0.f || out.zigzag != 0.f ||
       out.offset != 0.f || rgh > 0.f || rsp >= 2.f || vox > 0.f ||
       psm > 0.f)) {
    if (psm > 0.f) out.steps.push_back({7, psm, 0.f, 0.f});
    if (rsp >= 2.f) out.steps.push_back({5, rsp, 0.f, 0.f});
    if (out.round > 0.f) out.steps.push_back({0, out.round, 0.f, 0.f});
    if (out.bloat != 0.f) out.steps.push_back({1, out.bloat, 0.f, 0.f});
    if (out.zigzag != 0.f)
      out.steps.push_back({2, out.zigzag, out.ridges, out.smooth});
    if (out.offset != 0.f) out.steps.push_back({3, out.offset, 0.f, 0.f});
    if (rgh > 0.f) out.steps.push_back({4, rgh, rgd, rgs});
    if (vox > 0.f) out.steps.push_back({6, vox, 0.f, 0.f});
  }
  return out;
}

// Evaluates path relations (boolean/morph/trail/drawing) and deformations for
// both triangulated `cut` meshes and continuous `vector` shapes.
void evaluate_cut_shape(Doc& d, int layer, DocShownLayer& t, double now) {
  const bool isCut = t.drawn && t.drawn->cut;
  const bool isVectorShape =
      t.drawn && !t.drawn->cut && t.drawn->vector && t.drawn->shape;
  if (!isCut && !isVectorShape) return;
  Stage& s = *d.stage;
  const auto num = [&](const char* name, double otherwise) {
    return (float)doc_number(d, layer, name, now, otherwise);
  };
  // `join` combines this shape with another using the path operations of
  // Skia, in the order subtract, intersect, union, exclude; see
  // engine/stage/canvas/skia_path_operations.cpp. `morph` turns this shape
  // toward another by `much`.
  Canvas2D::Other join, morph;
  const std::string how = doc_word(d, layer, "boolean");
  for (int k = 0; k < 4; ++k)
    if (how == std::array<const char*, 4>{"subtract", "intersect", "union",
                                          "exclude"}[(size_t)k])
      join = other_path(d, layer, t, now,
                        (int)doc_number(d, layer, "boolean_with", 0, 0), true),
      join.how = k;
  if (const float much = num("morph", 0); much > 0.f)
    morph = other_path(d, layer, t, now,
                       (int)doc_number(d, layer, "morph_to", 0, 0), false),
    morph.much = much;
  // Morph steps blend every step at once.
  if (const int steps = (int)doc_number(d, layer, "morph_steps", 0, 0);
      steps > 1)
    morph = other_path(d, layer, t, now,
                       (int)doc_number(d, layer, "morph_to", 0, 0), false),
    morph.much = 1.f, morph.how = std::min(steps, 512);
  // Continuous morph between shape presets / SVG paths via `shape` DocSample
  // (keyframes or `signals`), reusing the exact flat_path + bend_at/cut_at core.
  if (morph.at.empty() && t.drawn && t.drawn->plainHigh > 0.f) {
    const DocSample shSample = doc_sample(d, layer, "shape", EvalCtx{now}, 0.0);
    if (shSample.is_word && shSample.blending() &&
        shSample.how != Transition::Step &&
        shSample.a_word != shSample.b_word && !shSample.b_word.empty() &&
        shSample.b_word != "null") {
      const float w = t.drawn->cut ? t.drawn->cutW : t.drawn->canvasWide;
      const float h = t.drawn->plainHigh;
      const float inset = std::max(0.f, 0.5f * (std::min(w, h) - t.drawn->plainSide));
      const std::string& bShape = shSample.b_word;
      const float bPoints =
          (float)doc_number(d, layer, "points", now,
                            bShape == "star"       ? 5
                            : bShape == "rect"     ? 4
                            : bShape == "arc"      ? 270
                            : bShape == "squircle" ? 4
                            : bShape == "cog"      ? 12
                            : bShape == "spiral"   ? 3
                            : bShape == "wave"     ? 4
                                                   : 6);
      const float bInner =
          (float)doc_number(d, layer, "inner", now,
                            bShape == "cog"       ? 0.2
                            : bShape == "arc"     ? 0.3
                            : bShape == "spiral"  ? 0.1
                            : bShape == "chamfer" ? 0.3
                            : bShape == "rect"    ? 0.0
                                                  : 0.5);
      Canvas2D tmp;
      tvg::Initializer::init(0);
      if (tvg::Shape* tmpShape = tvg::Shape::gen()) {
        flat_path(&tmp, tmpShape, bShape.c_str(), w, h, inset, bPoints, bInner,
                  0.f, t.drawn->fine);
        tvg::Paint::rel(tmpShape);
      }
      if (!tmp.plain.empty() && !tmp.plainAt.empty()) {
        morph.by = std::move(tmp.plain);
        morph.at = std::move(tmp.plainAt);
        morph.much = (float)std::clamp(shSample.u, 0.0, 1.0);
      }
    }
  }
  Canvas2D::Other trace = trail_of(d, layer, t, now);
  drawing_traced(d, layer, t, now, trace);
  if (isVectorShape) {
    float3 trim{};
    const PathDeform deform = doc_path_deform(d, layer, now, &trim);
    bend_at(s, t.drawn, deform.round, deform.bloat, deform.zigzag,
            deform.ridges, deform.smooth, deform.offset, deform.steps, &join,
            &morph, &trace);
    return;
  }
  float3 trim{};
  const std::vector<PathOpStep> opSteps =
      doc_path_op_steps(d, layer, now, trim);
  float edgeWide = -1.f;
  if (t.drawn->edgeLook && t.units > 0.0 && t.drawn->fx.overHigh > 0.f) {
    const float wFrac = (float)(std::max(0.0, (double)num("stroke_width", 0)) /
                                (t.units * t.drawn->fx.overHigh));
    edgeWide = wFrac * t.drawn->plainHigh;
  }
  // Subdivide extruded sides along Z when 3D GPU deformers are stacked on this
  // layer so Twist / Bend / Inflate / Jelly bend cleanly without faceting.
  int zSlices = 1;
  if (t.drawn->fx.thick) {
    const auto fxIt = d.effects.layerFx.find(layer);
    const bool hasSolid =
        fxIt != d.effects.layerFx.end() && !fxIt->second.solidFile.empty();
    if (!hasSolid && !doc_points_steps(d, layer).empty()) zSlices = 12;
  }
  // Cut the path again if anything about it changed.
  cut_at(s, t.drawn, trim,
         {num("round", 0), num("bloat", 0), num("zigzag", 0),
          num("zigzag_ridges", 5), num("zigzag_smooth", 0), num("offset", 0),
          num("rough", 0), num("rough_detail", 0.03),
          std::round(num("resample", 0)), num("voxel", 0),
          num("path_smooth", 0), num("rough_seed", 0)},
         join, morph, trace, opSteps, edgeWide, zSlices);
}

}  // namespace motolii
