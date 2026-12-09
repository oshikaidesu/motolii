#ifndef MOTOLII_PREVIEW_PLAYBACK_CACHE_H_
#define MOTOLII_PREVIEW_PLAYBACK_CACHE_H_

// Two-tier (RAM ring + zstd SSD) stage frame cache for real-time playback and
// smart-render export reuse.
//
// While idle, work-area frames are rendered at full composition resolution
// (OPAQUE, no desk/working-camera/group-isolation) and stored both in an LRU
// RAM cache and compressed on disk (`stage_<key>_<frame>.zst`). Once caching
// activates for a composition, frames fill continuously from the playhead
// onward (wrapping to work-area start) with zero skipped gaps, so the timeline
// cache bar stays contiguous. During playback, same-frame hits reuse the
// uploaded GPU texture at zero cost, RAM hits upload directly, and a 4-frame
// async prefetcher warms upcoming frames (including work-area loop wrap).
// During export, frames matching the cache key skip GPU rendering completely
// and newly rendered frames populate the cache asynchronously.

#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <webgpu/webgpu.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <future>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#include "stage/live.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct Doc;

// The two-tier (RAM + SSD) frame cache of the stage and the state needed to
// fill, play, and smart-render from it.
struct StageCache {
  // Hash of the document's current content, which names the cache files.
  uint64_t key = 0;
  // The document revision at which key was computed.
  long revision = -1;
  // The value of files_changed() when key was computed. A file written over
  // changes it, which forces the key to be computed again.
  int seen = -1;
  // Per-frame state: 0 not examined, 1 probed light (eligible for continuous
  // backfill once `needed` turns true), 2 cached on disk.
  std::vector<uint8_t> state;
  // Stage size in pixels at the time key was computed.
  int w = 0, h = 0;
  // Render target that a frame to cache is drawn into. Same size as the stage.
  filament::RenderTarget* target = nullptr;
  // The texture behind target.
  filament::Texture* into = nullptr;
  // Pure Dawn texture holding the currently presented cached frame.
  WGPUTexture shown = nullptr;
  // Identity of the frame currently uploaded into `shown` so high-refresh
  // VSyncs (60/120Hz) repeating the same composition frame (24/30fps) hit with
  // zero decompression and zero texture upload.
  int shown_at = -1;
  uint64_t shown_key = 0;
  int shown_w = 0, shown_h = 0;

  // In-memory LRU frame cache (tier 1) backed by zstd files on SSD (tier 2).
  struct RamEntry {
    int frame = -1;
    uint64_t key = 0;
    int w = 0, h = 0;
    uint64_t useSeq = 0;
    std::vector<uint8_t> pixels;
  };
  std::unordered_map<int, RamEntry> ram;
  size_t ramBytes = 0;
  uint64_t ramUseSeq = 0;
  static constexpr size_t kRamLimit = 256ull << 20;  // 256 MiB

  // Multi-frame async SSD prefetcher (warms upcoming frames into `ram`).
  struct PrefetchJob {
    int frame = -1;
    uint64_t key = 0;
    int w = 0, h = 0;
    std::future<std::vector<uint8_t>*> fut;
  };
  std::deque<PrefetchJob> prefetch;
  static constexpr size_t kPrefetchDepth = 4;

  // Keys of the most recent documents that have cache files. Undoing back to
  // one of them finds its frames still on disk. Older ones are deleted.
  std::deque<uint64_t> keys;
  // Counts changes to the set of cached frames. The app reads it without
  // locking, like the revision.
  std::atomic<long> told{0};
  // Guards runs.
  std::mutex runsLock;
  // The cached frames as ranges, "from to from to", for the app to mark on its
  // timeline.
  std::string runs;
  // True once the composition is known to benefit from disk caching; fills
  // every work-area frame continuously without leaving state==1 gaps.
  bool needed = false;
  // Consecutive heavy frames seen so a single cold video seek does not trigger
  // full-composition disk caching for a fast-playing raw video.
  int heavy_streak = 0;
  // Consecutive light idle probes seen while `needed` is false; caps idle
  // probing so lightweight scenes never burn synchronous readbacks across all frames.
  int light_probes = 0;
  // True while stage_cache_one left scene layers posed at a background frame
  // rather than the playhead; cleared by restoring playhead before live draw.
  bool dirty_scene = false;
  // Owned background worker that deletes evicted SSD cache keys; joined in
  // stop() so teardown never races with detached threads.
  struct EvictJob {
    std::filesystem::path dir;
    std::string prefix;
    uint64_t evicted = 0;
  };
  static constexpr size_t kMaxEvictQueue = 32;
  std::atomic<uint64_t> liveKey{0};
  std::mutex evictLock;
  std::condition_variable evictCv;
  std::deque<EvictJob> evictQueue;
  std::atomic<bool> evictStop{false};
  std::thread evictWorker;

  void stop();
  ~StageCache() { stop(); }
};

// Recomputes the key if the document, its files, or the stage size changed, and
// resets the per-frame state. Cache files already on disk for the new key are
// found and marked as cached.
void stage_cache_fresh(StageCache& k, Doc& d, Stage& s, long revision,
                       int rate);

// Marks the current composition as needing continuous caching (e.g. after live
// playback drops below budget), reopening any state==1 frames for backfill.
void stage_cache_mark_needed(StageCache& k);

// Draws one uncached frame of the work area (starting from the playhead and
// wrapping to work-area start) at full composition resolution, and stores it
// in RAM + SSD once caching is active. Returns false when no frame remains.
bool stage_cache_one(StageCache& k, Doc& d, Stage& s, int rate,
                     double budget_ms);

// Presents the cached frame for `now` during playback using GPU-resident hit,
// RAM LRU hit, or completed async SSD prefetch, and schedules lookahead across
// `[workFrom, workTo)` (wrapping at loop end). Returns false on cache miss.
bool stage_cache_show(StageCache& k, Stage& s, Live* l, double now, int rate,
                      int workStart = 0, int workEnd = -1, bool loop = true);

// Reads a cached full-resolution RGBA8 frame for smart-render export (RAM
// first, then SSD zstd). Clears stale state if a file vanished from disk.
bool stage_cache_read_frame(StageCache& k, int frameIndex,
                            std::vector<uint8_t>& outPixels);

// Stores a newly rendered full-resolution RGBA8 export frame into RAM + SSD
// asynchronously and updates the timeline cache bar.
void stage_cache_store_frame(StageCache& k, int frameIndex,
                             const std::vector<uint8_t>& pixels);

}  // namespace motolii

#endif  // MOTOLII_PREVIEW_PLAYBACK_CACHE_H_
