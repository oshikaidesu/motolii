#ifndef MOTOLII_PREVIEW_PLAYBACK_CACHE_H_
#define MOTOLII_PREVIEW_PLAYBACK_CACHE_H_

// Two-tier (RAM LRU + zstd SSD) stage frame cache for real-time playback and
// smart-render export reuse.

#include <webgpu/webgpu.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <future>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace filament {
class RenderTarget;
class Texture;
}  // namespace filament

namespace motolii {

struct Doc;
struct Live;
struct Stage;

struct StageCache {
  uint64_t key = 0;
  long revision = -1;
  int seen = -1;
  // Per-frame state: 0 unexamined, 1 probed light, 2 cached on disk.
  std::vector<uint8_t> state;
  int w = 0, h = 0;
  filament::RenderTarget* target = nullptr;
  filament::Texture* into = nullptr;
  WGPUTexture intoWgpu = nullptr;
  WGPUTexture shown = nullptr;
  int shown_at = -1;
  uint64_t shown_key = 0;
  int shown_w = 0, shown_h = 0;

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
  static constexpr size_t kRamLimit = 256ull << 20;

  struct PrefetchJob {
    int frame = -1;
    uint64_t key = 0;
    int w = 0, h = 0;
    std::future<std::vector<uint8_t>*> fut;
  };
  std::deque<PrefetchJob> prefetch;
  static constexpr size_t kPrefetchDepth = 4;

  std::deque<uint64_t> keys;
  std::atomic<long> told{0};
  std::mutex runsLock;
  std::string runs;
  bool needed = false;
  int heavy_streak = 0;
  int light_probes = 0;
  bool dirty_scene = false;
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

void stage_cache_fresh(StageCache& k, Doc& d, Stage& s, long revision,
                       int rate);
void stage_cache_mark_needed(StageCache& k);
bool stage_cache_one(StageCache& k, Doc& d, Stage& s, int rate,
                     double budget_ms);
bool stage_cache_show(StageCache& k, Stage& s, Live* l, double now, int rate,
                      int workStart = 0, int workEnd = -1, bool loop = true);
bool stage_cache_read_frame(StageCache& k, int frameIndex,
                            std::vector<uint8_t>& outPixels);
void stage_cache_store_frame(StageCache& k, int frameIndex,
                             const std::vector<uint8_t>& pixels);

}  // namespace motolii

#endif  // MOTOLII_PREVIEW_PLAYBACK_CACHE_H_
