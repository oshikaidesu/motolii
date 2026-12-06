// Implements DawnPass (fullscreen & mesh WGSL passes) and DawnDepthCompositor
// directly on Google Dawn without Filament DriverApi interop.
#include "gpu/dawn_pass.h"

#include "gpu/shared_image.h"

#include <algorithm>
#include <array>
#include <cstring>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace motolii {

namespace {

constexpr int kMaxInlineInputs = 16;
constexpr int kBindCacheSize = 4;

constexpr const char* kDepthCompositeFragmentWgsl = R"(
struct Config { reverse_z: u32, _pad0: u32, _pad1: u32, _pad2: u32 };
@group(0) @binding(0) var base_color: texture_2d<f32>;
@group(0) @binding(1) var base_depth: texture_2d<f32>;
@group(0) @binding(2) var over_color: texture_2d<f32>;
@group(0) @binding(3) var over_depth: texture_2d<f32>;
@group(0) @binding(4) var samp: sampler;
@group(0) @binding(5) var<uniform> cfg: Config;

struct Out { @location(0) color: vec4f, @location(1) depth: f32 };
fn alpha_over(front: vec4f, back: vec4f) -> vec4f { return front + back * (1.0 - front.a); }

@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> Out {
  let coord = vec2i(pos.xy);
  let bc = textureLoad(base_color, coord, 0);
  let oc = textureLoad(over_color, coord, 0);
  let bd = textureLoad(base_depth, coord, 0).r;
  let od = textureLoad(over_depth, coord, 0).r;
  let has_base = bc.a > 0.0001;
  let has_over = oc.a > 0.0001;
  var res: Out;
  if (!has_over) { res.color = bc; res.depth = bd; return res; }
  if (!has_base) { res.color = oc; res.depth = od; return res; }
  let over_is_nearer = select(od <= bd, od >= bd, cfg.reverse_z != 0u);
  if (over_is_nearer) { res.color = alpha_over(oc, bc); res.depth = od; }
  else { res.color = alpha_over(bc, oc); res.depth = bd; }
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
    case DawnBlend::Mask:
      b.color.srcFactor = WGPUBlendFactor_Zero;
      b.alpha.srcFactor = WGPUBlendFactor_Zero;
      b.color.dstFactor = WGPUBlendFactor_SrcAlpha;
      b.alpha.dstFactor = WGPUBlendFactor_SrcAlpha;
      break;
    case DawnBlend::Erase:
      b.color.srcFactor = WGPUBlendFactor_Zero;
      b.alpha.srcFactor = WGPUBlendFactor_Zero;
      break;
    case DawnBlend::AlphaAdd:
      b.alpha.dstFactor = WGPUBlendFactor_One;
      break;
    case DawnBlend::Screen:
      b.color.dstFactor = WGPUBlendFactor_OneMinusSrc;
      break;
    case DawnBlend::Multiply:
      b.color.srcFactor = WGPUBlendFactor_Dst;
      break;
    default:
      break;
  }
  return b;
}

WGPUTextureView create_input_view(WGPUTexture tex, bool is_depth,
                                  bool is_layered) {
  if (!is_depth && !is_layered) return wgpuTextureCreateView(tex, nullptr);
  WGPUTextureViewDescriptor vd{};
  vd.format = wgpuTextureGetFormat(tex);
  vd.dimension = is_layered ? WGPUTextureViewDimension_2DArray
                            : WGPUTextureViewDimension_2D;
  vd.baseMipLevel = 0;
  vd.mipLevelCount = 1;
  vd.baseArrayLayer = 0;
  vd.arrayLayerCount =
      is_layered ? wgpuTextureGetDepthOrArrayLayers(tex) : 1u;
  vd.aspect = is_depth ? WGPUTextureAspect_DepthOnly : WGPUTextureAspect_All;
  return wgpuTextureCreateView(tex, &vd);
}

WGPUTextureView create_target_view(WGPUTexture target, WGPUTextureFormat fmt,
                                   uint32_t target_layer) {
  if (wgpuTextureGetDepthOrArrayLayers(target) <= 1)
    return wgpuTextureCreateView(target, nullptr);
  WGPUTextureViewDescriptor tvd{};
  tvd.format = fmt;
  tvd.dimension = WGPUTextureViewDimension_2D;
  tvd.baseMipLevel = 0;
  tvd.mipLevelCount = 1;
  tvd.baseArrayLayer = target_layer;
  tvd.arrayLayerCount = 1;
  tvd.aspect = WGPUTextureAspect_All;
  return wgpuTextureCreateView(target, &tvd);
}

}  // namespace

struct DawnPass::Impl {
  struct BgCacheEntry {
    std::array<WGPUTexture, kMaxInlineInputs> textures{};
    std::array<WGPUTextureView, kMaxInlineInputs> views{};
    int count = 0;
    int sampler_mode = -1;
    WGPUBindGroup bg = nullptr;
    uint64_t lru_tick = 0;

    void reset() {
      if (bg) wgpuBindGroupRelease(bg), bg = nullptr;
      for (int i = 0; i < count; ++i) {
        if (views[(size_t)i]) wgpuTextureViewRelease(views[(size_t)i]);
        views[(size_t)i] = nullptr;
        textures[(size_t)i] = nullptr;
      }
      count = 0;
      sampler_mode = -1;
      lru_tick = 0;
    }
  };

  struct TargetViewEntry {
    WGPUTexture target = nullptr;
    uint32_t layer = 0;
    WGPUTextureView view = nullptr;
    uint64_t lru_tick = 0;

    void reset() {
      if (view) wgpuTextureViewRelease(view), view = nullptr;
      target = nullptr;
      layer = 0;
      lru_tick = 0;
    }
  };

  std::string label;
  WGPUBindGroupLayout bgl = nullptr;
  WGPUPipelineLayout pl = nullptr;
  WGPUShaderModule vs = nullptr;
  WGPUShaderModule fs = nullptr;
  WGPUSampler samplers[4] = {};
  WGPUSampler depth_sampler = nullptr;
  WGPUBuffer uniform_buf = nullptr;
  WGPUBuffer mesh_vb = nullptr;
  uint32_t mesh_room = 0;
  uint32_t uniform_bytes = 0;
  int texture_count = 0;
  uint32_t layered_mask = 0;
  uint32_t depth_mask = 0;
  bool mesh = false;
  DawnBlend default_blend = DawnBlend::Replace;
  std::map<std::pair<WGPUTextureFormat, DawnBlend>, WGPURenderPipeline> pipes;
  std::array<BgCacheEntry, kBindCacheSize> bg_cache{};
  std::array<TargetViewEntry, kBindCacheSize> target_cache{};
  uint64_t cached_tex_gen = 0;
  uint64_t cache_tick = 0;

  void purge_caches(uint64_t new_gen) {
    for (auto& e : bg_cache) e.reset();
    for (auto& e : target_cache) e.reset();
    cached_tex_gen = new_gen;
  }

  ~Impl() {
    purge_caches(0);
    for (auto& [k, p] : pipes)
      if (p) wgpuRenderPipelineRelease(p);
    if (mesh_vb) wgpuBufferRelease(mesh_vb);
    if (uniform_buf) wgpuBufferRelease(uniform_buf);
    if (depth_sampler) wgpuSamplerRelease(depth_sampler);
    for (WGPUSampler s : samplers)
      if (s) wgpuSamplerRelease(s);
    if (fs) wgpuShaderModuleRelease(fs);
    if (vs) wgpuShaderModuleRelease(vs);
    if (pl) wgpuPipelineLayoutRelease(pl);
    if (bgl) wgpuBindGroupLayoutRelease(bgl);
  }

  WGPURenderPipeline pipeline_for(WGPUDevice dev, WGPUTextureFormat fmt,
                                  DawnBlend blend) {
    const auto key = std::make_pair(fmt, blend);
    if (auto it = pipes.find(key); it != pipes.end()) return it->second;

    bool use_blend = false;
    WGPUBlendState blend_state = make_blend_state(blend, &use_blend);
    WGPUColorTargetState color_target{};
    color_target.format = fmt;
    color_target.blend = use_blend ? &blend_state : nullptr;
    color_target.writeMask = WGPUColorWriteMask_All;

    WGPUFragmentState frag{};
    frag.module = fs;
    frag.entryPoint = {"main", WGPU_STRLEN};
    frag.targetCount = 1;
    frag.targets = &color_target;

    WGPUVertexAttribute attrs[3]{};
    WGPUVertexBufferLayout vbl{};
    if (mesh) {
      attrs[0].format = WGPUVertexFormat_Float32x4;
      attrs[0].offset = 0;
      attrs[0].shaderLocation = 0;
      attrs[1].format = WGPUVertexFormat_Float32x4;
      attrs[1].offset = 4 * sizeof(float);
      attrs[1].shaderLocation = 2;
      attrs[2].format = WGPUVertexFormat_Float32x2;
      attrs[2].offset = 8 * sizeof(float);
      attrs[2].shaderLocation = 3;
      vbl.arrayStride = DawnPass::kMeshCornerFloats * sizeof(float);
      vbl.stepMode = WGPUVertexStepMode_Vertex;
      vbl.attributeCount = 3;
      vbl.attributes = attrs;
    }

    WGPURenderPipelineDescriptor rpd{};
    rpd.label = {label.c_str(), label.size()};
    rpd.layout = pl;
    rpd.vertex.module = vs;
    rpd.vertex.entryPoint = {"vs_main", WGPU_STRLEN};
    if (mesh) {
      rpd.vertex.bufferCount = 1;
      rpd.vertex.buffers = &vbl;
    }
    rpd.primitive.topology = WGPUPrimitiveTopology_TriangleList;
    rpd.primitive.cullMode = WGPUCullMode_None;
    rpd.multisample.count = 1;
    rpd.multisample.mask = ~0u;
    rpd.fragment = &frag;

    WGPURenderPipeline pipe = wgpuDeviceCreateRenderPipeline(dev, &rpd);
    if (pipe) pipes.emplace(key, pipe);
    return pipe;
  }
};

DawnPass::DawnPass(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {}
DawnPass::~DawnPass() = default;

std::unique_ptr<DawnPass> DawnPass::create(
    const DawnHost& host, const char* label, const char* fragment_wgsl,
    int texture_count, uint32_t uniform_bytes, const DawnPassOptions& opts,
    std::string* error) {
  if (!host.device() || !fragment_wgsl || !*fragment_wgsl) {
    if (error) *error = "invalid DawnPass arguments";
    return nullptr;
  }
  const char* safe_label = label ? label : "dawn_pass";
  WGPUShaderModule fs_mod =
      host.create_validated_shader_module(fragment_wgsl, safe_label, error);
  if (!fs_mod) return nullptr;

  WGPUDevice dev = host.device();
  auto impl = std::make_unique<Impl>();
  impl->label = safe_label;
  impl->fs = fs_mod;
  impl->texture_count = texture_count < 0 ? 0 : texture_count;
  impl->uniform_bytes = (uniform_bytes + 15u) & ~15u;
  impl->layered_mask = opts.layered_mask;
  impl->depth_mask = opts.depth_mask;
  impl->mesh = opts.mesh;
  impl->default_blend = opts.default_blend;

  std::vector<WGPUBindGroupLayoutEntry> entries;
  entries.reserve((size_t)impl->texture_count * 2 + 1);
  for (int i = 0; i < impl->texture_count; ++i) {
    const bool is_depth = ((impl->depth_mask >> i) & 1u) != 0;
    const bool is_layered = ((impl->layered_mask >> i) & 1u) != 0;

    WGPUBindGroupLayoutEntry tex{};
    tex.binding = (uint32_t)(i * 2);
    tex.visibility = WGPUShaderStage_Fragment;
    tex.texture.sampleType =
        is_depth ? WGPUTextureSampleType_Depth : WGPUTextureSampleType_Float;
    tex.texture.viewDimension = is_layered ? WGPUTextureViewDimension_2DArray
                                           : WGPUTextureViewDimension_2D;
    entries.push_back(tex);

    WGPUBindGroupLayoutEntry smp{};
    smp.binding = (uint32_t)(i * 2 + 1);
    smp.visibility = WGPUShaderStage_Fragment;
    smp.sampler.type = is_depth ? WGPUSamplerBindingType_Comparison
                                : WGPUSamplerBindingType_Filtering;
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
  bgld.label = {impl->label.c_str(), impl->label.size()};
  bgld.entryCount = entries.size();
  bgld.entries = entries.data();
  impl->bgl = wgpuDeviceCreateBindGroupLayout(dev, &bgld);

  WGPUPipelineLayoutDescriptor pld{};
  pld.bindGroupLayoutCount = 1;
  pld.bindGroupLayouts = &impl->bgl;
  impl->pl = wgpuDeviceCreatePipelineLayout(dev, &pld);

  impl->vs =
      impl->mesh ? host.mesh_vertex_shader() : host.fullscreen_vertex_shader();
  if (impl->vs) wgpuShaderModuleAddRef(impl->vs);
  if (!impl->vs) {
    if (error) *error = "DawnHost vertex shader unavailable";
    return nullptr;
  }

  for (int m = 0; m < 4; ++m) {
    impl->samplers[m] = host.standard_sampler(m);
    if (impl->samplers[m]) wgpuSamplerAddRef(impl->samplers[m]);
  }
  if (impl->depth_mask) {
    impl->depth_sampler = host.depth_comparison_sampler();
    if (impl->depth_sampler) wgpuSamplerAddRef(impl->depth_sampler);
  }

  if (impl->uniform_bytes > 0) {
    WGPUBufferDescriptor bd{};
    bd.size = impl->uniform_bytes;
    bd.usage = WGPUBufferUsage_Uniform | WGPUBufferUsage_CopyDst;
    impl->uniform_buf = wgpuDeviceCreateBuffer(dev, &bd);
  }
  return std::unique_ptr<DawnPass>(new DawnPass(std::move(impl)));
}

std::unique_ptr<DawnPass> DawnPass::create(
    const DawnHost& host, const char* label, const char* fragment_wgsl,
    WGPUTextureFormat target_format, int texture_count, uint32_t uniform_bytes,
    DawnBlend blend, std::string* error) {
  DawnPassOptions opts{};
  opts.default_blend = blend;
  auto pass = create(host, label, fragment_wgsl, texture_count, uniform_bytes,
                     opts, error);
  if (!pass) return nullptr;
  if (target_format != WGPUTextureFormat_Undefined &&
      !pass->impl_->pipeline_for(host.device(), target_format, blend)) {
    if (error) *error = "wgpuDeviceCreateRenderPipeline failed";
    return nullptr;
  }
  return pass;
}

bool DawnPass::draw_ex(const DawnHost& host, WGPUTexture const* inputs,
                       int input_count, WGPUTexture target,
                       const DawnDrawOptions& opts) const {
  if (!impl_ || !host.device() || !host.queue() || !target) return false;
  if (input_count < impl_->texture_count) return false;
  if (impl_->mesh && (!opts.mesh_corners || opts.mesh_count < 3)) return true;

  WGPUDevice dev = host.device();
  const DawnBlend blend = opts.blend_override >= 0
                              ? static_cast<DawnBlend>(opts.blend_override)
                              : impl_->default_blend;
  const WGPUTextureFormat target_fmt = wgpuTextureGetFormat(target);
  WGPURenderPipeline pipe = impl_->pipeline_for(dev, target_fmt, blend);
  if (!pipe) return false;

  if (impl_->uniform_buf && opts.uniform_data && opts.uniform_bytes > 0) {
    if (opts.uniform_bytes >= impl_->uniform_bytes) {
      wgpuQueueWriteBuffer(host.queue(), impl_->uniform_buf, 0,
                           opts.uniform_data, impl_->uniform_bytes);
    } else if (impl_->uniform_bytes <= 1024u) {
      uint8_t padded[1024];
      std::memcpy(padded, opts.uniform_data, opts.uniform_bytes);
      std::memset(padded + opts.uniform_bytes, 0,
                  impl_->uniform_bytes - opts.uniform_bytes);
      wgpuQueueWriteBuffer(host.queue(), impl_->uniform_buf, 0, padded,
                           impl_->uniform_bytes);
    } else {
      std::vector<uint8_t> padded(impl_->uniform_bytes, 0);
      std::memcpy(padded.data(), opts.uniform_data, opts.uniform_bytes);
      wgpuQueueWriteBuffer(host.queue(), impl_->uniform_buf, 0, padded.data(),
                           padded.size());
    }
  }

  if (impl_->mesh) {
    const uint32_t need = opts.mesh_count;
    if (need > impl_->mesh_room) {
      if (impl_->mesh_vb) wgpuBufferRelease(impl_->mesh_vb);
      uint32_t room = std::max(impl_->mesh_room, 64u);
      while (room < need) room *= 2;
      impl_->mesh_room = room;
      WGPUBufferDescriptor vbd{};
      vbd.size = (uint64_t)room * kMeshCornerFloats * sizeof(float);
      vbd.usage = WGPUBufferUsage_Vertex | WGPUBufferUsage_CopyDst;
      impl_->mesh_vb = wgpuDeviceCreateBuffer(dev, &vbd);
    }
    wgpuQueueWriteBuffer(host.queue(), impl_->mesh_vb, 0, opts.mesh_corners,
                         (size_t)need * kMeshCornerFloats * sizeof(float));
  }

  const int n_tex = impl_->texture_count;
  for (int i = 0; i < n_tex; ++i)
    if (!inputs || !inputs[i]) return false;

  const uint64_t cur_gen = host.texture_gen();
  if (impl_->cached_tex_gen != cur_gen) impl_->purge_caches(cur_gen);

  const int smode = std::clamp(opts.sampler_mode, 0, 3);
  WGPUBindGroup bg = nullptr;
  bool owns_bg = false;
  std::vector<WGPUTextureView> transient_views;

  if (n_tex <= kMaxInlineInputs) {
    for (auto& entry : impl_->bg_cache) {
      if (!entry.bg || entry.count != n_tex || entry.sampler_mode != smode)
        continue;
      bool match = true;
      for (int i = 0; i < n_tex; ++i) {
        if (entry.textures[(size_t)i] != inputs[i]) {
          match = false;
          break;
        }
      }
      if (match) {
        entry.lru_tick = ++impl_->cache_tick;
        bg = entry.bg;
        break;
      }
    }
    if (!bg) {
      auto* victim = &impl_->bg_cache[0];
      for (auto& entry : impl_->bg_cache) {
        if (!entry.bg) {
          victim = &entry;
          break;
        }
        if (entry.lru_tick < victim->lru_tick) victim = &entry;
      }
      victim->reset();

      WGPUBindGroupEntry bg_entries[kMaxInlineInputs * 2 + 1]{};
      size_t entry_count = 0;
      for (int i = 0; i < n_tex; ++i) {
        const bool is_depth = ((impl_->depth_mask >> i) & 1u) != 0;
        const bool is_layered = ((impl_->layered_mask >> i) & 1u) != 0;
        WGPUTextureView view =
            create_input_view(inputs[i], is_depth, is_layered);
        victim->textures[(size_t)i] = inputs[i];
        victim->views[(size_t)i] = view;
        victim->count = i + 1;

        WGPUBindGroupEntry& te = bg_entries[entry_count++];
        te.binding = (uint32_t)(i * 2);
        te.textureView = view;

        WGPUBindGroupEntry& se = bg_entries[entry_count++];
        se.binding = (uint32_t)(i * 2 + 1);
        se.sampler = is_depth ? impl_->depth_sampler : impl_->samplers[smode];
      }
      if (impl_->uniform_buf) {
        WGPUBindGroupEntry& ue = bg_entries[entry_count++];
        ue.binding = (uint32_t)(n_tex * 2);
        ue.buffer = impl_->uniform_buf;
        ue.offset = 0;
        ue.size = impl_->uniform_bytes;
      }
      WGPUBindGroupDescriptor bgd{};
      bgd.layout = impl_->bgl;
      bgd.entryCount = entry_count;
      bgd.entries = bg_entries;
      victim->bg = wgpuDeviceCreateBindGroup(dev, &bgd);
      victim->sampler_mode = smode;
      victim->lru_tick = ++impl_->cache_tick;
      bg = victim->bg;
    }
  } else {
    owns_bg = true;
    transient_views.reserve((size_t)n_tex);
    std::vector<WGPUBindGroupEntry> bg_entries;
    bg_entries.reserve((size_t)n_tex * 2 + 1);
    for (int i = 0; i < n_tex; ++i) {
      const bool is_depth = ((impl_->depth_mask >> i) & 1u) != 0;
      const bool is_layered = ((impl_->layered_mask >> i) & 1u) != 0;
      WGPUTextureView view = create_input_view(inputs[i], is_depth, is_layered);
      transient_views.push_back(view);

      WGPUBindGroupEntry te{};
      te.binding = (uint32_t)(i * 2);
      te.textureView = view;
      bg_entries.push_back(te);

      WGPUBindGroupEntry se{};
      se.binding = (uint32_t)(i * 2 + 1);
      se.sampler = is_depth ? impl_->depth_sampler : impl_->samplers[smode];
      bg_entries.push_back(se);
    }
    if (impl_->uniform_buf) {
      WGPUBindGroupEntry ue{};
      ue.binding = (uint32_t)(n_tex * 2);
      ue.buffer = impl_->uniform_buf;
      ue.offset = 0;
      ue.size = impl_->uniform_bytes;
      bg_entries.push_back(ue);
    }
    WGPUBindGroupDescriptor bgd{};
    bgd.layout = impl_->bgl;
    bgd.entryCount = bg_entries.size();
    bgd.entries = bg_entries.data();
    bg = wgpuDeviceCreateBindGroup(dev, &bgd);
  }

  WGPUTextureView target_view = nullptr;
  for (auto& te : impl_->target_cache) {
    if (te.view && te.target == target && te.layer == opts.target_layer) {
      te.lru_tick = ++impl_->cache_tick;
      target_view = te.view;
      break;
    }
  }
  if (!target_view) {
    auto* victim = &impl_->target_cache[0];
    for (auto& te : impl_->target_cache) {
      if (!te.view) {
        victim = &te;
        break;
      }
      if (te.lru_tick < victim->lru_tick) victim = &te;
    }
    victim->reset();
    victim->view = create_target_view(target, target_fmt, opts.target_layer);
    victim->target = target;
    victim->layer = opts.target_layer;
    victim->lru_tick = ++impl_->cache_tick;
    target_view = victim->view;
  }

  WGPURenderPassColorAttachment ca{};
  ca.view = target_view;
  ca.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
  ca.loadOp =
      opts.clear_target && blend == DawnBlend::Replace ? WGPULoadOp_Clear
                                                       : WGPULoadOp_Load;
  ca.storeOp = WGPUStoreOp_Store;
  ca.clearValue = {0.0, 0.0, 0.0, 0.0};

  WGPURenderPassDescriptor rpd{};
  rpd.colorAttachmentCount = 1;
  rpd.colorAttachments = &ca;

  WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(dev, nullptr);
  WGPURenderPassEncoder pass = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
  wgpuRenderPassEncoderSetPipeline(pass, pipe);
  if (opts.viewport && opts.viewport[2] > 0 && opts.viewport[3] > 0) {
    const float tw = (float)wgpuTextureGetWidth(target);
    const float th = (float)wgpuTextureGetHeight(target);
    const float vx = std::max(0.f, std::min(tw, (float)opts.viewport[0]));
    const float vy = std::max(0.f, std::min(th, (float)opts.viewport[1]));
    const float vw = std::max(0.f, std::min(tw - vx, (float)opts.viewport[2]));
    const float vh = std::max(0.f, std::min(th - vy, (float)opts.viewport[3]));
    if (vw > 0.f && vh > 0.f) {
      wgpuRenderPassEncoderSetViewport(pass, vx, vy, vw, vh, 0.f, 1.f);
    }
  }
  wgpuRenderPassEncoderSetBindGroup(pass, 0, bg, 0, nullptr);
  if (impl_->mesh) {
    wgpuRenderPassEncoderSetVertexBuffer(
        pass, 0, impl_->mesh_vb, 0,
        (uint64_t)opts.mesh_count * kMeshCornerFloats * sizeof(float));
    wgpuRenderPassEncoderDraw(pass, opts.mesh_count, 1, 0, 0);
  } else {
    wgpuRenderPassEncoderDraw(pass, 3, 1, opts.flip_y ? 3u : 0u, 0);
  }
  wgpuRenderPassEncoderEnd(pass);
  wgpuRenderPassEncoderRelease(pass);

  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(host.queue(), 1, &cmd);

  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);
  if (owns_bg) {
    wgpuBindGroupRelease(bg);
    for (WGPUTextureView v : transient_views) wgpuTextureViewRelease(v);
  }
  return true;
}

bool DawnPass::draw(const DawnHost& host, WGPUTexture const* inputs,
                    int input_count, WGPUTexture target,
                    const void* uniform_data, uint32_t uniform_bytes,
                    bool clear_target, bool flip_y,
                    const int viewport[4]) const {
  DawnDrawOptions opts{};
  opts.uniform_data = uniform_data;
  opts.uniform_bytes = uniform_bytes;
  opts.clear_target = clear_target;
  opts.flip_y = flip_y;
  opts.viewport = viewport;
  return draw_ex(host, inputs, input_count, target, opts);
}

bool DawnPass::draw_shared(const DawnHost& host, SharedImage* const* inputs,
                           int input_count, SharedImage& target,
                           const void* uniform_data, uint32_t uniform_bytes,
                           bool clear_target, SharedImageOrigin out_origin,
                           const int viewport[4]) const {
  if (!impl_ || input_count < impl_->texture_count) return false;
  WGPUTexture inline_texs[kMaxInlineInputs]{};
  std::vector<WGPUTexture> heap_texs;
  WGPUTexture* in_texs = inline_texs;
  if (input_count > kMaxInlineInputs) {
    heap_texs.assign((size_t)input_count, nullptr);
    in_texs = heap_texs.data();
  }
  SharedImageOrigin in_origin = SharedImageOrigin::TopLeft;
  for (int i = 0; i < input_count; ++i) {
    if (!inputs || !inputs[i]) return false;
    in_texs[i] = inputs[i]->begin_dawn(true);
    if (!in_texs[i]) return false;
    if (i == 0) in_origin = inputs[i]->origin();
  }
  WGPUTexture out_tex = target.begin_dawn(!clear_target);
  if (!out_tex) return false;
  const bool flip_y = (input_count > 0 && in_origin != out_origin);
  const bool ok = draw(host, in_texs, input_count, out_tex, uniform_data,
                       uniform_bytes, clear_target, flip_y, viewport);
  target.set_origin(out_origin);
  if (ok) target.set_cleared(true);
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
  WGPUShaderModule fs = host.create_validated_shader_module(
      kDepthCompositeFragmentWgsl, "depth_comp_fs", error);
  if (!fs) return nullptr;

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

  WGPUShaderModule vs = host.fullscreen_vertex_shader();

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
  wgpuShaderModuleRelease(fs);
  if (!impl->pipe) {
    if (error) *error = "Failed to create DawnDepthCompositor pipeline";
    return nullptr;
  }

  impl->sampler = host.standard_sampler(0);
  if (impl->sampler) wgpuSamplerAddRef(impl->sampler);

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
