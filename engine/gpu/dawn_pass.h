#ifndef MOTOLII_GPU_DAWN_PASS_H_
#define MOTOLII_GPU_DAWN_PASS_H_
// Pure Google Dawn fullscreen render pass and 3D Color+Depth intersection
// compositor. Operates directly on WGPUTextures without Filament interop.

#include <webgpu/webgpu.h>

#include <cstdint>
#include <memory>
#include <string>

#include "gpu/dawn_host.h"
#include "gpu/shared_image.h"

namespace motolii {

enum class DawnBlend : uint8_t {
  Replace = 0,
  AlphaOver,
  Add,
  Multiply,
  Screen,
};

// Shared Color (+ optional linear/NDC Depth) texture pair on the Dawn GPU bus.
struct DawnSurface {
  WGPUTexture color = nullptr;
  WGPUTexture depth = nullptr;
  uint32_t width = 0;
  uint32_t height = 0;
  WGPUTextureFormat color_format = WGPUTextureFormat_RGBA8Unorm;
};

// Compiles and executes a native WGSL fragment shader directly on DawnHost.
// Binding layout:
//   @group(0) @binding(2*i)     : texture_2d<f32> (input image i)
//   @group(0) @binding(2*i + 1) : sampler
//   @group(0) @binding(2*N)     : var<uniform> (optional when uniform_bytes > 0)
class DawnPass {
 public:
  ~DawnPass();
  DawnPass(const DawnPass&) = delete;
  DawnPass& operator=(const DawnPass&) = delete;

  static std::unique_ptr<DawnPass> create(
      const DawnHost& host, const char* label, const char* fragment_wgsl,
      WGPUTextureFormat target_format, int texture_count,
      uint32_t uniform_bytes = 0, DawnBlend blend = DawnBlend::Replace,
      std::string* error = nullptr);

  // Draws one fullscreen pass directly onto `target` on `host.queue()`.
  // When `flip_y` is true, vertex UVs flip vertically (zero extra passes) so
  // BottomLeft OpenGL/ANGLE images sample right-side up in Dawn.
  // Optional `viewport` `{x, y, w, h}` (top-left coordinates) restricts draw
  // output to a sub-rectangle of `target` (e.g. editor desk placement).
  bool draw(const DawnHost& host, WGPUTexture const* inputs, int input_count,
            WGPUTexture target, const void* uniform_data = nullptr,
            uint32_t uniform_bytes = 0, bool clear_target = true,
            bool flip_y = false, const int viewport[4] = nullptr) const;

  // Draws directly across SharedImages, handling GPU SharedFence acquire and
  // automatic Y-origin adaptation (flip_y when input/output origins differ).
  bool draw_shared(
      const DawnHost& host, SharedImage* const* inputs, int input_count,
      SharedImage& target, const void* uniform_data = nullptr,
      uint32_t uniform_bytes = 0, bool clear_target = true,
      SharedImageOrigin out_origin = SharedImageOrigin::TopLeft,
      const int viewport[4] = nullptr) const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit DawnPass(std::unique_ptr<Impl> impl);
};

// Composites two Color+Depth surfaces on Dawn with per-pixel depth ordering so
// independent 3D renderers (Filament, Three.js dawn.node, WGSL raymarchers)
// intersect cleanly in shared 3D space.
class DawnDepthCompositor {
 public:
  ~DawnDepthCompositor();
  DawnDepthCompositor(const DawnDepthCompositor&) = delete;
  DawnDepthCompositor& operator=(const DawnDepthCompositor&) = delete;

  static std::unique_ptr<DawnDepthCompositor> create(
      const DawnHost& host,
      WGPUTextureFormat color_format = WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureFormat depth_format = WGPUTextureFormat_R32Float,
      std::string* error = nullptr);

  // Composites `over` against `base` into `out` (both color and merged depth).
  // `reverse_z`: true when larger depth values are closer (Filament default);
  // false when smaller depth values are closer (standard [0,1] WebGPU depth).
  bool composite(const DawnHost& host, const DawnSurface& base,
                 const DawnSurface& over, const DawnSurface& out,
                 bool reverse_z = false) const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit DawnDepthCompositor(std::unique_ptr<Impl> impl);
};

}  // namespace motolii

#endif  // MOTOLII_GPU_DAWN_PASS_H_
