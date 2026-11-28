#include "document/evaluate/shown.h"

#include <filament/Box.h>
#include <filament/Camera.h>
#include <gltfio/FilamentAsset.h>
#include <math/vec4.h>
#include <sqlite3.h>

#include <algorithm>
#include <cmath>

#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/relate.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "media/video_layer.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::Aabb;
using filament::math::float2;
using filament::math::float3;
using filament::math::max;

namespace {

// Computes what doc_half caches.
bool doc_half_now(Doc& d, int layer, float2* half, float* deep) {
  const auto shown = d.on_stage.shown.find(layer);
  if (shown == d.on_stage.shown.end()) return false;
  const DocShownLayer& t = shown->second;
  if (t.solid) {
    const Aabb box = t.solid->asset->getBoundingBox();
    const float tall = std::max(box.max.y - box.min.y, 1e-6f);
    if (deep) *deep = 0.5f * (box.max.z - box.min.z) / tall;
    return *half = float2{0.5f * (box.max.x - box.min.x) / tall, 0.5f}, true;
  }
  const Mesh* m = t.video ? t.video->sheet : t.drawn ? t.drawn->sheet : t.shape;
  if (!m || m->pos.empty()) return false;
  float3 most{0.f};
  for (const float3& p : m->pos) most = max(most, abs(p));
  // The sheet quad is padded to hold a bent or effect-grown outline, so on its
  // own it makes the grabbed box too large. When the outline's own bounds were
  // measured (canvas_measure_bent), tighten the box to them, and let it reach
  // past the sheet when a path operator bends past the texture's edge. The
  // bounds are left, top, right, bottom as 0..1 over the texture; the quad maps
  // 0..1 to -half..+half each way, with the texture's top at +y.
  if (t.drawn && t.drawn->bentSeen) {
    const auto b = t.drawn->bentBox;
    most.x *= std::max(std::fabs(2.f * b.x - 1.f), std::fabs(2.f * b.z - 1.f));
    most.y *= std::max(std::fabs(1.f - 2.f * b.y), std::fabs(1.f - 2.f * b.w));
  }
  if (deep) *deep = most.z;
  return *half = most.xy, true;
}

}  // namespace

std::vector<int> doc_layers(Doc& d) { return doc_laid(d); }

double doc_lasts(Doc& d, int layer) {
  const double lasts = doc_number(d, layer, "duration", 0, -1);
  return lasts >= 0.0 ? lasts : -1.0;
}

bool doc_visible(Doc& d, int layer, double at) {
  return doc_number(d, layer, "visible", at, 1) > 0.5;
}

std::vector<double> doc_key_times(Doc& d, int layer, const char* name) {
  // This is asked for again and again between changes, so the document is asked
  // only once.
  const auto known = d.value_cache.keyed.find({layer, name});
  if (known != d.value_cache.keyed.end()) return known->second;
  std::vector<double>& at = d.value_cache.keyed[{layer, name}];
  doc_rows(
      d,
      sqlite3_mprintf("select at from keyframe where layer = %d and name = %Q "
                      "and " DOC_KEYED " order by at",
                      layer, name, layer, name),
      [&](sqlite3_stmt* row) { at.push_back(sqlite3_column_double(row, 0)); });
  return at;
}

bool doc_half(Doc& d, int layer, float2* half, float* deep) {
  if (const auto kept = d.place_cache.halves.find(layer);
      kept != d.place_cache.halves.end())
    return *half = kept->second.first, deep ? *deep = kept->second.second : 0.f,
           true;
  float far = 0.f;
  if (!doc_half_now(d, layer, half, &far)) return false;
  d.place_cache.halves[layer] = {*half, far};
  if (deep) *deep = far;
  return true;
}

bool doc_anchor_half(Doc& d, int layer, float2* half, float* deep) {
  const auto shown = d.on_stage.shown.find(layer);
  if (shown != d.on_stage.shown.end()) {
    const DocShownLayer& t = shown->second;
    if (t.drawn && t.drawn->ownHalf.x > 0.f && t.drawn->ownHalf.y > 0.f) {
      *half = t.drawn->ownHalf;
      if (deep) *deep = t.drawn->boxed.z;
      return true;
    }
  }
  return doc_half(d, layer, half, deep);
}

math::double2 doc_seen(Doc& d, math::double3 p) {
  Stage& s = *d.stage;
  const math::double4 c = s.camera->getProjectionMatrix() *
                          s.camera->getViewMatrix() * math::double4{p, 1.0};
  // A point at or behind the camera, such as the far corners of a floor, lands
  // far away on that side and not at an undefined number.
  const double w = std::max(c.w, 1e-6);
  return math::double2{(0.5 + 0.5 * c.x / w) * s.w,
                       (0.5 - 0.5 * c.y / w) * s.h};
}

std::string doc_gizmo(Doc& d, int layer, double now) {
  if (!d.working_camera.on || doc_word(d, layer, "kind") != "camera") return "";
  Stage& s = *d.stage;
  const DocViewCamera e = doc_view_camera_of(d, layer, now);
  const double high = 6.0 * e.far * std::tan(0.5 * e.fov),
               wide = high * double(s.w) / double(s.h);
  const math::double3 x = (e.round * math::double4{wide, 0, 0, 0}).xyz,
                      y = (e.round * math::double4{0, high, 0, 0}).xyz;
  std::string said;
  for (const math::double3 p : {e.look - x + y, e.look + x + y, e.look + x - y,
                                e.look - x - y, e.look, e.eye}) {
    const math::double4 c = s.camera->getProjectionMatrix() *
                            s.camera->getViewMatrix() * math::double4{p, 1.0};
    const math::double2 at = doc_seen(d, p);
    said += c.w <= 0.0
                ? "x x "
                : std::to_string(at.x) + " " + std::to_string(at.y) + " ";
  }
  return said;
}

void doc_desk_cameras(Doc& d, double now, int pickedLayer, Stage& s) {
  s.desk.cameras.clear();
  if (!d.working_camera.on) return;
  for (const int layer : doc_layers(d)) {
    if (doc_word(d, layer, "kind") != "camera") continue;
    const DocViewCamera e = doc_view_camera_of(d, layer, now);
    const double high = 6.0 * e.far * std::tan(0.5 * e.fov),
                 wide = high * double(s.w) / double(s.h);
    const math::double3 x = (e.round * math::double4{wide, 0, 0, 0}).xyz,
                        y = (e.round * math::double4{0, high, 0, 0}).xyz;
    const math::double3 pts[5] = {e.look - x + y, e.look + x + y,
                                  e.look + x - y, e.look - x - y, e.look};
    Stage::CameraGizmo g;
    g.picked = (layer == pickedLayer);
    g.hasFrame = true;
    for (int i = 0; i < 4; ++i) {
      const math::double4 c = s.camera->getProjectionMatrix() *
                              s.camera->getViewMatrix() *
                              math::double4{pts[i], 1.0};
      if (c.w <= 0.0) {
        g.hasFrame = false;
        break;
      }
      const math::double2 at = doc_seen(d, pts[i]);
      g.corners[i][0] = at.x;
      g.corners[i][1] = at.y;
    }
    const math::double4 cl = s.camera->getProjectionMatrix() *
                             s.camera->getViewMatrix() *
                             math::double4{pts[4], 1.0};
    if (cl.w > 0.0) {
      const math::double2 at = doc_seen(d, pts[4]);
      g.look[0] = at.x;
      g.look[1] = at.y;
      g.hasLook = true;
    }
    if (g.hasFrame || g.hasLook) s.desk.cameras.push_back(g);
  }
}

double doc_point(Doc& d, int layer, double now) {
  const auto shown = d.on_stage.shown.find(layer);
  const bool is2d = shown != d.on_stage.shown.end()
                        ? shown->second.space == 2
                        : doc_literal_word(d, layer, "space") == "2d";
  math::double3 at =
      (doc_above(d, layer, now) *
       math::double4{doc_number(d, layer, "x", now, 0),
                     doc_number(d, layer, "y", now, 0),
                     doc_number(d, layer, "z", now, 0), 1.0})
          .xyz;
  if (is2d) {
    // Matches doc_place: 2D layers live on the camera's z=0 plane regardless of
    // any stored z offset.
    at.z = 0.0;
    at = (d.camera.rig * math::double4{at, 1.0}).xyz;
  }
  const math::double3 right = d.stage->camera->getModelMatrix().upperLeft()[0];
  const math::double2 p0 = doc_seen(d, at), p1 = doc_seen(d, at + right);
  return std::max(1e-3, std::hypot(p1.x - p0.x, p1.y - p0.y));
}

math::mat4 doc_shown_at(Doc& d, int layer, double now) {
  return doc_place(d, layer, now, 0, 0,
                   doc_members(d, layer) == 1 && doc_staggered(d, layer, now));
}

bool doc_frame(Doc& d, int layer, double now, double* frame) {
  float2 half{0.f};
  float deep = 0.f;
  // A layer that is not on, or is set aside, has no bounds, because the user
  // cannot grab what is not seen.
  if (!doc_half(d, layer, &half, &deep) || !d.on_stage.shown[layer].in)
    return false;
  const double size = doc_number(d, layer, "size", now, 1),
               point = doc_point(d, layer, now);
  // The layer's own middle, wherever its anchor is.
  const math::double2 middle = doc_seen(
      d, (doc_shown_at(d, layer, now) * math::double4{0, 0, 0, 1}).xyz);
  const double sx = doc_number(d, layer, "scale_x", now, 1),
               sy = doc_number(d, layer, "scale_y", now, 1),
               sz = doc_number(d, layer, "scale_z", now, 1);
  frame[0] = middle.x, frame[1] = middle.y,
  frame[2] = 2.0 * half.x * size * std::fabs(sx) * point,
  frame[3] = 2.0 * half.y * size * std::fabs(sy) * point;
  frame[4] = -doc_number(d, layer, "rotate", now, 0);
  float2 anchorHalf = half;
  float anchorDeep = deep;
  doc_anchor_half(d, layer, &anchorHalf, &anchorDeep);
  const math::double3 anchor{
      doc_number(d, layer, "anchor_x", now, 0) * anchorHalf.x,
      doc_number(d, layer, "anchor_y", now, 0) * anchorHalf.y,
      doc_number(d, layer, "anchor_z", now, 0) * anchorDeep};
  // The point it rotates about.
  const math::double2 pivot = doc_seen(
      d, (doc_shown_at(d, layer, now) * math::double4{anchor, 1.0}).xyz);
  // The last number is the depth of the layer in points, 0 for a flat layer.
  frame[5] = pivot.x, frame[6] = pivot.y,
  frame[7] = 2.0 * deep * size * std::fabs(sz) * point;
  // A layer that is rotated about an axis other than the camera's, or that has
  // a parent, gets its exact projected oriented box when still flat and
  // orthogonal on screen, otherwise the upright box of its outline.
  double box[4];
  if (doc_number(d, layer, "rotate_x", now, 0) != 0.0 ||
      doc_number(d, layer, "rotate_y", now, 0) != 0.0 ||
      doc_number(d, layer, "parent", 0, 0) != 0.0) {
    bool oriented = false;
    if (deep <= 1e-6f) {
      const math::mat4 place = doc_shown_at(d, layer, now);
      math::double2 ex =
          doc_seen(d, (place * math::double4{half.x, 0, 0, 1}).xyz) - middle;
      const math::double2 ey =
          doc_seen(d, (place * math::double4{0, -half.y, 0, 1}).xyz) - middle;
      const double lx = std::hypot(ex.x, ex.y), ly = std::hypot(ey.x, ey.y);
      if (lx > 1e-3 && ly > 1e-3 &&
          std::fabs(ex.x * ey.x + ex.y * ey.y) <= 1e-3 * lx * ly) {
        // Keep right-handed screen orientation when scale_x is negated.
        if (ex.x * ey.y - ex.y * ey.x < 0.0) ex = -ex;
        frame[2] = 2.0 * lx;
        frame[3] = 2.0 * ly;
        frame[4] = std::atan2(ex.y, ex.x) * (180.0 / M_PI);
        oriented = true;
      }
    }
    if (!oriented) {
      // Pairs of x and y that outline what the layer covers, taken from its own
      // points where they are at hand, see doc_outline.
      double around[128];
      const int n = doc_outline(d, layer, now, around);
      if (n > 2) {
        double x0 = around[0], x1 = x0, y0 = around[1], y1 = y0;
        for (int i = 1; i < n; ++i)
          x0 = std::min(x0, around[2 * i]), x1 = std::max(x1, around[2 * i]),
          y0 = std::min(y0, around[2 * i + 1]),
          y1 = std::max(y1, around[2 * i + 1]);
        // Tight outline bounds without symmetric overhang; pivot stays in [5..6].
        frame[0] = 0.5 * (x0 + x1);
        frame[1] = 0.5 * (y0 + y1);
        frame[2] = x1 - x0;
        frame[3] = y1 - y0;
        frame[4] = 0.0;
      } else if (doc_covers(d, layer, now, box))
        frame[2] = box[2], frame[3] = box[3], frame[4] = 0.0;
    }
  }
  return true;
}

int doc_layer_at_entity(const Doc& d, const Stage& s, utils::Entity entity) {
  if (entity.isNull()) return 0;
  const Mesh* hitMesh = nullptr;
  for (const Stage::Renderable& r : s.renderables) {
    if (r.thing == entity) {
      hitMesh = r.of;
      break;
    }
  }
  for (const auto& [layer, t] : d.on_stage.shown) {
    if (!t.in) continue;
    if (t.solid && t.solid->asset) {
      const utils::Entity* ents = t.solid->asset->getEntities();
      const size_t count = t.solid->asset->getEntityCount();
      for (size_t i = 0; i < count; ++i)
        if (ents[i] == entity) return layer;
    }
    if (!hitMesh) continue;
    if ((t.video && t.video->sheet == hitMesh) ||
        (t.drawn && t.drawn->sheet == hitMesh) || t.shape == hitMesh)
      return layer;
    for (const auto& dp : t.deep)
      if (dp.sheet && dp.sheet->sheet == hitMesh) return layer;
  }
  return 0;
}

int doc_shows(Doc& d, int layer, const char* name, double at, double* is) {
  if (!doc_value(d, layer, name, at, is)) return 0;
  if (!doc_driven_by(d, layer, name)) return 1;
  *is = doc_literal(d, layer, doc_lasting(name), at, *is);
  return 2;
}

}  // namespace motolii
