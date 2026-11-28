#ifndef MOTOLII_STAGE_EFFECTS_SCREEN_COMPUTE_H_
#define MOTOLII_STAGE_EFFECTS_SCREEN_COMPUTE_H_

// General-purpose WebGPU compute shader effect pass: runs a WGSL `@compute`
// shader (including TypeGPU-compiled `.tgpu.js`) directly on Filament's Dawn
// device with zero CPU readback, writing into a storage texture imported into
// Filament (`Texture::Builder::import`) and optional persistent storage buffer.

#include <cstdint>
#include <memory>
#include <string>

#include "stage/effects/screen_fx.h"

namespace motolii {

struct ComputeProgram;
struct ComputeInstance;

// Returns true when WGSL code declares a 2D/general-purpose compute effect
// (uses `@compute` together with `texture_storage_2d`).
bool screen_compute_is_code(const std::string& wgsl);

// Compiles a Dawn WebGPU compute program for `fx` (`main` entry point, plus
// optional `step` entry point for persistent particle/simulation buffers).
std::shared_ptr<ComputeProgram> screen_compute_compile(Stage& s,
                                                       const ScreenFx& fx,
                                                       const std::string& wgsl,
                                                       std::string& why);

// Dispatches the compute shader on Filament's driver thread (passing `from`
// zero-copy when the shader declares a `texture_2d<f32>` input) and composites
// the resulting storage texture into `to`.
void screen_compute_draw(Stage& s, ScreenStack& st, ScreenFx& fx,
                         filament::Texture* from, filament::RenderTarget* to,
                         const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                         bool over);

// Releases per-instance compute buffers and imported storage texture.
void screen_compute_drop_instance(Stage& s,
                                  std::shared_ptr<ComputeInstance>& inst);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_SCREEN_COMPUTE_H_
