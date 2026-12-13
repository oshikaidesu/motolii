#ifndef MOTOLII_COMMUNITY_VISION_VISION_FX_H_
#define MOTOLII_COMMUNITY_VISION_VISION_FX_H_

// Layer effect adapter for .vision and .onnx recognition models (stackable in `fx`).

namespace filament {
class RenderTarget;
class Texture;
}  // namespace filament

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "community/quickjs/script.h"
#include "community/vision/vision_run.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

bool vision_fx_is(const std::string& file);
std::string vision_fx_title(const std::string& file);
std::vector<ScriptParameter> vision_fx_parameters(const std::string& file);

struct VisionFxRun {
  Stage* stage = nullptr;
  std::string file, instance_id;
  std::string numbers_key() const {
    return instance_id.empty() ? file : instance_id + ":" + file;
  }
  VisionSpec spec;
  bool valid = false;
  long long stamp = -1;
  int seen = -1;
  WGPUTexture read_wgpu = nullptr;
  uint32_t read_w = 0, read_h = 0;
  WGPUTexture out_wgpu = nullptr;
  uint32_t out_w = 0, out_h = 0;
  uint64_t lastHash = 0;
  std::vector<uint8_t> cachedOut;
  ~VisionFxRun();
};

std::shared_ptr<VisionFxRun> vision_fx_open(Stage& s, const std::string& entry);

void vision_fx_draw_step(Stage& s, VisionFxRun& r, filament::Texture* from,
                         filament::RenderTarget* to,
                         const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                         SharedImage* inputShared = nullptr,
                         SharedImage* outputShared = nullptr);

void register_vision_fx_runtime();

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_VISION_VISION_FX_H_
