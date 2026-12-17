#include "document/evaluate/bodies.h"

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <memory>
#include <set>
#include <string>
#include <tuple>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "community/jolt/rigid_bodies.h"
#include "document/cards.h"
#include "document/document.h"
#include "document/edit/fx_put.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/passes/evaluate_shape.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/kept_frames.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/expressions.h"
#include "document/scripts/scripts.h"
#include "media/video/video_cv.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_extrude.h"
#include "stage/canvas/image_pixels.h"

namespace motolii {

namespace math = filament::math;

namespace {
// How many pixels of the project a metre is (bodies.h).
constexpr double kPixelsAMetre = 100.0;
// What a frame keeps of each body: x, y, z, rz, rx, ry, vx, vy, vz, omega,
// impact, contact_x, contact_y (metres, radians, m/s, rad/s).
constexpr size_t kKept = 13;

// The plane a layer's copies are laid in: where a copy's offset (ScriptCopy's
// x and y) counts from, before the layer's own size. doc_place puts a copy at
//   above * position * rotation * offset * size * (about the copy's middle).
struct BodyPlane {
  math::mat4 to_world, to_plane;
  // The layer's size across and up, and the world's length of one unit of
  // the plane each way, plus base Euler angles in radians.
  double size_x = 1, size_y = 1, tall = 1, wide = 1, high = 1, turn = 0,
         rot_x = 0, rot_y = 0;
};
BodyPlane doc_body_plane(Doc& d, int layer, double at) {
  math::float2 half{0.5f};
  float deep = 0.f;
  doc_anchor_half(d, layer, &half, &deep);
  const math::double3 anchor = doc_anchor(d, layer, at, half, deep);
  const auto never_zero = [](double v) {
    return std::fabs(v) < 1e-9 ? 1e-9 : v;
  };
  BodyPlane p;
  const double size = doc_literal(d, layer, "size", at, 1);
  p.size_x = never_zero(size * doc_literal(d, layer, "scale_x", at, 1));
  p.size_y = never_zero(size * doc_literal(d, layer, "scale_y", at, 1));
  p.tall = never_zero(doc_literal(d, layer, "tall", at, 1));
  // The layer's own place, before the camera, with its size and anchor taken
  // off again.
  p.to_world = doc_place(d, layer, at, 1) * math::mat4::translation(anchor) *
               math::mat4::scaling(math::double3{
                   1.0 / p.size_x, 1.0 / (p.size_y * p.tall), 1.0});
  p.to_plane = inverse(p.to_world);
  p.wide = never_zero(length(p.to_world[0].xyz));
  p.high = never_zero(length(p.to_world[1].xyz));
  p.turn = std::atan2(p.to_world[0].y, p.to_world[0].x);
  p.rot_x = doc_literal(d, layer, "rotate_x", at, 0.0) * kTau / 360.0;
  p.rot_y = doc_literal(d, layer, "rotate_y", at, 0.0) * kTau / 360.0;
  return p;
}

// One copy's box in its layer's own units, at size 1: the point it turns
// about (doc_place), half its size, and how far its middle lies above that
// point. A letter is as wide as the letter and as tall as the text's ink; a
// line as wide and tall as the line; anything else is the whole layer.
struct BodyBox {
  double about_x = 0, about_y = 0, half_wide = 0, half_high = 0, above = 0;
};
BodyBox doc_body_box(Doc& d, int layer, int copy) {
  math::float2 half{0.5f};
  doc_half(d, layer, &half);
  BodyBox b;
  b.half_wide = half.x, b.half_high = half.y;
  const auto shown = d.on_stage.shown.find(layer);
  if (shown == d.on_stage.shown.end() || !shown->second.drawn) return b;
  const auto& drawn = *shown->second.drawn;
  if (copy < 0 || (size_t)copy >= drawn.letters.size()) return b;
  const math::float2 cut = drawn.letters[(size_t)copy];
  if ((size_t)copy < drawn.contourOffsets.size() &&
      (size_t)copy < drawn.contourYBounds.size()) {
    const double stripHalfX =
        0.5 * (double)drawn.sheetHigh * (double)drawn.wideBy;
    const math::double3 cShift = doc_contour_shift(d, layer, copy);
    b.about_x = doc_letter_middle(d, layer, copy) + cShift.x;
    b.about_y = doc_line_middle(d, layer, copy) + cShift.y;
    b.half_wide = (double)(cut.y - cut.x) * stripHalfX;
    const math::float2 yb = drawn.contourYBounds[(size_t)copy];
    b.half_high = 0.5 * (double)(yb.y - yb.x) * (double)drawn.sheetHigh;
    return b;
  }
  b.about_x = doc_letter_middle(d, layer, copy);
  b.about_y = doc_line_middle(d, layer, copy);
  if (!drawn.lettersDown) {
    b.half_wide = (double)(cut.y - cut.x) * half.x;
    return b;
  }
  if ((size_t)copy < drawn.boxes.size())
    b.half_wide = (double)drawn.boxes[(size_t)copy].y * half.x;
  b.half_high = (double)(cut.y - cut.x) * half.y;
  b.above = (1.0 - (double)cut.x - (double)cut.y) * half.y - b.about_y;
  return b;
}

// Whether the layer is active at `at`, honoring ancestor group trim/visibility.
bool doc_body_layer_on(Doc& d, int layer, double at) {
  return doc_layer_active_at(d, layer, at);
}

// Finds the layers that have bodies: those whose expressions say a mass for
// any copy where the layer starts. Returns false when they are the same
// layers and counts as before.
bool doc_bodies_found(Doc& d) {
  DocSolver::Bodies& b = d.solver.bodies;
  std::vector<std::pair<int, int>> layers;
  for (const auto& [layer, shown] : d.on_stage.shown) {
    if (layer <= 0) continue;
    const int n = doc_members(d, layer);
    const std::vector<ScriptCopy> laid = doc_copies_laid(
        d, layer, n, std::max(0.0, doc_literal(d, layer, "start", 0, 0)));
    if (std::any_of(laid.begin(), laid.end(),
                    [](const ScriptCopy& c) { return c.mass >= 0; }))
      layers.emplace_back(layer, n);
  }
  std::sort(layers.begin(), layers.end());
  if (layers == b.layers) return false;
  b.layers = std::move(layers), b.first.clear();
  size_t at = 0;
  for (const auto& [layer, n] : b.layers) b.first[layer] = at, at += (size_t)n;
  return true;
}

// Returns the frame of the bodies at time `t`, kKept numbers a body, making
// the frames not yet kept. Returns nullptr when there is none to show.
const std::vector<double>* doc_bodies(Doc& d, double t) {
  DocSolver::Bodies& b = d.solver.bodies;
  DocSolver::RelatedKept& k = b.kept;
  DocKeptTells tells{d, k};
  const auto known = [&]() -> const std::vector<double>* {
    return k.frames.empty()
               ? nullptr
               : &k.frames[std::min((size_t)std::max(0.0, std::round(t * 60.0)),
                                    k.frames.size() - 1)];
  };
  if (b.walking || doc_kept_stands(d, k, t)) return known();
  struct Walking {
    bool& on;
    explicit Walking(bool& on) : on(on) { on = true; }
    ~Walking() { on = false; }
  } walking(b.walking);
  if (k.solves < 0) {
    k.solves = 1;
    // Frames kept for other bodies are of no use.
    if (doc_bodies_found(d) || !b.jolt)
      k.frames.clear(), k.told.clear(), k.sure = k.fresh = 0;
  }
  if (b.layers.empty()) return nullptr;
  if (!b.jolt) b.jolt = std::make_shared<RigidBodies>(), b.at = -1;
  // Camera-independent world metre scale derived directly from comp height
  // (2.0 stage units == comp height pixels) so zoom/camera/layer order never
  // alters physics scale.
  b.metre = kPixelsAMetre * (2.0 / std::max(1.0, doc_comp_high(d)));
  // Cache vector silhouette decompositions per (layer, copy, deformation hash)
  // so static shapes decompose once while keyframed path deformations (bloat,
  // zigzag, rough, offset, round) update Jolt colliders live at every frame.
  std::map<std::tuple<int, int, uint64_t>, std::vector<std::vector<math::float2>>>
      silhouetteCache;
  // Previous frame's per-polygon centroids (in body-local metres) for kinematic
  // sketch/contour bodies so independently moving sub-shapes impart real
  // surface velocity via Jolt ContactSettings::mRelativeLinearSurfaceVelocity.
  std::map<std::pair<int, int>, std::vector<std::pair<float, float>>>
      prevPolyCentroids;
  std::vector<RigidBodyTold> told;
  const auto tell = [&](size_t f) {
    const double at = (double)f / 60.0;
    std::set<int>* const outer = d.solver.reading;
    if (!f) k.reads.clear(), d.solver.reading = &k.reads;
    told.clear();
    uint64_t h = kFnv1aOffset;
    const auto mix_d = [&](double v) {
      // Canonicalize -0.0 and NaN so identical states produce identical hashes.
      const double c = std::isnan(v) ? 0x7ff8000000000000 : (v == 0.0 ? 0.0 : v);
      uint64_t bits = 0;
      if (std::isnan(v))
        bits = 0x7ff8000000000000ull;
      else
        std::memcpy(&bits, &c, sizeof bits);
      h = fnv1a64(&bits, sizeof bits, h);
    };
    for (const auto& [layer, n] : b.layers) {
      const BodyPlane plane = doc_body_plane(d, layer, at);
      const std::vector<ScriptCopy> laid = doc_copies_laid(d, layer, n, at);
      const bool on = doc_body_layer_on(d, layer, at);
      // Sample path deformation state once per layer at time `at`.
      const auto shownIt = d.on_stage.shown.find(layer);
      const Canvas2D* drawn =
          shownIt != d.on_stage.shown.end() ? shownIt->second.drawn : nullptr;
      PathDeform deform;
      uint64_t deformHash = 0;
      if (drawn && !drawn->cut && !drawn->plain.empty() &&
          !drawn->plainAt.empty()) {
        deform = doc_path_deform(d, layer, at);
        uint64_t dh = kFnv1aOffset;
        const auto mix_f = [&](float v) {
          const int32_t q = (int32_t)std::lround((double)v * 1000.0);
          dh = fnv1a64(&q, sizeof q, dh);
        };
        for (float v : {deform.round, deform.bloat, deform.zigzag,
                        deform.ridges, deform.smooth, deform.offset})
          mix_f(v);
        for (const PathOpStep& st : deform.steps) {
          dh = fnv1a64(&st.kind, sizeof st.kind, dh);
          mix_f(st.a), mix_f(st.b), mix_f(st.c);
        }
        deformHash = dh;
      }
      for (int i = 0; i < n; ++i) {
        const ScriptCopy c =
            (size_t)i < laid.size() ? laid[(size_t)i] : ScriptCopy{};
        const BodyBox box = doc_body_box(d, layer, i);
        const math::double4 point =
            plane.to_world * math::double4{c.x + plane.size_x * box.about_x,
                                           c.y + plane.size_y * box.about_y,
                                           c.z, 1.0};
        const bool is3d = c.physics_3d || c.z != 0.0 || plane.rot_x != 0.0 ||
                          plane.rot_y != 0.0 || c.rotate_x != 0.0 ||
                          c.rotate_y != 0.0 || c.force_z != 0.0 ||
                          c.impulse_z != 0.0 || c.torque_x != 0.0 ||
                          c.torque_y != 0.0 || !std::isnan(c.vel_z);
        const double sx = std::max(std::fabs(c.size * c.scale_x), 1e-4);
        const double sy = std::max(std::fabs(c.size * c.scale_y), 1e-4);
        const double sz = std::max(std::fabs(c.size * c.scale_z), 1e-4);
        RigidBodyTold body;
        body.present =
            on && c.mass >= 0 && box.half_wide > 0 && box.half_high > 0;
        body.half_wide =
            box.half_wide * sx * std::fabs(plane.size_x) * plane.wide / b.metre;
        body.half_high = box.half_high * sy *
                         std::fabs(plane.size_y * plane.tall) * plane.high /
                         b.metre;
        body.half_deep =
            std::min(body.half_wide, body.half_high) * (sz / std::min(sx, sy));
        body.middle_y =
            box.above * sy * plane.size_y * plane.tall * plane.high / b.metre;
        body.x = point.x / b.metre, body.y = point.y / b.metre,
        body.z = point.z / b.metre;
        body.turn = plane.turn + c.rotate * kTau / 360.0;
        body.rot_x = plane.rot_x + c.rotate_x * kTau / 360.0;
        body.rot_y = plane.rot_y + c.rotate_y * kTau / 360.0;
        body.mass = std::max(0.0, c.mass);
        body.gravity_factor = c.gravity_factor;
        body.restitution = c.restitution, body.friction = c.friction;
        body.linear_damping = c.linear_damping;
        body.angular_damping = c.angular_damping;
        body.force_x = c.force_x, body.force_y = c.force_y,
        body.force_z = c.force_z;
        body.impulse_x = c.impulse_x, body.impulse_y = c.impulse_y,
        body.impulse_z = c.impulse_z;
        body.torque_x = c.torque_x, body.torque_y = c.torque_y,
        body.torque_z = c.torque_z;
        body.vel_x = c.vel_x, body.vel_y = c.vel_y, body.vel_z = c.vel_z;
        body.inherit_vel = c.inherit_vel;
        body.shape = c.physics_shape;
        body.allow_3d = is3d;
        // Preserve true concave vector silhouettes for shapes, text glyphs,
        // live p5.js vector sketches, and OpenCV-traced images instead of
        // flattening them to bounding boxes (unless user chose box).
        if (body.present && (body.shape == 0 || body.shape == 4)) {
          const double scaleX = sx * plane.size_x * plane.wide / b.metre;
          const double scaleY =
              sy * plane.size_y * plane.tall * plane.high / b.metre;
          auto push_scaled_polys =
              [&](const std::vector<std::vector<math::float2>>& polys) {
                body.polygons.reserve(polys.size());
                for (const auto& poly : polys) {
                  std::vector<std::pair<float, float>> scaled;
                  scaled.reserve(poly.size());
                  for (const math::float2& pt : poly)
                    scaled.emplace_back((float)(pt.x * scaleX),
                                        (float)(pt.y * scaleY));
                  body.polygons.push_back(std::move(scaled));
                }
              };
          if (drawn && (drawn->outline || drawn->shape)) {
            const auto key = std::make_tuple(layer, i, deformHash);
            auto it = silhouetteCache.find(key);
            if (it == silhouetteCache.end()) {
              std::vector<std::vector<math::float2>> polys;
              const int copyIdx = (size_t)i < drawn->letters.size() ? i : -1;
              canvas_silhouette_polygons_bent(drawn, copyIdx, (float)box.about_x,
                                              (float)box.about_y, deform, polys);
              it = silhouetteCache.emplace(key, std::move(polys)).first;
            }
            push_scaled_polys(it->second);
          } else if (drawn && drawn->sketch) {
            std::vector<std::vector<math::float2>> polys;
            canvas_sketch_polygons(const_cast<Canvas2D*>(drawn), (int)f, at,
                                   (float)box.about_x, (float)box.about_y,
                                   polys);
            push_scaled_polys(polys);
          } else if (doc_word(d, layer, "kind") == "image") {
            const std::string file = doc_word(d, layer, "file");
            if (auto pic = image_pixels(file);
                pic && !pic->rgba.empty() && pic->w > 0 && pic->h > 0) {
              const auto key = std::make_tuple(layer, i, 0x4356434Full);
              auto it = silhouetteCache.find(key);
              if (it == silhouetteCache.end()) {
                const int pw = pic->bufW > 0 ? pic->bufW : pic->w;
                const int ph = pic->bufH > 0 ? pic->bufH : pic->h;
                const CvContoursResult traced =
                    cv_trace_contours(pic->rgba.data(), pw, ph, 0.45, 0.006);
                std::vector<std::vector<math::float2>> polys;
                canvas_contours_to_polygons(
                    traced.contours, (float)box.half_wide, (float)box.half_high,
                    (float)box.about_x, (float)box.about_y, polys);
                it = silhouetteCache.emplace(key, std::move(polys)).first;
              }
              push_scaled_polys(it->second);
            }
          }
          // For kinematic multi-polygon bodies (e.g. p5.js sketches with
          // independently moving shapes), compute residual per-polygon
          // velocities so Jolt ContactListener transfers local motion too.
          if (body.mass <= 0.0 && !body.polygons.empty()) {
            std::vector<std::pair<float, float>> curC;
            curC.reserve(body.polygons.size());
            double netX = 0.0, netY = 0.0;
            size_t totalPts = 0;
            for (const auto& poly : body.polygons) {
              double px = 0.0, py = 0.0;
              for (const auto& [x, y] : poly)
                px += x, py += y, netX += x, netY += y, ++totalPts;
              const double inv = poly.empty() ? 0.0 : 1.0 / (double)poly.size();
              curC.emplace_back((float)(px * inv), (float)(py * inv));
            }
            const float avgX =
                totalPts ? (float)(netX / (double)totalPts) : 0.f;
            const float avgY =
                totalPts ? (float)(netY / (double)totalPts) : 0.f;
            const auto pk = std::make_pair(layer, i);
            auto prevIt = prevPolyCentroids.find(pk);
            if (f > 0 && prevIt != prevPolyCentroids.end() &&
                !prevIt->second.empty() && body.polygons.size() > 1) {
              double pNetX = 0.0, pNetY = 0.0;
              for (const auto& [x, y] : prevIt->second) pNetX += x, pNetY += y;
              const float pAvgX = (float)(pNetX / (double)prevIt->second.size());
              const float pAvgY = (float)(pNetY / (double)prevIt->second.size());
              const float netVx = (avgX - pAvgX) * 60.f;
              const float netVy = (avgY - pAvgY) * 60.f;
              body.poly_velocities.reserve(curC.size());
              for (const auto& [cx, cy] : curC) {
                float bestD2 = 0.25f;  // max 0.5m match radius per 1/60s step
                float vx = 0.f, vy = 0.f;
                for (const auto& [ox, oy] : prevIt->second) {
                  const float dx = cx - ox, dy = cy - oy;
                  const float d2 = dx * dx + dy * dy;
                  if (d2 < bestD2) {
                    bestD2 = d2;
                    vx = dx * 60.f - netVx;
                    vy = dy * 60.f - netVy;
                  }
                }
                body.poly_velocities.emplace_back(vx, vy);
              }
            }
            prevPolyCentroids[pk] = std::move(curC);
          }
        }
        told.push_back(body);
        h = fnv1a64_mix(h, (uint8_t)body.present);
        for (double v :
             {body.half_wide,       body.half_high,      body.half_deep,
              body.middle_y,        body.x,              body.y,
              body.z,               body.turn,           body.rot_x,
              body.rot_y,           body.mass,           body.gravity_factor,
              body.restitution,     body.friction,       body.linear_damping,
              body.angular_damping, body.force_x,        body.force_y,
              body.force_z,         body.impulse_x,      body.impulse_y,
              body.impulse_z,       body.torque_x,       body.torque_y,
              body.torque_z,        body.vel_x,          body.vel_y,
              body.vel_z,           body.inherit_vel})
          mix_d(v);
        h = fnv1a64(&body.shape, sizeof body.shape, h);
        h = fnv1a64_mix(h, (uint8_t)body.allow_3d);
        const size_t pCount = body.polygons.size();
        h = fnv1a64(&pCount, sizeof pCount, h);
        for (const auto& poly : body.polygons)
          for (const auto& [px, py] : poly) mix_d(px), mix_d(py);
      }
    }
    d.solver.reading = outer;
    char key[17];
    std::snprintf(key, sizeof key, "%016llx", (unsigned long long)h);
    return std::string(key, 16);
  };
  const auto make = [&](const std::string&, size_t f) {
    // The first frame is every body where its layer puts it. Any other is one
    // step on from the frame before, from Jolt's state as it was kept then.
    if (!f)
      b.jolt->begin(told);
    else {
      if (b.at != (long)f - 1) b.jolt->restore(b.states[f - 1]);
      b.jolt->step(told);
    }
    b.at = (long)f;
    b.states.resize(std::max(b.states.size(), f + 1));
    b.states[f] = b.jolt->state();
    std::vector<double> next;
    for (const RigidBodyPlace& p : b.jolt->places())
      next.insert(next.end(),
                  {p.x, p.y, p.z, p.turn, p.rot_x, p.rot_y, p.vx, p.vy, p.vz,
                   p.omega, p.impact, p.contact_x, p.contact_y});
    return next;
  };
  doc_kept_walk(d, k, t, tell, make);
  return known();
}
}  // namespace

void doc_body_over(Doc& d, int layer, int copy, double said, ScriptCopy& c) {
  const std::vector<double>* const frame = doc_bodies(d, said);
  const DocSolver::Bodies& b = d.solver.bodies;
  const auto first = b.first.find(layer);
  if (!frame || first == b.first.end() ||
      (first->second + (size_t)copy + 1) * kKept > frame->size() ||
      !doc_body_layer_on(d, layer, said))
    return;
  const double* const is = &(*frame)[(first->second + (size_t)copy) * kKept];
  const BodyPlane plane = doc_body_plane(d, layer, said);
  const BodyBox box = doc_body_box(d, layer, copy);
  const math::double4 point =
      plane.to_plane *
      math::double4{is[0] * b.metre, is[1] * b.metre, is[2] * b.metre, 1.0};
  c.x = point.x - plane.size_x * box.about_x;
  c.y = point.y - plane.size_y * box.about_y;
  c.z = point.z;
  c.rotate = (is[3] - plane.turn) * 360.0 / kTau;
  c.rotate_x = (is[4] - plane.rot_x) * 360.0 / kTau;
  c.rotate_y = (is[5] - plane.rot_y) * 360.0 / kTau;
}

DocBodyTelemetry doc_body_telemetry(Doc& d, int layer, int copy, double said) {
  DocBodyTelemetry out;
  if (layer <= 0 || copy < 0) return out;
  const std::vector<double>* const frame = doc_bodies(d, said);
  const DocSolver::Bodies& b = d.solver.bodies;
  const auto first = b.first.find(layer);
  if (!frame || first == b.first.end() ||
      (first->second + (size_t)copy + 1) * kKept > frame->size() ||
      !doc_body_layer_on(d, layer, said))
    return out;
  const double* const is = &(*frame)[(first->second + (size_t)copy) * kKept];
  out.valid = true;
  out.x = is[0] * b.metre;
  out.y = is[1] * b.metre;
  out.z = is[2] * b.metre;
  out.rotate = is[3] * 360.0 / kTau;
  out.rotate_x = is[4] * 360.0 / kTau;
  out.rotate_y = is[5] * 360.0 / kTau;
  out.vx = is[6] * b.metre;
  out.vy = is[7] * b.metre;
  out.vz = is[8] * b.metre;
  out.omega = is[9] * 360.0 / kTau;
  out.impact = is[10];
  out.contact_x = is[11] * b.metre;
  out.contact_y = is[12] * b.metre;
  return out;
}

bool doc_bake_bodies(Doc& d, int layer) {
  if (layer <= 0) return false;
  // Force full deterministic simulation across the whole span regardless of the
  // live preview frame-time budget.
  const DocExact exact(d);
  std::vector<int> targets;
  if (doc_group_is_each(d, layer)) {
    for (const int t : doc_laid(d)) {
      if (t == layer || doc_group_is_each(d, t)) continue;
      const std::vector<int> groups = doc_each_groups_for(d, t);
      if (std::find(groups.begin(), groups.end(), layer) != groups.end())
        targets.push_back(t);
    }
  } else {
    targets.push_back(layer);
  }
  if (targets.empty()) return d.error = "no physics bodies to bake", false;

  const double raw_fps = doc_number(d, 0, "frame_rate", 0, 60.0);
  const double fps = raw_fps > 0.0 ? raw_fps : 60.0;
  const double dt = 1.0 / fps;
  struct Sample {
    double at = 0;
    double x = 0, y = 0, z = 0, rz = 0, rx = 0, ry = 0;
  };
  struct BakedLayer {
    int id = 0;
    bool has3d = false;
    std::vector<Sample> samples;
  };
  std::vector<BakedLayer> baked;
  for (const int t : targets) {
    if (doc_members(d, t) != 1) continue;
    double start = std::max(0.0, doc_literal(d, t, "start", 0, 0));
    double lasts = doc_lasts(d, t);
    if (!doc_group_active_span(d, t, start, lasts)) continue;
    const double end = start + lasts;
    const int steps = std::clamp((int)std::ceil(lasts * fps) + 1, 1, 36000);
    const std::vector<int> eachGroups = doc_each_groups_for(d, t);
    BakedLayer bl;
    bl.id = t;
    for (int i = 0; i < steps; ++i) {
      const double at = std::min(end, start + (double)i * dt);
      const DocBodyTelemetry tel = doc_body_telemetry(d, t, 0, at);
      if (!tel.valid) continue;
      // Map simulated world pose back into local space using `doc_above`
      // (covers full parent chain + 2D/3D space) and compensate any remaining
      // Each-group positional/rotational offsets.
      const math::mat4 above = doc_above(d, t, at, 1);
      const math::double4 loc =
          inverse(above) * math::double4{tel.x, tel.y, tel.z, 1.0};
      const double aboveTurn =
          std::atan2(above[0].y, above[0].x) * 360.0 / kTau;
      double eachX = 0.0, eachY = 0.0, eachZ = 0.0;
      double eachRz = 0.0, eachRx = 0.0, eachRy = 0.0;
      for (int g : eachGroups) {
        const EvalCtx gctx = doc_each_eval_ctx(d, g, t, at);
        eachX += doc_number(d, g, "x", gctx, 0.0);
        eachY += doc_number(d, g, "y", gctx, 0.0);
        eachZ += doc_number(d, g, "z", gctx, 0.0);
        eachRz += doc_number(d, g, "rotate", gctx, 0.0);
        eachRx += doc_number(d, g, "rotate_x", gctx, 0.0);
        eachRy += doc_number(d, g, "rotate_y", gctx, 0.0);
      }
      Sample s;
      s.at = at;
      s.x = loc.x - eachX;
      s.y = loc.y - eachY;
      s.z = loc.z - eachZ;
      s.rz = tel.rotate - aboveTurn - eachRz;
      s.rx = tel.rotate_x - eachRx;
      s.ry = tel.rotate_y - eachRy;
      if (std::fabs(s.z) > 1e-6 || std::fabs(s.rx) > 1e-6 ||
          std::fabs(s.ry) > 1e-6)
        bl.has3d = true;
      bl.samples.push_back(s);
    }
    if (!bl.samples.empty()) baked.push_back(std::move(bl));
  }
  if (baked.empty())
    return d.error = "no simulated physics frames to bake", false;

  doc_act(d);
  for (const BakedLayer& bl : baked) {
    // Clear pre-existing keyframes on baked axes so old keys outside the baked
    // span do not fight the baked trajectory.
    const char* clearProps[] = {"x", "y", "rotate", "z", "rotate_x",
                                "rotate_y"};
    const int nClear = bl.has3d ? 6 : 3;
    for (int k = 0; k < nClear; ++k) {
      doc_rows(d, sqlite3_mprintf(
                      "delete from keyframe where layer = %d and name = %Q",
                      bl.id, clearProps[k]));
    }
    for (const Sample& s : bl.samples) {
      doc_key(d, bl.id, "x", s.at, s.x);
      doc_key(d, bl.id, "y", s.at, s.y);
      doc_key(d, bl.id, "rotate", s.at, s.rz);
      if (bl.has3d) {
        doc_key(d, bl.id, "z", s.at, s.z);
        doc_key(d, bl.id, "rotate_x", s.at, s.rx);
        doc_key(d, bl.id, "rotate_y", s.at, s.ry);
      }
    }
  }
  // Mute rigid_body on `layer`, every baked target, and every owning Each group
  // (checking both `fx` list and `script` property) so baked keyframes take
  // over without re-simulating; undo restores live physics.
  std::set<int> muteHosts{layer};
  for (const BakedLayer& bl : baked) {
    muteHosts.insert(bl.id);
    for (int g : doc_each_groups_for(d, bl.id)) muteHosts.insert(g);
  }
  for (int host : muteHosts) {
    const std::string offStr = ";" + doc_word(d, host, "fx_off") + ";";
    for (const std::string& entry : doc_fx_list(d, host, true)) {
      if (entry.find("rigid_body") == std::string::npos) continue;
      const std::string title = doc_fx_title(entry);
      if (!title.empty() &&
          offStr.find(";" + title + ";") == std::string::npos)
        doc_fx_eye(d, host, title.c_str());
    }
    if (doc_word(d, host, "script").find("rigid_body") != std::string::npos) {
      doc_say(d, host, "script", "");
    }
  }
  return doc_acted(d);
}

}  // namespace motolii
