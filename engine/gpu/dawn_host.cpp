// Implements DawnHost: owns the process's primary Google Dawn device.
#include "gpu/dawn_host.h"

#include <dawn/native/DawnNative.h>
#include <webgpu/webgpu_cpp.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <span>
#include <sstream>
#include <string>
#include <system_error>
#include <vector>

#include "base/cache_folder.h"
#include "base/hash.h"
#include "base/runtime_errors.h"

namespace motolii {

namespace {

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

constexpr const char* kFullscreenVertexWgsl = R"(
struct VsOut {
  @builtin(position) pos: vec4f,
  @location(0) uv: vec2f,
};
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  let flip = vid >= 3u;
  let i = vid % 3u;
  var p = array<vec2f, 3>(
    vec2f(-1.0, -1.0),
    vec2f( 3.0, -1.0),
    vec2f(-1.0,  3.0)
  );
  let xy = p[i];
  var o: VsOut;
  o.pos = vec4f(xy, 0.0, 1.0);
  let uv = vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5);
  o.uv = select(uv, vec2f(uv.x, 1.0 - uv.y), flip);
  return o;
}
)";

constexpr const char* kMeshVertexWgsl = R"(
struct VsOut {
  @builtin(position) pos: vec4f,
  @location(0) uv: vec2f,
  @location(1) colour: vec4f,
};
@vertex fn vs_main(@location(0) p: vec4f, @location(2) c: vec4f, @location(3) uv: vec2f) -> VsOut {
  var o: VsOut;
  o.pos = p;
  o.uv = uv;
  o.colour = c;
  return o;
}
)";

WGPUShaderModule create_wgsl_module_raw(WGPUDevice dev, const char* wgsl,
                                        const char* label) {
  WGPUShaderSourceWGSL src{};
  src.chain.sType = WGPUSType_ShaderSourceWGSL;
  src.code = {wgsl, WGPU_STRLEN};
  WGPUShaderModuleDescriptor md{};
  md.nextInChain = &src.chain;
  md.label = {label ? label : "motolii_wgsl", WGPU_STRLEN};
  return wgpuDeviceCreateShaderModule(dev, &md);
}

WGPUSampler create_standard_sampler_raw(WGPUDevice dev, int mode,
                                        bool comparison) {
  WGPUSamplerDescriptor sd{};
  if (comparison) {
    sd.addressModeU = WGPUAddressMode_ClampToEdge;
    sd.addressModeV = WGPUAddressMode_ClampToEdge;
    sd.addressModeW = WGPUAddressMode_ClampToEdge;
    sd.magFilter = WGPUFilterMode_Nearest;
    sd.minFilter = WGPUFilterMode_Nearest;
    sd.mipmapFilter = WGPUMipmapFilterMode_Nearest;
    sd.compare = WGPUCompareFunction_LessEqual;
    sd.lodMaxClamp = 32.0f;
    sd.maxAnisotropy = 1;
    return wgpuDeviceCreateSampler(dev, &sd);
  }
  const WGPUAddressMode addr = mode == 2   ? WGPUAddressMode_Repeat
                               : mode == 3 ? WGPUAddressMode_MirrorRepeat
                                           : WGPUAddressMode_ClampToEdge;
  const WGPUFilterMode filt =
      mode == 1 ? WGPUFilterMode_Nearest : WGPUFilterMode_Linear;
  sd.addressModeU = addr;
  sd.addressModeV = addr;
  sd.addressModeW = addr;
  sd.magFilter = filt;
  sd.minFilter = filt;
  sd.mipmapFilter =
      mode == 1 ? WGPUMipmapFilterMode_Nearest : WGPUMipmapFilterMode_Linear;
  sd.lodMaxClamp = 32.0f;
  sd.maxAnisotropy = 1;
  return wgpuDeviceCreateSampler(dev, &sd);
}

// Persistent disk blob cache for Dawn's compiled Metal/SPIR-V pipeline blobs.
class DiskBlobCache {
 public:
  static constexpr uint32_t kMagic = 0x4D444231u;  // "MDB1"
  static constexpr uint64_t kMaxCacheBytes = 256ull * 1024ull * 1024ull;
  static constexpr uint64_t kTrimTargetBytes = 192ull * 1024ull * 1024ull;
  static constexpr size_t kMaxEntryBytes = 32ull * 1024ull * 1024ull;

  explicit DiskBlobCache(std::filesystem::path dir) : dir_(std::move(dir)) {}

  size_t load(std::span<const std::byte> key, std::span<std::byte> value) {
    if (key.empty() || key.size() > (1ull << 20)) return 0;
    std::lock_guard<std::mutex> lock(mu_);

    // Dawn invokes Load twice per hit (size query, then copy); serve the second
    // call from the 1-entry staging buffer to avoid a duplicate file read.
    if (!last_value_.empty() && last_key_.size() == key.size() &&
        std::memcmp(last_key_.data(), key.data(), key.size()) == 0) {
      if (value.empty()) return last_value_.size();
      if (value.size() < last_value_.size()) return 0;
      const size_t n = last_value_.size();
      std::memcpy(value.data(), last_value_.data(), n);
      last_key_.clear();
      last_value_.clear();
      return n;
    }

    const std::filesystem::path p = blob_path(key);
    std::ifstream in(p, std::ios::binary | std::ios::ate);
    if (!in) return 0;
    const std::streamoff total = in.tellg();
    if (total < 8 || (size_t)total > kMaxEntryBytes + key.size() + 8) return 0;
    in.seekg(0, std::ios::beg);

    uint32_t hdr[2] = {0, 0};
    if (!in.read(reinterpret_cast<char*>(hdr), sizeof(hdr))) return 0;
    if (hdr[0] != kMagic || hdr[1] != key.size()) return 0;
    const size_t val_size = (size_t)total - 8 - hdr[1];
    if (val_size == 0) return 0;

    std::vector<std::byte> file_key(hdr[1]);
    if (!in.read(reinterpret_cast<char*>(file_key.data()),
                 (std::streamsize)file_key.size()))
      return 0;
    if (std::memcmp(file_key.data(), key.data(), key.size()) != 0) return 0;

    if (value.empty()) {
      last_key_ = std::move(file_key);
      last_value_.resize(val_size);
      if (!in.read(reinterpret_cast<char*>(last_value_.data()),
                   (std::streamsize)val_size)) {
        last_key_.clear();
        last_value_.clear();
        return 0;
      }
      return val_size;
    }
    if (value.size() < val_size) return 0;
    if (!in.read(reinterpret_cast<char*>(value.data()),
                 (std::streamsize)val_size))
      return 0;
    return val_size;
  }

  void store(std::span<const std::byte> key,
             std::span<const std::byte> value) {
    if (key.empty() || value.empty() || key.size() > (1ull << 20) ||
        value.size() > kMaxEntryBytes)
      return;
    std::lock_guard<std::mutex> lock(mu_);
    std::error_code ec;
    if (!dir_ready_) {
      std::filesystem::create_directories(dir_, ec);
      if (ec) return;
      dir_ready_ = true;
      scan_size_locked();
    }

    const uint64_t record_size = 8ull + key.size() + value.size();
    if (approx_bytes_ + record_size > kMaxCacheBytes) trim_locked();

    const std::filesystem::path dst = blob_path(key);
    const std::string part =
        dst.string() + "." +
        std::to_string((uint64_t)std::chrono::steady_clock::now()
                           .time_since_epoch()
                           .count()) +
        "." + std::to_string(++part_seq_) + ".part";
    {
      std::ofstream out(part, std::ios::binary | std::ios::trunc);
      if (!out) return;
      const uint32_t hdr[2] = {kMagic, (uint32_t)key.size()};
      out.write(reinterpret_cast<const char*>(hdr), sizeof(hdr));
      out.write(reinterpret_cast<const char*>(key.data()),
                (std::streamsize)key.size());
      out.write(reinterpret_cast<const char*>(value.data()),
                (std::streamsize)value.size());
      out.flush();
      if (!out.good()) {
        std::filesystem::remove(part, ec);
        return;
      }
    }
    std::filesystem::rename(part, dst, ec);
    if (ec) {
      std::filesystem::remove(part, ec);
      return;
    }
    approx_bytes_ += record_size;
  }

 private:
  std::filesystem::path blob_path(std::span<const std::byte> key) const {
    const uint64_t h1 = fnv1a64(key.data(), key.size());
    const uint64_t h2 =
        fnv1a64(key.data(), key.size(), 0x9E3779B97F4A7C15ull ^ key.size());
    char name[48];
    std::snprintf(name, sizeof(name), "%016llx%016llx.blob",
                  (unsigned long long)h1, (unsigned long long)h2);
    return dir_ / name;
  }

  void scan_size_locked() {
    approx_bytes_ = 0;
    std::error_code ec;
    for (const auto& entry : std::filesystem::directory_iterator(dir_, ec)) {
      if (ec) break;
      if (!entry.is_regular_file(ec)) continue;
      const auto sz = entry.file_size(ec);
      if (!ec) approx_bytes_ += sz;
    }
  }

  void trim_locked() {
    struct Item {
      std::filesystem::path path;
      std::filesystem::file_time_type mtime;
      uint64_t size = 0;
    };
    std::vector<Item> items;
    uint64_t total = 0;
    std::error_code ec;
    for (const auto& entry : std::filesystem::directory_iterator(dir_, ec)) {
      if (ec) break;
      if (!entry.is_regular_file(ec)) continue;
      const auto sz = entry.file_size(ec);
      if (ec) continue;
      const auto mt = entry.last_write_time(ec);
      items.push_back({entry.path(), mt, sz});
      total += sz;
    }
    if (total <= kMaxCacheBytes) {
      approx_bytes_ = total;
      return;
    }
    std::sort(items.begin(), items.end(), [](const Item& a, const Item& b) {
      return a.mtime < b.mtime;
    });
    for (const Item& it : items) {
      if (total <= kTrimTargetBytes) break;
      std::filesystem::remove(it.path, ec);
      if (!ec) total = total > it.size ? (total - it.size) : 0;
    }
    approx_bytes_ = total;
  }

  std::filesystem::path dir_;
  std::mutex mu_;
  bool dir_ready_ = false;
  uint64_t approx_bytes_ = 0;
  std::atomic<uint64_t> part_seq_{0};
  std::vector<std::byte> last_key_;
  std::vector<std::byte> last_value_;
};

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
  // Declared before device/instance so it outlives Dawn's internal BlobCache.
  std::unique_ptr<DiskBlobCache> blob_cache;
  wgpu::Instance instance;
  wgpu::Adapter adapter;
  wgpu::Device device;
  wgpu::Queue queue;
  WGPUShaderModule fullscreen_vs = nullptr;
  WGPUShaderModule mesh_vs = nullptr;
  WGPUShaderModule mip_fs = nullptr;
  WGPUBindGroupLayout mip_bgl = nullptr;
  WGPUPipelineLayout mip_pl = nullptr;
  std::mutex mip_mu;
  std::unordered_map<uint32_t, WGPURenderPipeline> mip_pipelines;
  WGPUSampler samplers[4] = {};
  WGPUSampler depth_sampler = nullptr;
  std::atomic<uint64_t> tex_gen{1};
};

DawnHost::DawnHost(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {}

DawnHost::~DawnHost() {
  if (!impl_) return;
  for (auto& [_, p] : impl_->mip_pipelines)
    if (p) wgpuRenderPipelineRelease(p);
  impl_->mip_pipelines.clear();
  if (impl_->mip_pl) wgpuPipelineLayoutRelease(impl_->mip_pl);
  if (impl_->mip_bgl) wgpuBindGroupLayoutRelease(impl_->mip_bgl);
  if (impl_->mip_fs) wgpuShaderModuleRelease(impl_->mip_fs);
  if (impl_->depth_sampler) wgpuSamplerRelease(impl_->depth_sampler);
  for (WGPUSampler s : impl_->samplers)
    if (s) wgpuSamplerRelease(s);
  if (impl_->mesh_vs) wgpuShaderModuleRelease(impl_->mesh_vs);
  if (impl_->fullscreen_vs) wgpuShaderModuleRelease(impl_->fullscreen_vs);
  impl_->queue = nullptr;
  impl_->device = nullptr;
  impl_->adapter = nullptr;
  impl_->instance = nullptr;
  impl_->blob_cache.reset();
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
  required.maxBindGroups = 4;
  required.maxBindingsPerBindGroup = 128;
  required.maxSamplersPerShaderStage = 16;
  required.maxStorageBuffersPerShaderStage = 4;
  required.maxVertexBuffers = 8;
  required.maxVertexAttributes = 16;
  required.maxStorageTexturesPerShaderStage =
      std::min(kMaxMipmapStorageTextures,
               supported.maxStorageTexturesPerShaderStage);
  required.maxImmediateSize = supported.maxImmediateSize;

  impl->blob_cache = std::make_unique<DiskBlobCache>(cache_folder("dawn_blob"));
  wgpu::DawnCacheDeviceDescriptor cache_desc{};
  cache_desc.isolationKey = "motolii_v1";
  cache_desc.SetDawnLoadCacheDataCallback(
      [](std::span<const std::byte> key, std::span<std::byte> value,
         DiskBlobCache* cache) -> size_t {
        return cache ? cache->load(key, value) : 0;
      },
      impl->blob_cache.get());
  cache_desc.SetDawnStoreCacheDataCallback(
      [](std::span<const std::byte> key, std::span<const std::byte> value,
         DiskBlobCache* cache) {
        if (cache) cache->store(key, value);
      },
      impl->blob_cache.get());

  wgpu::DeviceDescriptor desc{};
  desc.nextInChain = &cache_desc;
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
        std::string text = "device lost (" + std::to_string((int)reason) + "): ";
        if (msg.data && msg.length) text.append(msg.data, msg.length);
        report_runtime_error("dawn", text);
      });
  desc.SetUncapturedErrorCallback(
      [](wgpu::Device const&, wgpu::ErrorType type, wgpu::StringView msg) {
        std::string text =
            "uncaptured error (" + std::to_string((int)type) + "): ";
        if (msg.data && msg.length) text.append(msg.data, msg.length);
        report_runtime_error("dawn", text);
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
  WGPUDevice raw_dev = impl->device.Get();
  impl->fullscreen_vs =
      create_wgsl_module_raw(raw_dev, kFullscreenVertexWgsl, "motolii_fs_vs");
  impl->mesh_vs =
      create_wgsl_module_raw(raw_dev, kMeshVertexWgsl, "motolii_mesh_vs");
  for (int m = 0; m < 4; ++m)
    impl->samplers[m] = create_standard_sampler_raw(raw_dev, m, false);
  impl->depth_sampler = create_standard_sampler_raw(raw_dev, 1, true);
  return std::shared_ptr<DawnHost>(new DawnHost(std::move(impl)));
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

WGPUShaderModule DawnHost::create_validated_shader_module(
    const char* wgsl, const char* label, std::string* error) const {
  if (!wgsl || !*wgsl) {
    if (error) *error = "empty WGSL shader";
    return nullptr;
  }
  if (!impl_ || !impl_->device || !impl_->instance) return nullptr;

  impl_->device.PushErrorScope(wgpu::ErrorFilter::Validation);
  WGPUShaderModule mod =
      create_wgsl_module_raw(impl_->device.Get(), wgsl, label);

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
  if (!ok || !mod) {
    if (mod) wgpuShaderModuleRelease(mod);
    if (error) *error = msg_out.empty() ? "WGSL shader validation failed" : msg_out;
    return nullptr;
  }
  return mod;
}

bool DawnHost::validate_wgsl(const char* wgsl, std::string* error) const {
  WGPUShaderModule mod =
      create_validated_shader_module(wgsl, "validate_wgsl", error);
  if (!mod) return false;
  wgpuShaderModuleRelease(mod);
  return true;
}

WGPUShaderModule DawnHost::fullscreen_vertex_shader() const {
  return impl_ ? impl_->fullscreen_vs : nullptr;
}

WGPUShaderModule DawnHost::mesh_vertex_shader() const {
  return impl_ ? impl_->mesh_vs : nullptr;
}

WGPUSampler DawnHost::standard_sampler(int mode) const {
  if (!impl_) return nullptr;
  return impl_->samplers[std::clamp(mode, 0, 3)];
}

WGPUSampler DawnHost::depth_comparison_sampler() const {
  return impl_ ? impl_->depth_sampler : nullptr;
}

uint64_t DawnHost::texture_gen() const {
  return impl_ ? impl_->tex_gen.load(std::memory_order_acquire) : 0;
}

void DawnHost::bump_texture_gen() const {
  if (impl_) impl_->tex_gen.fetch_add(1, std::memory_order_acq_rel);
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
                                     uint32_t depth_or_layers,
                                     uint32_t mip_levels) const {
  if (!impl_ || !impl_->device || !w || !h) return nullptr;
  WGPUTextureDescriptor td{};
  td.label = {label ? label : "motolii_tex", WGPU_STRLEN};
  td.usage = usage;
  td.dimension = WGPUTextureDimension_2D;
  td.size = {w, h, depth_or_layers > 0 ? depth_or_layers : 1u};
  td.format = format;
  td.mipLevelCount = mip_levels > 0 ? mip_levels : 1u;
  td.sampleCount = 1;
  return wgpuDeviceCreateTexture(impl_->device.Get(), &td);
}

WGPUBuffer DawnHost::submit_texture_to_staging_buffer(
    WGPUTexture texture, uint32_t w, uint32_t h, uint32_t& out_bpr,
    uint64_t& out_total) const {
  if (!impl_ || !impl_->device || !impl_->queue || !texture || !w || !h)
    return nullptr;
  const WGPUTextureFormat fmt = wgpuTextureGetFormat(texture);
  const uint32_t bpp = fmt == WGPUTextureFormat_RGBA32Float   ? 16u
                       : fmt == WGPUTextureFormat_RGBA16Float ? 8u
                                                              : 4u;
  out_bpr = (w * bpp + 255u) & ~255u;
  out_total = static_cast<uint64_t>(out_bpr) * h;

  WGPUBufferDescriptor bd{};
  bd.size = out_total;
  bd.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
  WGPUBuffer staging = wgpuDeviceCreateBuffer(impl_->device.Get(), &bd);
  if (!staging) return nullptr;

  WGPUCommandEncoder enc =
      wgpuDeviceCreateCommandEncoder(impl_->device.Get(), nullptr);
  WGPUTexelCopyTextureInfo src{};
  src.texture = texture;
  WGPUTexelCopyBufferInfo dst{};
  dst.buffer = staging;
  dst.layout.bytesPerRow = out_bpr;
  dst.layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &ext);
  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(impl_->queue.Get(), 1, &cmd);
  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);
  return staging;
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
template <typename Fn>
bool readback_mapped(const DawnHost& host, WGPUTexture texture, uint32_t w,
                     uint32_t h, Fn&& fn) {
  WGPUInstance instance = host.instance();
  if (!instance || !texture || !w || !h) return false;
  const WGPUTextureFormat fmt = wgpuTextureGetFormat(texture);
  uint32_t bpr = 0;
  uint64_t total = 0;
  WGPUBuffer staging =
      host.submit_texture_to_staging_buffer(texture, w, h, bpr, total);
  if (!staging) return false;

  bool mapped = false;
  WGPUBufferMapCallbackInfo cb{};
  cb.mode = WGPUCallbackMode_WaitAnyOnly;
  cb.userdata1 = &mapped;
  cb.callback = [](WGPUMapAsyncStatus s, WGPUStringView, void* u1, void*) {
    *static_cast<bool*>(u1) = (s == WGPUMapAsyncStatus_Success);
  };
  WGPUFutureWaitInfo wait_info{};
  wait_info.future =
      wgpuBufferMapAsync(staging, WGPUMapMode_Read, 0, total, cb);
  wgpuInstanceWaitAny(instance, 1, &wait_info, 5'000'000'000ull);
  if (!mapped) {
    wgpuBufferRelease(staging);
    return false;
  }

  const auto* ptr =
      static_cast<const uint8_t*>(wgpuBufferGetConstMappedRange(staging, 0, total));
  if (ptr) fn(ptr, bpr, fmt);
  wgpuBufferUnmap(staging);
  wgpuBufferRelease(staging);
  return ptr != nullptr;
}
}  // namespace

bool DawnHost::readback_rgba8(WGPUTexture texture, uint32_t w, uint32_t h,
                              uint8_t* out_rgba, bool flip_y) const {
  if (!impl_ || !out_rgba) return false;
  return readback_mapped(
      *this, texture,
      w, h, [&](const uint8_t* ptr, uint32_t bpr, WGPUTextureFormat fmt) {
        const bool f32 = (fmt == WGPUTextureFormat_RGBA32Float);
        const bool f16 = (fmt == WGPUTextureFormat_RGBA16Float);
        const bool bgra = (fmt == WGPUTextureFormat_BGRA8Unorm ||
                           fmt == WGPUTextureFormat_BGRA8UnormSrgb);
        for (uint32_t y = 0; y < h; ++y) {
          const uint32_t src_y = flip_y ? (h - 1u - y) : y;
          const uint8_t* row = ptr + (size_t)src_y * bpr;
          uint8_t* out_row = out_rgba + (size_t)y * w * 4;
          if (f32) {
            const auto* frow = reinterpret_cast<const float*>(row);
            for (uint32_t i = 0; i < w * 4; ++i) {
              const float v = std::isfinite(frow[i])
                                  ? std::clamp(frow[i], 0.f, 1.f)
                                  : 0.f;
              out_row[i] = (uint8_t)std::lround(v * 255.f);
            }
          } else if (f16) {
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
      });
}

bool DawnHost::readback_rgba32f(WGPUTexture texture, uint32_t w, uint32_t h,
                                float* out_rgba, bool flip_y) const {
  if (!impl_ || !out_rgba) return false;
  return readback_mapped(
      *this, texture,
      w, h, [&](const uint8_t* ptr, uint32_t bpr, WGPUTextureFormat fmt) {
        const bool f32 = (fmt == WGPUTextureFormat_RGBA32Float);
        const bool f16 = (fmt == WGPUTextureFormat_RGBA16Float);
        const bool bgra = (fmt == WGPUTextureFormat_BGRA8Unorm ||
                           fmt == WGPUTextureFormat_BGRA8UnormSrgb);
        constexpr float kInv255 = 1.f / 255.f;
        for (uint32_t y = 0; y < h; ++y) {
          const uint32_t src_y = flip_y ? (h - 1u - y) : y;
          const uint8_t* row = ptr + (size_t)src_y * bpr;
          float* out_row = out_rgba + (size_t)y * w * 4;
          if (f32) {
            std::memcpy(out_row, row, (size_t)w * 16);
          } else if (f16) {
            const auto* hrow = reinterpret_cast<const uint16_t*>(row);
            for (uint32_t i = 0; i < w * 4; ++i)
              out_row[i] = half_to_float(hrow[i]);
          } else if (!bgra) {
            for (uint32_t i = 0; i < w * 4; ++i)
              out_row[i] = (float)row[i] * kInv255;
          } else {
            for (uint32_t x = 0; x < w; ++x) {
              out_row[x * 4 + 0] = (float)row[x * 4 + 2] * kInv255;
              out_row[x * 4 + 1] = (float)row[x * 4 + 1] * kInv255;
              out_row[x * 4 + 2] = (float)row[x * 4 + 0] * kInv255;
              out_row[x * 4 + 3] = (float)row[x * 4 + 3] * kInv255;
            }
          }
        }
      });
}

bool DawnHost::generate_mipmaps(WGPUTexture texture) const {
  if (!impl_ || !texture) return false;
  const uint32_t mips = wgpuTextureGetMipLevelCount(texture);
  if (mips <= 1u) return true;
  if (wgpuTextureGetDimension(texture) != WGPUTextureDimension_2D ||
      wgpuTextureGetSampleCount(texture) != 1u ||
      (wgpuTextureGetUsage(texture) &
       (WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding)) !=
          (WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding))
    return false;
  WGPUDevice dev = impl_->device.Get();
  WGPUQueue q = impl_->queue.Get();
  if (!dev || !q || !impl_->fullscreen_vs || !impl_->samplers[0]) return false;
  std::lock_guard<std::mutex> lock(impl_->mip_mu);
  if (!impl_->mip_pl) {
    static constexpr const char* kMipFs =
        "@group(0) @binding(0) var t: texture_2d<f32>;"
        "@group(0) @binding(1) var s: sampler;"
        "@fragment fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {"
        " return textureSample(t, s, uv); }";
    if (!impl_->mip_fs)
      impl_->mip_fs = create_wgsl_module_raw(dev, kMipFs, "motolii_mip_fs");
    if (!impl_->mip_bgl && impl_->mip_fs) {
      WGPUBindGroupLayoutEntry bge[2] = {};
      bge[0].binding = 0;
      bge[0].visibility = WGPUShaderStage_Fragment;
      bge[0].texture.sampleType = WGPUTextureSampleType_Float;
      bge[0].texture.viewDimension = WGPUTextureViewDimension_2D;
      bge[1].binding = 1;
      bge[1].visibility = WGPUShaderStage_Fragment;
      bge[1].sampler.type = WGPUSamplerBindingType_Filtering;
      WGPUBindGroupLayoutDescriptor bgld{};
      bgld.entryCount = 2;
      bgld.entries = bge;
      impl_->mip_bgl = wgpuDeviceCreateBindGroupLayout(dev, &bgld);
    }
    if (impl_->mip_bgl) {
      WGPUPipelineLayoutDescriptor pld{};
      pld.bindGroupLayoutCount = 1;
      pld.bindGroupLayouts = &impl_->mip_bgl;
      impl_->mip_pl = wgpuDeviceCreatePipelineLayout(dev, &pld);
    }
    if (!impl_->mip_fs || !impl_->mip_bgl || !impl_->mip_pl) return false;
  }
  const WGPUTextureFormat fmt = wgpuTextureGetFormat(texture);
  WGPURenderPipeline& pipe = impl_->mip_pipelines[(uint32_t)fmt];
  if (!pipe) {
    WGPUColorTargetState ct{};
    ct.format = fmt;
    ct.writeMask = WGPUColorWriteMask_All;
    WGPUFragmentState fs{};
    fs.module = impl_->mip_fs;
    fs.entryPoint = {"fs_main", WGPU_STRLEN};
    fs.targetCount = 1;
    fs.targets = &ct;
    WGPURenderPipelineDescriptor pd{};
    pd.layout = impl_->mip_pl;
    pd.vertex.module = impl_->fullscreen_vs;
    pd.vertex.entryPoint = {"vs_main", WGPU_STRLEN};
    pd.primitive.topology = WGPUPrimitiveTopology_TriangleList;
    pd.multisample.count = 1;
    pd.multisample.mask = ~0u;
    pd.fragment = &fs;
    pipe = wgpuDeviceCreateRenderPipeline(dev, &pd);
    if (!pipe) return false;
  }
  WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(dev, nullptr);
  if (!enc) return false;
  bool ok = true;
  for (uint32_t lvl = 1; lvl < mips && ok; ++lvl) {
    WGPUTextureViewDescriptor svd{};
    svd.format = fmt;
    svd.dimension = WGPUTextureViewDimension_2D;
    svd.baseMipLevel = lvl - 1u;
    svd.mipLevelCount = 1u;
    svd.baseArrayLayer = 0u;
    svd.arrayLayerCount = 1u;
    svd.aspect = WGPUTextureAspect_All;
    WGPUTextureView srcV = wgpuTextureCreateView(texture, &svd);
    svd.baseMipLevel = lvl;
    WGPUTextureView dstV = wgpuTextureCreateView(texture, &svd);
    WGPUBindGroup grp = nullptr;
    WGPURenderPassEncoder rp = nullptr;
    if (srcV && dstV) {
      WGPUBindGroupEntry bg[2] = {};
      bg[0].binding = 0;
      bg[0].textureView = srcV;
      bg[1].binding = 1;
      bg[1].sampler = impl_->samplers[0];
      WGPUBindGroupDescriptor bgd{};
      bgd.layout = impl_->mip_bgl;
      bgd.entryCount = 2;
      bgd.entries = bg;
      grp = wgpuDeviceCreateBindGroup(dev, &bgd);
      WGPURenderPassColorAttachment ca{};
      ca.view = dstV;
      ca.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
      ca.loadOp = WGPULoadOp_Clear;
      ca.storeOp = WGPUStoreOp_Store;
      WGPURenderPassDescriptor rpd{};
      rpd.colorAttachmentCount = 1;
      rpd.colorAttachments = &ca;
      if (grp) rp = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
    }
    if (rp) {
      wgpuRenderPassEncoderSetPipeline(rp, pipe);
      wgpuRenderPassEncoderSetBindGroup(rp, 0, grp, 0, nullptr);
      wgpuRenderPassEncoderDraw(rp, 3, 1, 0, 0);
      wgpuRenderPassEncoderEnd(rp);
      wgpuRenderPassEncoderRelease(rp);
    } else {
      ok = false;
    }
    if (grp) wgpuBindGroupRelease(grp);
    if (srcV) wgpuTextureViewRelease(srcV);
    if (dstV) wgpuTextureViewRelease(dstV);
  }
  WGPUCommandBuffer cmd = ok ? wgpuCommandEncoderFinish(enc, nullptr) : nullptr;
  if (cmd) {
    wgpuQueueSubmit(q, 1, &cmd);
    wgpuCommandBufferRelease(cmd);
  } else {
    ok = false;
  }
  wgpuCommandEncoderRelease(enc);
  return ok;
}

const void* motolii_dawn_proc_table() {
  return &dawn::native::GetProcs();
}

}  // namespace motolii
