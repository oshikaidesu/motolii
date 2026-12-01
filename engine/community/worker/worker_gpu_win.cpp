// Windows zero-copy GPU texture sharing for external workers via D3D12 named
// NT DXGI shared handles + Dawn SharedTextureMemoryDXGISharedHandleDescriptor.
#include "community/worker/worker_gpu.h"

#include <d3d12.h>
#include <dawn/native/D3D12Backend.h>
#include <webgpu/webgpu.h>
#include <windows.h>
#include <wrl/client.h>

#include <atomic>
#include <string>

#include "gpu/gpu_interop.h"
#include "gpu/screen_interop.h"

namespace motolii {

using filament::Engine;
using filament::RenderTarget;
using filament::Texture;

namespace {

std::wstring utf8_to_wide(const std::string& s) {
  if (s.empty()) return {};
  const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(),
                                    nullptr, 0);
  if (n <= 0) return {};
  std::wstring out((size_t)n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), out.data(), n);
  return out;
}

void release_all(Engine* engine, WorkerGpuSurface& s) {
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
  if (s.os_handle) {
    CloseHandle((HANDLE)s.os_handle);
    s.os_handle = nullptr;
  }
  if (s.os_surface) {
    static_cast<ID3D12Resource*>(s.os_surface)->Release();
    s.os_surface = nullptr;
  }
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

bool wrap_dxgi_handle(Engine* engine, WorkerGpuSurface& s, ID3D12Resource* res,
                      HANDLE handle, const std::string& handle_name, uint32_t w,
                      uint32_t h, bool as_render_target, bool is_external) {
  if (!engine || !handle) return false;
  if (!interop::device(engine)) return false;

  WGPUSharedTextureMemory out_mem = nullptr;
  WGPUTexture out_tex = nullptr;
  WGPUTextureFormat resolved_fmt = WGPUTextureFormat_BGRA8Unorm;
  uint32_t rw = w, rh = h;

  interop::on_driver(engine, [engine, handle, as_render_target, is_external,
                              &out_mem, &out_tex, &resolved_fmt, &rw, &rh] {
    WGPUDevice dev = (WGPUDevice)interop::device(engine);
    if (!dev) return;
    WGPUSharedTextureMemoryDXGISharedHandleDescriptor from{};
    from.chain.sType = WGPUSType_SharedTextureMemoryDXGISharedHandleDescriptor;
    from.handle = handle;
    from.useKeyedMutex = false;
    WGPUSharedTextureMemoryDescriptor desc{};
    desc.nextInChain = &from.chain;
    out_mem = wgpuDeviceImportSharedTextureMemory(dev, &desc);
    if (!out_mem) return;

    WGPUSharedTextureMemoryProperties props{};
    if (wgpuSharedTextureMemoryGetProperties(out_mem, &props) ==
        WGPUStatus_Success) {
      if (props.format != WGPUTextureFormat_Undefined)
        resolved_fmt = props.format;
      if (props.size.width > 0 && props.size.height > 0) {
        rw = props.size.width;
        rh = props.size.height;
      }
    }
    if (!rw || !rh) {
      wgpuSharedTextureMemoryRelease(out_mem);
      out_mem = nullptr;
      return;
    }

    WGPUTextureDescriptor td{};
    td.size = {rw, rh, 1};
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
    WGPUSharedTextureMemoryBeginAccessDescriptor lend{};
    lend.initialized = !as_render_target || is_external;
    wgpuSharedTextureMemoryBeginAccess(out_mem, out_tex, &lend);
  });
  engine->flushAndWait();

  if (!out_mem || !out_tex || !rw || !rh) return false;

  const Texture::InternalFormat f_fmt =
      resolved_fmt == WGPUTextureFormat_RGBA16Float
          ? Texture::InternalFormat::RGBA16F
          : Texture::InternalFormat::RGBA8;
  Texture::Usage f_usage = Texture::Usage::SAMPLEABLE;
  if (as_render_target)
    f_usage = Texture::Usage(f_usage | Texture::Usage::COLOR_ATTACHMENT);

  Texture* tex = Texture::Builder()
                     .width(rw)
                     .height(rh)
                     .levels(1)
                     .sampler(Texture::Sampler::SAMPLER_2D)
                     .format(f_fmt)
                     .usage(f_usage)
                     .import((intptr_t)out_tex)
                     .build(*engine);
  if (!tex) {
    s.wgpu_memory = out_mem;
    s.wgpu_texture = out_tex;
    s.os_surface = res;
    s.os_handle = handle;
    release_all(engine, s);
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
      s.os_surface = res;
      s.os_handle = handle;
      release_all(engine, s);
      return false;
    }
  }

  s.width = rw;
  s.height = rh;
  s.bytes_per_row = rw * 4u;
  s.as_render_target = as_render_target;
  s.is_external = is_external;
  s.kind = "dxgi";
  s.handle_id = 0;
  s.handle_name = handle_name;
  if (resolved_fmt == WGPUTextureFormat_RGBA8Unorm)
    s.format = "rgba8";
  else if (resolved_fmt == WGPUTextureFormat_RGBA16Float)
    s.format = "rgba16f";
  else
    s.format = "bgra8";
  s.os_surface = res;
  s.os_handle = handle;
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
  release_all(engine, s);

  static std::atomic<uint64_t> seq{0};
  const std::string name = "Local\\motolii_wg_" +
                           std::to_string((unsigned long)GetCurrentProcessId()) +
                           "_" + std::to_string(++seq);
  const std::wstring wname = utf8_to_wide(name);

  ID3D12Resource* made = nullptr;
  HANDLE handle = nullptr;
  interop::on_driver(engine, [engine, w, h, &wname, &made, &handle] {
    WGPUDevice dev = (WGPUDevice)interop::device(engine);
    if (!dev) return;
    Microsoft::WRL::ComPtr<ID3D12Device> d3d =
        dawn::native::d3d12::GetD3D12Device(dev);
    if (!d3d) return;
    D3D12_HEAP_PROPERTIES heap{};
    heap.Type = D3D12_HEAP_TYPE_DEFAULT;
    D3D12_RESOURCE_DESC like{};
    like.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    like.Width = w;
    like.Height = h;
    like.DepthOrArraySize = 1;
    like.MipLevels = 1;
    like.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    like.SampleDesc.Count = 1;
    like.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET |
                 D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS;
    if (FAILED(d3d->CreateCommittedResource(&heap, D3D12_HEAP_FLAG_SHARED,
                                            &like, D3D12_RESOURCE_STATE_COMMON,
                                            nullptr, IID_PPV_ARGS(&made)))) {
      made = nullptr;
      return;
    }
    if (FAILED(d3d->CreateSharedHandle(made, nullptr, GENERIC_ALL,
                                       wname.c_str(), &handle))) {
      made->Release();
      made = nullptr;
      handle = nullptr;
    }
  });
  engine->flushAndWait();

  if (!made || !handle) return false;
  if (!wrap_dxgi_handle(engine, s, made, handle, name, w, h, as_render_target,
                        false)) {
    if (s.os_handle != handle) CloseHandle(handle);
    if (s.os_surface != made) made->Release();
    return false;
  }
  return true;
}

bool worker_gpu_import(Engine* engine, WorkerGpuSurface& s,
                       const std::string& kind, uint64_t,
                       const std::string& name) {
  if (!engine || kind != "dxgi" || name.empty()) return false;
  if (s.valid() && s.is_external && s.kind == "dxgi" &&
      s.handle_name == name) {
    return true;
  }
  release_all(engine, s);

  const std::wstring wname = utf8_to_wide(name);
  HANDLE handle = nullptr;
  interop::on_driver(engine, [engine, &wname, &handle] {
    WGPUDevice dev = (WGPUDevice)interop::device(engine);
    if (!dev) return;
    Microsoft::WRL::ComPtr<ID3D12Device> d3d =
        dawn::native::d3d12::GetD3D12Device(dev);
    if (!d3d) return;
    if (FAILED(d3d->OpenSharedHandleByName(wname.c_str(), GENERIC_ALL,
                                           &handle))) {
      handle = nullptr;
    }
  });
  engine->flushAndWait();

  if (!handle) return false;
  if (!wrap_dxgi_handle(engine, s, nullptr, handle, name, 0, 0, false, true)) {
    if (s.os_handle != handle) CloseHandle(handle);
    return false;
  }
  return true;
}

void worker_gpu_destroy(Engine* engine, WorkerGpuSurface& s) {
  release_all(engine, s);
}

}  // namespace motolii
