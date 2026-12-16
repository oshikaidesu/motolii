#ifndef MOTOLII_DOCUMENT_EVALUATE_CAMERA_H_
#define MOTOLII_DOCUMENT_EVALUATE_CAMERA_H_
// Camera viewpoints, projection frames, and stage look (grading, IBL, backdrop).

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

inline constexpr double kStageBack = 6.0;
inline constexpr double kStageNear = 0.05;
inline constexpr double kCameraBaseTanHalf = 12.0 / 45.0;

struct Canvas2D;
struct Doc;

struct DocLook {
  std::string graded;
  bool stageIsPbrNeutral = false;
  std::vector<std::string> viewApplied;
  bool viewInit = false;
  float roomLight = 0.f;
  std::string roomIs;
  std::map<std::string, filament::IndirectLight*> rooms;
  std::map<std::string, filament::Skybox*> skies;
  // Backing KTX bytes referenced by skybox textures.
  std::vector<std::vector<uint8_t>> skyBytes;
  std::map<std::string, HdrRoom> hdrRooms;
  filament::Skybox* sky = nullptr;
  Canvas2D* backdrop = nullptr;
  Mesh* backdropMesh = nullptr;
  filament::MaterialInstance* backdropLook = nullptr;
  float backdropAspect = 0.f;
  std::string backdropIs;
  float backdropHigh = 1.f;
  std::vector<int> jsonHolders;
  bool jsonHoldersValid = false;
};

struct DocCamera {
  // rig transforms 2D layers with the camera; facing only rotates 2.5D layers.
  filament::math::mat4 rig, facing;
  bool blurred = false;
};

// Transient editor overview camera; never saved in the project.
struct DocWorkingCamera {
  bool asked = false;
  double position[3] = {0.0, 0.0, 1.0};
  double focus[3] = {0.0, 0.0, 0.0};
  bool on = false;
  bool show_2d_overlay = true;
  double onion_opacity(int space) const {
    return (on && space == 2) ? (show_2d_overlay ? 0.28 : 0.0) : 1.0;
  }
};

struct DocViewCamera {
  filament::math::mat4 round;
  filament::math::double3 look, eye, up;
  double far, fov;
  bool ortho = false;
};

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

filament::math::mat4 doc_camera_parent_rot(Doc& d, int camera, double now);
DocViewCamera doc_view_camera_of(Doc& d, int camera, double now);
DocCameraFrame doc_camera_frame_world(Doc& d, int camera, double now, int w = 0,
                                      int h = 0);
DocCameraFrame doc_blended_camera_of(Doc& d, double now, int w = 0, int h = 0);
filament::math::double3 doc_camera_target_anchor(Doc& d, int camera,
                                                 double now);
int doc_active_camera(Doc& d, double now);
int doc_active_environment(Doc& d, double now);
std::string doc_env_word(Doc& d, const char* name, double now);
double doc_env_number(Doc& d, const char* name, double now, double def);
double doc_camera_rig_scale(Doc& d, int camera, const DocViewCamera& seen,
                            bool working_view);
double doc_camera_effective_focal(Doc& d, int camera, double now);
void doc_look(Doc& d);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_CAMERA_H_
