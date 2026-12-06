#ifndef MOTOLII_CORE_DAG_H_
#define MOTOLII_CORE_DAG_H_
// Reactive dependency graph (DAG) providing automatic differential updates,
// topological ordering, cycle protection, and transient VRAM retention rules.

#include <cstdint>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

#include "core/document.h"

namespace motolii::core {

enum class DagNodeKind : uint8_t {
  External = 0,
  Transform = 1,
  Source = 2,
  Effect = 3,
  Board = 4,
};

struct DagNode {
  uint32_t id = 0;
  std::string key;
  DagNodeKind kind = DagNodeKind::External;
  int layerId = 0;
  std::string effectId;
  uint64_t version = 0;
  uint64_t externalVersion = 0;
  std::vector<uint32_t> inputs;
  std::vector<uint64_t> lastInputVersions;
  bool dirty = true;
  bool visiting = false;
  bool retainOutput = true;
  bool alive = true;
  uint64_t computeCount = 0;
  std::function<void()> compute;
  std::function<void()> releaseTransient;
};

struct LayerDagHooks {
  std::function<void(int layerId)> onTransform;
  std::function<void(int layerId)> onSource;
  std::function<void(int layerId, const std::string& effectId)> onEffect;
  std::function<void(int layerId)> onBoard;
  std::function<void(int layerId, const std::string& effectId)> onReleaseEffect;
};

struct DagFxCache {
  std::string id;
  uint32_t fInId = 0;
  uint32_t fId = 0;
};

struct DagLayerCache {
  int lid = 0;
  uint32_t tInId = 0;
  uint32_t sInId = 0;
  uint32_t boardId = 0;
  uint32_t finalImgId = 0;
  uint64_t lastLayerVersion = 0;
  bool animatedTransform = false;
  bool animatedSource = false;
  bool animatedFx = false;
  bool hasEffects = false;
  std::vector<DagFxCache> fx;
};

struct DagSyncCache {
  const CoreDocument* doc = nullptr;
  uint64_t structureVersion = 0;
  int selectedLayer = -1;
  uint64_t lastTimeKey = UINT64_MAX;
  bool hasAnimatedEdgeRef = false;
  bool lastSyncChangedAny = true;
  std::vector<DagLayerCache> layers;
  std::unordered_map<int, uint32_t> finalImgByLayer;
  std::vector<uint32_t> boardNodes;
  std::vector<int> topoLayers;
  uint64_t topologyBuilds = 0;
  uint64_t fastSyncs = 0;
  uint64_t hashedLayersLastSync = 0;
};

class DagGraph {
 public:
  DagNode& ensure_node(const std::string& key, DagNodeKind kind,
                       int layerId = 0, const std::string& effectId = "");
  DagNode* find(const std::string& key);
  const DagNode* find(const std::string& key) const;
  DagNode* node(uint32_t id);
  const DagNode* node(uint32_t id) const;

  void set_inputs(uint32_t id, std::vector<uint32_t> inputs);
  // Returns true if the node's external version actually changed.
  bool set_external_version(uint32_t id, uint64_t version);
  void set_layer_hooks(LayerDagHooks hooks) { hooks_ = std::move(hooks); }

  // Evaluates `id` and its dependencies. Returns true if `id` recomputed.
  bool eval(uint32_t id);
  // Returns all unique layer IDs reachable from `boardNodes` in strict
  // topological dependency order (producers before consumers, cycle-safe).
  std::vector<int> topological_layers(
      const std::vector<uint32_t>& boardNodes) const;
  // Releases non-retained intermediate outputs (e.g. non-selected FX steps).
  void release_transients();
  // Drops nodes whose keys are no longer present in the document.
  void prune_unused(const std::set<std::string>& liveKeys);

  bool saw_cycle() const { return sawCycle_; }
  void reset_cycle_flag() { sawCycle_ = false; }

  DagSyncCache& sync_cache() { return syncCache_; }
  const DagSyncCache& sync_cache() const { return syncCache_; }
  uint64_t final_image_version(int layerId) const {
    const auto it = syncCache_.finalImgByLayer.find(layerId);
    if (it == syncCache_.finalImgByLayer.end() || it->second >= nodes_.size())
      return 0;
    return nodes_[it->second].version;
  }

 private:
  std::vector<DagNode> nodes_;
  std::vector<uint32_t> freeSlots_;
  std::unordered_map<std::string, uint32_t> byKey_;
  LayerDagHooks hooks_;
  DagSyncCache syncCache_;
  bool sawCycle_ = false;
};

// Optional evaluator for animated cross-layer edge references (`effect_mask_layer`
// and `picture_ref`), so eased/looped/expression tracks match value_at.cpp.
using EvalNumberFn = std::function<double(int layerId, const std::string& name,
                                          double time, double fallback)>;

// Synchronizes `graph` with `doc` at `time`, returning the ordered list of
// board node IDs to evaluate for this frame.
std::vector<uint32_t> sync_document_dag(DagGraph& graph,
                                        const CoreDocument& doc, double time,
                                        int selectedLayer,
                                        const LayerDagHooks& hooks = {},
                                        const EvalNumberFn& evalNumber = {});

}  // namespace motolii::core

#endif  // MOTOLII_CORE_DAG_H_
