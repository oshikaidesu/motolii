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

  // Blocks until all commands submitted to `queue()` have completed.
  void wait_idle() const;

  // Allocates a 2D (or 2D-array when `depth_or_layers > 1`) Dawn texture.
  WGPUTexture create_texture(uint32_t w, uint32_t h, WGPUTextureFormat format,
                             WGPUTextureUsage usage,
                             const char* label = nullptr,
                             uint32_t depth_or_layers = 1) const;

  // Reads a 2D RGBA8/BGRA8/RGBA16F texture back to CPU RGBA8 (tests, export,
  // pixel queries). When `flip_y` is true, rows are copied bottom-to-top.
  bool readback_rgba8(WGPUTexture texture, uint32_t w, uint32_t h,
                      uint8_t* out_rgba, bool flip_y = false) const;

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit DawnHost(std::unique_ptr<Impl> impl);
};

}  // namespace motolii

#endif  // MOTOLII_GPU_DAWN_HOST_H_
