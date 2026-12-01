// Stub GPU surface sharing for platforms without IOSurface / DXGI.
#include "community/worker/worker_gpu.h"

namespace motolii {

bool worker_gpu_supported() { return false; }

bool worker_gpu_allocate(filament::Engine*, WorkerGpuSurface&, uint32_t,
                         uint32_t, bool) {
  return false;
}

bool worker_gpu_import(filament::Engine*, WorkerGpuSurface&,
                       const std::string&, uint64_t, const std::string&) {
  return false;
}

void worker_gpu_destroy(filament::Engine*, WorkerGpuSurface&) {}

}  // namespace motolii
