// Implements SharedImage: OS-backed zero-copy GPU texture shared across Dawn,
// ANGLE, dawn.node, ThorVG/Skia, and Filament with MTLSharedEvent GPU fences.
#include "gpu/shared_image.h"

#include "base/text_util.h"
#include "gpu/angle_host.h"

#include <functional>
#include <utility>
#include <vector>

#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#include <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurface.h>
#elif defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <d3d12.h>
#include <dawn/native/D3D12Backend.h>
#include <wrl/client.h>

#include <atomic>
#endif

namespace motolii {

namespace {

#if defined(__APPLE__)
struct MtlFencePoint {
  void* mtl_event = nullptr;  // Owned CoreFoundation / ObjC retain
  uint64_t value = 0;
};

void clear_fences(std::vector<MtlFencePoint>& list) {
  for (auto& fp : list) {
    if (fp.mtl_event) CFRelease(fp.mtl_event);
  }
  list.clear();
}

IOSurfaceRef create_iosurface(uint32_t w, uint32_t h, SharedImageFormat fmt) {
  const bool f16 = (fmt == SharedImageFormat::RGBA16F);
  const uint32_t bpp = f16 ? 8u : 4u;
  const uint32_t bpr = (w * bpp + 63u) & ~63u;
  const uint32_t alloc = bpr * h;
  const uint32_t cv_fmt =
      f16 ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA;

  CFStringRef keys[7] = {
      kIOSurfaceWidth,           kIOSurfaceHeight,
      kIOSurfaceBytesPerElement, kIOSurfaceBytesPerRow,
      kIOSurfaceAllocSize,       kIOSurfacePixelFormat,
      kIOSurfaceIsGlobal,
  };
  int32_t vals[6] = {(int32_t)w,   (int32_t)h,     (int32_t)bpp,
                     (int32_t)bpr, (int32_t)alloc, (int32_t)cv_fmt};
  CFTypeRef cf_vals[7];
  for (int i = 0; i < 6; ++i)
    cf_vals[i] = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &vals[i]);
  cf_vals[6] = kCFBooleanTrue;
  CFDictionaryRef dict = CFDictionaryCreate(
      kCFAllocatorDefault, reinterpret_cast<const void**>(keys),
      reinterpret_cast<const void**>(cf_vals), 7,
      &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
  for (int i = 0; i < 6; ++i) CFRelease(cf_vals[i]);
  IOSurfaceRef surf = IOSurfaceCreate(dict);
  CFRelease(dict);
  return surf;
}
#endif

WGPUTextureFormat to_wgpu_format(SharedImageFormat fmt) {
  return fmt == SharedImageFormat::RGBA16F ? WGPUTextureFormat_RGBA16Float
                                           : WGPUTextureFormat_BGRA8Unorm;
}

#if defined(_WIN32)
struct DxgiFencePoint {
  HANDLE handle = nullptr;  // Owned duplicated NT handle
  uint64_t value = 0;
};

void clear_dxgi_fences(std::vector<DxgiFencePoint>& list) {
  for (auto& fp : list) {
    if (fp.handle) CloseHandle(fp.handle);
  }
  list.clear();
}

DXGI_FORMAT to_dxgi_format(SharedImageFormat fmt) {
  return fmt == SharedImageFormat::RGBA16F ? DXGI_FORMAT_R16G16B16A16_FLOAT
                                           : DXGI_FORMAT_B8G8R8A8_UNORM;
}
#endif

}  // namespace

struct SharedImage::Impl {
  const DawnHost* dawn_host = nullptr;
  WGPUDevice dawn_device = nullptr;
  uint32_t width = 0;
  uint32_t height = 0;
  SharedImageFormat format = SharedImageFormat::BGRA8;
  SharedImageOrigin origin = SharedImageOrigin::TopLeft;

#if defined(__APPLE__)
  IOSurfaceRef iosurface = nullptr;
  uint64_t iosurface_id = 0;
  std::vector<MtlFencePoint> pending_for_dawn;
  std::vector<MtlFencePoint> pending_for_angle;
#elif defined(_WIN32)
  ID3D12Resource* d3d_resource = nullptr;
  HANDLE dxgi_handle = nullptr;
  std::string dxgi_name;
  ID3D12Fence* dxgi_fence = nullptr;
  HANDLE dxgi_fence_handle = nullptr;
  std::string dxgi_fence_name;
  uint64_t dxgi_fence_value = 0;
  bool use_keyed_mutex = false;
  std::vector<DxgiFencePoint> pending_for_dawn;
  std::vector<DxgiFencePoint> pending_for_external;
#endif

  WGPUSharedTextureMemory dawn_mem = nullptr;
  WGPUTexture dawn_tex = nullptr;
  bool dawn_in_access = false;
  bool cleared = false;

  // Lazy ANGLE representation bound on first begin_angle().
  bool angle_attached = false;
  uint32_t angle_tex = 0;
  uint32_t angle_fbo = 0;
  uint32_t angle_target = 0;
  std::function<void()> angle_detach;

  bool last_used_shared_fence = false;

#if defined(__APPLE__)
  static std::unique_ptr<Impl> wrap_iosurface(const DawnHost& dawn,
                                              IOSurfaceRef iosurf, uint32_t w,
                                              uint32_t h,
                                              SharedImageFormat fmt,
                                              SharedImageOrigin orig,
                                              std::string* error) {
    if (!dawn.device() || !iosurf || !w || !h) {
      if (iosurf) CFRelease(iosurf);
      if (error) *error = "invalid arguments to SharedImage";
      return nullptr;
    }
    auto s = std::make_unique<Impl>();
    s->dawn_host = &dawn;
    s->dawn_device = dawn.device();
    s->width = w;
    s->height = h;
    s->format = fmt;
    s->origin = orig;
    s->iosurface = iosurf;
    s->iosurface_id = (uint64_t)IOSurfaceGetID(iosurf);

    WGPUSharedTextureMemoryIOSurfaceDescriptor io_desc{};
    io_desc.chain.sType = WGPUSType_SharedTextureMemoryIOSurfaceDescriptor;
    io_desc.ioSurface = iosurf;
    WGPUSharedTextureMemoryDescriptor mem_desc{};
    mem_desc.nextInChain = &io_desc.chain;
    s->dawn_mem = wgpuDeviceImportSharedTextureMemory(dawn.device(), &mem_desc);
    if (!s->dawn_mem) {
      if (error)
        *error = "wgpuDeviceImportSharedTextureMemory(IOSurface) failed";
      return nullptr;
    }

    WGPUTextureDescriptor td{};
    td.label = {"motolii_shared_image", WGPU_STRLEN};
    td.usage = WGPUTextureUsage_TextureBinding |
               WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc |
               WGPUTextureUsage_CopyDst;
    td.dimension = WGPUTextureDimension_2D;
    td.size = {w, h, 1};
    td.format = to_wgpu_format(fmt);
    td.mipLevelCount = 1;
    td.sampleCount = 1;
    s->dawn_tex = wgpuSharedTextureMemoryCreateTexture(s->dawn_mem, &td);
    if (!s->dawn_tex) {
      if (error) *error = "wgpuSharedTextureMemoryCreateTexture failed";
      return nullptr;
    }
    return s;
  }
#endif

#if defined(_WIN32)
  // Takes ownership of `resource`, `handle`, `fence`, and `fence_handle` even
  // when Dawn import fails, so failure paths cannot leak OS handles.
  static std::unique_ptr<Impl> wrap_dxgi(const DawnHost& dawn,
                                         ID3D12Resource* resource,
                                         HANDLE handle, std::string name,
                                         ID3D12Fence* fence,
                                         HANDLE fence_handle,
                                         std::string fence_name, uint32_t w,
                                         uint32_t h, SharedImageFormat fmt,
                                         SharedImageOrigin orig,
                                         bool use_keyed_mutex,
                                         std::string* error) {
    if (!dawn.device() || !handle) {
      if (fence_handle) CloseHandle(fence_handle);
      if (fence) fence->Release();
      if (handle) CloseHandle(handle);
      if (resource) resource->Release();
      if (error) *error = "invalid arguments to SharedImage";
      return nullptr;
    }
    auto s = std::make_unique<Impl>();
    s->dawn_host = &dawn;
    s->dawn_device = dawn.device();
    s->width = w;
    s->height = h;
    s->format = fmt;
    s->origin = orig;
    s->d3d_resource = resource;
    s->dxgi_handle = handle;
    s->dxgi_name = std::move(name);
    s->dxgi_fence = fence;
    s->dxgi_fence_handle = fence_handle;
    s->dxgi_fence_name = std::move(fence_name);
    s->use_keyed_mutex = use_keyed_mutex;

    WGPUSharedTextureMemoryDXGISharedHandleDescriptor dxgi_desc =
        WGPU_SHARED_TEXTURE_MEMORY_DXGI_SHARED_HANDLE_DESCRIPTOR_INIT;
    dxgi_desc.handle = handle;
    dxgi_desc.useKeyedMutex = use_keyed_mutex ? WGPU_TRUE : WGPU_FALSE;
    WGPUSharedTextureMemoryDescriptor mem_desc{};
    mem_desc.nextInChain = &dxgi_desc.chain;
    s->dawn_mem = wgpuDeviceImportSharedTextureMemory(dawn.device(), &mem_desc);
    if (!s->dawn_mem) {
      if (error)
        *error = "wgpuDeviceImportSharedTextureMemory(DXGI) failed";
      return nullptr;
    }

    WGPUSharedTextureMemoryProperties props{};
    if (wgpuSharedTextureMemoryGetProperties(s->dawn_mem, &props) !=
        WGPUStatus_Success) {
      if (error)
        *error = "wgpuSharedTextureMemoryGetProperties(DXGI) failed";
      return nullptr;
    }
    if (props.size.width && props.size.height) {
      s->width = props.size.width;
      s->height = props.size.height;
    }
    if (props.format == WGPUTextureFormat_RGBA16Float) {
      s->format = SharedImageFormat::RGBA16F;
    } else if (props.format == WGPUTextureFormat_BGRA8Unorm) {
      s->format = SharedImageFormat::BGRA8;
    } else if (props.format != WGPUTextureFormat_Undefined) {
      if (error) *error = "unsupported DXGI SharedTextureMemory format";
      return nullptr;
    }
    if (!s->width || !s->height) {
      if (error) *error = "DXGI SharedTextureMemory has no texture size";
      return nullptr;
    }

    WGPUTextureDescriptor td{};
    td.label = {"motolii_shared_image", WGPU_STRLEN};
    td.usage = WGPUTextureUsage_TextureBinding |
               WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc |
               WGPUTextureUsage_CopyDst;
    td.dimension = WGPUTextureDimension_2D;
    td.size = {s->width, s->height, 1};
    td.format = to_wgpu_format(s->format);
    td.mipLevelCount = 1;
    td.sampleCount = 1;
    s->dawn_tex = wgpuSharedTextureMemoryCreateTexture(s->dawn_mem, &td);
    if (!s->dawn_tex) {
      if (error) *error = "wgpuSharedTextureMemoryCreateTexture failed";
      return nullptr;
    }
    return s;
  }
#endif

  ~Impl() {
    if (dawn_in_access && dawn_mem && dawn_tex) {
      WGPUSharedTextureMemoryEndAccessState ended{};
      wgpuSharedTextureMemoryEndAccess(dawn_mem, dawn_tex, &ended);
      wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
      dawn_in_access = false;
    }
    if (angle_detach) {
      angle_detach();
      angle_detach = nullptr;
    }
    if (dawn_tex) {
      wgpuTextureRelease(dawn_tex);
      dawn_tex = nullptr;
      if (dawn_host) dawn_host->bump_texture_gen();
    }
    if (dawn_mem) wgpuSharedTextureMemoryRelease(dawn_mem);
#if defined(__APPLE__)
    clear_fences(pending_for_dawn);
    clear_fences(pending_for_angle);
    if (iosurface) CFRelease(iosurface);
#elif defined(_WIN32)
    clear_dxgi_fences(pending_for_dawn);
    clear_dxgi_fences(pending_for_external);
    if (dxgi_fence_handle) CloseHandle(dxgi_fence_handle);
    if (dxgi_fence) dxgi_fence->Release();
    if (dxgi_handle) CloseHandle(dxgi_handle);
    if (d3d_resource) d3d_resource->Release();
#endif
  }
};

SharedImage::SharedImage(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {}
SharedImage::~SharedImage() = default;

uint32_t SharedImage::width() const { return impl_ ? impl_->width : 0; }
uint32_t SharedImage::height() const { return impl_ ? impl_->height : 0; }
uint32_t SharedImage::bytes_per_row() const {
  if (!impl_) return 0;
#if defined(__APPLE__)
  if (impl_->iosurface) return (uint32_t)IOSurfaceGetBytesPerRow(impl_->iosurface);
#endif
  const uint32_t bpp = impl_->format == SharedImageFormat::RGBA16F ? 8u : 4u;
  return (impl_->width * bpp + 63u) & ~63u;
}
SharedImageFormat SharedImage::format() const {
  return impl_ ? impl_->format : SharedImageFormat::BGRA8;
}
WGPUTextureFormat SharedImage::wgpu_format() const {
  return to_wgpu_format(format());
}
SharedImageOrigin SharedImage::origin() const {
  return impl_ ? impl_->origin : SharedImageOrigin::TopLeft;
}
void SharedImage::set_origin(SharedImageOrigin o) {
  if (impl_) impl_->origin = o;
}
bool SharedImage::is_cleared() const { return impl_ && impl_->cleared; }
void SharedImage::set_cleared(bool cleared) {
  if (impl_) impl_->cleared = cleared;
}
bool SharedImage::last_sync_used_shared_fence() const {
  return impl_ && impl_->last_used_shared_fence;
}
bool SharedImage::uses_keyed_mutex() const {
#if defined(_WIN32)
  return impl_ && impl_->use_keyed_mutex;
#else
  return false;
#endif
}
const std::string& SharedImage::external_fence_name() const {
  static const std::string empty;
#if defined(_WIN32)
  return impl_ ? impl_->dxgi_fence_name : empty;
#else
  return empty;
#endif
}
bool SharedImage::enqueue_external_fence(void* native_fence_handle,
                                         uint64_t signaled_value) {
  if (!impl_ || !native_fence_handle) return false;
#if defined(__APPLE__)
  CFRetain(native_fence_handle);
  impl_->pending_for_dawn.push_back({native_fence_handle, signaled_value});
  return true;
#elif defined(_WIN32)
  HANDLE dup = nullptr;
  if (!DuplicateHandle(GetCurrentProcess(),
                       static_cast<HANDLE>(native_fence_handle),
                       GetCurrentProcess(), &dup, 0, FALSE,
                       DUPLICATE_SAME_ACCESS) ||
      !dup) {
    return false;
  }
  impl_->pending_for_dawn.push_back({dup, signaled_value});
  return true;
#else
  (void)signaled_value;
  return false;
#endif
}
bool SharedImage::export_dawn_fence(void** native_fence_handle_out,
                                    uint64_t* signaled_value_out) const {
  if (native_fence_handle_out) *native_fence_handle_out = nullptr;
  if (signaled_value_out) *signaled_value_out = 0;
  if (!impl_) return false;
#if defined(__APPLE__)
  if (impl_->pending_for_angle.empty()) return false;
  const auto& fp = impl_->pending_for_angle.back();
  if (!fp.mtl_event) return false;
  if (native_fence_handle_out) {
    CFRetain(fp.mtl_event);
    *native_fence_handle_out = fp.mtl_event;
  }
  if (signaled_value_out) *signaled_value_out = fp.value;
  return true;
#elif defined(_WIN32)
  if (impl_->pending_for_external.empty()) return false;
  const auto& fp = impl_->pending_for_external.back();
  if (!fp.handle) return false;
  if (native_fence_handle_out) {
    HANDLE dup = nullptr;
    if (!DuplicateHandle(GetCurrentProcess(), fp.handle, GetCurrentProcess(),
                         &dup, 0, FALSE, DUPLICATE_SAME_ACCESS) ||
        !dup) {
      return false;
    }
    *native_fence_handle_out = dup;
  }
  if (signaled_value_out) *signaled_value_out = fp.value;
  return true;
#else
  return false;
#endif
}
bool SharedImage::wait_dawn_fence_cpu(uint32_t timeout_ms) {
#if defined(_WIN32)
  if (!impl_) return false;
  if (impl_->pending_for_external.empty()) return true;
  Microsoft::WRL::ComPtr<ID3D12Device> d3d =
      dawn::native::d3d12::GetD3D12Device(impl_->dawn_device);
  if (!d3d) return false;
  for (const auto& fp : impl_->pending_for_external) {
    if (!fp.handle) continue;
    Microsoft::WRL::ComPtr<ID3D12Fence> fence;
    if (FAILED(d3d->OpenSharedHandle(fp.handle, IID_PPV_ARGS(&fence))) ||
        !fence) {
      return false;
    }
    if (fence->GetCompletedValue() >= fp.value) continue;
    HANDLE ev = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (!ev) return false;
    const HRESULT hr = fence->SetEventOnCompletion(fp.value, ev);
    const DWORD waited =
        SUCCEEDED(hr) ? WaitForSingleObject(ev, timeout_ms) : WAIT_FAILED;
    CloseHandle(ev);
    if (waited != WAIT_OBJECT_0) return false;
  }
  clear_dxgi_fences(impl_->pending_for_external);
  return true;
#else
  (void)timeout_ms;
  return true;
#endif
}
WGPUTexture SharedImage::dawn_texture() const {
  return impl_ ? impl_->dawn_tex : nullptr;
}

bool SharedImage::supports_external_sharing() {
#if defined(__APPLE__) || defined(_WIN32)
  return true;
#else
  return false;
#endif
}

const char* SharedImage::external_kind() const {
#if defined(__APPLE__)
  return "iosurface";
#elif defined(_WIN32)
  return "dxgi";
#else
  return "";
#endif
}

uint64_t SharedImage::external_id() const {
#if defined(__APPLE__)
  return impl_ ? impl_->iosurface_id : 0;
#else
  return 0;
#endif
}

const std::string& SharedImage::external_name() const {
  static const std::string empty;
#if defined(_WIN32)
  return impl_ ? impl_->dxgi_name : empty;
#else
  return empty;
#endif
}

void* SharedImage::native_surface() const {
#if defined(__APPLE__)
  return impl_ ? static_cast<void*>(impl_->iosurface) : nullptr;
#elif defined(_WIN32)
  return impl_ ? static_cast<void*>(impl_->d3d_resource) : nullptr;
#else
  return nullptr;
#endif
}

std::unique_ptr<SharedImage> SharedImage::create(const DawnHost& dawn,
                                                 uint32_t width,
                                                 uint32_t height,
                                                 SharedImageFormat format,
                                                 std::string* error) {
#if defined(__APPLE__)
  IOSurfaceRef iosurf = create_iosurface(width, height, format);
  if (!iosurf) {
    if (error) *error = "IOSurfaceCreate failed";
    return nullptr;
  }
  auto impl = Impl::wrap_iosurface(dawn, iosurf, width, height, format,
                                   SharedImageOrigin::TopLeft, error);
  if (!impl) return nullptr;
  return std::unique_ptr<SharedImage>(new SharedImage(std::move(impl)));
#elif defined(_WIN32)
  if (!dawn.device() || !width || !height) {
    if (error) *error = "invalid arguments to SharedImage::create";
    return nullptr;
  }
  Microsoft::WRL::ComPtr<ID3D12Device> d3d =
      dawn::native::d3d12::GetD3D12Device(dawn.device());
  if (!d3d) {
    if (error) *error = "Dawn device is not a D3D12 device";
    return nullptr;
  }

  static std::atomic<uint64_t> seq{0};
  const std::string name = "Local\\motolii_si_" +
                           std::to_string((unsigned long)GetCurrentProcessId()) +
                           "_" + std::to_string(++seq);
  const std::wstring wname = utf8_to_wide(name);

  D3D12_HEAP_PROPERTIES heap{};
  heap.Type = D3D12_HEAP_TYPE_DEFAULT;
  D3D12_RESOURCE_DESC like{};
  like.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
  like.Width = width;
  like.Height = height;
  like.DepthOrArraySize = 1;
  like.MipLevels = 1;
  like.Format = to_dxgi_format(format);
  like.SampleDesc.Count = 1;
  like.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET |
               D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;

  ID3D12Resource* made = nullptr;
  HANDLE handle = nullptr;
  if (FAILED(d3d->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_SHARED, &like,
                                          D3D12_RESOURCE_STATE_COMMON, nullptr,
                                          IID_PPV_ARGS(&made)))) {
    if (error) *error = "D3D12 shared texture creation failed";
    return nullptr;
  }
  if (FAILED(d3d->CreateSharedHandle(made, nullptr, GENERIC_ALL,
                                     wname.c_str(), &handle))) {
    made->Release();
    if (error) *error = "D3D12 CreateSharedHandle failed";
    return nullptr;
  }

  // Create a companion shared ID3D12Fence for cross-API/process GPU sync.
  ID3D12Fence* fence = nullptr;
  HANDLE fence_handle = nullptr;
  std::string fence_name;
  if (SUCCEEDED(d3d->CreateFence(0, D3D12_FENCE_FLAG_SHARED,
                                 IID_PPV_ARGS(&fence))) &&
      fence) {
    const std::string candidate = name + "_fence";
    const std::wstring wfence_name = utf8_to_wide(candidate);
    if (SUCCEEDED(d3d->CreateSharedHandle(fence, nullptr, GENERIC_ALL,
                                          wfence_name.c_str(),
                                          &fence_handle)) &&
        fence_handle) {
      fence_name = candidate;
    } else {
      fence->Release();
      fence = nullptr;
    }
  }

  auto dxgi_impl = Impl::wrap_dxgi(
      dawn, made, handle, name, fence, fence_handle, std::move(fence_name),
      width, height, format, SharedImageOrigin::TopLeft,
      /*use_keyed_mutex=*/false, error);
  if (!dxgi_impl) return nullptr;
  return std::unique_ptr<SharedImage>(new SharedImage(std::move(dxgi_impl)));
#else
  if (!dawn.device() || !width || !height) {
    if (error) *error = "invalid arguments to SharedImage::create";
    return nullptr;
  }
  auto s = std::make_unique<Impl>();
  s->dawn_host = &dawn;
  s->dawn_device = dawn.device();
  s->width = width;
  s->height = height;
  s->format = format;
  s->dawn_tex = dawn.create_texture(
      width, height, to_wgpu_format(format),
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_RenderAttachment |
          WGPUTextureUsage_CopySrc | WGPUTextureUsage_CopyDst);
  if (!s->dawn_tex) {
    if (error) *error = "DawnHost::create_texture failed";
    return nullptr;
  }
  return std::unique_ptr<SharedImage>(new SharedImage(std::move(s)));
#endif
}

std::unique_ptr<SharedImage> SharedImage::import_external(
    const DawnHost& dawn, uint64_t handle_id, SharedImageOrigin origin,
    std::string* error) {
#if defined(__APPLE__)
  if (!handle_id) {
    if (error) *error = "zero IOSurfaceID";
    return nullptr;
  }
  IOSurfaceRef iosurf = IOSurfaceLookup((IOSurfaceID)handle_id);
  if (!iosurf) {
    if (error) *error = "IOSurfaceLookup failed";
    return nullptr;
  }
  const uint32_t w = (uint32_t)IOSurfaceGetWidth(iosurf);
  const uint32_t h = (uint32_t)IOSurfaceGetHeight(iosurf);
  const OSType pix = IOSurfaceGetPixelFormat(iosurf);
  const SharedImageFormat fmt = (pix == kCVPixelFormatType_64RGBAHalf)
                                    ? SharedImageFormat::RGBA16F
                                    : SharedImageFormat::BGRA8;
  auto impl = Impl::wrap_iosurface(dawn, iosurf, w, h, fmt, origin, error);
  if (!impl) return nullptr;
  impl->cleared = true;
  return std::unique_ptr<SharedImage>(new SharedImage(std::move(impl)));
#else
  (void)dawn;
  (void)handle_id;
  (void)origin;
  if (error) *error = "external SharedImage import not implemented on platform";
  return nullptr;
#endif
}

std::unique_ptr<SharedImage> SharedImage::import_external(
    const DawnHost& dawn, const std::string& handle_name,
    SharedImageOrigin origin, std::string* error, bool use_keyed_mutex) {
#if defined(_WIN32)
  if (handle_name.empty()) {
    if (error) *error = "empty DXGI shared-handle name";
    return nullptr;
  }
  Microsoft::WRL::ComPtr<ID3D12Device> d3d =
      dawn::native::d3d12::GetD3D12Device(dawn.device());
  if (!d3d) {
    if (error) *error = "Dawn device is not a D3D12 device";
    return nullptr;
  }
  const std::wstring wname = utf8_to_wide(handle_name);
  HANDLE handle = nullptr;
  if (FAILED(d3d->OpenSharedHandleByName(wname.c_str(), GENERIC_ALL, &handle))) {
    if (error) *error = "D3D12 OpenSharedHandleByName failed";
    return nullptr;
  }
  auto impl = Impl::wrap_dxgi(dawn, nullptr, handle, handle_name, nullptr,
                              nullptr, "", 0, 0, SharedImageFormat::BGRA8,
                              origin, use_keyed_mutex, error);
  if (!impl) return nullptr;
  impl->cleared = true;
  return std::unique_ptr<SharedImage>(new SharedImage(std::move(impl)));
#else
  (void)dawn;
  (void)handle_name;
  (void)origin;
  (void)use_keyed_mutex;
  if (error) *error = "named external SharedImage import is Windows-only";
  return nullptr;
#endif
}

std::unique_ptr<SharedImage> SharedImage::wrap_shared_memory(
    const DawnHost& dawn, WGPUSharedTextureMemory shared_mem, uint32_t width,
    uint32_t height, SharedImageFormat format, void* native_surface,
    SharedImageOrigin origin, std::string* error) {
  if (!dawn.device() || !shared_mem || !width || !height) {
    if (shared_mem) wgpuSharedTextureMemoryRelease(shared_mem);
    if (error) *error = "invalid arguments to SharedImage::wrap_shared_memory";
    return nullptr;
  }
  auto s = std::make_unique<Impl>();
  s->dawn_host = &dawn;
  s->dawn_device = dawn.device();
  s->width = width;
  s->height = height;
  s->format = format;
  s->origin = origin;
  s->dawn_mem = shared_mem;
  s->cleared = true;
#if defined(__APPLE__)
  if (native_surface) {
    s->iosurface = static_cast<IOSurfaceRef>(native_surface);
    CFRetain(s->iosurface);
    s->iosurface_id = (uint64_t)IOSurfaceGetID(s->iosurface);
  }
#else
  (void)native_surface;
#endif

  WGPUTextureDescriptor td{};
  td.label = {"motolii_shared_image_wrapped", WGPU_STRLEN};
  td.usage = WGPUTextureUsage_TextureBinding |
             WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc |
             WGPUTextureUsage_CopyDst;
  td.dimension = WGPUTextureDimension_2D;
  td.size = {width, height, 1};
  td.format = to_wgpu_format(format);
  td.mipLevelCount = 1;
  td.sampleCount = 1;
  s->dawn_tex = wgpuSharedTextureMemoryCreateTexture(s->dawn_mem, &td);
  if (!s->dawn_tex) {
    if (error) *error = "wgpuSharedTextureMemoryCreateTexture failed";
    return nullptr;
  }
  return std::unique_ptr<SharedImage>(new SharedImage(std::move(s)));
}

WGPUTexture SharedImage::begin_dawn() {
  return begin_dawn(impl_ ? impl_->cleared : false);
}

WGPUTexture SharedImage::begin_dawn(bool initialized) {
  if (!impl_ || !impl_->dawn_tex) return nullptr;
  if (!impl_->dawn_mem) return impl_->dawn_tex;
  if (impl_->dawn_in_access) return impl_->dawn_tex;

  WGPUSharedTextureMemoryBeginAccessDescriptor desc =
      WGPU_SHARED_TEXTURE_MEMORY_BEGIN_ACCESS_DESCRIPTOR_INIT;
  desc.concurrentRead = false;
  desc.initialized = initialized;

  std::vector<WGPUSharedFence> imported_fences;
  std::vector<uint64_t> values;
#if defined(__APPLE__)
  if (!impl_->pending_for_dawn.empty()) {
    imported_fences.reserve(impl_->pending_for_dawn.size());
    values.reserve(impl_->pending_for_dawn.size());
    for (const auto& fp : impl_->pending_for_dawn) {
      if (!fp.mtl_event) continue;
      WGPUSharedFenceMTLSharedEventDescriptor mtl_desc =
          WGPU_SHARED_FENCE_MTL_SHARED_EVENT_DESCRIPTOR_INIT;
      mtl_desc.sharedEvent = fp.mtl_event;
      WGPUSharedFenceDescriptor fdesc{};
      fdesc.nextInChain = &mtl_desc.chain;
      WGPUSharedFence f =
          wgpuDeviceImportSharedFence(impl_->dawn_device, &fdesc);
      if (f) {
        imported_fences.push_back(f);
        values.push_back(fp.value);
      }
    }
  }
#elif defined(_WIN32)
  if (!impl_->pending_for_dawn.empty()) {
    imported_fences.reserve(impl_->pending_for_dawn.size());
    values.reserve(impl_->pending_for_dawn.size());
    for (const auto& fp : impl_->pending_for_dawn) {
      if (!fp.handle) continue;
      WGPUSharedFenceDXGISharedHandleDescriptor dxgi_fdesc =
          WGPU_SHARED_FENCE_DXGI_SHARED_HANDLE_DESCRIPTOR_INIT;
      dxgi_fdesc.handle = fp.handle;
      WGPUSharedFenceDescriptor fdesc{};
      fdesc.nextInChain = &dxgi_fdesc.chain;
      WGPUSharedFence f =
          wgpuDeviceImportSharedFence(impl_->dawn_device, &fdesc);
      if (f) {
        imported_fences.push_back(f);
        values.push_back(fp.value);
      }
    }
  }
#endif
  if (!imported_fences.empty()) {
    desc.fenceCount = imported_fences.size();
    desc.fences = imported_fences.data();
    desc.signaledValueCount = values.size();
    desc.signaledValues = values.data();
    impl_->last_used_shared_fence = true;
  }

  const WGPUStatus st =
      wgpuSharedTextureMemoryBeginAccess(impl_->dawn_mem, impl_->dawn_tex,
                                         &desc);
  for (WGPUSharedFence f : imported_fences) wgpuSharedFenceRelease(f);
  if (st != WGPUStatus_Success) return nullptr;
#if defined(__APPLE__)
  clear_fences(impl_->pending_for_dawn);
#elif defined(_WIN32)
  clear_dxgi_fences(impl_->pending_for_dawn);
#endif
  impl_->dawn_in_access = true;
  if (initialized) impl_->cleared = true;
  return impl_->dawn_tex;
}

void SharedImage::end_dawn() {
  if (!impl_ || !impl_->dawn_in_access || !impl_->dawn_mem || !impl_->dawn_tex)
    return;
  WGPUSharedTextureMemoryEndAccessState ended =
      WGPU_SHARED_TEXTURE_MEMORY_END_ACCESS_STATE_INIT;
  if (wgpuSharedTextureMemoryEndAccess(impl_->dawn_mem, impl_->dawn_tex,
                                       &ended) == WGPUStatus_Success) {
#if defined(__APPLE__)
    // Clear stale exported fences so repeated end_dawn() calls do not leak MTLSharedEvent retains.
    clear_fences(impl_->pending_for_angle);
    for (size_t i = 0; i < ended.fenceCount && i < ended.signaledValueCount;
         ++i) {
      if (!ended.fences[i]) continue;
      WGPUSharedFenceMTLSharedEventExportInfo mtl_info =
          WGPU_SHARED_FENCE_MTL_SHARED_EVENT_EXPORT_INFO_INIT;
      WGPUSharedFenceExportInfo exp{};
      exp.nextInChain = &mtl_info.chain;
      wgpuSharedFenceExportInfo(ended.fences[i], &exp);
      if (exp.type == WGPUSharedFenceType_MTLSharedEvent &&
          mtl_info.sharedEvent) {
        CFRetain(mtl_info.sharedEvent);
        impl_->pending_for_angle.push_back(
            {mtl_info.sharedEvent, ended.signaledValues[i]});
      }
    }
#elif defined(_WIN32)
    // Clear stale exported fences so repeated end_dawn() calls do not leak handles.
    clear_dxgi_fences(impl_->pending_for_external);
    for (size_t i = 0; i < ended.fenceCount && i < ended.signaledValueCount;
         ++i) {
      if (!ended.fences[i]) continue;
      WGPUSharedFenceDXGISharedHandleExportInfo dxgi_info =
          WGPU_SHARED_FENCE_DXGI_SHARED_HANDLE_EXPORT_INFO_INIT;
      WGPUSharedFenceExportInfo exp{};
      exp.nextInChain = &dxgi_info.chain;
      wgpuSharedFenceExportInfo(ended.fences[i], &exp);
      if (exp.type == WGPUSharedFenceType_DXGISharedHandle &&
          dxgi_info.handle) {
        HANDLE dup = nullptr;
        if (DuplicateHandle(GetCurrentProcess(),
                            static_cast<HANDLE>(dxgi_info.handle),
                            GetCurrentProcess(), &dup, 0, FALSE,
                            DUPLICATE_SAME_ACCESS) &&
            dup) {
          impl_->pending_for_external.push_back({dup, ended.signaledValues[i]});
          impl_->dxgi_fence_value = ended.signaledValues[i];
          impl_->last_used_shared_fence = true;
        }
      }
    }
#endif
    wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
    impl_->dawn_in_access = false;
  }
}

bool SharedImage::begin_angle(AngleHost& angle, uint32_t* gl_tex_out,
                              uint32_t* gl_fbo_out, uint32_t* gl_target_out) {
#if defined(__APPLE__)
  if (!impl_ || !impl_->iosurface) return false;
  if (impl_->dawn_in_access) end_dawn();

  if (!impl_->angle_attached) {
    const bool f16 = (impl_->format == SharedImageFormat::RGBA16F);
    if (!angle.attach_iosurface(impl_->iosurface, impl_->width, impl_->height,
                                f16, &impl_->angle_tex, &impl_->angle_fbo,
                                &impl_->angle_target, &impl_->angle_detach)) {
      return false;
    }
    impl_->angle_attached = true;
  }

  // GPU-to-GPU wait on any pending Dawn MTLSharedEvent fences (zero CPU stall).
  if (!impl_->pending_for_angle.empty()) {
    bool any_fenced = false;
    for (const auto& fp : impl_->pending_for_angle) {
      if (angle.wait_mtl_shared_event(fp.mtl_event, fp.value))
        any_fenced = true;
    }
    impl_->last_used_shared_fence = any_fenced;
    clear_fences(impl_->pending_for_angle);
  }

  if (gl_tex_out) *gl_tex_out = impl_->angle_tex;
  if (gl_fbo_out) *gl_fbo_out = impl_->angle_fbo;
  if (gl_target_out) *gl_target_out = impl_->angle_target;
  return true;
#else
  (void)angle;
  (void)gl_tex_out;
  (void)gl_fbo_out;
  (void)gl_target_out;
  return false;
#endif
}

void SharedImage::end_angle(AngleHost& angle, bool wrote) {
#if defined(__APPLE__)
  if (!impl_) return;
  if (wrote) {
    impl_->cleared = true;
    void* ev = nullptr;
    uint64_t val = 0;
    if (angle.signal_mtl_shared_event(&ev, &val) && ev) {
      impl_->pending_for_dawn.push_back({ev, val});
      impl_->last_used_shared_fence = true;
    } else {
      impl_->last_used_shared_fence = false;
    }
  }
  // Restore Dawn ownership so Filament/Skia passes always see active access
  // (pending MTLSharedEvent fence waits GPU-side with zero CPU stall).
  if (!impl_->dawn_in_access && impl_->dawn_mem && impl_->dawn_tex) {
    begin_dawn(impl_->cleared);
  }
#else
  (void)angle;
  (void)wrote;
#endif
}

}  // namespace motolii
