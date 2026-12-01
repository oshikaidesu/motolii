// Zero-copy WebGPU compute-to-texture pass running directly on Filament's Dawn
// device via `gpu_interop.h` and `Texture::Builder::import`. Supports both
// compute generators and compute image filters (`texture_2d<f32>` + optional
// `sampler`) with binding numbers reflected directly via Dawn Tint.
#include "stage/effects/screen_compute.h"

#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstring>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "gpu/gpu_interop.h"
#include "gpu/screen_interop.h"
#include "stage/effects/screen_pool.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;

struct ComputeProgram {
  filament::Engine* engine = nullptr;
  WGPUShaderModule module = nullptr;
  WGPUBindGroupLayout bgl = nullptr;
  WGPUPipelineLayout pl = nullptr;
  WGPUComputePipeline mainPipe = nullptr;
  WGPUComputePipeline stepPipe = nullptr;
  int outBinding = 0;
  int uniformBinding = -1;
  int stateBinding = -1;
  int inTexBinding = -1;
  int inSamplerBinding = -1;
  int samplerMode = 0;
  int outAccess = 0;
  int outFormat = 0;
  bool stateReadOnly = false;
  uint32_t wgX = 8, wgY = 8;
  uint32_t stepWgX = 64;
  uint32_t stateCount = 0;
  uint32_t stateStride = 16;

  ~ComputeProgram() {
    if (!engine) return;
    WGPUComputePipeline mp = mainPipe, sp = stepPipe;
    WGPUPipelineLayout p = pl;
    WGPUBindGroupLayout b = bgl;
    WGPUShaderModule m = module;
    if (!mp && !sp && !p && !b && !m) return;
    interop::on_driver(engine, [mp, sp, p, b, m] {
      if (mp) wgpuComputePipelineRelease(mp);
      if (sp) wgpuComputePipelineRelease(sp);
      if (p) wgpuPipelineLayoutRelease(p);
      if (b) wgpuBindGroupLayoutRelease(b);
      if (m) wgpuShaderModuleRelease(m);
    });
  }
};

struct ComputeInstance {
  std::shared_ptr<ComputeProgram> prog;
  uint32_t w = 0, h = 0;
  uint32_t uniformBytes = 0;
  uint32_t stateBytes = 0;
  WGPUTexture outWgpu = nullptr;
  WGPUTextureView outView = nullptr;
  Texture* outTex = nullptr;
  WGPUTexture inWgpu = nullptr;
  WGPUTextureView inView = nullptr;
  WGPUSampler inSampler = nullptr;
  Texture* inTex = nullptr;
  RenderTarget* inRt = nullptr;
  WGPUBuffer uniformBuf = nullptr;
  WGPUBuffer stateBuf = nullptr;
  WGPUBindGroup bindGroup = nullptr;
};

bool screen_compute_is_code(const std::string& wgsl) {
  return wgsl.find("@compute") != std::string::npos &&
         wgsl.find("texture_storage_2d") != std::string::npos;
}

static WGPUTextureFormat wgpu_storage_format(int fmt) {
  switch (fmt) {
    case 1:
      return WGPUTextureFormat_RGBA16Float;
    case 2:
      return WGPUTextureFormat_RGBA32Float;
    case 3:
      return WGPUTextureFormat_BGRA8Unorm;
    default:
      return WGPUTextureFormat_RGBA8Unorm;
  }
}

static Texture::InternalFormat filament_storage_format(int fmt) {
  switch (fmt) {
    case 1:
      return Texture::InternalFormat::RGBA16F;
    case 2:
      return Texture::InternalFormat::RGBA32F;
    default:
      return Texture::InternalFormat::RGBA8;
  }
}

std::shared_ptr<ComputeProgram> screen_compute_compile(Stage& s,
                                                       const ScreenFx& fx,
                                                       const std::string& wgsl,
                                                       std::string& why) {
  why.clear();
  WGPUDevice device = (WGPUDevice)interop::device(s.engine);
  WGPUInstance instance = (WGPUInstance)interop::instance(s.engine);
  if (!device || !instance) {
    why = "WebGPU device is unavailable for compute effects";
    return nullptr;
  }

  auto prog = std::make_shared<ComputeProgram>();
  prog->engine = s.engine;
  prog->outBinding = fx.computeOutBinding >= 0 ? fx.computeOutBinding : 0;
  prog->outAccess = fx.computeOutAccess;
  prog->outFormat = fx.computeOutFormat;
  prog->uniformBinding = fx.bytes > 0 ? fx.computeUniformBinding : -1;
  prog->stateBinding = fx.computeStateCount > 0 ? fx.computeStateBinding : -1;
  prog->stateReadOnly = fx.computeStateReadOnly;
  prog->inTexBinding = fx.computeInTexBinding;
  prog->inSamplerBinding = fx.computeInSamplerBinding;
  prog->samplerMode = fx.sampler;
  prog->wgX = std::max(1u, fx.computeWgX);
  prog->wgY = std::max(1u, fx.computeWgY);
  prog->stepWgX = std::max(1u, fx.stepWgX);
  prog->stateCount = fx.computeStateCount;
  prog->stateStride = std::max(4u, fx.computeStateStride);

  struct Validation {
    std::atomic<bool> done{false};
    bool ok = false;
    std::string msg;
  };
  auto val = std::make_shared<Validation>();
  auto* cb_holder = new std::shared_ptr<Validation>(val);

  const std::string src = wgsl;
  const std::string mainEntry =
      fx.computeMainEntry.empty() ? "main" : fx.computeMainEntry;
  const bool wantStep = fx.hasStepEntry;

  interop::on_driver(s.engine, [&] {
    wgpuDevicePushErrorScope(device, WGPUErrorFilter_Validation);

    WGPUShaderSourceWGSL wgslDesc{};
    wgslDesc.chain.sType = WGPUSType_ShaderSourceWGSL;
    wgslDesc.code = {src.c_str(), WGPU_STRLEN};
    WGPUShaderModuleDescriptor smDesc{};
    smDesc.nextInChain = &wgslDesc.chain;
    prog->module = wgpuDeviceCreateShaderModule(device, &smDesc);

    std::vector<WGPUBindGroupLayoutEntry> entries;
    {
      WGPUBindGroupLayoutEntry e{};
      e.binding = (uint32_t)prog->outBinding;
      e.visibility = WGPUShaderStage_Compute;
      e.storageTexture.access = prog->outAccess == 1
                                    ? WGPUStorageTextureAccess_ReadWrite
                                    : WGPUStorageTextureAccess_WriteOnly;
      e.storageTexture.format = wgpu_storage_format(prog->outFormat);
      e.storageTexture.viewDimension = WGPUTextureViewDimension_2D;
      entries.push_back(e);
    }
    if (prog->uniformBinding >= 0) {
      WGPUBindGroupLayoutEntry e{};
      e.binding = (uint32_t)prog->uniformBinding;
      e.visibility = WGPUShaderStage_Compute;
      e.buffer.type = WGPUBufferBindingType_Uniform;
      entries.push_back(e);
    }
    if (prog->stateBinding >= 0) {
      WGPUBindGroupLayoutEntry e{};
      e.binding = (uint32_t)prog->stateBinding;
      e.visibility = WGPUShaderStage_Compute;
      e.buffer.type = prog->stateReadOnly ? WGPUBufferBindingType_ReadOnlyStorage
                                          : WGPUBufferBindingType_Storage;
      entries.push_back(e);
    }
    if (prog->inTexBinding >= 0) {
      WGPUBindGroupLayoutEntry e{};
      e.binding = (uint32_t)prog->inTexBinding;
      e.visibility = WGPUShaderStage_Compute;
      e.texture.sampleType = WGPUTextureSampleType_Float;
      e.texture.viewDimension = WGPUTextureViewDimension_2D;
      entries.push_back(e);
    }
    if (prog->inSamplerBinding >= 0) {
      WGPUBindGroupLayoutEntry e{};
      e.binding = (uint32_t)prog->inSamplerBinding;
      e.visibility = WGPUShaderStage_Compute;
      e.sampler.type = WGPUSamplerBindingType_Filtering;
      entries.push_back(e);
    }

    WGPUBindGroupLayoutDescriptor bglDesc{};
    bglDesc.entryCount = entries.size();
    bglDesc.entries = entries.data();
    prog->bgl = wgpuDeviceCreateBindGroupLayout(device, &bglDesc);

    WGPUPipelineLayoutDescriptor plDesc{};
    plDesc.bindGroupLayoutCount = 1;
    plDesc.bindGroupLayouts = &prog->bgl;
    prog->pl = wgpuDeviceCreatePipelineLayout(device, &plDesc);

    if (prog->module && prog->pl) {
      WGPUComputePipelineDescriptor cpDesc{};
      cpDesc.layout = prog->pl;
      cpDesc.compute.module = prog->module;
      cpDesc.compute.entryPoint = {mainEntry.c_str(), WGPU_STRLEN};
      prog->mainPipe = wgpuDeviceCreateComputePipeline(device, &cpDesc);

      if (wantStep) {
        WGPUComputePipelineDescriptor spDesc{};
        spDesc.layout = prog->pl;
        spDesc.compute.module = prog->module;
        spDesc.compute.entryPoint = {"step", WGPU_STRLEN};
        prog->stepPipe = wgpuDeviceCreateComputePipeline(device, &spDesc);
      }
    }

    WGPUPopErrorScopeCallbackInfo cb{};
    cb.mode = WGPUCallbackMode_AllowProcessEvents;
    cb.callback = [](WGPUPopErrorScopeStatus, WGPUErrorType type,
                     WGPUStringView message, void* user, void*) {
      auto* holder = static_cast<std::shared_ptr<Validation>*>(user);
      auto& v = **holder;
      v.ok = type == WGPUErrorType_NoError;
      if (!v.ok && message.data) {
        v.msg.assign(message.data, message.length == WGPU_STRLEN
                                       ? std::strlen(message.data)
                                       : message.length);
      }
      v.done.store(true, std::memory_order_release);
      delete holder;
    };
    cb.userdata1 = cb_holder;
    wgpuDevicePopErrorScope(device, cb);
    for (int i = 0; i < 40000 && !val->done.load(std::memory_order_acquire);
         ++i) {
      wgpuInstanceProcessEvents(instance);
      if (!val->done.load(std::memory_order_acquire))
        std::this_thread::sleep_for(std::chrono::microseconds(50));
    }
  });
  s.engine->flushAndWait();

  if (!val->done.load(std::memory_order_acquire) || !val->ok ||
      !prog->mainPipe) {
    why = !val->done.load(std::memory_order_acquire)
              ? "compute shader validation timed out"
              : (val->msg.empty() ? "compute pipeline creation failed"
                                  : val->msg);
    return nullptr;
  }
  return prog;
}

void screen_compute_drop_instance(Stage& s,
                                  std::shared_ptr<ComputeInstance>& inst) {
  if (!inst) return;
  if (s.engine) {
    if (inst->outTex || inst->inTex) interop::invalidate_textures(s.engine);
    if (inst->inRt) s.engine->destroy(inst->inRt), inst->inRt = nullptr;
    if (inst->inTex) s.engine->destroy(inst->inTex), inst->inTex = nullptr;
    if (inst->outTex) s.engine->destroy(inst->outTex), inst->outTex = nullptr;
    WGPUBindGroup bg = inst->bindGroup;
    WGPUBuffer ub = inst->uniformBuf;
    WGPUBuffer sb = inst->stateBuf;
    WGPUTextureView tv = inst->outView;
    WGPUTexture tx = inst->outWgpu;
    WGPUSampler sp = inst->inSampler;
    WGPUTextureView iv = inst->inView;
    WGPUTexture itx = inst->inWgpu;
    inst->bindGroup = nullptr;
    inst->uniformBuf = nullptr;
    inst->stateBuf = nullptr;
    inst->outView = nullptr;
    inst->outWgpu = nullptr;
    inst->inSampler = nullptr;
    inst->inView = nullptr;
    inst->inWgpu = nullptr;
    if (bg || ub || sb || tv || tx || sp || iv || itx) {
      interop::on_driver(s.engine, [bg, ub, sb, tv, tx, sp, iv, itx] {
        if (bg) wgpuBindGroupRelease(bg);
        if (ub) wgpuBufferRelease(ub);
        if (sb) wgpuBufferRelease(sb);
        if (tv) wgpuTextureViewRelease(tv);
        if (tx) wgpuTextureRelease(tx);
        if (sp) wgpuSamplerRelease(sp);
        if (iv) wgpuTextureViewRelease(iv);
        if (itx) wgpuTextureRelease(itx);
      });
    }
  }
  inst.reset();
}

void screen_compute_draw(Stage& s, ScreenStack&, ScreenFx& fx, Texture* from,
                         RenderTarget* to, const ScreenNumbers& numbers,
                         uint32_t w, uint32_t h, bool over) {
  if (!fx.computeProg || !w || !h) return;
  WGPUDevice device = (WGPUDevice)interop::device(s.engine);
  if (!device) return;

  const uint32_t uBytes =
      (fx.computeProg->uniformBinding >= 0 && fx.bytes)
          ? ((fx.bytes + 15u) & ~15u)
          : 0u;
  const uint32_t sBytes =
      fx.computeProg->stateBinding >= 0
          ? fx.computeProg->stateCount * std::max(4u, fx.computeProg->stateStride)
          : 0u;

  const bool needRebuild =
      !fx.computeInst || fx.computeInst->prog != fx.computeProg ||
      fx.computeInst->w != w || fx.computeInst->h != h ||
      fx.computeInst->uniformBytes != uBytes ||
      fx.computeInst->stateBytes != sBytes;

  if (needRebuild) {
    screen_compute_drop_instance(s, fx.computeInst);
    auto inst = std::make_shared<ComputeInstance>();
    inst->prog = fx.computeProg;
    inst->w = w;
    inst->h = h;
    inst->uniformBytes = uBytes;
    inst->stateBytes = sBytes;

    interop::on_driver(s.engine, [&] {
      WGPUTextureDescriptor td{};
      td.size = {w, h, 1};
      td.format = wgpu_storage_format(inst->prog->outFormat);
      td.usage = WGPUTextureUsage_StorageBinding |
                 WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc;
      td.dimension = WGPUTextureDimension_2D;
      td.mipLevelCount = 1;
      td.sampleCount = 1;
      td.label = {"motolii compute out", WGPU_STRLEN};
      inst->outWgpu = wgpuDeviceCreateTexture(device, &td);
      if (!inst->outWgpu) return;
      inst->outView = wgpuTextureCreateView(inst->outWgpu, nullptr);

      if (inst->prog->inTexBinding >= 0) {
        WGPUTextureDescriptor itd{};
        itd.size = {w, h, 1};
        itd.format = WGPUTextureFormat_RGBA8Unorm;
        itd.usage = WGPUTextureUsage_RenderAttachment |
                    WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst;
        itd.dimension = WGPUTextureDimension_2D;
        itd.mipLevelCount = 1;
        itd.sampleCount = 1;
        itd.label = {"motolii compute in", WGPU_STRLEN};
        inst->inWgpu = wgpuDeviceCreateTexture(device, &itd);
        if (!inst->inWgpu) return;
        inst->inView = wgpuTextureCreateView(inst->inWgpu, nullptr);
      }

      if (inst->prog->inSamplerBinding >= 0) {
        WGPUSamplerDescriptor sd{};
        const WGPUAddressMode addr =
            inst->prog->samplerMode == 2   ? WGPUAddressMode_Repeat
            : inst->prog->samplerMode == 3 ? WGPUAddressMode_MirrorRepeat
                                           : WGPUAddressMode_ClampToEdge;
        const WGPUFilterMode filt = inst->prog->samplerMode == 1
                                        ? WGPUFilterMode_Nearest
                                        : WGPUFilterMode_Linear;
        sd.addressModeU = addr;
        sd.addressModeV = addr;
        sd.addressModeW = addr;
        sd.magFilter = filt;
        sd.minFilter = filt;
        sd.mipmapFilter = WGPUMipmapFilterMode_Nearest;
        sd.maxAnisotropy = 1;
        inst->inSampler = wgpuDeviceCreateSampler(device, &sd);
      }

      if (uBytes > 0) {
        WGPUBufferDescriptor bd{};
        bd.size = uBytes;
        bd.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst;
        bd.label = {"motolii compute uniforms", WGPU_STRLEN};
        inst->uniformBuf = wgpuDeviceCreateBuffer(device, &bd);
      }
      if (sBytes > 0) {
        WGPUBufferDescriptor bd{};
        bd.size = sBytes;
        bd.usage = WGPUBufferUsage_Storage | WGPUBufferUsage_CopyDst;
        bd.label = {"motolii compute state", WGPU_STRLEN};
        inst->stateBuf = wgpuDeviceCreateBuffer(device, &bd);
      }

      std::vector<WGPUBindGroupEntry> bgEntries;
      {
        WGPUBindGroupEntry e{};
        e.binding = (uint32_t)inst->prog->outBinding;
        e.textureView = inst->outView;
        bgEntries.push_back(e);
      }
      if (inst->uniformBuf && inst->prog->uniformBinding >= 0) {
        WGPUBindGroupEntry e{};
        e.binding = (uint32_t)inst->prog->uniformBinding;
        e.buffer = inst->uniformBuf;
        e.size = uBytes;
        bgEntries.push_back(e);
      }
      if (inst->stateBuf && inst->prog->stateBinding >= 0) {
        WGPUBindGroupEntry e{};
        e.binding = (uint32_t)inst->prog->stateBinding;
        e.buffer = inst->stateBuf;
        e.size = sBytes;
        bgEntries.push_back(e);
      }
      if (inst->inView && inst->prog->inTexBinding >= 0) {
        WGPUBindGroupEntry e{};
        e.binding = (uint32_t)inst->prog->inTexBinding;
        e.textureView = inst->inView;
        bgEntries.push_back(e);
      }
      if (inst->inSampler && inst->prog->inSamplerBinding >= 0) {
        WGPUBindGroupEntry e{};
        e.binding = (uint32_t)inst->prog->inSamplerBinding;
        e.sampler = inst->inSampler;
        bgEntries.push_back(e);
      }
      WGPUBindGroupDescriptor bgd{};
      bgd.layout = inst->prog->bgl;
      bgd.entryCount = bgEntries.size();
      bgd.entries = bgEntries.data();
      inst->bindGroup = wgpuDeviceCreateBindGroup(device, &bgd);
    });
    s.engine->flushAndWait();
    if (!inst->outWgpu || !inst->bindGroup) {
      WGPUBindGroup bg = inst->bindGroup;
      WGPUTextureView ov = inst->outView;
      WGPUTexture ow = inst->outWgpu;
      WGPUTextureView iv = inst->inView;
      WGPUTexture iw = inst->inWgpu;
      WGPUSampler sp = inst->inSampler;
      WGPUBuffer ub = inst->uniformBuf;
      WGPUBuffer sb = inst->stateBuf;
      interop::on_driver(s.engine, [bg, ov, ow, iv, iw, sp, ub, sb] {
        if (bg) wgpuBindGroupRelease(bg);
        if (ov) wgpuTextureViewRelease(ov);
        if (ow) wgpuTextureRelease(ow);
        if (iv) wgpuTextureViewRelease(iv);
        if (iw) wgpuTextureRelease(iw);
        if (sp) wgpuSamplerRelease(sp);
        if (ub) wgpuBufferRelease(ub);
        if (sb) wgpuBufferRelease(sb);
      });
      return;
    }

    inst->outTex =
        Texture::Builder()
            .width(w)
            .height(h)
            .levels(1)
            .format(filament_storage_format(inst->prog->outFormat))
            .usage(Texture::Usage::SAMPLEABLE | Texture::Usage::BLIT_SRC)
            .import((intptr_t)inst->outWgpu)
            .build(*s.engine);

    if (inst->inWgpu) {
      inst->inTex =
          Texture::Builder()
              .width(w)
              .height(h)
              .levels(1)
              .format(Texture::InternalFormat::RGBA8)
              .usage(Texture::Usage::COLOR_ATTACHMENT |
                     Texture::Usage::SAMPLEABLE)
              .import((intptr_t)inst->inWgpu)
              .build(*s.engine);
      inst->inRt = RenderTarget::Builder()
                       .texture(RenderTarget::AttachmentPoint::COLOR,
                                inst->inTex)
                       .build(*s.engine);
    }

    fx.computeInst = std::move(inst);
  }

  auto inst = fx.computeInst;
  if (!inst || !inst->bindGroup || !inst->outTex) return;

  // Copy the upstream layer texture into our imported WebGPU input texture on
  // the GPU with zero CPU readback before dispatching compute.
  if (from && inst->inRt) {
    interop::Screen* copy = screen_shared_copy(s);
    if (copy) {
      interop::draw(s.engine, copy, &from, inst->inRt, w, h, 0);
      interop::submit(s.engine);
    }
  }

  std::vector<float> packed;
  if (uBytes > 0) {
    packed.assign(uBytes / 4u, 0.f);
    screen_fill_parameters(s, fx, numbers, packed.data(), 0, w, h);
  }

  // Capture plain WGPU handles by value so ComputeInstance/ComputeProgram
  // destructors always run on the render thread and FIFO driver ordering keeps
  // handles alive until this dispatch completes.
  WGPUBuffer uBuf = inst->uniformBuf;
  WGPUBindGroup bg = inst->bindGroup;
  WGPUComputePipeline stepPipe = inst->prog->stepPipe;
  WGPUComputePipeline mainPipe = inst->prog->mainPipe;
  const uint32_t stateCount = inst->prog->stateCount;
  const uint32_t stepWgX = inst->prog->stepWgX;
  const uint32_t wgX = inst->prog->wgX, wgY = inst->prog->wgY;
  interop::on_driver(
      s.engine, [device, uBuf, bg, stepPipe, mainPipe, stateCount, stepWgX, wgX,
                 wgY, packed = std::move(packed), w, h] {
        WGPUQueue queue = wgpuDeviceGetQueue(device);
        if (uBuf && !packed.empty()) {
          wgpuQueueWriteBuffer(queue, uBuf, 0, packed.data(),
                               packed.size() * sizeof(float));
        }
        WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(device, nullptr);
        if (stepPipe && stateCount > 0) {
          WGPUComputePassEncoder pass =
              wgpuCommandEncoderBeginComputePass(enc, nullptr);
          wgpuComputePassEncoderSetPipeline(pass, stepPipe);
          wgpuComputePassEncoderSetBindGroup(pass, 0, bg, 0, nullptr);
          const uint32_t groups = (stateCount + stepWgX - 1u) / stepWgX;
          wgpuComputePassEncoderDispatchWorkgroups(pass, groups, 1, 1);
          wgpuComputePassEncoderEnd(pass);
          wgpuComputePassEncoderRelease(pass);
        }
        {
          WGPUComputePassEncoder pass =
              wgpuCommandEncoderBeginComputePass(enc, nullptr);
          wgpuComputePassEncoderSetPipeline(pass, mainPipe);
          wgpuComputePassEncoderSetBindGroup(pass, 0, bg, 0, nullptr);
          const uint32_t gx = (w + wgX - 1u) / wgX;
          const uint32_t gy = (h + wgY - 1u) / wgY;
          wgpuComputePassEncoderDispatchWorkgroups(pass, gx, gy, 1);
          wgpuComputePassEncoderEnd(pass);
          wgpuComputePassEncoderRelease(pass);
        }
        WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
        wgpuQueueSubmit(queue, 1, &cmd);
        wgpuCommandBufferRelease(cmd);
        wgpuCommandEncoderRelease(enc);
        wgpuQueueRelease(queue);
      });

  interop::Screen* copy = screen_shared_copy(s);
  if (copy) {
    interop::draw(s.engine, copy, &inst->outTex, to, w, h, 0, nullptr, over);
  }
}

}  // namespace motolii
