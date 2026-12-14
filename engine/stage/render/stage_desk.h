#ifndef MOTOLII_STAGE_RENDER_STAGE_DESK_H_
#define MOTOLII_STAGE_RENDER_STAGE_DESK_H_
// Desk viewport overlay bounds, camera framing, and pasteboard state.

#include <math/mat4.h>

#include <cstdint>
#include <string>
#include <vector>

namespace motolii {

struct DeskBox {
  bool active = false;
  float corners[8] = {};  // 4 corners (x,y) in composition px
  float pivot[2] = {}, top[2] = {}, center[2] = {};
  bool rotateHandle = true;
  uint32_t color = 0xFFB3C66B;
};

struct DeskCamera {
  float frame[8] = {};        // 4 corners (x,y) in composition px
  bool hasFrame = false;
  float look[2] = {};
  bool hasLook = false;
  float eye[2] = {};          // perspective lens eye in composition px
  float frustumBack[8] = {};  // orthographic back-plane corners
  bool hasEye = false, ortho = false, picked = false, handles = true, blended = false;
  bool isOutput = false;      // active output Boxcam framed by the rangefinder veil
  bool ghost = false;         // passive reference outline only (non-camera mode)
  float tether[4] = {};       // [anchorX, anchorY, centerX, centerY]
  bool hasTether = false;
};

struct StageDeskState {
  uint32_t w = 0, h = 0;
  double x = 0, y = 0, scale = 1, point = 1;
  filament::math::mat4 was, wasCulled;
  bool active = false, workingView = false, hideMarks = false;
  bool grid = false, safe = false, pivots = false;
  bool hasCrop = false, hasLasso = false, hasSnapX = false, hasSnapY = false;
  float crop[4] = {0, 0, 0, 0}, lasso[4] = {0, 0, 0, 0};
  float snapX = 0, snapY = 0;
  std::string grip;
  std::vector<float> guidesX, guidesY;
  std::vector<float> pivotPts;     // pairs (x, y) in comp px
  std::vector<float> pathPts;      // pairs (x, y) in comp px
  std::vector<float> pathHandles;  // quads (hx, hy, ox, oy) in comp px
  DeskBox picked, hover, parentBox, lockBox, camHoverBox;
  std::vector<DeskBox> multiBoxes;
  std::vector<DeskCamera> cameras;
};

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_STAGE_DESK_H_
