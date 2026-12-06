#ifndef MOTOLII_GPU_SHARED_IMAGE_H_
#define MOTOLII_GPU_SHARED_IMAGE_H_
// Unified zero-copy GPU texture shared across Dawn, ANGLE (GLES/WebGL),
// dawn.node workers, ThorVG/Skia, and Filament — modeled on Chromium's
// SharedImage (OS backing + per-API representations + GPU SharedFence sync).

#include <webgpu/webgpu.h>

#include <cstdint>
#include <memory>
#include <string>

#include "gpu/dawn_host.h"

namespace motolii {

class AngleHost;

enum class SharedImageFormat : uint8_t {
  BGRA8 = 0,
  RGBA16F,
};

enum class SharedImageOrigin : uint8_t {
  TopLeft = 0,     // Dawn / Metal / Filament / ThorVG / Skia
  BottomLeft = 1,  // OpenGL ES / ANGLE / ISF / Shadertoy
};

class SharedImage {
 public:
  ~SharedImage();
  SharedImage(const SharedImage&) = delete;
  SharedImage& operator=(const SharedImage&) = delete;

  // Allocates a new OS-backed shared image (IOSurface on macOS) imported into
  // DawnHost. Per-API representations (e.g. ANGLE) are created lazily on use.
  static std::unique_ptr<SharedImage> create(
      const DawnHost& dawn, uint32_t width, uint32_t height,
      SharedImageFormat format = SharedImageFormat::BGRA8,
      std::string* error = nullptr);

  // Imports an existing OS shared handle (IOSurfaceID on macOS, a named DXGI
  // NT handle on Windows).
  static std::unique_ptr<SharedImage> import_external(
      const DawnHost& dawn, uint64_t handle_id,
      SharedImageOrigin origin = SharedImageOrigin::TopLeft,
      std::string* error = nullptr);
  static std::unique_ptr<SharedImage> import_external(
      const DawnHost& dawn, const std::string& handle_name,
      SharedImageOrigin origin = SharedImageOrigin::TopLeft,
      std::string* error = nullptr, bool use_keyed_mutex = false);

  // Wraps an already-imported WGPUSharedTextureMemory (takes ownership of
  // `shared_mem`; retains `native_surface` if provided on Apple). Used for
  // Flutter Live CVPixelBuffer/DXGI buffers so they participate natively as
  // SharedImages on both macOS and Windows.
  static std::unique_ptr<SharedImage> wrap_shared_memory(
      const DawnHost& dawn, WGPUSharedTextureMemory shared_mem, uint32_t width,
      uint32_t height, SharedImageFormat format = SharedImageFormat::BGRA8,
      void* native_surface = nullptr,
      SharedImageOrigin origin = SharedImageOrigin::TopLeft,
      std::string* error = nullptr);

  uint32_t width() const;
  uint32_t height() const;
  uint32_t bytes_per_row() const;
  SharedImageFormat format() const;
  WGPUTextureFormat wgpu_format() const;

  SharedImageOrigin origin() const;
  void set_origin(SharedImageOrigin origin);

  // Chromium IOSurfaceImageBacking IsCleared() tracking: true once any
  // producer (Dawn, ANGLE, Filament, external worker) has written valid pixels.
  bool is_cleared() const;
  void set_cleared(bool cleared);

  // Cross-process handle (IOSurfaceID on macOS) for dawn.node / workers.
  static bool supports_external_sharing();
  const char* external_kind() const;
  uint64_t external_id() const;
  const std::string& external_name() const;
  void* native_surface() const;  // IOSurfaceRef on macOS, ID3D12Resource on Windows

  // --- Dawn representation ---
  // Acquires Dawn GPU access and imports any pending cross-API SharedFences
  // (MTLSharedEvent) so Dawn waits GPU-side with zero CPU stall.
  // When `initialized_override` is omitted (-1), uses `is_cleared()`.
  WGPUTexture begin_dawn();
  WGPUTexture begin_dawn(bool initialized);
  // Releases Dawn access and exports Dawn's signaled SharedFences so the next
  // API (e.g. ANGLE) can wait GPU-side without CPU stalls.
  void end_dawn();
  WGPUTexture dawn_texture() const;

  // --- ANGLE representation (lazily bound on first ANGLE access) ---
  // Acquires GLES texture/FBO over the same OS backing and waits GPU-side on
  // any pending Dawn fences via EGL_ANGLE_metal_shared_event_sync.
  bool begin_angle(AngleHost& angle, uint32_t* gl_tex_out, uint32_t* gl_fbo_out,
                   uint32_t* gl_target_out = nullptr);
  // Signals a Metal SharedEvent fence + glFlush() (zero CPU stall) so Dawn can
  // wait GPU-side for ANGLE's writes.
  void end_angle(AngleHost& angle, bool wrote = true);

  // True when GPU-to-GPU SharedFence sync was used on the last handoff.
  bool last_sync_used_shared_fence() const;
  // True when DXGI KeyedMutex synchronization is active (Windows).
  bool uses_keyed_mutex() const;
  // Named shared ID3D12Fence handle created alongside this image (Windows).
  const std::string& external_fence_name() const;
  // Queues an external GPU fence (DXGI shared HANDLE / MTLSharedEvent) for
  // GPU-side wait on the next begin_dawn().
  bool enqueue_external_fence(void* native_fence_handle,
                              uint64_t signaled_value);
  // Exports the latest Dawn end_dawn() GPU fence (caller owns duplicated
  // HANDLE on Windows or retained MTLSharedEvent on macOS).
  bool export_dawn_fence(void** native_fence_handle_out,
                         uint64_t* signaled_value_out) const;
  // Waits on CPU for pending Dawn end_dawn() DXGI fences (Windows fallback).
  bool wait_dawn_fence_cpu(uint32_t timeout_ms = 5000);

 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
  explicit SharedImage(std::unique_ptr<Impl> impl);
};

}  // namespace motolii

#endif  // MOTOLII_GPU_SHARED_IMAGE_H_
