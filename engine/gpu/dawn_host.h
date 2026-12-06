#ifndef MOTOLII_GPU_DAWN_HOST_H_
#define MOTOLII_GPU_DAWN_HOST_H_
// Motolii-owned Google Dawn host (WGPUInstance/Adapter/Device/Queue) that acts
// as the primary GPU foundation; Filament attaches as a child via platform().

#include <webgpu/webgpu.h>

#include <cstdint>
#include <memory>
#include <string>

namespace filament::backend {
class Platform;
}  // namespace filament::backend

namespace motolii {

class DawnHost {
 public:
  ~DawnHost();
  DawnHost(const DawnHost&) = delete;
  DawnHost& operator=(const DawnHost&) = delete;

  // Creates the shared Dawn instance, adapter, device, and Filament platform
  // bridge with all features required by Filament, ThorVG, and shared surfaces.
  static std::shared_ptr<DawnHost> create(std::string* error = nullptr);

  // Returns a non-owning Filament Platform that injects this host's Dawn
  // instance, adapter, and device into filament::Engine::Builder::platform().
  filament::backend::Platform* filament_platform();

  WGPUInstance instance() const;
  WGPUAdapter adapter() const;
  WGPUDevice device() const;
  WGPUQueue queue() const;

  // Validates WGSL directly on this Dawn device inside a validation error scope
  // without round-tripping through Filament's driver thread.
  bool validate_wgsl(const char* wgsl, std::string* error = nullptr) const;

  // Compiles and validates a WGSL module once inside a validation error scope.
  // Caller owns the returned module and must release it with
  // wgpuShaderModuleRelease(). Returns nullptr on failure.
  WGPUShaderModule create_validated_shader_module(
      const char* wgsl, const char* label = nullptr,
      std::string* error = nullptr) const;

  // Non-owning cached constant vertex shaders and standard samplers owned by
  // DawnHost (callers may AddRef if they can outlive the host).
  WGPUShaderModule fullscreen_vertex_shader() const;
  WGPUShaderModule mesh_vertex_shader() const;
  WGPUSampler standard_sampler(int mode) const;
  WGPUSampler depth_comparison_sampler() const;

  // Monotonic counter bumped whenever pooled or effect textures are released,
  // preventing pointer-ABA collisions in bind-group caches.
  uint64_t texture_gen() const;
  void bump_texture_gen() const;
  void release_texture(WGPUTexture& tex) const {
    if (tex) {
      wgpuTextureRelease(tex);
      tex = nullptr;
      bump_texture_gen();
    }
  }

  // Blocks until all commands submitted to `queue()` have completed.
  void wait_idle() const;

  // Allocates a 2D (or 2D-array when `depth_or_layers > 1`) Dawn texture.
  WGPUTexture create_texture(uint32_t w, uint32_t h, WGPUTextureFormat format,
                             WGPUTextureUsage usage,
                             const char* label = nullptr,
                             uint32_t depth_or_layers = 1) const;

  // Reads a 2D RGBA8/BGRA8/RGBA16F/RGBA32F texture back to CPU RGBA8 (tests,
  // export, pixel queries). When `flip_y` is true, rows are copied bottom-to-top.
  bool readback_rgba8(WGPUTexture texture, uint32_t w, uint32_t h,
                      uint8_t* out_rgba, bool flip_y = false) const;

  // Reads a 2D RGBA32F/RGBA16F/RGBA8/BGRA8 texture back to CPU float RGBA
  // (e.g. 32-bit float AE plugins). When `flip_y` is true, rows are copied
  // bottom-to-top.
  bool readback_rgba32f(WGPUTexture texture, uint32_t w, uint32_t h,
                        float* out_rgba, bool flip_y = false) const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit DawnHost(std::unique_ptr<Impl> impl);
};

}  // namespace motolii

#endif  // MOTOLII_GPU_DAWN_HOST_H_
