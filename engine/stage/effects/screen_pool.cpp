// Stage-wide shared compiled shaders and transient GPU render-target pool.
#include "stage/effects/screen_pool.h"

#include <math/half.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

#include "community/isf/wgsl_frontend.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_compute.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::Texture;
namespace math = filament::math;

namespace {

constexpr const char* kTex0Header =
    "@group(0) @binding(0) var source: texture_2d<f32>;\n"
    "@group(0) @binding(1) var near: sampler;\n";

constexpr const char* kFragMain =
    "@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) "
    "-> @location(0) vec4f {\n";

constexpr const char* kToSrgbFn =
    "fn to_srgb(c: vec3f) -> vec3f { return select(1.055 * pow(c, vec3f(1.0 / "
    "2.4)) - 0.055, c * 12.92, c <= vec3f(0.0031308)); }\n";

constexpr const char* kToLinFn =
    "fn to_lin(c: vec3f) -> vec3f { return select(pow((c + 0.055) / 1.055, "
    "vec3f(2.4)), c / 12.92, c <= vec3f(0.04045)); }\n";

// Adaptive box-filter downsample on minification so mipmap-less targets never alias.
constexpr const char* kBoxSampleFn = R"(
fn sample_box(uv: vec2f) -> vec4f {
  let dx = dpdx(uv); let dy = dpdy(uv);
  let foot = max(abs(dx) + abs(dy), vec2f(0.0)) * vec2f(textureDimensions(source, 0));
  let scale = max(foot.x, foot.y);
  if (scale <= 1.25) { return textureSampleLevel(source, near, uv, 0.0); }
  let taps = clamp(i32(ceil(scale * 0.5)), 2, 4);
  let inv = 1.0 / f32(taps);
  var sum = vec4f(0.0);
  for (var j = 0; j < taps; j = j + 1) {
    let oy = (f32(j) + 0.5) * inv - 0.5;
    for (var i = 0; i < taps; i = i + 1) {
      sum += textureSampleLevel(source, near, uv + dx * ((f32(i) + 0.5) * inv - 0.5) + dy * oy, 0.0);
    }
  }
  return sum * (inv * inv);
}
)";

// Projects screen UV through a 3x3 homography; returns (u, v, valid).
constexpr const char* kProjectUvFn = R"(
fn project_uv(uv: vec2f, h0: vec3f, h1: vec3f, h2: vec3f) -> vec3f {
  let ndc = vec3f(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0);
  let w = dot(h2, ndc);
  if (abs(w) <= 1e-6) { return vec3f(0.0); }
  let p = vec2f((dot(h0, ndc) / w) * 0.5 + 0.5, 0.5 - (dot(h1, ndc) / w) * 0.5);
  let ok = select(0.0, 1.0, p.x >= 0.0 && p.x <= 1.0 && p.y >= 0.0 && p.y <= 1.0);
  return vec3f(p, ok);
}
)";

uint64_t size_key(uint32_t w, uint32_t h) {
  return (uint64_t(w) << 32) | uint64_t(h);
}

template <typename BuildCode>
DawnPass* ensure_pass(Stage& s, std::unique_ptr<DawnPass>& slot,
                      const char* name, int texCount, uint32_t uniformBytes,
                      BuildCode&& buildCode, DawnPassOptions opts = {},
                      bool logErr = false) {
  if (slot || !s.dawn) return slot.get();
  const std::string code = buildCode();
  std::string why;
  slot = DawnPass::create(*s.dawn, name, code.c_str(), texCount, uniformBytes,
                          opts, logErr ? &why : nullptr);
  if (!slot && logErr)
    std::fprintf(stderr, "%s compile failed: %s\n", name, why.c_str());
  return slot.get();
}

template <typename List, typename Destroy>
void evict_idle(List& list, uint64_t cutoff, Destroy&& destroy) {
  for (auto it = list.begin(); it != list.end();) {
    if (!it->inUse && it->lastUsedFrame < cutoff) {
      destroy(*it);
      it = list.erase(it);
    } else {
      ++it;
    }
  }
}

bool draw_shared_one(Stage& s, DawnPass* pass, SharedImage& src,
                     SharedImage& dst, SharedImageOrigin out_origin,
                     const int viewport[4], bool clearDst) {
  if (!s.dawn || !pass) return false;
  SharedImage* in[1] = {&src};
  return pass->draw_shared(*s.dawn, in, 1, dst, nullptr, 0, clearDst,
                           out_origin, viewport);
}

WGPUTexture create_r16f_texture(DawnHost& dawn, uint32_t w, uint32_t h,
                                const char* label) {
  return dawn.create_texture(
      w, h, WGPUTextureFormat_R16Float,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst, label);
}

bool ensure_slot_filament(Stage& s, PooledLayerSlot& slot, bool withDepth) {
  if (!s.engine || !slot.shared) return false;
  if (!slot.tex) {
    WGPUTexture wgpuTex = slot.shared->begin_dawn();
    if (!wgpuTex) return false;
    slot.tex = stage_import_texture(
        s, wgpuTex,
        slot.hdr ? StageTexFormat::Rgba16f : StageTexFormat::Rgba8,
        (uint32_t)StageTexUsage::ColorAttachment |
            (uint32_t)StageTexUsage::Sampleable |
            (uint32_t)StageTexUsage::BlitSrc);
  }
  if (!slot.tex) return false;
  if (!slot.colorTarget) slot.colorTarget = stage_make_rt(s, slot.tex);
  if (!slot.colorTarget) return false;
  if (withDepth && !slot.depthTarget) {
    Texture* depth = screen_pool_depth(s, slot.w, slot.h);
    if (!depth) return false;
    slot.depthTarget = stage_make_rt(s, slot.tex, depth);
    if (!slot.depthTarget) return false;
    slot.withDepth = true;
  }
  return true;
}

void destroy_layer_slot(Stage& s, PooledLayerSlot& slot) {
  const bool hadFilament = slot.tex || slot.colorTarget || slot.depthTarget;
  stage_destroy_rt(s, slot.depthTarget);
  stage_destroy_rt(s, slot.colorTarget);
  stage_destroy_texture(s, slot.tex);
  if (slot.shared) {
    // Wait for FEngine::loop to execute destroyTexture before releasing SharedImage.
    if (hadFilament) filament_sync_submit(s);
    slot.shared.reset();
    if (s.dawn) s.dawn->bump_texture_gen();
  }
  slot = PooledLayerSlot{};
}

void destroy_target(Stage& s, PooledTarget& t) {
  release_wgpu_texture(s.dawn.get(), t.wgpu);
  t = PooledTarget{};
}

void upload_r16f_texture(Stage& s, WGPUTexture tex, const float* data,
                         uint32_t w, uint32_t h) {
  std::vector<math::half> halves(data, data + (size_t)w * h);
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = tex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = w * (uint32_t)sizeof(math::half);
  layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, halves.data(),
                        halves.size() * sizeof(math::half), &layout, &ext);
}

void clear_wgpu_texture(const DawnHost& dawn, WGPUTexture dst) {
  WGPUTextureView tv = wgpuTextureCreateView(dst, nullptr);
  if (!tv) return;
  WGPURenderPassColorAttachment ca{};
  ca.view = tv;
  ca.depthSlice = WGPU_DEPTH_SLICE_UNDEFINED;
  ca.loadOp = WGPULoadOp_Clear;
  ca.storeOp = WGPUStoreOp_Store;
  ca.clearValue = {0.0, 0.0, 0.0, 0.0};
  WGPURenderPassDescriptor rpd{};
  rpd.colorAttachmentCount = 1;
  rpd.colorAttachments = &ca;
  WGPUCommandEncoder enc =
      wgpuDeviceCreateCommandEncoder(dawn.device(), nullptr);
  WGPURenderPassEncoder rp = wgpuCommandEncoderBeginRenderPass(enc, &rpd);
  wgpuRenderPassEncoderEnd(rp);
  wgpuRenderPassEncoderRelease(rp);
  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(dawn.queue(), 1, &cmd);
  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);
  wgpuTextureViewRelease(tv);
}

void invalidate_fused_for(StageFxCache& cache, const std::string& file) {
  for (auto it = cache.fused.begin(); it != cache.fused.end();) {
    const auto& files = it->second.files;
    it = std::find(files.begin(), files.end(), file) != files.end()
             ? cache.fused.erase(it)
             : std::next(it);
  }
}

void compile_shared(Stage& s, SharedScreen& sh) {
  ScreenFx next;
  next.file = sh.file;
  std::string code;
  WgslAnalysis analysis;
  bool hasAnalysis = false;
  auto fail = [&] {
    if (!sh.pass && !sh.computeProg)
      sh.proto = std::move(next);
    else
      sh.proto.trouble = std::move(next.trouble);
  };
  if (!screen_read(next, code, &analysis, &hasAnalysis)) {
    std::fprintf(stderr, "%s\n", next.trouble.c_str());
    return fail();
  }
  if (next.isCompute) {
    auto prog = screen_compute_compile(s, next, code, next.trouble);
    if (!prog) {
      std::fprintf(stderr, "the compute effect %s is not taken: %s\n",
                   sh.file.c_str(), next.trouble.c_str());
      return fail();
    }
    sh.pass.reset();
    sh.computeProg = std::move(prog);
    next.fillsAlpha = true;
  } else {
    if (!s.dawn) return;
    DawnPassOptions opts{};
    opts.layered_mask = next.layered;
    opts.depth_mask = next.depthMask;
    auto built = DawnPass::create(*s.dawn, sh.file.c_str(), code.c_str(),
                                  next.textureCount, next.bytes, opts,
                                  &next.trouble);
    if (!built) {
      std::fprintf(stderr, "the effect %s is not taken: %s\n", sh.file.c_str(),
                   next.trouble.c_str());
      return fail();
    }
    sh.computeProg.reset();
    sh.pass = std::move(built);
    screen_analyze_pointwise(next, code, hasAnalysis ? &analysis : nullptr);
  }
  next.wgsl = std::move(code);
  sh.proto = std::move(next);
}

DawnPass* screen_shared_place_rect(Stage& s) {
  if (!s.dawn) return nullptr;
  return ensure_pass(s, screen_cache(s).placeRect, "place_rect", 1, 16, [] {
    return std::string(kTex0Header) + kBoxSampleFn +
           "struct PlaceRect { uvRect: vec4f };\n"
           "@group(0) @binding(2) var<uniform> u: PlaceRect;\n" +
           kFragMain +
           "  return sample_box(u.uvRect.xy + uv * u.uvRect.zw);\n}\n";
  });
}

}  // namespace

StageFxCache& screen_cache(Stage& s) {
  if (!s.fxCache) {
    s.fxCache = new StageFxCache;
    s.fxCacheDrop = screen_cache_off;
  }
  return *s.fxCache;
}

void screen_cache_off(Stage& s) {
  if (!s.fxCache) return;
  StageFxCache* cache = s.fxCache;
  s.fxCache = nullptr;
  cache->compiled.clear();
  cache->fused.clear();
  cache->workerScreens.clear();
  cache->flatBlit[0].reset(), cache->flatBlit[1].reset();
  cache->fxComposite.reset(), cache->backdropProject.reset();
  cache->meshMask.reset();
  const DawnHost* dawn = s.dawn.get();
  for (auto& [k, snd] : cache->sounds) release_wgpu_texture(dawn, snd.tex);
  release_wgpu_texture(dawn, cache->audioLink.tex);
  for (PooledTarget& t : cache->targets) destroy_target(s, t);
  for (PooledLayerSlot& slot : cache->layerSlots) destroy_layer_slot(s, slot);
  if (s.engine) {
    bool anyDepth = false;
    for (auto& [k, d] : cache->depths)
      if (d.first) stage_destroy_texture(s, d.first), anyDepth = true;
    if (anyDepth) filament_sync_submit(s);
  }
  for (auto& [k, d] : cache->depths) release_wgpu_texture(dawn, d.second);
  if (s.dawn) s.dawn->bump_texture_gen();
  s.place_fsr[0].reset(), s.place_fsr[1].reset();
  delete cache;
}

void screen_frame_begin(Stage& s) {
  StageFxCache& cache = screen_cache(s);
  if (cache.lastFrame == s.frameCount && s.frameCount != 0) return;
  cache.lastFrame = s.frameCount;
  // Evict pooled textures untouched for 180 frames (e.g. after panel resize).
  if (s.frameCount <= 180 || (s.frameCount % 60) != 0) return;
  const uint64_t cutoff = s.frameCount - 180;
  evict_idle(cache.layerSlots, cutoff,
             [&](PooledLayerSlot& slot) { destroy_layer_slot(s, slot); });
  evict_idle(cache.targets, cutoff,
             [&](PooledTarget& t) { destroy_target(s, t); });
  for (auto it = cache.depths.begin(); it != cache.depths.end();) {
    const uint64_t k = it->first;
    const bool used = std::any_of(
        cache.layerSlots.begin(), cache.layerSlots.end(),
        [k](const PooledLayerSlot& slot) {
          return slot.withDepth && size_key(slot.w, slot.h) == k;
        });
    if (used) {
      ++it;
      continue;
    }
    if (it->second.first) {
      stage_destroy_texture(s, it->second.first);
      filament_sync_submit(s);
    }
    release_wgpu_texture(s.dawn.get(), it->second.second);
    it = cache.depths.erase(it);
  }
}

SharedScreen& screen_shared(Stage& s, const std::string& file) {
  StageFxCache& cache = screen_cache(s);
  auto [it, added] = cache.compiled.try_emplace(file);
  SharedScreen& sh = it->second;
  if (added) {
    sh.file = file;
    sh.seen = files_changed();
    sh.stamp = screen_stamp(file);
    compile_shared(s, sh);
  } else if (sh.seen != files_changed()) {
    sh.seen = files_changed();
    if (const auto stamp = screen_stamp(file); stamp != sh.stamp) {
      sh.stamp = stamp;
      compile_shared(s, sh);
      invalidate_fused_for(cache, file);
    }
  }
  return sh;
}

DawnPass* screen_shared_copy(Stage& s) {
  if (!s.dawn) return nullptr;
  return ensure_pass(s, screen_cache(s).placeCopy, "place", 1, 0, [] {
    return std::string(kTex0Header) + kBoxSampleFn + kFragMain +
           "  return sample_box(uv);\n}\n";
  });
}

DawnPass* screen_shared_tone(Stage& s, bool toSrgb) {
  if (!s.dawn) return nullptr;
  return ensure_pass(
      s, screen_cache(s).placeTone[toSrgb ? 1 : 0],
      toSrgb ? "to sRGB" : "to linear", 1, 0, [toSrgb] {
        return std::string(kTex0Header) + (toSrgb ? kToSrgbFn : kToLinFn) +
               kFragMain +
               "  let p = textureSampleLevel(source, near, uv, 0.0);\n"
               "  if (p.a <= 0.0) { return vec4f(0.0); }\n"
               "  return vec4f(" +
               std::string(toSrgb ? "to_srgb" : "to_lin") +
               "(clamp(p.rgb / p.a, vec3f(0.0), vec3f(1.0))) * p.a, p.a);\n}\n";
      });
}

Texture* screen_pool_depth(Stage& s, uint32_t w, uint32_t h) {
  if (!s.dawn) return nullptr;
  auto& entry = screen_cache(s).depths[size_key(w, h)];
  if (!entry.first) {
    entry.second = s.dawn->create_texture(
        w, h, WGPUTextureFormat_Depth32Float,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
        "pool_depth");
    entry.first = stage_import_texture(
        s, entry.second, StageTexFormat::Depth32f,
        (uint32_t)StageTexUsage::DepthAttachment |
            (uint32_t)StageTexUsage::Sampleable);
  }
  return entry.first;
}

PooledLayerSlot* screen_pool_acquire_layer(Stage& s, uint32_t w, uint32_t h,
                                           bool withDepth, bool hdr,
                                           bool forFilament) {
  const bool needFilament = forFilament || withDepth;
  if (!s.dawn || (needFilament && !s.engine) || w == 0 || h == 0)
    return nullptr;
  StageFxCache& cache = screen_cache(s);
  for (PooledLayerSlot& slot : cache.layerSlots) {
    if (!slot.inUse && slot.w == w && slot.h == h && slot.hdr == hdr) {
      if (slot.shared) {
        slot.shared->set_origin(SharedImageOrigin::TopLeft);
        if (!slot.shared->begin_dawn(false)) continue;
      }
      if (needFilament && !ensure_slot_filament(s, slot, withDepth))
        return nullptr;
      slot.inUse = true;
      slot.lastUsedFrame = s.frameCount;
      return &slot;
    }
  }
  const SharedImageFormat fmt =
      hdr ? SharedImageFormat::RGBA16F : SharedImageFormat::BGRA8;
  auto shared = SharedImage::create(*s.dawn, w, h, fmt);
  if (!shared || !shared->begin_dawn(false)) return nullptr;
  PooledLayerSlot slot;
  slot.w = w, slot.h = h, slot.hdr = hdr, slot.inUse = true;
  slot.lastUsedFrame = s.frameCount;
  slot.shared = std::shared_ptr<SharedImage>(std::move(shared));
  if (needFilament && !ensure_slot_filament(s, slot, withDepth)) {
    destroy_layer_slot(s, slot);
    return nullptr;
  }
  cache.layerSlots.push_back(std::move(slot));
  return &cache.layerSlots.back();
}

bool screen_pool_ensure_filament(Stage& s, PooledLayerSlot& slot,
                                 bool withDepth) {
  return ensure_slot_filament(s, slot, withDepth);
}

void screen_pool_release_layer(Stage& s, PooledLayerSlot* slot) {
  if (!s.fxCache || !slot) return;
  slot->inUse = false;
  slot->lastUsedFrame = s.frameCount;
}

SharedImage* screen_pool_find_shared(Stage& s, WGPUTexture wtex) {
  if (!s.fxCache || !wtex) return nullptr;
  for (PooledLayerSlot& slot : s.fxCache->layerSlots)
    if (slot.wgpu() == wtex) return slot.shared.get();
  return nullptr;
}

bool screen_tone_shared(Stage& s, SharedImage& src, SharedImage& dst,
                        bool toSrgb, SharedImageOrigin out_origin) {
  return draw_shared_one(s, screen_shared_tone(s, toSrgb), src, dst, out_origin,
                         nullptr, true);
}

bool screen_copy_shared(Stage& s, SharedImage& src, SharedImage& dst,
                        SharedImageOrigin out_origin, const int viewport[4],
                        bool clearDst) {
  return draw_shared_one(s, screen_shared_copy(s), src, dst, out_origin,
                         viewport, clearDst);
}

bool screen_place_texture(Stage& s, WGPUTexture src, WGPUTexture dst, float x,
                          float y, float w, float h, bool clearDst,
                          bool flipY) {
  if (!s.dawn || !src || !dst || w <= 0.f || h <= 0.f) return false;
  const int tw = (int)wgpuTextureGetWidth(dst);
  const int th = (int)wgpuTextureGetHeight(dst);
  if (tw <= 0 || th <= 0) return false;
  const int cx0 = std::clamp((int)std::floor(x), 0, tw);
  const int cy0 = std::clamp((int)std::floor(y), 0, th);
  const int cx1 = std::clamp((int)std::ceil(x + w), 0, tw);
  const int cy1 = std::clamp((int)std::ceil(y + h), 0, th);
  if (cx1 <= cx0 || cy1 <= cy0) {
    if (clearDst) clear_wgpu_texture(*s.dawn, dst);
    return true;
  }
  DawnPass* pass = screen_shared_place_rect(s);
  if (!pass) return false;
  const float u0 = ((float)cx0 - x) / w, u1 = ((float)cx1 - x) / w;
  const float v0 = ((float)cy0 - y) / h, v1 = ((float)cy1 - y) / h;
  const float uvRect[4] = {u0, flipY ? (1.f - v0) : v0, u1 - u0,
                           flipY ? (v0 - v1) : (v1 - v0)};
  const int vp[4] = {cx0, cy0, cx1 - cx0, cy1 - cy0};
  // WebGPU LoadOp_Clear clears the full attachment regardless of viewport.
  return pass->draw(*s.dawn, &src, 1, dst, uvRect, sizeof uvRect, clearDst,
                    /*flip_y=*/false, vp);
}

bool screen_place_shared(Stage& s, SharedImage& src, SharedImage& dst,
                         SharedImageOrigin out_origin, float x, float y,
                         float w, float h, bool clearDst) {
  if (!s.dawn) return false;
  WGPUTexture srcTex = src.begin_dawn(false);
  WGPUTexture dstTex = dst.begin_dawn(clearDst);
  if (!srcTex || !dstTex) return false;
  const bool ok = screen_place_texture(s, srcTex, dstTex, x, y, w, h, clearDst,
                                       src.origin() != out_origin);
  if (ok) {
    dst.set_origin(out_origin);
    dst.set_cleared(true);
  }
  return ok;
}

PooledTarget* screen_pool_acquire_target(Stage& s, uint32_t w, uint32_t h,
                                         bool fine) {
  if (!s.dawn || w == 0 || h == 0) return nullptr;
  StageFxCache& cache = screen_cache(s);
  for (PooledTarget& t : cache.targets) {
    if (!t.inUse && t.w == w && t.h == h && t.fine == fine) {
      t.inUse = true;
      t.lastUsedFrame = s.frameCount;
      return &t;
    }
  }
  PooledTarget t;
  t.w = w, t.h = h, t.fine = fine, t.inUse = true;
  t.lastUsedFrame = s.frameCount;
  // Intermediate ISF targets are Dawn-only, so no Filament Texture wrapper is needed.
  t.wgpu = s.dawn->create_texture(
      w, h,
      fine ? WGPUTextureFormat_RGBA16Float : WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
          WGPUTextureUsage_CopySrc,
      "pool_target");
  cache.targets.push_back(t);
  return &cache.targets.back();
}

void screen_pool_release_target(Stage&, PooledTarget* t) {
  if (t) t->inUse = false;
}

WGPUTexture screen_pool_sound(Stage& s, const std::string& key, bool fft,
                              int wide,
                              const std::function<std::vector<float>()>& read) {
  if (!s.dawn) return nullptr;
  SharedSoundTex& entry = screen_cache(s).sounds[key];
  if (entry.tex && entry.frame == s.frameCount && s.frameCount != 0)
    return entry.tex;
  std::vector<float> v = read ? read() : std::vector<float>();
  if (v.empty()) v.assign((size_t)std::max(wide, 1), fft ? 0.f : 0.5f);
  if (entry.tex && entry.w != v.size()) s.dawn->release_texture(entry.tex);
  if (!entry.tex) {
    entry.w = (uint32_t)v.size();
    entry.tex = create_r16f_texture(*s.dawn, entry.w, 1, "pool_sound");
  }
  upload_r16f_texture(s, entry.tex, v.data(), entry.w, 1);
  entry.frame = s.frameCount;
  return entry.tex;
}

WGPUTexture screen_pool_audiolink(
    Stage& s,
    const std::function<std::vector<float>(bool fft, int wide)>& read) {
  if (!s.dawn) return nullptr;
  SharedAudioLink& al = screen_cache(s).audioLink;
  if (al.tex && al.frame == s.frameCount && s.frameCount != 0) return al.tex;
  constexpr uint32_t W = SharedAudioLink::kCols, H = SharedAudioLink::kRows;
  if (!al.tex) {
    al.tex = create_r16f_texture(*s.dawn, W, H, "audiolink");
    std::fill(al.grid, al.grid + W * H, 0.f);
    // Neutral waveform row (0.5 = silence).
    std::fill(al.grid + 5 * W, al.grid + 6 * W, 0.5f);
  }
  std::vector<float> fft = read ? read(true, (int)W) : std::vector<float>();
  std::vector<float> wave = read ? read(false, (int)W) : std::vector<float>();
  if (fft.size() < W) fft.resize(W, 0.f);
  if (wave.size() < W) wave.resize(W, 0.5f);

  const auto band_avg = [&](uint32_t a, uint32_t b) {
    float sum = 0.f, peak = 0.f;
    for (uint32_t i = a; i < b && i < W; ++i)
      sum += fft[i], peak = std::max(peak, fft[i]);
    const float avg = b > a ? sum / (float)(b - a) : 0.f;
    return std::clamp(0.6f * avg + 0.4f * peak, 0.f, 1.f);
  };
  const float raw[4] = {band_avg(0, 8), band_avg(8, 24), band_avg(24, 64),
                        band_avg(64, 128)};
  const bool stepped = std::fabs(s.now - al.lastNow) > 1e-5;
  if (std::fabs(s.now - al.lastNow) > 0.5) {
    for (int r = 0; r < 4; ++r) al.smooth[r] = raw[r];
    al.prevEnergy = 0.f;
    for (int r : {0, 1, 2, 3, 6, 7})
      std::fill(al.grid + r * W, al.grid + (r + 1) * W, r < 4 ? raw[r] : 0.f);
  }
  al.lastNow = s.now;

  float energy = 0.f;
  for (int b = 0; b < 4; ++b) {
    al.smooth[b] +=
        (raw[b] - al.smooth[b]) * (raw[b] > al.smooth[b] ? 0.55f : 0.18f);
    energy += al.smooth[b] * (b == 0 ? 0.4f : 0.2f);
  }
  const float onset = std::clamp((energy - al.prevEnergy) * 5.0f, 0.f, 1.f);
  al.prevEnergy = al.prevEnergy * 0.7f + energy * 0.3f;

  if (stepped) {
    for (int r : {0, 1, 2, 3, 6, 7})
      std::memmove(al.grid + r * W + 1, al.grid + r * W,
                   (W - 1) * sizeof(float));
  }
  for (int b = 0; b < 4; ++b) al.grid[b * W] = al.smooth[b];
  std::memcpy(al.grid + 4 * W, fft.data(), W * sizeof(float));
  std::memcpy(al.grid + 5 * W, wave.data(), W * sizeof(float));
  al.grid[6 * W] = std::clamp(energy, 0.f, 1.f);
  al.grid[7 * W] = std::max(onset, al.grid[7 * W + 1] * 0.78f);

  upload_r16f_texture(s, al.tex, al.grid, W, H);
  al.frame = s.frameCount;
  return al.tex;
}

void screen_blit_flat_wgpu(Stage& s, WGPUTexture fromWgpu, WGPUTexture toWgpu,
                           const float rect[4], const float wash[4],
                           bool toLinear) {
  if (!fromWgpu || !toWgpu || !s.dawn) return;
  DawnPass* sh = ensure_pass(
      s, screen_cache(s).flatBlit[toLinear ? 1 : 0],
      toLinear ? "flat_blit_linear" : "flat_blit_srgb", 1, 32, [toLinear] {
        return std::string(kTex0Header) +
               "struct FlatU { rect: vec4f, wash: vec4f };\n"
               "@group(0) @binding(2) var<uniform> u: FlatU;\n" +
               kToLinFn + kToSrgbFn + kFragMain + R"(
  let luv = (uv - u.rect.xy) * u.rect.zw;
  if (luv.x < 0.0 || luv.x > 1.0 || luv.y < 0.0 || luv.y > 1.0) { return vec4f(0.0); }
  let d = textureSampleLevel(source, near, luv, 0.0);
  if (d.a < 0.004) { return vec4f(0.0); }
)" +
               std::string(
                   toLinear
                       ? "  let c = min(d.rgb / d.a, vec3f(1.0));\n"
                         "  var lin = to_lin(c) * d.a;\n"
                         "  if (u.wash.a > 0.0) { lin = mix(lin, u.wash.rgb * d.a, u.wash.a); }\n"
                         "  return vec4f(lin, d.a);\n}\n"
                       : "  if (u.wash.a > 0.0) {\n"
                         "    let c = min(d.rgb / d.a, vec3f(1.0));\n"
                         "    let lin = mix(to_lin(c) * d.a, u.wash.rgb * d.a, u.wash.a);\n"
                         "    return vec4f(to_srgb(clamp(lin / d.a, vec3f(0.0), vec3f(1.0))) * d.a, d.a);\n"
                         "  }\n"
                         "  return vec4f(d.rgb, d.a);\n}\n");
      });
  if (!sh) return;
  float u[8] = {rect[0], rect[1], rect[2], rect[3], 0.f, 0.f, 0.f, 0.f};
  if (wash) std::memcpy(u + 4, wash, 4 * sizeof(float));
  sh->draw(*s.dawn, &fromWgpu, 1, toWgpu, u, sizeof u);
}

void screen_composite_wgpu(Stage& s, WGPUTexture srcW, WGPUTexture fxW,
                           WGPUTexture maskW, WGPUTexture toW,
                           const StepComposite& comp, bool autoSelf) {
  if (!srcW || !fxW || !toW || !s.dawn) return;
  if (!maskW) maskW = srcW;
  DawnPass* sh = ensure_pass(
      s, screen_cache(s).fxComposite, "fx_composite", 3, 96,
      [] {
        return std::string(kProjectUvFn) + R"(
@group(0) @binding(0) var srcTex: texture_2d<f32>; @group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var fxTex: texture_2d<f32>;  @group(0) @binding(3) var fxSamp: sampler;
@group(0) @binding(4) var maskTex: texture_2d<f32>; @group(0) @binding(5) var maskSamp: sampler;
struct CompU { flags: vec4f, bg: vec4f, mixp: vec4f, h0: vec4f, h1: vec4f, h2: vec4f };
@group(0) @binding(6) var<uniform> u: CompU;
fn unpremul(rgb: vec3f, a: f32) -> vec3f { return select(vec3f(0.0), rgb / max(a, 1e-4), a > 1e-4); }
fn blend_rgb(a: vec3f, b: vec3f, mode: i32) -> vec3f {
  if (mode == 1) { return min(a + b, vec3f(1.0)); }
  if (mode == 2) { return vec3f(1.0) - (vec3f(1.0) - a) * (vec3f(1.0) - b); }
  if (mode == 3) { return a * b; }
  if (mode == 4) { return select(vec3f(1.0) - 2.0 * (vec3f(1.0) - a) * (vec3f(1.0) - b), 2.0 * a * b, a < vec3f(0.5)); }
  return b;
}
)" + kFragMain + R"(
  let src = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  let fx = textureSampleLevel(fxTex, fxSamp, uv, 0.0);
  let srcRgb = unpremul(src.rgb, src.a);
  let fxRgb = unpremul(fx.rgb, fx.a);
  let outMode = i32(u.flags.x + 0.5); let maskMode = i32(u.flags.y + 0.5);
  let blendMode = i32(u.flags.z + 0.5); let bits = u32(u.flags.w + 0.5);
  let maskInvert = (bits & 1u) != 0u; let outInvert = (bits & 2u) != 0u;

  var eff = fx;
  if (outMode == 1) {
    let luma = dot(clamp(fxRgb, vec3f(0.0), vec3f(1.0)), vec3f(0.2126, 0.7152, 0.0722)) * clamp(fx.a, 0.0, 1.0);
    eff = src * select(luma, 1.0 - luma, outInvert);
  } else if (outMode == 2) {
    let a = clamp(fx.a, 0.0, 1.0);
    eff = src * select(a, 1.0 - a, outInvert);
  } else if (outMode == 3) {
    // Unmult-style black keying: saturated hues keep alpha while black turns transparent.
    let key = max(fxRgb.r, max(fxRgb.g, fxRgb.b)) * clamp(fx.a, 0.0, 1.0);
    let m = select(key, 1.0 - key, outInvert);
    let rgb = select(vec3f(0.0), clamp(fx.rgb / max(key, 1e-4), vec3f(0.0), vec3f(1.0)), key > 1e-4);
    eff = vec4f(rgb * m, m);
  }
  if (u.bg.a > 1e-4) { eff = eff + vec4f(u.bg.rgb * u.bg.a, u.bg.a) * (1.0 - clamp(eff.a, 0.0, 1.0)); }

  var blended = eff;
  if (blendMode > 0) {
    let effA = clamp(eff.a, 0.0, 1.0); let srcA = clamp(src.a, 0.0, 1.0);
    let b = blend_rgb(clamp(srcRgb, vec3f(0.0), vec3f(1.0)),
                      clamp(unpremul(eff.rgb, effA), vec3f(0.0), vec3f(1.0)), blendMode);
    blended = vec4f(src.rgb * (1.0 - effA) + eff.rgb * (1.0 - srcA) + srcA * effA * b,
                    effA + srcA * (1.0 - effA));
  }
  let opacity = clamp(u.mixp.x, 0.0, 1.0);
  if (maskMode == 1 || maskMode == 2) {
    var m = 0.0;
    let maskEdge = (bits >> 2u) & 7u;
    if (maskMode == 1) {
      let sa = clamp(src.a, 0.0, 1.0);
      if (maskEdge == 0u && !maskInvert) {
        // Clip effect output without double-multiplying anti-aliased edges.
        let scale = select(0.0, min(blended.a, sa) / max(blended.a, 1e-4), blended.a > 1e-4);
        return mix(src, blended * scale, opacity);
      }
      m = select(sa, 1.0 - sa, maskInvert);
    } else {
      let mp = project_uv(uv, u.h0.xyz, u.h1.xyz, u.h2.xyz);
      if (mp.z > 0.5) { m = clamp(textureSampleLevel(maskTex, maskSamp, mp.xy, 0.0).a, 0.0, 1.0); }
      if (maskInvert) { m = 1.0 - m; }
    }
    if (maskEdge == 1u) { return select(src, blended, m >= mix(1.001, 0.5, opacity)); }
    return mix(src, blended, clamp(m * opacity, 0.0, 1.0));
  }
  return mix(src, blended, opacity);
}
)";
      },
      {}, /*logErr=*/true);
  if (!sh) return;
  const uint32_t bits = (comp.maskInvert ? 1u : 0u) |
                        (comp.outputInvert ? 2u : 0u) |
                        (((uint32_t)(comp.maskEdgeMode & 7u)) << 2u);
  float u[24] = {(float)comp.outputMode, (float)comp.resolvedMask(autoSelf),
                 (float)comp.blendMode,  (float)bits,
                 comp.bgColor[0],        comp.bgColor[1],
                 comp.bgColor[2],        comp.bgOpacity,
                 comp.opacity,           0.f,
                 0.f,                    1.f};
  std::memcpy(u + 12, comp.maskHomography, 12 * sizeof(float));
  WGPUTexture texs[3] = {srcW, fxW, maskW};
  sh->draw(*s.dawn, texs, 3, toW, u, sizeof u);
}

void screen_project_backdrop_wgpu(Stage& s, WGPUTexture backW, WGPUTexture toW,
                                  const float hMat[12], float toneKeep) {
  if (!backW || !toW || !s.dawn) return;
  DawnPass* sh = ensure_pass(
      s, screen_cache(s).backdropProject, "backdrop_project", 1, 48,
      [] {
        return std::string(kTex0Header) +
               "struct ProjU { h0: vec4f, h1: vec4f, h2: vec4f };\n"
               "@group(0) @binding(2) var<uniform> u: ProjU;\n" +
               kToSrgbFn + kProjectUvFn + R"(
// Forward Khronos PBR Neutral tone mapper (exact inverse of toneKeepLinear).
fn undo_tone_keep(x: vec3f) -> vec3f {
  let sRGBTo2020 = mat3x3<f32>(
    vec3f(0.6274039, 0.0690973, 0.0163914),
    vec3f(0.3292830, 0.9195404, 0.0880133),
    vec3f(0.0433131, 0.0113623, 0.8955953));
  let rec2020ToSRGB = mat3x3<f32>(
    vec3f( 1.6604910, -0.1245505, -0.0181508),
    vec3f(-0.5876411,  1.1328999, -0.1005789),
    vec3f(-0.0728499, -0.0083494,  1.1187297));
  var c = max(sRGBTo2020 * max(x, vec3f(0.0)), vec3f(0.0));
  let xMin = min(c.r, min(c.g, c.b));
  c = max(c - vec3f(select(0.04, xMin - 6.25 * xMin * xMin, xMin < 0.08)), vec3f(0.0));
  let peak = max(c.r, max(c.g, c.b));
  if (peak > 0.76) {
    let d = 0.24;
    let newPeak = 1.0 - (d * d) / (peak + d - 0.76);
    c = mix(c * (newPeak / peak), vec3f(newPeak), 1.0 - 1.0 / (0.15 * (peak - newPeak) + 1.0));
  }
  return max(rec2020ToSRGB * c, vec3f(0.0));
}
)" + kFragMain + R"(
  let bp = project_uv(uv, u.h0.xyz, u.h1.xyz, u.h2.xyz);
  if (bp.z < 0.5) { return vec4f(0.0); }
  let p = textureSampleLevel(source, near, bp.xy, 0.0);
  if (p.a <= 0.0) { return vec4f(0.0); }
  var lin = max(p.rgb / p.a, vec3f(0.0));
  if (u.h0.w > 0.5) { lin = undo_tone_keep(lin); }
  return vec4f(to_srgb(clamp(lin, vec3f(0.0), vec3f(1.0))) * p.a, p.a);
}
)";
      },
      {}, /*logErr=*/true);
  if (!sh) return;
  float u[12];
  std::memcpy(u, hMat, sizeof u);
  u[3] = toneKeep;
  sh->draw(*s.dawn, &backW, 1, toW, u, sizeof u);
}

bool screen_render_mesh_mask_wgpu(Stage& s, const Mesh* mesh,
                                  const math::mat4f& place,
                                  filament::Camera* cam, WGPUTexture toW,
                                  uint32_t w, uint32_t h) {
  if (!mesh || mesh->pos.empty() || mesh->idx.empty() || !cam || !toW ||
      !s.dawn)
    return false;
  DawnPassOptions popts{};
  popts.mesh = true;
  DawnPass* sh = ensure_pass(
      s, screen_cache(s).meshMask, "mesh_mask", 0, 0,
      [] {
        return std::string(
            "@fragment fn main(@builtin(position) frag: vec4f, "
            "@location(0) uv: vec2f, @location(1) colour: vec4f) -> "
            "@location(0) vec4f { return vec4f(1.0); }\n");
      },
      popts);
  if (!sh) return false;

  // Filament's getProjectionMatrix() already maps to inverted [0, w] clip Z.
  const math::mat4 mvp =
      stage_cam_proj(cam) * stage_cam_view(cam) * math::mat4(place);
  std::vector<float> corners;
  corners.reserve(mesh->idx.size() * DawnPass::kMeshCornerFloats);
  for (uint32_t idx : mesh->idx) {
    if (idx >= mesh->pos.size()) continue;
    const math::float3& p = mesh->pos[idx];
    const math::double4 c = mvp * math::double4{(double)p.x, (double)p.y, (double)p.z, 1.0};
    corners.insert(corners.end(),
                   {(float)c.x, (float)c.y, (float)c.z, (float)c.w, 1.f, 1.f,
                    1.f, 1.f, 0.f, 0.f});
  }
  if (corners.size() < 3 * DawnPass::kMeshCornerFloats) return false;
  const int vp[4] = {0, 0, (int)w, (int)h};
  DawnDrawOptions dopts{};
  dopts.clear_target = true;
  if (w > 0 && h > 0) dopts.viewport = vp;
  dopts.mesh_corners = corners.data();
  dopts.mesh_count = (uint32_t)(corners.size() / DawnPass::kMeshCornerFloats);
  return sh->draw_ex(*s.dawn, nullptr, 0, toW, dopts);
}

}  // namespace motolii
