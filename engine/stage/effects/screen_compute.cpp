// Zero-copy WebGPU compute-to-texture pass running directly on Filament's Dawn
// device via `gpu_interop.h` and `Texture::Builder::import`.
#include "stage/effects/screen_compute.h"

#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <webgpu/webgpu.h>

#include <algorithm>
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
  bool hasUniform = false;
  bool hasState = false;
  uint32_t wgX = 8, wgY = 8;
  uint32_t stepWgX = 64;
  uint32_t stateCount = 0;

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
  WGPUBuffer uniformBuf = nullptr;
  WGPUBuffer stateBuf = nullptr;
  WGPUBindGroup bindGroup = nullptr;
};

bool screen_compute_is_code(const std::string& wgsl) {
  return wgsl.find("@compute") != std::string::npos &&
         wgsl.find("texture_storage_2d") != std::string::npos;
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
  prog->hasUniform = fx.bytes > 0;
  prog->hasState = fx.computeStateCount > 0;
  prog->wgX = std::max(1u, fx.computeWgX);
  prog->wgY = std::max(1u, fx.computeWgY);
  prog->stepWgX = std::max(1u, fx.stepWgX);
  prog->stateCount = fx.computeStateCount;

  struct Validation {
    bool done = false, ok = true;
    std::string msg;
  } val;

  const std::string src = wgsl;
  const bool wantStep = fx.hasStepEntry;
  const bool hasUniform = prog->hasUniform;
  const bool hasState = prog->hasState;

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
      e.binding = 0;
      e.visibility = WGPUShaderStage_Compute;
      e.storageTexture.access = WGPUStorageTextureAccess_WriteOnly;
      e.storageTexture.format = WGPUTextureFormat_RGBA8Unorm;
      e.storageTexture.viewDimension = WGPUTextureViewDimension_2D;
      entries.push_back(e);
    }
    if (hasUniform) {
      WGPUBindGroupLayoutEntry e{};
      e.binding = 1;
      e.visibility = WGPUShaderStage_Compute;
      e.buffer.type = WGPUBufferBindingType_Uniform;
      entries.push_back(e);
    }
    if (hasState) {
      WGPUBindGroupLayoutEntry e{};
      e.binding = 2;
      e.visibility = WGPUShaderStage_Compute;
      e.buffer.type = WGPUBufferBindingType_Storage;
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
      cpDesc.compute.entryPoint = {"main", WGPU_STRLEN};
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
      auto& v = *(Validation*)user;
      v.done = true;
      v.ok = type == WGPUErrorType_NoError;
      if (!v.ok && message.data) {
        v.msg.assign(message.data, message.length == WGPU_STRLEN
                                       ? std::strlen(message.data)
                                       : message.length);
      }
    };
    cb.userdata1 = &val;
    wgpuDevicePopErrorScope(device, cb);
    for (int i = 0; i < 2000 && !val.done; ++i) {
      wgpuInstanceProcessEvents(instance);
      if (!val.done) std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
  });
  s.engine->flushAndWait();

  if (!val.ok || !prog->mainPipe) {
    why = val.msg.empty() ? "compute pipeline creation failed" : val.msg;
    return nullptr;
  }
  return prog;
}

void screen_compute_drop_instance(Stage& s,
                                  std::shared_ptr<ComputeInstance>& inst) {
  if (!inst) return;
  if (inst->outTex && s.engine) {
    interop::invalidate_textures(s.engine);
    s.engine->destroy(inst->outTex);
    inst->outTex = nullptr;
  }
  if (s.engine) {
    WGPUBindGroup bg = inst->bindGroup;
    WGPUBuffer ub = inst->uniformBuf;
    WGPUBuffer sb = inst->stateBuf;
    WGPUTextureView tv = inst->outView;
    WGPUTexture tx = inst->outWgpu;
    inst->bindGroup = nullptr;
    inst->uniformBuf = nullptr;
    inst->stateBuf = nullptr;
    inst->outView = nullptr;
    inst->outWgpu = nullptr;
    if (bg || ub || sb || tv || tx) {
      interop::on_driver(s.engine, [bg, ub, sb, tv, tx] {
        if (bg) wgpuBindGroupRelease(bg);
        if (ub) wgpuBufferRelease(ub);
        if (sb) wgpuBufferRelease(sb);
        if (tv) wgpuTextureViewRelease(tv);
        if (tx) wgpuTextureRelease(tx);
      });
    }
  }
  inst.reset();
}

void screen_compute_draw(Stage& s, ScreenStack&, ScreenFx& fx,
                         RenderTarget* to, const ScreenNumbers& numbers,
                         uint32_t w, uint32_t h, bool over) {
  if (!fx.computeProg || !w || !h) return;
  WGPUDevice device = (WGPUDevice)interop::device(s.engine);
  if (!device) return;

  const uint32_t uBytes = fx.bytes ? ((fx.bytes + 15u) & ~15u) : 0u;
  const uint32_t sBytes =
      fx.computeProg->hasState ? fx.computeProg->stateCount * 16u : 0u;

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
      td.format = WGPUTextureFormat_RGBA8Unorm;
      td.usage = WGPUTextureUsage_StorageBinding |
                 WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc;
      td.dimension = WGPUTextureDimension_2D;
      td.mipLevelCount = 1;
      td.sampleCount = 1;
      td.label = {"motolii compute out", WGPU_STRLEN};
      inst->outWgpu = wgpuDeviceCreateTexture(device, &td);
      if (!inst->outWgpu) return;
      inst->outView = wgpuTextureCreateView(inst->outWgpu, nullptr);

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
        e.binding = 0;
        e.textureView = inst->outView;
        bgEntries.push_back(e);
      }
      if (inst->uniformBuf) {
        WGPUBindGroupEntry e{};
        e.binding = 1;
        e.buffer = inst->uniformBuf;
        e.size = uBytes;
        bgEntries.push_back(e);
      }
      if (inst->stateBuf) {
        WGPUBindGroupEntry e{};
        e.binding = 2;
        e.buffer = inst->stateBuf;
        e.size = sBytes;
        bgEntries.push_back(e);
      }
      WGPUBindGroupDescriptor bgd{};
      bgd.layout = inst->prog->bgl;
      bgd.entryCount = bgEntries.size();
      bgd.entries = bgEntries.data();
      inst->bindGroup = wgpuDeviceCreateBindGroup(device, &bgd);
    });
    s.engine->flushAndWait();
    if (!inst->outWgpu || !inst->bindGroup) return;

    inst->outTex =
        Texture::Builder()
            .width(w)
            .height(h)
            .levels(1)
            .format(Texture::InternalFormat::RGBA8)
            .usage(Texture::Usage::SAMPLEABLE | Texture::Usage::BLIT_SRC)
            .import((intptr_t)inst->outWgpu)
            .build(*s.engine);

    fx.computeInst = std::move(inst);
  }

  auto inst = fx.computeInst;
  if (!inst || !inst->bindGroup || !inst->outTex) return;

  std::vector<float> packed;
  if (uBytes > 0) {
    packed.assign(uBytes / 4u, 0.f);
    screen_fill_parameters(s, fx, numbers, packed.data(), 0, w, h);
  }

  // Queue the compute dispatch on Filament's driver thread so it executes in
  // exact GPU order before the subsequent interop::draw composite pass.
  interop::on_driver(s.engine, [device, inst, packed = std::move(packed), w, h] {
    WGPUQueue queue = wgpuDeviceGetQueue(device);
    if (inst->uniformBuf && !packed.empty()) {
      wgpuQueueWriteBuffer(queue, inst->uniformBuf, 0, packed.data(),
                           packed.size() * sizeof(float));
    }
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(device, nullptr);
    if (inst->prog->stepPipe && inst->prog->stateCount > 0) {
      WGPUComputePassEncoder pass =
          wgpuCommandEncoderBeginComputePass(enc, nullptr);
      wgpuComputePassEncoderSetPipeline(pass, inst->prog->stepPipe);
      wgpuComputePassEncoderSetBindGroup(pass, 0, inst->bindGroup, 0, nullptr);
      const uint32_t groups =
          (inst->prog->stateCount + inst->prog->stepWgX - 1u) /
          inst->prog->stepWgX;
      wgpuComputePassEncoderDispatchWorkgroups(pass, groups, 1, 1);
      wgpuComputePassEncoderEnd(pass);
      wgpuComputePassEncoderRelease(pass);
    }
    {
      WGPUComputePassEncoder pass =
          wgpuCommandEncoderBeginComputePass(enc, nullptr);
      wgpuComputePassEncoderSetPipeline(pass, inst->prog->mainPipe);
      wgpuComputePassEncoderSetBindGroup(pass, 0, inst->bindGroup, 0, nullptr);
      const uint32_t gx = (w + inst->prog->wgX - 1u) / inst->prog->wgX;
      const uint32_t gy = (h + inst->prog->wgY - 1u) / inst->prog->wgY;
      wgpuComputePassEncoderDispatchWorkgroups(pass, gx, gy, 1);
      wgpuComputePassEncoderEnd(pass);
      wgpuComputePassEncoderRelease(pass);
    }
    WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
    wgpuQueueSubmit(queue, 1, &cmd);
    wgpuCommandBufferRelease(cmd);
    wgpuCommandEncoderRelease(enc);
  });

  interop::Screen* copy = screen_shared_copy(s);
  if (copy) {
    interop::draw(s.engine, copy, &inst->outTex, to, w, h, 0, nullptr, over);
  }
}

}  // namespace motolii
