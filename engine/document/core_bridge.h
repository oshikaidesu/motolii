#ifndef MOTOLII_DOCUMENT_CORE_BRIDGE_H_
#define MOTOLII_DOCUMENT_CORE_BRIDGE_H_
// Connects Doc's runtime evaluation and drag overlays to engine/core's
// CoreDocument and Reactive DagGraph.

#include <cstdint>
#include <map>
#include <set>
#include <string>
#include <vector>

namespace motolii {

struct Doc;

struct DocDagState {
  int synced_sqlite_changes = -1;
  bool synced_had_hold = false;
  std::vector<int> layer_fx_order;
  std::set<int> dirty_transforms;
  std::set<int> dirty_sources;
  std::set<int> dirty_fx;
  std::map<int, uint64_t> fx_node_version;
  uint64_t frame_eval_count = 0;
  uint64_t total_fx_recomputes = 0;
  uint64_t total_fx_skips = 0;
  bool saw_cycle = false;
};

// Synchronizes `d.core` and `d.dag` with the current document + drag overlay
// state and evaluates the DAG for frame `now`.
void doc_core_sync(Doc& d, double now, int selectedLayer = 0);

// Returns the DAG version of `layer`'s final image/effect node (0 if absent).
uint64_t doc_dag_fx_version(const Doc& d, int layer);

// Exports the synchronized clean CoreDocument to a 5-table SQLite file.
bool doc_save_core_sqlite(Doc& d, const std::string& path,
                          std::string* error = nullptr);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_CORE_BRIDGE_H_
