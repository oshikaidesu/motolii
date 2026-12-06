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

#include "stage/effects/screen_pool.h"
#include "stage/render/render_layers.h"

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
    if (mainPipe) wgpuComputePipelineRelease(mainPipe);
    if (stepPipe) wgpuComputePipelineRelease(stepPipe);
    if (pl) wgpuPipelineLayoutRelease(pl);
    if (bgl) wgpuBindGroupLayoutRelease(bgl);
    if (module) wgpuShaderModuleRelease(module);
  }
};

struct ComputeInstance {
  std::shared_ptr<ComputeProgram> prog;
  uint32_t w = 0, h = 0;
  uint32_t uniformBytes = 0;
  uint32_t stateBytes = 0;
  WGPUTexture outWgpu = nullptr;
  WGPUTextureView outView = nullptr;
  WGPUTexture lastFromWgpu = nullptr;
  uint64_t lastTexGen = 0;
  WGPUTextureView inView = nullptr;
  WGPUSampler inSampler = nullptr;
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

static uint64_t compute_state_cap(WGPUDevice device) {
  uint64_t cap = kMaxComputeStateBytes;
  if (device) {
    WGPULimits limits = WGPU_LIMITS_INIT;
    if (wgpuDeviceGetLimits(device, &limits) == WGPUStatus_Success) {
      if (limits.maxStorageBufferBindingSize != WGPU_LIMIT_U64_UNDEFINED &&
          limits.maxStorageBufferBindingSize > 0)
        cap = std::min(cap, limits.maxStorageBufferBindingSize);
      if (limits.maxBufferSize != WGPU_LIMIT_U64_UNDEFINED &&
          limits.maxBufferSize > 0)
        cap = std::min(cap, limits.maxBufferSize);
    }
  }
  return cap;
}

std::shared_ptr<ComputeProgram> screen_compute_compile(Stage& s,
                                                       const ScreenFx& fx,
                                                       const std::string& wgsl,
                                                       std::string& why) {
  why.clear();
  WGPUDevice device = s.dawn_device();
  WGPUInstance instance = s.dawn_instance();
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

  if (prog->stateBinding >= 0) {
    const uint64_t stateBytes =
        uint64_t(prog->stateCount) * std::max<uint64_t>(4u, prog->stateStride);
    const uint64_t cap = compute_state_cap(device);
    if (stateBytes == 0 || stateBytes > cap) {
      why = "compute state buffer size (" + std::to_string(stateBytes) +
            " bytes) exceeds limit (" + std::to_string(cap) + " bytes)";
      return nullptr;
    }
  }

  const std::string mainEntry =
      fx.computeMainEntry.empty() ? "main" : fx.computeMainEntry;
  const bool wantStep = fx.hasStepEntry;

  wgpuDevicePushErrorScope(device, WGPUErrorFilter_Validation);

  WGPUShaderSourceWGSL wgslDesc{};
  wgslDesc.chain.sType = WGPUSType_ShaderSourceWGSL;
  wgslDesc.code = {wgsl.c_str(), WGPU_STRLEN};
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

  struct ScopeRes {
    bool ok = false;
    std::string msg;
  } res;
  WGPUPopErrorScopeCallbackInfo cb{};
  cb.mode = WGPUCallbackMode_WaitAnyOnly;
  cb.callback = [](WGPUPopErrorScopeStatus status, WGPUErrorType type,
                   WGPUStringView message, void* user, void*) {
    auto* r = static_cast<ScopeRes*>(user);
    r->ok = (status == WGPUPopErrorScopeStatus_Success &&
             type == WGPUErrorType_NoError);
    if (!r->ok && message.data) {
      r->msg.assign(message.data, message.length == WGPU_STRLEN
                                      ? std::strlen(message.data)
                                      : message.length);
    }
  };
  cb.userdata1 = &res;
  WGPUFutureWaitInfo wait_info{};
  wait_info.future = wgpuDevicePopErrorScope(device, cb);
  const WGPUWaitStatus ws =
      wgpuInstanceWaitAny(instance, 1, &wait_info, 5'000'000'000ull);

  if (ws != WGPUWaitStatus_Success || !res.ok || !prog->mainPipe) {
    why = ws != WGPUWaitStatus_Success
              ? "compute shader validation timed out"
              : (res.msg.empty() ? "compute pipeline creation failed" : res.msg);
    return nullptr;
  }
  return prog;
}

void screen_compute_drop_instance(Stage& s,
                                  std::shared_ptr<ComputeInstance>& inst) {
  if (!inst) return;
  const bool hadOut = inst->outWgpu != nullptr;
  if (inst->bindGroup) wgpuBindGroupRelease(inst->bindGroup), inst->bindGroup = nullptr;
  if (inst->uniformBuf) wgpuBufferRelease(inst->uniformBuf), inst->uniformBuf = nullptr;
  if (inst->stateBuf) wgpuBufferRelease(inst->stateBuf), inst->stateBuf = nullptr;
  if (inst->outView) wgpuTextureViewRelease(inst->outView), inst->outView = nullptr;
  if (inst->outWgpu) wgpuTextureRelease(inst->outWgpu), inst->outWgpu = nullptr;
  if (inst->inSampler) wgpuSamplerRelease(inst->inSampler), inst->inSampler = nullptr;
  if (inst->inView) wgpuTextureViewRelease(inst->inView), inst->inView = nullptr;
  inst->lastFromWgpu = nullptr;
  inst->lastTexGen = 0;
  if (hadOut && s.dawn) s.dawn->bump_texture_gen();
  inst.reset();
}

static WGPUBindGroup build_compute_bind_group(WGPUDevice device,
                                              const ComputeInstance& inst) {
  WGPUBindGroupEntry bgEntries[5]{};
  size_t count = 0;
  {
    WGPUBindGroupEntry& e = bgEntries[count++];
    e.binding = (uint32_t)inst.prog->outBinding;
    e.textureView = inst.outView;
  }
  if (inst.uniformBuf && inst.prog->uniformBinding >= 0) {
    WGPUBindGroupEntry& e = bgEntries[count++];
    e.binding = (uint32_t)inst.prog->uniformBinding;
    e.buffer = inst.uniformBuf;
    e.size = inst.uniformBytes;
  }
  if (inst.stateBuf && inst.prog->stateBinding >= 0) {
    WGPUBindGroupEntry& e = bgEntries[count++];
    e.binding = (uint32_t)inst.prog->stateBinding;
    e.buffer = inst.stateBuf;
    e.size = inst.stateBytes;
  }
  if (inst.inView && inst.prog->inTexBinding >= 0) {
    WGPUBindGroupEntry& e = bgEntries[count++];
    e.binding = (uint32_t)inst.prog->inTexBinding;
    e.textureView = inst.inView;
  }
  if (inst.inSampler && inst.prog->inSamplerBinding >= 0) {
    WGPUBindGroupEntry& e = bgEntries[count++];
    e.binding = (uint32_t)inst.prog->inSamplerBinding;
    e.sampler = inst.inSampler;
  }
  WGPUBindGroupDescriptor bgd{};
  bgd.layout = inst.prog->bgl;
  bgd.entryCount = count;
  bgd.entries = bgEntries;
  return wgpuDeviceCreateBindGroup(device, &bgd);
}

void screen_compute_draw(Stage& s, ScreenStack& st, ScreenFx& fx, Texture* from,
                         RenderTarget* to, const ScreenNumbers& numbers,
                         uint32_t w, uint32_t h, bool over) {
  if (!fx.computeProg || !w || !h || !s.dawn) return;
  WGPUDevice device = s.dawn_device();
  if (!device) return;

  const uint32_t uBytes =
      (fx.computeProg->uniformBinding >= 0 && fx.bytes)
          ? ((fx.bytes + 15u) & ~15u)
          : 0u;
  uint64_t sBytes64 = 0;
  if (fx.computeProg->stateBinding >= 0) {
    sBytes64 = uint64_t(fx.computeProg->stateCount) *
               std::max<uint64_t>(4u, fx.computeProg->stateStride);
    if (sBytes64 == 0 || sBytes64 > compute_state_cap(device)) return;
  }
  const uint32_t sBytes = (uint32_t)sBytes64;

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
    if (inst->outWgpu) {
      inst->outView = wgpuTextureCreateView(inst->outWgpu, nullptr);
      if (inst->prog->inSamplerBinding >= 0) {
        inst->inSampler = s.dawn->standard_sampler(inst->prog->samplerMode);
        if (inst->inSampler) wgpuSamplerAddRef(inst->inSampler);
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
      if (inst->prog->inTexBinding < 0) {
        inst->bindGroup = build_compute_bind_group(device, *inst);
      }
    }
    if (!inst->outWgpu || !inst->outView ||
        (inst->prog->inTexBinding < 0 && !inst->bindGroup)) {
      screen_compute_drop_instance(s, inst);
      return;
    }

    fx.computeInst = std::move(inst);
  }

  auto inst = fx.computeInst;
  if (!inst || !inst->outWgpu) return;

  WGPUTexture fromWgpu = stage_wgpu_of(s, from);
  WGPUTexture toWgpu = stage_wgpu_of(s, to);
  if (inst->prog->inTexBinding >= 0) {
    WGPUTexture bindFrom = fromWgpu;
    if (!bindFrom) {
      screen_clear_texture(s, st);
      bindFrom = st.clearWgpu;
    }
    if (!bindFrom) return;
    const uint64_t curGen = s.dawn->texture_gen();
    if (!inst->bindGroup || inst->lastFromWgpu != bindFrom ||
        inst->lastTexGen != curGen) {
      if (inst->bindGroup) wgpuBindGroupRelease(inst->bindGroup), inst->bindGroup = nullptr;
      if (inst->inView) wgpuTextureViewRelease(inst->inView), inst->inView = nullptr;
      inst->inView = wgpuTextureCreateView(bindFrom, nullptr);
      if (inst->inView) inst->bindGroup = build_compute_bind_group(device, *inst);
      inst->lastFromWgpu = bindFrom;
      inst->lastTexGen = curGen;
    }
  }
  if (!inst->bindGroup) return;

  WGPUQueue queue = s.dawn_queue();
  if (inst->uniformBuf && uBytes > 0) {
    float stackPacked[256];
    std::vector<float> heapPacked;
    float* dst = stackPacked;
    if (uBytes > sizeof(stackPacked)) {
      heapPacked.assign(uBytes / 4u, 0.f);
      dst = heapPacked.data();
    } else {
      std::memset(stackPacked, 0, uBytes);
    }
    screen_fill_parameters(s, fx, numbers, dst, 0, w, h);
    wgpuQueueWriteBuffer(queue, inst->uniformBuf, 0, dst, uBytes);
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

  bool didDirectCopy = false;
  if (!over && toWgpu &&
      wgpuTextureGetFormat(toWgpu) == wgpuTextureGetFormat(inst->outWgpu) &&
      wgpuTextureGetWidth(toWgpu) == w &&
      wgpuTextureGetHeight(toWgpu) == h &&
      wgpuTextureGetSampleCount(toWgpu) == 1 &&
      (wgpuTextureGetUsage(toWgpu) & WGPUTextureUsage_CopyDst) != 0) {
    WGPUTexelCopyTextureInfo srcInfo{};
    srcInfo.texture = inst->outWgpu;
    WGPUTexelCopyTextureInfo dstInfo{};
    dstInfo.texture = toWgpu;
    const WGPUExtent3D copyExt{w, h, 1};
    wgpuCommandEncoderCopyTextureToTexture(enc, &srcInfo, &dstInfo, &copyExt);
    didDirectCopy = true;
  }

  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(queue, 1, &cmd);
  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);

  if (!didDirectCopy) {
    if (DawnPass* copy = screen_shared_copy(s); copy && toWgpu) {
      DawnDrawOptions opts{};
      opts.blend_override =
          (int)(over ? DawnBlend::AlphaOver : DawnBlend::Replace);
      opts.clear_target = !over;
      copy->draw_ex(*s.dawn, &inst->outWgpu, 1, toWgpu, opts);
    }
  }
}

}  // namespace motolii
