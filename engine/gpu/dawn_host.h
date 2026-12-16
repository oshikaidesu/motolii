#ifndef MOTOLII_GPU_DAWN_HOST_H_
#define MOTOLII_GPU_DAWN_HOST_H_
// Motolii-owned Google Dawn host (WGPUInstance/Adapter/Device/Queue) acting as
// the primary GPU foundation for Dawn passes, Skia Graphite, ANGLE, and modules.

#include <webgpu/webgpu.h>

#include <cstdint>
#include <memory>
#include <string>

namespace motolii {

class DawnHost {
 public:
  ~DawnHost();
  DawnHost(const DawnHost&) = delete;
  DawnHost& operator=(const DawnHost&) = delete;

  // Creates the shared Dawn instance, adapter, and device with all features
  // required by Dawn passes, Skia Graphite, ThorVG, and shared surfaces.
  static std::shared_ptr<DawnHost> create(std::string* error = nullptr);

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
                             uint32_t depth_or_layers = 1,
                             uint32_t mip_levels = 1) const;

  // Submits a GPU->CPU staging copy of `texture` (256-byte row alignment).
  // Caller owns the returned WGPUBuffer and maps/releases it.
  WGPUBuffer submit_texture_to_staging_buffer(WGPUTexture texture, uint32_t w,
                                              uint32_t h, uint32_t& out_bpr,
                                              uint64_t& out_total) const;

  // Generates all mip levels (1..N-1) from mip 0 on Dawn without Filament.
  bool generate_mipmaps(WGPUTexture texture) const;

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

// Releases `tex` through `host` (bumping texture_gen) when available, or
// directly during late teardown after `host` has already been cleared.
inline void release_wgpu_texture(const DawnHost* host,
                                 WGPUTexture& tex) noexcept {
  if (!tex) return;
  if (host) {
    host->release_texture(tex);
  } else {
    wgpuTextureRelease(tex);
    tex = nullptr;
  }
}

// Move-only RAII wrapper for a WGPUTexture that bumps DawnHost::texture_gen()
// on destruction so bind-group caches never suffer pointer-ABA collisions.
struct OwnedTexture {
  OwnedTexture() = default;
  OwnedTexture(const DawnHost* host, WGPUTexture tex) noexcept
      : tex_(tex), host_(host) {}
  OwnedTexture(const OwnedTexture&) = delete;
  OwnedTexture& operator=(const OwnedTexture&) = delete;
  OwnedTexture(OwnedTexture&& other) noexcept
      : tex_(other.tex_), host_(other.host_) {
    other.tex_ = nullptr;
    other.host_ = nullptr;
  }
  OwnedTexture& operator=(OwnedTexture&& other) noexcept {
    if (this != &other) {
      reset();
      tex_ = other.tex_;
      host_ = other.host_;
      other.tex_ = nullptr;
      other.host_ = nullptr;
    }
    return *this;
  }
  ~OwnedTexture() { reset(); }

  void reset(WGPUTexture next = nullptr,
             const DawnHost* host = nullptr) noexcept {
    if (tex_ && tex_ != next) release_wgpu_texture(host_, tex_);
    tex_ = next;
    if (host || !next) host_ = host;
  }

  WGPUTexture release() noexcept {
    WGPUTexture out = tex_;
    tex_ = nullptr;
    host_ = nullptr;
    return out;
  }

  WGPUTexture get() const noexcept { return tex_; }
  explicit operator bool() const noexcept { return tex_ != nullptr; }

 private:
  WGPUTexture tex_ = nullptr;
  const DawnHost* host_ = nullptr;
};

// Returns Dawn's native C proc table so dynamic modules bind to the single core
// Dawn runtime via libdawn_proc instead of linking a second copy of webgpu_dawn.
const void* motolii_dawn_proc_table();

}  // namespace motolii

#endif  // MOTOLII_GPU_DAWN_HOST_H_
