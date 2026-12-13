// Bridges Motolii's DawnHost into Filament's WebGPU backend without creating a second Dawn device.
#include "stage/render/filament_platform.h"

#include <backend/DriverEnums.h>
#include <webgpu/webgpu_cpp.h>

#if defined(__APPLE__)
#include <backend/platforms/WebGPUPlatformApple.h>
#elif defined(_WIN32)
#include <backend/platforms/WebGPUPlatformWindows.h>
#else
#include <backend/platforms/WebGPUPlatformLinux.h>
#endif

#include "gpu/dawn_host.h"

namespace motolii {
namespace {

#if defined(__APPLE__)
using BaseWebGPUPlatform = filament::backend::WebGPUPlatformApple;
#elif defined(_WIN32)
using BaseWebGPUPlatform = filament::backend::WebGPUPlatformWindows;
#else
using BaseWebGPUPlatform = filament::backend::WebGPUPlatformLinux;
#endif

class HostWebGPUPlatform final : public BaseWebGPUPlatform {
 public:
  HostWebGPUPlatform(wgpu::Instance inst, wgpu::Adapter adapter,
                     wgpu::Device device)
      : adapter_(std::move(adapter)), host_device_(std::move(device)) {
    mInstance = std::move(inst);
    mDevice = host_device_;
  }

  wgpu::Adapter requestAdapter(wgpu::Surface const& /*surface*/) override {
    return adapter_;
  }

  wgpu::Device requestDevice(wgpu::Adapter const& /*adapter*/) override {
    mDevice = host_device_;
    return host_device_;
  }

 private:
  wgpu::Adapter adapter_;
  wgpu::Device host_device_;
};

}  // namespace

filament::backend::Platform* create_filament_webgpu_platform(
    const DawnHost& host) {
  if (!host.instance() || !host.adapter() || !host.device()) return nullptr;
  return new HostWebGPUPlatform(wgpu::Instance(host.instance()),
                                wgpu::Adapter(host.adapter()),
                                wgpu::Device(host.device()));
}

void destroy_filament_webgpu_platform(filament::backend::Platform* platform) {
  delete platform;
}

}  // namespace motolii
