// Stage-wide shared compiled shaders and transient GPU render-target pool.
#include "stage/effects/screen_pool.h"

#include <backend/DriverEnums.h>
#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderTarget.h>
#include <filament/RenderableManager.h>
#include <filament/Renderer.h>
#include <filament/Scene.h>
#include <filament/Texture.h>
#include <filament/TextureSampler.h>
#include <filament/TransformManager.h>
#include <filament/View.h>
#include <filament/Viewport.h>
#include <math/half.h>
#include <utils/EntityManager.h>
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

using filament::RenderTarget;
using filament::Texture;

namespace {

uint64_t size_key(uint32_t w, uint32_t h) {
  return (uint64_t(w) << 32) | uint64_t(h);
}

void destroy_layer_slot(Stage& s, PooledLayerSlot& slot) {
  stage_destroy_rt(s, slot.depthTarget);
  stage_destroy_rt(s, slot.colorTarget);
  stage_destroy_texture(s, slot.tex);
  if (slot.shared) {
    // Wait for FEngine::loop to execute destroyTexture before releasing the
    // SharedImage (0 ms GPU wait).
    filament_sync_submit(s);
    slot.shared.reset();
    if (s.dawn) s.dawn->bump_texture_gen();
  }
  slot = PooledLayerSlot{};
}

void destroy_target(Stage& s, PooledTarget& t) {
  release_wgpu_texture(s.dawn.get(), t.wgpu);
  t = PooledTarget{};
}

void invalidate_fused_for(Stage&, StageFxCache& cache,
                          const std::string& file) {
  for (auto it = cache.fused.begin(); it != cache.fused.end();) {
    const auto& files = it->second.files;
    if (std::find(files.begin(), files.end(), file) != files.end()) {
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
  WgslAnalysis analysis;
  bool hasAnalysis = false;
  if (!screen_read(next, code, &analysis, &hasAnalysis)) {
    std::fprintf(stderr, "%s\n", next.trouble.c_str());
    if (!sh.pass && !sh.computeProg) sh.proto = std::move(next);
    else sh.proto.trouble = std::move(next.trouble);
    return;
  }
  if (next.isCompute) {
    auto prog = screen_compute_compile(s, next, code, next.trouble);
    if (!prog) {
      std::fprintf(stderr, "the compute effect %s is not taken: %s\n",
                   sh.file.c_str(), next.trouble.c_str());
      if (!sh.pass && !sh.computeProg) sh.proto = std::move(next);
      else sh.proto.trouble = std::move(next.trouble);
      return;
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
    if (!sh.pass && !sh.computeProg) sh.proto = std::move(next);
    else sh.proto.trouble = std::move(next.trouble);
    return;
  }
  sh.computeProg.reset();
  sh.pass = std::move(built);
  sh.liftedPass.reset();
  sh.liftedField.clear();
  sh.liftedOffset = sh.liftedBytes = 0;
  sh.liftedFailed = false;
  sh.alphaProbe = std::make_shared<std::atomic<int>>(-1);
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
  for (int k = 0; k < 2; ++k) cache->temporalPass[k].reset();
  cache->temporalDriverPass.reset();
  for (int k = 0; k < 2; ++k) cache->depositPass[k].reset();
  cache->depthUnpackPass.reset();
  cache->backdropProject.reset();
  cache->workerScreens.clear();
  const DawnHost* dawn = s.dawn.get();
  release_wgpu_texture(dawn, cache->probeOutTex);
  release_wgpu_texture(dawn, cache->probeClearTex);
  for (auto& [k, snd] : cache->sounds) release_wgpu_texture(dawn, snd.tex);
  release_wgpu_texture(dawn, cache->audioLink.tex);
  for (auto& [k, df] : cache->depositedFields) {
    if (s.engine) stage_destroy_texture(s, df.tex);
    release_wgpu_texture(dawn, df.wgpu);
  }
  cache->depositedFields.clear();
  for (PooledTarget& t : cache->targets) destroy_target(s, t);
  if (s.engine) {
    for (utils::Entity e : cache->maskPool) {
      if (cache->maskScene) cache->maskScene->remove(e);
      s.engine->destroy(e);
      utils::EntityManager::get().destroy(e);
    }
    cache->maskPool.clear();
    cache->maskUsed = 0;
    if (cache->maskView) s.engine->destroy(cache->maskView);
    if (cache->maskScene) s.engine->destroy(cache->maskScene);
    if (cache->maskMat) s.engine->destroy(cache->maskMat);
    for (PooledLayerSlot& slot : cache->layerSlots) destroy_layer_slot(s, slot);
    for (auto& [k, d] : cache->depths) {
      stage_destroy_texture(s, d.first);
      release_wgpu_texture(dawn, d.second);
    }
  }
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
  cache.maskUsed = 0;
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
        stage_destroy_texture(s, it->second.first);
        release_wgpu_texture(s.dawn.get(), it->second.second);
        it = cache.depths.erase(it);
      } else {
        ++it;
      }
    }
    // Evict unused named deposited Field textures after 180 frames so renamed
    // or deleted deposit emitters never leak VRAM.
    bool droppedDeposit = false;
    for (auto it = cache.depositedFields.begin();
         it != cache.depositedFields.end();) {
      if (it->second.lastUsedFrame < cutoff) {
        if (s.engine) stage_destroy_texture(s, it->second.tex);
        droppedDeposit = true;
        ++it;
      } else {
        ++it;
      }
    }
    if (droppedDeposit) {
      filament_sync_submit(s);
      for (auto it = cache.depositedFields.begin();
           it != cache.depositedFields.end();) {
        if (it->second.lastUsedFrame < cutoff) {
          release_wgpu_texture(s.dawn.get(), it->second.wgpu);
          it = cache.depositedFields.erase(it);
        } else {
          ++it;
        }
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

DawnPass* screen_lifted_pass(Stage& s, ScreenFx& fx, uint32_t& outLiftOffset,
                             uint32_t& outTotalBytes) {
  outLiftOffset = 0;
  outTotalBytes = 0;
  if (!s.dawn || fx.isCompute || !fx.shared || fx.strengthField < 0 ||
      (size_t)fx.strengthField >= fx.fields.size() || fx.wgsl.empty())
    return nullptr;
  SharedScreen& sh = *fx.shared;
  const std::string& fieldName = fx.fields[(size_t)fx.strengthField].name;
  if (fieldName.empty()) return nullptr;
  if (sh.liftedField == fieldName) {
    if (sh.liftedPass) {
      outLiftOffset = sh.liftedOffset;
      outTotalBytes = sh.liftedBytes;
      return sh.liftedPass.get();
    }
    if (sh.liftedFailed) return nullptr;
  }
  sh.liftedField = fieldName;
  sh.liftedPass.reset();
  sh.liftedFailed = false;
  std::string liftedWgsl;
  uint32_t liftOff = 0, totalBytes = 0;
  if (!wgsl_emit_lifted_shader(fx.wgsl, fx.textureCount, fieldName, liftedWgsl,
                               liftOff, totalBytes)) {
    sh.liftedFailed = true;
    return nullptr;
  }
  DawnPassOptions opts{};
  opts.layered_mask = fx.layered;
  opts.depth_mask = fx.depthMask;
  std::string why;
  auto built = DawnPass::create(*s.dawn, (fx.file + "@lift").c_str(),
                                liftedWgsl.c_str(), fx.textureCount + 1,
                                totalBytes, opts, &why);
  if (!built) {
    std::fprintf(stderr, "lifted fx fallback (%s.%s): %s\n", fx.file.c_str(),
                 fieldName.c_str(), why.c_str());
    sh.liftedFailed = true;
    return nullptr;
  }
  sh.liftedPass = std::move(built);
  sh.liftedOffset = liftOff;
  sh.liftedBytes = totalBytes;
  outLiftOffset = liftOff;
  outTotalBytes = totalBytes;
  return sh.liftedPass.get();
}

DawnPass* screen_shared_copy(Stage& s) {
  if (!s.dawn) return nullptr;
  StageFxCache& cache = screen_cache(s);
  if (!cache.placeCopy) {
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
    cache.placeCopy = DawnPass::create(*s.dawn, "place", same, 1, 0);
  }
  return cache.placeCopy.get();
}

DawnPass* screen_shared_tone(Stage& s, bool toSrgb) {
  if (!s.dawn) return nullptr;
  StageFxCache& cache = screen_cache(s);
  std::unique_ptr<DawnPass>& pass = cache.placeTone[toSrgb ? 1 : 0];
  if (!pass) {
    static const char* const kToSrgbWgsl = R"(
@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;
fn tone(c: vec3f) -> vec3f {
  return select(1.055 * pow(c, vec3f(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3f(0.0031308));
}
@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let p = textureSampleLevel(source, near, uv, 0.0);
  if (p.a <= 0.0) { return vec4f(0.0); }
  return vec4f(tone(clamp(p.rgb / p.a, vec3f(0.0), vec3f(1.0))) * p.a, p.a);
}
)";
    static const char* const kToLinearWgsl = R"(
@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;
fn tone(c: vec3f) -> vec3f {
  return select(pow((c + 0.055) / 1.055, vec3f(2.4)), c / 12.92, c <= vec3f(0.04045));
}
@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let p = textureSampleLevel(source, near, uv, 0.0);
  if (p.a <= 0.0) { return vec4f(0.0); }
  return vec4f(tone(clamp(p.rgb / p.a, vec3f(0.0), vec3f(1.0))) * p.a, p.a);
}
)";
    pass = DawnPass::create(*s.dawn, toSrgb ? "to sRGB" : "to linear",
                            toSrgb ? kToSrgbWgsl : kToLinearWgsl, 1, 0);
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
                                           bool withDepth, bool hdr) {
  if (!s.engine || w == 0 || h == 0) return nullptr;
  StageFxCache& cache = screen_cache(s);
  for (PooledLayerSlot& slot : cache.layerSlots) {
    if (!slot.inUse && slot.w == w && slot.h == h && slot.hdr == hdr) {
      if (withDepth && !slot.depthTarget) {
        slot.depthTarget =
            stage_make_rt(s, slot.tex, screen_pool_depth(s, w, h));
        slot.withDepth = true;
      }
      slot.inUse = true;
      slot.lastUsedFrame = s.frameCount;
      if (slot.shared) {
        slot.shared->set_origin(SharedImageOrigin::TopLeft);
        slot.shared->begin_dawn(false);
      }
      return &slot;
    }
  }
  if (!s.dawn) return nullptr;
  const SharedImageFormat fmt =
      hdr ? SharedImageFormat::RGBA16F : SharedImageFormat::BGRA8;
  auto shared = SharedImage::create(*s.dawn, w, h, fmt);
  if (!shared) return nullptr;
  WGPUTexture wgpu_tex = shared->begin_dawn(false);
  if (!wgpu_tex) return nullptr;
  Texture* tex = stage_import_texture(
      s, wgpu_tex,
      hdr ? Texture::InternalFormat::RGBA16F : Texture::InternalFormat::RGBA8,
      Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE |
          Texture::Usage::BLIT_SRC);
  PooledLayerSlot slot;
  slot.w = w, slot.h = h, slot.withDepth = withDepth, slot.hdr = hdr,
  slot.inUse = true;
  slot.lastUsedFrame = s.frameCount;
  slot.shared = std::shared_ptr<SharedImage>(std::move(shared));
  slot.tex = tex;
  slot.colorTarget = stage_make_rt(s, tex);
  if (withDepth) {
    slot.depthTarget = stage_make_rt(s, tex, screen_pool_depth(s, w, h));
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
                        const int viewport[4]) {
  if (!s.dawn) return false;
  DawnPass* pass = screen_shared_copy(s);
  if (!pass) return false;
  SharedImage* in[1] = {&src};
  return pass->draw_shared(*s.dawn, in, 1, dst, nullptr, 0, true, out_origin,
                           viewport);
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
  std::vector<filament::math::half> halves(v.begin(), v.end());
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = entry.tex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = entry.w * (uint32_t)sizeof(filament::math::half);
  layout.rowsPerImage = 1;
  const WGPUExtent3D ext{entry.w, 1, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, halves.data(),
                        halves.size() * sizeof(filament::math::half), &layout,
                        &ext);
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

  std::vector<filament::math::half> halves(al.grid, al.grid + W * H);
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = al.tex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = W * (uint32_t)sizeof(filament::math::half);
  layout.rowsPerImage = H;
  const WGPUExtent3D ext{W, H, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, halves.data(),
                        halves.size() * sizeof(filament::math::half), &layout,
                        &ext);
  al.frame = s.frameCount;
  return al.tex;
}

void screen_probe_fills_alpha(Stage& s, ScreenFx& fx) {
  if (fx.alphaProbeDone) return;
  if (!s.dawn || fx.isCompute || !fx.gpuPass || fx.source || fx.spill ||
      fx.alpha || fx.preservesZeroAlpha || fx.preservesAlpha ||
      fx.layered != 0 || fx.depthMask != 0 || fx.passes.size() > 1 ||
      !fx.targets.empty()) {
    fx.alphaProbeDone = true;
    return;
  }
  for (const std::string& nm : fx.others) {
    if (nm == "endImage" || nm == "backdrop") {
      fx.alphaProbeDone = true;
      return;
    }
  }
  SharedScreen& sh = fx.shared ? *fx.shared : screen_shared(s, fx.file);
  if (!sh.alphaProbe || !sh.pass) {
    fx.alphaProbeDone = true;
    return;
  }
  int state = sh.alphaProbe->load(std::memory_order_acquire);
  if (state >= 0) {
    const bool probed = (state == 1);
    fx.fillsAlpha = probed;
    sh.proto.fillsAlpha = probed;
    fx.alphaProbeDone = true;
    return;
  }
  if (state != -1) return;
  int expected = -1;
  if (!sh.alphaProbe->compare_exchange_strong(expected, -2,
                                              std::memory_order_acq_rel))
    return;
  StageFxCache& cache = screen_cache(s);
  constexpr uint32_t kSize = 4;
  if (!cache.probeClearTex) {
    cache.probeClearTex = s.dawn->create_texture(
        kSize, kSize, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "probe_clear");
    std::vector<uint8_t> zeros(kSize * kSize * 4, 0);
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = cache.probeClearTex;
    WGPUTexelCopyBufferLayout layout{};
    layout.bytesPerRow = kSize * 4u;
    layout.rowsPerImage = kSize;
    const WGPUExtent3D ext{kSize, kSize, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst, zeros.data(), zeros.size(),
                          &layout, &ext);
  }
  if (!cache.probeOutTex) {
    cache.probeOutTex = s.dawn->create_texture(
        kSize, kSize, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc,
        "probe_out");
  }
  std::vector<float> buf;
  if (fx.bytes > 0) {
    buf.assign(fx.bytes / 4, 0.f);
    const ScreenNumbers defaults = [](const std::string&, const std::string&,
                                      double usual) { return usual; };
    const double savedFrame[4] = {fx.frame[0], fx.frame[1], fx.frame[2],
                                  fx.frame[3]};
    const double savedPass[4] = {fx.pass[0], fx.pass[1], fx.pass[2],
                                 fx.pass[3]};
    fx.frame[0] = 0.0, fx.frame[1] = 0.0, fx.frame[2] = 1.0, fx.frame[3] = 1.0;
    fx.pass[0] = 0.0, fx.pass[1] = 0.0, fx.pass[2] = 1.0, fx.pass[3] = 1.0;
    screen_fill_parameters(s, fx, defaults, buf.data(), 0, kSize, kSize);
    std::copy(savedFrame, savedFrame + 4, fx.frame);
    std::copy(savedPass, savedPass + 4, fx.pass);
  }
  std::vector<WGPUTexture> inputs((size_t)std::max(1, fx.textureCount),
                                  cache.probeClearTex);
  DawnDrawOptions opts{};
  opts.uniform_data = buf.empty() ? nullptr : buf.data();
  opts.uniform_bytes = fx.bytes;
  opts.sampler_mode = fx.sampler;
  sh.pass->draw_ex(*s.dawn, inputs.data(), (int)inputs.size(),
                   cache.probeOutTex, opts);

  constexpr uint32_t bpr = 256;
  constexpr uint64_t total = bpr * kSize;
  WGPUBufferDescriptor bd{};
  bd.size = total;
  bd.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
  WGPUBuffer staging = wgpuDeviceCreateBuffer(s.dawn_device(), &bd);
  if (!staging) {
    sh.alphaProbe->store(0, std::memory_order_release);
    return;
  }
  WGPUCommandEncoder enc =
      wgpuDeviceCreateCommandEncoder(s.dawn_device(), nullptr);
  WGPUTexelCopyTextureInfo src{};
  src.texture = cache.probeOutTex;
  WGPUTexelCopyBufferInfo dst{};
  dst.buffer = staging;
  dst.layout.bytesPerRow = bpr;
  dst.layout.rowsPerImage = kSize;
  const WGPUExtent3D ext{kSize, kSize, 1};
  wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &ext);
  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(s.dawn_queue(), 1, &cmd);
  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);

  struct ProbeCtx {
    WGPUBuffer buf;
    std::shared_ptr<std::atomic<int>> flag;
  };
  auto* ctx = new ProbeCtx{staging, sh.alphaProbe};
  WGPUBufferMapCallbackInfo cb{};
  cb.mode = WGPUCallbackMode_AllowSpontaneous;
  cb.userdata1 = ctx;
  cb.callback = [](WGPUMapAsyncStatus st, WGPUStringView, void* u1, void*) {
    auto* c = static_cast<ProbeCtx*>(u1);
    uint8_t maxAlpha = 0;
    if (st == WGPUMapAsyncStatus_Success) {
      if (const auto* ptr = static_cast<const uint8_t*>(
              wgpuBufferGetConstMappedRange(c->buf, 0, bpr * kSize))) {
        for (uint32_t y = 0; y < kSize; ++y)
          for (uint32_t x = 0; x < kSize; ++x)
            maxAlpha = std::max(maxAlpha, ptr[y * bpr + x * 4 + 3]);
      }
      wgpuBufferUnmap(c->buf);
    }
    c->flag->store(maxAlpha > 2 ? 1 : 0, std::memory_order_release);
    wgpuBufferRelease(c->buf);
    delete c;
  };
  wgpuBufferMapAsync(staging, WGPUMapMode_Read, 0, total, cb);
}

void screen_blit_flat(Stage& s, Texture* from, RenderTarget* to, uint32_t,
                      uint32_t, const float rect[4], const float wash[4],
                      bool toLinear) {
  if (!from || !to || !s.dawn) return;
  WGPUTexture fromWgpu = stage_wgpu_of(s, from);
  WGPUTexture toWgpu = stage_wgpu_of(s, to);
  if (!fromWgpu || !toWgpu) return;
  StageFxCache& cache = screen_cache(s);
  const int mode = toLinear ? 1 : 0;
  std::unique_ptr<DawnPass>& sh = cache.flatBlit[mode];
  if (!sh) {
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
    sh = DawnPass::create(*s.dawn,
                          toLinear ? "flat_blit_linear" : "flat_blit_srgb",
                          code.c_str(), 1, 32);
  }
  if (!sh) return;
  float u[8] = {rect[0],
                rect[1],
                rect[2],
                rect[3],
                wash ? wash[0] : 0.f,
                wash ? wash[1] : 0.f,
                wash ? wash[2] : 0.f,
                wash ? wash[3] : 0.f};
  sh->draw(*s.dawn, &fromWgpu, 1, toWgpu, u, sizeof u);
}

void screen_composite(Stage& s, Texture* src, Texture* fxOut, Texture* extMask,
                      RenderTarget* to, uint32_t, uint32_t,
                      const StepComposite& comp, bool autoSelf) {
  if (!src || !fxOut || !to || !s.dawn) return;
  WGPUTexture srcW = stage_wgpu_of(s, src);
  WGPUTexture fxW = stage_wgpu_of(s, fxOut);
  WGPUTexture maskW = extMask ? stage_wgpu_of(s, extMask) : srcW;
  WGPUTexture toW = stage_wgpu_of(s, to);
  if (!srcW || !fxW || !toW) return;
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
struct CompU {
  flags: vec4<f32>,
  bg: vec4<f32>,
  mixp: vec4<f32>,
  h0: vec4<f32>,
  h1: vec4<f32>,
  h2: vec4<f32>,
};
@group(0) @binding(6) var<uniform> u: CompU;

fn blend_rgb(a: vec3<f32>, b: vec3<f32>, mode: i32) -> vec3<f32> {
  if (mode == 1) { return min(a + b, vec3<f32>(1.0)); }
  if (mode == 2) { return vec3<f32>(1.0) - (vec3<f32>(1.0) - a) * (vec3<f32>(1.0) - b); }
  if (mode == 3) { return a * b; }
  if (mode == 4) {
    let lo = 2.0 * a * b;
    let hi = vec3<f32>(1.0) - 2.0 * (vec3<f32>(1.0) - a) * (vec3<f32>(1.0) - b);
    return select(hi, lo, a < vec3<f32>(0.5));
  }
  return b;
}

fn c_hash21(p: vec2<f32>) -> f32 {
  var q = fract(p * vec2<f32>(123.34, 456.21));
  q += dot(q, q + 45.32);
  return fract(q.x * q.y);
}
fn c_hash22(p: vec2<f32>) -> vec2<f32> {
  let k = vec2<f32>(dot(p, vec2<f32>(127.1, 311.7)), dot(p, vec2<f32>(269.5, 183.3)));
  return fract(sin(k) * 43758.5453);
}
fn c_stbn(px: vec2<f32>, tFrame: f32) -> f32 {
  let g = fract(tFrame * 0.61803398875);
  let p = px + vec2<f32>(5.588238 * g * 64.0, 7.123456 * g * 64.0);
  return fract(52.9829189 * fract(dot(p, vec2<f32>(0.06711056, 0.00583715))));
}
fn c_vnoise(p: vec2<f32>) -> f32 {
  let i = floor(p);
  let f = fract(p);
  let uu = f * f * (3.0 - 2.0 * f);
  return mix(
    mix(c_hash21(i), c_hash21(i + vec2<f32>(1.0, 0.0)), uu.x),
    mix(c_hash21(i + vec2<f32>(0.0, 1.0)), c_hash21(i + vec2<f32>(1.0, 1.0)), uu.x),
    uu.y
  );
}
fn c_lin_to_oklab(c: vec3<f32>) -> vec3<f32> {
  let rgb = max(c, vec3<f32>(0.0));
  let l = pow(max(0.4122214708 * rgb.r + 0.5363325363 * rgb.g + 0.0514459929 * rgb.b, 0.0), 1.0 / 3.0);
  let m = pow(max(0.2119034982 * rgb.r + 0.6806995451 * rgb.g + 0.1073969566 * rgb.b, 0.0), 1.0 / 3.0);
  let s = pow(max(0.0883024619 * rgb.r + 0.2817188376 * rgb.g + 0.6299787005 * rgb.b, 0.0), 1.0 / 3.0);
  return vec3<f32>(
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
  );
}
fn c_oklab_to_lin(lab: vec3<f32>) -> vec3<f32> {
  let l_ = lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z;
  let m_ = lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z;
  let s_ = lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z;
  let l = l_ * l_ * l_;
  let m = m_ * m_ * m_;
  let s = s_ * s_ * s_;
  return max(vec3<f32>(
     4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
  ), vec3<f32>(0.0));
}

@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let src = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  let fx = textureSampleLevel(fxTex, fxSamp, uv, 0.0);
  let srcRgb = select(vec3<f32>(0.0), src.rgb / max(src.a, 1e-4), src.a > 1e-4);
  let fxRgb = select(vec3<f32>(0.0), fx.rgb / max(fx.a, 1e-4), fx.a > 1e-4);

  let outMode = i32(u.flags.x + 0.5);
  let maskMode = i32(u.flags.y + 0.5);
  let blendMode = i32(u.flags.z + 0.5);
  let bits = u32(u.flags.w + 0.5);
  let maskInvert = (bits & 1u) != 0u;
  let outInvert = (bits & 2u) != 0u;

  // Step 1: interpret effect output (effect / luma_mask / alpha_mask / key_black).
  var eff = fx;
  if (outMode == 1) {
    let luma = dot(clamp(fxRgb, vec3<f32>(0.0), vec3<f32>(1.0)),
                   vec3<f32>(0.2126, 0.7152, 0.0722)) * clamp(fx.a, 0.0, 1.0);
    let m = select(luma, 1.0 - luma, outInvert);
    eff = src * m;
  } else if (outMode == 2) {
    let a = clamp(fx.a, 0.0, 1.0);
    let m = select(a, 1.0 - a, outInvert);
    eff = src * m;
  } else if (outMode == 3) {
    // Unmult-style black keying: pure saturated hues keep full alpha while black becomes transparent.
    let key = max(fxRgb.r, max(fxRgb.g, fxRgb.b)) * clamp(fx.a, 0.0, 1.0);
    let m = select(key, 1.0 - key, outInvert);
    let rgb = select(vec3<f32>(0.0), clamp(fx.rgb / max(key, 1e-4), vec3<f32>(0.0), vec3<f32>(1.0)), key > 1e-4);
    eff = vec4<f32>(rgb * m, m);
  }

  // Step 2: optional background fill behind the effect output.
  if (u.bg.a > 1e-4) {
    let bgPm = vec4<f32>(u.bg.rgb * u.bg.a, u.bg.a);
    eff = eff + bgPm * (1.0 - clamp(eff.a, 0.0, 1.0));
  }

  // Step 3: blend with pre-effect input.
  var blended = eff;
  if (blendMode > 0) {
    let effA = clamp(eff.a, 0.0, 1.0);
    let srcA = clamp(src.a, 0.0, 1.0);
    let effRgb = select(vec3<f32>(0.0), eff.rgb / max(effA, 1e-4), effA > 1e-4);
    let b = blend_rgb(clamp(srcRgb, vec3<f32>(0.0), vec3<f32>(1.0)),
                      clamp(effRgb, vec3<f32>(0.0), vec3<f32>(1.0)), blendMode);
    let outRgb = src.rgb * (1.0 - effA) + eff.rgb * (1.0 - srcA) + srcA * effA * b;
    let outA = effA + srcA * (1.0 - effA);
    blended = vec4<f32>(outRgb, outA);
  }

  // Step 4: clip/mask and mix opacity (or non-additive solid collapse / ortho multiply).
  let opacity = clamp(u.mixp.x, 0.0, 1.0);
  let collapseMode = i32(u.mixp.y + 0.5);
  let tNow = u.mixp.z;
  let cScale = max(0.1, u.mixp.w);
  if (collapseMode > 0 && maskMode == 0) {
    let conflict = clamp(length(src.rgb - blended.rgb) * 1.25 + abs(src.a - blended.a), 0.0, 1.0);
    if (collapseMode == 1) {
      // Quantum STBN binary collapse: strict 0 or 1, conflict drives local instability rate.
      let tTick = floor(tNow * (3.0 + 18.0 * conflict));
      let qpx = floor(frag.xy * (0.5 / cScale));
      let nBlue = c_stbn(qpx, tTick);
      let nCluster = c_vnoise(uv * 16.0 * cScale + vec2<f32>(tNow * 0.7, -tNow * 0.5));
      let probe = mix(nBlue, nCluster, 0.32);
      return select(src, blended, probe < opacity);
    }
    if (collapseMode == 2) {
      // Critical Ising / Spinodal fractal phase separation: solid domains pulled by edges.
      let pUv = uv * vec2<f32>(1.777, 1.0) * 5.5 * cScale;
      let q = vec2<f32>(
        c_vnoise(pUv + vec2<f32>(tNow * 0.38, -tNow * 0.26)),
        c_vnoise(pUv + vec2<f32>(-tNow * 0.31 + 3.1, tNow * 0.44 + 1.7))
      );
      let r = pUv * 1.25 + (q - 0.5) * (2.5 + conflict * 1.5) + vec2<f32>(conflict * 0.55, -conflict * 0.40);
      var f = 0.46 * c_vnoise(r + vec2<f32>(tNow * 0.45, 0.0))
            + 0.28 * c_vnoise(r * 2.15 + vec2<f32>(-tNow * 0.7, tNow * 0.5))
            + 0.16 * c_vnoise(r * 4.5 + vec2<f32>(tNow * 1.15, -tNow * 0.85))
            + 0.10 * c_vnoise(r * 9.4 + vec2<f32>(-tNow * 1.7, tNow * 1.3));
      // Micro-fluctuation right on the critical domain wall (Ising Tc instability), zero-mean at p=0.5.
      let wallNoise = (c_stbn(floor(frag.xy * 0.5), floor(tNow * 15.0)) - 0.5) * 0.08;
      let field = clamp((f - 0.5) * 1.65 + 0.5 + wallNoise, 0.0, 1.0);
      return select(src, blended, field < opacity);
    }
    if (collapseMode == 3) {
      // Voronoi fault-line winner-takes-all solid subtraction.
      let gp = uv * vec2<f32>(11.0, 6.5) * cScale;
      let gi = floor(gp);
      let gf = fract(gp);
      var bestD = 99.0;
      var bestId = gi;
      for (var oy = -1; oy <= 1; oy++) {
        for (var ox = -1; ox <= 1; ox++) {
          let nb = vec2<f32>(f32(ox), f32(oy));
          let cid = gi + nb;
          let rnd = c_hash22(cid);
          let pt = nb + 0.5 + 0.42 * sin(tNow * 0.65 + 6.28318 * rnd);
          let d = length(pt - gf);
          if (d < bestD) { bestD = d; bestId = cid; }
        }
      }
      let cellTick = floor(tNow * (1.8 + 4.0 * c_hash21(bestId + 19.3)));
      let cellR = c_hash21(bestId + vec2<f32>(cellTick * 0.37, cellTick * 0.71));
      let lumDiff = (dot(blended.rgb, vec3<f32>(0.2126, 0.7152, 0.0722))
                   - dot(src.rgb, vec3<f32>(0.2126, 0.7152, 0.0722))) * 0.25;
      return select(src, blended, clamp(cellR - lumDiff, 0.0, 1.0) < opacity);
    }
    if (collapseMode == 4) {
      // Orthogonal multiplication: A's structure/luminance x B's chroma + edge winner-takes-all.
      let labA = c_lin_to_oklab(srcRgb);
      let labB = c_lin_to_oklab(fxRgb);
      let eA = length(dpdx(labA.x)) + length(dpdy(labA.x));
      let eB = length(dpdx(labB.x)) + length(dpdy(labB.x));
      let edgePickB = (eB * opacity) > (eA * (1.0 - opacity));
      let jitter = c_stbn(floor(frag.xy * 0.5), floor(tNow * 12.0));
      let swapRoles = jitter < opacity;
      let L = select(labA.x, labB.x, edgePickB);
      let ab = select(labB.yz, labA.yz, swapRoles && !edgePickB);
      let outRgb = c_oklab_to_lin(vec3<f32>(L, ab.x, ab.y));
      let outA = select(src.a, blended.a, edgePickB || (blended.a > src.a && opacity > 0.2));
      return vec4<f32>(outRgb * outA, outA);
    }
  }
  if (maskMode == 1 || maskMode == 2) {
    var m = 0.0;
    let maskEdge = (bits >> 2u) & 7u;
    let useLuma = (bits & 32u) != 0u;
    if (maskMode == 1) {
      let sa = clamp(src.a, 0.0, 1.0);
      if (maskEdge == 0u && !maskInvert) {
        // Clip effect output to the object's shape without double-multiplying anti-aliased edges.
        let scale = select(0.0, min(blended.a, sa) / max(blended.a, 1e-4), blended.a > 1e-4);
        let clipped = blended * scale;
        return mix(src, clipped, opacity);
      }
      m = select(sa, 1.0 - sa, maskInvert);
    } else {
      let ndc = vec3<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0);
      let lx = dot(u.h0.xyz, ndc);
      let ly = dot(u.h1.xyz, ndc);
      let lw = dot(u.h2.xyz, ndc);
      if (abs(lw) > 1e-6) {
        let px = lx / lw;
        let py = ly / lw;
        let muv = vec2<f32>(px * 0.5 + 0.5, 0.5 - py * 0.5);
        if (muv.x >= 0.0 && muv.x <= 1.0 && muv.y >= 0.0 && muv.y <= 1.0) {
          let mc = textureSampleLevel(maskTex, maskSamp, muv, 0.0);
          if (useLuma) {
            let lum = dot(max(mc.rgb, vec3<f32>(0.0)), vec3<f32>(0.2126, 0.7152, 0.0722));
            let hasRgb = max(mc.r, max(mc.g, mc.b)) > 1e-4;
            m = clamp(select(mc.a, lum, hasRgb), 0.0, 1.0);
          } else {
            m = clamp(mc.a, 0.0, 1.0);
          }
        }
      }
      if (maskInvert) { m = 1.0 - m; }
    }
    let p = clamp(m * opacity, 0.0, 1.0);
    if (maskEdge == 1u) {
      let thr = mix(1.001, 0.5, opacity);
      return select(src, blended, m >= thr);
    }
    if (maskEdge == 2u) {
      let conflict = clamp(length(src.rgb - blended.rgb) * 1.25 + abs(src.a - blended.a), 0.0, 1.0);
      let tTick = floor(tNow * (3.0 + 18.0 * conflict));
      let qpx = floor(frag.xy * (0.5 / cScale));
      let probe = mix(c_stbn(qpx, tTick),
                      c_vnoise(uv * 16.0 * cScale + vec2<f32>(tNow * 0.7, -tNow * 0.5)), 0.32);
      return select(src, blended, probe < p);
    }
    if (maskEdge == 3u) {
      let conflict = clamp(length(src.rgb - blended.rgb) * 1.25 + abs(src.a - blended.a), 0.0, 1.0);
      let pUv = uv * vec2<f32>(1.777, 1.0) * 5.5 * cScale;
      let q = vec2<f32>(
        c_vnoise(pUv + vec2<f32>(tNow * 0.38, -tNow * 0.26)),
        c_vnoise(pUv + vec2<f32>(-tNow * 0.31 + 3.1, tNow * 0.44 + 1.7))
      );
      let r = pUv * 1.25 + (q - 0.5) * (2.5 + conflict * 1.5);
      let f = 0.46 * c_vnoise(r + vec2<f32>(tNow * 0.45, 0.0))
            + 0.28 * c_vnoise(r * 2.15 + vec2<f32>(-tNow * 0.7, tNow * 0.5))
            + 0.16 * c_vnoise(r * 4.5 + vec2<f32>(tNow * 1.15, -tNow * 0.85))
            + 0.10 * c_vnoise(r * 9.4 + vec2<f32>(-tNow * 1.7, tNow * 1.3));
      let wall = (c_stbn(floor(frag.xy * 0.5), floor(tNow * 15.0)) - 0.5) * 0.08;
      let field = clamp((f - 0.5) * 1.65 + 0.5 + wall, 0.0, 1.0);
      return select(src, blended, field < p);
    }
    if (maskEdge == 4u) {
      let gp = uv * vec2<f32>(11.0, 6.5) * cScale;
      let gi = floor(gp);
      let gf = fract(gp);
      var bestD = 99.0;
      var bestId = gi;
      for (var oy = -1; oy <= 1; oy++) {
        for (var ox = -1; ox <= 1; ox++) {
          let nb = vec2<f32>(f32(ox), f32(oy));
          let cid = gi + nb;
          let pt = nb + 0.5 + 0.42 * sin(tNow * 0.65 + 6.28318 * c_hash22(cid));
          let d = length(pt - gf);
          if (d < bestD) { bestD = d; bestId = cid; }
        }
      }
      let cellTick = floor(tNow * (1.8 + 4.0 * c_hash21(bestId + 19.3)));
      let cellR = c_hash21(bestId + vec2<f32>(cellTick * 0.37, cellTick * 0.71));
      return select(src, blended, cellR < p);
    }
    return mix(src, blended, p);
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
  const uint32_t bits =
      (comp.maskInvert ? 1u : 0u) | (comp.outputInvert ? 2u : 0u) |
      (((uint32_t)(comp.maskEdgeMode & 7u)) << 2u) |
      (!comp.maskFieldName.empty() ? 32u : 0u);
  float u[24] = {
      (float)comp.outputMode,
      (float)effMask,
      (float)comp.blendMode,
      (float)bits,
      comp.bgColor[0],
      comp.bgColor[1],
      comp.bgColor[2],
      comp.bgOpacity,
      comp.opacity,
      (float)comp.collapseMode,
      (float)s.now,
      comp.collapseScale,
      comp.maskHomography[0],
      comp.maskHomography[1],
      comp.maskHomography[2],
      comp.maskHomography[3],
      comp.maskHomography[4],
      comp.maskHomography[5],
      comp.maskHomography[6],
      comp.maskHomography[7],
      comp.maskHomography[8],
      comp.maskHomography[9],
      comp.maskHomography[10],
      comp.maskHomography[11],
  };
  WGPUTexture texs[3] = {srcW, fxW, maskW};
  sh->draw(*s.dawn, texs, 3, toW, u, sizeof u);
}

void screen_project_backdrop(Stage& s, Texture* backdrop, RenderTarget* to,
                             uint32_t, uint32_t, const float hMat[12],
                             float toneKeep) {
  if (!backdrop || !to || !s.dawn) return;
  WGPUTexture backW = stage_wgpu_of(s, backdrop);
  WGPUTexture toW = stage_wgpu_of(s, to);
  if (!backW || !toW) return;
  StageFxCache& cache = screen_cache(s);
  std::unique_ptr<DawnPass>& sh = cache.backdropProject;
  if (!sh) {
    static const char* const kCode = R"(
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
struct ProjU {
  h0: vec4<f32>,
  h1: vec4<f32>,
  h2: vec4<f32>,
};
@group(0) @binding(2) var<uniform> u: ProjU;

fn tone(c: vec3<f32>) -> vec3<f32> {
  return select(1.055 * pow(c, vec3<f32>(1.0 / 2.4)) - 0.055,
                c * 12.92, c <= vec3<f32>(0.0031308));
}

// Forward Khronos PBR Neutral tone mapper (exact inverse of `toneKeepLinear`),
// recovering linear sRGB from `view_behind` before the sheet reapplies toneKeep.
fn undo_tone_keep(x: vec3<f32>) -> vec3<f32> {
  let sRGBTo2020 = mat3x3<f32>(
    vec3<f32>(0.6274039, 0.0690973, 0.0163914),
    vec3<f32>(0.3292830, 0.9195404, 0.0880133),
    vec3<f32>(0.0433131, 0.0113623, 0.8955953)
  );
  let rec2020ToSRGB = mat3x3<f32>(
    vec3<f32>( 1.6604910, -0.1245505, -0.0181508),
    vec3<f32>(-0.5876411,  1.1328999, -0.1005789),
    vec3<f32>(-0.0728499, -0.0083494,  1.1187297)
  );
  var c = max(sRGBTo2020 * max(x, vec3<f32>(0.0)), vec3<f32>(0.0));
  let xMin = min(c.r, min(c.g, c.b));
  let off = select(0.04, xMin - 6.25 * xMin * xMin, xMin < 0.08);
  c = max(c - vec3<f32>(off), vec3<f32>(0.0));
  let peak = max(c.r, max(c.g, c.b));
  if (peak > 0.76) {
    let d = 0.24;
    let newPeak = 1.0 - (d * d) / (peak + d - 0.76);
    c = c * (newPeak / peak);
    let g = 1.0 - 1.0 / (0.15 * (peak - newPeak) + 1.0);
    c = mix(c, vec3<f32>(newPeak), g);
  }
  return max(rec2020ToSRGB * c, vec3<f32>(0.0));
}

@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let ndc = vec3<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0);
  let cx = dot(u.h0.xyz, ndc);
  let cy = dot(u.h1.xyz, ndc);
  let cw = dot(u.h2.xyz, ndc);
  if (abs(cw) <= 1e-6) { return vec4<f32>(0.0); }
  let buv = vec2<f32>((cx / cw) * 0.5 + 0.5, 0.5 - (cy / cw) * 0.5);
  if (buv.x < 0.0 || buv.x > 1.0 || buv.y < 0.0 || buv.y > 1.0) {
    return vec4<f32>(0.0);
  }
  let p = textureSampleLevel(srcTex, srcSamp, buv, 0.0);
  if (p.a <= 0.0) { return vec4<f32>(0.0); }
  var lin = max(p.rgb / p.a, vec3<f32>(0.0));
  if (u.h0.w > 0.5) {
    lin = undo_tone_keep(lin);
  }
  return vec4<f32>(tone(clamp(lin, vec3<f32>(0.0), vec3<f32>(1.0))) * p.a, p.a);
}
)";
    std::string why;
    sh = DawnPass::create(*s.dawn, "backdrop_project", kCode, 1, 48, {}, &why);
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

bool screen_render_mesh_mask(Stage& s, const Mesh* mesh,
                             const filament::math::mat4f& place,
                             filament::Camera* cam, RenderTarget* to,
                             uint32_t w, uint32_t h) {
  if (!mesh || !mesh->vb || !mesh->ib || mesh->idx.empty() || !cam || !to ||
      !s.engine || !s.renderer)
    return false;
  StageFxCache& cache = screen_cache(s);
  if (!cache.maskMat) {
    filament::Material* base = material(s, "matte.filamat");
    if (!base) return false;
    cache.maskMat = base->createInstance();
    cache.maskMat->setParameter(
        "picture", white_point(s),
        filament::TextureSampler(filament::TextureSampler::MinFilter::LINEAR,
                                 filament::TextureSampler::MagFilter::LINEAR));
    cache.maskMat->setParameter("byLight", 0.f);
    cache.maskMat->setParameter("strength", 1.f);
  }
  if (!cache.maskScene) cache.maskScene = s.engine->createScene();
  if (!cache.maskView) {
    cache.maskView = s.engine->createView();
    cache.maskView->setScene(cache.maskScene);
    cache.maskView->setPostProcessingEnabled(false);
    cache.maskView->setBlendMode(filament::View::BlendMode::TRANSLUCENT);
  }
  auto& rm = s.engine->getRenderableManager();
  auto& tm = s.engine->getTransformManager();
  utils::Entity ent;
  if (cache.maskUsed < cache.maskPool.size()) {
    ent = cache.maskPool[cache.maskUsed++];
    rm.setGeometryAt(rm.getInstance(ent), 0,
                     filament::RenderableManager::PrimitiveType::TRIANGLES,
                     mesh->vb, mesh->ib, 0, mesh->idx.size());
    tm.setTransform(tm.getInstance(ent), place);
  } else {
    ent = utils::EntityManager::get().create();
    filament::RenderableManager::Builder(1)
        .geometry(0, filament::RenderableManager::PrimitiveType::TRIANGLES,
                  mesh->vb, mesh->ib, 0, mesh->idx.size())
        .material(0, cache.maskMat)
        .culling(false)
        .castShadows(false)
        .receiveShadows(false)
        .build(*s.engine, ent);
    tm.create(ent, {}, place);
    cache.maskPool.push_back(ent);
    ++cache.maskUsed;
  }
  cache.maskScene->addEntity(ent);

  const auto clearWas = s.renderer->getClearOptions();
  auto clear = clearWas;
  clear.clearColor = {0, 0, 0, 0};
  clear.clear = true;
  clear.discard = true;
  s.renderer->setClearOptions(clear);
  cache.maskView->setCamera(cam);
  cache.maskView->setViewport({0, 0, w, h});
  cache.maskView->setRenderTarget(to);
  filament_render_offscreen(s, cache.maskView);
  filament_sync_submit(s);
  cache.maskView->setRenderTarget(nullptr);
  s.renderer->setClearOptions(clearWas);
  cache.maskScene->remove(ent);
  return true;
}

void screen_release_temporal(Stage& s, ScreenStack& st) {
  if (!st.temporalRing && !st.temporalPrevOut && !st.temporalPrevSrc) return;
  release_wgpu_texture(s.dawn.get(), st.temporalRing);
  release_wgpu_texture(s.dawn.get(), st.temporalPrevOut);
  release_wgpu_texture(s.dawn.get(), st.temporalPrevSrc);
  st.temporalW = st.temporalH = 0;
  st.temporalHead = -1;
  st.temporalFilled = 0;
  st.temporalAllocMode = 0;
  st.temporalLastTime = -1e9;
}

bool screen_apply_temporal(Stage& s, ScreenStack& st, Texture* curTex,
                           RenderTarget* outRt, uint32_t w, uint32_t h,
                           filament::Camera* cam) {
  if (!s.dawn || !curTex || !outRt || st.temporalMode == 0 || w == 0 || h == 0)
    return false;
  WGPUTexture curW = stage_wgpu_of(s, curTex);
  WGPUTexture outW = stage_wgpu_of(s, outRt);
  if (!curW || !outW) return false;
  DawnPass* copyPass = screen_shared_copy(s);
  if (!copyPass) return false;

  static constexpr uint32_t kRingDepth = 24;
  StageFxCache& cache = screen_cache(s);
  const bool resized = (st.temporalW != w || st.temporalH != h);
  const bool modeChanged = (st.temporalAllocMode != st.temporalMode);
  if (resized) {
    release_wgpu_texture(s.dawn.get(), st.temporalRing);
    release_wgpu_texture(s.dawn.get(), st.temporalPrevOut);
    release_wgpu_texture(s.dawn.get(), st.temporalPrevSrc);
    st.temporalW = w;
    st.temporalH = h;
    st.temporalHead = -1;
    st.temporalFilled = 0;
  } else if (modeChanged) {
    // Release buffers unused by the new temporal mode (e.g. 24-slice ring) and
    // reset history so newly allocated textures are never sampled uninitialized.
    if (st.temporalMode != 2) release_wgpu_texture(s.dawn.get(), st.temporalRing);
    if (st.temporalMode != 1 && st.temporalMode != 3)
      release_wgpu_texture(s.dawn.get(), st.temporalPrevSrc);
    st.temporalHead = -1;
    st.temporalFilled = 0;
  }
  st.temporalAllocMode = st.temporalMode;

  const WGPUTextureUsage bufUsage =
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding;
  if (!st.temporalPrevOut) {
    st.temporalPrevOut = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA16Float, bufUsage, "temporal_prev_out");
  }
  if ((st.temporalMode == 1 || st.temporalMode == 3) && !st.temporalPrevSrc) {
    st.temporalPrevSrc = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA16Float, bufUsage, "temporal_prev_src");
  }
  if (st.temporalMode == 2 && !st.temporalRing) {
    st.temporalRing = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA16Float, bufUsage, "temporal_ring",
        kRingDepth);
  }
  if (!st.temporalPrevOut ||
      (st.temporalMode == 2 && !st.temporalRing) ||
      ((st.temporalMode == 1 || st.temporalMode == 3) && !st.temporalPrevSrc))
    return false;

  const double dt = s.now - st.temporalLastTime;
  const bool jumped =
      (st.temporalLastTime > -1e8) && (dt < -1e-6 || dt > 0.25);
  const bool shouldReset = resized || modeChanged || st.temporalHead < 0 ||
                           (jumped && st.temporalSeek == 0);

  // Redraw at the identical timestamp without advancing history or decaying feedback.
  if (!shouldReset && std::fabs(dt) <= 1e-6) {
    copyPass->draw(*s.dawn, &st.temporalPrevOut, 1, outW);
    return true;
  }

  // Project optional external driver field into stage space (w x h).
  PooledTarget* driverPool = nullptr;
  PooledLayerSlot* driverMeshSlot = nullptr;
  WGPUTexture driverW = curW;
  bool hasExtDriver = false;
  if (st.temporalFieldTex) {
    WGPUTexture extW = stage_wgpu_of(s, st.temporalFieldTex);
    if (extW) {
      if (!cache.temporalDriverPass) {
        static const char* const kDrvWgsl = R"(
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
struct DrvU {
  h0: vec4<f32>,
  h1: vec4<f32>,
  h2: vec4<f32>,
};
@group(0) @binding(2) var<uniform> u: DrvU;
@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let ndc = vec3<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0);
  let lx = dot(u.h0.xyz, ndc);
  let ly = dot(u.h1.xyz, ndc);
  let lw = dot(u.h2.xyz, ndc);
  if (abs(lw) <= 1e-6) { return vec4<f32>(0.0); }
  let muv = vec2<f32>((lx / lw) * 0.5 + 0.5, 0.5 - (ly / lw) * 0.5);
  if (muv.x < 0.0 || muv.x > 1.0 || muv.y < 0.0 || muv.y > 1.0) {
    return vec4<f32>(0.0);
  }
  return textureSampleLevel(srcTex, srcSamp, muv, 0.0);
}
)";
        std::string why;
        cache.temporalDriverPass = DawnPass::create(
            *s.dawn, "temporal_driver", kDrvWgsl, 1, 48, {}, &why);
        if (!cache.temporalDriverPass)
          std::fprintf(stderr, "temporal_driver compile failed: %s\n",
                       why.c_str());
      }
      if (cache.temporalDriverPass) {
        driverPool = screen_pool_acquire_target(s, w, h, true);
        if (driverPool && driverPool->wgpu) {
          cache.temporalDriverPass->draw(*s.dawn, &extW, 1, driverPool->wgpu,
                                         st.temporalFieldH,
                                         sizeof(st.temporalFieldH));
          driverW = driverPool->wgpu;
          hasExtDriver = true;
        }
      }
    }
  } else if (st.temporalFieldMesh && cam) {
    driverMeshSlot = screen_pool_acquire_layer(s, w, h, false, false);
    if (driverMeshSlot &&
        screen_render_mesh_mask(s, st.temporalFieldMesh, st.temporalFieldPlace,
                                cam, driverMeshSlot->colorTarget, w, h)) {
      if (WGPUTexture mw = stage_wgpu_of(s, driverMeshSlot->tex)) {
        driverW = mw;
        hasExtDriver = true;
      }
    }
  }

  const auto cleanup = [&]() {
    if (driverPool) screen_pool_release_target(s, driverPool);
    if (driverMeshSlot) screen_pool_release_layer(s, driverMeshSlot);
  };

  if (shouldReset) {
    copyPass->draw(*s.dawn, &curW, 1, outW);
    copyPass->draw(*s.dawn, &curW, 1, st.temporalPrevOut);
    if (st.temporalPrevSrc)
      copyPass->draw(*s.dawn, &driverW, 1, st.temporalPrevSrc);
    if (st.temporalMode == 2 && st.temporalRing) {
      DawnDrawOptions ro{};
      ro.target_layer = 0;
      copyPass->draw_ex(*s.dawn, &curW, 1, st.temporalRing, ro);
    }
    st.temporalHead = 0;
    st.temporalFilled = 1;
    st.temporalLastTime = s.now;
    cleanup();
    return true;
  }

  const float amount = std::clamp(st.temporalAmount, 0.f, 1.f);
  if (st.temporalMode == 2) {
    // 24-frame 2DArray ring-buffer pixel slit-scan.
    st.temporalHead = (st.temporalHead + 1) % (int)kRingDepth;
    st.temporalFilled = std::min((int)kRingDepth, st.temporalFilled + 1);
    DawnDrawOptions ro{};
    ro.target_layer = (uint32_t)st.temporalHead;
    copyPass->draw_ex(*s.dawn, &curW, 1, st.temporalRing, ro);

    if (!cache.temporalPass[1]) {
      static const char* const kSlitWgsl = R"(
@group(0) @binding(0) var ringTex: texture_2d_array<f32>;
@group(0) @binding(1) var ringSamp: sampler;
@group(0) @binding(2) var drvTex: texture_2d<f32>;
@group(0) @binding(3) var drvSamp: sampler;
struct SlitU {
  p: vec4<f32>, // x=head, y=filled, z=amount, w=hasExt
};
@group(0) @binding(4) var<uniform> u: SlitU;
@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let head = i32(u.p.x + 0.5);
  let filled = max(i32(u.p.y + 0.5), 1);
  let amount = clamp(u.p.z, 0.0, 1.0);
  var fieldVal = uv.y;
  if (u.p.w > 0.5) {
    let d = textureSampleLevel(drvTex, drvSamp, uv, 0.0);
    let lum = dot(max(d.rgb, vec3<f32>(0.0)), vec3<f32>(0.2126, 0.7152, 0.0722));
    let srgbLum = pow(clamp(lum, 0.0, 1.0), 0.4545);
    fieldVal = clamp(select(d.a, srgbLum, lum > 1e-4), 0.0, 1.0);
  }
  let lag = fieldVal * amount * f32(filled - 1);
  let d0 = i32(floor(lag));
  let d1 = min(d0 + 1, filled - 1);
  let frac = fract(lag);
  let s0 = (head - d0 + 24) % 24;
  let s1 = (head - d1 + 24) % 24;
  let c0 = textureSampleLevel(ringTex, ringSamp, uv, s0, 0.0);
  let c1 = textureSampleLevel(ringTex, ringSamp, uv, s1, 0.0);
  return mix(c0, c1, frac);
}
)";
      DawnPassOptions opts{};
      opts.layered_mask = 1u;
      std::string why;
      cache.temporalPass[1] = DawnPass::create(
          *s.dawn, "temporal_slitscan", kSlitWgsl, 2, 16, opts, &why);
      if (!cache.temporalPass[1])
        std::fprintf(stderr, "temporal_slitscan compile failed: %s\n",
                     why.c_str());
    }
    if (cache.temporalPass[1]) {
      float u[4] = {(float)st.temporalHead, (float)st.temporalFilled, amount,
                    hasExtDriver ? 1.f : 0.f};
      WGPUTexture ins[2] = {st.temporalRing, driverW};
      cache.temporalPass[1]->draw(*s.dawn, ins, 2, outW, u, sizeof u);
    } else {
      copyPass->draw(*s.dawn, &curW, 1, outW);
    }
    copyPass->draw(*s.dawn, &outW, 1, st.temporalPrevOut);
    st.temporalLastTime = s.now;
    cleanup();
    return true;
  }

  // Mode 1 (feedback) and Mode 3 (GPU optical-flow datamosh).
  if (!cache.temporalPass[0]) {
    static const char* const kTempWgsl = R"(
@group(0) @binding(0) var curTex: texture_2d<f32>;
@group(0) @binding(1) var curSamp: sampler;
@group(0) @binding(2) var prevOutTex: texture_2d<f32>;
@group(0) @binding(3) var prevOutSamp: sampler;
@group(0) @binding(4) var drvCurTex: texture_2d<f32>;
@group(0) @binding(5) var drvCurSamp: sampler;
@group(0) @binding(6) var drvPrevTex: texture_2d<f32>;
@group(0) @binding(7) var drvPrevSamp: sampler;
struct TempU {
  p: vec4<f32>, // x=mode (1=feedback,3=datamosh), y=amount, z=hasExt, w=time
};
@group(0) @binding(8) var<uniform> u: TempU;

fn clean_rgba(c: vec4<f32>) -> vec4<f32> {
  // Guard RGBA16F feedback buffers against NaN/Inf persistence across frames.
  let safe = select(vec4<f32>(0.0), c, c == c);
  return clamp(safe, vec4<f32>(-16.0), vec4<f32>(16.0));
}

fn drv_val(t: texture_2d<f32>, s: sampler, uv: vec2<f32>) -> f32 {
  let c = clean_rgba(textureSampleLevel(t, s, clamp(uv, vec2<f32>(0.0), vec2<f32>(1.0)), 0.0));
  let lum = dot(max(c.rgb, vec3<f32>(0.0)), vec3<f32>(0.2126, 0.7152, 0.0722));
  return pow(clamp(lum, 0.0, 1.0), 0.4545) * 0.75 + clamp(c.a, 0.0, 1.0) * 0.25;
}

fn lk_flow(uv: vec2<f32>, texel: vec2<f32>, stride: f32) -> vec2<f32> {
  var sxx = 0.0;
  var syy = 0.0;
  var sxy = 0.0;
  var sxt = 0.0;
  var syt = 0.0;
  let step = texel * stride;
  for (var j = -1; j <= 1; j = j + 1) {
    for (var i = -1; i <= 1; i = i + 1) {
      let q = uv + vec2<f32>(f32(i), f32(j)) * step;
      let iC = drv_val(drvCurTex, drvCurSamp, q);
      let iP = drv_val(drvPrevTex, drvPrevSamp, q);
      let ix = 0.25 * (
        drv_val(drvCurTex, drvCurSamp, q + vec2<f32>(step.x, 0.0)) -
        drv_val(drvCurTex, drvCurSamp, q - vec2<f32>(step.x, 0.0)) +
        drv_val(drvPrevTex, drvPrevSamp, q + vec2<f32>(step.x, 0.0)) -
        drv_val(drvPrevTex, drvPrevSamp, q - vec2<f32>(step.x, 0.0))
      );
      let iy = 0.25 * (
        drv_val(drvCurTex, drvCurSamp, q + vec2<f32>(0.0, step.y)) -
        drv_val(drvCurTex, drvCurSamp, q - vec2<f32>(0.0, step.y)) +
        drv_val(drvPrevTex, drvPrevSamp, q + vec2<f32>(0.0, step.y)) -
        drv_val(drvPrevTex, drvPrevSamp, q - vec2<f32>(0.0, step.y))
      );
      let it = iC - iP;
      sxx = sxx + ix * ix;
      syy = syy + iy * iy;
      sxy = sxy + ix * iy;
      sxt = sxt + ix * it;
      syt = syt + iy * it;
    }
  }
  let reg = 0.006;
  let a = sxx + reg;
  let d = syy + reg;
  let det = a * d - sxy * sxy;
  if (det < 1e-6) { return vec2<f32>(0.0); }
  let vx = -(d * sxt - sxy * syt) / det;
  let vy = -(-sxy * sxt + a * syt) / det;
  return clamp(vec2<f32>(vx, vy), vec2<f32>(-2.5), vec2<f32>(2.5)) * step;
}

@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let dim = vec2<f32>(textureDimensions(curTex, 0));
  let texel = 1.0 / max(dim, vec2<f32>(1.0));
  let mode = i32(u.p.x + 0.5);
  let amount = clamp(u.p.y, 0.0, 1.0);
  let hasExt = u.p.z > 0.5;
  let cur = clean_rgba(textureSampleLevel(curTex, curSamp, uv, 0.0));

  if (mode == 1) {
    let baseDecay = mix(0.0, 0.96, amount);
    var offset = vec2<f32>(0.0);
    var localDecay = baseDecay;
    if (hasExt) {
      let d0 = drv_val(drvCurTex, drvCurSamp, uv);
      let dx = drv_val(drvCurTex, drvCurSamp, uv + vec2<f32>(texel.x * 3.0, 0.0)) -
               drv_val(drvCurTex, drvCurSamp, uv - vec2<f32>(texel.x * 3.0, 0.0));
      let dy = drv_val(drvCurTex, drvCurSamp, uv + vec2<f32>(0.0, texel.y * 3.0)) -
               drv_val(drvCurTex, drvCurSamp, uv - vec2<f32>(0.0, texel.y * 3.0));
      offset = vec2<f32>(dx, dy) * texel * 10.0 * amount;
      localDecay = baseDecay * (0.40 + 0.60 * d0);
    }
    let prev = clean_rgba(textureSampleLevel(prevOutTex, prevOutSamp,
                                  clamp(uv + offset, vec2<f32>(0.0), vec2<f32>(1.0)), 0.0));
    let hold = prev * localDecay;
    let overTrail = cur + hold * (1.0 - clamp(cur.a, 0.0, 1.0));
    let opaqueEcho = mix(cur, max(hold, cur * 0.5 + hold * 0.5), localDecay * 0.68);
    return mix(overTrail, opaqueEcho, clamp(cur.a, 0.0, 1.0) * clamp(hold.a, 0.0, 1.0) * 0.72);
  }

  // Mode 3: GPU Lucas-Kanade optical-flow P-frame datamosh advection.
  // Combine fine per-pixel flow and 12px macroblock-quantized flow for crisp motion-vector melt.
  let blkUv = (floor(frag.xy / 12.0) * 12.0 + 6.0) * texel;
  let fineFlow = lk_flow(uv, texel, 3.0);
  let coarseFlow = lk_flow(blkUv, texel, 9.0);
  let flow = (fineFlow * 0.45 + coarseFlow * 0.85) * (0.8 + amount * 1.6);
  let advUv = clamp(uv - flow, vec2<f32>(0.0), vec2<f32>(1.0));
  let adv = clean_rgba(textureSampleLevel(prevOutTex, prevOutSamp, advUv, 0.0));
  let motion = clamp(length(flow * dim) * 0.14, 0.0, 1.0);
  // High amount freezes the I-frame and lets motion vectors drag pixels across frames.
  let baseRefresh = mix(1.0, 0.015, pow(amount, 0.65));
  let refresh = select(baseRefresh * (1.0 - 0.8 * motion), 0.0, amount >= 0.995);
  return mix(adv, cur, clamp(refresh, 0.0, 1.0));
}
)";
    std::string why;
    cache.temporalPass[0] = DawnPass::create(
        *s.dawn, "temporal_feedback_mosh", kTempWgsl, 4, 16, {}, &why);
    if (!cache.temporalPass[0])
      std::fprintf(stderr, "temporal_feedback_mosh compile failed: %s\n",
                   why.c_str());
  }
  if (cache.temporalPass[0]) {
    float u[4] = {(float)st.temporalMode, amount, hasExtDriver ? 1.f : 0.f,
                  (float)s.now};
    WGPUTexture ins[4] = {curW, st.temporalPrevOut, driverW, st.temporalPrevSrc};
    cache.temporalPass[0]->draw(*s.dawn, ins, 4, outW, u, sizeof u);
  } else {
    copyPass->draw(*s.dawn, &curW, 1, outW);
  }
  copyPass->draw(*s.dawn, &outW, 1, st.temporalPrevOut);
  copyPass->draw(*s.dawn, &driverW, 1, st.temporalPrevSrc);
  st.temporalLastTime = s.now;
  cleanup();
  return true;
}

bool screen_project_mask_to_wgpu(Stage& s, Texture* srcTex, WGPUTexture dstWgpu,
                                 const float hMat[12]) {
  if (!s.dawn || !srcTex || !dstWgpu) return false;
  WGPUTexture extW = stage_wgpu_of(s, srcTex);
  if (!extW) return false;
  StageFxCache& cache = screen_cache(s);
  if (!cache.temporalDriverPass) {
    static const char* const kDrvWgsl = R"(
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
struct DrvU {
  h0: vec4<f32>,
  h1: vec4<f32>,
  h2: vec4<f32>,
};
@group(0) @binding(2) var<uniform> u: DrvU;
@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let ndc = vec3<f32>(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0);
  let lx = dot(u.h0.xyz, ndc);
  let ly = dot(u.h1.xyz, ndc);
  let lw = dot(u.h2.xyz, ndc);
  if (abs(lw) <= 1e-6) { return vec4<f32>(0.0); }
  let muv = vec2<f32>((lx / lw) * 0.5 + 0.5, 0.5 - (ly / lw) * 0.5);
  if (muv.x < 0.0 || muv.x > 1.0 || muv.y < 0.0 || muv.y > 1.0) {
    return vec4<f32>(0.0);
  }
  return textureSampleLevel(srcTex, srcSamp, muv, 0.0);
}
)";
    std::string why;
    cache.temporalDriverPass = DawnPass::create(
        *s.dawn, "temporal_driver", kDrvWgsl, 1, 48, {}, &why);
    if (!cache.temporalDriverPass) return false;
  }
  return cache.temporalDriverPass->draw(*s.dawn, &extW, 1, dstWgpu, hMat,
                                        12 * sizeof(float));
}

bool screen_unpack_depth_to_wgpu(Stage& s, Texture* depthTex,
                                 WGPUTexture dstWgpu) {
  if (!s.dawn || !depthTex || !dstWgpu) return false;
  WGPUTexture depthW = stage_wgpu_of(s, depthTex);
  if (!depthW) return false;
  StageFxCache& cache = screen_cache(s);
  if (!cache.depthUnpackPass) {
    static const char* const kDepthWgsl = R"(
@group(0) @binding(0) var depthTex: texture_depth_2d;
@group(0) @binding(1) var depthSamp: sampler_comparison;
@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let dim = vec2<i32>(textureDimensions(depthTex, 0));
  let p = clamp(vec2<i32>(uv * vec2<f32>(dim)), vec2<i32>(0), max(dim - vec2<i32>(1), vec2<i32>(0)));
  let d = clamp(textureLoad(depthTex, p, 0), 0.0, 1.0);
  return vec4<f32>(d, d, d, 1.0);
}
)";
    DawnPassOptions opts{};
    opts.depth_mask = 1u;
    std::string why;
    cache.depthUnpackPass = DawnPass::create(
        *s.dawn, "depth_unpack_field", kDepthWgsl, 1, 0, opts, &why);
    if (!cache.depthUnpackPass) return false;
  }
  return cache.depthUnpackPass->draw(*s.dawn, &depthW, 1, dstWgpu);
}

void screen_deposit_field(Stage& s, const std::string& name, Texture* srcTex,
                          uint8_t mode, uint8_t semantics, uint32_t w,
                          uint32_t h) {
  if (!s.dawn || !s.engine || name.empty() || !srcTex || w == 0 || h == 0)
    return;
  WGPUTexture srcW = stage_wgpu_of(s, srcTex);
  if (!srcW) return;
  StageFxCache& cache = screen_cache(s);
  DepositedField& df = cache.depositedFields[name];
  if (!df.wgpu || df.w != w || df.h != h) {
    if (df.tex) {
      stage_destroy_texture(s, df.tex);
      filament_sync_submit(s);
    }
    release_wgpu_texture(s.dawn.get(), df.wgpu);
    df.w = w;
    df.h = h;
    df.wgpu = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA16Float,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
            WGPUTextureUsage_CopySrc,
        ("deposit_" + name).c_str());
    df.tex = stage_import_texture(
        s, df.wgpu, Texture::InternalFormat::RGBA16F,
        Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
    df.hasWritten = false;
    df.writtenFrame = 0;
  }
  if (!df.wgpu) return;

  if (!cache.depositPass[0]) {
    static const char* const kDepWgsl = R"(
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
struct DepU {
  p: vec4<f32>, // x=semantics (0=display, 1=linear, 2=data)
};
@group(0) @binding(2) var<uniform> u: DepU;
fn lin_to_srgb(c: vec3<f32>) -> vec3<f32> {
  return select(1.055 * pow(max(c, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.4)) - 0.055,
                c * 12.92, c <= vec3<f32>(0.0031308));
}
@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let c = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  let sem = i32(u.p.x + 0.5);
  if (sem == 0) {
    let a = clamp(c.a, 0.0, 1.0);
    let rgb = select(vec3<f32>(0.0), c.rgb / max(a, 1e-4), a > 1e-4);
    return vec4<f32>(lin_to_srgb(clamp(rgb, vec3<f32>(0.0), vec3<f32>(1.0))) * a, a);
  }
  return c;
}
)";
    std::string why;
    cache.depositPass[0] = DawnPass::create(
        *s.dawn, "deposit_field", kDepWgsl, 1, 16, {}, &why);
    if (!cache.depositPass[0]) return;
  }

  const bool firstThisFrame = !df.hasWritten || df.writtenFrame != s.frameCount;
  float u[4] = {(float)semantics, 0.f, 0.f, 0.f};

  if (firstThisFrame || mode == 2) {
    DawnDrawOptions opts{};
    opts.uniform_data = u;
    opts.uniform_bytes = sizeof u;
    opts.clear_target = true;
    opts.blend_override = (int)DawnBlend::Replace;
    cache.depositPass[0]->draw_ex(*s.dawn, &srcW, 1, df.wgpu, opts);
  } else if (mode == 1) {
    // Max accumulation via transient copy of existing deposited Field.
    if (!cache.depositPass[1]) {
      static const char* const kMaxWgsl = R"(
@group(0) @binding(0) var prevTex: texture_2d<f32>;
@group(0) @binding(1) var prevSamp: sampler;
@group(0) @binding(2) var srcTex: texture_2d<f32>;
@group(0) @binding(3) var srcSamp: sampler;
struct DepU {
  p: vec4<f32>,
};
@group(0) @binding(4) var<uniform> u: DepU;
fn lin_to_srgb(c: vec3<f32>) -> vec3<f32> {
  return select(1.055 * pow(max(c, vec3<f32>(0.0)), vec3<f32>(1.0 / 2.4)) - 0.055,
                c * 12.92, c <= vec3<f32>(0.0031308));
}
@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let p = textureSampleLevel(prevTex, prevSamp, uv, 0.0);
  var c = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  if (i32(u.p.x + 0.5) == 0) {
    let a = clamp(c.a, 0.0, 1.0);
    let rgb = select(vec3<f32>(0.0), c.rgb / max(a, 1e-4), a > 1e-4);
    c = vec4<f32>(lin_to_srgb(clamp(rgb, vec3<f32>(0.0), vec3<f32>(1.0))) * a, a);
  }
  return max(p, c);
}
)";
      std::string why;
      cache.depositPass[1] = DawnPass::create(
          *s.dawn, "deposit_field_max", kMaxWgsl, 2, 16, {}, &why);
    }
    PooledTarget* prevCopy = screen_pool_acquire_target(s, w, h, true);
    DawnPass* copyPass = screen_shared_copy(s);
    if (prevCopy && prevCopy->wgpu && copyPass && cache.depositPass[1]) {
      copyPass->draw(*s.dawn, &df.wgpu, 1, prevCopy->wgpu);
      WGPUTexture ins[2] = {prevCopy->wgpu, srcW};
      cache.depositPass[1]->draw(*s.dawn, ins, 2, df.wgpu, u, sizeof u);
    }
    if (prevCopy) screen_pool_release_target(s, prevCopy);
  } else {
    DawnDrawOptions opts{};
    opts.uniform_data = u;
    opts.uniform_bytes = sizeof u;
    opts.clear_target = false;
    opts.blend_override =
        (int)(mode == 3 ? DawnBlend::AlphaOver : DawnBlend::Add);
    cache.depositPass[0]->draw_ex(*s.dawn, &srcW, 1, df.wgpu, opts);
  }
  df.semantics = semantics;
  df.hasWritten = true;
  df.writtenFrame = s.frameCount;
  df.lastUsedFrame = s.frameCount;
}

WGPUTexture screen_read_deposited_field_wgpu(Stage& s,
                                             const std::string& name) {
  if (!s.fxCache || name.empty()) return nullptr;
  const auto it = s.fxCache->depositedFields.find(name);
  if (it == s.fxCache->depositedFields.end() || !it->second.hasWritten ||
      it->second.writtenFrame != s.frameCount)
    return nullptr;
  it->second.lastUsedFrame = s.frameCount;
  return it->second.wgpu;
}

Texture* screen_read_deposited_field_tex(Stage& s, const std::string& name) {
  if (!s.fxCache || name.empty()) return nullptr;
  const auto it = s.fxCache->depositedFields.find(name);
  if (it == s.fxCache->depositedFields.end() || !it->second.hasWritten ||
      it->second.writtenFrame != s.frameCount)
    return nullptr;
  it->second.lastUsedFrame = s.frameCount;
  return it->second.tex;
}

}  // namespace motolii
