#ifndef MOTOLII_GPU_DAWN_PASS_H_
#define MOTOLII_GPU_DAWN_PASS_H_
// Pure Google Dawn render pass (fullscreen & mesh WGSL) and 3D Color+Depth
// intersection compositor. Operates directly on WGPUTextures without Filament.

#include <webgpu/webgpu.h>

#include <cstdint>
#include <memory>
#include <string>

#include "gpu/dawn_host.h"
#include "gpu/shared_image.h"

namespace motolii {

enum class DawnBlend : uint8_t {
  Replace = 0,
  AlphaOver,  // premultiplied src-over (1, 1 - srcA)
  Add,        // additive (1, 1)
  Mask,       // destination * srcA (AviUtl mask)
  Erase,      // destination * (1 - srcA) (Porter-Duff dst-out)
  AlphaAdd,   // RGB src-over, alpha additive
  Screen,     // screen RGB, src-over alpha
  Multiply,   // multiply RGB (dst, 1 - srcA), src-over alpha
};

// Maps legacy integer blend code (0..6) with `over` flag to DawnBlend.
inline DawnBlend dawn_blend_from_legacy(bool over, int blend) {
  if (!over) return DawnBlend::Replace;
  switch (blend) {
    case 1: return DawnBlend::Add;
    case 2: return DawnBlend::Mask;
    case 3: return DawnBlend::Erase;
    case 4: return DawnBlend::AlphaAdd;
    case 5: return DawnBlend::Screen;
    case 6: return DawnBlend::Multiply;
    default: return DawnBlend::AlphaOver;
  }
}

// Creation options for DawnPass beyond the standard 2D fullscreen case.
struct DawnPassOptions {
  uint32_t layered_mask = 0;  // bit i: texture_2d_array<f32>
  uint32_t depth_mask = 0;    // bit i: texture_depth_2d + sampler_comparison
  bool mesh = false;          // vertex buffer of kMeshCornerFloats floats/vert
  DawnBlend default_blend = DawnBlend::Replace;
};

// Per-draw parameters for DawnPass::draw_ex.
struct DawnDrawOptions {
  const void* uniform_data = nullptr;
  uint32_t uniform_bytes = 0;
  bool clear_target = true;
  bool flip_y = false;
  const int* viewport = nullptr;  // optional {x, y, w, h} top-left pixels
  int blend_override = -1;        // >= 0 overrides pass default DawnBlend
  int sampler_mode = 0;           // 0=linear, 1=nearest, 2=repeat, 3=mirror
  uint32_t target_layer = 0;      // slice index when target is a 2D array
  const float* mesh_corners = nullptr;
  uint32_t mesh_count = 0;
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
//   @group(0) @binding(2*i)     : texture_2d<f32> (or 2d_array / depth_2d)
//   @group(0) @binding(2*i + 1) : sampler (or sampler_comparison for depth)
//   @group(0) @binding(2*N)     : var<uniform> (optional when uniform_bytes > 0)
// Render pipelines are cached lazily per (target_format, DawnBlend) so a single
// DawnPass renders seamlessly onto BGRA8, RGBA8, and RGBA16F targets.
class DawnPass {
 public:
  // Floats per mesh corner: x, y, z, w, r, g, b, a, u, v.
  static constexpr uint32_t kMeshCornerFloats = 10;

  ~DawnPass();
  DawnPass(const DawnPass&) = delete;
  DawnPass& operator=(const DawnPass&) = delete;

  static std::unique_ptr<DawnPass> create(
      const DawnHost& host, const char* label, const char* fragment_wgsl,
      int texture_count, uint32_t uniform_bytes = 0,
      const DawnPassOptions& opts = {}, std::string* error = nullptr);

  // Compatibility overload preserving explicit target_format/blend call sites.
  static std::unique_ptr<DawnPass> create(
      const DawnHost& host, const char* label, const char* fragment_wgsl,
      WGPUTextureFormat target_format, int texture_count,
      uint32_t uniform_bytes = 0, DawnBlend blend = DawnBlend::Replace,
      std::string* error = nullptr);

  bool draw_ex(const DawnHost& host, WGPUTexture const* inputs, int input_count,
               WGPUTexture target, const DawnDrawOptions& opts = {}) const;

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
