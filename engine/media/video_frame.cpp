// Showing a decoded frame: the surface the decoder hands over is shared with
// Filament without a copy, or copied when it cannot be shared, and the layer's
// ground colour and key are read from it.

#include <filament/TextureSampler.h>
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <gst/video/video.h>

#include "stage/render/render_layers.h"
#include "media/video_layer.h"

namespace motolii {

using filament::Engine;
using filament::Texture;
using filament::TextureSampler;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

// Number of decoder surfaces that are currently shared with Filament.
std::atomic<long> video_shared{0};

// Releases a batch of shared surfaces with a single filament_sync_submit.
void video_give_back_batch(Stage& s, const std::vector<Video::Planes*>& batch) {
  if (batch.empty()) return;
  struct Pending {
    WGPUTexture shared = nullptr;
    WGPUSharedTextureMemory lent = nullptr;
    bool inAccess = false;
#ifdef __APPLE__
    IOSurfaceRef ioSurface = nullptr;
#endif
  };
  std::vector<Pending> pending;
  pending.reserve(batch.size());
  bool needSync = false;
  for (Video::Planes* p : batch) {
    if (!p) continue;
    WGPUTexture shared = p->shared.exchange(nullptr);
    WGPUSharedTextureMemory lent = p->lent;
    p->lent = nullptr;
    const bool inAccess = p->inAccess;
    p->inAccess = false;
#ifdef __APPLE__
    IOSurfaceRef ioSurface = p->ioSurface;
    p->ioSurface = nullptr;
#endif
    if (shared || lent) --video_shared;
    if (p->light || p->colour) {
      if (p->light) stage_destroy_texture(s, p->light);
      if (p->colour) stage_destroy_texture(s, p->colour);
      if (lent || shared) needSync = true;
    }
    if (inAccess) needSync = true;
    bool hasPending = shared || lent;
#ifdef __APPLE__
    hasPending = hasPending || ioSurface != nullptr;
#endif
    if (hasPending) {
      Pending item;
      item.shared = shared;
      item.lent = lent;
      item.inAccess = inAccess;
#ifdef __APPLE__
      item.ioSurface = ioSurface;
#endif
      pending.push_back(item);
    }
  }
  if (needSync) filament_sync_submit(s);
  for (const Pending& item : pending) {
    if (item.inAccess && item.lent && item.shared) {
      WGPUSharedTextureMemoryEndAccessState ended =
          WGPU_SHARED_TEXTURE_MEMORY_END_ACCESS_STATE_INIT;
      wgpuSharedTextureMemoryEndAccess(item.lent, item.shared, &ended);
      wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
    }
    if (item.shared) wgpuTextureRelease(item.shared);
    if (item.lent) wgpuSharedTextureMemoryRelease(item.lent);
#ifdef __APPLE__
    if (item.ioSurface) CFRelease(item.ioSurface);
#endif
  }
}

// Releases a surface that was shared. Filament's two texture views are
// destroyed first, then Dawn's end of the shared access is closed.
void video_give_back(Stage& s, Video::Planes& planes) {
  video_give_back_batch(s, {&planes});
}

#ifdef __APPLE__
// Returns the CoreVideo pixel buffer behind a frame, or null if the frame is in
// CPU memory.
CVPixelBufferRef video_surface(GstSample* sample) {
  static std::atomic<GType> cachedApi{0};
  GType api = cachedApi.load(std::memory_order_acquire);
  if (!api) {
    api = g_type_from_name("GstCoreVideoMetaAPI");
    if (api) cachedApi.store(api, std::memory_order_release);
  }
  VideoCoreVideoMeta* meta = api ? (VideoCoreVideoMeta*)gst_buffer_get_meta(
                                       gst_sample_get_buffer(sample), api)
                                 : nullptr;
  return meta ? meta->pixbuf : nullptr;
}
#endif

namespace {

// Detects the background color of a video. This is the color that the frame has
// in all four corners, if the corners agree and the color is strongly
// saturated, such as a green or blue screen of any shade. Reads four small
// patches from the planes of the first frame, through GStreamer's
// gst_video_frame_map, which works the same on every platform. Returns true and
// fills `ground` (RGB) and `strong` (distance of its chroma from gray) if such
// a color exists.
bool video_ground(Video* v, GstSample* sample, float3* ground, float* strong) {
  GstVideoInfo info;
  GstVideoFrame planes;
  // Only NV12 is handled: a luma plane, and an interleaved chroma plane at half
  // the size.
  if (!gst_video_info_from_caps(&info, gst_sample_get_caps(sample)) ||
      GST_VIDEO_INFO_FORMAT(&info) != GST_VIDEO_FORMAT_NV12)
    return false;
  if (!gst_video_frame_map(&planes, &info, gst_sample_get_buffer(sample),
                           GST_MAP_READ))
    return false;
  const uint8_t* light = (const uint8_t*)GST_VIDEO_FRAME_PLANE_DATA(&planes, 0);
  const uint8_t* colours =
      (const uint8_t*)GST_VIDEO_FRAME_PLANE_DATA(&planes, 1);
  const size_t lightRow = (size_t)GST_VIDEO_FRAME_PLANE_STRIDE(&planes, 0),
               coloursRow = (size_t)GST_VIDEO_FRAME_PLANE_STRIDE(&planes, 1);
  // Sizes are in samples of the chroma plane. The patches sit a little inside
  // the edge.
  const int w = v->w / 2, h = v->h / 2, in = std::max(2, std::min(w, h) / 40);
  // Chroma of an RGB color. The weights are the same as in flat.mat.
  const auto hue = [](float3 c) {
    return float2{dot(c, float3{-0.1146f, -0.3854f, 0.5f}),
                  dot(c, float3{0.5f, -0.4542f, -0.0458f})};
  };
  float3 corner[4];
  for (int i = 0; i < 4; ++i) {
    const int x = i & 1 ? w - 1 - in : in, y = i & 2 ? h - 1 - in : in;
    float3 sum{0.f};
    for (int dy = 0; dy < 4; ++dy)
      for (int dx = 0; dx < 4; ++dx) {
        const int cx = std::clamp(x + dx - 2, 0, w - 1),
                  cy = std::clamp(y + dy - 2, 0, h - 1);
        sum += float3{
            (float)light[(size_t)(cy * 2) * lightRow + (size_t)(cx * 2)],
            (float)colours[(size_t)cy * coloursRow + (size_t)cx * 2],
            (float)colours[(size_t)cy * coloursRow + (size_t)cx * 2 + 1]};
      }
    corner[i] = clamp((v->rule * float4{sum / (16.f * 255.f), 1.f}).xyz,
                      float3{0.f}, float3{1.f});
  }
  gst_video_frame_unmap(&planes);
  const float3 mean = 0.25f * (corner[0] + corner[1] + corner[2] + corner[3]);
  float apart = 0.f;
  for (const float3& c : corner)
    apart = std::max(apart, distance(hue(c), hue(mean)));
  // Thresholds measured on 23 files that have a screen: the corners were at
  // most 0.003 apart, a bright green was 0.5 to 0.6 from gray, and a dark green
  // was 0.17.
  *ground = mean, *strong = length(hue(mean));
  return apart < 0.05f && *strong > 0.15f;
}
}  // namespace

// Computes the key of a video that is keyed by its own background color, from
// the given frame. Falls back to pure green if the frame has no such color and
// `own` is 2.
void video_own_key(Video* v, GstSample* sample) {
  float3 ground{0.f, 1.f, 0.f};
  // Chroma distance from gray of pure green.
  float strong = 0.6f;
  const bool has = sample && video_ground(v, sample, &ground, &strong);
  if (!has) ground = float3{0.f, 1.f, 0.f}, strong = 0.6f;
  // The thresholds are the ones render.h uses for pure green, scaled by how far
  // this color is from gray. They set how near a color must be to count as the
  // screen, how wide the soft edge is, and how much of the color is removed. A
  // dark green has grays nearer to it, so its thresholds are smaller.
  if (v->own && (has || v->own == 2))
    v->key = float4{ground, 0.2f * strong},
    v->keySoft = float2{0.5f * strong, 1.5f * strong};
}

namespace {

#ifdef __APPLE__
bool video_begin_access(Video::Planes& p) {
  if (p.inAccess) return true;
  WGPUTexture tex = p.shared.load(std::memory_order_acquire);
  if (!p.lent || !tex) return false;
  WGPUSharedTextureMemoryBeginAccessDescriptor lend =
      WGPU_SHARED_TEXTURE_MEMORY_BEGIN_ACCESS_DESCRIPTOR_INIT;
  lend.concurrentRead = false;
  lend.initialized = true;
  if (wgpuSharedTextureMemoryBeginAccess(p.lent, tex, &lend) !=
      WGPUStatus_Success)
    return false;
  p.inAccess = true;
  return true;
}

void video_end_access(Video::Planes& p) {
  if (!p.inAccess || !p.lent) return;
  WGPUTexture tex = p.shared.load(std::memory_order_acquire);
  if (tex) {
    WGPUSharedTextureMemoryEndAccessState ended =
        WGPU_SHARED_TEXTURE_MEMORY_END_ACCESS_STATE_INIT;
    wgpuSharedTextureMemoryEndAccess(p.lent, tex, &ended);
    wgpuSharedTextureMemoryEndAccessStateFreeMembers(ended);
  }
  p.inAccess = false;
}

void video_release_active_gpu(Stage& s, Video* v) {
  const uint32_t ids[2] = {v->shown, v->prevShown};
  bool synced = false;
  for (uint32_t id : ids) {
    if (!id) continue;
    if (auto it = v->seen.find(id); it != v->seen.end() && it->second.inAccess) {
      if (!synced) {
        filament_sync_submit(s);
        synced = true;
      }
      video_end_access(it->second);
    }
  }
  if (v->shownPixbuf) CVPixelBufferRelease(v->shownPixbuf), v->shownPixbuf = nullptr;
  if (v->prevPixbuf) CVPixelBufferRelease(v->prevPixbuf), v->prevPixbuf = nullptr;
  v->shown = 0;
  v->prevShown = 0;
}
#endif

// Shows a frame that was read on the CPU. This is used when the hardware
// decoder had no capacity left. The luma and chroma planes are copied into two
// Filament textures, which are then bound in the same way as the shared planes
// of a GPU frame. Returns false if the frame cannot be read.
bool video_show_copied(Stage& s, Video* v) {
#ifdef __APPLE__
  if (v->shown || v->prevShown || v->shownPixbuf || v->prevPixbuf)
    video_release_active_gpu(s, v);
#endif
  GstVideoInfo info;
  GstVideoFrame frame;
  if (!gst_video_info_from_caps(&info, gst_sample_get_caps(v->held)))
    return false;
  const GstVideoFormat fmt = GST_VIDEO_INFO_FORMAT(&info);
  if (fmt != GST_VIDEO_FORMAT_NV12 && fmt != GST_VIDEO_FORMAT_RGBA)
    return false;
  if (!gst_video_frame_map(&frame, &info, gst_sample_get_buffer(v->held),
                           GST_MAP_READ))
    return false;
  const int w = GST_VIDEO_INFO_WIDTH(&info), h = GST_VIDEO_INFO_HEIGHT(&info);
  if (w <= 0 || h <= 0) {
    gst_video_frame_unmap(&frame);
    return false;
  }
  const int cw = (w + 1) / 2, ch = (h + 1) / 2;
  const TextureSampler smooth(TextureSampler::MinFilter::LINEAR,
                              TextureSampler::MagFilter::LINEAR,
                              TextureSampler::WrapMode::CLAMP_TO_EDGE);
  // Uploads one plane, packed without the decoder's row padding, reusing a
  // small per-video staging pool to avoid multi-MB mmap/munmap churn per frame.
  struct StagingReturn {
    std::shared_ptr<Video::StagingPool> pool;
    size_t capacity = 0;
  };
  const auto up = [&](Texture* t, int plane, int pw, int ph, int bytes,
                      Texture::Format as, bool premulRgba = false) -> bool {
    const uint8_t* from =
        (const uint8_t*)GST_VIDEO_FRAME_PLANE_DATA(&frame, plane);
    const int stride = GST_VIDEO_FRAME_PLANE_STRIDE(&frame, plane);
    if (!from || stride < pw * bytes) return false;
    if (!v->stagingPool) v->stagingPool = std::make_shared<Video::StagingPool>();
    const size_t totalBytes = (size_t)pw * (size_t)ph * (size_t)bytes;
    size_t capacity = 0;
    auto* copy = (uint8_t*)v->stagingPool->acquire(totalBytes, &capacity);
    if (!copy) return false;
    for (int y = 0; y < ph; ++y) {
      uint8_t* dst = copy + (size_t)y * (size_t)pw * (size_t)bytes;
      const uint8_t* src = from + (size_t)y * (size_t)stride;
      if (premulRgba && bytes == 4) {
        // flat.mat expects premultiplied sRGB when filmed == 0.
        for (int x = 0; x < pw; ++x) {
          const uint8_t* sp = src + 4 * x;
          uint8_t* dp = dst + 4 * x;
          const uint32_t a = sp[3];
          if (a == 255u) {
            std::memcpy(dp, sp, 4);
          } else if (a == 0u) {
            dp[0] = dp[1] = dp[2] = dp[3] = 0;
          } else {
            const uint32_t tr = sp[0] * a + 128u;
            const uint32_t tg = sp[1] * a + 128u;
            const uint32_t tb = sp[2] * a + 128u;
            dp[0] = (uint8_t)((tr + (tr >> 8)) >> 8);
            dp[1] = (uint8_t)((tg + (tg >> 8)) >> 8);
            dp[2] = (uint8_t)((tb + (tb >> 8)) >> 8);
            dp[3] = (uint8_t)a;
          }
        }
      } else {
        std::memcpy(dst, src, (size_t)pw * (size_t)bytes);
      }
    }
    auto* token = new StagingReturn{v->stagingPool, capacity};
    t->setImage(
        *s.engine, 0,
        Texture::PixelBufferDescriptor(
            copy, totalBytes, as, Texture::Type::UBYTE, 1, 0, 0, 0,
            [](void* buffer, size_t, void* user) {
              auto* ret = static_cast<StagingReturn*>(user);
              ret->pool->release(buffer, ret->capacity);
              delete ret;
            },
            token));
    return true;
  };
  if (fmt == GST_VIDEO_FORMAT_RGBA) {
    if (v->cpuLight &&
        (v->cpuLight->getWidth() != (uint32_t)w ||
         v->cpuLight->getHeight() != (uint32_t)h)) {
      s.engine->destroy(v->cpuLight);
      v->cpuLight = nullptr;
    }
    if (!v->cpuLight) {
      v->cpuLight = Texture::Builder()
                        .width((uint32_t)w)
                        .height((uint32_t)h)
                        .levels(1)
                        .format(Texture::InternalFormat::RGBA8)
                        .build(*s.engine);
    }
    if (!up(v->cpuLight, 0, w, h, 4, Texture::Format::RGBA,
            /*premulRgba=*/true)) {
      gst_video_frame_unmap(&frame);
      return false;
    }
    gst_video_frame_unmap(&frame);
    v->look->setParameter("filmed", 0.f);
    v->look->setParameter("picture", v->cpuLight, smooth);
    if (!v->on) {
      v->look->setParameter("key", v->key);
      v->look->setParameter("keySoft", v->keySoft);
    }
  } else {
    if (v->cpuLight &&
        (v->cpuLight->getWidth() != (uint32_t)w ||
         v->cpuLight->getHeight() != (uint32_t)h)) {
      s.engine->destroy(v->cpuLight);
      v->cpuLight = nullptr;
      if (v->cpuColour) s.engine->destroy(v->cpuColour), v->cpuColour = nullptr;
    }
    if (!v->cpuLight) {
      v->cpuLight = Texture::Builder()
                        .width((uint32_t)w)
                        .height((uint32_t)h)
                        .levels(1)
                        .format(Texture::InternalFormat::R8)
                        .build(*s.engine);
      v->cpuColour = Texture::Builder()
                         .width((uint32_t)cw)
                         .height((uint32_t)ch)
                         .levels(1)
                         .format(Texture::InternalFormat::RG8)
                         .build(*s.engine);
    }
    if (!up(v->cpuLight, 0, w, h, 1, Texture::Format::R) ||
        !up(v->cpuColour, 1, cw, ch, 2, Texture::Format::RG)) {
      gst_video_frame_unmap(&frame);
      return false;
    }
    gst_video_frame_unmap(&frame);
    v->look->setParameter("picture", v->cpuLight, smooth);
    v->look->setParameter("colours", v->cpuColour, smooth);
    // First frame: set the chroma key from now on.
    if (!v->on) {
      video_own_key(v, v->held);
      v->look->setParameter("key", v->key);
      v->look->setParameter("keySoft", v->keySoft);
    }
  }
  if (v->on && v->on != v->held) gst_sample_unref(v->on);
  v->on = v->held;
  return true;
}
// Puts the held frame on the quad. A surface seen for the first time is shared
// with Filament's device on Filament's own thread, without waiting for it.
// Until that finishes, which takes a frame or two, the quad keeps the frame it
// had. Returns false if the held frame is not on the quad yet.
bool video_show(Stage& s, Video* v) {
#ifndef __APPLE__
  // shortcut: elsewhere every frame is copied through the CPU; share the
  // decoder's D3D12 frame (SharedTextureMemoryDXGISharedHandle,
  // docs/archive/engine/WINDOWS.md) when playback of many videos needs it.
  return video_show_copied(s, v);
#else
  CVPixelBufferRef held = video_surface(v->held);
  IOSurfaceRef surface = held ? CVPixelBufferGetIOSurface(held) : nullptr;
  if (!surface) return video_show_copied(s, v);
  const uint32_t id = IOSurfaceGetID(surface);
  auto found = v->seen.find(id);
  if (found != v->seen.end() && found->second.ioSurface &&
      found->second.ioSurface != surface) {
    video_give_back(s, found->second);
    v->seen.erase(found);
    found = v->seen.end();
  }
  if (found == v->seen.end()) {
    // Keep up to 16 recently seen surfaces so playback reuses VideoToolbox pool
    // entries without re-importing while capping GPU handles during rapid seeks.
    static constexpr size_t kMaxSeen = 16;
    if (v->seen.size() >= kMaxSeen) {
      const gint64 nowUs = g_get_monotonic_time();
      std::vector<uint32_t> expiredKeys;
      std::vector<Video::Planes*> expired;
      uint32_t lruKey = 0;
      Video::Planes* lruPlanes = nullptr;
      gint64 lruUsed = 0;
      for (auto& [key, entry] : v->seen) {
        if (key == v->shown || key == v->prevShown) continue;
        if (nowUs - entry.used > 30 * G_USEC_PER_SEC) {
          expiredKeys.push_back(key);
          expired.push_back(&entry);
        }
        if (!lruPlanes || entry.used < lruUsed) {
          lruKey = key;
          lruPlanes = &entry;
          lruUsed = entry.used;
        }
      }
      if (expired.empty() && lruPlanes) {
        expiredKeys.push_back(lruKey);
        expired.push_back(lruPlanes);
      }
      if (!expired.empty()) {
        video_give_back_batch(s, expired);
        for (uint32_t key : expiredKeys) v->seen.erase(key);
      }
    }
    Video::Planes* planes = &v->seen[id];
    planes->used = g_get_monotonic_time();
    ++video_shared;
    const uint32_t w = (uint32_t)v->w, h = (uint32_t)v->h;
    WGPUSharedTextureMemoryIOSurfaceDescriptor from{};
    from.chain.sType = WGPUSType_SharedTextureMemoryIOSurfaceDescriptor;
    from.ioSurface = surface;
    WGPUSharedTextureMemoryDescriptor what{};
    what.nextInChain = &from.chain;
    WGPUSharedTextureMemory memory =
        s.dawn_device()
            ? wgpuDeviceImportSharedTextureMemory(s.dawn_device(), &what)
            : nullptr;
    if (!memory) {
      --video_shared;
      planes->failed.store(true, std::memory_order_release);
      return false;
    }
    WGPUTextureDescriptor like{};
    like.size = {w, h, 1};
    // Luma plus chroma at half the size, which is what the decoder produces.
    like.format = WGPUTextureFormat_R8BG8Biplanar420Unorm;
    like.usage = WGPUTextureUsage_TextureBinding;
    like.dimension = WGPUTextureDimension_2D;
    like.mipLevelCount = 1;
    like.sampleCount = 1;
    WGPUTexture shared = wgpuSharedTextureMemoryCreateTexture(memory, &like);
    if (!shared) {
      wgpuSharedTextureMemoryRelease(memory);
      --video_shared;
      planes->failed.store(true, std::memory_order_release);
      return false;
    }
    CFRetain(surface);
    planes->ioSurface = surface;
    planes->lent = memory;
    planes->shared = shared;
    planes->inAccess = false;
    found = v->seen.find(id);
  }
  Video::Planes& planes = found->second;
  if (planes.failed.load(std::memory_order_acquire))
    return video_show_copied(s, v);
  WGPUTexture shared = planes.shared;
  planes.used = g_get_monotonic_time();
  if (!shared) return false;
  if (!video_begin_access(planes)) return video_show_copied(s, v);
  if (!planes.light) {
    const auto plane = [&](Texture::InternalFormat as, int w, int h) {
      Texture* t = Texture::Builder()
                       .width((uint32_t)w)
                       .height((uint32_t)h)
                       .levels(1)
                       .sampler(Texture::Sampler::SAMPLER_2D)
                       .format(as)
                       .usage(Texture::Usage::SAMPLEABLE)
                       .import((intptr_t)shared)
                       .build(*s.engine);
      if (t) stage_register_wgpu(s, t, shared);
      return t;
    };
    planes.light = plane(Texture::InternalFormat::R8, std::max(1, v->w),
                         std::max(1, v->h));
    planes.colour = plane(Texture::InternalFormat::RG8,
                          std::max(1, (v->w + 1) / 2),
                          std::max(1, (v->h + 1) / 2));
  }
  if (!planes.light || !planes.colour) {
    if (id != v->shown && id != v->prevShown) video_end_access(planes);
    return video_show_copied(s, v);
  }
  const TextureSampler smooth(TextureSampler::MinFilter::LINEAR,
                              TextureSampler::MagFilter::LINEAR,
                              TextureSampler::WrapMode::CLAMP_TO_EDGE);
  v->look->setParameter("picture", planes.light, smooth);
  v->look->setParameter("colours", planes.colour, smooth);
  // Rotate the 2-frame retention window so the retired surface ends Dawn access
  // and returns its CVPixelBuffer to VideoToolbox only after Filament submits.
  if (id != v->shown) {
    if (id == v->prevShown) {
      std::swap(v->shown, v->prevShown);
      std::swap(v->shownPixbuf, v->prevPixbuf);
      if (v->shownPixbuf != held) {
        if (v->shownPixbuf) CVPixelBufferRelease(v->shownPixbuf);
        v->shownPixbuf = CVPixelBufferRetain(held);
      }
    } else {
      const uint32_t retireId = v->prevShown;
      CVPixelBufferRef retirePixbuf = v->prevPixbuf;
      v->prevShown = v->shown;
      v->prevPixbuf = v->shownPixbuf;
      v->shown = id;
      v->shownPixbuf = CVPixelBufferRetain(held);
      if (retireId != 0) {
        if (auto it = v->seen.find(retireId);
            it != v->seen.end() && it->second.inAccess) {
          filament_sync_submit(s);
          video_end_access(it->second);
        }
      }
      if (retirePixbuf) CVPixelBufferRelease(retirePixbuf);
    }
  } else if (v->shownPixbuf != held) {
    if (v->shownPixbuf) CVPixelBufferRelease(v->shownPixbuf);
    v->shownPixbuf = CVPixelBufferRetain(held);
  }
  // First frame: set the chroma key from now on.
  if (!v->on) {
    video_own_key(v, v->held);
    v->look->setParameter("key", v->key);
    v->look->setParameter("keySoft", v->keySoft);
  }
  if (v->on && v->on != v->held) gst_sample_unref(v->on);
  v->on = v->held;
  return true;
#endif
}
}  // namespace

// Puts the held frame on the quad for the frame that is drawn next. When the
// stage is rendered frame by frame, this waits for a surface that is being
// shared. That takes a moment, once for each decoder surface. When the stage is
// played in real time it does not wait.
void video_put(Stage& s, Video* v) {
  if (v->on == v->held || video_show(s, v) || s.by_clock) return;
  s.engine->flushAndWait();
  video_show(s, v);
}

}  // namespace motolii
