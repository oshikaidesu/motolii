#ifndef MOTOLII_MEDIA_VIDEO_LAYER_H_
#define MOTOLII_MEDIA_VIDEO_LAYER_H_

// Hardware-decoded GStreamer video layers shared zero-copy with Dawn.

#ifdef __APPLE__
#include <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurface.h>
#endif
#include <gst/app/gstappsink.h>
#include <gst/gst.h>
#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec4.h>
#include <webgpu/webgpu.h>

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "stage/render/render_stage.h"

namespace filament {
class MaterialInstance;
class Texture;
}  // namespace filament

namespace motolii {

struct Video {
  GstElement* reader = nullptr;
  GstAppSink* out = nullptr;
  GstSample* held = nullptr;
  GstSample* next = nullptr;
  GstSample* on = nullptr;
  double heldAt = 0.0;
  double nextAt = 0.0;
  // Capped at 4 entries to avoid exhausting HW surface pools during scrub jiggles.
  struct RecentFrame {
    double at = 0.0;
    GstSample* sample = nullptr;
  };
  static constexpr size_t kMaxRecent = 4;
  std::vector<RecentFrame> recent;
  bool recentTrimmed = false;
  // Only one seek in flight at a time; want queues the latest target (-1 = none).
  bool seeking = false;
  float want = -1.f;
  double origin = 0.0, last = 0.0;
  // turned: clockwise quarter turns requested by video metadata.
  int w = 0, h = 0, turned = 0;
  float seconds = 0.f;
  float starts = 0.f;
  float from = 0.f, to = 0.f, speed = 1.f;
  std::atomic<bool> sound{false};
  // Audio-only file rendered via GStreamer wavescope.
  bool heard = false;
  // Native alpha stream decoded as RGBA8 instead of NV12.
  bool hasAlpha = false;
  // Lit material (flat_lit.filamat) requires Filament PBR/IBL shading.
  bool inLight = false;
  // Set once Filament lazily imports/binds IOSurface planes for this video.
  bool filamentUsed = false;
  std::atomic<bool> ended{false};
  filament::math::float4 key{0.f};
  filament::math::float2 keySoft{0.f};
  // Auto-key by corner color: 0 off, 1 if uniform, 2 always (fallback green).
  int own = 0;
  filament::math::mat4f rule;
  Mesh* sheet = nullptr;
  filament::MaterialInstance* look = nullptr;
  struct Planes {
    std::atomic<WGPUTexture> shared{nullptr};
    std::atomic<bool> failed{false};
    WGPUSharedTextureMemory lent = nullptr;
    bool inAccess = false;
#ifdef __APPLE__
    IOSurfaceRef ioSurface = nullptr;
#endif
    filament::Texture* light = nullptr;
    filament::Texture* colour = nullptr;
    gint64 used = 0;
  };
  uint32_t shown = 0;
#ifdef __APPLE__
  // Retains active and prior buffers so VideoToolbox cannot recycle in-flight IOSurfaces.
  CVPixelBufferRef shownPixbuf = nullptr;
  CVPixelBufferRef prevPixbuf = nullptr;
  uint32_t prevShown = 0;
#endif
  GstElement* into = nullptr;
  filament::Texture* cpuLight = nullptr;
  filament::Texture* cpuColour = nullptr;
  // Shared with Filament PixelBufferDescriptor callbacks so buffers outlive Video.
  struct StagingPool {
    static constexpr size_t kMaxSlots = 3;
    struct Entry {
      void* data = nullptr;
      size_t capacity = 0;
    };
    std::mutex lock;
    std::vector<Entry> freeList;
    bool closed = false;

    void* acquire(size_t bytes, size_t* outCapacity) {
      {
        std::lock_guard<std::mutex> hold(lock);
        size_t bestIdx = freeList.size();
        for (size_t i = 0; i < freeList.size(); ++i) {
          if (freeList[i].capacity >= bytes &&
              freeList[i].capacity <= bytes * 2 + 4096) {
            if (bestIdx == freeList.size() ||
                freeList[i].capacity < freeList[bestIdx].capacity)
              bestIdx = i;
          }
        }
        if (bestIdx < freeList.size()) {
          Entry e = freeList[bestIdx];
          freeList.erase(freeList.begin() + (ptrdiff_t)bestIdx);
          *outCapacity = e.capacity;
          return e.data;
        }
      }
      void* ptr = std::malloc(bytes);
      *outCapacity = ptr ? bytes : 0;
      return ptr;
    }

    void release(void* data, size_t capacity) {
      if (!data) return;
      {
        std::lock_guard<std::mutex> hold(lock);
        if (!closed && freeList.size() < kMaxSlots) {
          freeList.push_back({data, capacity});
          return;
        }
      }
      std::free(data);
    }

    void close() {
      std::vector<Entry> drop;
      {
        std::lock_guard<std::mutex> hold(lock);
        closed = true;
        drop.swap(freeList);
      }
      for (const Entry& e : drop) std::free(e.data);
    }

    ~StagingPool() { close(); }
  };
  std::shared_ptr<StagingPool> stagingPool;
  // Decoder reuses surfaces, so each is shared once per surface ID.
  std::map<uint32_t, Planes> seen;
};

#ifdef __APPLE__
// Mirrors private gst-plugins-bad sys/applemedia/corevideobuffer.h layout.
struct VideoCoreVideoMeta {
  GstMeta meta;
  CVBufferRef cvbuf;
  CVPixelBufferRef pixbuf;
};
#endif

extern std::atomic<const char*> video_trouble;
extern std::atomic<long> video_late;

void video_prewarm_probes(const std::vector<std::string>& files);
double video_probe_duration(const char* file);
Video* video(Stage& s, const char* file, const filament::math::mat4f& place,
             float high, float from = 0.f, float to = -1.f, float speed = 1.f,
             const char* lay = nullptr, bool lit = false,
             const std::string& wear = "");
void video_off(Stage& s, Video* v);
void key_own(Video* v, bool always);
void video_at(Stage& s, Video* v, float seconds);
void video_give_back(Stage& s, Video::Planes& planes);
// Destroys Filament textures, submits once, then releases Dawn shared surfaces.
void video_give_back_batch(Stage& s, const std::vector<Video::Planes*>& batch);
#ifdef __APPLE__
CVPixelBufferRef video_surface(GstSample* sample);
#endif
void video_own_key(Video* v, GstSample* sample);
void video_bind_placeholder(Stage& s, Video* v);
// Waits for pending surface sharing in offline export; non-blocking in real-time.
void video_put(Stage& s, Video* v);
// Active zero-copy NV12 Dawn texture for the shown frame, or nullptr on CPU fallback.
inline WGPUTexture video_current_wgpu(const Video* v) {
  if (!v || v->hasAlpha || v->shown == 0) return nullptr;
  const auto it = v->seen.find(v->shown);
  if (it == v->seen.end() || !it->second.inAccess) return nullptr;
  return it->second.shared.load(std::memory_order_acquire);
}

}  // namespace motolii

#endif  // MOTOLII_MEDIA_VIDEO_LAYER_H_
