// Implements SharedImage: OS-backed zero-copy GPU texture shared across Dawn,
// ANGLE, dawn.node, ThorVG/Skia, and Filament with MTLSharedEvent GPU fences.
#include "gpu/shared_image.h"

#include "gpu/angle_host.h"

#include <functional>
#include <utility>
#include <vector>

#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#include <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurface.h>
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

}  // namespace

struct SharedImage::Impl {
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
      if (error) *error = "invalid arguments to SharedImage";
      return nullptr;
    }
    auto s = std::make_unique<Impl>();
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
    if (dawn_tex) wgpuTextureRelease(dawn_tex);
    if (dawn_mem) wgpuSharedTextureMemoryRelease(dawn_mem);
#if defined(__APPLE__)
    clear_fences(pending_for_dawn);
    clear_fences(pending_for_angle);
    if (iosurface) CFRelease(iosurface);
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
WGPUTexture SharedImage::dawn_texture() const {
  return impl_ ? impl_->dawn_tex : nullptr;
}

bool SharedImage::supports_external_sharing() {
#if defined(__APPLE__)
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

void* SharedImage::native_surface() const {
#if defined(__APPLE__)
  return impl_ ? static_cast<void*>(impl_->iosurface) : nullptr;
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
  if (!impl) {
    CFRelease(iosurf);
    return nullptr;
  }
  return std::unique_ptr<SharedImage>(new SharedImage(std::move(impl)));
#else
  if (!dawn.device() || !width || !height) {
    if (error) *error = "invalid arguments to SharedImage::create";
    return nullptr;
  }
  auto s = std::make_unique<Impl>();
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
  if (!impl) {
    CFRelease(iosurf);
    return nullptr;
  }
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
    clear_fences(impl_->pending_for_dawn);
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
#endif
    wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
  }
  impl_->dawn_in_access = false;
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
  if (!impl_ || !wrote) return;
  impl_->cleared = true;
  void* ev = nullptr;
  uint64_t val = 0;
  if (angle.signal_mtl_shared_event(&ev, &val) && ev) {
    impl_->pending_for_dawn.push_back({ev, val});
    impl_->last_used_shared_fence = true;
  } else {
    impl_->last_used_shared_fence = false;
  }
#else
  (void)angle;
  (void)wrote;
#endif
}

SharedImage* SharedImagePool::acquire(const DawnHost& dawn, uint32_t width,
                                      uint32_t height, SharedImageFormat format,
                                      uint64_t frame_id) {
  if (!width || !height) return nullptr;
  for (Entry& e : entries_) {
    if (!e.in_use && e.image && e.image->width() == width &&
        e.image->height() == height && e.image->format() == format) {
      e.in_use = true;
      e.last_used_frame = frame_id;
      return e.image.get();
    }
  }
  auto img = SharedImage::create(dawn, width, height, format);
  if (!img) return nullptr;
  entries_.push_back({std::move(img), true, frame_id});
  return entries_.back().image.get();
}

void SharedImagePool::release(SharedImage* img, uint64_t frame_id) {
  if (!img) return;
  for (Entry& e : entries_) {
    if (e.image.get() == img) {
      e.in_use = false;
      e.last_used_frame = frame_id;
      return;
    }
  }
}

void SharedImagePool::evict_unused(uint64_t current_frame,
                                   uint64_t max_idle_frames) {
  if (current_frame <= max_idle_frames) return;
  const uint64_t cutoff = current_frame - max_idle_frames;
  for (auto it = entries_.begin(); it != entries_.end();) {
    if (!it->in_use && it->last_used_frame < cutoff)
      it = entries_.erase(it);
    else
      ++it;
  }
}

void SharedImagePool::clear() { entries_.clear(); }

}  // namespace motolii
