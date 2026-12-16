// Camera evaluation pass: active camera projection, working overview camera,
// 2D rig transform, AO toggle, and depth-of-field state.
#include "document/evaluate/passes/evaluate_camera.h"

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include "document/document.h"
#include "document/edit/layer_edit.h"
#include "document/evaluate/camera.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/passes/evaluate_clipping.h"
#include "document/evaluate/relations.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "stage/render/render_layers.h"

namespace motolii {

namespace math = filament::math;

namespace {

math::mat4 rot_deg(double deg, math::double3 axis) {
  return math::mat4::rotation(deg * (double)TAU / 360.0, axis);
}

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
