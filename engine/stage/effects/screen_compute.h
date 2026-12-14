#ifndef MOTOLII_STAGE_EFFECTS_SCREEN_COMPUTE_H_
#define MOTOLII_STAGE_EFFECTS_SCREEN_COMPUTE_H_
// Pure Dawn WebGPU compute shader effect pass (including TypeGPU `.tgpu.js`).

#include <cstdint>
#include <memory>
#include <string>

#include "stage/effects/screen_fx.h"

namespace motolii {

struct ComputeProgram;
struct ComputeInstance;

bool screen_compute_is_code(const std::string& wgsl);

std::shared_ptr<ComputeProgram> screen_compute_compile(Stage& s,
                                                       const ScreenFx& fx,
                                                       const std::string& wgsl,
                                                       std::string& why);

void screen_compute_wgpu(Stage& s, ScreenStack& st, ScreenFx& fx,
                         WGPUTexture from, WGPUTexture to,
                         const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                         bool over);

void screen_compute_drop_instance(Stage& s,
                                  std::shared_ptr<ComputeInstance>& inst);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_SCREEN_COMPUTE_H_
