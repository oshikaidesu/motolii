#include "document/evaluate/shown.h"

#include <filament/Box.h>
#include <filament/Camera.h>
#include <gltfio/FilamentAsset.h>
#include <math/vec4.h>
#include <sqlite3.h>

#include <algorithm>
#include <climits>
#include <cmath>
#include <mutex>
#include <set>

#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/value_at.h"
#include "media/video_layer.h"
#include "stage/canvas/canvas_vector.h"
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
  // measured, tighten the box to them, and let it reach past the sheet when a
  // path operator bends past the texture's edge. The bounds are left, top,
  // right, bottom as 0..1 over the symmetric sheet extent, with top at +y.
  if (math::float4 b; t.drawn && t.drawn->read_bent(b)) {
    most.x *= std::max(std::fabs(2.f * b.x - 1.f), std::fabs(2.f * b.z - 1.f));
    most.y *= std::max(std::fabs(1.f - 2.f * b.y), std::fabs(1.f - 2.f * b.w));
  }
  if (deep) *deep = most.z;
  return *half = most.xy, true;
}

}  // namespace

std::vector<int> doc_layers(Doc& d) { return doc_laid(d); }

double doc_lasts(Doc& d, int layer) {
  const double lasts =
      doc_number(d, layer, "duration", 0, core::kDefaultLayerDuration);
  return std::max(core::kMinLayerDuration,
                  lasts > 0.0 ? lasts : core::kDefaultLayerDuration);
}

bool doc_visible(Doc& d, int layer, double at) {
  return doc_number(d, layer, "visible", at, 1) > 0.5;
}

namespace {

bool is_group_layer(Doc& d, int layer) {
  return doc_word(d, layer, "kind") == "shape" &&
         doc_word(d, layer, "shape") == "null";
}

}  // namespace

bool doc_layer_active_at(Doc& d, int layer, double at) {
  const double start = doc_number(d, layer, "start", 0, 0);
  const double lasts = doc_lasts(d, layer);
  const double localNow = doc_element_now(d, layer, at);
  if (!core::range_contains_sec(core::make_finite_range(start, lasts),
                                localNow) ||
      !doc_visible(d, layer)) {
    return false;
  }
  // A Group layer's time trim and visibility constrain every descendant inside
  // it so trimmed/hidden group members never remain active or selectable on Stage.
  for (int up = (int)doc_number(d, layer, "parent", 0, 0), depth = 0;
       up > 0 && depth < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++depth) {
    if (!is_group_layer(d, up)) continue;
    if (!doc_visible(d, up)) return false;
    const double gStart = doc_number(d, up, "start", 0, 0);
    const double gLasts = doc_lasts(d, up);
    const double gLocalNow = doc_element_now(d, up, at);
    if (!core::range_contains_sec(core::make_finite_range(gStart, gLasts),
                                  gLocalNow)) {
      return false;
    }
  }
  return true;
}

bool doc_group_active_span(Doc& d, int layer, double& start, double& lasts) {
  double lo = doc_number(d, layer, "start", 0, 0);
  double hi = lo + doc_lasts(d, layer);
  for (int up = (int)doc_number(d, layer, "parent", 0, 0), depth = 0;
       up > 0 && depth < 64;
       up = (int)doc_number(d, up, "parent", 0, 0), ++depth) {
    if (!is_group_layer(d, up)) continue;
    if (!doc_visible(d, up)) return false;
    const double gLo = doc_number(d, up, "start", 0, 0);
    const double gHi = gLo + doc_lasts(d, up);
    lo = std::max(lo, gLo);
    hi = std::min(hi, gHi);
    if (hi - lo <= 1e-6) return false;
  }
  start = lo;
  lasts = hi - lo;
  return lasts > 1e-6;
}

std::vector<double> doc_key_times(Doc& d, int layer, const char* name) {
  const DocKeys& k = doc_keys_of(d, layer, name);
  const bool keyed = k.at.size() > 1 ||
                     (!k.at.empty() && k.at.back() != 0.0) ||
                     k.has_explicit_easing;
  return keyed ? k.at : std::vector<double>{};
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
  const math::mat4 P =
      s.desk.active ? s.desk.was : s.camera->getProjectionMatrix();
  const math::double4 c =
      P * s.camera->getViewMatrix() * math::double4{p, 1.0};
  // A point at or behind the camera, such as the far corners of a floor, lands
  // far away on that side and not at an undefined number.
  const double w = std::max(c.w, 1e-6);
  return math::double2{(0.5 + 0.5 * c.x / w) * s.w,
                       (0.5 - 0.5 * c.y / w) * s.h};
}

std::string doc_gizmo(Doc& d, int layer, double now) {
  if (!d.working_camera.on) return "";
  if (layer > 0 && (doc_word(d, layer, "kind") != "camera" ||
                    !doc_layer_active_at(d, layer, now)))
    return "";
  Stage& s = *d.stage;
  const DocCameraFrame f =
      doc_camera_frame_world(d, layer, now, (int)s.w, (int)s.h);
  std::string said;
  const math::mat4 P =
      s.desk.active ? s.desk.was : s.camera->getProjectionMatrix();
  for (const math::double3 p : {f.corners[0], f.corners[1], f.corners[2],
                                f.corners[3], f.frameCenter, f.eye}) {
    const math::double4 c =
        P * s.camera->getViewMatrix() * math::double4{p, 1.0};
    const math::double2 at = doc_seen(d, p);
    said += c.w <= 0.0
                ? "x x "
                : std::to_string(at.x) + " " + std::to_string(at.y) + " ";
  }
  return said;
}

double doc_point(Doc& d, int layer, double now) {
  if (!d.stage || !d.stage->camera) return 100.0;
  const bool isCam = doc_literal_word(d, layer, "kind") == "camera";
  const auto shown = d.on_stage.shown.find(layer);
  const bool is2d = !isCam && (shown != d.on_stage.shown.end()
                                   ? shown->second.space == 2
                                   : doc_literal_word(d, layer, "space") == "2d");
  math::double3 at;
  math::double3 right;
  if (isCam) {
    // Measure scale at the camera's visible world frameCenter (including
    // Z-target and lens shift) so behind-eye clamping never freezes cam_pan.
    const DocCameraFrame f = doc_camera_frame_world(
        d, layer, now, (int)d.stage->w, (int)d.stage->h);
    at = f.frameCenter;
    right = d.stage->camera->getModelMatrix().upperLeft()[0];
  } else {
    at = (doc_above(d, layer, now) *
          math::double4{doc_number(d, layer, "x", now, 0),
                        doc_number(d, layer, "y", now, 0),
                        doc_number(d, layer, "z", now, 0), 1.0})
             .xyz;
    if (is2d) {
      // Match doc_place: 2D layers live on the screen rig plane (z = 0) and
      // scale with d.camera.rig's FOV/ortho factor so screen-to-local deltas
      // stay exact.
      at.z = 0.0;
      at = (d.camera.rig * math::double4{at, 1.0}).xyz;
      right = d.camera.rig[0].xyz;
    } else {
      right = d.stage->camera->getModelMatrix().upperLeft()[0];
    }
  }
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
  // Compute the placed transform once and reuse for center, pivot, and oriented bounds.
  const math::mat4 place = doc_shown_at(d, layer, now);
  const math::double2 middle =
      doc_seen(d, (place * math::double4{0, 0, 0, 1}).xyz);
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
  const math::double2 pivot =
      doc_seen(d, (place * math::double4{anchor, 1.0}).xyz);
  // The last number is the depth of the layer in points, 0 for a flat layer.
  frame[5] = pivot.x, frame[6] = pivot.y,
  frame[7] = 2.0 * deep * size * std::fabs(sz) * point;
  // Always project the frame from `place` (the actual rendered transform) so
  // camera roll, 2D FOV rigScale, tall, roll, scripts, parents, and Each groups
  // never diverge from what is drawn on Stage.
  bool oriented = false;
  if (deep <= 1e-6f) {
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
    double around[128];
    const int n = doc_outline(d, layer, now, around);
    if (n > 2) {
      double x0 = around[0], x1 = x0, y0 = around[1], y1 = y0;
      for (int i = 1; i < n; ++i)
        x0 = std::min(x0, around[2 * i]), x1 = std::max(x1, around[2 * i]),
        y0 = std::min(y0, around[2 * i + 1]),
        y1 = std::max(y1, around[2 * i + 1]);
      frame[0] = 0.5 * (x0 + x1);
      frame[1] = 0.5 * (y0 + y1);
      frame[2] = x1 - x0;
      frame[3] = y1 - y0;
      frame[4] = 0.0;
    } else if (double box[4]; doc_covers(d, layer, now, box))
      frame[2] = box[2], frame[3] = box[3], frame[4] = 0.0;
  }
  return true;
}

namespace {

struct ProjPt {
  double x = 0.0, y = 0.0, vz = -1e30;
  bool ok = false;
};

double point_seg_dist2(double px, double py, double ax, double ay, double bx,
                       double by) {
  const double vx = bx - ax, vy = by - ay;
  const double len2 = vx * vx + vy * vy;
  if (len2 <= 1e-12) return (px - ax) * (px - ax) + (py - ay) * (py - ay);
  const double t =
      std::clamp(((px - ax) * vx + (py - ay) * vy) / len2, 0.0, 1.0);
  const double dx = px - (ax + t * vx), dy = py - (ay + t * vy);
  return dx * dx + dy * dy;
}

struct HitProbe {
  bool exact = false;
  bool slopHit = false;
  double vz = -1e30;
  double dist2 = 1e30;
};

void probe_triangles(const std::vector<ProjPt>& pts, const uint32_t* idx,
                     size_t idxCount, double x, double y, double slop,
                     HitProbe& res) {
  const double slop2 = slop * slop;
  for (size_t i = 0; i + 2 < idxCount; i += 3) {
    const uint32_t i0 = idx[i], i1 = idx[i + 1], i2 = idx[i + 2];
    if (i0 >= pts.size() || i1 >= pts.size() || i2 >= pts.size()) continue;
    const ProjPt& a = pts[i0];
    const ProjPt& b = pts[i1];
    const ProjPt& c = pts[i2];
    if (!a.ok || !b.ok || !c.ok) continue;
    const double loX = std::min({a.x, b.x, c.x}) - slop;
    const double hiX = std::max({a.x, b.x, c.x}) + slop;
    const double loY = std::min({a.y, b.y, c.y}) - slop;
    const double hiY = std::max({a.y, b.y, c.y}) + slop;
    if (x < loX || x > hiX || y < loY || y > hiY) continue;
    const double denom =
        (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y);
    if (std::fabs(denom) > 1e-9) {
      const double u =
          ((b.y - c.y) * (x - c.x) + (c.x - b.x) * (y - c.y)) / denom;
      const double v =
          ((c.y - a.y) * (x - c.x) + (a.x - c.x) * (y - c.y)) / denom;
      const double w = 1.0 - u - v;
      if (u >= -1e-6 && v >= -1e-6 && w >= -1e-6) {
        const double z = u * a.vz + v * b.vz + w * c.vz;
        if (!res.exact || z > res.vz) {
          res.exact = true;
          res.vz = z;
          res.dist2 = 0.0;
        }
        continue;
      }
    }
    if (!res.exact && slop > 0.0) {
      const double d2 = std::min({point_seg_dist2(x, y, a.x, a.y, b.x, b.y),
                                  point_seg_dist2(x, y, b.x, b.y, c.x, c.y),
                                  point_seg_dist2(x, y, c.x, c.y, a.x, a.y)});
      if (d2 <= slop2 && (!res.slopHit || d2 < res.dist2)) {
        res.slopHit = true;
        res.dist2 = d2;
        res.vz = (a.vz + b.vz + c.vz) / 3.0;
      }
    }
  }
}

}  // namespace

int doc_hits_at(Doc& d, double x, double y, double now, double slop, int* out,
                int room) {
  if (!d.stage || !d.stage->camera || !out || room <= 0) return 0;
  Stage& s = *d.stage;
  if (s.w <= 0 || s.h <= 0) return 0;
  const math::mat4 V = s.camera->getViewMatrix();
  const math::mat4 P =
      s.desk.active ? s.desk.was : s.camera->getProjectionMatrix();
  const double sw = (double)s.w, sh = (double)s.h;

  auto projectVerts = [&](const float3* verts, size_t n, const math::mat4& MV,
                          std::vector<ProjPt>& pts, double& minX, double& maxX,
                          double& minY, double& maxY) {
    pts.resize(n);
    minX = 1e30, minY = 1e30, maxX = -1e30, maxY = -1e30;
    for (size_t i = 0; i < n; ++i) {
      const math::double4 vp =
          MV * math::double4{verts[i].x, verts[i].y, verts[i].z, 1.0};
      const math::double4 c = P * vp;
      if (c.w <= 1e-6) {
        pts[i].ok = false;
        continue;
      }
      const double sx = (0.5 + 0.5 * c.x / c.w) * sw;
      const double sy = (0.5 - 0.5 * c.y / c.w) * sh;
      pts[i] = {sx, sy, vp.z, true};
      if (sx < minX) minX = sx;
      if (sx > maxX) maxX = sx;
      if (sy < minY) minY = sy;
      if (sy > maxY) maxY = sy;
    }
  };

  struct LayerHit {
    int id = 0;
    int order = 0;
    bool is2d = false;
    bool exact = false;
    double vz = -1e30;
    double dist2 = 1e30;
  };
  std::vector<LayerHit> hits;
  std::vector<ProjPt> pts;
  const std::vector<int> layers = doc_layers(d);
  static const uint32_t kQuadIdx[6] = {0, 1, 2, 0, 2, 3};
  static const uint32_t kBoxIdx[36] = {
      0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5, 0, 4, 5, 0, 5, 1,
      2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3};

  for (int idx = 0; idx < (int)layers.size(); ++idx) {
    const int layer = layers[(size_t)idx];
    const auto it = d.on_stage.shown.find(layer);
    if (it == d.on_stage.shown.end() || !it->second.in) continue;
    const DocShownLayer& t = it->second;
    if (t.environment || t.grains) continue;
    const std::string& kind = doc_literal_word(d, layer, "kind");
    if (kind == "camera" || kind == "light" || kind == "environment")
      continue;
    // Null containers are invisible parent placeholders and must not occlude child hits.
    if (kind == "shape" && doc_literal_word(d, layer, "shape") == "null")
      continue;

    const int copyCount = std::clamp(doc_members(d, layer), 1, 64);
    const bool singleStagger = copyCount == 1 && doc_staggered(d, layer, now);
    HitProbe res;
    for (int copyIdx = 0; copyIdx < copyCount; ++copyIdx) {
      const math::mat4 place =
          copyCount == 1
              ? doc_place(d, layer, now, 0, 0, singleStagger)
              : doc_place(d, layer, now, 0, copyIdx, true);
      const math::mat4 MV = V * place;
      double minX = 1e30, maxX = -1e30, minY = 1e30, maxY = -1e30;

      // Prefer exact triangulated meshes (extruded 3D shapes, cut text, 3D meshes).
      const Mesh* exactMesh =
          (t.drawn && t.drawn->cut && t.drawn->sheet &&
           !t.drawn->sheet->pos.empty() && !t.drawn->sheet->idx.empty())
              ? t.drawn->sheet
          : (t.shape && !t.shape->pos.empty() && !t.shape->idx.empty())
              ? t.shape
              : nullptr;
      const bool usedExactMesh = exactMesh && exactMesh->pos.size() <= 65536;
      bool handledVectorPath = false;
      if (usedExactMesh) {
        projectVerts(exactMesh->pos.data(), exactMesh->pos.size(), MV, pts, minX,
                     maxX, minY, maxY);
        if (x >= minX - slop && x <= maxX + slop && y >= minY - slop &&
            y <= maxY + slop) {
          probe_triangles(pts, exactMesh->idx.data(), exactMesh->idx.size(), x,
                          y, slop, res);
        }
      } else if (t.drawn && t.drawn->vector && t.drawn->shape &&
                 t.drawn->boxed.z <= 0.f && t.drawn->sheet &&
                 !t.drawn->sheet->pos.empty()) {
        // Exact curve-accurate ray-plane hit test for 2D continuous vector paths.
        projectVerts(t.drawn->sheet->pos.data(), t.drawn->sheet->pos.size(), MV,
                     pts, minX, maxX, minY, maxY);
        if (x >= minX - slop && x <= maxX + slop && y >= minY - slop &&
            y <= maxY + slop) {
          const math::mat4 M = P * MV;
          const double nx = 2.0 * x / sw - 1.0;
          const double ny = 1.0 - 2.0 * y / sh;
          const double a00 = M[0][0] - nx * M[0][3];
          const double a01 = M[1][0] - nx * M[1][3];
          const double a10 = M[0][1] - ny * M[0][3];
          const double a11 = M[1][1] - ny * M[1][3];
          const double b0 = nx * M[3][3] - M[3][0];
          const double b1 = ny * M[3][3] - M[3][1];
          const double det = a00 * a11 - a01 * a10;
          if (std::fabs(det) > 1e-12) {
            const double u = (b0 * a11 - b1 * a01) / det;
            const double v = (a00 * b1 - a10 * b0) / det;
            const math::double4 vp = MV * math::double4{u, v, 0.0, 1.0};
            const math::double4 clip = P * vp;
            if (clip.w > 1e-6) {
              // Convert screen slop (pixels) to local stage units via Jacobian.
              const double dnx = 2.0 / sw, dny = -2.0 / sh;
              const double du_dx = (dnx * clip.w * a11) / det;
              const double dv_dx = (-dnx * clip.w * a10) / det;
              const double du_dy = (-dny * clip.w * a01) / det;
              const double dv_dy = (dny * clip.w * a00) / det;
              const double localPerPx =
                  std::max(std::hypot(du_dx, dv_dx), std::hypot(du_dy, dv_dy));
              const float slopLocal =
                  (slop > 0.0 && std::isfinite(localPerPx) && localPerPx > 0.0)
                      ? (float)(slop * localPerPx)
                      : 0.f;
              bool exactHit = false;
              float dist2Local = 1e30f;
              if (vector_hit_test(t.drawn, (float)u, (float)v, slopLocal,
                                  exactHit, dist2Local)) {
                handledVectorPath = true;
                if (exactHit) {
                  if (!res.exact || vp.z > res.vz) {
                    res.exact = true;
                    res.vz = vp.z;
                    res.dist2 = 0.0;
                  }
                } else if (!res.exact && slop > 0.0 && dist2Local < 1e29f &&
                           localPerPx > 0.0) {
                  const double pxDist =
                      std::sqrt((double)dist2Local) / localPerPx;
                  if (pxDist <= slop &&
                      (!res.slopHit || pxDist * pxDist < res.dist2)) {
                    res.slopHit = true;
                    res.vz = vp.z;
                    res.dist2 = pxDist * pxDist;
                  }
                }
              }
            }
          }
        } else {
          handledVectorPath = true;
        }
      }
      if (!usedExactMesh && !handledVectorPath) {
        if (math::float4 b; t.drawn && t.drawn->read_bent(b) &&
                            t.drawn->sheet && !t.drawn->sheet->pos.empty()) {
          float3 quad{0.f};
          for (const float3& v : t.drawn->sheet->pos) quad = max(quad, abs(v));
          const float x0 = quad.x * (2.f * b.x - 1.f),
                      x1 = quad.x * (2.f * b.z - 1.f),
                      y0 = quad.y * (1.f - 2.f * b.w),
                      y1 = quad.y * (1.f - 2.f * b.y);
          const float3 qv[4] = {{x0, y0, 0.f},
                                {x1, y0, 0.f},
                                {x1, y1, 0.f},
                                {x0, y1, 0.f}};
          projectVerts(qv, 4, MV, pts, minX, maxX, minY, maxY);
          if (x >= minX - slop && x <= maxX + slop && y >= minY - slop &&
              y <= maxY + slop) {
            probe_triangles(pts, kQuadIdx, 6, x, y, slop, res);
          }
        } else if (const Mesh* sheet =
                       t.video ? t.video->sheet
                               : (t.drawn ? t.drawn->sheet : nullptr);
                   sheet && !sheet->pos.empty() && !sheet->idx.empty() &&
                   sheet->pos.size() <= 65536) {
          projectVerts(sheet->pos.data(), sheet->pos.size(), MV, pts, minX,
                       maxX, minY, maxY);
          if (x >= minX - slop && x <= maxX + slop && y >= minY - slop &&
              y <= maxY + slop) {
            probe_triangles(pts, sheet->idx.data(), sheet->idx.size(), x, y,
                            slop, res);
          }
        } else {
          float2 half{0.f};
          float deep = 0.f;
          if (doc_half(d, layer, &half, &deep)) {
            if (deep > 1e-6f) {
              float3 bv[8];
              for (int c = 0; c < 8; ++c)
                bv[c] = {c & 1 ? half.x : -half.x, c & 2 ? half.y : -half.y,
                         c & 4 ? deep : -deep};
              projectVerts(bv, 8, MV, pts, minX, maxX, minY, maxY);
              if (x >= minX - slop && x <= maxX + slop && y >= minY - slop &&
                  y <= maxY + slop) {
                probe_triangles(pts, kBoxIdx, 36, x, y, slop, res);
              }
            } else {
              const float3 qv[4] = {{-half.x, -half.y, 0.f},
                                    {half.x, -half.y, 0.f},
                                    {half.x, half.y, 0.f},
                                    {-half.x, half.y, 0.f}};
              projectVerts(qv, 4, MV, pts, minX, maxX, minY, maxY);
              if (x >= minX - slop && x <= maxX + slop && y >= minY - slop &&
                  y <= maxY + slop) {
                probe_triangles(pts, kQuadIdx, 6, x, y, slop, res);
              }
            }
          }
        }
      }
    }
    if (res.exact || res.slopHit) {
      hits.push_back({layer, idx, t.space == 2, res.exact, res.vz, res.dist2});
    }
  }

  // Match actual compositing order: exact hits over slop hits, 2D layers by
  // strict stacking order above depth-sorted 2.5D/3D layers, and 2.5D/3D by vz.
  std::sort(hits.begin(), hits.end(), [](const LayerHit& a, const LayerHit& b) {
    if (a.exact != b.exact) return a.exact;
    if (!a.exact) {
      const long long da =
          std::isfinite(a.dist2) ? std::llround(a.dist2 * 1e6) : LLONG_MAX;
      const long long db =
          std::isfinite(b.dist2) ? std::llround(b.dist2 * 1e6) : LLONG_MAX;
      if (da != db) return da < db;
    }
    if (a.is2d && b.is2d) return a.order > b.order;
    if (a.is2d != b.is2d) {
      // A 2D layer stacked above a 3D layer always composites in front of it.
      return a.is2d ? (a.order > b.order) : !(b.order > a.order);
    }
    const long long za =
        std::isfinite(a.vz) ? std::llround(a.vz * 1e3) : LLONG_MIN;
    const long long zb =
        std::isfinite(b.vz) ? std::llround(b.vz * 1e3) : LLONG_MIN;
    if (za != zb) return za > zb;
    return a.order > b.order;
  });

  const int n = std::min((int)hits.size(), room);
  for (int i = 0; i < n; ++i) out[i] = hits[(size_t)i].id;
  return n;
}

int doc_shows(Doc& d, int layer, const char* name, double at, double* is) {
  return doc_value(d, layer, name, at, is) ? 1 : 0;
}

}  // namespace motolii
