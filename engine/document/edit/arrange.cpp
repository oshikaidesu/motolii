#include "document/edit/arrange.h"

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <array>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <string_view>
#include <utility>

#include "shelf/fx_entry.h"
#include "document/card_table.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/passes/evaluate_shape.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"
#include "stage/canvas/canvas_cache.h"

namespace motolii {

using filament::math::float2;
using filament::math::float3;
using filament::math::mat4;
using filament::math::max;
namespace math = filament::math;

namespace {

// Moves a layer by (dx, dy) canvas points by changing its x and y in the plane
// it lies in. Returns false and sets d.error if the layer is seen edge on.
bool doc_move_seen(Doc& d, int layer, double dx, double dy, double now) {
  const auto sh = d.on_stage.shown.find(layer);
  const bool is2d = sh != d.on_stage.shown.end()
                        ? sh->second.space == 2
                        : doc_literal_word(d, layer, "space") == "2d";
  math::mat4 above = doc_above(d, layer, now);
  if (is2d) above = d.camera.rig * above;
  // `o` is the layer's origin on the canvas and `ex` and `ey` are the canvas
  // vectors of its unit x and y. Solving the two by two system gives the change
  // of x and y that moves the layer by (dx, dy).
  const math::double2 o = doc_seen(d, (above * math::double4{0, 0, 0, 1}).xyz),
                      ex =
                          doc_seen(d, (above * math::double4{1, 0, 0, 1}).xyz) -
                          o,
                      ey =
                          doc_seen(d, (above * math::double4{0, 1, 0, 1}).xyz) -
                          o;
  const double det = ex.x * ey.y - ex.y * ey.x;
  if (std::fabs(det) < 1e-12) return d.error = "it is seen edge on", false;
  return doc_value_by(d, layer, "x", (dx * ey.y - dy * ey.x) / det, 1) &&
         doc_value_by(d, layer, "y", (ex.x * dy - ex.y * dx) / det, 1);
}

}  // namespace

bool doc_seen_box(Doc& d, int layer, double now, double* box) {
  double around[128], cover[4];
  const auto it = d.on_stage.shown.find(layer);
  if (it == d.on_stage.shown.end() || !it->second.in) return false;
  const int n = doc_outline(d, layer, now, around);
  if (n > 2) {
    box[0] = box[2] = around[0], box[1] = box[3] = around[1];
    for (int i = 1; i < n; ++i)
      box[0] = std::min(box[0], around[2 * i]),
      box[2] = std::max(box[2], around[2 * i]),
      box[1] = std::min(box[1], around[2 * i + 1]),
      box[3] = std::max(box[3], around[2 * i + 1]);
    return true;
  }
  if (!doc_covers(d, layer, now, cover)) return false;
  box[0] = cover[0], box[1] = cover[1], box[2] = cover[0] + cover[2],
  box[3] = cover[1] + cover[3];
  return true;
}

bool doc_value_by(Doc& d, int layer, const char* name, double add,
                  double times) {
  const core::Property* p = doc_core_prop(d, layer, std::string_view(name));
  const bool has_rows = p && p->hasNumeric;
  if (!has_rows) {
    double v = 0.0;
    return doc_value(d, layer, name, 0.0, &v) &&
           doc_set(d, layer, name, v * times + add);
  }
  return doc_transform_prop(d, layer, name, times, add);
}

bool doc_align(Doc& d, const std::vector<int>& layers, const std::string& how) {
  const double now = d.stage->now;
  std::vector<std::array<double, 4>> boxes;
  for (const int t : layers) {
    std::array<double, 4> b{};
    if (!doc_seen_box(d, t, now, b.data()))
      return d.error = "a layer not seen now", false;
    boxes.push_back(b);
  }
  if (boxes.empty()) return d.error = "nothing to line up", false;
  // The box that layers are aligned to: the canvas for a single layer,
  // otherwise the box around all layers.
  const math::double2 st = doc_stage_size(d);
  std::array<double, 4> all =
      layers.size() == 1 ? std::array<double, 4>{0, 0, st.x, st.y} : boxes[0];
  for (const auto& b : boxes)
    if (layers.size() > 1)
      all = {std::min(all[0], b[0]), std::min(all[1], b[1]),
             std::max(all[2], b[2]), std::max(all[3], b[3])};
  // `by` is the movement in x and y that each layer needs.
  std::vector<std::pair<double, double>> by(layers.size(), {0.0, 0.0});
  // Spread: layers are ordered by their centre along the axis. The first and
  // the last stay where they are and the gaps between the others are made
  // equal. `a` is the axis, 0 for x and 1 for y.
  if (how == "across" || how == "down") {
    const int a = how == "across" ? 0 : 1;
    if (layers.size() < 3) return d.error = "three or more are spread", false;
    std::vector<size_t> order(layers.size());
    for (size_t i = 0; i < order.size(); ++i) order[i] = i;
    std::sort(order.begin(), order.end(), [&](size_t p, size_t q) {
      return boxes[p][a] + boxes[p][a + 2] < boxes[q][a] + boxes[q][a + 2];
    });
    double sizes = 0;
    for (const auto& b : boxes) sizes += b[a + 2] - b[a];
    const double gap =
        (boxes[order.back()][a + 2] - boxes[order.front()][a] - sizes) /
        (double)(layers.size() - 1);
    double at = boxes[order.front()][a];
    for (const size_t i : order) {
      (a ? by[i].second : by[i].first) = at - boxes[i][a];
      at += boxes[i][a + 2] - boxes[i][a] + gap;
    }
  } else
    for (size_t i = 0; i < layers.size(); ++i) {
      const auto& b = boxes[i];
      if (how == "left")
        by[i].first = all[0] - b[0];
      else if (how == "centre")
        by[i].first = (all[0] + all[2] - b[0] - b[2]) / 2;
      else if (how == "right")
        by[i].first = all[2] - b[2];
      else if (how == "top")
        by[i].second = all[1] - b[1];
      else if (how == "middle")
        by[i].second = (all[1] + all[3] - b[1] - b[3]) / 2;
      else if (how == "bottom")
        by[i].second = all[3] - b[3];
      else
        return d.error =
                   "lined up left, centre, right, top, middle, bottom, across "
                   "or down",
               false;
    }
  doc_act(d);
  bool ok = true;
  for (size_t i = 0; i < layers.size() && ok; ++i)
    ok = doc_move_seen(d, layers[i], by[i].first, by[i].second, now);
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

bool doc_fit(Doc& d, int layer, const std::string& how) {
  const double now = d.stage->now;
  double b[4];
  // Inside a larger undo step, first show what has been made so far, as the end
  // of a step does (doc_acted). This lets an image that is placed and fitted in
  // one step be measured correctly.
  if (d.act.depth && d.act.unmatched) {
    d.act.unmatched = false;
    doc_forget(d);
    if (d.act.ok && !doc_match(d)) d.act.ok = false;
  }
  // While measuring, the layer is fitted to the canvas whichever camera the
  // window looks through
  // switched off here and restored by `back`.
  const bool viewCamera = d.working_camera.asked;
  if (viewCamera) d.working_camera.asked = false, doc_evaluate(d, now);
  const auto back = [&](bool ok) {
    if (viewCamera) d.working_camera.asked = true, doc_evaluate(d, now);
    return ok;
  };
  if (!doc_seen_box(d, layer, now, b) || b[2] - b[0] < 1e-6 ||
      b[3] - b[1] < 1e-6)
    return d.error = "it is not seen now", back(false);
  const math::double2 st = doc_stage_size(d);
  const double wx = st.x / (b[2] - b[0]);
  const double wy = st.y / (b[3] - b[1]);
  if (how != "fit" && how != "fill" && how != "stretch")
    return d.error = "made to fit, fill or stretch", back(false);
  doc_act(d);
  bool ok = how == "stretch" ? doc_value_by(d, layer, "scale_x", 0, wx) &&
                                   doc_value_by(d, layer, "scale_y", 0, wy)
                             : doc_value_by(d, layer, "size", 0,
                                            how == "fit" ? std::min(wx, wy)
                                                         : std::max(wx, wy));
  if (ok) {
    // Evaluate again so that the box matches the new size before the layer is
    // centred.
    doc_evaluate(d, now);
    ok = doc_seen_box(d, layer, now, b) &&
         doc_move_seen(d, layer, st.x / 2.0 - (b[0] + b[2]) / 2,
                       st.y / 2.0 - (b[1] + b[3]) / 2, now);
  }
  if (!ok) d.act.ok = false;
  return back(doc_acted(d) && ok);
}

bool doc_covers(Doc& d, int layer, double now, double* box) {
  float2 half{0.f};
  float deep = 0.f;
  if (!doc_half(d, layer, &half, &deep)) return false;
  const math::mat4 place = doc_shown_at(d, layer, now);
  math::double2 low{1e12}, high{-1e12};
  for (int corner = 0; corner < 8; ++corner) {
    const math::double2 at =
        doc_seen(d, (place * math::double4{corner & 1 ? half.x : -half.x,
                                           corner & 2 ? half.y : -half.y,
                                           corner & 4 ? deep : -deep, 1.0})
                        .xyz);
    low = min(low, at), high = max(high, at);
  }
  box[0] = low.x, box[1] = low.y, box[2] = high.x - low.x,
  box[3] = high.y - low.y;
  return true;
}

int doc_outline(Doc& d, int layer, double now, double* xy) {
  float2 half{0.f};
  float deep = 0.f;
  if (!doc_half(d, layer, &half, &deep) || !d.on_stage.shown[layer].in)
    return 0;
  const math::mat4 place = doc_shown_at(d, layer, now);
  std::vector<math::double2> p;
  const DocShownLayer& shown = d.on_stage.shown[layer];
  // Use real mesh vertices when available (3D shapes and cut/extruded vector
  // shapes), taking about 600 of them at most.
  const Mesh* mesh = (shown.shape && !shown.shape->pos.empty())
                         ? shown.shape
                     : (shown.drawn && shown.drawn->cut && shown.drawn->sheet &&
                        !shown.drawn->sheet->pos.empty())
                         ? shown.drawn->sheet
                         : nullptr;
  if (mesh) {
    const size_t step = std::max<size_t>(1, mesh->pos.size() / 600);
    for (size_t i = 0; i < mesh->pos.size(); i += step)
      p.push_back(doc_seen(
          d, (place * math::double4{math::double3(mesh->pos[i]), 1.0}).xyz));
  } else if (math::float4 b; shown.drawn && shown.drawn->read_bent(b) &&
                       shown.drawn->sheet && !shown.drawn->sheet->pos.empty()) {
    float3 quad{0.f};
    for (const float3& v : shown.drawn->sheet->pos) quad = max(quad, abs(v));
    const float x0 = quad.x * (2.f * b.x - 1.f),
                x1 = quad.x * (2.f * b.z - 1.f),
                y0 = quad.y * (1.f - 2.f * b.w),
                y1 = quad.y * (1.f - 2.f * b.y);
    for (int corner = 0; corner < (deep > 0.f ? 8 : 4); ++corner)
      p.push_back(
          doc_seen(d, (place * math::double4{corner & 1 ? x1 : x0,
                                             corner & 2 ? y1 : y0,
                                             corner & 4 ? deep : -deep, 1.0})
                          .xyz));
  } else
    for (int corner = 0; corner < (deep > 0.f ? 8 : 4); ++corner)
      p.push_back(
          doc_seen(d, (place * math::double4{corner & 1 ? half.x : -half.x,
                                             corner & 2 ? half.y : -half.y,
                                             corner & 4 ? deep : -deep, 1.0})
                          .xyz));
  std::erase_if(p, [](const math::double2& pt) {
    return !std::isfinite(pt.x) || !std::isfinite(pt.y);
  });
  if (p.empty()) return 0;
  std::sort(p.begin(), p.end(),
            [](const math::double2& a, const math::double2& b) {
              return a.x < b.x || (a.x == b.x && a.y < b.y);
            });
  const auto turn = [](const math::double2& o, const math::double2& a,
                       const math::double2& b) {
    return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
  };
  std::vector<math::double2> hull(2 * p.size());
  size_t k = 0;
  for (size_t i = 0; i < p.size(); ++i) {
    while (k >= 2 && turn(hull[k - 2], hull[k - 1], p[i]) <= 0) --k;
    hull[k++] = p[i];
  }
  for (size_t i = p.size() - 1, t = k + 1; i > 0; --i) {
    while (k >= t && turn(hull[k - 2], hull[k - 1], p[i - 1]) <= 0) --k;
    hull[k++] = p[i - 1];
  }
  const size_t all = k > 0 ? k - 1 : 0;
  // At most 64 points, chosen evenly, which is round enough.
  const int n = (int)std::min<size_t>(all, 64);
  for (int i = 0; i < n; ++i) {
    const size_t j = (size_t)i * all / (size_t)n;
    xy[2 * i] = hull[j].x, xy[2 * i + 1] = hull[j].y;
  }
  return n;
}

double doc_usual(Doc& d, const char* name) {
  // One use's own value ("a1b2c3:js_blur_size", "a1b2c3:stroke_width") starts
  // where the value its name without the ID does.
  if (!fx_entry_id(name).empty()) name += 7;
  // A script parameter: its default is declared in the head of the script.
  if (!strncmp(name, "js_", 3))
    for (const auto& [file, sc] : doc_scripts(d))
      for (size_t i = 0; i < sc.names.size(); ++i)
        if (sc.names[i] == name) return sc.parameters[i].usual;
  // Properties that default to 1 are listed here. duration and layer_length
  // default to kDefaultLayerDuration and any property not named below defaults to 0.
  return doc_among(
             "parent_rotate parent_size scale_x scale_y scale_z size speed "
             "volume opacity effect_opacity wide tall visible distance "
             "copies blur_level environment gradient_scale use_scene_lights",
             name)
             ? 1.0
         : (!strcmp(name, "duration") || !strcmp(name, "layer_length"))
             ? core::kDefaultLayerDuration
         : !strcmp(name, "perspective")     ? 50.0
         : !strcmp(name, "focal_length")    ? 45.0
         : !strcmp(name, "path_falloff")    ? 0.35
         : !strcmp(name, "bevel_depth")     ? 12.0
         : !strcmp(name, "head_size")       ? 4.0
         : !strcmp(name, "avoid_pad")       ? 0.3
         : !strcmp(name, "text_bg_pad_x")   ? 0.35
         : !strcmp(name, "text_bg_pad_y")   ? 0.18
         : !strcmp(name, "text_bg_radius")  ? 0.20
         // CSS's usual line height: the 1.2 Blitz takes for line-height: normal
         // (blitz-dom stylo_to_parley.rs).
         : !strcmp(name, "line_spacing") ? 1.2
         // Defaults of a solid's material and of the sun.
         : !strcmp(name, "metallic") ||
                 doc_among("bevel_metallic side_metallic back_metallic", name)
             ? 0.0
         : !strcmp(name, "roughness") ||
                 doc_among("bevel_roughness side_roughness back_roughness",
                           name)
             ? 0.35
         : !strcmp(name, "reflectance") ? 0.5
         : !strcmp(name, "thickness")   ? 0.5
         : !strcmp(name, "sun_size")    ? 1.09
         : !strcmp(name, "sun_halo")    ? 10.0
         // Defaults of a light.
         : !strcmp(name, "intensity") ? 1.0
         : !strcmp(name, "falloff")   ? 10.0
         : !strcmp(name, "cone")      ? 30.0
         // Defaults of the glass material.
         : !strcmp(name, "ior")        ? 1.5
         : !strcmp(name, "dispersion") ? 0.1
         : !strcmp(name, "swim")       ? 0.5
         : !strcmp(name, "dark")       ? 4.0
         : !strcmp(name, "vivid")      ? 1.3
                                       : 0.0;
}

double doc_usual_on(Doc& d, int layer, const char* name) {
  if (!strcmp(name, "scale_z")) {
    const std::string kind = doc_word(d, layer, "kind");
    const bool extrudable =
        (kind == "shape" && doc_word(d, layer, "shape") != "null") ||
        kind == "text" || kind == "image";
    return extrudable ? 0.0 : 1.0;
  }
  if (!strcmp(name, "post_process")) {
    return doc_word(d, layer, "space") == "2d" ? 0.0 : 1.0;
  }
  if (!strcmp(name, "wide")) {
    return doc_word(d, layer, "kind") == "shape"
               ? shape_default_wide(doc_word(d, layer, "shape"))
               : doc_usual(d, name);
  }
  if (!strcmp(name, "points")) {
    return shape_default_points(doc_word(d, layer, "shape"));
  }
  if (!strcmp(name, "inner")) {
    return shape_default_inner(doc_word(d, layer, "shape"));
  }
  return doc_usual(d, name);
}

bool doc_value(Doc& d, int layer, const char* name, double at, double* is) {
  return doc_knows(d, layer, name) &&
         (*is = doc_number(d, layer, name, at, doc_usual_on(d, layer, name)),
          true);
}

}  // namespace motolii
