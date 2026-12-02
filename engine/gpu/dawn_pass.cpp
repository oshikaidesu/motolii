// Implements DawnPass and DawnDepthCompositor directly on Google Dawn.
#include "gpu/dawn_pass.h"

#include "gpu/shared_image.h"

#include <algorithm>
#include <cstring>
#include <string>
#include <vector>

namespace motolii {

namespace {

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

// Composites two premultiplied RGBA layers using per-pixel depth ordering so
// the nearer fragment always composites over the farther fragment, and writes
// the closer depth to attachment 1 for downstream passes.
constexpr const char* kDepthCompositeFragmentWgsl = R"(
struct Config {
  reverse_z: u32,
  _pad0: u32,
  _pad1: u32,
  _pad2: u32,
};

@group(0) @binding(0) var base_color: texture_2d<f32>;
@group(0) @binding(1) var base_depth: texture_2d<f32>;
@group(0) @binding(2) var over_color: texture_2d<f32>;
@group(0) @binding(3) var over_depth: texture_2d<f32>;
@group(0) @binding(4) var samp: sampler;
@group(0) @binding(5) var<uniform> cfg: Config;

struct Out {
  @location(0) color: vec4f,
  @location(1) depth: f32,
};

fn alpha_over(front: vec4f, back: vec4f) -> vec4f {
  return front + back * (1.0 - front.a);
}

@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> Out {
  let coord = vec2i(pos.xy);
  let bc = textureLoad(base_color, coord, 0);
  let oc = textureLoad(over_color, coord, 0);
  let bd = textureLoad(base_depth, coord, 0).r;
  let od = textureLoad(over_depth, coord, 0).r;

  let has_base = bc.a > 0.0001;
  let has_over = oc.a > 0.0001;

  var res: Out;
  if (!has_over) {
    res.color = bc;
    res.depth = bd;
    return res;
  }
  if (!has_base) {
    res.color = oc;
    res.depth = od;
    return res;
  }

  let over_is_nearer = select(od <= bd, od >= bd, cfg.reverse_z != 0u);
  if (over_is_nearer) {
    res.color = alpha_over(oc, bc);
    res.depth = od;
  } else {
    res.color = alpha_over(bc, oc);
    res.depth = bd;
  }
  return res;
}
)";

WGPUBlendState make_blend_state(DawnBlend mode, bool* enabled) {
  WGPUBlendState b{};
  *enabled = (mode != DawnBlend::Replace);
  if (!*enabled) return b;
  b.color.operation = WGPUBlendOperation_Add;
  b.alpha.operation = WGPUBlendOperation_Add;
  b.color.srcFactor = WGPUBlendFactor_One;
  b.alpha.srcFactor = WGPUBlendFactor_One;
  b.color.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;
  b.alpha.dstFactor = WGPUBlendFactor_OneMinusSrcAlpha;
  switch (mode) {
    case DawnBlend::Add:
      b.color.dstFactor = WGPUBlendFactor_One;
      b.alpha.dstFactor = WGPUBlendFactor_One;
      break;
    case DawnBlend::Multiply:
      b.color.srcFactor = WGPUBlendFactor_Dst;
      break;
    case DawnBlend::Screen:
      b.color.dstFactor = WGPUBlendFactor_OneMinusSrc;
      break;
    default:
      break;
  }
  return b;
}

WGPUShaderModule create_wgsl_module(WGPUDevice dev, const char* wgsl,
                                    const char* label) {
  WGPUShaderSourceWGSL src{};
  src.chain.sType = WGPUSType_ShaderSourceWGSL;
  src.code = {wgsl, WGPU_STRLEN};
  WGPUShaderModuleDescriptor md{};
  md.nextInChain = &src.chain;
  md.label = {label ? label : "motolii_wgsl", WGPU_STRLEN};
  return wgpuDeviceCreateShaderModule(dev, &md);
}

}  // namespace

struct DawnPass::Impl {
  WGPUBindGroupLayout bgl = nullptr;
  WGPUPipelineLayout pl = nullptr;
  WGPURenderPipeline pipe = nullptr;
  WGPUSampler sampler = nullptr;
  WGPUBuffer uniform_buf = nullptr;
  uint32_t uniform_bytes = 0;
  int texture_count = 0;
  DawnBlend blend = DawnBlend::Replace;

  ~Impl() {
    if (uniform_buf) wgpuBufferRelease(uniform_buf);
    if (sampler) wgpuSamplerRelease(sampler);
    if (pipe) wgpuRenderPipelineRelease(pipe);
    if (pl) wgpuPipelineLayoutRelease(pl);
    if (bgl) wgpuBindGroupLayoutRelease(bgl);
  }
};

DawnPass::DawnPass(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {}
DawnPass::~DawnPass() = default;

std::unique_ptr<DawnPass> DawnPass::create(
    const DawnHost& host, const char* label, const char* fragment_wgsl,
    WGPUTextureFormat target_format, int texture_count, uint32_t uniform_bytes,
    DawnBlend blend, std::string* error) {
  if (!host.device() || !fragment_wgsl || !*fragment_wgsl) {
    if (error) *error = "invalid DawnPass arguments";
    return nullptr;
  }
  if (!host.validate_wgsl(fragment_wgsl, error)) return nullptr;

  WGPUDevice dev = host.device();
  auto impl = std::make_unique<Impl>();
  impl->texture_count = texture_count < 0 ? 0 : texture_count;
  impl->uniform_bytes = (uniform_bytes + 15u) & ~15u;
  impl->blend = blend;

  std::vector<WGPUBindGroupLayoutEntry> entries;
  entries.reserve((size_t)impl->texture_count * 2 + 1);
  for (int i = 0; i < impl->texture_count; ++i) {
    WGPUBindGroupLayoutEntry tex{};
    tex.binding = (uint32_t)(i * 2);
    tex.visibility = WGPUShaderStage_Fragment;
    tex.texture.sampleType = WGPUTextureSampleType_Float;
    tex.texture.viewDimension = WGPUTextureViewDimension_2D;
    entries.push_back(tex);

    WGPUBindGroupLayoutEntry smp{};
    smp.binding = (uint32_t)(i * 2 + 1);
    smp.visibility = WGPUShaderStage_Fragment;
    smp.sampler.type = WGPUSamplerBindingType_Filtering;
    entries.push_back(smp);
  }
  if (impl->uniform_bytes > 0) {
    WGPUBindGroupLayoutEntry uni{};
    uni.binding = (uint32_t)(impl->texture_count * 2);
    uni.visibility = WGPUShaderStage_Fragment;
    uni.buffer.type = WGPUBufferBindingType_Uniform;
    uni.buffer.minBindingSize = impl->uniform_bytes;
    entries.push_back(uni);
  }

  WGPUBindGroupLayoutDescriptor bgld{};
  bgld.label = {label ? label : "dawn_pass_bgl", WGPU_STRLEN};
  bgld.entryCount = entries.size();
  bgld.entries = entries.data();
  impl->bgl = wgpuDeviceCreateBindGroupLayout(dev, &bgld);

  WGPUPipelineLayoutDescriptor pld{};
  pld.bindGroupLayoutCount = 1;
  pld.bindGroupLayouts = &impl->bgl;
  impl->pl = wgpuDeviceCreatePipelineLayout(dev, &pld);

  WGPUShaderModule vs = create_wgsl_module(dev, kFullscreenVertexWgsl, "vs");
  WGPUShaderModule fs = create_wgsl_module(dev, fragment_wgsl, label);

  bool use_blend = false;
  WGPUBlendState blend_state = make_blend_state(blend, &use_blend);
  WGPUColorTargetState color_target{};
  color_target.format = target_format;
  color_target.blend = use_blend ? &blend_state : nullptr;
  color_target.writeMask = WGPUColorWriteMask_All;

  WGPUFragmentState frag{};
  frag.module = fs;
  frag.entryPoint = {"main", WGPU_STRLEN};
  frag.targetCount = 1;
  frag.targets = &color_target;

  WGPURenderPipelineDescriptor rpd{};
  rpd.label = {label ? label : "dawn_pass", WGPU_STRLEN};
  rpd.layout = impl->pl;
  rpd.vertex.module = vs;
  rpd.vertex.entryPoint = {"vs_main", WGPU_STRLEN};
  rpd.primitive.topology = WGPUPrimitiveTopology_TriangleList;
  rpd.primitive.cullMode = WGPUCullMode_None;
  rpd.multisample.count = 1;
  rpd.multisample.mask = ~0u;
  rpd.fragment = &frag;

  impl->pipe = wgpuDeviceCreateRenderPipeline(dev, &rpd);
  wgpuShaderModuleRelease(vs);
  wgpuShaderModuleRelease(fs);
  if (!impl->pipe) {
    if (error) *error = "wgpuDeviceCreateRenderPipeline failed";
    return nullptr;
  }

  WGPUSamplerDescriptor sd{};
  sd.addressModeU = WGPUAddressMode_ClampToEdge;
  sd.addressModeV = WGPUAddressMode_ClampToEdge;
  sd.addressModeW = WGPUAddressMode_ClampToEdge;
  sd.magFilter = WGPUFilterMode_Linear;
  sd.minFilter = WGPUFilterMode_Linear;
  sd.mipmapFilter = WGPUMipmapFilterMode_Linear;
  sd.lodMaxClamp = 32.0f;
  sd.maxAnisotropy = 1;
  impl->sampler = wgpuDeviceCreateSampler(dev, &sd);

  if (impl->uniform_bytes > 0) {
    WGPUBufferDescriptor bd{};
    bd.size = impl->uniform_bytes;
    bd.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst;
    impl->uniform_buf = wgpuDeviceCreateBuffer(dev, &bd);
  }
  return std::unique_ptr<DawnPass>(new DawnPass(std::move(impl)));
}

bool DawnPass::draw(const DawnHost& host, WGPUTexture const* inputs,
                    int input_count, WGPUTexture target,
                    const void* uniform_data, uint32_t uniform_bytes,
                    bool clear_target, bool flip_y,
                    const int viewport[4]) const {
  if (!impl_ || !impl_->pipe || !host.device() || !host.queue() || !target)
    return false;
  if (input_count < impl_->texture_count) return false;

  WGPUDevice dev = host.device();
  if (impl_->uniform_buf && uniform_data && uniform_bytes > 0) {
    std::vector<uint8_t> padded(impl_->uniform_bytes, 0);
    const size_t n = std::min<size_t>(uniform_bytes, impl_->uniform_bytes);
    std::memcpy(padded.data(), uniform_data, n);
    wgpuQueueWriteBuffer(host.queue(), impl_->uniform_buf, 0, padded.data(),
                         padded.size());
  }

  std::vector<WGPUTextureView> input_views;
  input_views.reserve((size_t)impl_->texture_count);
  std::vector<WGPUBindGroupEntry> bg_entries;
  bg_entries.reserve((size_t)impl_->texture_count * 2 + 1);
  for (int i = 0; i < impl_->texture_count; ++i) {
    if (!inputs || !inputs[i]) {
      for (WGPUTextureView v : input_views) wgpuTextureViewRelease(v);
      return false;
    }
    WGPUTextureView view = wgpuTextureCreateView(inputs[i], nullptr);
    input_views.push_back(view);

    WGPUBindGroupEntry te{};
    te.binding = (uint32_t)(i * 2);
    te.textureView = view;
    bg_entries.push_back(te);

    WGPUBindGroupEntry se{};
    se.binding = (uint32_t)(i * 2 + 1);
    se.sampler = impl_->sampler;
    bg_entries.push_back(se);
  }
  if (impl_->uniform_buf) {
    WGPUBindGroupEntry ue{};
    ue.binding = (uint32_t)(impl_->texture_count * 2);
    ue.buffer = impl_->uniform_buf;
    ue.offset = 0;
    ue.size = impl_->uniform_bytes;
    bg_entries.push_back(ue);
  }

  WGPUBindGroupDescriptor bgd{};
  bgd.layout = impl_->bgl;
  bgd.entryCount = bg_entries.size();
  bgd.entries = bg_entries.data();
  WGPUBindGroup bg = wgpuDeviceCreateBindGroup(dev, &bgd);

  WGPUTextureView target_view = wgpuTextureCreateView(target, nullptr);
  WGPURenderPassColorAttachment ca{};
  ca.view = target_view;
  ca.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
  ca.loadOp =
      clear_target && impl_->blend == DawnBlend::Replace ? WGPULoadOp_Clear
                                                         : WGPULoadOp_Load;
  ca.storeOp = WGPUStoreOp_Store;
  ca.clearValue = {0.0, 0.0, 0.0, 0.0};

  WGPURenderPassDescriptor rpd{};
  rpd.colorAttachmentCount = 1;
  rpd.colorAttachments = &ca;

  WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(dev, nullptr);
  WGPURenderPassEncoder pass = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
  wgpuRenderPassEncoderSetPipeline(pass, impl_->pipe);
  if (viewport && viewport[2] > 0 && viewport[3] > 0) {
    const float tw = (float)wgpuTextureGetWidth(target);
    const float th = (float)wgpuTextureGetHeight(target);
    const float vx = std::max(0.f, std::min(tw, (float)viewport[0]));
    const float vy = std::max(0.f, std::min(th, (float)viewport[1]));
    const float vw = std::max(0.f, std::min(tw - vx, (float)viewport[2]));
    const float vh = std::max(0.f, std::min(th - vy, (float)viewport[3]));
    if (vw > 0.f && vh > 0.f) {
      wgpuRenderPassEncoderSetViewport(pass, vx, vy, vw, vh, 0.f, 1.f);
    }
  }
  wgpuRenderPassEncoderSetBindGroup(pass, 0, bg, 0, nullptr);
  wgpuRenderPassEncoderDraw(pass, 3, 1, flip_y ? 3u : 0u, 0);
  wgpuRenderPassEncoderEnd(pass);
  wgpuRenderPassEncoderRelease(pass);

  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(host.queue(), 1, &cmd);

  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);
  wgpuTextureViewRelease(target_view);
  wgpuBindGroupRelease(bg);
  for (WGPUTextureView v : input_views) wgpuTextureViewRelease(v);
  return true;
}

bool DawnPass::draw_shared(const DawnHost& host, SharedImage* const* inputs,
                           int input_count, SharedImage& target,
                           const void* uniform_data, uint32_t uniform_bytes,
                           bool clear_target, SharedImageOrigin out_origin,
                           const int viewport[4]) const {
  if (!impl_ || input_count < impl_->texture_count) return false;
  std::vector<WGPUTexture> in_texs((size_t)input_count, nullptr);
  SharedImageOrigin in_origin = SharedImageOrigin::TopLeft;
  for (int i = 0; i < input_count; ++i) {
    if (!inputs || !inputs[i]) return false;
    in_texs[(size_t)i] = inputs[i]->begin_dawn(true);
    if (!in_texs[(size_t)i]) return false;
    if (i == 0) in_origin = inputs[i]->origin();
  }
  WGPUTexture out_tex = target.begin_dawn(!clear_target);
  if (!out_tex) return false;
  const bool flip_y = (input_count > 0 && in_origin != out_origin);
  const bool ok = draw(host, in_texs.data(), input_count, out_tex, uniform_data,
                       uniform_bytes, clear_target, flip_y, viewport);
  target.set_origin(out_origin);
  if (ok) target.set_cleared(true);
  // Keep Dawn access open lazily: Dawn->Dawn passes pay zero End/Begin overhead,
  // and SharedImage::begin_angle() automatically calls end_dawn() + exports the
  // MTLSharedEvent fence when crossing into ANGLE.
  return ok;
}

struct DawnDepthCompositor::Impl {
  WGPUBindGroupLayout bgl = nullptr;
  WGPUPipelineLayout pl = nullptr;
  WGPURenderPipeline pipe = nullptr;
  WGPUSampler sampler = nullptr;
  WGPUBuffer cfg_buf = nullptr;

  ~Impl() {
    if (cfg_buf) wgpuBufferRelease(cfg_buf);
    if (sampler) wgpuSamplerRelease(sampler);
    if (pipe) wgpuRenderPipelineRelease(pipe);
    if (pl) wgpuPipelineLayoutRelease(pl);
    if (bgl) wgpuBindGroupLayoutRelease(bgl);
  }
};

DawnDepthCompositor::DawnDepthCompositor(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}
DawnDepthCompositor::~DawnDepthCompositor() = default;

std::unique_ptr<DawnDepthCompositor> DawnDepthCompositor::create(
    const DawnHost& host, WGPUTextureFormat color_format,
    WGPUTextureFormat depth_format, std::string* error) {
  if (!host.device()) {
    if (error) *error = "invalid DawnHost";
    return nullptr;
  }
  if (!host.validate_wgsl(kDepthCompositeFragmentWgsl, error)) return nullptr;

  WGPUDevice dev = host.device();
  auto impl = std::make_unique<Impl>();

  WGPUBindGroupLayoutEntry entries[6]{};
  for (int i = 0; i < 4; ++i) {
    entries[i].binding = (uint32_t)i;
    entries[i].visibility = WGPUShaderStage_Fragment;
    entries[i].texture.sampleType = (i == 1 || i == 3)
                                        ? WGPUTextureSampleType_UnfilterableFloat
                                        : WGPUTextureSampleType_Float;
    entries[i].texture.viewDimension = WGPUTextureViewDimension_2D;
  }
  entries[4].binding = 4;
  entries[4].visibility = WGPUShaderStage_Fragment;
  entries[4].sampler.type = WGPUSamplerBindingType_Filtering;

  entries[5].binding = 5;
  entries[5].visibility = WGPUShaderStage_Fragment;
  entries[5].buffer.type = WGPUBufferBindingType_Uniform;
  entries[5].buffer.minBindingSize = 16;

  WGPUBindGroupLayoutDescriptor bgld{};
  bgld.label = {"dawn_depth_comp_bgl", WGPU_STRLEN};
  bgld.entryCount = 6;
  bgld.entries = entries;
  impl->bgl = wgpuDeviceCreateBindGroupLayout(dev, &bgld);

  WGPUPipelineLayoutDescriptor pld{};
  pld.bindGroupLayoutCount = 1;
  pld.bindGroupLayouts = &impl->bgl;
  impl->pl = wgpuDeviceCreatePipelineLayout(dev, &pld);

  WGPUShaderModule vs = create_wgsl_module(dev, kFullscreenVertexWgsl, "vs");
  WGPUShaderModule fs =
      create_wgsl_module(dev, kDepthCompositeFragmentWgsl, "depth_comp_fs");

  WGPUColorTargetState targets[2]{};
  targets[0].format = color_format;
  targets[0].writeMask = WGPUColorWriteMask_All;
  targets[1].format = depth_format;
  targets[1].writeMask = WGPUColorWriteMask_All;

  WGPUFragmentState frag{};
  frag.module = fs;
  frag.entryPoint = {"main", WGPU_STRLEN};
  frag.targetCount = 2;
  frag.targets = targets;

  WGPURenderPipelineDescriptor rpd{};
  rpd.label = {"dawn_depth_compositor", WGPU_STRLEN};
  rpd.layout = impl->pl;
  rpd.vertex.module = vs;
  rpd.vertex.entryPoint = {"vs_main", WGPU_STRLEN};
  rpd.primitive.topology = WGPUPrimitiveTopology_TriangleList;
  rpd.primitive.cullMode = WGPUCullMode_None;
  rpd.multisample.count = 1;
  rpd.multisample.mask = ~0u;
  rpd.fragment = &frag;

  impl->pipe = wgpuDeviceCreateRenderPipeline(dev, &rpd);
  wgpuShaderModuleRelease(vs);
  wgpuShaderModuleRelease(fs);
  if (!impl->pipe) {
    if (error) *error = "Failed to create DawnDepthCompositor pipeline";
    return nullptr;
  }

  WGPUSamplerDescriptor sd{};
  sd.addressModeU = WGPUAddressMode_ClampToEdge;
  sd.addressModeV = WGPUAddressMode_ClampToEdge;
  sd.addressModeW = WGPUAddressMode_ClampToEdge;
  sd.magFilter = WGPUFilterMode_Linear;
  sd.minFilter = WGPUFilterMode_Linear;
  sd.mipmapFilter = WGPUMipmapFilterMode_Linear;
  sd.lodMaxClamp = 32.0f;
  sd.maxAnisotropy = 1;
  impl->sampler = wgpuDeviceCreateSampler(dev, &sd);

  WGPUBufferDescriptor bd{};
  bd.size = 16;
  bd.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst;
  impl->cfg_buf = wgpuDeviceCreateBuffer(dev, &bd);
  return std::unique_ptr<DawnDepthCompositor>(
      new DawnDepthCompositor(std::move(impl)));
}

bool DawnDepthCompositor::composite(const DawnHost& host,
                                    const DawnSurface& base,
                                    const DawnSurface& over,
                                    const DawnSurface& out,
                                    bool reverse_z) const {
  if (!impl_ || !impl_->pipe || !host.device() || !host.queue()) return false;
  if (!base.color || !base.depth || !over.color || !over.depth || !out.color ||
      !out.depth)
    return false;

  const uint32_t cfg[4] = {reverse_z ? 1u : 0u, 0u, 0u, 0u};
  wgpuQueueWriteBuffer(host.queue(), impl_->cfg_buf, 0, cfg, sizeof(cfg));

  WGPUTextureView v_bc = wgpuTextureCreateView(base.color, nullptr);
  WGPUTextureView v_bd = wgpuTextureCreateView(base.depth, nullptr);
  WGPUTextureView v_oc = wgpuTextureCreateView(over.color, nullptr);
  WGPUTextureView v_od = wgpuTextureCreateView(over.depth, nullptr);
  WGPUTextureView v_out_c = wgpuTextureCreateView(out.color, nullptr);
  WGPUTextureView v_out_d = wgpuTextureCreateView(out.depth, nullptr);

  WGPUBindGroupEntry entries[6]{};
  entries[0].binding = 0;
  entries[0].textureView = v_bc;
  entries[1].binding = 1;
  entries[1].textureView = v_bd;
  entries[2].binding = 2;
  entries[2].textureView = v_oc;
  entries[3].binding = 3;
  entries[3].textureView = v_od;
  entries[4].binding = 4;
  entries[4].sampler = impl_->sampler;
  entries[5].binding = 5;
  entries[5].buffer = impl_->cfg_buf;
  entries[5].size = 16;

  WGPUBindGroupDescriptor bgd{};
  bgd.layout = impl_->bgl;
  bgd.entryCount = 6;
  bgd.entries = entries;
  WGPUBindGroup bg = wgpuDeviceCreateBindGroup(host.device(), &bgd);

  WGPURenderPassColorAttachment ca[2]{};
  ca[0].view = v_out_c;
  ca[0].depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
  ca[0].loadOp = WGPULoadOp_Clear;
  ca[0].storeOp = WGPUStoreOp_Store;
  ca[1].view = v_out_d;
  ca[1].depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
  ca[1].loadOp = WGPULoadOp_Clear;
  ca[1].storeOp = WGPUStoreOp_Store;

  WGPURenderPassDescriptor rpd{};
  rpd.colorAttachmentCount = 2;
  rpd.colorAttachments = ca;

  WGPUCommandEncoder enc =
      wgpuDeviceCreateCommandEncoder(host.device(), nullptr);
  WGPURenderPassEncoder pass = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
  wgpuRenderPassEncoderSetPipeline(pass, impl_->pipe);
  wgpuRenderPassEncoderSetBindGroup(pass, 0, bg, 0, nullptr);
  wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
  wgpuRenderPassEncoderEnd(pass);
  wgpuRenderPassEncoderRelease(pass);

  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(host.queue(), 1, &cmd);

  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);
  wgpuBindGroupRelease(bg);
  wgpuTextureViewRelease(v_bc);
  wgpuTextureViewRelease(v_bd);
  wgpuTextureViewRelease(v_oc);
  wgpuTextureViewRelease(v_od);
  wgpuTextureViewRelease(v_out_c);
  wgpuTextureViewRelease(v_out_d);
  return true;
}

}  // namespace motolii
