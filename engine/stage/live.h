#ifndef MOTOLII_STAGE_LIVE_H_
#define MOTOLII_STAGE_LIVE_H_

// Zero-copy shared GPU frame buffers presented to Flutter via Dawn/IOSurface/DXGI.

#include <webgpu/webgpu.h>

#include <atomic>
#include <cstdint>
#include <memory>

#include "gpu/shared_image.h"

namespace filament {
class RenderTarget;
class Texture;
}  // namespace filament

namespace motolii {

struct Stage;

struct Live {
  static constexpr int N = 3;
  void* buffer[N] = {};
  void* handle[N] = {};
  uint32_t w = 0, h = 0;
  std::shared_ptr<SharedImage> sharedImg[N];
  WGPUTexture shared[N] = {};
  filament::Texture* seen[N] = {};
  filament::RenderTarget* target[N] = {};
  int next = 0;
  std::atomic<int> front{-1};
  std::atomic<uint64_t> frames{0};
  struct InFlight {
    std::shared_ptr<std::atomic<bool>> dawnDone;
    int mainSlot = -1;
    int deskSlot = -1;
    uint64_t syncSeq = 0;
  };
  static constexpr int MAX_FLIGHT = N * 2;
  InFlight flight[MAX_FLIGHT] = {};
  int flightHead = 0;
  int flightCount = 0;
  uint64_t submitCount = 0;
  uint64_t completedSyncSeq = 0;
  Live* desk = nullptr;
  // Previous desk kept visible while a resized desk renders its first frame.
  Live* deskPrev = nullptr;
};

void live_tag_latest(Live* l, uint64_t syncSeq);
Live* live_open(Stage& s, uint32_t w = 0, uint32_t h = 0);
void live_close(Stage& s, Live* l);
void live_draw(Stage& s, Live* l);
void live_show(Stage& s, Live* l, WGPUTexture frameTexture);
bool live_ready(Stage& s, Live* l);
bool live_idle(const Live* l);
// Thread-safe: returns a retained CVPixelBufferRef (macOS) or DXGI handle (Win).
void* live_front(Live* l);

bool live_buffers(Live* l);
WGPUSharedTextureMemory live_share(Live* l, int i, void* device);
void* live_surface(Live* l, int i);
void live_unshare(Live* l);

}  // namespace motolii

#endif  // MOTOLII_STAGE_LIVE_H_
