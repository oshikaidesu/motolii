#include "document/evaluate/camera.h"

#include <filament/Camera.h>
#include <filament/ColorGrading.h>
#include <filament/Engine.h>
#include <filament/IndirectLight.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/Scene.h>
#include <filament/Skybox.h>
#include <filament/Texture.h>
#include <filament/ToneMapper.h>
#include <filament/View.h>
#include <image/Ktx1Bundle.h>
#include <ktxreader/Ktx1Reader.h>
#include <math/mat3.h>
#include <math/mat4.h>
#include <math/quat.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <sqlite3.h>
#include <viewer/Settings.h>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <map>
#include <mutex>
#include <sstream>
#include <string>
#include <unordered_map>
#include <vector>

#include "base/color.h"
#include "base/file_read.h"
#include "community/quickjs/script.h"
#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/evaluate_camera.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/moment_fx.h"
#include "document/evaluate/place.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/scripts.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/effects/screen_fx.h"
#include "stage/layer_effects/layer_fx.h"
#include "stage/effects/viewer_settings.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace math = filament::math;
using filament::Camera;
using filament::ColorGrading;
using filament::IndirectLight;
using filament::LinearToneMapper;
using filament::Skybox;
using filament::Texture;
using filament::View;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

// Guards per-frame filesystem stat() calls by files_changed() generation and
// a 250 ms wall-clock throttle so normal frames issue 0 syscalls while
// external edits still hot-reload promptly.
long long cached_file_mtime(const std::string& path) {
  struct Entry {
    int gen = -1;
    std::chrono::steady_clock::time_point checked{};
    long long stamp = 0;
  };
  static std::mutex mu;
  static std::unordered_map<std::string, Entry> cache;
  const int gen = files_changed().load(std::memory_order_acquire);
  const auto now = std::chrono::steady_clock::now();
  {
    std::lock_guard<std::mutex> lock(mu);
    if (const auto it = cache.find(path);
        it != cache.end() && it->second.gen == gen &&
        now - it->second.checked < std::chrono::milliseconds(250)) {
      return it->second.stamp;
    }
  }
  std::error_code ec;
  const auto mt = std::filesystem::last_write_time(path, ec);
  const long long stamp = ec ? 0LL : (long long)mt.time_since_epoch().count();
  std::lock_guard<std::mutex> lock(mu);
  if (cache.size() > 256) cache.clear();
  cache[path] = {gen, now, stamp};
  return stamp;
}

// World-space center of a target layer, guarded against recursive camera lookups.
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

// Resolves `target` keyframes with live drag overlays (`bar_shift` / `key_moves`).
DocKeys resolved_target_keys(Doc& d, int camera) {
  DocKeys k = doc_keys_of(d, camera, "target");
  if (k.at.empty()) return k;
  const bool shifted = d.held.bar_from_start.count(camera) != 0 &&
                       std::fabs(d.held.bar_shift) > 1e-12;
  const auto mvIt = d.held.key_moves.find(camera);
  bool hasMoves = false;
  if (mvIt != d.held.key_moves.end()) {
    for (const auto& m : mvIt->second) {
      if (m.property.empty() || m.property == "target") {
        hasMoves = true;
        break;
      }
    }
  }
  if (!shifted && !hasMoves) return k;
  if (shifted) {
    for (double& t : k.at) t = std::max(0.0, t + d.held.bar_shift);
  }
  if (hasMoves) {
    for (const auto& m : mvIt->second) {
      if (!m.property.empty() && m.property != "target") continue;
      for (double& t : k.at) {
        if (std::fabs(t - m.from) <= 1e-4) {
          t = std::max(0.0, m.to);
          break;
        }
      }
    }
  }
  // Keep keys sorted by time after overlay edits.
  std::vector<size_t> idx(k.at.size());
  for (size_t i = 0; i < idx.size(); ++i) idx[i] = i;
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
  int a_id = 0;
  int b_id = 0;
  double t_a = 0.0;
  double t_b = 0.0;
  double eased = 0.0;
  bool transitioning = false;
};

TargetSegmentEval eval_target_segment(Doc& d, int camera, double now) {
  TargetSegmentEval seg;
  if (const auto* tr = d.held.tried_for(camera)) {
    if (const auto tried = tr->find("target"); tried != tr->end()) {
      seg.a_id = seg.b_id = (int)std::llround(tried->second);
      return seg;
    }
  }
  const DocKeys k = resolved_target_keys(d, camera);
  if (k.at.empty()) return seg;
  const double at = doc_stepped(d, camera, k, now);
  if (!std::isfinite(at) || k.at.size() == 1 || at <= k.at.front()) {
    seg.a_id = seg.b_id = (int)std::llround(k.value.front());
    return seg;
  }
  if (at >= k.at.back()) {
    seg.a_id = seg.b_id = (int)std::llround(k.value.back());
    return seg;
  }
  const auto upper = std::upper_bound(k.at.begin(), k.at.end(), at);
  if (upper == k.at.begin() || upper == k.at.end()) {
    seg.a_id = seg.b_id = (int)std::llround(
        upper == k.at.begin() ? k.value.front() : k.value.back());
    return seg;
  }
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
       math::double4{doc_number(d, camera, "x", now, 0.0),
                     doc_number(d, camera, "y", now, 0.0),
                     doc_number(d, camera, "z", now, 0.0), 1.0})
          .xyz;
  for (int g : doc_each_groups_for(d, camera)) {
    if (!doc_layer_active_at(d, g, now)) continue;
    EvalCtx gctx{now, 0, 1};
    p += math::double3{doc_number(d, g, "x", gctx, 0.0),
                       doc_number(d, g, "y", gctx, 0.0),
                       doc_number(d, g, "z", gctx, 0.0)};
  }
  return p;
}

constexpr double kCameraBaseTanHalf = 12.0 / 45.0;

bool camera_has_numeric(Doc& d, int camera, const char* name) {
  if (d.held.layer == camera && d.held.tried.count(name)) return true;
  for (const auto& peer : d.held.peers) {
    if (peer.layer == camera && peer.tried.count(name)) return true;
  }
  const core::Property* p = doc_core_prop(d, camera, std::string_view(name));
  return p && p->hasNumeric;
}

// New composite camera layers use orthogonal `size` (distance) + `perspective`
// (0% ortho -> 50% standard -> 100% ultra-wide dolly-zoom). Legacy projects
// that explicitly authored `focal_length` or `projection` without `perspective`
// keep their exact legacy math.
bool camera_uses_perspective(Doc& d, int camera) {
  if (camera <= 0) return true;
  if (camera_has_numeric(d, camera, "perspective")) return true;
  return !camera_has_numeric(d, camera, "focal_length") &&
         doc_literal_word(d, camera, "projection").empty();
}

double perspective_tan_scale(double perspectivePct) {
  const double p = std::clamp(perspectivePct, 0.0, 100.0) / 100.0;
  if (p <= 0.005) return 0.0;
  return p <= 0.5 ? (p / 0.5) : std::pow(p / 0.5, 2.0);
}

void fill_frame_corners(DocCameraFrame& f, int w, int h) {
  const double aspect = double(std::max(1, w)) / double(std::max(1, h));
  const double high = kStageBack * f.far * std::tan(0.5 * f.fov);
  const double wide = high * aspect;
  f.rightVec = (f.round * math::double4{wide, 0, 0, 0}).xyz;
  f.upVec = (f.round * math::double4{0, high, 0, 0}).xyz;
  // Filament Camera::setShift shifts clip space by 2*shift, so the visible
  // frame center shifts by -2*shift in camera local X/Y.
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
  // Gram-Schmidt orthonormalization forced right-handed (det = +1) so negative
  // or sheared parent scales never flip the camera frame inside out.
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
  parentRot[0] = math::double4{e0, 0.0};
  parentRot[1] = math::double4{e1, 0.0};
  parentRot[2] = math::double4{e2, 0.0};
  // Include Each-group rotations matching place.cpp.
  const auto eachGroups = doc_each_groups_for(d, camera);
  if (!eachGroups.empty()) {
    math::mat4 eachRot;
    for (int g : eachGroups) {
      if (!doc_layer_active_at(d, g, now)) continue;
      EvalCtx gctx{now, 0, 1};
      eachRot =
          eachRot *
          math::mat4::rotation(
              doc_number(d, g, "rotate", gctx, 0) * (double)TAU / 360.0,
              math::double3{0, 0, 1}) *
          math::mat4::rotation(
              doc_number(d, g, "rotate_y", gctx, 0) * (double)TAU / 360.0,
              math::double3{0, 1, 0}) *
          math::mat4::rotation(
              doc_number(d, g, "rotate_x", gctx, 0) * (double)TAU / 360.0,
              math::double3{1, 0, 0});
    }
    parentRot = parentRot * eachRot;
  }
  return parentRot;
}

// Resolves a camera's Z-target look-at anchor at `now`, smoothly interpolating
// world positions across valid target layer transitions using each segment's easing.
math::double3 doc_camera_target_anchor(Doc& d, int camera, double now) {
  const TargetSegmentEval seg = eval_target_segment(d, camera, now);
  const math::double3 pa = target_layer_center(d, camera, seg.a_id, now);
  if (!seg.transitioning || seg.a_id == seg.b_id) return pa;
  // When either endpoint is Free (0), `doc_view_camera_of` interpolates world
  // endpoints directly; return `pa` here so release/anchor reads never drift to origin.
  if (seg.a_id == 0 || seg.b_id == 0) return pa;
  const math::double3 pb = target_layer_center(d, camera, seg.b_id, now);
  return pa + (pb - pa) * seg.eased;
}

DocViewCamera doc_view_camera_of(Doc& d, int camera, double now) {
  // Frame-centered camera (Boxcam + Z-target + Google Maps tilt):
  // `look` is the frame center (target layer center + camera x/y/z offset).
  // `eye` pulls back along +Z by kStageBack * distance, orbited by rotate_y/x.
  const auto turned = [&](const char* name, math::double3 about) {
    return camera ? math::mat4::rotation(doc_number(d, camera, name, now, 0) *
                                             (double)TAU / 360.0,
                                         about)
                  : math::mat4{};
  };
  DocViewCamera e;
  const math::mat4 parentRot = doc_camera_parent_rot(d, camera, now);
  e.round = parentRot * turned("rotate_y", {0, 1, 0}) *
            turned("rotate_x", {1, 0, 0}) * turned("rotate", {0, 0, 1});
  if (camera) {
    const TargetSegmentEval seg = eval_target_segment(d, camera, now);
    if (seg.transitioning && seg.a_id != seg.b_id &&
        (seg.a_id == 0 || seg.b_id == 0)) {
      // Smooth Free <-> Track transition: interpolate world-space look endpoints
      // directly so coordinate-frame switches never double-add or bow.
      const math::double3 worldA =
          target_layer_center(d, camera, seg.a_id, now) +
          camera_own_world_pos(d, camera, seg.t_a);
      const math::double3 worldB =
          target_layer_center(d, camera, seg.b_id, now) +
          camera_own_world_pos(d, camera, seg.t_b);
      e.look = worldA + (worldB - worldA) * seg.eased;
    } else {
      const math::double3 own = camera_own_world_pos(d, camera, now);
      e.look = doc_camera_target_anchor(d, camera, now) + own;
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
    if (scale <= 0.0) {
      e.fov = 2.0 * std::atan(kCameraBaseTanHalf);
      e.far = size;
      e.ortho = true;
    } else {
      e.fov = 2.0 * std::atan(std::max(1e-4, kCameraBaseTanHalf * scale));
      // Hold Boxcam frame height constant across 0..100% perspective (dolly-zoom).
      e.far = size / scale;
      e.ortho = false;
    }
  } else {
    const double focal = doc_number(d, camera, "focal_length", now, 45.0);
    e.fov = 2.0 * std::atan(12.0 / std::max(focal, 1.0));
    e.ortho = doc_word(d, camera, "projection") == "orthographic";
  }
  e.eye = e.look + (e.round * math::double4{0, 0, kStageBack * e.far, 0}).xyz;
  e.up = (e.round * math::double4{0, 1, 0, 0}).xyz;
  return e;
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
      f.ortho = f.perspective <= 0.5;
    } else {
      f.ortho = doc_word(d, camera, "projection") == "orthographic";
      const double ratio = std::tan(0.5 * f.fov) / kCameraBaseTanHalf;
      f.perspective = f.ortho ? 0.0
                              : std::clamp(ratio <= 1.0
                                               ? ratio * 50.0
                                               : std::sqrt(ratio) * 50.0,
                                           0.0, 100.0);
    }
    f.orthoMix = f.ortho ? 1.0 : 0.0;
    f.shift = math::double2{doc_number(d, camera, "shift_x", now, 0.0),
                            doc_number(d, camera, "shift_y", now, 0.0)};
    f.focus = doc_number(d, camera, "focus", now, 0.0);
    f.depthBlur = std::clamp(doc_number(d, camera, "depth_blur", now, 0.0), 0.0,
                             100.0);
    if (f.depthBlur > 1e-4) {
      // Linear CoC strength (0..100%) mapped cleanly to Filament's aperture stop.
      const double invF = (f.depthBlur / 100.0) * 1.4;
      f.aperture = 1.0 / std::max(invF, 1e-4);
      f.blurLevel = 1.0;
    } else {
      f.aperture = doc_number(d, camera, "aperture", now, 0.0);
      f.blurLevel = doc_number(d, camera, "blur_level", now, 1.0);
    }
  }
  fill_frame_corners(f, w, h);
  return f;
}

DocCameraFrame doc_blended_camera_of(Doc& d, double now, int w, int h) {
  DocCameraFrame cur = doc_camera_frame_world(d, 0, now, w, h);
  const std::vector<int> lie = doc_laid(d);
  bool anyApplied = false;
  for (int layer : lie) {
    if (doc_literal_word(d, layer, "kind") != "camera") continue;
    if (!doc_layer_active_at(d, layer, now)) continue;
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
    // Cinemachine-style weighted blend from `cur` to `next`.
    const double invFA =
        cur.aperture > 0.0 ? (1.0 / std::max(cur.aperture, 0.5)) : 0.0;
    const double invFB =
        next.aperture > 0.0 ? (1.0 / std::max(next.aperture, 0.5)) : 0.0;
    const double invFMix = invFA + (invFB - invFA) * weight;
    const double effFocusA =
        cur.focus > 0.0 ? cur.focus : length(cur.eye - cur.look);
    const double effFocusB =
        next.focus > 0.0 ? next.focus : length(next.eye - next.look);

    math::quat qa = cur.round.upperLeft().toQuaternion();
    math::quat qb = next.round.upperLeft().toQuaternion();
    if (dot(qa, qb) < 0.0) qb = -qb;
    const math::quat qm = normalize(slerp(qa, qb, weight));

    cur.round = math::mat4(math::mat3(qm));
    cur.look = cur.look + (next.look - cur.look) * weight;
    cur.size = std::max(0.05, cur.size + (next.size - cur.size) * weight);
    cur.perspective =
        std::clamp(cur.perspective + (next.perspective - cur.perspective) * weight,
                   0.0, 100.0);
    cur.depthBlur =
        std::clamp(cur.depthBlur + (next.depthBlur - cur.depthBlur) * weight,
                   0.0, 100.0);
    cur.far = std::max(0.05, cur.far + (next.far - cur.far) * weight);
    cur.fov = std::clamp(cur.fov + (next.fov - cur.fov) * weight, 0.01, 3.0);
    cur.shift = cur.shift + (next.shift - cur.shift) * weight;
    cur.orthoMix = cur.orthoMix + (next.orthoMix - cur.orthoMix) * weight;
    cur.ortho = cur.orthoMix >= 0.999;
    cur.aperture = invFMix > 1e-4 ? (1.0 / invFMix) : 0.0;
    cur.focus = (cur.focus > 0.0 || next.focus > 0.0)
                    ? (effFocusA + (effFocusB - effFocusA) * weight)
                    : 0.0;
    cur.blurLevel = cur.blurLevel + (next.blurLevel - cur.blurLevel) * weight;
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

int doc_active_environment(Doc& d, double now) {
  int envLayer = 0;
  for (int layer : doc_layers(d)) {
    if (doc_word(d, layer, "kind") != "environment") continue;
    if (doc_layer_active_at(d, layer, now)) envLayer = layer;
  }
  return envLayer;
}

std::string doc_env_word(Doc& d, const char* name, double now) {
  const int envLayer = doc_active_environment(d, now);
  const std::string w = doc_word(d, envLayer, name);
  return (w.empty() && envLayer > 0) ? doc_word(d, 0, name) : w;
}

double doc_env_number(Doc& d, const char* name, double now, double def) {
  const int envLayer = doc_active_environment(d, now);
  if (envLayer > 0) {
    return doc_number(d, envLayer, name, now, doc_number(d, 0, name, now, def));
  }
  return doc_number(d, 0, name, now, def);
}

void doc_look(Doc& d) {
  Stage& s = *d.stage;
  // Resolve the active timeline `environment` object (last visible in-range
  // environment layer in stacking order), falling back to stage layer 0.
  const int envLayer = doc_active_environment(d, s.now);
  const auto envWord = [&](const char* name) {
    const std::string w = doc_word(d, envLayer, name);
    return (w.empty() && envLayer > 0) ? doc_word(d, 0, name) : w;
  };
  const auto envNumber = [&](const char* name, double def) {
    if (envLayer > 0) {
      return doc_number(d, envLayer, name, s.now,
                        doc_number(d, 0, name, s.now, def));
    }
    return doc_number(d, 0, name, s.now, def);
  };
  // Filament viewer settings files (JSON) with the parameter values of their
  // effects filled in, see stage/effects/viewer_settings.h. Stage-wide viewer
  // settings live on the canvas (layer 0) and active `environment` layers;
  // color grading placed on regular object layers runs per-object in moment_fx.
  std::vector<std::string> told;
  if (!d.look.jsonHoldersValid) {
    d.look.jsonHolders.clear();
    d.look.jsonHolders.push_back(0);
    doc_core_refresh(d);
    for (const auto& [lid, _] : d.core.layers()) {
      if (lid <= 0) continue;
      const core::Layer* l = doc_core_committed_layer(d, lid);
      if (!l) continue;
      const auto fxIt = l->properties.find("fx");
      if (fxIt != l->properties.end() && fxIt->second.hasWord &&
          fxIt->second.word.find(".json") != std::string::npos)
        d.look.jsonHolders.push_back(lid);
    }
    std::sort(d.look.jsonHolders.begin() + 1, d.look.jsonHolders.end());
    d.look.jsonHoldersValid = true;
  }
  for (const int h : d.look.jsonHolders) {
    if (h > 0) {
      if (doc_word(d, h, "kind") != "environment") continue;
      if (!doc_layer_active_at(d, h, s.now)) continue;
    }
    for (const std::string& file : h == 0
                                       ? script_files(doc_word(d, 0, "script"))
                                       : doc_fx_list(d, h, true))
      if (DocScript* sc = doc_script_of(d, file); sc && sc->viewer)
        told.push_back(viewer_said(file, sc->parameters, [&](size_t k) {
          return doc_number(d, h, sc->names[k].c_str(), s.now,
                            sc->parameters[k].usual);
        }));
  }
  // True when a settings file sets color grading.
  const bool theirs =
      std::any_of(told.begin(), told.end(), [](const std::string& t) {
        return t.find("\"colorGrading\"") != std::string::npos;
      });
  std::string tmWord = envWord("tone_mapping");
  if (tmWord.empty()) tmWord = "pbr_neutral";
  // The key that detects a change, so the color grading is rebuilt only when
  // this differs from the last one.
  std::string key = "tm:" + tmWord;
  if (theirs) {
    key = "json:";
    for (const std::string& t : told) key += t;
  }
  if (d.look.graded != key) {
    bool stageIsPbrNeutral = !theirs && tmWord == "pbr_neutral";
    filament::viewer::Settings parsedGrade;
    if (theirs) {
      filament::viewer::JsonSerializer read;
      for (const std::string& t : told)
        read.readJson(t.c_str(), t.size(), &parsedGrade);
      stageIsPbrNeutral =
          parsedGrade.view.colorGrading.toneMapping ==
          filament::viewer::ToneMapping::PBR_NEUTRAL;
    }
    ColorGrading* was = s.view_grading;
    ColorGrading* now = nullptr;
    if (theirs) {
      now = filament::viewer::createColorGrading(parsedGrade.view.colorGrading,
                                                 s.engine);
    } else {
      // Avoid calling adjustment setters (exposure/contrast/etc.) when using a
      // plain tone mapper so LinearToneMapper keeps Filament's exact 1D LUT.
      now = ColorGrading::Builder()
                .quality(ColorGrading::QualityLevel::ULTRA)
                .toneMapper(viewer_tone_mapper(tmWord))
                .build(*s.engine);
    }
    s.view->setColorGrading(now);
    s.view_grading = now;
    if (was) s.engine->destroy(was);
    d.look.graded = key;
    d.look.stageIsPbrNeutral = stageIsPbrNeutral;
  }
  stage_set_tone_keep(s, d.look.stageIsPbrNeutral ? 1.f : 0.f);
  if (!d.look.viewInit || d.look.viewApplied != told) {
    // Default view options: GTAO with bent normals and high low-pass smoothing
    // for crisp 3D contact shading and specular occlusion. SSR stays off by
    // default (single-frame SSR without TAA introduces grazing-plane stipple)
    // and can be enabled via a Filament viewer .json file.
    View::AmbientOcclusionOptions defaultAo{};
    defaultAo.enabled = true;
    defaultAo.aoType = View::AmbientOcclusionOptions::AmbientOcclusionType::GTAO;
    defaultAo.quality = View::QualityLevel::MEDIUM;
    defaultAo.lowPassFilter = View::QualityLevel::HIGH;
    defaultAo.bentNormals = true;
    defaultAo.radius = 0.35f;
    defaultAo.intensity = 0.85f;
    defaultAo.power = 1.1f;
    s.view->setBloomOptions({}), s.view->setVignetteOptions({}),
        s.view->setFogOptions({}), s.view->setAmbientOcclusionOptions(defaultAo),
        s.view->setScreenSpaceReflectionsOptions({}),
        s.view->setTemporalAntiAliasingOptions({}),
        s.view->setGuardBandOptions({});
    s.view->setAntiAliasing(View::AntiAliasing::NONE);
    s.view->setDithering(View::Dithering::TEMPORAL);
    View::MultiSampleAntiAliasingOptions many =
        s.view->getMultiSampleAntiAliasingOptions();
    many.enabled = true;
    many.sampleCount = 4;
    s.view->setMultiSampleAntiAliasingOptions(many);
    s.viewerShadowOverride = false;
    s.viewerDofOverride = false;
    viewer_apply_view(s.view, told, &s.viewerShadowOverride,
                      &s.viewerDofOverride);
    d.look.viewApplied = told;
    d.look.viewInit = true;
  }
  // Remember the intensity of the light that the canvas was opened with.
  if (d.look.roomLight <= 0.f && s.scene->getIndirectLight())
    d.look.roomLight = s.scene->getIndirectLight()->getIntensity();
  const auto resolveFile = [&](const std::string& raw) -> std::string {
    if (raw.empty()) return "";
    std::filesystem::path p(raw);
    if (p.is_relative() && d.file) {
      if (const char* db = sqlite3_db_filename(d.file, "main"); db && *db)
        p = std::filesystem::path(db).parent_path() / p;
    }
    return p.generic_string();
  };
  const std::string hdrFile = resolveFile(envWord("hdr_file"));
  std::string which = envWord("room");
  if (which.empty()) which = "lightroom";

  std::string roomKey = which;
  if (!hdrFile.empty()) {
    roomKey = "hdr:" + hdrFile + "@" +
              std::to_string(cached_file_mtime(hdrFile));
  }
  // Another room or custom .hdr file: built once (GPU-prefiltered for .hdr)
  // and cached. Every lit layer and glass reflection uses it.
  if (roomKey != d.look.roomIs) {
    auto& made = d.look.rooms;
    if (!d.look.roomIs.empty() || made.empty())
      made.emplace(d.look.roomIs.empty() ? "lightroom" : d.look.roomIs,
                   s.scene->getIndirectLight());
    if (!hdrFile.empty()) {
      auto it = d.look.hdrRooms.find(roomKey);
      if (it == d.look.hdrRooms.end()) {
        HdrRoom hr;
        if (hdr_room(s, hdrFile.c_str(), d.look.roomLight, &hr,
                     HdrRoomOptions{})) {
          it = d.look.hdrRooms.emplace(roomKey, hr).first;
          made[roomKey] = hr.light;
          d.look.skies[roomKey] = hr.sky;
        }
      }
      if (it != d.look.hdrRooms.end() && it->second.light)
        s.scene->setIndirectLight(it->second.light);
    } else {
      const auto found = made.find(roomKey);
      if (found != made.end())
        s.scene->setIndirectLight(found->second);
      else if (room(s, ("out/" + which + "/" + which + "_ibl.ktx").c_str(),
                    d.look.roomLight))
        made[roomKey] = s.scene->getIndirectLight();
    }
    d.look.roomIs = roomKey;
  }
  if (IndirectLight* room = s.scene->getIndirectLight()) {
    room->setIntensity(d.look.roomLight * 0.48f *
                       (float)envNumber("environment", 1.0));
    room->setRotation(math::mat3f::rotation(
        (float)(envNumber("environment_rotate", 0.0) * (double)TAU / 360.0),
        math::float3{0, 1, 0}));
  }
  // Gives the canvas effects access to the analysis of a sound file.
  d.effects.screen.sounds = [&d](const std::string& file,
                                 const std::string& name, bool fft, int wide) {
    return doc_sound_now(d, 0, file, name, fft, wide);
  };
  d.effects.screen.words = [&d](const std::string& file,
                                const std::string& name,
                                const std::string& def) {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const std::string key =
        doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
    std::string stored;
    if (doc_word_stored(d, 0, key.c_str(), stored)) return stored;
    return def;
  };
  // Supplies the parameter values of the canvas effects.
  stage_effects(
      s, d.effects.screen, doc_word(d, 0, "script"),
      [&d](const std::string& file, const std::string& name, double usual) {
        // Called while the frame is drawn, when the render thread does not hold
        // the lock.
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        // Parameters of a mouse: when the followed layer is on the canvas, the
        // value is that layer's position. `pointer` is as on the web, from -1
        // to 1 with y up. The others are from 0 to 1 from the top left, as the
        // uv of the effects.
        static const char* const mice[] = {"pointer", "center", "mouse",
                                           "point"};
        if (const int t = (int)doc_number(d, 0, "follow", 0, 0);
            t > 0 && name.size() > 2 && name[name.size() - 2] == '_')
          for (const char* mouse : mice)
            if (name.compare(0, name.size() - 2, mouse) == 0) {
              double frame[8];
              if (!doc_knows(d, t, nullptr, nullptr, nullptr, false) ||
                  !doc_frame(d, t, d.stage->now, frame))
                break;
              const bool across = name.back() == 'x';
              const double at =
                  across ? frame[0] / d.stage->w : frame[1] / d.stage->h;
              return !strcmp(mouse, "pointer")
                         ? (across ? 2.0 * at - 1.0 : 1.0 - 2.0 * at)
                         : at;
            }
        // The canvas's own time and length are the project's.
        if (name == "clip_time") return d.stage->now;
        if (name == "clip_length") return doc_seconds(d);
        const std::string srcPath = fx_entry_path(file);
        const std::string paramKey =
            doc_screen_parameter(srcPath, name, fx_entry_id(file));
        if (const std::string chosen = doc_word(d, 0, paramKey.c_str());
            !chosen.empty()) {
          if (const DocScript* sc = doc_script_of(d, srcPath)) {
            for (const ScriptParameter& sp : sc->parameters) {
              if (sp.name != name || sp.kind != "select" || sp.words.empty())
                continue;
              std::istringstream ws(sp.words);
              std::string tok;
              int idx = 0;
              while (ws >> tok) {
                if (tok == chosen) return (double)idx;
                ++idx;
              }
              break;
            }
          }
        }
        return doc_number(d, 0, paramKey.c_str(), d.stage->now, usual);
      },
      [&d](const std::string& file, const std::string& name) -> Texture* {
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        const int ref = (int)std::lround(doc_number(
            d, 0,
            doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file))
                .c_str(),
            d.stage->now, 0));
        return doc_layer_picture_texture(d, ref);
      });
  // The background mode, colors/gradient, image, or HDR skybox come from the
  // active environment layer (or layer 0 when none is active).
  const std::string behindMode = envWord("behind");
  const bool behindHdr = behindMode == "hdr";
  const bool behindImage = behindMode == "image";
  const std::string behind = envWord("background");
  const std::string bgGrad = envWord("background_gradient");
  const std::string bgBlend = envWord("gradient_blend");
  const double bgAngle = envNumber("background_angle", 0.0);
  const std::string bgMedia = resolveFile(envWord("background_media"));

  // HDR skybox behind everything (supports both built-in studio KTX rooms and
  // user-supplied .hdr files). Hidden while transparent stage preview is on.
  if (!s.transparentStage && behindHdr) {
    auto& shown = d.look.skies;
    Skybox*& sky = shown[d.look.roomIs];
    if (!sky && hdrFile.empty()) {
      auto& kept = d.look.skyBytes;
      kept.push_back(read_bytes("out/" + which + "/" + which + "_skybox.ktx"));
      if (!kept.back().empty()) {
        auto* bundle = new image::Ktx1Bundle(kept.back().data(),
                                             (uint32_t)kept.back().size());
        if (Texture* tex =
                ktxreader::Ktx1Reader::createTexture(s.engine, bundle, false))
          sky = Skybox::Builder()
                    .environment(tex)
                    .intensity(d.look.roomLight)
                    .showSun(true)
                    .build(*s.engine);
        else
          delete bundle;
      }
    }
    if (sky) sky->setLayerMask(0xFF, 0x01);
    s.scene->setSkybox(sky);
  } else
    s.scene->setSkybox(nullptr);

  // Stage backdrop (solid color, multi-stop gradient, or image): drawn first
  // with depth write/test off and matched to the active camera projection each
  // frame so it never clips or penetrates 2D/2.5D/3D layers.
  const bool wantBackdrop =
      !s.transparentStage && !behindHdr &&
      (behindImage ? !bgMedia.empty() : !behind.empty());
  const float stageAspect = (float)s.w / (float)std::max(1, s.h);
  std::string backdropKey;
  if (wantBackdrop) {
    if (behindImage) {
      backdropKey =
          "img:" + bgMedia + "@" + std::to_string(cached_file_mtime(bgMedia));
    } else {
      backdropKey = "col:" + behind + "|" + bgGrad + "|" + bgBlend + "|" +
                    std::to_string(std::llround(bgAngle * 10.0)) + "|" +
                    std::to_string(std::llround(stageAspect * 1000.0));
    }
  }
  // `d.camera.rig` already places the 2D screen plane at -kStageBack and scales
  // it for the active camera's FOV / orthographic distance, so the viewport
  // height in rig-local units is always constant regardless of camera motion.
  constexpr float kRigBackdropHigh =
      (float)(2.0 * kStageBack * (12.0 / 45.0) * 1.002);
  auto dropShaderBackdrop = [&]() {
    if (d.look.backdropMesh) {
      take_off(s, d.look.backdropMesh);
      delete d.look.backdropMesh;
      d.look.backdropMesh = nullptr;
      d.look.backdropLook = nullptr;
      d.look.backdropAspect = 0.f;
    }
  };
  if (backdropKey != d.look.backdropIs) {
    if (!wantBackdrop) {
      if (d.look.backdrop)
        canvas_off(s, d.look.backdrop), d.look.backdrop = nullptr;
      dropShaderBackdrop();
    } else if (behindImage) {
      dropShaderBackdrop();
      if (d.look.backdrop)
        canvas_off(s, d.look.backdrop), d.look.backdrop = nullptr;
      Canvas2DFx fx{};
      fx.media = bgMedia;
      if ((d.look.backdrop =
               flat(s, "rect", stageAspect, mat4f{}, kRigBackdropHigh,
                    float3{0.f}, "opaque", float4{0.f}, fx))) {
        auto& faces = s.engine->getRenderableManager();
        for (const Stage::Renderable& made : s.renderables)
          if (made.of == d.look.backdrop->sheet)
            faces.setPriority(faces.getInstance(made.thing), 0),
                faces.setChannel(faces.getInstance(made.thing), 0);
        d.look.backdrop->look->setDepthWrite(false),
            d.look.backdrop->look->setDepthCulling(false);
        d.look.backdropHigh = kRigBackdropHigh;
      }
    } else {
      std::istringstream tokens(behind);
      std::vector<float4> ramp;
      std::vector<float> rampAt;
      for (std::string tok; tokens >> tok;) {
        const size_t mark = tok.find('@');
        const std::string_view hex =
            mark == std::string::npos ? std::string_view(tok)
                                      : std::string_view(tok).substr(0, mark);
        float rgba[4];
        if (!parse_hex_rgba(hex, rgba)) continue;
        ramp.push_back(float4{rgba[0], rgba[1], rgba[2], rgba[3]});
        rampAt.push_back(
            mark == std::string::npos
                ? -1.f
                : std::clamp(std::strtof(tok.c_str() + mark + 1, nullptr), 0.f,
                             1.f));
      }
      if (ramp.size() >= 1 && ramp.size() <= 8) {
        if (d.look.backdrop)
          canvas_off(s, d.look.backdrop), d.look.backdrop = nullptr;
        if (!d.look.backdropMesh ||
            std::fabs(d.look.backdropAspect - stageAspect) > 1e-4f) {
          dropShaderBackdrop();
          Mesh* m = new Mesh;
          for (float2 c :
               {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}}) {
            m->pos.push_back({0.5f * kRigBackdropHigh * stageAspect * c.x,
                              0.5f * kRigBackdropHigh * c.y, 0.f});
            m->nrm.push_back({0, 0, 1});
            m->uv.push_back(c * 0.5f + 0.5f);
          }
          m->idx = {0, 1, 2, 0, 2, 3};
          if (auto* look = add(s, m, "backdrop.filamat", {mat4f{}}, 1, false, 1,
                               4, false)) {
            auto& faces = s.engine->getRenderableManager();
            for (const Stage::Renderable& made : s.renderables)
              if (made.of == m)
                faces.setPriority(faces.getInstance(made.thing), 0),
                    faces.setChannel(faces.getInstance(made.thing), 0);
            look->setDepthWrite(false);
            look->setDepthCulling(false);
            d.look.backdropMesh = m;
            d.look.backdropLook = look;
            d.look.backdropAspect = stageAspect;
            d.look.backdropHigh = kRigBackdropHigh;
          } else {
            delete m;
          }
        }
        if (d.look.backdropLook) {
          float4 stops[8]{};
          const bool hasExplicit = std::any_of(
              rampAt.begin(), rampAt.end(), [](float v) { return v >= 0.f; });
          for (size_t i = 0; i < ramp.size(); ++i) {
            float pos =
                ramp.size() == 1
                    ? 0.f
                    : (hasExplicit && rampAt[i] >= 0.f
                           ? rampAt[i]
                           : (float)i / (float)(ramp.size() - 1));
            if (i > 0) pos = std::max(pos, stops[i - 1].w);
            stops[i] = float4{ramp[i].x, ramp[i].y, ramp[i].z, pos};
          }
          const float blendMode = bgBlend == "oklab"   ? 1.f
                                  : bgBlend == "hue"   ? 2.f
                                  : bgBlend == "steps" ? 3.f
                                                       : 0.f;
          const float angleRad = (float)(bgAngle * (TAU / 360.0));
          d.look.backdropLook->setParameter("stops", stops, 8);
          d.look.backdropLook->setParameter(
              "info", float4{(float)ramp.size(), bgGrad == "radial" ? 1.f : 0.f,
                             angleRad, stageAspect});
          d.look.backdropLook->setParameter("blend", blendMode);
        }
      } else if (ramp.size() > 8) {
        dropShaderBackdrop();
        if (d.look.backdrop)
          canvas_off(s, d.look.backdrop), d.look.backdrop = nullptr;
        Canvas2DFx fx{};
        float3 baseColor = ramp[0].xyz;
        fx.ramp = std::move(ramp);
        if (std::any_of(rampAt.begin(), rampAt.end(),
                        [](float v) { return v >= 0.f; })) {
          for (size_t i = 0; i < rampAt.size(); ++i) {
            if (rampAt[i] < 0.f)
              rampAt[i] = (float)i / (float)(rampAt.size() - 1);
            if (i > 0) rampAt[i] = std::max(rampAt[i], rampAt[i - 1]);
          }
          fx.rampAt = std::move(rampAt);
        }
        fx.radial = bgGrad == "radial";
        fx.rampAngle = (float)bgAngle;
        fx.rampBlend = bgBlend == "oklab"   ? 1
                       : bgBlend == "hue"   ? 2
                       : bgBlend == "steps" ? 3
                                            : 0;
        if ((d.look.backdrop =
                 flat(s, "rect", stageAspect, mat4f{}, kRigBackdropHigh,
                      baseColor, "opaque", float4{0.f}, fx))) {
          auto& faces = s.engine->getRenderableManager();
          for (const Stage::Renderable& made : s.renderables)
            if (made.of == d.look.backdrop->sheet)
              faces.setPriority(faces.getInstance(made.thing), 0),
                  faces.setChannel(faces.getInstance(made.thing), 0);
          d.look.backdrop->look->setDepthWrite(false),
              d.look.backdrop->look->setDepthCulling(false);
          d.look.backdropHigh = kRigBackdropHigh;
        }
      } else {
        if (d.look.backdrop)
          canvas_off(s, d.look.backdrop), d.look.backdrop = nullptr;
        dropShaderBackdrop();
      }
    }
    d.look.backdropIs = backdropKey;
  }
  if (Mesh* bm = d.look.backdropMesh ? d.look.backdropMesh
                                     : (d.look.backdrop ? d.look.backdrop->sheet
                                                        : nullptr)) {
    s.backdropMesh = bm;
    s.backdropHigh = d.look.backdropHigh;
    s.backdropAspect = stageAspect;
    stage_fit_backdrop(s, s.camera);
  } else {
    s.backdropMesh = nullptr;
    s.backdropHigh = 0.f;
    s.backdropAspect = 0.f;
  }
}

// -- evaluate_camera: the camera phases of doc_evaluate. --

namespace {

// Returns the topmost active camera layer with opacity > 0, or 0 when none.
int camera_layer_now(Doc& d, const std::vector<int>& lie, double now) {
  int camera = 0;
  for (int layer : lie) {
    if (d.on_stage.shown.count(layer) && d.on_stage.shown[layer].camera &&
        doc_layer_active_at(d, layer, now) &&
        doc_number(d, layer, "opacity", now, 1.0) > 1e-6)
      camera = layer;
  }
  return camera;
}

// Depth of field uses Filament's own lens model: sharp at the focus
// distance and blurred away from it as the f-number says. The shutter speed
// follows the f-number, so the image keeps the brightness of the stage's
// default of f/16 at 1/125 s.
void lens_at(Doc& d, const DocCameraFrame& frame, math::double3 eye,
             math::double3 look) {
  Stage& s = *d.stage;
  const double said = frame.aperture;
  const double focus = frame.focus;
  d.camera.blurred = !d.working_camera.on && said > 0.0;
  // Filament's widest aperture is f/0.5.
  const double stop = std::max(said, 0.5);
  View::DepthOfFieldOptions lens = s.view->getDepthOfFieldOptions();
  // Update the circle of confusion scale only when it changed.
  if (lens.cocScale != (float)frame.blurLevel)
    lens.cocScale = (float)frame.blurLevel,
    s.view->setDepthOfFieldOptions(lens);
  s.film->setExposure(d.camera.blurred ? (float)stop : 16.f,
                      d.camera.blurred
                          ? (float)(stop * stop / (16.0 * 16.0 * 125.0))
                          : 1.f / 125.f,
                      100.f);
  // The focus distance is the focus property, or the distance to the look-at
  // point when it is 0.
  s.film->setFocusDistance((float)(focus > 0.0 ? focus : length(eye - look)));
}

// In the working view the Stage's overview camera orbits the world centre so
// dragging a Boxcam frame moves the frame across the canvas while the scene
// stays anchored. The Stage view uses `s.camera`; the Camera View tab always
// uses `s.film`. Billboards and 2D layers face whichever camera draws the view.
void working_view_shown(Evaluation& evaluation, const math::double3& focus) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const math::mat4 about =
      math::mat4::rotation(d.working_camera.position[0] * (double)TAU / 360.0,
                           math::double3{0, 1, 0}) *
      math::mat4::rotation(d.working_camera.position[1] * (double)TAU / 360.0,
                           math::double3{1, 0, 0});
  s.camera->lookAt(
      focus +
          (about *
           math::double4{0, 0, kStageBack * d.working_camera.position[2], 0})
              .xyz,
      focus, (about * math::double4{0, 1, 0, 0}).xyz);
  // Match the default 45 mm lens vertical FOV (~29.86°) so entering Edit View
  // at distance 1.0 keeps the Stage at exact 1:1 scale with zero size jump.
  const double workingFovDeg = 2.0 * std::atan(12.0 / 45.0) * 360.0 / (double)TAU;
  s.camera->setProjection(
      workingFovDeg, double(s.w) / double(s.h), kStageNear,
      std::max(60.0 * std::max(1.0, d.working_camera.position[2]),
               length(focus) + 200.0));
}

}  // namespace

int doc_active_camera(Doc& d, double now) {
  return camera_layer_now(d, doc_laid(d), now);
}

double doc_camera_rig_scale(Doc& d, int camera, const DocViewCamera& seen,
                            bool working_view) {
  // Default 45 mm lens on 24 mm sensor height: tan(fov0/2) = 12 / 45.
  constexpr double baseTanHalf = 12.0 / 45.0;
  if (working_view) return 1.0;
  const bool ortho = camera > 0 && seen.ortho;
  return (ortho ? seen.far : 1.0) * std::tan(0.5 * seen.fov) / baseTanHalf;
}

// The camera is the last camera layer in stacking order that is active now.
// With none, the stage's own camera is used.
void evaluate_camera(Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  const bool isolating = d.isolated_group > 0 && !d.video_export.writing;
  // The working view shows the user's overview camera instead of the document
  // camera whenever requested outside video export (works with or without a
  // camera layer so scroll/emaki layouts can always be inspected freely).
  d.working_camera.on = d.working_camera.asked && !d.video_export.writing;
  // Mark every contributing active camera layer as evaluated for build tracking.
  if (!isolating) {
    for (int layer : evaluation.lie) {
      if (const auto it = d.on_stage.shown.find(layer);
          it != d.on_stage.shown.end() && it->second.camera &&
          doc_layer_active_at(d, layer, now)) {
        it->second.eval_used = true;
      }
    }
  }
  const int camera = isolating ? 0 : camera_layer_now(d, evaluation.lie, now);
  DocUsedSet* cam_used = nullptr;
  if (camera > 0) {
    if (const auto it = d.on_stage.shown.find(camera);
        it != d.on_stage.shown.end()) {
      cam_used = &it->second.used;
    }
  }
  DocBuildTrackScope cam_track(d.build_track, camera, nullptr, cam_used);
  const DocCameraFrame frame =
      isolating ? doc_camera_frame_world(d, 0, now, (int)s.w, (int)s.h)
                : doc_blended_camera_of(d, now, (int)s.w, (int)s.h);
  math::double3 eye = frame.eye;
  const math::double3 look = frame.look, up = frame.up;
  double far = frame.far, fov = frame.fov;
  const double halfH = kStageBack * far * std::tan(0.5 * fov);
  const double aspect = double(s.w) / std::max(1.0, double(s.h));
  // Perspective <-> Orthographic blend: narrow FOV while dollying back so
  // frame height at `look` stays invariant across the entire transition.
  const bool pureOrtho = frame.orthoMix >= 0.999;
  if (!pureOrtho && frame.orthoMix > 0.001) {
    constexpr double kNearOrthoFov = 0.02;  // ~1.15 deg telephoto limit
    fov = fov + (kNearOrthoFov - fov) * frame.orthoMix;
    const double effDist = halfH / std::max(1e-5, std::tan(0.5 * fov));
    far = effDist / kStageBack;
    eye = look + (frame.round * math::double4{0, 0, effDist, 0}).xyz;
  }
  s.film->lookAt(eye, look, up);
  const double farClip =
      std::max(60.0 * std::max(1.0, far), length(eye) + 200.0);
  if (pureOrtho) {
    const double wide = halfH * aspect;
    s.film->setProjection(Camera::Projection::ORTHO, -wide, wide, -halfH, halfH,
                          kStageNear, farClip);
  } else {
    s.film->setProjection(fov * 360.0 / (double)TAU, aspect, kStageNear,
                          farClip);
  }
  s.film->setShift({0.0, 0.0});
  if (frame.shift.x != 0.0 || frame.shift.y != 0.0) {
    // Bake clip-space lens shift (2 * shift, matching Filament FCamera) into
    // the projection matrix so getProjectionMatrix(), desk_lay(), doc_seen(),
    // hit-testing, and worker FX all share one SSOT.
    math::mat4 shiftMat;
    shiftMat[3][0] = frame.shift.x * 2.0;
    shiftMat[3][1] = frame.shift.y * 2.0;
    s.film->setCustomProjection(shiftMat * s.film->getProjectionMatrix(),
                                shiftMat * s.film->getCullingProjectionMatrix(),
                                kStageNear, farClip);
  }
  lens_at(d, frame, eye, look);
  // Switch Stage views between the overview camera (`s.god`) and `s.film`.
  god_view(s, d.working_camera.on);
  if (d.working_camera.on) {
    working_view_shown(evaluation, math::double3{d.working_camera.focus[0],
                                                 d.working_camera.focus[1],
                                                 d.working_camera.focus[2]});
  }
  // In Boxcam overview (`working_camera.on`), keep the stage backdrop and 2D
  // world plane flat at world Z=0 (identity) so tilting a camera only tilts its
  // Boxcam frame and never warps the stage canvas itself. In Preview / export,
  // anchor the 2D screen rig to `s.film` so the backdrop always fills the frame.
  if (d.working_camera.on) {
    d.camera.facing = math::mat4{};
    d.camera.rig = math::mat4{};
  } else {
    const math::mat4 filmModel = s.film->getModelMatrix();
    constexpr double baseTanHalf = 12.0 / 45.0;
    const double rigScale =
        (pureOrtho ? far : 1.0) * std::tan(0.5 * fov) / baseTanHalf;
    const double rigHalfH = kStageBack * baseTanHalf * rigScale;
    const double rigHalfW = rigHalfH * aspect;
    d.camera.facing = math::mat4(filmModel.upperLeft());
    d.camera.rig =
        filmModel *
        math::mat4::translation(math::double3{-2.0 * frame.shift.x * rigHalfW,
                                              -2.0 * frame.shift.y * rigHalfH,
                                              -kStageBack}) *
        math::mat4::scaling(math::double3{rigScale, rigScale, rigScale});
  }
}

// The camera's lens is enabled on the stage's own view when solid layers are
// in it. Also toggles default GTAO off on pure 2D frames so flat scenes skip
// Filament's SSAO pass while 3D frames keep contact shading enabled.
void evaluate_depth_of_field(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const bool viewerAoOverride = std::any_of(
      d.look.viewApplied.begin(), d.look.viewApplied.end(),
      [](const std::string& t) {
        return t.find("\"ambientOcclusion\"") != std::string::npos;
      });
  if (!viewerAoOverride) {
    bool has3d = false;
    for (const EvaluatedLayer& item : evaluation.lies) {
      if (!item.on || !item.shown) continue;
      if (item.shown->solid || item.shown->shape || item.open ||
          item.shown->space == 3 || !item.shown->deep.empty()) {
        has3d = true;
        break;
      }
    }
    if (!has3d) {
      for (const auto& [_, fx] : d.effects.layerFx) {
        if (fx.solid) {
          has3d = true;
          break;
        }
      }
    }
    View::AmbientOcclusionOptions ao = s.view->getAmbientOcclusionOptions();
    if (ao.enabled != has3d) {
      ao.enabled = has3d;
      s.view->setAmbientOcclusionOptions(ao);
    }
  }
  if (s.viewerDofOverride) return;
  const std::vector<int>& sorts = evaluation.sorts;
  const bool hasDepthLayer =
      std::any_of(sorts.begin(), sorts.end(), [](int v) { return v != 0; });
  View::DepthOfFieldOptions lens = s.view->getDepthOfFieldOptions();
  if (lens.enabled != (d.camera.blurred && hasDepthLayer))
    lens.enabled = !lens.enabled, s.view->setDepthOfFieldOptions(lens);
}

}  // namespace motolii
