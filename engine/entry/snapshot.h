#ifndef MOTOLII_ENTRY_SNAPSHOT_H_
#define MOTOLII_ENTRY_SNAPSHOT_H_
// Builds the two JSON snapshots that the app reads (see docs/app/BRIDGE.md).
// The app reads only these, never the document while it is being built.
// The render thread builds both while it holds the document, as JSON written
// with rapidjson (the copy that Filament's assimp ships). A snapshot is kept in
// parts, each with the version it last differed at, and the app is handed only
// the parts newer than the version it has: there is no way to be handed a
// snapshot whole but to have none of it yet. The app is notified through its
// single listener which snapshot is new.
//   Document snapshot: rebuilt when the document changes. It holds every
//   layer's text values,
//     resting numbers, ranges, and keyframes.
//   Time snapshot: rebuilt with each frame. It holds where each layer is and
//   what moves, at the
//     time that was drawn.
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

// The window's snapshots of the document (docs/app/BRIDGE.md) and what the
// window has been told of them. The render thread writes them and readers use
// them under lock.
struct Snapshots {
  std::mutex lock;
  // The document snapshot's own parts by key, and each layer's parts by key
  // (base/json_parts.h).
  JsonParts document;
  std::map<int, JsonParts> layers;
  // The names of each layer's values as they were when its snapshot was last
  // made whole. They stay the same until it is made whole again.
  std::map<int, std::vector<std::string>> names;
  // The number of the user's own easings when the document snapshot was last
  // made. See doc_own_easings_made.
  int easings = -1;
  // The SQLite total change count at the time the document snapshot was last
  // made.
  long rows = -1;
  // What the document snapshot's tables (default values, the values each kind
  // knows, easings, effect names) were last made from: the count of the user's
  // own easings and of the shelf's file changes. -1: not made yet.
  int tablesEasings = -1, tablesFiles = -1;
  // The time snapshot's detail (the selected and watched layers), and the time
  // version it last differed at.
  std::string time;
  long timeDetailVersion = 0;
  // The time snapshot's per-layer layout as flat doubles: now, layer count,
  // layer ids, then 26 doubles per layer (bounds[8], seen[4], shows[14]), then
  // the last frame's two times in ms: the render thread's own and the GPU's.
  // Filled by the render thread and read by the app's thread without a lock
  // or a copy (motolii_time_numbers).
  TripleBuffer<std::vector<double>> timeLayout;
  // The version of the document snapshot and of the time snapshot.
  long version = 0, timeVersion = 0;
  // Which snapshots are new since the window was last notified: 1 for the
  // document's, 2 for the current time's.
  int pending = 0;
  // What of the cached frames the window was last told about.
  long cacheNotified = 0;
  // The window's single listener: Dart_PostCObject and the port it posts to.
  bool (*post)(int64_t port, void* message) = nullptr;
  int64_t port = 0;
  // Time snapshots queued behind an in-flight GPU frame so Dart overlay bounds
  // publish at the exact instant the corresponding pixel buffer hits `front`.
  struct DeferredTime {
    uint64_t syncSeq = 0;
    std::vector<double> layout;
    std::string detail;
  };
  std::deque<DeferredTime> deferredTime;
  uint64_t nextSyncSeq = 0;
  // When it was last posted to.
  std::chrono::steady_clock::time_point posted_at{};
};

// Rebuilds the parts of the document snapshot that changed. Runs on the render
// thread while it holds the document.
// A layer is rebuilt when its properties changed. Every layer is rebuilt when a
// layer was added or removed, or when a layer was renamed, because a name
// determines which cards other layers offer. The document-wide part is always
// rebuilt. Each layer's part keeps the version it was built at, so the app can
// ask only for what is newer than what it has.
void snapshot_update(Motolii* m);

// Makes the whole document snapshot afresh, without regard to what was said to
// have changed, and returns the parts held that differ from it, as
// "layer/part" or "document/part" separated by spaces; "" when what is held is
// what making it whole gives. Changes nothing. For checks (edit.sh's `snapshot
// check`): snapshot_update makes again only what a change is recorded to touch,
// and this is what says a record was wrong.
std::string snapshot_stale(Motolii* m);

// Rebuilds the time snapshot for the current time. Runs on the render thread
// while it holds the document, whenever the time is set.
// For each layer it holds the bounding box, the box as seen, the gizmo, and the
// transform values as the stage shows them. For the selected layer and the
// layers the app watches it also holds the values that move at this time. For
// the selected layer it also holds its points and handles.
// When `deferSyncSeq` > 0, the built time snapshot is held in `deferredTime`
// until `snapshot_commit_through(m, syncSeq)` runs when that GPU frame lands.
void snapshot_time(Motolii* m, uint64_t deferSyncSeq = 0);

// Publishes the newest deferred time snapshot with syncSeq <= `syncSeq`.
void snapshot_commit_through(Motolii* m, uint64_t syncSeq);

// Tells the app, through its listener, which snapshots are new. Call it after
// the document has been released, following Lumit's rule. The argument is a bit
// mask: 1 for the document snapshot, 2 for the time snapshot, and 4 for a
// change in which stage frames are cached on disk.
void snapshot_notify(Motolii* m);

}  // namespace motolii

#endif  // MOTOLII_ENTRY_SNAPSHOT_H_
