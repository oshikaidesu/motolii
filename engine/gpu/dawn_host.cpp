// Implements DawnHost: owns the process's primary Google Dawn device and
// exposes a thin Filament WebGPUPlatform bridge so Filament attaches as a child.
#include "gpu/dawn_host.h"

#include <backend/DriverEnums.h>
#include <webgpu/webgpu_cpp.h>

#if defined(__APPLE__)
#include <backend/platforms/WebGPUPlatformApple.h>
#elif defined(_WIN32)
#include <backend/platforms/WebGPUPlatformWindows.h>
#else
#include <backend/platforms/WebGPUPlatformLinux.h>
#endif

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <vector>

namespace motolii {

namespace {

#if defined(__APPLE__)
using BaseWebGPUPlatform = filament::backend::WebGPUPlatformApple;
#elif defined(_WIN32)
using BaseWebGPUPlatform = filament::backend::WebGPUPlatformWindows;
#else
using BaseWebGPUPlatform = filament::backend::WebGPUPlatformLinux;
#endif

// Bridges Motolii's DawnHost into Filament's WebGPU backend without creating a
// second Dawn device.
class HostWebGPUPlatform final : public BaseWebGPUPlatform {
 public:
  HostWebGPUPlatform(wgpu::Instance inst, wgpu::Adapter adapter,
                     wgpu::Device device)
      : adapter_(std::move(adapter)), host_device_(std::move(device)) {
    // Replace the temporary default instance created by WebGPUPlatform() so
    // surfaces and WaitAny inside Filament share Motolii's instance.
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

constexpr std::array kRequiredFeatures = {
    wgpu::FeatureName::RG11B10UfloatRenderable,
    wgpu::FeatureName::Float32Filterable,
};

constexpr std::array kOptionalFeatures = {
    wgpu::FeatureName::CoreFeaturesAndLimits,
    wgpu::FeatureName::DepthClipControl,
    wgpu::FeatureName::Depth32FloatStencil8,
    wgpu::FeatureName::Float32Blendable,
    wgpu::FeatureName::TextureComponentSwizzle,
    wgpu::FeatureName::IndirectFirstInstance,
    wgpu::FeatureName::ImplicitDeviceSynchronization,
    wgpu::FeatureName::DawnLoadResolveTexture,
    wgpu::FeatureName::DawnPartialLoadResolveTexture,
#if defined(__APPLE__)
    wgpu::FeatureName::SharedTextureMemoryIOSurface,
    wgpu::FeatureName::SharedFenceMTLSharedEvent,
    wgpu::FeatureName::DawnMultiPlanarFormats,
#elif defined(_WIN32)
    wgpu::FeatureName::SharedTextureMemoryDXGISharedHandle,
    wgpu::FeatureName::SharedFenceDXGISharedHandle,
    wgpu::FeatureName::DawnMultiPlanarFormats,
#endif
};

constexpr uint32_t kMaxMipmapStorageTextures = 12u;

wgpu::Instance create_dawn_instance() {
  std::vector<const char*> toggles;
  std::vector<std::string> extra;
  if (const char* env = std::getenv("FILAMENT_DAWN_TOGGLES")) {
    std::stringstream ss(env);
    for (std::string tok; std::getline(ss, tok, ',');) {
      if (!tok.empty()) extra.push_back(tok);
    }
    for (const std::string& tok : extra) toggles.push_back(tok.c_str());
  }

  wgpu::DawnTogglesDescriptor toggles_desc{};
  toggles_desc.enabledToggleCount = toggles.size();
  toggles_desc.enabledToggles = toggles.data();

  constexpr std::array features = {wgpu::InstanceFeatureName::TimedWaitAny};
  wgpu::InstanceDescriptor desc{};
  desc.nextInChain = toggles.empty() ? nullptr : &toggles_desc;
  desc.requiredFeatureCount = features.size();
  desc.requiredFeatures = features.data();
  return wgpu::CreateInstance(&desc);
}

wgpu::Adapter select_dawn_adapter(wgpu::Instance const& instance,
                                  std::string* error) {
  std::vector<wgpu::RequestAdapterOptions> attempts;
#if defined(__APPLE__)
  constexpr std::array backends = {wgpu::BackendType::Metal,
                                   wgpu::BackendType::Vulkan};
#elif defined(_WIN32)
  constexpr std::array backends = {wgpu::BackendType::D3D12,
                                   wgpu::BackendType::Vulkan};
#else
  constexpr std::array backends = {wgpu::BackendType::Vulkan};
#endif
  constexpr std::array prefs = {wgpu::PowerPreference::HighPerformance,
                                wgpu::PowerPreference::LowPower};
  for (bool fallback : {false, true}) {
    for (wgpu::BackendType bt : backends) {
      for (wgpu::PowerPreference pp : prefs) {
        wgpu::RequestAdapterOptions opt{};
        opt.backendType = bt;
        opt.powerPreference = pp;
        opt.forceFallbackAdapter = fallback;
        attempts.push_back(opt);
      }
    }
  }

  for (const auto& opt : attempts) {
    wgpu::Adapter candidate = nullptr;
    wgpu::Future f = instance.RequestAdapter(
        &opt, wgpu::CallbackMode::WaitAnyOnly,
        [&](wgpu::RequestAdapterStatus status, wgpu::Adapter a,
            wgpu::StringView) {
          if (status == wgpu::RequestAdapterStatus::Success && a)
            candidate = std::move(a);
        });
    instance.WaitAny(f, 5'000'000'000ull);
    if (!candidate) continue;
    bool meets_required = true;
    for (wgpu::FeatureName feat : kRequiredFeatures) {
      if (!candidate.HasFeature(feat)) {
        meets_required = false;
        break;
      }
    }
    if (meets_required) return candidate;
  }
  if (error) *error = "No compatible Dawn WebGPU adapter found";
  return nullptr;
}

}  // namespace

struct DawnHost::Impl {
  wgpu::Instance instance;
  wgpu::Adapter adapter;
  wgpu::Device device;
  wgpu::Queue queue;
  std::unique_ptr<HostWebGPUPlatform> platform;
};

DawnHost::DawnHost(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {}

DawnHost::~DawnHost() {
  if (!impl_) return;
  // Release the Filament platform bridge first, then queue/device/adapter/inst.
  impl_->platform.reset();
  impl_->queue = nullptr;
  impl_->device = nullptr;
  impl_->adapter = nullptr;
  impl_->instance = nullptr;
}

std::shared_ptr<DawnHost> DawnHost::create(std::string* error) {
  auto impl = std::make_unique<Impl>();
  impl->instance = create_dawn_instance();
  if (!impl->instance) {
    if (error) *error = "Failed to create Dawn wgpu::Instance";
    return nullptr;
  }

  impl->adapter = select_dawn_adapter(impl->instance, error);
  if (!impl->adapter) return nullptr;

  std::vector<wgpu::FeatureName> enabled;
  enabled.reserve(kRequiredFeatures.size() + kOptionalFeatures.size());
  for (wgpu::FeatureName f : kRequiredFeatures) enabled.push_back(f);
  for (wgpu::FeatureName f : kOptionalFeatures) {
    if (impl->adapter.HasFeature(f)) enabled.push_back(f);
  }
#if !defined(_WIN32)
  // Skia Graphite requires DawnLoadResolveTexture alongside TransientAttachments
  // so discardable MSAA attachments never fall back to invalid LoadOp::Load/TextureBinding.
  if (impl->adapter.HasFeature(wgpu::FeatureName::TransientAttachments) &&
      impl->adapter.HasFeature(wgpu::FeatureName::DawnLoadResolveTexture)) {
    enabled.push_back(wgpu::FeatureName::TransientAttachments);
  }
#endif

  wgpu::Limits supported{};
  if (impl->adapter.GetLimits(&supported) != wgpu::Status::Success) {
    if (error) *error = "Failed to query Dawn adapter limits";
    return nullptr;
  }

  wgpu::Limits required{};
  required.maxBindGroups = filament::backend::MAX_DESCRIPTOR_SET_COUNT;
  required.maxBindingsPerBindGroup = 2 * filament::backend::MAX_DESCRIPTOR_COUNT;
  required.maxSamplersPerShaderStage = 16;
  required.maxStorageBuffersPerShaderStage = filament::backend::MAX_SSBO_COUNT;
  required.maxVertexBuffers = 8;
  required.maxVertexAttributes = filament::backend::MAX_VERTEX_ATTRIBUTE_COUNT;
  required.maxStorageTexturesPerShaderStage =
      std::min(kMaxMipmapStorageTextures,
               supported.maxStorageTexturesPerShaderStage);
  required.maxImmediateSize = supported.maxImmediateSize;

  wgpu::DeviceDescriptor desc{};
  desc.label = "motolii_dawn_host";
  desc.defaultQueue.label = "motolii_dawn_queue";
  desc.requiredFeatureCount = enabled.size();
  desc.requiredFeatures = enabled.data();
  desc.requiredLimits = &required;
  desc.SetDeviceLostCallback(
      wgpu::CallbackMode::AllowSpontaneous,
      [](wgpu::Device const&, wgpu::DeviceLostReason reason,
         wgpu::StringView msg) {
        if (reason == wgpu::DeviceLostReason::Destroyed) return;
        std::fprintf(stderr, "[DawnHost] device lost (%d): %.*s\n", (int)reason,
                     (int)msg.length, msg.data ? msg.data : "");
      });
  desc.SetUncapturedErrorCallback(
      [](wgpu::Device const&, wgpu::ErrorType type, wgpu::StringView msg) {
        std::fprintf(stderr, "[DawnHost] uncaptured error (%d): %.*s\n",
                     (int)type, (int)msg.length, msg.data ? msg.data : "");
      });

  std::string dev_err;
  wgpu::Future f = impl->adapter.RequestDevice(
      &desc, wgpu::CallbackMode::WaitAnyOnly,
      [&](wgpu::RequestDeviceStatus status, wgpu::Device d,
          wgpu::StringView msg) {
        if (status == wgpu::RequestDeviceStatus::Success && d) {
          impl->device = std::move(d);
        } else if (msg.data) {
          dev_err.assign(msg.data, msg.length);
        }
      });
  impl->instance.WaitAny(f, 5'000'000'000ull);
  if (!impl->device) {
    if (error)
      *error = dev_err.empty() ? "Failed to create Dawn wgpu::Device" : dev_err;
    return nullptr;
  }

  impl->queue = impl->device.GetQueue();
  impl->platform = std::make_unique<HostWebGPUPlatform>(
      impl->instance, impl->adapter, impl->device);
  return std::shared_ptr<DawnHost>(new DawnHost(std::move(impl)));
}

filament::backend::Platform* DawnHost::filament_platform() {
  return impl_ ? impl_->platform.get() : nullptr;
}

WGPUInstance DawnHost::instance() const {
  return impl_ ? impl_->instance.Get() : nullptr;
}

WGPUAdapter DawnHost::adapter() const {
  return impl_ ? impl_->adapter.Get() : nullptr;
}

WGPUDevice DawnHost::device() const {
  return impl_ ? impl_->device.Get() : nullptr;
}

WGPUQueue DawnHost::queue() const {
  return impl_ ? impl_->queue.Get() : nullptr;
}

bool DawnHost::validate_wgsl(const char* wgsl, std::string* error) const {
  if (!wgsl || !*wgsl) {
    if (error) *error = "empty WGSL shader";
    return false;
  }
  if (!impl_ || !impl_->device || !impl_->instance) return false;

  impl_->device.PushErrorScope(wgpu::ErrorFilter::Validation);
  wgpu::ShaderSourceWGSL src{};
  src.code = wgsl;
  wgpu::ShaderModuleDescriptor md{};
  md.nextInChain = &src;
  wgpu::ShaderModule mod = impl_->device.CreateShaderModule(&md);
  (void)mod;

  bool ok = false;
  std::string msg_out;
  wgpu::Future f = impl_->device.PopErrorScope(
      wgpu::CallbackMode::WaitAnyOnly,
      [&](wgpu::PopErrorScopeStatus status, wgpu::ErrorType type,
          wgpu::StringView msg) {
        ok = (status == wgpu::PopErrorScopeStatus::Success &&
              type == wgpu::ErrorType::NoError);
        if (!ok && msg.data) msg_out.assign(msg.data, msg.length);
      });
  impl_->instance.WaitAny(f, 5'000'000'000ull);
  if (!ok && error) *error = msg_out;
  return ok;
}

void DawnHost::wait_idle() const {
  if (!impl_ || !impl_->queue || !impl_->instance) return;
  wgpu::Future f = impl_->queue.OnSubmittedWorkDone(
      wgpu::CallbackMode::WaitAnyOnly,
      [](wgpu::QueueWorkDoneStatus, wgpu::StringView) {});
  impl_->instance.WaitAny(f, 5'000'000'000ull);
}

WGPUTexture DawnHost::create_texture(uint32_t w, uint32_t h,
                                     WGPUTextureFormat format,
                                     WGPUTextureUsage usage, const char* label,
                                     uint32_t depth_or_layers) const {
  if (!impl_ || !impl_->device || !w || !h) return nullptr;
  WGPUTextureDescriptor td{};
  td.label = {label ? label : "motolii_tex", WGPU_STRLEN};
  td.usage = usage;
  td.dimension = WGPUTextureDimension_2D;
  td.size = {w, h, depth_or_layers > 0 ? depth_or_layers : 1u};
  td.format = format;
  td.mipLevelCount = 1;
  td.sampleCount = 1;
  return wgpuDeviceCreateTexture(impl_->device.Get(), &td);
}

namespace {
float half_to_float(uint16_t h) {
  const uint32_t sign = (uint32_t)(h >> 15) << 31;
  const uint32_t exp = (h >> 10) & 0x1Fu;
  const uint32_t mant = h & 0x3FFu;
  uint32_t f = 0;
  if (exp == 0) {
    if (mant == 0) f = sign;
    else {
      uint32_t e = 127 - 14;
      uint32_t m = mant;
      while ((m & 0x400u) == 0) m <<= 1, --e;
      f = sign | (e << 23) | ((m & 0x3FFu) << 13);
    }
  } else if (exp == 31) {
    f = sign | 0x7F800000u | (mant << 13);
  } else {
    f = sign | ((exp + (127 - 15)) << 23) | (mant << 13);
  }
  float out = 0.f;
  std::memcpy(&out, &f, sizeof(out));
  return out;
}
}  // namespace

bool DawnHost::readback_rgba8(WGPUTexture texture, uint32_t w, uint32_t h,
                              uint8_t* out_rgba, bool flip_y) const {
  if (!impl_ || !impl_->device || !impl_->queue || !texture || !w || !h ||
      !out_rgba)
    return false;
  const WGPUTextureFormat fmt = wgpuTextureGetFormat(texture);
  const bool f16 = (fmt == WGPUTextureFormat_RGBA16Float);
  const uint32_t bpp = f16 ? 8u : 4u;
  const uint32_t bpr = (w * bpp + 255u) & ~255u;
  const uint64_t total = (uint64_t)bpr * h;

  wgpu::BufferDescriptor bd{};
  bd.size = total;
  bd.usage = wgpu::BufferUsage::CopyDst | wgpu::BufferUsage::MapRead;
  wgpu::Buffer staging = impl_->device.CreateBuffer(&bd);
  if (!staging) return false;

  WGPUCommandEncoder enc =
      wgpuDeviceCreateCommandEncoder(impl_->device.Get(), nullptr);
  WGPUTexelCopyTextureInfo src{};
  src.texture = texture;
  WGPUTexelCopyBufferInfo dst{};
  dst.buffer = staging.Get();
  dst.layout.bytesPerRow = bpr;
  dst.layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &ext);
  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(impl_->queue.Get(), 1, &cmd);
  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);

  bool mapped = false;
  wgpu::Future f = staging.MapAsync(
      wgpu::MapMode::Read, 0, total, wgpu::CallbackMode::WaitAnyOnly,
      [&](wgpu::MapAsyncStatus s, wgpu::StringView) {
        mapped = (s == wgpu::MapAsyncStatus::Success);
      });
  impl_->instance.WaitAny(f, 5'000'000'000ull);
  if (!mapped) return false;

  const auto* ptr =
      static_cast<const uint8_t*>(staging.GetConstMappedRange(0, total));
  if (!ptr) {
    staging.Unmap();
    return false;
  }
  const bool bgra = (fmt == WGPUTextureFormat_BGRA8Unorm ||
                     fmt == WGPUTextureFormat_BGRA8UnormSrgb);
  for (uint32_t y = 0; y < h; ++y) {
    const uint32_t src_y = flip_y ? (h - 1u - y) : y;
    const uint8_t* row = ptr + (size_t)src_y * bpr;
    uint8_t* out_row = out_rgba + (size_t)y * w * 4;
    if (f16) {
      const auto* hrow = reinterpret_cast<const uint16_t*>(row);
      for (uint32_t i = 0; i < w * 4; ++i) {
        const float v = std::clamp(half_to_float(hrow[i]), 0.f, 1.f);
        out_row[i] = (uint8_t)std::lround(v * 255.f);
      }
    } else if (!bgra) {
      std::memcpy(out_row, row, (size_t)w * 4);
    } else {
      for (uint32_t x = 0; x < w; ++x) {
        out_row[x * 4 + 0] = row[x * 4 + 2];
        out_row[x * 4 + 1] = row[x * 4 + 1];
        out_row[x * 4 + 2] = row[x * 4 + 0];
        out_row[x * 4 + 3] = row[x * 4 + 3];
      }
    }
  }
  staging.Unmap();
  return true;
}

}  // namespace motolii
