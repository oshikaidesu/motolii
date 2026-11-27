// Stage-wide shared compiled shaders and transient GPU render-target pool.
#include "stage/effects/screen_pool.h"

#include <backend/DriverEnums.h>
#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <math/half.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

#include "gpu/gpu_interop.h"
#include "gpu/screen_interop.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_compute.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;

namespace {

uint64_t size_key(uint32_t w, uint32_t h) {
  return (uint64_t(w) << 32) | uint64_t(h);
}

void destroy_layer_slot(Stage& s, PooledLayerSlot& slot) {
  if (slot.tex) interop::invalidate_textures(s.engine);
  if (slot.depthTarget) s.engine->destroy(slot.depthTarget);
  if (slot.colorTarget) s.engine->destroy(slot.colorTarget);
  if (slot.tex) s.engine->destroy(slot.tex);
  if (slot.device) {
    void* dev = slot.device;
    interop::on_driver(s.engine,
                       [dev] { wgpuTextureRelease((WGPUTexture)dev); });
  }
  slot = PooledLayerSlot{};
}

void destroy_target(Stage& s, PooledTarget& t) {
  if (t.tex) interop::invalidate_textures(s.engine);
  if (t.rt) s.engine->destroy(t.rt);
  if (t.tex) s.engine->destroy(t.tex);
  t = PooledTarget{};
}

void invalidate_fused_for(Stage& s, StageFxCache& cache,
                          const std::string& file) {
  for (auto it = cache.fused.begin(); it != cache.fused.end();) {
    const auto& files = it->second.files;
    if (std::find(files.begin(), files.end(), file) != files.end()) {
      if (it->second.interop) interop::drop(s.engine, it->second.interop);
      it = cache.fused.erase(it);
    } else {
      ++it;
    }
  }
}

void compile_shared(Stage& s, SharedScreen& sh) {
  ScreenFx next;
  next.file = sh.file;
  std::string code;
  if (!screen_read(next, code)) {
    std::fprintf(stderr, "%s\n", next.trouble.c_str());
    sh.proto = std::move(next);
    return;
  }
  if (next.isCompute) {
    auto prog = screen_compute_compile(s, next, code, next.trouble);
    if (!prog) {
      std::fprintf(stderr, "the compute effect %s is not taken: %s\n",
                   sh.file.c_str(), next.trouble.c_str());
      if (!sh.computeProg) sh.proto = std::move(next);
      return;
    }
    if (sh.interop) interop::drop(s.engine, sh.interop), sh.interop = nullptr;
    sh.computeProg = std::move(prog);
    next.wgsl = std::move(code);
    sh.proto = std::move(next);
    return;
  }
  interop::Screen* built =
      interop::screen(s.engine, sh.file.c_str(), code.c_str(), next.bytes,
                      &next.trouble, next.textureCount, next.layered, false,
                      next.depthMask);
  if (!built) {
    std::fprintf(stderr, "the effect %s is not taken: %s\n", sh.file.c_str(),
                 next.trouble.c_str());
    if (!sh.interop) sh.proto = std::move(next);
    return;
  }
  if (sh.interop) interop::drop(s.engine, sh.interop);
  sh.computeProg.reset();
  sh.interop = built;
  next.wgsl = std::move(code);
  screen_analyze_pointwise(next, next.wgsl);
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
  if (s.engine) {
    interop::invalidate_textures(s.engine);
    for (auto& [k, sh] : cache->compiled) {
      if (sh.interop) interop::drop(s.engine, sh.interop), sh.interop = nullptr;
      sh.computeProg.reset();
    }
    for (auto& [k, f] : cache->fused)
      if (f.interop) interop::drop(s.engine, f.interop), f.interop = nullptr;
    for (int k = 0; k < 2; ++k)
      if (cache->flatBlit[k])
        interop::drop(s.engine, cache->flatBlit[k]),
            cache->flatBlit[k] = nullptr;
    for (PooledLayerSlot& slot : cache->layerSlots) destroy_layer_slot(s, slot);
    for (PooledTarget& t : cache->targets) destroy_target(s, t);
    for (auto& [k, d] : cache->depths)
      if (d) s.engine->destroy(d);
    for (auto& [k, snd] : cache->sounds)
      if (snd.tex) s.engine->destroy(snd.tex);
    if (cache->audioLink.tex) s.engine->destroy(cache->audioLink.tex);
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

interop::Screen* screen_shared_copy(Stage& s) {
  if (!s.place_copy) {
    // Adaptive box-filter downsample when minifying (e.g. 2560x1440 -> 39% desk)
    // so mipmap-less stage targets never alias or produce moire; 1:1 stays 1 tap.
    static const char* const same = R"(
@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;
@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let dx = dpdx(uv);
  let dy = dpdy(uv);
  let texSize = vec2f(textureDimensions(source, 0));
  let foot = max(abs(dx) + abs(dy), vec2f(0.0)) * texSize;
  let scale = max(foot.x, foot.y);
  if (scale <= 1.25) {
    return textureSampleLevel(source, near, uv, 0.0);
  }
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
    s.place_copy = interop::screen(s.engine, "place", same, 0);
  }
  return s.place_copy;
}

Texture* screen_pool_depth(Stage& s, uint32_t w, uint32_t h) {
  StageFxCache& cache = screen_cache(s);
  Texture*& depth = cache.depths[size_key(w, h)];
  if (!depth) {
    depth = Texture::Builder()
                .width(w)
                .height(h)
                .levels(1)
                .usage(Texture::Usage::DEPTH_ATTACHMENT)
                .format(Texture::InternalFormat::DEPTH24)
                .build(*s.engine);
  }
  return depth;
}

PooledLayerSlot* screen_pool_acquire_layer(Stage& s, uint32_t w, uint32_t h,
                                           bool withDepth, bool hdr) {
  StageFxCache& cache = screen_cache(s);
  for (PooledLayerSlot& slot : cache.layerSlots) {
    if (!slot.inUse && slot.w == w && slot.h == h && slot.hdr == hdr) {
      if (withDepth && !slot.depthTarget) {
        slot.depthTarget =
            RenderTarget::Builder()
                .texture(RenderTarget::AttachmentPoint::COLOR, slot.tex)
                .texture(RenderTarget::AttachmentPoint::DEPTH,
                         screen_pool_depth(s, w, h))
                .build(*s.engine);
        slot.withDepth = true;
      }
      slot.inUse = true;
      slot.lastUsedFrame = s.frameCount;
      return &slot;
    }
  }
  WGPUTextureDescriptor like{};
  like.size = {w, h, 1};
  like.format =
      hdr ? WGPUTextureFormat_RGBA16Float : WGPUTextureFormat_BGRA8Unorm;
  like.usage = WGPUTextureUsage_RenderAttachment |
               WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc |
               WGPUTextureUsage_CopyDst;
  like.dimension = WGPUTextureDimension_2D;
  like.mipLevelCount = 1, like.sampleCount = 1;
  like.label = {hdr ? "fx pooled layer 16f" : "fx pooled layer", WGPU_STRLEN};
  void* dev =
      wgpuDeviceCreateTexture((WGPUDevice)interop::device(s.engine), &like);
  Texture* tex =
      Texture::Builder()
          .width(w)
          .height(h)
          .levels(1)
          .format(hdr ? Texture::InternalFormat::RGBA16F
                      : Texture::InternalFormat::RGBA8)
          .usage(Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE |
                 Texture::Usage::BLIT_SRC)
          .import((intptr_t)dev)
          .build(*s.engine);
  PooledLayerSlot slot;
  slot.w = w, slot.h = h, slot.withDepth = withDepth, slot.hdr = hdr,
  slot.inUse = true;
  slot.lastUsedFrame = s.frameCount;
  slot.device = dev;
  slot.tex = tex;
  slot.colorTarget = RenderTarget::Builder()
                         .texture(RenderTarget::AttachmentPoint::COLOR, tex)
                         .build(*s.engine);
  if (withDepth) {
    slot.depthTarget = RenderTarget::Builder()
                           .texture(RenderTarget::AttachmentPoint::COLOR, tex)
                           .texture(RenderTarget::AttachmentPoint::DEPTH,
                                    screen_pool_depth(s, w, h))
                           .build(*s.engine);
  }
  cache.layerSlots.push_back(slot);
  return &cache.layerSlots.back();
}

void screen_pool_release_layer(Stage& s, PooledLayerSlot* slot) {
  if (!s.fxCache || !slot) return;
  slot->inUse = false;
  slot->lastUsedFrame = s.frameCount;
}

PooledTarget* screen_pool_acquire_target(Stage& s, uint32_t w, uint32_t h,
                                         bool fine) {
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
  t.tex =
      Texture::Builder()
          .width(w)
          .height(h)
          .levels(1)
          .format(fine ? Texture::InternalFormat::RGBA16F
                       : Texture::InternalFormat::RGBA8)
          .usage(Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE)
          .build(*s.engine);
  t.rt = RenderTarget::Builder()
             .texture(RenderTarget::AttachmentPoint::COLOR, t.tex)
             .build(*s.engine);
  cache.targets.push_back(t);
  return &cache.targets.back();
}

void screen_pool_release_target(Stage&, PooledTarget* t) {
  if (t) t->inUse = false;
}

Texture* screen_pool_sound(Stage& s, const std::string& key, bool fft, int wide,
                           const std::function<std::vector<float>()>& read) {
  StageFxCache& cache = screen_cache(s);
  SharedSoundTex& entry = cache.sounds[key];
  if (entry.tex && entry.frame == s.frameCount && s.frameCount != 0)
    return entry.tex;
  std::vector<float> v = read ? read() : std::vector<float>();
  if (v.empty()) v.assign((size_t)std::max(wide, 1), fft ? 0.f : 0.5f);
  if (entry.tex && entry.w != v.size()) {
    interop::invalidate_textures(s.engine);
    s.engine->destroy(entry.tex), entry.tex = nullptr;
  }
  if (!entry.tex) {
    entry.w = (uint32_t)v.size();
    entry.tex = Texture::Builder()
                    .width(entry.w)
                    .height(1)
                    .levels(1)
                    .format(Texture::InternalFormat::R16F)
                    .build(*s.engine);
  }
  auto* halves = new std::vector<filament::math::half>(v.begin(), v.end());
  entry.tex->setImage(
      *s.engine, 0,
      filament::backend::PixelBufferDescriptor(
          halves->data(), halves->size() * sizeof(filament::math::half),
          filament::backend::PixelDataFormat::R,
          filament::backend::PixelDataType::HALF,
          [](void*, size_t, void* user) {
            delete (std::vector<filament::math::half>*)user;
          },
          halves));
  entry.frame = s.frameCount;
  return entry.tex;
}

Texture* screen_pool_audiolink(
    Stage& s,
    const std::function<std::vector<float>(bool fft, int wide)>& read) {
  StageFxCache& cache = screen_cache(s);
  SharedAudioLink& al = cache.audioLink;
  if (al.tex && al.frame == s.frameCount && s.frameCount != 0) return al.tex;
  constexpr uint32_t W = SharedAudioLink::kCols;
  constexpr uint32_t H = SharedAudioLink::kRows;
  if (!al.tex) {
    al.tex = Texture::Builder()
                 .width(W)
                 .height(H)
                 .levels(1)
                 .format(Texture::InternalFormat::R16F)
                 .build(*s.engine);
    std::fill(al.grid, al.grid + W * H, 0.f);
    // Neutral waveform row (0.5 = silence).
    std::fill(al.grid + 5 * W, al.grid + 6 * W, 0.5f);
  }
  std::vector<float> fft = read ? read(true, (int)W) : std::vector<float>();
  std::vector<float> wave = read ? read(false, (int)W) : std::vector<float>();
  if (fft.size() < W) fft.resize(W, 0.f);
  if (wave.size() < W) wave.resize(W, 0.5f);

  // Split 128-bin FFT into 4 musical bands matching AudioLink's 4-band split:
  // Bass (0..7), Low-Mid (8..23), High-Mid (24..63), Treble (64..127).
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
  // Reset history cleanly on large seek jumps backwards or forwards (> 0.5s).
  if (std::fabs(s.now - al.lastNow) > 0.5) {
    for (int r = 0; r < 4; ++r) al.smooth[r] = raw[r];
    al.prevEnergy = 0.f;
    for (int r : {0, 1, 2, 3, 6, 7})
      std::fill(al.grid + r * W, al.grid + (r + 1) * W, r < 4 ? raw[r] : 0.f);
  }
  al.lastNow = s.now;

  // Fast attack / smooth release per band, plus RMS energy & onset pulse.
  float energy = 0.f;
  for (int b = 0; b < 4; ++b) {
    const float k = raw[b] > al.smooth[b] ? 0.55f : 0.18f;
    al.smooth[b] += (raw[b] - al.smooth[b]) * k;
    energy += al.smooth[b] * (b == 0 ? 0.4f : 0.2f);
  }
  const float onset = std::clamp((energy - al.prevEnergy) * 5.0f, 0.f, 1.f);
  al.prevEnergy = al.prevEnergy * 0.7f + energy * 0.3f;

  // Shift temporal history rows right by 1 column only when playback advances.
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

  auto* halves =
      new std::vector<filament::math::half>(al.grid, al.grid + W * H);
  al.tex->setImage(
      *s.engine, 0,
      filament::backend::PixelBufferDescriptor(
          halves->data(), halves->size() * sizeof(filament::math::half),
          filament::backend::PixelDataFormat::R,
          filament::backend::PixelDataType::HALF,
          [](void*, size_t, void* user) {
            delete (std::vector<filament::math::half>*)user;
          },
          halves));
  al.frame = s.frameCount;
  return al.tex;
}

void screen_blit_flat(Stage& s, Texture* from, RenderTarget* to, uint32_t w,
                      uint32_t h, const float rect[4], const float wash[4],
                      bool toLinear) {
  if (!from || !to) return;
  StageFxCache& cache = screen_cache(s);
  const int mode = toLinear ? 1 : 0;
  interop::Screen*& sh = cache.flatBlit[mode];
  if (!sh) {
    // Matches flat.mat's straight-sRGB sample, 0.004 alpha cutoff, and linear
    // wash blend, skipping linear->sRGB round-trip when `toLinear` is false.
    const std::string code =
        "@group(0) @binding(0) var source: texture_2d<f32>;\n"
        "@group(0) @binding(1) var near: sampler;\n"
        "struct FlatU { rect: vec4<f32>, wash: vec4<f32> };\n"
        "@group(0) @binding(2) var<uniform> u: FlatU;\n"
        "fn to_lin(c: vec3<f32>) -> vec3<f32> {\n"
        "  return select(pow((c + 0.055) / 1.055, vec3<f32>(2.4)), c / 12.92, "
        "c <= vec3<f32>(0.04045));\n"
        "}\n"
        "fn to_srgb(c: vec3<f32>) -> vec3<f32> {\n"
        "  return select(1.055 * pow(c, vec3<f32>(1.0 / 2.4)) - 0.055, c * "
        "12.92, c <= vec3<f32>(0.0031308));\n"
        "}\n"
        "@fragment fn main(@builtin(position) frag: vec4<f32>, @location(0) "
        "uv: vec2<f32>) -> @location(0) vec4<f32> {\n"
        "  let luv = (uv - u.rect.xy) * u.rect.zw;\n"
        "  if (luv.x < 0.0 || luv.x > 1.0 || luv.y < 0.0 || luv.y > 1.0) {\n"
        "    return vec4<f32>(0.0);\n"
        "  }\n"
        "  let d = textureSampleLevel(source, near, luv, 0.0);\n"
        "  if (d.a < 0.004) { return vec4<f32>(0.0); }\n" +
        std::string(
            toLinear
                ? "  var lin = to_lin(d.rgb) * d.a;\n"
                  "  if (u.wash.a > 0.0) { lin = mix(lin, u.wash.rgb * d.a, "
                  "u.wash.a); }\n"
                  "  return vec4<f32>(lin, d.a);\n"
                : "  if (u.wash.a > 0.0) {\n"
                  "    let lin = mix(to_lin(d.rgb) * d.a, u.wash.rgb * d.a, "
                  "u.wash.a);\n"
                  "    let rgb = clamp(lin / d.a, vec3<f32>(0.0), "
                  "vec3<f32>(1.0));\n"
                  "    return vec4<f32>(to_srgb(rgb) * d.a, d.a);\n"
                  "  }\n"
                  "  return vec4<f32>(d.rgb * d.a, d.a);\n") +
        "}\n";
    sh = interop::screen(s.engine,
                         toLinear ? "flat_blit_linear" : "flat_blit_srgb",
                         code.c_str(), 32);
  }
  if (!sh) return;
  if (cache.flatBlitFrame[mode] != s.frameCount) {
    cache.flatBlitFrame[mode] = s.frameCount;
    cache.flatBlitSlot[mode] = 0;
  }
  const int slot = (int)cache.flatBlitSlot[mode]++;
  float u[8] = {rect[0],
                rect[1],
                rect[2],
                rect[3],
                wash ? wash[0] : 0.f,
                wash ? wash[1] : 0.f,
                wash ? wash[2] : 0.f,
                wash ? wash[3] : 0.f};
  interop::parameters(s.engine, sh, u, sizeof u, slot);
  interop::draw(s.engine, sh, &from, to, w, h, slot);
}

}  // namespace motolii
