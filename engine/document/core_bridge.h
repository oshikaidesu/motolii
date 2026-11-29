#ifndef MOTOLII_DOCUMENT_CORE_BRIDGE_H_
#define MOTOLII_DOCUMENT_CORE_BRIDGE_H_
// Connects Doc's runtime evaluation and drag overlays to engine/core's
// CoreDocument and Reactive DagGraph.

#include <cstdint>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

#include "core/document.h"
#include "document/evaluate/value_at.h"

namespace motolii {

struct Doc;

// Single in-memory read store synchronized once per SQLite mutation generation.
// Eliminates per-property SQLite SELECT queries and scattered multi-caches.
struct DocMemStore {
  struct NameHash {
    using is_transparent = void;
    size_t operator()(std::string_view n) const {
      return std::hash<std::string_view>{}(n);
    }
  };
  using WordMap =
      std::unordered_map<std::string, std::string, NameHash, std::equal_to<>>;
  using KeyMap =
      std::unordered_map<std::string, DocKeys, NameHash, std::equal_to<>>;

  int sqlite_changes = -1;
  uint64_t generation = 0;
  uint64_t sql_scans = 0;
  // > 0 when the latest generation touched only one existing layer (fast reload),
  // -1 when a full sync into CoreDocument is required.
  int dirty_single_layer = -1;
  std::string stage_bg = "000000";
  std::vector<int> laid;
  std::unordered_map<int, WordMap> words;
  std::unordered_map<int, KeyMap> keys;
  std::unordered_map<std::string, std::string> easings;
};

struct DocDagState {
  DocMemStore store;
  uint64_t synced_store_generation = 0;
  bool synced_had_hold = false;
  std::vector<int> synced_held_layers;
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

// Ensures `d.dag_state.store` matches the current SQLite generation (O(1) when
// unchanged; single sequential scan on commit/undo).
void doc_core_refresh_store(Doc& d);
// Reloads a single layer's properties into `d.dag_state.store` without touching
// untouched layers.
void doc_core_reload_layer(Doc& d, int layer);
// Marks the in-memory store dirty so the next read refreshes from SQLite.
void doc_core_invalidate_store(Doc& d);
// Clears all derived document caches (macros, relations, easing ASTs, scripted
// place cache, look JSON holders) when store generation advances.
void doc_clear_derived_caches(Doc& d);

// Synchronizes `d.core` and `d.dag` with the in-memory store + drag overlay
// state and evaluates the DAG for frame `now` with zero SQLite queries.
void doc_core_sync(Doc& d, double now, int selectedLayer = 0);

// Returns the DAG version of `layer`'s final image/effect node (0 if absent).
uint64_t doc_dag_fx_version(const Doc& d, int layer);

// Exports the synchronized clean CoreDocument to a 5-table SQLite file.
bool doc_save_core_sqlite(Doc& d, const std::string& path,
                          std::string* error = nullptr);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_CORE_BRIDGE_H_
