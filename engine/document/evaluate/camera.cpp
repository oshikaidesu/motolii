#include "document/evaluate/camera.h"

#include <math/mat3.h>
#include <math/mat4.h>
#include <math/quat.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <sqlite3.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <mutex>
#include <numeric>
#include <sstream>
#include <string>
#include <unordered_map>
#include <vector>

#include "base/color.h"
#include "base/file_read.h"
#include "shelf/fx_entry.h"
#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/passes/evaluate_camera.h"
#include "document/evaluate/passes/evaluate_clipping.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/material.h"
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
using filament::Skybox;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

// Throttle stat() to 250ms per files_changed() generation.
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

constexpr double kCameraBaseTanHalf = 12.0 / 45.0;

math::mat4 rot_deg(double deg, math::double3 axis) {
  return math::mat4::rotation(deg * (double)TAU / 360.0, axis);
}

std::string env_word_on(Doc& d, int envLayer, const char* name) {
  const std::string w = doc_word(d, envLayer, name);
  return (w.empty() && envLayer > 0) ? doc_word(d, 0, name) : w;
}

double env_number_on(Doc& d, int envLayer, const char* name, double now,
                     double def) {
  return envLayer > 0
             ? doc_number(d, envLayer, name, now, doc_number(d, 0, name, now, def))
             : doc_number(d, 0, name, now, def);
}

std::string canonical_room_name(const std::string& raw) {
  if (raw.empty()) return "lightroom";
  if (raw == "studio_small_02_2k") return "small_studio";
  return raw;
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
  if (p <= 0.005) return 0.0;
  return p <= 0.5 ? (p / 0.5) : std::pow(p / 0.5, 2.0);
}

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
    e.fov = 2.0 * std::atan(
                      e.ortho ? kCameraBaseTanHalf
                              : std::max(1e-4, kCameraBaseTanHalf * scale));
    // Hold Boxcam frame height constant across 0..100% perspective (dolly-zoom).
    e.far = e.ortho ? size : size / scale;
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
      f.ortho = f.perspective <= 0.5;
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

int doc_active_environment(Doc& d, double now) {
  int envLayer = 0;
  for (int layer : doc_layers(d))
    if (doc_word(d, layer, "kind") == "environment" &&
        doc_layer_active_at(d, layer, now))
      envLayer = layer;
  return envLayer;
}

std::string doc_env_word(Doc& d, const char* name, double now) {
  return env_word_on(d, doc_active_environment(d, now), name);
}

double doc_env_number(Doc& d, const char* name, double now, double def) {
  return env_number_on(d, doc_active_environment(d, now), name, now, def);
}

void doc_look(Doc& d) {
  Stage& s = *d.stage;
  const int envLayer = doc_active_environment(d, s.now);
  const auto envWord = [&](const char* name) {
    return env_word_on(d, envLayer, name);
  };
  const auto envNumber = [&](const char* name, double def) {
    return env_number_on(d, envLayer, name, s.now, def);
  };
  std::vector<std::string> told;
  if (!d.look.jsonHoldersValid) {
    d.look.jsonHolders = {0};
    doc_core_refresh(d);
    for (const auto& [lid, _] : d.core.layers()) {
      const core::Layer* l = lid > 0 ? doc_core_committed_layer(d, lid) : nullptr;
      if (!l) continue;
      if (const auto fxIt = l->properties.find("fx");
          fxIt != l->properties.end() && fxIt->second.hasWord &&
          fxIt->second.word.find(".json") != std::string::npos)
        d.look.jsonHolders.push_back(lid);
    }
    std::sort(d.look.jsonHolders.begin() + 1, d.look.jsonHolders.end());
    d.look.jsonHoldersValid = true;
  }
  for (const int h : d.look.jsonHolders) {
    if (h > 0 && (doc_word(d, h, "kind") != "environment" ||
                  !doc_layer_active_at(d, h, s.now)))
      continue;
    for (const std::string& file :
         h == 0 ? script_files(doc_word(d, 0, "script"))
                : doc_fx_list(d, h, true))
      if (DocScript* sc = doc_script_of(d, file); sc && sc->viewer)
        told.push_back(viewer_said(file, sc->parameters, [&](size_t k) {
          return doc_number(d, h, sc->names[k].c_str(), s.now,
                            sc->parameters[k].usual);
        }));
  }
  const bool theirs = std::any_of(told.begin(), told.end(), [](const std::string& t) {
    return t.find("\"colorGrading\"") != std::string::npos;
  });
  std::string tmWord = envWord("tone_mapping");
  if (tmWord.empty()) tmWord = "pbr_neutral";
  std::string key = theirs ? "json:" : "tm:" + tmWord;
  if (theirs)
    for (const std::string& t : told) key += t;
  if (d.look.graded != key) {
    d.look.stageIsPbrNeutral = stage_apply_color_grading(s, tmWord, told);
    d.look.graded = key;
  }
  stage_set_tone_keep(s, d.look.stageIsPbrNeutral ? 1.f : 0.f);
  if (!d.look.viewInit || d.look.viewApplied != told) {
    stage_apply_view_options(s, told);
    d.look.viewApplied = told;
    d.look.viewInit = true;
  }
  if (d.look.roomLight <= 0.f)
    d.look.roomLight = stage_indirect_light_intensity(s);
  const auto resolveFile = [&](const std::string& raw) -> std::string {
    if (raw.empty()) return "";
    std::filesystem::path p(raw);
    if (p.is_relative() && d.file)
      if (const char* db = sqlite3_db_filename(d.file, "main"); db && *db)
        p = std::filesystem::path(db).parent_path() / p;
    return p.generic_string();
  };
  const std::string hdrFile = resolveFile(envWord("hdr_file"));
  const std::string which = canonical_room_name(envWord("room"));
  const std::string roomKey =
      hdrFile.empty() ? which
                      : "hdr:" + hdrFile + "@" +
                            std::to_string(cached_file_mtime(hdrFile));
  if (roomKey != d.look.roomIs) {
    auto& made = d.look.rooms;
    if (!d.look.roomIs.empty() || made.empty())
      made.emplace(d.look.roomIs.empty() ? "lightroom" : d.look.roomIs,
                   stage_scene_get_ibl(s.scene));
    if (!hdrFile.empty()) {
      auto it = d.look.hdrRooms.find(roomKey);
      if (it == d.look.hdrRooms.end()) {
        HdrRoom hr;
        if (hdr_room(s, hdrFile.c_str(), d.look.roomLight, &hr, HdrRoomOptions{})) {
          it = d.look.hdrRooms.emplace(roomKey, hr).first;
          made[roomKey] = hr.light;
          d.look.skies[roomKey] = hr.sky;
        }
      }
      if (it != d.look.hdrRooms.end() && it->second.light)
        stage_scene_set_ibl(s.scene, it->second.light);
    } else if (const auto found = made.find(roomKey); found != made.end()) {
      stage_scene_set_ibl(s.scene, found->second);
    } else if (room(s, ("out/" + which + "/" + which + "_ibl.ktx").c_str(),
                    d.look.roomLight)) {
      made[roomKey] = stage_scene_get_ibl(s.scene);
    }
    d.look.roomIs = roomKey;
  }
  if (stage_scene_get_ibl(s.scene))
    stage_set_indirect_light_params(
        s, d.look.roomLight * 0.48f * (float)envNumber("environment", 1.0),
        (float)(envNumber("environment_rotate", 0.0) * (double)TAU / 360.0));
  d.effects.screen.sounds = [&d](const std::string& file, const std::string& name,
                                 bool fft, int wide) {
    return doc_sound_now(d, 0, file, name, fft, wide);
  };
  d.effects.screen.words = [&d](const std::string& file, const std::string& name,
                                const std::string& def) {
    std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
    const std::string key =
        doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
    std::string stored;
    return doc_word_stored(d, 0, key.c_str(), stored) ? stored : def;
  };
  d.effects.screen.compH = (uint32_t)std::lround(std::max(1.0, doc_comp_high(d)));
  stage_effects(
      s, d.effects.screen, doc_word(d, 0, "script"),
      [&d](const std::string& file, const std::string& name, double usual) {
        // Runs mid-draw without d.lock held.
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        static const char* const mice[] = {"pointer", "center", "mouse", "point"};
        if (const int t = (int)doc_number(d, 0, "follow", 0, 0);
            t > 0 && name.size() > 2 && name[name.size() - 2] == '_')
          for (const char* mouse : mice)
            if (name.compare(0, name.size() - 2, mouse) == 0) {
              double frame[8];
              if (!doc_knows(d, t, nullptr, nullptr, nullptr, false) ||
                  !doc_frame(d, t, d.stage->now, frame))
                break;
              const bool across = name.back() == 'x';
              const StageSpace sp = stage_space(*d.stage);
              const double at = across ? frame[0] / sp.w : frame[1] / sp.h;
              return !strcmp(mouse, "pointer")
                         ? (across ? 2.0 * at - 1.0 : 1.0 - 2.0 * at)
                         : at;
            }
        if (name == "clip_time") return d.stage->now;
        if (name == "clip_length") return doc_seconds(d);
        const std::string srcPath = fx_entry_path(file);
        const std::string paramKey =
            doc_screen_parameter(srcPath, name, fx_entry_id(file));
        if (const std::string chosen = doc_word(d, 0, paramKey.c_str());
            !chosen.empty())
          if (const DocScript* sc = doc_script_of(d, srcPath))
            for (const ScriptParameter& sp : sc->parameters) {
              if (sp.name != name || sp.kind != "select" || sp.words.empty())
                continue;
              std::istringstream ws(sp.words);
              std::string tok;
              for (int idx = 0; ws >> tok; ++idx)
                if (tok == chosen) return (double)idx;
              break;
            }
        return doc_number(d, 0, paramKey.c_str(), d.stage->now, usual);
      },
      [&d](const std::string& file, const std::string& name) -> WGPUTexture {
        std::lock_guard<std::recursive_timed_mutex> hold(d.lock);
        const std::string key =
            doc_screen_parameter(fx_entry_path(file), name, fx_entry_id(file));
        return doc_layer_picture_wgpu(
            d, (int)std::lround(doc_number(d, 0, key.c_str(), d.stage->now, 0)));
      });
  const std::string behindMode = envWord("behind");
  const bool behindHdr = behindMode == "hdr", behindImage = behindMode == "image";
  const std::string behind = envWord("background"),
                    bgGrad = envWord("background_gradient"),
                    bgBlend = envWord("gradient_blend"),
                    bgMedia = resolveFile(envWord("background_media"));
  const double bgAngle = envNumber("background_angle", 0.0);

  if (!s.transparentStage && behindHdr) {
    Skybox*& sky = d.look.skies[d.look.roomIs];
    if (!sky && hdrFile.empty()) {
      d.look.skyBytes.push_back(
          read_bytes("out/" + which + "/" + which + "_skybox.ktx"));
      if (const auto& bytes = d.look.skyBytes.back(); !bytes.empty())
        sky = stage_create_ktx_skybox(s, bytes.data(), (uint32_t)bytes.size(),
                                      d.look.roomLight, true);
    }
    stage_set_scene_skybox(s, sky);
  } else {
    stage_set_scene_skybox(s, nullptr);
  }

  const bool wantBackdrop = !s.transparentStage && !behindHdr &&
                            (behindImage ? !bgMedia.empty() : !behind.empty());
  const float stageAspect = (float)stage_space(s).aspect();
  const std::string backdropKey =
      !wantBackdrop ? std::string{}
      : behindImage ? "img:" + bgMedia + "@" +
                          std::to_string(cached_file_mtime(bgMedia))
                    : "col:" + behind + "|" + bgGrad + "|" + bgBlend + "|" +
                          std::to_string(std::llround(bgAngle * 10.0)) + "|" +
                          std::to_string(std::llround(stageAspect * 1000.0));
  constexpr float kRigBackdropHigh =
      (float)(2.0 * kStageBack * kCameraBaseTanHalf * 1.002);
  const auto dropFlatBackdrop = [&]() {
    if (d.look.backdrop)
      canvas_off(s, d.look.backdrop), d.look.backdrop = nullptr;
  };
  const auto dropShaderBackdrop = [&]() {
    if (!d.look.backdropMesh) return;
    take_off(s, d.look.backdropMesh);
    delete d.look.backdropMesh;
    d.look.backdropMesh = nullptr;
    d.look.backdropLook = nullptr;
    d.look.backdropAspect = 0.f;
  };
  const auto makeFlatBackdrop = [&](float3 baseColor, const Canvas2DFx& fx) {
    dropShaderBackdrop();
    dropFlatBackdrop();
    if ((d.look.backdrop =
             flat(s, "rect", stageAspect, mat4f{}, kRigBackdropHigh, baseColor,
                  "opaque", float4{0.f}, fx))) {
      stage_set_backdrop_order(s, d.look.backdrop->sheet);
      stage_mi_set_depth(d.look.backdrop->look, false, false);
      d.look.backdropHigh = kRigBackdropHigh;
    }
  };
  if (backdropKey != d.look.backdropIs) {
    if (!wantBackdrop) {
      dropFlatBackdrop();
      dropShaderBackdrop();
    } else if (behindImage) {
      Canvas2DFx fx{};
      fx.media = bgMedia;
      makeFlatBackdrop(float3{0.f}, fx);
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
        ramp.push_back({rgba[0], rgba[1], rgba[2], rgba[3]});
        rampAt.push_back(
            mark == std::string::npos
                ? -1.f
                : std::clamp(std::strtof(tok.c_str() + mark + 1, nullptr), 0.f,
                             1.f));
      }
      const bool hasExplicit = std::any_of(
          rampAt.begin(), rampAt.end(), [](float v) { return v >= 0.f; });
      for (size_t i = 0; i < rampAt.size(); ++i) {
        if (ramp.size() == 1)
          rampAt[i] = 0.f;
        else if (!hasExplicit || rampAt[i] < 0.f)
          rampAt[i] = (float)i / (float)(ramp.size() - 1);
        if (i > 0) rampAt[i] = std::max(rampAt[i], rampAt[i - 1]);
      }
      const int blendIdx = bgBlend == "oklab"   ? 1
                           : bgBlend == "hue"   ? 2
                           : bgBlend == "steps" ? 3
                                                : 0;
      if (ramp.size() >= 1 && ramp.size() <= 8) {
        dropFlatBackdrop();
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
            stage_set_backdrop_order(s, m);
            stage_mi_set_depth(look, false, false);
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
          for (size_t i = 0; i < ramp.size(); ++i)
            stops[i] = {ramp[i].x, ramp[i].y, ramp[i].z, rampAt[i]};
          stage_param_float4s(d.look.backdropLook, "stops", stops, 8);
          stage_param_float4(
              d.look.backdropLook, "info",
              {(float)ramp.size(), bgGrad == "radial" ? 1.f : 0.f,
               (float)(bgAngle * (TAU / 360.0)), stageAspect});
          stage_param_float(d.look.backdropLook, "blend", (float)blendIdx);
        }
      } else if (ramp.size() > 8) {
        Canvas2DFx fx{};
        const float3 baseColor = ramp[0].xyz;
        fx.ramp = std::move(ramp);
        if (hasExplicit) fx.rampAt = std::move(rampAt);
        fx.radial = bgGrad == "radial";
        fx.rampAngle = (float)bgAngle;
        fx.rampBlend = blendIdx;
        makeFlatBackdrop(baseColor, fx);
      } else {
        dropFlatBackdrop();
        dropShaderBackdrop();
      }
    }
    d.look.backdropIs = backdropKey;
  }
  Mesh* bm = d.look.backdropMesh
                 ? d.look.backdropMesh
                 : (d.look.backdrop ? d.look.backdrop->sheet : nullptr);
  s.backdropMesh = bm;
  s.backdropHigh = bm ? d.look.backdropHigh : 0.f;
  s.backdropAspect = bm ? stageAspect : 0.f;
  if (bm) stage_fit_backdrop(s, s.camera);
}

namespace {

int camera_layer_now(Doc& d, const std::vector<int>& lie, double now,
                     int group = 0) {
  int camera = 0;
  for (int layer : lie) {
    if (group > 0 && layer != group && !doc_is_descendant_of(d, layer, group))
      continue;
    if (d.on_stage.shown.count(layer) && d.on_stage.shown[layer].camera &&
        doc_layer_active_at(d, layer, now) &&
        doc_number(d, layer, "opacity", now, 1.0) > 1e-6)
      camera = layer;
  }
  return camera;
}

// Scale shutter with f-number to keep exposure constant at f/16 1/125s.
void lens_at(Doc& d, const DocCameraFrame& frame, math::double3 eye,
             math::double3 look) {
  Stage& s = *d.stage;
  d.camera.blurred = !d.working_camera.on && frame.aperture > 0.0;
  const double stop = std::max(frame.aperture, 0.5);
  stage_view_set_dof_coc_scale(s.view, (float)frame.blurLevel);
  stage_cam_set_exposure(s.film, d.camera.blurred ? (float)stop : 16.f,
                         d.camera.blurred
                             ? (float)(stop * stop / (16.0 * 16.0 * 125.0))
                             : 1.f / 125.f,
                         100.f);
  stage_cam_set_focus(
      s.film, (float)(frame.focus > 0.0 ? frame.focus : length(eye - look)));
}

void working_view_shown(Evaluation& evaluation, const math::double3& focus) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const math::mat4 about = rot_deg(d.working_camera.position[0], {0, 1, 0}) *
                           rot_deg(d.working_camera.position[1], {1, 0, 0});
  stage_cam_look_at(
      s.camera,
      focus +
          (about *
           math::double4{0, 0, kStageBack * d.working_camera.position[2], 0})
              .xyz,
      focus, (about * math::double4{0, 1, 0, 0}).xyz);
  // Match default 45mm vertical FOV so entering Edit View has no scale jump.
  const double workingFovDeg =
      2.0 * std::atan(kCameraBaseTanHalf) * 360.0 / (double)TAU;
  stage_cam_set_perspective(
      s.camera, workingFovDeg, stage_space(s).aspect(), kStageNear,
      std::max(60.0 * std::max(1.0, d.working_camera.position[2]),
               length(focus) + 200.0));
}

}  // namespace

int doc_active_camera(Doc& d, double now) {
  return camera_layer_now(d, doc_laid(d), now);
}

double doc_camera_rig_scale(Doc& d, int camera, const DocViewCamera& seen,
                            bool working_view) {
  if (working_view) return 1.0;
  return (camera > 0 && seen.ortho ? seen.far : 1.0) * std::tan(0.5 * seen.fov) /
         kCameraBaseTanHalf;
}

void evaluate_camera(Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const double now = evaluation.now;
  const bool isolating = d.isolated_group > 0 && !d.video_export.writing;
  const bool editView = d.working_camera.asked && !d.video_export.writing;
  d.working_camera.on = editView;
  const int camera =
      camera_layer_now(d, evaluation.lie, now, isolating ? d.isolated_group : 0);
  for (int layer : evaluation.lie)
    if (const auto it = d.on_stage.shown.find(layer);
        it != d.on_stage.shown.end() && it->second.camera &&
        (!isolating || layer == d.isolated_group ||
         doc_is_descendant_of(d, layer, d.isolated_group)) &&
        doc_layer_active_at(d, layer, now))
      it->second.eval_used = true;
  DocUsedSet* cam_used = nullptr;
  if (camera > 0)
    if (const auto it = d.on_stage.shown.find(camera);
        it != d.on_stage.shown.end())
      cam_used = &it->second.used;
  DocBuildTrackScope cam_track(d.build_track, camera, nullptr, cam_used);
  const DocCameraFrame frame =
      isolating ? doc_camera_frame_world(d, camera, now)
                : doc_blended_camera_of(d, now);
  math::double3 eye = frame.eye;
  const math::double3 look = frame.look, up = frame.up;
  double far = frame.far, fov = frame.fov;
  const double halfH = kStageBack * far * std::tan(0.5 * fov);
  const double aspect = stage_space(s).aspect();
  // Narrow FOV while dollying back so ortho/perspective blend holds frame height.
  const bool pureOrtho = frame.orthoMix >= 0.999;
  if (!pureOrtho && frame.orthoMix > 0.001) {
    constexpr double kNearOrthoFov = 0.02;  // ~1.15 deg telephoto limit
    fov += (kNearOrthoFov - fov) * frame.orthoMix;
    const double effDist = halfH / std::max(1e-5, std::tan(0.5 * fov));
    far = effDist / kStageBack;
    eye = look + (frame.round * math::double4{0, 0, effDist, 0}).xyz;
  }
  stage_cam_look_at(s.film, eye, look, up);
  const double farClip =
      std::max(60.0 * std::max(1.0, far), length(eye) + 200.0);
  if (pureOrtho) {
    const double wide = halfH * aspect;
    stage_cam_set_ortho(s.film, -wide, wide, -halfH, halfH, kStageNear,
                        farClip);
  } else {
    stage_cam_set_perspective(s.film, fov * 360.0 / (double)TAU, aspect,
                              kStageNear, farClip);
  }
  stage_cam_set_shift(s.film, {0.0, 0.0});
  if (frame.shift.x != 0.0 || frame.shift.y != 0.0) {
    // Bake 2*shift into projection matrix so all projection consumers stay consistent.
    math::mat4 shiftMat;
    shiftMat[3][0] = frame.shift.x * 2.0;
    shiftMat[3][1] = frame.shift.y * 2.0;
    stage_cam_set_custom_proj(s.film, shiftMat * stage_cam_proj(s.film),
                              shiftMat * stage_cam_culling_proj(s.film),
                              kStageNear, farClip);
  }
  lens_at(d, frame, eye, look);
  god_view(s, editView);
  if (editView) {
    working_view_shown(evaluation, {d.working_camera.focus[0],
                                    d.working_camera.focus[1],
                                    d.working_camera.focus[2]});
  }
  const math::mat4 filmModel = stage_cam_model(s.film);
  // In Edit View, anchor the 2D onion overlay coplanar with the Boxcam frame.
  const double rigScale =
      editView
          ? halfH / (kStageBack * kCameraBaseTanHalf)
          : (pureOrtho ? far : 1.0) * std::tan(0.5 * fov) / kCameraBaseTanHalf;
  const double rigHalfH =
      editView ? halfH : kStageBack * kCameraBaseTanHalf * rigScale;
  const double rigZ = editView ? -kStageBack * far : -kStageBack;
  d.camera.facing = math::mat4(filmModel.upperLeft());
  d.camera.rig =
      filmModel *
      math::mat4::translation(math::double3{
          -2.0 * frame.shift.x * rigHalfH * aspect,
          -2.0 * frame.shift.y * rigHalfH, rigZ}) *
      math::mat4::scaling(math::double3{rigScale, rigScale, rigScale});
}

void evaluate_depth_of_field(const Evaluation& evaluation) {
  Doc& d = evaluation.d;
  Stage& s = evaluation.s;
  const bool viewerAoOverride = std::any_of(
      d.look.viewApplied.begin(), d.look.viewApplied.end(),
      [](const std::string& t) {
        return t.find("\"ambientOcclusion\"") != std::string::npos;
      });
  if (!viewerAoOverride) {
    const bool has3d =
        std::any_of(evaluation.lies.begin(), evaluation.lies.end(),
                    [](const EvaluatedLayer& item) {
                      return item.on && item.shown &&
                             (item.shown->solid || item.shown->shape ||
                              item.open || item.shown->space == 3 ||
                              !item.shown->deep.empty());
                    }) ||
        std::any_of(d.effects.layerFx.begin(), d.effects.layerFx.end(),
                    [](const auto& kv) { return kv.second.solid != nullptr; });
    stage_view_set_ao_flag(s.view, has3d);
  }
  if (s.viewerDofOverride) return;
  const bool hasDepthLayer = std::any_of(
      evaluation.sorts.begin(), evaluation.sorts.end(),
      [](int v) { return v != 0; });
  stage_view_set_dof_enabled(s.view, d.camera.blurred && hasDepthLayer);
}

}  // namespace motolii
