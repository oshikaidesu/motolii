// macOS zero-copy GPU texture sharing for external workers via global IOSurface
// + Dawn WGPUSharedTextureMemoryIOSurfaceDescriptor + Filament Texture::import.
#include "community/worker/worker_gpu.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreVideo/CoreVideo.h>
#include <Foundation/Foundation.h>
#include <IOSurface/IOSurface.h>
#include <webgpu/webgpu.h>

#include "gpu/gpu_interop.h"
#include "gpu/screen_interop.h"

namespace motolii {

using filament::Engine;
using filament::RenderTarget;
using filament::Texture;

namespace {

void release_wgpu_and_filament(Engine* engine, WorkerGpuSurface& s) {
  if (engine && (s.render_target || s.texture)) {
    engine->flushAndWait();
    interop::invalidate_textures(engine);
    if (s.render_target) {
      engine->destroy(s.render_target);
      s.render_target = nullptr;
    }
    if (s.texture) {
      engine->destroy(s.texture);
      s.texture = nullptr;
    }
    engine->flushAndWait();
  }
  if (engine && (s.wgpu_memory || s.wgpu_texture)) {
    WGPUSharedTextureMemory mem = (WGPUSharedTextureMemory)s.wgpu_memory;
    WGPUTexture tex = (WGPUTexture)s.wgpu_texture;
    s.wgpu_memory = nullptr;
    s.wgpu_texture = nullptr;
    interop::on_driver(engine, [mem, tex] {
      if (mem && tex) {
        WGPUSharedTextureMemoryEndAccessState ended{};
        wgpuSharedTextureMemoryEndAccess(mem, tex, &ended);
        wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
      }
      if (tex) wgpuTextureRelease(tex);
      if (mem) wgpuSharedTextureMemoryRelease(mem);
    });
    engine->flushAndWait();
  }
  if (s.os_surface) {
    CFRelease((IOSurfaceRef)s.os_surface);
    s.os_surface = nullptr;
  }
  s.os_handle = nullptr;
  s.width = 0;
  s.height = 0;
  s.bytes_per_row = 0;
  s.as_render_target = false;
  s.is_external = false;
  s.kind.clear();
  s.handle_id = 0;
  s.handle_name.clear();
  s.format = "bgra8";
}

bool wrap_iosurface(Engine* engine, WorkerGpuSurface& s, IOSurfaceRef iosurf,
                    uint32_t w, uint32_t h, bool as_render_target,
                    bool is_external) {
  if (!engine || !iosurf || !w || !h) return false;
  if (!interop::device(engine)) return false;

  WGPUSharedTextureMemory out_mem = nullptr;
  WGPUTexture out_tex = nullptr;
  WGPUTextureFormat resolved_fmt = WGPUTextureFormat_BGRA8Unorm;

  interop::on_driver(engine, [engine, iosurf, w, h, as_render_target,
                              is_external, &out_mem, &out_tex, &resolved_fmt] {
    WGPUDevice dev = (WGPUDevice)interop::device(engine);
    if (!dev) return;
    WGPUSharedTextureMemoryIOSurfaceDescriptor from{};
    from.chain.sType = WGPUSType_SharedTextureMemoryIOSurfaceDescriptor;
    from.ioSurface = iosurf;
    WGPUSharedTextureMemoryDescriptor desc{};
    desc.nextInChain = &from.chain;
    out_mem = wgpuDeviceImportSharedTextureMemory(dev, &desc);
    if (!out_mem) return;

    WGPUSharedTextureMemoryProperties props{};
    if (wgpuSharedTextureMemoryGetProperties(out_mem, &props) ==
            WGPUStatus_Success &&
        props.format != WGPUTextureFormat_Undefined) {
      resolved_fmt = props.format;
    }

    WGPUTextureDescriptor td{};
    td.size = {w, h, 1};
    td.format = resolved_fmt;
    td.usage = WGPUTextureUsage_TextureBinding |
               (as_render_target ? WGPUTextureUsage_RenderAttachment : 0);
    td.dimension = WGPUTextureDimension_2D;
    td.mipLevelCount = 1;
    td.sampleCount = 1;
    out_tex = wgpuSharedTextureMemoryCreateTexture(out_mem, &td);
    if (!out_tex) {
      wgpuSharedTextureMemoryRelease(out_mem);
      out_mem = nullptr;
      return;
    }
    // Keep access open across frames (matches stage/live.cpp and video_frame.cpp).
    // `initialized = true` for worker-written surfaces so Dawn never clears them.
    WGPUSharedTextureMemoryBeginAccessDescriptor lend{};
    lend.initialized = !as_render_target || is_external;
    wgpuSharedTextureMemoryBeginAccess(out_mem, out_tex, &lend);
  });
  engine->flushAndWait();

  if (!out_mem || !out_tex) return false;

  const Texture::InternalFormat f_fmt =
      resolved_fmt == WGPUTextureFormat_RGBA16Float
          ? Texture::InternalFormat::RGBA16F
          : Texture::InternalFormat::RGBA8;
  Texture::Usage f_usage = Texture::Usage::SAMPLEABLE;
  if (as_render_target)
    f_usage = Texture::Usage(f_usage | Texture::Usage::COLOR_ATTACHMENT);

  Texture* tex = Texture::Builder()
                     .width(w)
                     .height(h)
                     .levels(1)
                     .sampler(Texture::Sampler::SAMPLER_2D)
                     .format(f_fmt)
                     .usage(f_usage)
                     .import((intptr_t)out_tex)
                     .build(*engine);
  if (!tex) {
    s.wgpu_memory = out_mem;
    s.wgpu_texture = out_tex;
    s.os_surface = iosurf;
    release_wgpu_and_filament(engine, s);
    return false;
  }

  RenderTarget* rt = nullptr;
  if (as_render_target) {
    rt = RenderTarget::Builder()
             .texture(RenderTarget::AttachmentPoint::COLOR, tex)
             .build(*engine);
    if (!rt) {
      s.texture = tex;
      s.wgpu_memory = out_mem;
      s.wgpu_texture = out_tex;
      s.os_surface = iosurf;
      release_wgpu_and_filament(engine, s);
      return false;
    }
  }

  s.width = w;
  s.height = h;
  s.bytes_per_row = (uint32_t)IOSurfaceGetBytesPerRow(iosurf);
  s.as_render_target = as_render_target;
  s.is_external = is_external;
  s.kind = "iosurface";
  s.handle_id = (uint64_t)IOSurfaceGetID(iosurf);
  s.handle_name.clear();
  if (resolved_fmt == WGPUTextureFormat_RGBA8Unorm)
    s.format = "rgba8";
  else if (resolved_fmt == WGPUTextureFormat_RGBA16Float)
    s.format = "rgba16f";
  else
    s.format = "bgra8";
  s.os_surface = iosurf;
  s.wgpu_memory = out_mem;
  s.wgpu_texture = out_tex;
  s.texture = tex;
  s.render_target = rt;
  return true;
}

}  // namespace

bool worker_gpu_supported() { return true; }

bool worker_gpu_allocate(Engine* engine, WorkerGpuSurface& s, uint32_t w,
                         uint32_t h, bool as_render_target) {
  if (!engine || !w || !h) return false;
  if (s.valid() && !s.is_external && s.width == w && s.height == h &&
      s.as_render_target == as_render_target) {
    return true;
  }
  release_wgpu_and_filament(engine, s);

  @autoreleasepool {
    const size_t bpr = ((size_t)w * 4u + 63u) & ~63u;
    const size_t alloc_size = bpr * (size_t)h;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSDictionary* props = @{
      (id)kIOSurfaceWidth : @(w),
      (id)kIOSurfaceHeight : @(h),
      (id)kIOSurfaceBytesPerElement : @4,
      (id)kIOSurfaceBytesPerRow : @(bpr),
      (id)kIOSurfaceAllocSize : @(alloc_size),
      (id)kIOSurfacePixelFormat : @(kCVPixelFormatType_32BGRA),
      (id)kIOSurfaceIsGlobal : @YES,
    };
#pragma clang diagnostic pop
    IOSurfaceRef iosurf = IOSurfaceCreate((__bridge CFDictionaryRef)props);
    if (!iosurf) return false;
    if (!wrap_iosurface(engine, s, iosurf, w, h, as_render_target, false)) {
      if (s.os_surface != iosurf) CFRelease(iosurf);
      return false;
    }
    return true;
  }
}

bool worker_gpu_import(Engine* engine, WorkerGpuSurface& s,
                       const std::string& kind, uint64_t id,
                       const std::string&) {
  if (!engine || kind != "iosurface" || id == 0) return false;
  if (s.valid() && s.is_external && s.kind == "iosurface" &&
      s.handle_id == id) {
    return true;
  }
  release_wgpu_and_filament(engine, s);

  IOSurfaceRef iosurf = IOSurfaceLookup((IOSurfaceID)id);
  if (!iosurf) return false;
  const uint32_t w = (uint32_t)IOSurfaceGetWidth(iosurf);
  const uint32_t h = (uint32_t)IOSurfaceGetHeight(iosurf);
  if (!w || !h || !wrap_iosurface(engine, s, iosurf, w, h, false, true)) {
    if (s.os_surface != iosurf) CFRelease(iosurf);
    return false;
  }
  return true;
}

void worker_gpu_destroy(Engine* engine, WorkerGpuSurface& s) {
  release_wgpu_and_filament(engine, s);
}

}  // namespace motolii
