#ifndef MOTOLII_DOCUMENT_CORE_BRIDGE_H_
#define MOTOLII_DOCUMENT_CORE_BRIDGE_H_
// Connects Doc's SQLite persistence and live drag overlays directly to
// engine/core's CoreDocument (single in-memory source of truth) and DagGraph.

#include <cstdint>
#include <set>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "core/document.h"
#include "motion/easing_curves.h"

namespace motolii {

struct Doc;

struct DocDagState {
  int sqlite_changes = -1;
  uint64_t sql_scans = 0;
  uint64_t derived_cache_revision = 0;
  bool synced_had_hold = false;
  std::vector<int> synced_held_layers;
  // Un-overlaid committed layer snapshots while `d.held` temporarily overlays
  // live drag values onto `d.core`. Restored on release with zero SQLite I/O.
  std::unordered_map<int, core::Layer> pre_hold_layers;
  std::vector<int> layer_fx_order;
  std::set<int> dirty_transforms;
  std::set<int> dirty_sources;
  std::set<int> dirty_fx;
  uint64_t core_layer_sync_count = 0;
  uint64_t frame_eval_count = 0;
  uint64_t total_fx_recomputes = 0;
  uint64_t total_fx_skips = 0;
  bool saw_cycle = false;
};

// Ensures `d.core` matches the current SQLite generation (O(1) when unchanged;
// single sequential SQLite scan directly into CoreDocument on commit/undo).
void doc_core_refresh(Doc& d);
inline void doc_core_refresh_store(Doc& d) { doc_core_refresh(d); }

// Reloads a single layer's properties from SQLite directly into `d.core`
// without touching other layers.
void doc_core_reload_layer(Doc& d, int layer);

// Marks `d.core` dirty so the next read refreshes from SQLite.
void doc_core_invalidate(Doc& d);
inline void doc_core_invalidate_store(Doc& d) { doc_core_invalidate(d); }

// Clears all derived document caches (macros, relations, scripted place cache,
// look JSON holders) when document revision advances.
void doc_clear_derived_caches(Doc& d);

// Synchronizes `d.core` and `d.dag` with SQLite + active drag overlay state
// and evaluates the DAG for frame `now` with zero SQLite queries when clean.
void doc_core_sync(Doc& d, double now, int selectedLayer = 0);

// Returns the committed (un-overlaid) `core::Layer*` for `layer` (including
// layer 0 for stage properties), or nullptr if absent.
inline const core::Layer* doc_core_committed_layer(
    const core::CoreDocument& core, const DocDagState& state, int layer) {
  if (!state.pre_hold_layers.empty()) {
    if (const auto it = state.pre_hold_layers.find(layer);
        it != state.pre_hold_layers.end())
      return &it->second;
  }
  return core.layer(layer);
}
const core::Layer* doc_core_committed_layer(const Doc& d, int layer);

// Refreshes `d.core` if needed and looks up a committed property on `layer`.
const core::Property* doc_core_prop(Doc& d, int layer, std::string_view name);

inline bool doc_core_is_keyed(const core::Property& p) { return p.is_keyed(); }

inline Interp doc_core_key_interp(const core::Keyframe& kf) {
  Interp out;
  out.kind = static_cast<Interp::Kind>(kf.interpKind);
  for (int i = 0; i < 8; ++i) out.p[i] = kf.interpParams[(size_t)i];
  return out;
}

inline std::string doc_core_easing_word(const core::Property& p, size_t idx) {
  if (idx < p.keyframes.size()) {
    const core::Keyframe& kf = p.keyframes[idx];
    if (!kf.ownEasing.empty()) return kf.ownEasing;
    return interp_words(doc_core_key_interp(kf));
  }
  return "Linear";
}

// Returns the DAG version of `layer`'s final image/effect node (0 if absent).
uint64_t doc_dag_fx_version(const Doc& d, int layer);

// Exports the synchronized clean CoreDocument to a 5-table SQLite file.
bool doc_save_core_sqlite(Doc& d, const std::string& path,
                          std::string* error = nullptr);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_CORE_BRIDGE_H_
