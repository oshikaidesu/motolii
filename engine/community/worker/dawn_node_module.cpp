// Google Dawn official dawn.node N-API module + Motolii zero-copy shared-surface helpers
// (macOS IOSurface, Windows named DXGI NT handle: gpu/shared_image.cpp makes them).
// Compiles directly against the Dawn deps/filament.sh pins, dawn/src/dawn/node/{interop,binding}, without patching Dawn.
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <IOSurface/IOSurface.h>
#endif

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <d3d12.h>
#include <wrl/client.h>
#include "dawn/native/D3D12Backend.h"
#else
#include <dlfcn.h>
#endif

#include <cstdio>
#include <memory>
#include <string>
#include <tuple>
#include <type_traits>
#include <utility>
#include <vector>

#include "dawn/dawn_proc.h"
#include "dawn/native/DawnNative.h"
#include "dawn/webgpu_cpp.h"
#include "src/dawn/node/binding/AsyncRunner.h"
#include "src/dawn/node/binding/Flags.h"
#include "src/dawn/node/binding/GPU.h"
#include "src/dawn/node/binding/GPUDevice.h"
#include "src/dawn/node/binding/GPUTexture.h"

namespace {

// Distinct N-API type tags prevent JS callers from confusing HostContext and SharedSurfaceSlot externals.
constexpr napi_type_tag kHostTag = {0x9a41c82e7b104f51ull, 0x3d82b719e05f6a22ull};
constexpr napi_type_tag kSlotTag = {0x7c19e452a83b409full, 0x51a0f3c6821d9e44ull};

template <typename T>
T* unwrap_tagged_external(Napi::Env env, Napi::Value val,
                          const napi_type_tag& tag) {
  if (!val.IsExternal()) return nullptr;
  bool match = false;
  if (napi_check_object_type_tag(env, val, &tag, &match) != napi_ok || !match)
    return nullptr;
  return val.As<Napi::External<T>>().Data();
}

struct HostContext {
  // Declared first so it is destroyed last: AsyncRunner keeps a raw pointer to it.
  std::unique_ptr<dawn::native::Instance> native;
  wgpu::Instance instance;
  wgpu::Adapter adapter;
  wgpu::Device device;
  std::shared_ptr<wgpu::binding::AsyncRunner> async;
};

struct SharedSurfaceSlot {
#ifdef __APPLE__
  IOSurfaceRef iosurf = nullptr;
#elif defined(_WIN32)
  HANDLE handle = nullptr;
#endif
  wgpu::SharedTextureMemory mem;
  wgpu::Texture tex;
  uint32_t width = 0;
  uint32_t height = 0;
  bool as_input = false;
  bool in_access = false;

  void release() {
    if (in_access && mem && tex) {
      wgpu::SharedTextureMemoryEndAccessState ended{};
      mem.EndAccess(tex, &ended);
      in_access = false;
    }
    tex = nullptr;
    mem = nullptr;
#ifdef __APPLE__
    if (iosurf) CFRelease(iosurf), iosurf = nullptr;
#elif defined(_WIN32)
    if (handle) CloseHandle(handle), handle = nullptr;
#endif
  }

  ~SharedSurfaceSlot() { release(); }
};

Napi::Value CreateGPU(const Napi::CallbackInfo& info) {
  const auto& env = info.Env();
  std::tuple<std::vector<std::string>> args;
  if (auto res = wgpu::interop::FromJS(info, args); !res) {
    Napi::Error::New(env, res.error).ThrowAsJavaScriptException();
    return env.Undefined();
  }
  wgpu::binding::Flags flags;
  for (const auto& arg : std::get<0>(args)) {
    const size_t sep = arg.find('=');
    if (sep == std::string::npos) {
      Napi::Error::New(env, "Flags expected <key>=<value>")
          .ThrowAsJavaScriptException();
      return env.Undefined();
    }
    flags.Set(arg.substr(0, sep), arg.substr(sep + 1));
  }
  return wgpu::interop::GPU::Create<wgpu::binding::GPU>(env, std::move(flags));
}

// Creates a Dawn Instance + Adapter + Device with platform zero-copy shared
// texture features enabled, returning { host, device } as a genuine dawn.node GPUDevice.
Napi::Value CreateHostDevice(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  auto* host = new HostContext();

  const wgpu::InstanceFeatureName inst_feat =
      wgpu::InstanceFeatureName::TimedWaitAny;
  wgpu::InstanceDescriptor inst_desc{};
  inst_desc.requiredFeatureCount = 1;
  inst_desc.requiredFeatures = &inst_feat;
  // A dawn::native::Instance, as Dawn's own binding/GPU.cpp makes one: the pinned AsyncRunner::Create takes it.
  host->native = std::make_unique<dawn::native::Instance>(&inst_desc);
  host->instance = wgpu::Instance(host->native->Get());
  if (!host->instance) {
    delete host;
    Napi::Error::New(env, "Failed to create Dawn wgpu::Instance")
        .ThrowAsJavaScriptException();
    return env.Undefined();
  }

  wgpu::RequestAdapterOptions adapter_opts{};
  adapter_opts.powerPreference = wgpu::PowerPreference::HighPerformance;
#ifdef __APPLE__
  adapter_opts.backendType = wgpu::BackendType::Metal;
#elif defined(_WIN32)
  adapter_opts.backendType = wgpu::BackendType::D3D12;
#endif

  std::string adapter_err;
  wgpu::Future adapter_future = host->instance.RequestAdapter(
      &adapter_opts, wgpu::CallbackMode::WaitAnyOnly,
      [&](wgpu::RequestAdapterStatus status, wgpu::Adapter a,
          wgpu::StringView msg) {
        if (status == wgpu::RequestAdapterStatus::Success && a) {
          host->adapter = std::move(a);
        } else {
          adapter_err = std::string(msg.data ? msg.data : "requestAdapter failed",
                                    msg.length);
        }
      });
  host->instance.WaitAny(adapter_future, 5'000'000'000ull);

  if (!host->adapter) {
    delete host;
    Napi::Error::New(env, adapter_err.empty() ? "No WebGPU adapter" : adapter_err)
        .ThrowAsJavaScriptException();
    return env.Undefined();
  }

  std::vector<wgpu::FeatureName> feats;
  auto add_if = [&](wgpu::FeatureName f) {
    if (host->adapter.HasFeature(f)) feats.push_back(f);
  };
  add_if(wgpu::FeatureName::IndirectFirstInstance);
  add_if(wgpu::FeatureName::Float32Filterable);
  add_if(wgpu::FeatureName::Depth32FloatStencil8);
  add_if(wgpu::FeatureName::TextureCompressionBC);
  add_if(wgpu::FeatureName::RG11B10UfloatRenderable);
  add_if(wgpu::FeatureName::BGRA8UnormStorage);
#ifdef __APPLE__
  add_if(wgpu::FeatureName::SharedTextureMemoryIOSurface);
#elif defined(_WIN32)
  add_if(wgpu::FeatureName::SharedTextureMemoryDXGISharedHandle);
#endif

  wgpu::DeviceDescriptor dev_desc{};
  dev_desc.requiredFeatureCount = feats.size();
  dev_desc.requiredFeatures = feats.empty() ? nullptr : feats.data();
  dev_desc.SetUncapturedErrorCallback(
      [](const wgpu::Device&, wgpu::ErrorType type, wgpu::StringView msg) {
        std::fprintf(stderr, "[dawn.node] WebGPU error (%d): %.*s\n", (int)type,
                     (int)msg.length, msg.data ? msg.data : "");
      });

  std::string dev_err;
  wgpu::Future dev_future = host->adapter.RequestDevice(
      &dev_desc, wgpu::CallbackMode::WaitAnyOnly,
      [&](wgpu::RequestDeviceStatus status, wgpu::Device d,
          wgpu::StringView msg) {
        if (status == wgpu::RequestDeviceStatus::Success && d) {
          host->device = std::move(d);
        } else {
          dev_err = std::string(msg.data ? msg.data : "requestDevice failed",
                                msg.length);
        }
      });
  host->instance.WaitAny(dev_future, 5'000'000'000ull);

  if (!host->device) {
    delete host;
    Napi::Error::New(env, dev_err.empty() ? "Failed to create Dawn device" : dev_err)
        .ThrowAsJavaScriptException();
    return env.Undefined();
  }

  auto create_async = [](auto fn, HostContext* h) {
    if constexpr (std::is_invocable_v<decltype(fn), dawn::native::Instance*>) {
      return fn(h->native.get());
    } else {
      return fn(h->instance.Get());
    }
  };
  host->async = create_async(&wgpu::binding::AsyncRunner::Create, host);
  wgpu::interop::Promise<wgpu::interop::Interface<wgpu::interop::GPUDeviceLostInfo>>
      lost(env, PROMISE_INFO);
  // The binding destroys host->device only when this JS device is collected; the runner keeps it for the process.
  auto gpu_device = std::make_unique<wgpu::binding::GPUDevice>(
      env, dev_desc, host->device, lost, host->async);
  auto js_device = wgpu::interop::GPUDevice::Bind(env, std::move(gpu_device));

  auto js_host = Napi::External<HostContext>::New(
      env, host, [](Napi::Env, HostContext* h) { delete h; });
  napi_type_tag_object(env, js_host, &kHostTag);

  Napi::Object out = Napi::Object::New(env);
  out.Set("host", js_host);
  out.Set("device", Napi::Value(env, js_device));
  return out;
}

// Wraps an imported SharedTextureMemory as a dawn.node GPUTexture: { texture, slot }, or null.
// `slot` already owns the platform surface (released with it on any failure).
Napi::Value WrapSharedMemory(Napi::Env env, HostContext* host,
                             SharedSurfaceSlot* slot, wgpu::SharedTextureMemory mem,
                             uint32_t w, uint32_t h, bool as_input) {
  std::unique_ptr<SharedSurfaceSlot> owned(slot);
  if (!mem) return env.Null();

  wgpu::TextureFormat format = wgpu::TextureFormat::BGRA8Unorm;
  wgpu::SharedTextureMemoryProperties props{};
  if (mem.GetProperties(&props) == wgpu::Status::Success) {
    if (props.format != wgpu::TextureFormat::Undefined) format = props.format;
    if (props.size.width && props.size.height) w = props.size.width, h = props.size.height;
  }

  wgpu::TextureDescriptor td{};
  td.size = {w, h, 1};
  td.format = format;
  td.usage = as_input
                 ? (wgpu::TextureUsage::TextureBinding |
                    wgpu::TextureUsage::CopySrc)
                 : (wgpu::TextureUsage::RenderAttachment |
                    wgpu::TextureUsage::CopySrc |
                    wgpu::TextureUsage::TextureBinding);
  td.dimension = wgpu::TextureDimension::e2D;
  td.mipLevelCount = 1;
  td.sampleCount = 1;

  wgpu::Texture tex = mem.CreateTexture(&td);
  if (!tex) return env.Null();

  slot->mem = mem;
  slot->tex = tex;
  slot->width = w;
  slot->height = h;
  slot->as_input = as_input;

  auto js_tex = wgpu::interop::GPUTexture::Create<wgpu::binding::GPUTexture>(
      env, host->device, td, tex);
  auto js_slot = Napi::External<SharedSurfaceSlot>::New(
      env, owned.release(), [](Napi::Env, SharedSurfaceSlot* s) { delete s; });
  napi_type_tag_object(env, js_slot, &kSlotTag);

  Napi::Object res = Napi::Object::New(env);
  res.Set("texture", Napi::Value(env, js_tex));
  res.Set("slot", js_slot);
  return res;
}

// importIOSurface(host, id, width, height, asInput) -> { texture, slot }   (macOS)
Napi::Value ImportIOSurface(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
#ifdef __APPLE__
  if (info.Length() < 5) return env.Null();
  auto* host = unwrap_tagged_external<HostContext>(env, info[0], kHostTag);
  if (!host || !host->device) return env.Null();
  const uint32_t id = info[1].As<Napi::Number>().Uint32Value();
  const uint32_t w = info[2].As<Napi::Number>().Uint32Value();
  const uint32_t h = info[3].As<Napi::Number>().Uint32Value();
  const bool as_input = info[4].As<Napi::Boolean>().Value();
  if (!id || !w || !h) return env.Null();

  IOSurfaceRef iosurf = IOSurfaceLookup((IOSurfaceID)id);
  if (!iosurf) return env.Null();
  auto* slot = new SharedSurfaceSlot();
  slot->iosurf = iosurf;

  wgpu::SharedTextureMemoryIOSurfaceDescriptor from{};
  from.ioSurface = iosurf;
  wgpu::SharedTextureMemoryDescriptor smd{};
  smd.nextInChain = &from;
  return WrapSharedMemory(env, host, slot,
                          host->device.ImportSharedTextureMemory(&smd), w, h,
                          as_input);
#else
  (void)info;
  return env.Null();
#endif
}

// importDXGI(host, name, width, height, asInput) -> { texture, slot }   (Windows: a named NT handle)
Napi::Value ImportDXGI(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
#ifdef _WIN32
  if (info.Length() < 5 || !info[1].IsString()) return env.Null();
  auto* host = unwrap_tagged_external<HostContext>(env, info[0], kHostTag);
  if (!host || !host->device) return env.Null();
  const std::u16string name = info[1].As<Napi::String>().Utf16Value();
  const uint32_t w = info[2].As<Napi::Number>().Uint32Value();
  const uint32_t h = info[3].As<Napi::Number>().Uint32Value();
  const bool as_input = info[4].As<Napi::Boolean>().Value();
  if (name.empty() || !w || !h) return env.Null();

  Microsoft::WRL::ComPtr<ID3D12Device> d3d =
      dawn::native::d3d12::GetD3D12Device(host->device.Get());
  HANDLE handle = nullptr;
  if (!d3d || FAILED(d3d->OpenSharedHandleByName(
                  reinterpret_cast<const wchar_t*>(name.c_str()), GENERIC_ALL,
                  &handle)))
    return env.Null();
  auto* slot = new SharedSurfaceSlot();
  slot->handle = handle;

  wgpu::SharedTextureMemoryDXGISharedHandleDescriptor from{};
  from.handle = handle;
  from.useKeyedMutex = false;
  wgpu::SharedTextureMemoryDescriptor smd{};
  smd.nextInChain = &from;
  return WrapSharedMemory(env, host, slot,
                          host->device.ImportSharedTextureMemory(&smd), w, h,
                          as_input);
#else
  (void)info;
  return env.Null();
#endif
}

Napi::Value BeginSurface(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() < 2) return env.Undefined();
  auto* slot = unwrap_tagged_external<SharedSurfaceSlot>(env, info[0], kSlotTag);
  const bool initialized = info[1].As<Napi::Boolean>().Value();
  if (slot && slot->mem && slot->tex && !slot->in_access) {
    wgpu::SharedTextureMemoryBeginAccessDescriptor begin{};
    begin.initialized = initialized;
    if (slot->mem.BeginAccess(slot->tex, &begin) == wgpu::Status::Success) {
      slot->in_access = true;
    }
  }
  return env.Undefined();
}

Napi::Value EndSurface(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() < 1) return env.Undefined();
  auto* slot = unwrap_tagged_external<SharedSurfaceSlot>(env, info[0], kSlotTag);
  if (slot && slot->mem && slot->tex && slot->in_access) {
    wgpu::SharedTextureMemoryEndAccessState ended{};
    slot->mem.EndAccess(slot->tex, &ended);
    slot->in_access = false;
  }
  return env.Undefined();
}

Napi::Value ReleaseSurface(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() < 1) return env.Undefined();
  auto* slot = unwrap_tagged_external<SharedSurfaceSlot>(env, info[0], kSlotTag);
  if (slot) slot->release();
  return env.Undefined();
}

// Blocks without busy-spinning via Dawn's WaitAny (with a 5s timeout guard).
Napi::Value WaitQueueDone(const Napi::CallbackInfo& info) {
  Napi::Env env = info.Env();
  if (info.Length() < 1) return Napi::Boolean::New(env, false);
  auto* host = unwrap_tagged_external<HostContext>(env, info[0], kHostTag);
  if (!host || !host->device || !host->instance)
    return Napi::Boolean::New(env, false);
  bool ok = false;
  wgpu::Future f = host->device.GetQueue().OnSubmittedWorkDone(
      wgpu::CallbackMode::WaitAnyOnly,
      [&](wgpu::QueueWorkDoneStatus st, wgpu::StringView) {
        ok = (st == wgpu::QueueWorkDoneStatus::Success);
      });
  const wgpu::WaitStatus ws = host->instance.WaitAny(f, 5'000'000'000ull);
  return Napi::Boolean::New(env, ws == wgpu::WaitStatus::Success && ok);
}

}  // namespace

NAPI_MODULE_EXPORT Napi::Object Initialize(Napi::Env env, Napi::Object exports) {
#ifndef _WIN32
  using HostProcs = const DawnProcTable* (*)();
  auto hostProcs =
      reinterpret_cast<HostProcs>(dlsym(RTLD_DEFAULT, "motolii_dawn_procs"));
  dawnProcSetProcs(hostProcs ? hostProcs() : &dawn::native::GetProcs());
#endif
  // (Windows: webgpu_dawn.lib defines the wgpu* entry points itself, so there is no proc table to set)

  exports.Set("globals", wgpu::interop::Initialize(env));
  exports.Set("create", Napi::Function::New<CreateGPU>(env));
  exports.Set("createHostDevice", Napi::Function::New<CreateHostDevice>(env));
  exports.Set("importIOSurface", Napi::Function::New<ImportIOSurface>(env));
  exports.Set("importDXGI", Napi::Function::New<ImportDXGI>(env));
  exports.Set("beginSurface", Napi::Function::New<BeginSurface>(env));
  exports.Set("endSurface", Napi::Function::New<EndSurface>(env));
  exports.Set("releaseSurface", Napi::Function::New<ReleaseSurface>(env));
  exports.Set("waitQueueDone", Napi::Function::New<WaitQueueDone>(env));
  return exports;
}

NODE_API_MODULE(addon, Initialize)
