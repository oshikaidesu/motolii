#ifndef MOTOLII_COMMUNITY_WORKER_WORKER_GPU_H_
#define MOTOLII_COMMUNITY_WORKER_WORKER_GPU_H_
// Zero-copy cross-process GPU texture sharing for external workers:
// macOS IOSurface / Windows DXGI Shared Handle imported into Dawn + Filament.

#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <cstdint>
#include <string>

namespace motolii {

struct WorkerGpuSurface {
  uint32_t width = 0;
  uint32_t height = 0;
  uint32_t bytes_per_row = 0;
  bool as_render_target = false;
  bool is_external = false;

  std::string kind;         // "iosurface" (macOS) or "dxgi" (Windows)
  uint64_t handle_id = 0;   // macOS IOSurfaceID
  std::string handle_name;  // Windows named NT shared handle
  std::string format = "bgra8";

  void* os_surface = nullptr;    // IOSurfaceRef or ID3D12Resource*
  void* os_handle = nullptr;     // Windows HANDLE
  void* wgpu_memory = nullptr;   // WGPUSharedTextureMemory
  void* wgpu_texture = nullptr;  // WGPUTexture

  filament::Texture* texture = nullptr;
  filament::RenderTarget* render_target = nullptr;

  bool valid() const { return texture != nullptr; }
};

bool worker_gpu_supported();

// Allocates (or reuses if dimensions/mode match) a shared GPU surface owned by
// Motolii and wrapped as a Filament Texture (+ RenderTarget if requested).
bool worker_gpu_allocate(filament::Engine* engine, WorkerGpuSurface& surf,
                         uint32_t w, uint32_t h, bool as_render_target);

// Imports a worker-owned GPU surface handle (e.g. Syphon/Metal IOSurface ID or
// Spout2/D3D12 named DXGI handle) into Filament with zero copy.
bool worker_gpu_import(filament::Engine* engine, WorkerGpuSurface& surf,
                       const std::string& kind, uint64_t id,
                       const std::string& name);

void worker_gpu_destroy(filament::Engine* engine, WorkerGpuSurface& surf);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_WORKER_WORKER_GPU_H_
