// Camera viewpoints, target interpolation, world frames, and multi-camera blending.
#include "document/evaluate/camera.h"

#include <math/mat3.h>
#include <math/mat4.h>
#include <math/quat.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <numeric>
#include <string>
#include <vector>

#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"

namespace motolii {

namespace math = filament::math;

namespace {

math::double3 target_layer_center(Doc& d, int camera, int target_id,
                                  double now) {
  thread_local int depth = 0;
  if (depth >= 4 || target_id <= 0 || target_id == camera ||
      doc_word(d, target_id, "kind").empty())
    return math::double3{0.0};
  struct Guard {
    int& n;
    explicit Guard(int& v) : n(v) { ++n; }
    ~Guard() { --n; }
  } guard(depth);
  return (doc_place(d, target_id, now) * math::double4{0, 0, 0, 1}).xyz;
}

DocKeys resolved_target_keys(Doc& d, int camera) {
  DocKeys k = doc_keys_of(d, camera, "target");
  if (k.at.empty()) return k;
  const bool shifted = d.held.bar_from_start.count(camera) != 0 &&
                       std::fabs(d.held.bar_shift) > 1e-12;
  const auto mvIt = d.held.key_moves.find(camera);
  const bool hasMoves =
      mvIt != d.held.key_moves.end() &&
      std::any_of(mvIt->second.begin(), mvIt->second.end(), [](const auto& m) {
        return m.property.empty() || m.property == "target";
      });
  if (!shifted && !hasMoves) return k;
  if (shifted)
    for (double& t : k.at) t = std::max(0.0, t + d.held.bar_shift);
  if (hasMoves) {
    for (const auto& m : mvIt->second) {
      if (!m.property.empty() && m.property != "target") continue;
      for (double& t : k.at)
        if (std::fabs(t - m.from) <= 1e-4) {
          t = std::max(0.0, m.to);
          break;
        }
    }
  }
  std::vector<size_t> idx(k.at.size());
  std::iota(idx.begin(), idx.end(), 0);
  std::stable_sort(idx.begin(), idx.end(),
                   [&](size_t a, size_t b) { return k.at[a] < k.at[b]; });
  DocKeys sorted;
  sorted.at.reserve(idx.size());
  sorted.value.reserve(idx.size());
  sorted.interp.reserve(idx.size());
  sorted.own.reserve(idx.size());
  for (size_t i : idx) {
    sorted.at.push_back(k.at[i]);
    sorted.value.push_back(k.value[i]);
    sorted.interp.push_back(k.interp[i]);
    sorted.own.push_back(k.own[i]);
  }
  return sorted;
}

struct TargetSegmentEval {
  int a_id = 0, b_id = 0;
  double t_a = 0.0, t_b = 0.0, eased = 0.0;
  bool transitioning = false;
};

TargetSegmentEval eval_target_segment(Doc& d, int camera, double now) {
  TargetSegmentEval seg;
  const auto single = [&](double v) {
    seg.a_id = seg.b_id = (int)std::llround(v);
    return seg;
  };
  if (const auto* tr = d.held.tried_for(camera)) {
    if (const auto tried = tr->find("target"); tried != tr->end())
      return single(tried->second);
  }
  const DocKeys k = resolved_target_keys(d, camera);
  if (k.at.empty()) return seg;
  const double at = doc_stepped(d, camera, k, now);
  if (!std::isfinite(at) || k.at.size() == 1 || at <= k.at.front())
    return single(k.value.front());
  if (at >= k.at.back()) return single(k.value.back());
  const auto upper = std::upper_bound(k.at.begin(), k.at.end(), at);
  if (upper == k.at.begin() || upper == k.at.end())
    return single(upper == k.at.begin() ? k.value.front() : k.value.back());
  const size_t i = (size_t)(upper - k.at.begin()) - 1;
  seg.a_id = (int)std::llround(k.value[i]);
  seg.b_id = (int)std::llround(k.value[i + 1]);
  seg.t_a = k.at[i];
  seg.t_b = k.at[i + 1];
  if (seg.a_id == seg.b_id) return seg;
  const double span = seg.t_b - seg.t_a;
  const double u = span > 0.0 ? (at - seg.t_a) / span : 1.0;
  seg.eased = k.own[i].empty()
                  ? interp_ease(k.interp[i], u)
                  : doc_went_by(d, k.own[i], u, at - seg.t_a, span, 0.0, 1.0);
  seg.transitioning = (k.interp[i].kind != Interp::Hold || !k.own[i].empty());
  return seg;
}

math::double3 camera_own_world_pos(Doc& d, int camera, double now) {
  math::double3 p =
      (doc_above(d, camera, now) *
       math::double4{doc_position(d, camera, now), 1.0})
          .xyz;
  for (int g : doc_each_groups_for(d, camera)) {
    if (!doc_layer_active_at(d, g, now)) continue;
    const EvalCtx gctx{now, 0, 1};
    p += math::double3{doc_number(d, g, "x", gctx, 0.0),
                       doc_number(d, g, "y", gctx, 0.0),
                       doc_number(d, g, "z", gctx, 0.0)};
  }
  return p;
}

bool camera_has_numeric(Doc& d, int camera, const char* name) {
  if (const auto* tr = d.held.tried_for(camera); tr && tr->count(name))
    return true;
  const core::Property* p = doc_core_prop(d, camera, std::string_view(name));
  return p && p->hasNumeric;
}

// Legacy projects using focal_length/projection without perspective keep legacy math.
bool camera_uses_perspective(Doc& d, int camera) {
  if (camera <= 0) return true;
  if (camera_has_numeric(d, camera, "perspective")) return true;
  return !camera_has_numeric(d, camera, "focal_length") &&
         doc_literal_word(d, camera, "projection").empty();
}

double perspective_tan_scale(double perspectivePct) {
  const double p = std::clamp(perspectivePct, 0.0, 100.0) / 100.0;
  if (p <= 0.0) return 0.0;
  return p <= 0.5 ? (p / 0.5) : std::pow(p / 0.5, 2.0);
}

}  // namespace

double doc_camera_effective_focal(Doc& d, int camera, double now) {
  if (camera_uses_perspective(d, camera)) {
    const double persp = doc_number(d, camera, "perspective", now, 50.0);
    const double scale = perspective_tan_scale(persp);
    return scale > 0.0 ? std::clamp(45.0 / scale, 1.0, 400.0) : 45.0;
  }
  return std::max(1.0, doc_number(d, camera, "focal_length", now, 45.0));
}

namespace {

void fill_frame_corners(DocCameraFrame& f, int w, int h) {
  const double aspect = double(std::max(1, w)) / double(std::max(1, h));
  const double high = kStageBack * f.far * std::tan(0.5 * f.fov);
  const double wide = high * aspect;
  f.rightVec = (f.round * math::double4{wide, 0, 0, 0}).xyz;
  f.upVec = (f.round * math::double4{0, high, 0, 0}).xyz;
  // Filament setShift shifts clip space by 2*shift.
  f.frameCenter = f.look - (2.0 * f.shift.x) * f.rightVec -
                  (2.0 * f.shift.y) * f.upVec;
  f.corners[0] = f.frameCenter - f.rightVec + f.upVec;
  f.corners[1] = f.frameCenter + f.rightVec + f.upVec;
  f.corners[2] = f.frameCenter + f.rightVec - f.upVec;
  f.corners[3] = f.frameCenter - f.rightVec - f.upVec;
}

}  // namespace

math::mat4 doc_camera_parent_rot(Doc& d, int camera, double now) {
  math::mat4 parentRot;
  if (camera <= 0) return parentRot;
  const math::mat4 above = doc_above(d, camera, now);
  // Force right-handed orthonormal basis so negative/sheared parents do not flip the camera.
  math::double3 e0 = above[0].xyz;
  const double l0 = length(e0);
  e0 = l0 > 1e-9 ? (e0 / l0) : math::double3{1.0, 0.0, 0.0};
  math::double3 e1 = above[1].xyz - e0 * dot(above[1].xyz, e0);
  const double l1 = length(e1);
  if (l1 > 1e-9) {
    e1 /= l1;
  } else {
    const math::double3 fallback =
        std::fabs(e0.y) < 0.9 ? math::double3{0.0, 1.0, 0.0}
                              : math::double3{0.0, 0.0, 1.0};
    e1 = normalize(fallback - e0 * dot(fallback, e0));
  }
  const math::double3 e2 = cross(e0, e1);
  parentRot[0] = {e0, 0.0};
  parentRot[1] = {e1, 0.0};
  parentRot[2] = {e2, 0.0};
  const auto eachGroups = doc_each_groups_for(d, camera);
  if (!eachGroups.empty()) {
    math::mat4 eachRot;
    for (int g : eachGroups) {
      if (!doc_layer_active_at(d, g, now)) continue;
      const EvalCtx gctx{now, 0, 1};
      eachRot = eachRot *
                rot_deg(doc_number(d, g, "rotate", gctx, 0), {0, 0, 1}) *
                rot_deg(doc_number(d, g, "rotate_y", gctx, 0), {0, 1, 0}) *
                rot_deg(doc_number(d, g, "rotate_x", gctx, 0), {1, 0, 0});
    }
    parentRot = parentRot * eachRot;
  }
  return parentRot;
}

math::double3 doc_camera_target_anchor(Doc& d, int camera, double now) {
  const TargetSegmentEval seg = eval_target_segment(d, camera, now);
  const math::double3 pa = target_layer_center(d, camera, seg.a_id, now);
  // Free (0) endpoints are interpolated in world space by doc_view_camera_of.
  if (!seg.transitioning || seg.a_id == seg.b_id || seg.a_id == 0 ||
      seg.b_id == 0)
    return pa;
  const math::double3 pb = target_layer_center(d, camera, seg.b_id, now);
  return pa + (pb - pa) * seg.eased;
}

DocViewCamera doc_view_camera_of(Doc& d, int camera, double now) {
  const auto turned = [&](const char* name, math::double3 about) {
    return camera ? rot_deg(doc_number(d, camera, name, now, 0), about)
                  : math::mat4{};
  };
  DocViewCamera e;
  e.round = doc_camera_parent_rot(d, camera, now) * turned("rotate_y", {0, 1, 0}) *
            turned("rotate_x", {1, 0, 0}) * turned("rotate", {0, 0, 1});
  if (camera) {
    const TargetSegmentEval seg = eval_target_segment(d, camera, now);
    if (seg.transitioning && seg.a_id != seg.b_id &&
        (seg.a_id == 0 || seg.b_id == 0)) {
      // Interpolate Free <-> Track in world space so frame switches do not bow.
      const math::double3 worldA =
          target_layer_center(d, camera, seg.a_id, now) +
          camera_own_world_pos(d, camera, seg.t_a);
      const math::double3 worldB =
          target_layer_center(d, camera, seg.b_id, now) +
          camera_own_world_pos(d, camera, seg.t_b);
      e.look = worldA + (worldB - worldA) * seg.eased;
    } else {
      e.look = doc_camera_target_anchor(d, camera, now) +
               camera_own_world_pos(d, camera, now);
    }
    e.far = std::max(0.05, doc_number(d, camera, "distance", now, 1.0));
  } else {
    e.look = math::double3{0.0};
    e.far = 1.0;
  }
  const double rawPersp =
      camera ? std::clamp(doc_number(d, camera, "perspective", now, 50.0), 0.0,
                          100.0)
             : 50.0;
  if (camera_uses_perspective(d, camera)) {
    const double size = e.far;
    const double scale = perspective_tan_scale(rawPersp);
    e.ortho = scale <= 0.0;
    const double tanHalf =
        e.ortho ? kCameraBaseTanHalf : std::max(1e-4, kCameraBaseTanHalf * scale);
    e.fov = 2.0 * std::atan(tanHalf);
    // Hold Boxcam frame height constant across 0..100% perspective (dolly-zoom)
    // without blowing up `far` when `tanHalf` hits the 1e-4 floor.
    e.far = e.ortho ? size : size * (kCameraBaseTanHalf / tanHalf);
  } else {
    const double focal = doc_number(d, camera, "focal_length", now, 45.0);
    e.fov = 2.0 * std::atan(12.0 / std::max(focal, 1.0));
    e.ortho = doc_word(d, camera, "projection") == "orthographic";
  }
  e.eye = e.look + (e.round * math::double4{0, 0, kStageBack * e.far, 0}).xyz;
  e.up = (e.round * math::double4{0, 1, 0, 0}).xyz;
  return e;
}

void resolve_camera_frame_size(Doc& d, int& w, int& h) {
  if (w > 0 && h > 0) return;
  if (d.stage) {
    const StageSpace sp = stage_space(*d.stage);
    if (sp.valid()) {
      w = (int)std::lround(sp.w);
      h = (int)std::lround(sp.h);
      return;
    }
  }
  const CompSize comp = doc_comp_size(d);
  w = (int)std::lround(comp.w);
  h = (int)std::lround(comp.h);
}

DocCameraFrame doc_camera_frame_world(Doc& d, int camera, double now, int w,
                                      int h) {
  const DocViewCamera v = doc_view_camera_of(d, camera, now);
  DocCameraFrame f;
  f.round = v.round;
  f.look = v.look;
  f.eye = v.eye;
  f.up = v.up;
  f.far = v.far;
  f.fov = v.fov;
  f.activeCamera = camera;
  if (camera > 0) {
    f.size = std::max(0.05, doc_number(d, camera, "distance", now, 1.0));
    if (camera_uses_perspective(d, camera)) {
      f.perspective = std::clamp(
          doc_number(d, camera, "perspective", now, 50.0), 0.0, 100.0);
      f.ortho = v.ortho;
    } else {
      f.ortho = doc_word(d, camera, "projection") == "orthographic";
      const double ratio = std::tan(0.5 * f.fov) / kCameraBaseTanHalf;
      f.perspective =
          f.ortho ? 0.0
                  : std::clamp((ratio <= 1.0 ? ratio : std::sqrt(ratio)) * 50.0,
                               0.0, 100.0);
    }
    f.orthoMix = f.ortho ? 1.0 : 0.0;
    f.shift = {doc_number(d, camera, "shift_x", now, 0.0),
               doc_number(d, camera, "shift_y", now, 0.0)};
    f.focus = doc_number(d, camera, "focus", now, 0.0);
    f.depthBlur = std::clamp(doc_number(d, camera, "depth_blur", now, 0.0), 0.0,
                             100.0);
    if (f.depthBlur > 1e-4) {
      f.aperture = 1.0 / std::max((f.depthBlur / 100.0) * 1.4, 1e-4);
      f.blurLevel = 1.0;
    } else {
      f.aperture = doc_number(d, camera, "aperture", now, 0.0);
      f.blurLevel = doc_number(d, camera, "blur_level", now, 1.0);
    }
  }
  resolve_camera_frame_size(d, w, h);
  fill_frame_corners(f, w, h);
  return f;
}

DocCameraFrame doc_blended_camera_of(Doc& d, double now, int w, int h) {
  resolve_camera_frame_size(d, w, h);
  DocCameraFrame cur = doc_camera_frame_world(d, 0, now, w, h);
  bool anyApplied = false;
  for (int layer : doc_laid(d)) {
    if (doc_literal_word(d, layer, "kind") != "camera" ||
        !doc_layer_active_at(d, layer, now))
      continue;
    const double weight =
        std::clamp(doc_number(d, layer, "opacity", now, 1.0), 0.0, 1.0);
    if (weight <= 1e-6) continue;
    const DocCameraFrame next = doc_camera_frame_world(d, layer, now, w, h);
    if (weight >= 1.0 - 1e-6) {
      cur = next;
      cur.blended = false;
      cur.activeCamera = layer;
      anyApplied = true;
      continue;
    }
    const auto mix = [weight](auto a, auto b) { return a + (b - a) * weight; };
    const double invFA =
        cur.aperture > 0.0 ? 1.0 / std::max(cur.aperture, 0.5) : 0.0;
    const double invFB =
        next.aperture > 0.0 ? 1.0 / std::max(next.aperture, 0.5) : 0.0;
    const double invFMix = mix(invFA, invFB);
    const double effFocusA =
        cur.focus > 0.0 ? cur.focus : length(cur.eye - cur.look);
    const double effFocusB =
        next.focus > 0.0 ? next.focus : length(next.eye - next.look);

    math::quat qa = cur.round.upperLeft().toQuaternion();
    math::quat qb = next.round.upperLeft().toQuaternion();
    if (dot(qa, qb) < 0.0) qb = -qb;
    cur.round = math::mat4(math::mat3(normalize(slerp(qa, qb, weight))));
    cur.look = mix(cur.look, next.look);
    cur.size = std::max(0.05, mix(cur.size, next.size));
    cur.perspective =
        std::clamp(mix(cur.perspective, next.perspective), 0.0, 100.0);
    cur.depthBlur = std::clamp(mix(cur.depthBlur, next.depthBlur), 0.0, 100.0);
    cur.far = std::max(0.05, mix(cur.far, next.far));
    cur.fov = std::clamp(mix(cur.fov, next.fov), 0.01, 3.0);
    cur.shift = mix(cur.shift, next.shift);
    cur.orthoMix = mix(cur.orthoMix, next.orthoMix);
    cur.ortho = cur.orthoMix >= 0.999;
    cur.aperture = invFMix > 1e-4 ? 1.0 / invFMix : 0.0;
    cur.focus = (cur.focus > 0.0 || next.focus > 0.0)
                    ? mix(effFocusA, effFocusB)
                    : 0.0;
    cur.blurLevel = mix(cur.blurLevel, next.blurLevel);
    cur.eye =
        cur.look + (cur.round * math::double4{0, 0, kStageBack * cur.far, 0}).xyz;
    cur.up = (cur.round * math::double4{0, 1, 0, 0}).xyz;
    cur.blended = true;
    cur.activeCamera = layer;
    anyApplied = true;
    fill_frame_corners(cur, w, h);
  }
  if (!anyApplied) cur.activeCamera = 0;
  return cur;
}

}  // namespace motolii
