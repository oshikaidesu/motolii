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

namespace {

constexpr const char* kToSrgbFn =
    "fn to_srgb(c: vec3f) -> vec3f {\n"
    "  return select(1.055 * pow(c, vec3f(1.0 / 2.4)) - 0.055, c * 12.92, "
    "c <= vec3f(0.0031308));\n"
    "}\n";

constexpr const char* kToLinFn =
    "fn to_lin(c: vec3f) -> vec3f {\n"
    "  return select(pow((c + 0.055) / 1.055, vec3f(2.4)), c / 12.92, "
    "c <= vec3f(0.04045));\n"
    "}\n";

// Adaptive box-filter downsample on minification so mipmap-less targets never alias.
constexpr const char* kBoxSampleFn = R"(
@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;
fn sample_box(uv: vec2f) -> vec4f {
  let dx = dpdx(uv);
  let dy = dpdy(uv);
  let foot = max(abs(dx) + abs(dy), vec2f(0.0)) * vec2f(textureDimensions(source, 0));
  let scale = max(foot.x, foot.y);
  if (scale <= 1.25) { return textureSampleLevel(source, near, uv, 0.0); }
  let taps = clamp(i32(ceil(scale * 0.5)), 2, 4);
  let inv = 1.0 / f32(taps);
  var sum = vec4f(0.0);
  for (var j = 0; j < taps; j = j + 1) {
    let oy = (f32(j) + 0.5) * inv - 0.5;
    for (var i = 0; i < taps; i = i + 1) {
      let ox = (f32(i) + 0.5) * inv - 0.5;
      sum += textureSampleLevel(source, near, uv + dx * ox + dy * oy, 0.0);
    }
  }
  return sum * (inv * inv);
}
)";

uint64_t size_key(uint32_t w, uint32_t h) {
  return (uint64_t(w) << 32) | uint64_t(h);
}

bool ensure_slot_filament(Stage& s, PooledLayerSlot& slot, bool withDepth) {
  if (!s.engine || !slot.shared) return false;
  if (!slot.tex) {
    WGPUTexture wgpuTex = slot.shared->begin_dawn(false);
    if (!wgpuTex) return false;
    slot.tex = stage_import_texture(
        s, wgpuTex,
        slot.hdr ? Texture::InternalFormat::RGBA16F
                 : Texture::InternalFormat::RGBA8,
        Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE |
            Texture::Usage::BLIT_SRC);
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
  std::vector<filament::math::half> halves(data, data + (size_t)w * h);
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = tex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = w * (uint32_t)sizeof(filament::math::half);
  layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, halves.data(),
                        halves.size() * sizeof(filament::math::half), &layout,
                        &ext);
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

void invalidate_fused_for(Stage&, StageFxCache& cache,
                          const std::string& file) {
  for (auto it = cache.fused.begin(); it != cache.fused.end();) {
    const auto& files = it->second.files;
    if (std::find(files.begin(), files.end(), file) != files.end())
      it = cache.fused.erase(it);
    else
      ++it;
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
    next.wgsl = std::move(code);
    sh.proto = std::move(next);
    return;
  }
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
  next.wgsl = std::move(code);
  screen_analyze_pointwise(next, next.wgsl, hasAnalysis ? &analysis : nullptr);
  sh.proto = std::move(next);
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
  for (int k = 0; k < 2; ++k) cache->flatBlit[k].reset();
  cache->fxComposite.reset();
  cache->backdropProject.reset();
  cache->meshMask.reset();
  cache->workerScreens.clear();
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
  cache->placeCopy.reset();
  for (int k = 0; k < 2; ++k) {
    cache->placeTone[k].reset();
    s.place_fsr[k].reset();
  }
  delete cache;
}

void screen_frame_begin(Stage& s) {
  StageFxCache& cache = screen_cache(s);
  if (cache.lastFrame == s.frameCount && s.frameCount != 0) return;
  cache.lastFrame = s.frameCount;
  // Evict pooled textures that have not been touched for 180 frames (e.g. after
  // resizing the stage panel).
  if (s.frameCount > 180 && (s.frameCount % 60) == 0) {
    const uint64_t cutoff = s.frameCount - 180;
    for (auto it = cache.layerSlots.begin(); it != cache.layerSlots.end();) {
      if (!it->inUse && it->lastUsedFrame < cutoff) {
        destroy_layer_slot(s, *it);
        it = cache.layerSlots.erase(it);
      } else {
        ++it;
      }
    }
    for (auto it = cache.targets.begin(); it != cache.targets.end();) {
      if (!it->inUse && it->lastUsedFrame < cutoff) {
        destroy_target(s, *it);
        it = cache.targets.erase(it);
      } else {
        ++it;
      }
    }
    // Evict cached DEPTH24 attachments whose size is no longer referenced by any
    // pooled layer slot so window resizes do not leak VRAM indefinitely.
    for (auto it = cache.depths.begin(); it != cache.depths.end();) {
      const uint64_t k = it->first;
      const bool referenced = std::any_of(
          cache.layerSlots.begin(), cache.layerSlots.end(),
          [k](const PooledLayerSlot& slot) {
            return slot.withDepth && size_key(slot.w, slot.h) == k;
          });
      if (!referenced) {
        if (it->second.first) {
          stage_destroy_texture(s, it->second.first);
          filament_sync_submit(s);
        }
        release_wgpu_texture(s.dawn.get(), it->second.second);
        it = cache.depths.erase(it);
      } else {
        ++it;
      }
    }
  }
}

SharedScreen& screen_shared(Stage& s, const std::string& file) {
  StageFxCache& cache = screen_cache(s);
  auto it = cache.compiled.find(file);
  if (it == cache.compiled.end()) {
    SharedScreen& sh = cache.compiled[file];
    sh.file = file;
    sh.seen = files_changed();
    sh.stamp = screen_stamp(file);
    compile_shared(s, sh);
    return sh;
  }
  SharedScreen& sh = it->second;
  if (sh.seen != files_changed()) {
    sh.seen = files_changed();
    const auto stamp = screen_stamp(file);
    if (stamp != sh.stamp) {
      sh.stamp = stamp;
      compile_shared(s, sh);
      invalidate_fused_for(s, cache, file);
    }
  }
  return sh;
}

DawnPass* screen_shared_copy(Stage& s) {
  if (!s.dawn) return nullptr;
  StageFxCache& cache = screen_cache(s);
  if (!cache.placeCopy) {
    const std::string code =
        std::string(kBoxSampleFn) +
        "@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: "
        "vec2f) -> @location(0) vec4f { return sample_box(uv); }\n";
    cache.placeCopy = DawnPass::create(*s.dawn, "place", code.c_str(), 1, 0);
  }
  return cache.placeCopy.get();
}

static DawnPass* screen_shared_place_rect(Stage& s) {
  if (!s.dawn) return nullptr;
  StageFxCache& cache = screen_cache(s);
  if (!cache.placeRect) {
    const std::string code =
        std::string(kBoxSampleFn) +
        "struct PlaceRect { uvRect: vec4f };\n"
        "@group(0) @binding(2) var<uniform> u: PlaceRect;\n"
        "@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: "
        "vec2f) -> @location(0) vec4f {\n"
        "  return sample_box(u.uvRect.xy + uv * u.uvRect.zw);\n"
        "}\n";
    cache.placeRect =
        DawnPass::create(*s.dawn, "place_rect", code.c_str(), 1, 16);
  }
  return cache.placeRect.get();
}

DawnPass* screen_shared_tone(Stage& s, bool toSrgb) {
  if (!s.dawn) return nullptr;
  StageFxCache& cache = screen_cache(s);
  std::unique_ptr<DawnPass>& pass = cache.placeTone[toSrgb ? 1 : 0];
  if (!pass) {
    const std::string code =
        std::string(
            "@group(0) @binding(0) var source: texture_2d<f32>;\n"
            "@group(0) @binding(1) var near: sampler;\n") +
        (toSrgb ? kToSrgbFn : kToLinFn) +
        "@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: "
        "vec2f) -> @location(0) vec4f {\n"
        "  let p = textureSampleLevel(source, near, uv, 0.0);\n"
        "  if (p.a <= 0.0) { return vec4f(0.0); }\n"
        "  return vec4f(" +
        std::string(toSrgb ? "to_srgb" : "to_lin") +
        "(clamp(p.rgb / p.a, vec3f(0.0), vec3f(1.0))) * p.a, p.a);\n"
        "}\n";
    pass = DawnPass::create(*s.dawn, toSrgb ? "to sRGB" : "to linear",
                            code.c_str(), 1, 0);
  }
  return pass.get();
}

Texture* screen_pool_depth(Stage& s, uint32_t w, uint32_t h) {
  if (!s.dawn) return nullptr;
  StageFxCache& cache = screen_cache(s);
  auto& entry = cache.depths[size_key(w, h)];
  if (!entry.first) {
    entry.second = s.dawn->create_texture(
        w, h, WGPUTextureFormat_Depth32Float,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
        "pool_depth");
    entry.first = stage_import_texture(
        s, entry.second, Texture::InternalFormat::DEPTH32F,
        Texture::Usage::DEPTH_ATTACHMENT | Texture::Usage::SAMPLEABLE);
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

void screen_pool_release_layer(Stage& s, PooledLayerSlot* slot) {
  if (!s.fxCache || !slot) return;
  slot->inUse = false;
  slot->lastUsedFrame = s.frameCount;
}

SharedImage* screen_pool_find_shared(Stage& s, Texture* tex) {
  if (!s.fxCache || !tex) return nullptr;
  for (PooledLayerSlot& slot : s.fxCache->layerSlots) {
    if (slot.tex == tex) return slot.shared.get();
  }
  return nullptr;
}

bool screen_tone_shared(Stage& s, SharedImage& src, SharedImage& dst,
                        bool toSrgb, SharedImageOrigin out_origin) {
  if (!s.dawn) return false;
  DawnPass* pass = screen_shared_tone(s, toSrgb);
  if (!pass) return false;
  SharedImage* in[1] = {&src};
  return pass->draw_shared(*s.dawn, in, 1, dst, nullptr, 0, true, out_origin);
}

bool screen_copy_shared(Stage& s, SharedImage& src, SharedImage& dst,
                        SharedImageOrigin out_origin,
                        const int viewport[4], bool clearDst) {
  if (!s.dawn) return false;
  DawnPass* pass = screen_shared_copy(s);
  if (!pass) return false;
  SharedImage* in[1] = {&src};
  return pass->draw_shared(*s.dawn, in, 1, dst, nullptr, 0, clearDst,
                           out_origin, viewport);
}

bool screen_place_texture(Stage& s, WGPUTexture src, WGPUTexture dst, float x,
                          float y, float w, float h, bool clearDst,
                          bool flipY) {
  if (!s.dawn || !src || !dst || w <= 0.f || h <= 0.f) return false;
  const float tw = (float)wgpuTextureGetWidth(dst);
  const float th = (float)wgpuTextureGetHeight(dst);
  if (tw <= 0.f || th <= 0.f) return false;
  const int cx0 = std::max(0, std::min((int)tw, (int)std::floor(x)));
  const int cy0 = std::max(0, std::min((int)th, (int)std::floor(y)));
  const int cx1 = std::max(0, std::min((int)tw, (int)std::ceil(x + w)));
  const int cy1 = std::max(0, std::min((int)th, (int)std::ceil(y + h)));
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
  const bool flipY = src.origin() != out_origin;
  const bool ok =
      screen_place_texture(s, srcTex, dstTex, x, y, w, h, clearDst, flipY);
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
  // Intermediate ISF targets are read/written purely via DawnPass (`t.wgpu`),
  // so importing a Filament Texture/RenderTarget wrapper would be unused work.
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
  StageFxCache& cache = screen_cache(s);
  SharedSoundTex& entry = cache.sounds[key];
  if (entry.tex && entry.frame == s.frameCount && s.frameCount != 0)
    return entry.tex;
  std::vector<float> v = read ? read() : std::vector<float>();
  if (v.empty()) v.assign((size_t)std::max(wide, 1), fft ? 0.f : 0.5f);
  if (entry.tex && entry.w != v.size()) s.dawn->release_texture(entry.tex);
  if (!entry.tex) {
    entry.w = (uint32_t)v.size();
    entry.tex = s.dawn->create_texture(
        entry.w, 1, WGPUTextureFormat_R16Float,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "pool_sound");
  }
  upload_r16f_texture(s, entry.tex, v.data(), entry.w, 1);
  entry.frame = s.frameCount;
  return entry.tex;
}

WGPUTexture screen_pool_audiolink(
    Stage& s,
    const std::function<std::vector<float>(bool fft, int wide)>& read) {
  if (!s.dawn) return nullptr;
  StageFxCache& cache = screen_cache(s);
  SharedAudioLink& al = cache.audioLink;
  if (al.tex && al.frame == s.frameCount && s.frameCount != 0) return al.tex;
  constexpr uint32_t W = SharedAudioLink::kCols;
  constexpr uint32_t H = SharedAudioLink::kRows;
  if (!al.tex) {
    al.tex = s.dawn->create_texture(
        W, H, WGPUTextureFormat_R16Float,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "audiolink");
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
    const float k = raw[b] > al.smooth[b] ? 0.55f : 0.18f;
    al.smooth[b] += (raw[b] - al.smooth[b]) * k;
    energy += al.smooth[b] * (b == 0 ? 0.4f : 0.2f);
  }
  const float onset = std::clamp((energy - al.prevEnergy) * 5.0f, 0.f, 1.f);
  al.prevEnergy = al.prevEnergy * 0.7f + energy * 0.3f;

  if (stepped) {
    for (int r : {0, 1, 2, 3, 6, 7}) {
      float* row = al.grid + r * W;
      std::memmove(row + 1, row, (W - 1) * sizeof(float));
    }
  }
  for (int b = 0; b < 4; ++b) al.grid[b * W + 0] = al.smooth[b];
  std::memcpy(al.grid + 4 * W, fft.data(), W * sizeof(float));
  std::memcpy(al.grid + 5 * W, wave.data(), W * sizeof(float));
  al.grid[6 * W + 0] = std::clamp(energy, 0.f, 1.f);
  al.grid[7 * W + 0] = std::max(onset, al.grid[7 * W + 1] * 0.78f);

  upload_r16f_texture(s, al.tex, al.grid, W, H);
  al.frame = s.frameCount;
  return al.tex;
}

void screen_blit_flat_wgpu(Stage& s, WGPUTexture fromWgpu, WGPUTexture toWgpu,
                           const float rect[4], const float wash[4],
                           bool toLinear) {
  if (!fromWgpu || !toWgpu || !s.dawn) return;
  StageFxCache& cache = screen_cache(s);
  std::unique_ptr<DawnPass>& sh = cache.flatBlit[toLinear ? 1 : 0];
  if (!sh) {
    const std::string code =
        std::string(
            "@group(0) @binding(0) var source: texture_2d<f32>;\n"
            "@group(0) @binding(1) var near: sampler;\n"
            "struct FlatU { rect: vec4f, wash: vec4f };\n"
            "@group(0) @binding(2) var<uniform> u: FlatU;\n") +
        kToLinFn + kToSrgbFn +
        "@fragment fn main(@builtin(position) frag: vec4f, @location(0) "
        "uv: vec2f) -> @location(0) vec4f {\n"
        "  let luv = (uv - u.rect.xy) * u.rect.zw;\n"
        "  if (luv.x < 0.0 || luv.x > 1.0 || luv.y < 0.0 || luv.y > 1.0) "
        "{ return vec4f(0.0); }\n"
        "  let d = textureSampleLevel(source, near, luv, 0.0);\n"
        "  if (d.a < 0.004) { return vec4f(0.0); }\n" +
        std::string(
            toLinear
                ? "  var lin = to_lin(d.rgb) * d.a;\n"
                  "  if (u.wash.a > 0.0) { lin = mix(lin, u.wash.rgb * d.a, "
                  "u.wash.a); }\n"
                  "  return vec4f(lin, d.a);\n"
                : "  if (u.wash.a > 0.0) {\n"
                  "    let lin = mix(to_lin(d.rgb) * d.a, u.wash.rgb * d.a, "
                  "u.wash.a);\n"
                  "    let rgb = clamp(lin / d.a, vec3f(0.0), vec3f(1.0));\n"
                  "    return vec4f(to_srgb(rgb) * d.a, d.a);\n"
                  "  }\n"
                  "  return vec4f(d.rgb * d.a, d.a);\n") +
        "}\n";
    sh = DawnPass::create(*s.dawn,
                          toLinear ? "flat_blit_linear" : "flat_blit_srgb",
                          code.c_str(), 1, 32);
  }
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
  StageFxCache& cache = screen_cache(s);
  std::unique_ptr<DawnPass>& sh = cache.fxComposite;
  if (!sh) {
    static const char* const kCode = R"(
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var fxTex: texture_2d<f32>;
@group(0) @binding(3) var fxSamp: sampler;
@group(0) @binding(4) var maskTex: texture_2d<f32>;
@group(0) @binding(5) var maskSamp: sampler;
struct CompU { flags: vec4f, bg: vec4f, mixp: vec4f, h0: vec4f, h1: vec4f, h2: vec4f };
@group(0) @binding(6) var<uniform> u: CompU;

fn blend_rgb(a: vec3f, b: vec3f, mode: i32) -> vec3f {
  if (mode == 1) { return min(a + b, vec3f(1.0)); }
  if (mode == 2) { return vec3f(1.0) - (vec3f(1.0) - a) * (vec3f(1.0) - b); }
  if (mode == 3) { return a * b; }
  if (mode == 4) {
    let lo = 2.0 * a * b;
    let hi = vec3f(1.0) - 2.0 * (vec3f(1.0) - a) * (vec3f(1.0) - b);
    return select(hi, lo, a < vec3f(0.5));
  }
  return b;
}

@fragment fn main(@builtin(position) frag: vec4f,
                  @location(0) uv: vec2f) -> @location(0) vec4f {
  let src = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  let fx = textureSampleLevel(fxTex, fxSamp, uv, 0.0);
  let srcRgb = select(vec3f(0.0), src.rgb / max(src.a, 1e-4), src.a > 1e-4);
  let fxRgb = select(vec3f(0.0), fx.rgb / max(fx.a, 1e-4), fx.a > 1e-4);

  let outMode = i32(u.flags.x + 0.5);
  let maskMode = i32(u.flags.y + 0.5);
  let blendMode = i32(u.flags.z + 0.5);
  let bits = u32(u.flags.w + 0.5);
  let maskInvert = (bits & 1u) != 0u;
  let outInvert = (bits & 2u) != 0u;

  var eff = fx;
  if (outMode == 1) {
    let luma = dot(clamp(fxRgb, vec3f(0.0), vec3f(1.0)),
                   vec3f(0.2126, 0.7152, 0.0722)) * clamp(fx.a, 0.0, 1.0);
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

  if (u.bg.a > 1e-4) {
    let bgPm = vec4f(u.bg.rgb * u.bg.a, u.bg.a);
    eff = eff + bgPm * (1.0 - clamp(eff.a, 0.0, 1.0));
  }

  var blended = eff;
  if (blendMode > 0) {
    let effA = clamp(eff.a, 0.0, 1.0);
    let srcA = clamp(src.a, 0.0, 1.0);
    let effRgb = select(vec3f(0.0), eff.rgb / max(effA, 1e-4), effA > 1e-4);
    let b = blend_rgb(clamp(srcRgb, vec3f(0.0), vec3f(1.0)),
                      clamp(effRgb, vec3f(0.0), vec3f(1.0)), blendMode);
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
      let ndc = vec3f(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0);
      let lw = dot(u.h2.xyz, ndc);
      if (abs(lw) > 1e-6) {
        let muv = vec2f((dot(u.h0.xyz, ndc) / lw) * 0.5 + 0.5,
                        0.5 - (dot(u.h1.xyz, ndc) / lw) * 0.5);
        if (muv.x >= 0.0 && muv.x <= 1.0 && muv.y >= 0.0 && muv.y <= 1.0) {
          m = clamp(textureSampleLevel(maskTex, maskSamp, muv, 0.0).a, 0.0, 1.0);
        }
      }
      if (maskInvert) { m = 1.0 - m; }
    }
    if (maskEdge == 1u) {
      return select(src, blended, m >= mix(1.001, 0.5, opacity));
    }
    return mix(src, blended, clamp(m * opacity, 0.0, 1.0));
  }
  return mix(src, blended, opacity);
}
)";
    std::string why;
    sh = DawnPass::create(*s.dawn, "fx_composite", kCode, 3, 96, {}, &why);
    if (!sh) {
      std::fprintf(stderr, "fx_composite compile failed: %s\n", why.c_str());
      return;
    }
  }
  const StepComposite::MaskMode effMask = comp.resolvedMask(autoSelf);
  const uint32_t bits = (comp.maskInvert ? 1u : 0u) |
                        (comp.outputInvert ? 2u : 0u) |
                        (((uint32_t)(comp.maskEdgeMode & 7u)) << 2u);
  float u[24] = {
      (float)comp.outputMode, (float)effMask, (float)comp.blendMode, (float)bits,
      comp.bgColor[0], comp.bgColor[1], comp.bgColor[2], comp.bgOpacity,
      comp.opacity, 0.f, 0.f, 1.f,
  };
  std::memcpy(u + 12, comp.maskHomography, 12 * sizeof(float));
  WGPUTexture texs[3] = {srcW, fxW, maskW};
  sh->draw(*s.dawn, texs, 3, toW, u, sizeof u);
}

void screen_project_backdrop_wgpu(Stage& s, WGPUTexture backW, WGPUTexture toW,
                                  const float hMat[12], float toneKeep) {
  if (!backW || !toW || !s.dawn) return;
  StageFxCache& cache = screen_cache(s);
  std::unique_ptr<DawnPass>& sh = cache.backdropProject;
  if (!sh) {
    const std::string code =
        std::string(
            "@group(0) @binding(0) var srcTex: texture_2d<f32>;\n"
            "@group(0) @binding(1) var srcSamp: sampler;\n"
            "struct ProjU { h0: vec4f, h1: vec4f, h2: vec4f };\n"
            "@group(0) @binding(2) var<uniform> u: ProjU;\n") +
        kToSrgbFn + R"(
// Forward Khronos PBR Neutral tone mapper (exact inverse of toneKeepLinear).
fn undo_tone_keep(x: vec3f) -> vec3f {
  let sRGBTo2020 = mat3x3<f32>(
    vec3f(0.6274039, 0.0690973, 0.0163914),
    vec3f(0.3292830, 0.9195404, 0.0880133),
    vec3f(0.0433131, 0.0113623, 0.8955953)
  );
  let rec2020ToSRGB = mat3x3<f32>(
    vec3f( 1.6604910, -0.1245505, -0.0181508),
    vec3f(-0.5876411,  1.1328999, -0.1005789),
    vec3f(-0.0728499, -0.0083494,  1.1187297)
  );
  var c = max(sRGBTo2020 * max(x, vec3f(0.0)), vec3f(0.0));
  let xMin = min(c.r, min(c.g, c.b));
  let off = select(0.04, xMin - 6.25 * xMin * xMin, xMin < 0.08);
  c = max(c - vec3f(off), vec3f(0.0));
  let peak = max(c.r, max(c.g, c.b));
  if (peak > 0.76) {
    let d = 0.24;
    let newPeak = 1.0 - (d * d) / (peak + d - 0.76);
    c = c * (newPeak / peak);
    c = mix(c, vec3f(newPeak), 1.0 - 1.0 / (0.15 * (peak - newPeak) + 1.0));
  }
  return max(rec2020ToSRGB * c, vec3f(0.0));
}

@fragment fn main(@builtin(position) frag: vec4f,
                  @location(0) uv: vec2f) -> @location(0) vec4f {
  let ndc = vec3f(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0);
  let cw = dot(u.h2.xyz, ndc);
  if (abs(cw) <= 1e-6) { return vec4f(0.0); }
  let buv = vec2f((dot(u.h0.xyz, ndc) / cw) * 0.5 + 0.5,
                  0.5 - (dot(u.h1.xyz, ndc) / cw) * 0.5);
  if (buv.x < 0.0 || buv.x > 1.0 || buv.y < 0.0 || buv.y > 1.0) { return vec4f(0.0); }
  let p = textureSampleLevel(srcTex, srcSamp, buv, 0.0);
  if (p.a <= 0.0) { return vec4f(0.0); }
  var lin = max(p.rgb / p.a, vec3f(0.0));
  if (u.h0.w > 0.5) { lin = undo_tone_keep(lin); }
  return vec4f(to_srgb(clamp(lin, vec3f(0.0), vec3f(1.0))) * p.a, p.a);
}
)";
    std::string why;
    sh = DawnPass::create(*s.dawn, "backdrop_project", code.c_str(), 1, 48, {},
                          &why);
    if (!sh) {
      std::fprintf(stderr, "backdrop_project compile failed: %s\n", why.c_str());
      return;
    }
  }
  float u[12];
  std::memcpy(u, hMat, sizeof u);
  u[3] = toneKeep;
  sh->draw(*s.dawn, &backW, 1, toW, u, sizeof u);
}

bool screen_render_mesh_mask_wgpu(Stage& s, const Mesh* mesh,
                                  const filament::math::mat4f& place,
                                  filament::Camera* cam, WGPUTexture toW,
                                  uint32_t w, uint32_t h) {
  if (!mesh || mesh->pos.empty() || mesh->idx.empty() || !cam || !toW ||
      !s.dawn)
    return false;
  StageFxCache& cache = screen_cache(s);
  if (!cache.meshMask) {
    static const char* const kMaskWgsl =
        "@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: "
        "vec2f, @location(1) colour: vec4f) -> @location(0) vec4f { "
        "return vec4f(1.0); }\n";
    DawnPassOptions popts{};
    popts.mesh = true;
    cache.meshMask =
        DawnPass::create(*s.dawn, "mesh_mask", kMaskWgsl, 0, 0, popts);
  }
  if (!cache.meshMask) return false;

  // Filament's getProjectionMatrix() already maps to inverted [0, w] clip Z, matching WebGPU NDC.
  const filament::math::mat4 mvp =
      stage_cam_proj(cam) * stage_cam_view(cam) *
      filament::math::mat4(place);
  std::vector<float> corners;
  corners.reserve(mesh->idx.size() * DawnPass::kMeshCornerFloats);
  for (uint32_t idx : mesh->idx) {
    if (idx >= mesh->pos.size()) continue;
    const filament::math::float3& p = mesh->pos[idx];
    const filament::math::double4 c =
        mvp * filament::math::double4{(double)p.x, (double)p.y, (double)p.z, 1.0};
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
  return cache.meshMask->draw_ex(*s.dawn, nullptr, 0, toW, dopts);
}

}  // namespace motolii
