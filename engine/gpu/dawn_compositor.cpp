// Implements DawnCompositor on top of DawnPass without Filament dependencies.
#include "gpu/dawn_compositor.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "base/runtime_errors.h"

namespace motolii {
namespace {

constexpr float kMinClipW = 1e-4f;
struct BgUniforms { float clearColor[4]; float params[4]; };
struct LayerUniforms {
  float uvRect[4], crop[4], tint[4], info[4], modes[4];
  float filmRule[16];
  float chromaKey[4];
  float keyParams[4];
};
struct ClipVert { float x, y, w, u, v; };

constexpr const char* kBgWgsl = R"(
@group(0) @binding(0) var bgTex: texture_2d<f32>;
@group(0) @binding(1) var bgSmp: sampler;
struct BgU { clearColor: vec4f, params: vec4f };
@group(0) @binding(2) var<uniform> u: BgU;
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let bg = textureSample(bgTex, bgSmp, uv);
  if (u.params.x < 0.5) { return u.clearColor; }
  return select(bg, bg + u.clearColor * (1.0 - bg.a), u.params.y > 0.5);
}
)";

constexpr const char* kLayerWgsl = R"(
@group(0) @binding(0) var colorTex: texture_2d<f32>;
@group(0) @binding(1) var colorSmp: sampler;
@group(0) @binding(2) var matteTex: texture_2d<f32>;
@group(0) @binding(3) var matteSmp: sampler;
@group(0) @binding(4) var dstTex: texture_2d<f32>;
@group(0) @binding(5) var dstSmp: sampler;
@group(0) @binding(6) var chromaTex: texture_2d<f32>;
@group(0) @binding(7) var chromaSmp: sampler;
struct LayerU {
  uvRect: vec4f, crop: vec4f, tint: vec4f, info: vec4f, modes: vec4f,
  filmRule: mat4x4f, chromaKey: vec4f, keyParams: vec4f,
};
@group(0) @binding(8) var<uniform> u: LayerU;

fn video_hue(col: vec3f) -> vec2f {
  return vec2f(dot(col, vec3f(-0.1146, -0.3854, 0.5)),
               dot(col, vec3f(0.5, -0.4542, -0.0458)));
}

fn lin_to_srgb(c: vec3f) -> vec3f {
  let cl = max(c, vec3f(0.0));
  return select(1.055 * pow(cl, vec3f(1.0 / 2.4)) - 0.055, cl * 12.92, cl <= vec3f(0.0031308));
}

fn blend_ch(cb: f32, cs: f32, mode: i32) -> f32 {
  switch mode {
    case 1: { return cb * cs; }
    case 2: { return cb + cs - cb * cs; }
    case 3: { return select(1.0 - 2.0 * (1.0 - cb) * (1.0 - cs), 2.0 * cb * cs, cb <= 0.5); }
    case 4: { return min(cb, cs); }
    case 5: { return max(cb, cs); }
    case 6: { return select(min(1.0, cb / max(1.0 - cs, 1e-5)), select(0.0, 1.0, cb > 0.0), cb <= 0.0 || cs >= 1.0); }
    case 7: { return select(1.0 - min(1.0, (1.0 - cb) / max(cs, 1e-5)), select(1.0, 0.0, cb < 1.0), cb >= 1.0 || cs <= 0.0); }
    case 8: { return select(1.0 - 2.0 * (1.0 - cb) * (1.0 - cs), 2.0 * cb * cs, cs <= 0.5); }
    case 9: {
      let d = select(sqrt(max(cb, 0.0)), ((16.0 * cb - 12.0) * cb + 4.0) * cb, cb <= 0.25);
      return select(cb + (2.0 * cs - 1.0) * (d - cb), cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb), cs <= 0.5);
    }
    case 10: { return abs(cb - cs); }
    case 11: { return cb + cs - 2.0 * cb * cs; }
    case 13: { return max(cb - cs, 0.0); }
    default: { return cs; }
  }
}

@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f,
                  @location(1) colour: vec4f) -> @location(0) vec4f {
  let qv = select(uv.y, 1.0 - uv.y, u.info.z > 0.5);
  let texUv = vec2f(mix(u.uvRect.x, u.uvRect.z, uv.x), mix(u.uvRect.y, u.uvRect.w, qv));
  let screenUv = pos.xy / max(u.info.xy, vec2f(1.0));
  var c = textureSample(colorTex, colorSmp, texUv);
  let chr = textureSample(chromaTex, chromaSmp, texUv);
  let m = textureSample(matteTex, matteSmp, screenUv);
  let d = textureSample(dstTex, dstSmp, screenUv);
  if ((u.crop.x > 0.0 && uv.x < u.crop.x) || (u.crop.z > 0.0 && uv.x > 1.0 - u.crop.z) ||
      (u.crop.y > 0.0 && uv.y < u.crop.y) || (u.crop.w > 0.0 && uv.y > 1.0 - u.crop.w)) {
    discard;
  }
  if (u.keyParams.z > 0.5 || u.chromaKey.a > 0.0 || u.info.w > 0.5 || u.keyParams.w > 0.5) {
    var rgb = vec3f(0.0);
    var alpha = c.a;
    if (u.keyParams.z > 0.5) {
      rgb = clamp((u.filmRule * vec4f(c.r, chr.r, chr.g, 1.0)).rgb, vec3f(0.0), vec3f(1.0));
      alpha = 1.0;
    } else if (u.info.w > 0.5) {
      rgb = c.rgb;
    } else {
      rgb = select(vec3f(0.0), min(c.rgb / max(c.a, 1e-4), vec3f(1.0)), c.a > 1e-4);
    }
    if (u.keyParams.w > 0.5) {
      rgb = clamp(lin_to_srgb(rgb), vec3f(0.0), vec3f(1.0));
    }
    if (u.chromaKey.a > 0.0) {
      let key = u.chromaKey;
      let beyond = distance(video_hue(rgb), video_hue(key.rgb)) - key.a;
      let spilt = 1.0 - smoothstep(0.5, 1.0, beyond / max(u.keyParams.y, 1e-4));
      let ofMask = step(vec3f(max(key.r, max(key.g, key.b)) - 1e-3), key.rgb);
      let nextCh = max(max(rgb.r * (1.0 - ofMask.r), rgb.g * (1.0 - ofMask.g)), rgb.b * (1.0 - ofMask.b));
      rgb = mix(rgb, min(rgb, mix(rgb, vec3f(nextCh), ofMask)), spilt);
      let kept = clamp(beyond / max(u.keyParams.x, 1e-4), 0.0, 1.0);
      if (kept * alpha < 0.004) { discard; }
      c = vec4f(rgb * alpha, kept * alpha);
    } else {
      c = vec4f(rgb * alpha, alpha);
    }
  }
  var s = c * u.tint * colour;
  let mm = i32(round(u.modes.y));
  if (mm != 0) {
    let luma = clamp(dot(m.rgb, vec3f(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
    let mask = select(select(select(1.0 - luma, luma, mm == 3), 1.0 - m.a, mm == 2), m.a, mm == 1);
    s = s * mask;
  }
  let bm = i32(round(u.modes.x));
  if (bm == 0 || bm == 12) { return s; }
  let cs = clamp(select(vec3f(0.0), s.rgb / max(s.a, 1e-5), s.a > 1e-5), vec3f(0.0), vec3f(1.0));
  let cb = clamp(select(vec3f(0.0), d.rgb / max(d.a, 1e-5), d.a > 1e-5), vec3f(0.0), vec3f(1.0));
  let b = vec3f(blend_ch(cb.r, cs.r, bm), blend_ch(cb.g, cs.g, bm), blend_ch(cb.b, cs.b, bm));
  return vec4f(s.rgb * (1.0 - d.a) + d.rgb * (1.0 - s.a) + s.a * d.a * b, s.a + d.a * (1.0 - s.a));
}
)";

uint32_t build_quad_mesh(const DawnLayerQuad& layer, float out_verts[90]) {
  const float hx = layer.halfSize[0], hy = layer.halfSize[1];
  if (std::fabs(hx) < 1e-7f || std::fabs(hy) < 1e-7f) return 0;
  const float* m = layer.mvp;
  const float local[4][4] = {
      {-hx, +hy, 0.f, 0.f}, {+hx, +hy, 1.f, 0.f},
      {+hx, -hy, 1.f, 1.f}, {-hx, -hy, 0.f, 1.f},
  };
  ClipVert in[4], poly[5];
  const uint8_t turns = layer.uvQuarterTurns & 3u;
  for (int i = 0; i < 4; ++i) {
    const float lx = local[i][0], ly = local[i][1];
    const float u0 = local[i][2], v0 = local[i][3];
    float u = u0, v = v0;
    if (turns == 1u) { u = v0; v = 1.f - u0; }
    else if (turns == 2u) { u = 1.f - u0; v = 1.f - v0; }
    else if (turns == 3u) { u = 1.f - v0; v = u0; }
    in[i] = {m[0] * lx + m[4] * ly + m[12], m[1] * lx + m[5] * ly + m[13],
             m[3] * lx + m[7] * ly + m[15], u, v};
    if (!std::isfinite(in[i].x) || !std::isfinite(in[i].y) || !std::isfinite(in[i].w))
      return 0;
  }
  uint32_t n = 0;
  for (int i = 0; i < 4; ++i) {
    const ClipVert &a = in[i], &b = in[(i + 1) & 3];
    const bool a_in = a.w >= kMinClipW, b_in = b.w >= kMinClipW;
    if (a_in && b_in) {
      poly[n++] = b;
    } else if (a_in != b_in) {
      const float t = (kMinClipW - a.w) / (b.w - a.w);
      poly[n++] = {a.x + t * (b.x - a.x), a.y + t * (b.y - a.y), kMinClipW,
                   a.u + t * (b.u - a.u), a.v + t * (b.v - a.v)};
      if (b_in) poly[n++] = b;
    }
  }
  if (n < 3) return 0;
  uint32_t vcount = 0;
  auto emit = [&](const ClipVert& v) {
    float* dst = out_verts + (size_t)(vcount++) * DawnPass::kMeshCornerFloats;
    // z = 0.5*w keeps painter-ordered 2.5D quads inside WebGPU's [0, w] clip volume.
    dst[0] = v.x; dst[1] = v.y; dst[2] = 0.5f * v.w; dst[3] = v.w;
    dst[4] = 1.f; dst[5] = 1.f; dst[6] = 1.f; dst[7] = 1.f;
    dst[8] = v.u; dst[9] = v.v;
  };
  for (uint32_t i = 1; i + 1 < n; ++i) { emit(poly[0]); emit(poly[i]); emit(poly[i + 1]); }
  return vcount;
}

WGPUTexture make_solid_1x1(const DawnHost& host, const uint8_t rgba[4], const char* label) {
  WGPUTexture tex = host.create_texture(
      1, 1, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst, label);
  if (!tex) return nullptr;
  WGPUTexelCopyTextureInfo dst{}; dst.texture = tex;
  WGPUTexelCopyBufferLayout layout{}; layout.bytesPerRow = 4; layout.rowsPerImage = 1;
  const WGPUExtent3D ext{1, 1, 1};
  wgpuQueueWriteTexture(host.queue(), &dst, rgba, 4, &layout, &ext);
  return tex;
}

bool copy_target_to_scratch(const DawnHost& host, WGPUTexture target, WGPUTexture scratch,
                            uint32_t w, uint32_t h, const DawnPass& bg_pass) {
  const WGPUTextureUsage usage = wgpuTextureGetUsage(target);
  if ((usage & WGPUTextureUsage_CopySrc) != 0) {
    WGPUCommandEncoder enc = wgpuDeviceCreateCommandEncoder(host.device(), nullptr);
    if (!enc) return false;
    WGPUTexelCopyTextureInfo src{}, dst{}; src.texture = target; dst.texture = scratch;
    const WGPUExtent3D ext{w, h, 1};
    wgpuCommandEncoderCopyTextureToTexture(enc, &src, &dst, &ext);
    WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
    wgpuCommandEncoderRelease(enc);
    if (!cmd) return false;
    wgpuQueueSubmit(host.queue(), 1, &cmd);
    wgpuCommandBufferRelease(cmd);
    return true;
  }
  if ((usage & WGPUTextureUsage_TextureBinding) == 0) return false;
  const BgUniforms u{{0.f, 0.f, 0.f, 0.f}, {1.f, 0.f, 0.f, 0.f}};
  DawnDrawOptions opts{};
  opts.uniform_data = &u; opts.uniform_bytes = sizeof(u);
  opts.blend_override = (int)DawnBlend::Replace;
  return bg_pass.draw_ex(host, &target, 1, scratch, opts);
}

}  // namespace

DawnCompositor::~DawnCompositor() = default;

bool DawnCompositor::ensure_ready(const DawnHost& host) {
  if (host_ == &host && bg_pass_ && layer_pass_ && white_tex_ && clear_tex_) return true;
  layer_pass_.reset(); bg_pass_.reset(); scratch_tex_.reset();
  scratch_w_ = scratch_h_ = 0; scratch_fmt_ = WGPUTextureFormat_Undefined;
  host_ = &host;

  const uint8_t white[4] = {255, 255, 255, 255}, clear[4] = {0, 0, 0, 0};
  white_tex_.reset(make_solid_1x1(host, white, "compositor_white"), &host);
  clear_tex_.reset(make_solid_1x1(host, clear, "compositor_clear"), &host);
  if (!white_tex_ || !clear_tex_) return false;

  std::string err;
  bg_pass_ = DawnPass::create(host, "compositor_bg", kBgWgsl, 1, sizeof(BgUniforms), {}, &err);
  if (!bg_pass_) { report_runtime_error("dawn", "DawnCompositor bg pass: " + err); return false; }
  DawnPassOptions lopts{};
  lopts.mesh = true;
  lopts.default_blend = DawnBlend::AlphaOver;
  lopts.plane0_mask = 1u << 0;
  lopts.plane1_mask = 1u << 3;
  layer_pass_ = DawnPass::create(host, "compositor_layer", kLayerWgsl, 4,
                                 sizeof(LayerUniforms), lopts, &err);
  if (!layer_pass_) {
    report_runtime_error("dawn", "DawnCompositor layer pass: " + err);
    return false;
  }
  return true;
}

bool DawnCompositor::ensure_scratch(const DawnHost& host, uint32_t w, uint32_t h,
                                    WGPUTextureFormat fmt) {
  if (scratch_tex_ && scratch_w_ == w && scratch_h_ == h && scratch_fmt_ == fmt) return true;
  WGPUTexture tex = host.create_texture(
      w, h, fmt,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
      "compositor_scratch");
  if (!tex) return false;
  scratch_tex_.reset(tex, &host);
  scratch_w_ = w; scratch_h_ = h; scratch_fmt_ = fmt;
  return true;
}

bool DawnCompositor::compose(DawnHost& host, const DawnComposePass& pass) {
  if (!pass.target || !ensure_ready(host)) return false;
  const uint32_t tw = wgpuTextureGetWidth(pass.target), th = wgpuTextureGetHeight(pass.target);
  const uint32_t w = pass.width ? std::min(pass.width, tw) : tw;
  const uint32_t h = pass.height ? std::min(pass.height, th) : th;
  if (!w || !h) return false;
  const int vp[4] = {0, 0, (int)w, (int)h};
  const int* viewport = (w != tw || h != th) ? vp : nullptr;

  if (pass.clear || pass.background) {
    BgUniforms bu{{pass.clearColor[0], pass.clearColor[1], pass.clearColor[2], pass.clearColor[3]},
                  {pass.background ? 1.f : 0.f, pass.clear ? 1.f : 0.f, 0.f, 0.f}};
    WGPUTexture bg_in = pass.background ? pass.background : white_tex_.get();
    DawnDrawOptions dopts{};
    dopts.uniform_data = &bu; dopts.uniform_bytes = sizeof(bu);
    dopts.clear_target = pass.clear; dopts.viewport = viewport;
    dopts.blend_override = (int)(pass.clear ? DawnBlend::Replace : DawnBlend::AlphaOver);
    if (!bg_pass_->draw_ex(host, &bg_in, 1, pass.target, dopts)) return false;
  }
  if (!pass.layers || pass.layerCount == 0) return true;

  const WGPUTextureFormat target_fmt = wgpuTextureGetFormat(pass.target);
  float verts[9 * DawnPass::kMeshCornerFloats];
  for (size_t i = 0; i < pass.layerCount; ++i) {
    const DawnLayerQuad& layer = pass.layers[i];
    const uint32_t vcount = build_quad_mesh(layer, verts);
    if (vcount < 3) continue;

    const bool advanced = layer.blend != DawnBlendMode::Normal && layer.blend != DawnBlendMode::Add;
    WGPUTexture dst_backdrop = clear_tex_.get();
    if (advanced) {
      if (!ensure_scratch(host, w, h, target_fmt) ||
          !copy_target_to_scratch(host, pass.target, scratch_tex_.get(), w, h, *bg_pass_))
        return false;
      dst_backdrop = scratch_tex_.get();
    }

    LayerUniforms lu{};
    std::memcpy(lu.uvRect, layer.uvRect, sizeof(lu.uvRect));
    std::memcpy(lu.crop, layer.crop, sizeof(lu.crop));
    std::memcpy(lu.tint, layer.tint, sizeof(lu.tint));
    lu.info[0] = (float)w; lu.info[1] = (float)h;
    lu.info[2] = layer.flipY ? 1.f : 0.f; lu.info[3] = layer.straightAlpha ? 1.f : 0.f;
    lu.modes[0] = (float)(int32_t)layer.blend; lu.modes[1] = (float)(int32_t)layer.matteMode;
    std::memcpy(lu.filmRule, layer.filmRule, sizeof(lu.filmRule));
    std::memcpy(lu.chromaKey, layer.chromaKey, sizeof(lu.chromaKey));
    lu.keyParams[0] = layer.keySoft[0];
    lu.keyParams[1] = layer.keySoft[1];
    lu.keyParams[2] = layer.nv12 ? 1.f : 0.f;
    lu.keyParams[3] = layer.linearInput ? 1.f : 0.f;

    WGPUTexture chroma_in =
        layer.chroma
            ? layer.chroma
            : (layer.nv12 && layer.color ? layer.color : white_tex_.get());
    WGPUTexture inputs[4] = {
        layer.color ? layer.color : white_tex_.get(),
        layer.matte ? layer.matte : clear_tex_.get(),
        dst_backdrop,
        chroma_in,
    };
    DawnDrawOptions dopts{};
    dopts.uniform_data = &lu; dopts.uniform_bytes = sizeof(lu);
    dopts.clear_target = false; dopts.viewport = viewport;
    dopts.sampler_mode = layer.linearFilter ? 0 : 1;
    dopts.mesh_corners = verts; dopts.mesh_count = vcount;
    dopts.blend_override = (int)(advanced ? DawnBlend::Replace
                                 : layer.blend == DawnBlendMode::Add ? DawnBlend::Add
                                                                     : DawnBlend::AlphaOver);
    if (!layer_pass_->draw_ex(host, inputs, 4, pass.target, dopts)) return false;
  }
  return true;
}

bool DawnCompositor::render_matte(DawnHost& host, WGPUTexture matteOut, uint32_t width,
                                  uint32_t height, const DawnLayerQuad* sources, size_t count) {
  DawnComposePass pass{};
  pass.target = matteOut; pass.width = width; pass.height = height;
  pass.clear = true; pass.layers = sources; pass.layerCount = count;
  return compose(host, pass);
}

}  // namespace motolii
