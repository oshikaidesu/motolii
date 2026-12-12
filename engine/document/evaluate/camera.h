#ifndef MOTOLII_DOCUMENT_EVALUATE_CAMERA_H_
#define MOTOLII_DOCUMENT_EVALUATE_CAMERA_H_
// camera.h: camera viewpoints, and the look of the canvas: color grading, lens
// effects, fog, room lighting and background.

#include <math/mat4.h>
#include <math/vec3.h>

#include <map>
#include <string>
#include <vector>

#include "stage/render/render_stage.h"

namespace filament {
class IndirectLight;
class Skybox;
}  // namespace filament

namespace motolii {

// Default distance of the stage's own orbital camera along +Z, in scene units.
inline constexpr double kStageBack = 6.0;
// Near clip plane of both the orbital and document cameras.
inline constexpr double kStageNear = 0.05;

struct Canvas2D;
struct Doc;

// The look of the whole stage as doc_look last applied it: its grade, the
// room that lights it and what is behind everything.
struct DocLook {
  // The stage's grade as last applied by doc_look. It is applied again only
  // when the grade changes.
  std::string graded;
  bool stageIsPbrNeutral = false;
  // Last viewer-settings JSON set applied to s.view so unchanged frames skip
  // resetting View options and re-parsing JSON.
  std::vector<std::string> viewApplied;
  bool viewInit = false;
  // The room's own light, as it was when the stage was opened.
  float roomLight = 0.f;
  // Which room lights the stage now (see doc_look).
  std::string roomIs;
  // Each room's IndirectLight, keyed by room name. Owned by the engine;
  std::map<std::string, filament::IndirectLight*> rooms;
  // Each room's Skybox, keyed by room name. Owned by the engine.
  std::map<std::string, filament::Skybox*> skies;
  // The KTX bytes each skybox texture keeps a pointer into.
  std::vector<std::vector<uint8_t>> skyBytes;
  // Runtime GPU-prefiltered HDR environments loaded from user .hdr files.
  std::map<std::string, HdrRoom> hdrRooms;
  // The room behind everything, once one is set.
  filament::Skybox* sky = nullptr;
  // Image (or >8-stop fallback) behind everything: drawn first without depth.
  Canvas2D* backdrop = nullptr;
  // Direct GPU-shaded solid/gradient backdrop (zero bitmap allocation, float32 precision).
  Mesh* backdropMesh = nullptr;
  filament::MaterialInstance* backdropLook = nullptr;
  float backdropAspect = 0.f;
  // The signature and reference height the backdrop was made with.
  std::string backdropIs;
  float backdropHigh = 1.f;
  // Cached layer IDs that have `.json` viewer-settings effects (invalidated in
  // doc_forget) so doc_look avoids a per-frame SQLite LIKE full scan.
  std::vector<int> jsonHolders;
  bool jsonHoldersValid = false;
};

// The camera the stage is seen through at the current time, as doc_evaluate
// last worked it out.
struct DocCamera {
  // The camera of the current time, against the stage's own camera, which is 6
  // units in front and 30 degrees high. rig is how the world is moved for the
  // camera, and a 2D layer moves with it. facing is only how the world is
  // turned, and a 2.5D layer keeps its own angle.
  filament::math::mat4 rig, facing;
  // True if the lens blurs what is off its focus. Applies to solid layers and
  // layers in the world only.
  bool blurred = false;
};

// The window's working camera
// Alight Motion's view without the camera. Never saved in the project.
struct DocWorkingCamera {
  // True when the window was asked to look through its working camera.
  bool asked = false;
  // The working camera's orbit around [focus], as yaw, pitch, and distance.
  double position[3] = {0.0, 0.0, 1.0};
  // World-space look-at target for Edit View panning (defaults to world origin).
  double focus[3] = {0.0, 0.0, 0.0};
  // True when the stage is seen through the working camera at this time (no
  // video export in progress; works with or without a camera layer).
  bool on = false;
};

// A viewpoint computed from a camera layer. `round` is the rotation matrix of
// the camera, `look` is the point it looks at, `eye` is the position of the
// viewer, `up` is the up direction, `far` is the distance of the eye as a
// multiple of the canvas's default distance, and `fov` is the vertical field of
// view in radians.
struct DocViewCamera {
  filament::math::mat4 round;
  filament::math::double3 look, eye, up;
  double far, fov;
  bool ortho = false;
};
// Full camera frame geometry in world space, including lens shift (Filament's
// 2x clip-space shift), projection, and depth-of-field parameters. Shared by
// evaluate_camera, d.camera.rig, GPU/Dart gizmos, doc_point, and Depth radar.
struct DocCameraFrame {
  filament::math::mat4 round;
  filament::math::double3 look{0.0}, eye{0.0, 0.0, kStageBack}, up{0.0, 1.0, 0.0};
  filament::math::double3 frameCenter{0.0};
  filament::math::double3 rightVec{0.0}, upVec{0.0};
  filament::math::double3 corners[4] = {};
  filament::math::double2 shift{0.0, 0.0};
  double far = 1.0, fov = 2.0 * 0.260602391747341;
  double size = 1.0, perspective = 50.0, depthBlur = 0.0;
  double focus = 0.0, aperture = 0.0, blurLevel = 1.0;
  double orthoMix = 0.0;
  bool ortho = false;
  bool blended = false;
  int activeCamera = 0;
};
// Orthonormal right-handed parent + Each-group rotation matrix for `camera`.
filament::math::mat4 doc_camera_parent_rot(Doc& d, int camera, double now);
// Returns the viewpoint of camera layer `camera` at time `now`. Camera 0 means
// the canvas's own camera. The viewpoint looks at the layer's position from a
// direction set by its rotate_y (around the vertical axis), rotate_x (up and
// down) and rotate (roll). The eye is `distance` times the default distance of
// 6 units away, and the field of view of 30 degrees narrows with `zoom`.
DocViewCamera doc_view_camera_of(Doc& d, int camera, double now);
// Computes the complete world-space frame of a single camera layer (0 = default
// stage camera) at `now` for an output canvas of `w x h`.
DocCameraFrame doc_camera_frame_world(Doc& d, int camera, double now, int w,
                                      int h);
// Evaluates all active camera layers bottom-to-top using each camera's opacity
// as a Cinemachine-style blend weight (0 = skipped, 1 = full override).
DocCameraFrame doc_blended_camera_of(Doc& d, double now, int w, int h);
// Resolves a camera's Z-target world-space anchor at `now` (including parent
// chains and eased target-layer transitions). Returns (0,0,0) when unlocked.
filament::math::double3 doc_camera_target_anchor(Doc& d, int camera,
                                                 double now);
// Returns the topmost active camera layer with opacity > 0 at `now`, or 0.
int doc_active_camera(Doc& d, double now);
// Returns the active visible in-range `environment` layer at `now` (last in
// stacking order), or 0 (Stage) when none is active.
int doc_active_environment(Doc& d, double now);
// Reads a word property from the active `environment` layer at `now`, falling
// back to Stage (layer 0) when unset.
std::string doc_env_word(Doc& d, const char* name, double now);
// Reads a numeric property from the active `environment` layer at `now`,
// falling back to Stage (layer 0) and then `def`.
double doc_env_number(Doc& d, const char* name, double now, double def);
// Scale applied to the 2D screen-space rig at -kStageBack so 2D layers keep a
// constant on-screen size regardless of camera FOV or orthographic distance.
double doc_camera_rig_scale(Doc& d, int camera, const DocViewCamera& seen,
                            bool working_view);
// Applies the look of the project to the canvas: color grading, bloom and lens
// flare, vignette, fog, ambient occlusion and screen space reflections from the
// Filament settings files on the canvas and on layers (all off, and a linear
// tone mapper, without one), then room lighting and the background, which are
// properties of layer 0, the canvas itself.
void doc_look(Doc& d);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_CAMERA_H_
