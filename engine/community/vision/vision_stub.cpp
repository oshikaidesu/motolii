// Non-Apple stub for Vision.framework calls (ONNX Runtime path still works cross-platform).
#include "community/vision/vision_run.h"

namespace motolii {

bool vision_mask_mac(const std::string&, const uint8_t*, int, int,
                     std::vector<float>&, std::string& why) {
  why = "Apple Vision is only available on macOS; use an .onnx model instead";
  return false;
}

bool vision_detect(const std::string&, const uint8_t*, int, int,
                   VisionDetections&, std::string& why) {
  why = "Apple Vision detection is only available on macOS";
  return false;
}

}  // namespace motolii
