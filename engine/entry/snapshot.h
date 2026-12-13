#ifndef MOTOLII_ENTRY_SNAPSHOT_H_
#define MOTOLII_ENTRY_SNAPSHOT_H_
// Document and per-frame JSON/numeric snapshots streamed to the app (docs/app/BRIDGE.md).
#include <chrono>
#include <cstdint>
#include <deque>
#include <map>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "base/json_parts.h"
#include "base/triple_buffer.h"
#include "entry/motolii.h"

namespace motolii {

// Thread-safe document/time snapshots written on render thread and read by app.
struct Snapshots {
  std::mutex lock;
  JsonParts document;
  std::map<int, JsonParts> layers;
  std::map<int, std::vector<std::string>> names;
  int easings = -1;
  long rows = -1;
  // Cache keys for document tables (-1 = unbuilt).
  int tablesEasings = -1, tablesFiles = -1;
  std::string time;
  long timeDetailVersion = 0;
  // Lock-free flat doubles: [now, count, ids..., 26/layer (bounds[8],seen[4],shows[14]), cpuMs, gpuMs].
  TripleBuffer<std::vector<double>> timeLayout;
  long version = 0, timeVersion = 0;
  // Bitmask of pending notifications: 1=document, 2=time, 4=cache.
  int pending = 0;
  long cacheNotified = 0;
  bool (*post)(int64_t port, void* message) = nullptr;
  int64_t port = 0;
  // Queued behind in-flight GPU frames so overlay bounds land with matching pixels.
  struct DeferredTime {
    uint64_t syncSeq = 0;
    std::vector<double> layout;
    std::string detail;
  };
  std::deque<DeferredTime> deferredTime;
  uint64_t nextSyncSeq = 0;
  std::chrono::steady_clock::time_point posted_at{};
};

void snapshot_update(Motolii* m);

// Diagnostic diff against a full rebuild; returns space-separated stale part keys.
std::string snapshot_stale(Motolii* m);

// Rebuilds time snapshot; defers publication until GPU frame `deferSyncSeq` lands when > 0.
void snapshot_time(Motolii* m, uint64_t deferSyncSeq = 0);

void snapshot_commit_through(Motolii* m, uint64_t syncSeq);

// Posts pending snapshot bitmask to app; must be called after releasing document lock.
void snapshot_notify(Motolii* m);

}  // namespace motolii

#endif  // MOTOLII_ENTRY_SNAPSHOT_H_
