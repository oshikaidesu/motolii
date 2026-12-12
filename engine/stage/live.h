#ifndef MOTOLII_STAGE_LIVE_H_
#define MOTOLII_STAGE_LIVE_H_

// Presents the stage's frames to the app without copying them.
// The main view draws into one of three pixel buffers that the GPU and the app
// share: CVPixelBuffers on IOSurfaces on macOS (live_shared_mac.mm), D3D12
// textures with a DXGI shared handle on Windows (live_shared_windows.cpp). Each
// buffer is exposed to Dawn as a texture, the same call video_layer.h uses to
// read video, but here the buffer is the destination. The texture is then made
// a Filament render target through the interop that the patch already provides
// (Texture::Builder::import). A frame counts as finished once a Filament fence
// created after it has signalled.

#include <filament/Fence.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <webgpu/webgpu.h>

#include <atomic>
#include <cstdint>
#include <memory>

#include "gpu/shared_image.h"
#include "stage/render/render_stage.h"

namespace motolii {

// The set of shared buffers that the stage draws into, and the state of the
// frame in flight.
struct Live {
  // Number of buffers. They are used round-robin.
  static constexpr int N = 3;
  // The OS's buffer the app reads (a CVPixelBufferRef; an ID3D12Resource), and
  // on Windows the shared handle the app opens it by.
  void* buffer[N] = {};
  void* handle[N] = {};
  uint32_t w = 0, h = 0;
  std::shared_ptr<SharedImage> sharedImg[N];
  WGPUTexture shared[N] = {};
  filament::Texture* seen[N] = {};
  filament::RenderTarget* target[N] = {};
  // Index of the buffer that the next frame is drawn into.
  int next = 0;
  // Index of the last finished buffer, or -1 if none has finished yet.
  std::atomic<int> front{-1};
  // Number of frames finished so far.
  std::atomic<uint64_t> frames{0};
  // Ring of frames submitted to the GPU whose fences have not yet signalled.
  // Up to N - 1 frames may run in flight so CPU and GPU overlap cleanly.
  struct InFlight {
    filament::Fence* fence = nullptr;
    std::shared_ptr<std::atomic<bool>> dawnDone;
    int mainSlot = -1;
    int deskSlot = -1;
    uint64_t syncSeq = 0;
  };
  static constexpr int MAX_FLIGHT = N * 2;
  InFlight flight[MAX_FLIGHT] = {};
  int flightHead = 0;
  int flightCount = 0;
  // Monotonic count of GPU frames submitted via live_draw/live_show.
  uint64_t submitCount = 0;
  // Highest snapshot sync sequence whose GPU frame has completed and moved to
  // `front`. Used to publish Stage overlay bounds in lockstep with pixels.
  uint64_t completedSyncSeq = 0;
  // The Live that covers the editing window's whole stage pane (see desk_lay in
  // render.h). While it is set, the stage is drawn there instead of into this
  Live* desk = nullptr;
  // Standby previous desk Live kept visible to Flutter's raster thread while a
  // newly resized `desk` renders its first frame (`front >= 0`), eliminating
  // blank/flicker frames during pane divider drags.
  Live* deskPrev = nullptr;
};

// Tags the most recently submitted in-flight GPU frame with a snapshot sync
// sequence so its UI bounds publish when that frame lands in `front`.
void live_tag_latest(Live* l, uint64_t syncSeq);

// Creates the shared buffers and wraps them as Filament render targets. A size
// of 0 means the stage's own size. Returns null if a buffer or texture cannot
// be created.
Live* live_open(Stage& s, uint32_t w = 0, uint32_t h = 0);

// Destroys the buffers after the GPU has finished with them. Also used to drop
// the old Live when the editing window's Live is recreated at another size.
void live_close(Stage& s, Live* l);

// Draws the stage's current frame into the next buffer. The buffer becomes the
// front one once the GPU has finished it; see live_ready.
void live_draw(Stage& s, Live* l);

// Presents a frame rendered earlier (see preview/playback_cache.h) instead of
// drawing the stage again. In the editing window it is placed where the stage
// lies, since the area outside the stage is not part of the frame, and the
// overlay is drawn over it as live_draw does.
void live_show(Stage& s, Live* l, WGPUTexture frameTexture);
// Publishes every finished in-flight frame and returns true when another frame
// may be submitted (fewer than N - 1 frames still in flight).
bool live_ready(Stage& s, Live* l);
// Returns true when no GPU frames are currently in flight on `l`.
bool live_idle(const Live* l);

// Returns the last finished frame, or null if there is none yet: a retained
// CVPixelBufferRef the caller must release on macOS; on Windows its DXGI shared
// handle, valid while this Live is open (l->w by l->h). Safe to call from any
// thread.
void* live_front(Live* l);

// The OS's own part. live_buffers makes the buffers the app reads (l->w by
// l->h, BGRA) where live_open is called, or returns false; on Windows they need
// Dawn's device, so it makes none and live_share does. live_share returns
// buffer i as a WGPUSharedTextureMemory of `device`; on the render thread.
// live_unshare lets the buffers go once the GPU is done with them (an app that
// still holds one keeps it).
bool live_buffers(Live* l);
WGPUSharedTextureMemory live_share(Live* l, int i, void* device);
void* live_surface(Live* l, int i);
void live_unshare(Live* l);

}  // namespace motolii

#endif  // MOTOLII_STAGE_LIVE_H_
