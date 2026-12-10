// Reactive DAG evaluation and CoreDocument-to-DAG wiring.
#include "core/dag.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#include "base/hash.h"

namespace motolii::core {

namespace {

inline void mix_u64(uint64_t& h, uint64_t v) { fnv1a64_mix_u64(h, v); }

inline void mix_str(uint64_t& h, const std::string& s) {
  h = fnv1a64(s, h);
  mix_u64(h, 0xff);
}

bool is_transform_prop(const std::string& name) {
  return name == "x" || name == "y" || name == "z" || name == "scale_x" ||
         name == "scale_y" || name == "scale_z" || name == "rotate" ||
         name == "rotate_x" || name == "rotate_y" || name == "anchor_x" ||
         name == "anchor_y" || name == "anchor_z" || name == "opacity";
}

bool is_effect_prop_for(const std::string& propName,
                        const std::string& effectId) {
  if (effectId.empty()) return false;
  const std::string prefix = effectId + ":";
  return propName.rfind(prefix, 0) == 0;
}

int layer_below_in_order(const CoreDocument& doc, int layerId) {
  const auto& ord = doc.layer_order();
  size_t pos = ord.size();
  for (size_t i = 0; i < ord.size(); ++i) {
    if (ord[i] == layerId) {
      pos = i;
      break;
    }
  }
  if (pos == 0 || pos >= ord.size()) return 0;
  for (size_t i = pos; i > 0; --i) {
    const int cand = ord[i - 1];
    const Layer* l = doc.layer(cand);
    if (!l || !l->visible) continue;
    const std::string k = l->kind;
    if (k == "camera" || k == "light" || k == "environment") {
      continue;
    }
    if (k == "shape" && doc.eval_word(cand, "shape", "") == "null") continue;
    return cand;
  }
  return 0;
}

}  // namespace

DagNode& DagGraph::ensure_node(const std::string& key, DagNodeKind kind,
                               int layerId, const std::string& effectId) {
  const auto it = byKey_.find(key);
  if (it != byKey_.end()) {
    DagNode& n = nodes_[it->second];
    n.alive = true;
    n.kind = kind;
    n.layerId = layerId;
    n.effectId = effectId;
    return n;
  }
  DagNode n;
  n.key = key;
  n.kind = kind;
  n.layerId = layerId;
  n.effectId = effectId;
  uint32_t slot = 0;
  if (!freeSlots_.empty()) {
    slot = freeSlots_.back();
    freeSlots_.pop_back();
    n.id = slot;
    nodes_[slot] = std::move(n);
  } else {
    slot = (uint32_t)nodes_.size();
    n.id = slot;
    nodes_.push_back(std::move(n));
  }
  byKey_[key] = slot;
  return nodes_[slot];
}

DagNode* DagGraph::find(const std::string& key) {
  const auto it = byKey_.find(key);
  return it == byKey_.end() ? nullptr : &nodes_[it->second];
}

const DagNode* DagGraph::find(const std::string& key) const {
  const auto it = byKey_.find(key);
  return it == byKey_.end() ? nullptr : &nodes_[it->second];
}

DagNode* DagGraph::node(uint32_t id) {
  return id < nodes_.size() ? &nodes_[id] : nullptr;
}

const DagNode* DagGraph::node(uint32_t id) const {
  return id < nodes_.size() ? &nodes_[id] : nullptr;
}

void DagGraph::set_inputs(uint32_t id, std::vector<uint32_t> inputs) {
  if (id >= nodes_.size()) return;
  DagNode& n = nodes_[id];
  if (n.inputs != inputs) {
    n.inputs = std::move(inputs);
    n.lastInputVersions.clear();
    n.dirty = true;
  }
}

bool DagGraph::set_external_version(uint32_t id, uint64_t version) {
  if (id >= nodes_.size()) return false;
  DagNode& n = nodes_[id];
  if (n.externalVersion != version || n.version == 0) {
    n.externalVersion = version;
    ++n.version;
    if (n.version == 0) n.version = 1;
    n.dirty = false;
    return true;
  }
  return false;
}

bool DagGraph::eval(uint32_t id) {
  if (id >= nodes_.size()) return false;
  DagNode& n = nodes_[id];
  if (n.kind == DagNodeKind::External) return false;
  if (n.visiting) {
    sawCycle_ = true;
    return false;
  }
  n.visiting = true;
  struct VisitingGuard {
    bool& flag;
    ~VisitingGuard() { flag = false; }
  } guard{n.visiting};
  bool needsCompute =
      n.dirty || n.lastInputVersions.size() != n.inputs.size();
  for (size_t i = 0; i < n.inputs.size(); ++i) {
    const uint32_t depId = n.inputs[i];
    eval(depId);
    const uint64_t depVer = depId < nodes_.size() ? nodes_[depId].version : 0;
    if (i >= n.lastInputVersions.size() || n.lastInputVersions[i] != depVer)
      needsCompute = true;
  }
  if (needsCompute) {
    if (n.compute) {
      n.compute();
    } else {
      switch (n.kind) {
        case DagNodeKind::Transform:
          if (hooks_.onTransform) hooks_.onTransform(n.layerId);
          break;
        case DagNodeKind::Source:
          if (hooks_.onSource) hooks_.onSource(n.layerId);
          break;
        case DagNodeKind::Effect:
          if (hooks_.onEffect) hooks_.onEffect(n.layerId, n.effectId);
          break;
        case DagNodeKind::Board:
          if (hooks_.onBoard) hooks_.onBoard(n.layerId);
          break;
        case DagNodeKind::External:
          break;
      }
    }
    n.lastInputVersions.resize(n.inputs.size());
    for (size_t i = 0; i < n.inputs.size(); ++i) {
      const uint32_t depId = n.inputs[i];
      n.lastInputVersions[i] = depId < nodes_.size() ? nodes_[depId].version : 0;
    }
    n.dirty = false;
    ++n.computeCount;
    ++n.version;
  }
  return needsCompute;
}

std::vector<int> DagGraph::topological_layers(
    const std::vector<uint32_t>& boardNodes) const {
  // Collect each layer's final image node (`Board.inputs[1]`) so we order
  // strictly by image/mask dependencies (never emitting a consumer early via
  // its own Transform or Source node).
  std::vector<uint32_t> finalImgs;
  std::unordered_map<uint32_t, bool> isFinalImg;
  finalImgs.reserve(boardNodes.size());
  for (const auto& [lid, imgId] : syncCache_.finalImgByLayer) {
    (void)lid;
    if (imgId < nodes_.size()) isFinalImg[imgId] = true;
  }
  for (uint32_t b : boardNodes) {
    if (b < nodes_.size() && nodes_[b].inputs.size() >= 2) {
      const uint32_t imgId = nodes_[b].inputs[1];
      finalImgs.push_back(imgId);
      isFinalImg[imgId] = true;
    }
  }

  std::vector<uint8_t> state(nodes_.size(), 0);  // 0=unvisited, 1=visiting, 2=done
  std::vector<int> order;
  std::unordered_map<int, bool> emitted;

  std::function<void(uint32_t)> dfs = [&](uint32_t id) {
    if (id >= nodes_.size()) return;
    if (state[id] != 0) return;
    state[id] = 1;
    const DagNode& n = nodes_[id];
    for (uint32_t dep : n.inputs) dfs(dep);
    state[id] = 2;
    if (isFinalImg[id] && n.layerId > 0 && !emitted[n.layerId]) {
      emitted[n.layerId] = true;
      order.push_back(n.layerId);
    }
  };

  for (uint32_t imgId : finalImgs) dfs(imgId);
  return order;
}

void DagGraph::release_transients() {
  for (DagNode& n : nodes_) {
    if (!n.alive || n.retainOutput) continue;
    if (n.releaseTransient)
      n.releaseTransient();
    else if (n.kind == DagNodeKind::Effect && hooks_.onReleaseEffect)
      hooks_.onReleaseEffect(n.layerId, n.effectId);
  }
}

void DagGraph::prune_unused(const std::set<std::string>& liveKeys) {
  for (auto it = byKey_.begin(); it != byKey_.end();) {
    if (liveKeys.find(it->first) == liveKeys.end()) {
      DagNode& dead = nodes_[it->second];
      if (dead.alive) {
        if (dead.releaseTransient)
          dead.releaseTransient();
        else if (dead.kind == DagNodeKind::Effect && hooks_.onReleaseEffect)
          hooks_.onReleaseEffect(dead.layerId, dead.effectId);
      }
      dead.alive = false;
      dead.kind = DagNodeKind::External;
      dead.retainOutput = true;
      dead.compute = nullptr;
      dead.releaseTransient = nullptr;
      dead.inputs.clear();
      dead.lastInputVersions.clear();
      freeSlots_.push_back(it->second);
      it = byKey_.erase(it);
    } else {
      ++it;
    }
  }
}

namespace {

uint64_t double_bits(double v) {
  uint64_t bits = 0;
  std::memcpy(&bits, &v, sizeof(bits));
  return bits;
}

bool hash_layer_externals(DagGraph& graph, const Layer& l, uint64_t timeKey,
                          DagLayerCache& lc) {
  bool anyChanged = false;
  uint64_t transformHash = kFnv1aOffset;
  uint64_t sourceHash = kFnv1aOffset;
  mix_str(sourceHash, l.kind);
  mix_u64(transformHash, (uint64_t)l.space);
  mix_u64(transformHash, l.postProcess ? 1ull : 0ull);
  mix_u64(transformHash, (uint64_t)l.parent);
  mix_u64(transformHash, double_bits(l.start));
  mix_u64(transformHash, double_bits(l.duration));
  mix_u64(sourceHash, double_bits(l.start));
  mix_u64(sourceHash, double_bits(l.duration));

  bool animTransform = false;
  bool animSource = false;
  for (const auto& [pname, prop] : l.properties) {
    bool belongsToFx = false;
    for (const EffectStep& s : l.effects) {
      if (is_effect_prop_for(pname, s.id)) {
        belongsToFx = true;
        break;
      }
    }
    if (belongsToFx) continue;
    const bool anim = prop.keyframes.size() > 1;
    if (is_transform_prop(pname)) {
      mix_str(transformHash, pname);
      mix_u64(transformHash, prop.version);
      if (anim) {
        mix_u64(transformHash, timeKey);
        animTransform = true;
      }
    } else {
      mix_str(sourceHash, pname);
      mix_u64(sourceHash, prop.version);
      if (anim) {
        mix_u64(sourceHash, timeKey);
        animSource = true;
      }
    }
  }

  anyChanged |= graph.set_external_version(lc.tInId, transformHash);
  anyChanged |= graph.set_external_version(lc.sInId, sourceHash);

  bool animFx = false;
  size_t fxIdx = 0;
  for (const EffectStep& step : l.effects) {
    if (!step.enabled) continue;
    if (fxIdx >= lc.fx.size()) break;
    uint64_t fxHash = kFnv1aOffset;
    mix_str(fxHash, step.file);
    mix_u64(fxHash, step.version);
    for (const auto& [pname, prop] : l.properties) {
      if (!is_effect_prop_for(pname, step.id)) continue;
      mix_str(fxHash, pname);
      mix_u64(fxHash, prop.version);
      if (prop.keyframes.size() > 1) {
        mix_u64(fxHash, timeKey);
        animFx = true;
      }
    }
    anyChanged |= graph.set_external_version(lc.fx[fxIdx].fInId, fxHash);
    ++fxIdx;
  }

  lc.animatedTransform = animTransform;
  lc.animatedSource = animSource;
  lc.animatedFx = animFx;
  lc.lastLayerVersion = l.version;
  return anyChanged;
}

}  // namespace

std::vector<uint32_t> sync_document_dag(DagGraph& graph,
                                        const CoreDocument& doc, double time,
                                        int selectedLayer,
                                        const LayerDagHooks& hooks,
                                        const EvalNumberFn& evalNumber) {
  graph.set_layer_hooks(hooks);

  // Quantize time to microsecond bucket for animated properties.
  const uint64_t timeKey = (uint64_t)std::llround(time * 1e6);
  DagSyncCache& cache = graph.sync_cache();

  // Fast incremental path: topology, selection, and cross-layer edge refs are
  // unchanged, so skip all static untouched layers in O(1).
  if (cache.doc == &doc &&
      cache.structureVersion == doc.structure_version() &&
      cache.selectedLayer == selectedLayer && !cache.hasAnimatedEdgeRef) {
    ++cache.fastSyncs;
    const bool timeChanged = (timeKey != cache.lastTimeKey);
    uint64_t hashed = 0;
    bool anyChanged = false;
    for (DagLayerCache& lc : cache.layers) {
      const Layer* l = doc.layer(lc.lid);
      if (!l) continue;
      const bool versionChanged = (l->version != lc.lastLayerVersion);
      if (!versionChanged &&
          (!timeChanged ||
           (!lc.animatedTransform && !lc.animatedSource && !lc.animatedFx))) {
        continue;
      }
      ++hashed;
      anyChanged |= hash_layer_externals(graph, *l, timeKey, lc);
    }
    cache.lastTimeKey = timeKey;
    cache.hashedLayersLastSync = hashed;
    cache.lastSyncChangedAny = anyChanged;
    return cache.boardNodes;
  }

  std::set<std::string> liveKeys;
  std::unordered_map<int, uint32_t> transformNodes;
  std::unordered_map<int, uint32_t> sourceNodes;
  std::unordered_map<int, uint32_t> finalImageNodes;
  std::vector<uint32_t> boardNodes;
  std::vector<DagLayerCache> nextLayers;
  nextLayers.reserve(doc.layer_order().size());

  // Pass 1: create all per-layer nodes and external input hashes. Include
  // invisible layers so parent/mask/picture_ref dependencies stay wired; only
  // visible layers emit Board nodes into `boardNodes`.
  for (int lid : doc.layer_order()) {
    const Layer* l = doc.layer(lid);
    if (!l) continue;
    const std::string pfx = "L" + std::to_string(lid) + ":";

    const std::string tInKey = pfx + "transform_in";
    const std::string tKey = pfx + "transform";
    const std::string sInKey = pfx + "source_in";
    const std::string sKey = pfx + "source";
    liveKeys.insert({tInKey, tKey, sInKey, sKey});

    DagLayerCache lc;
    lc.lid = lid;
    lc.hasEffects = !l->effects.empty();

    lc.tInId = graph.ensure_node(tInKey, DagNodeKind::External, lid).id;
    DagNode& tNode = graph.ensure_node(tKey, DagNodeKind::Transform, lid);
    const uint32_t tId = tNode.id;
    tNode.retainOutput = true;
    tNode.compute = nullptr;
    transformNodes[lid] = tId;

    lc.sInId = graph.ensure_node(sInKey, DagNodeKind::External, lid).id;
    DagNode& sNode = graph.ensure_node(sKey, DagNodeKind::Source, lid);
    const uint32_t sId = sNode.id;
    sNode.retainOutput = true;
    sNode.compute = nullptr;
    graph.set_inputs(sId, {lc.sInId});
    sourceNodes[lid] = sId;

    uint32_t curImgId = sId;
    size_t enabledCount = 0;
    for (const EffectStep& step : l->effects)
      if (step.enabled) ++enabledCount;

    size_t seenEnabled = 0;
    for (const EffectStep& step : l->effects) {
      if (!step.enabled) continue;
      ++seenEnabled;
      const bool isLast = (seenEnabled == enabledCount);
      const std::string fInKey = pfx + "fx_in:" + step.id;
      const std::string fKey = pfx + "fx:" + step.id;
      liveKeys.insert({fInKey, fKey});

      const uint32_t fInId =
          graph.ensure_node(fInKey, DagNodeKind::External, lid, step.id).id;
      DagNode& fNode =
          graph.ensure_node(fKey, DagNodeKind::Effect, lid, step.id);
      const uint32_t fId = fNode.id;
      // Keep final output for every layer and intermediates only for the active layer.
      fNode.retainOutput = isLast || (lid == selectedLayer);
      fNode.compute = nullptr;
      fNode.releaseTransient = nullptr;
      graph.set_inputs(fId, {curImgId, fInId});
      lc.fx.push_back({step.id, fInId, fId});
      curImgId = fId;
    }
    lc.finalImgId = curImgId;
    finalImageNodes[lid] = curImgId;

    if (l->visible) {
      const std::string bKey = pfx + "board";
      liveKeys.insert(bKey);
      DagNode& bNode = graph.ensure_node(bKey, DagNodeKind::Board, lid);
      lc.boardId = bNode.id;
      bNode.retainOutput = true;
      bNode.compute = nullptr;
      graph.set_inputs(lc.boardId, {tId, curImgId});
      boardNodes.push_back(lc.boardId);
    }

    hash_layer_externals(graph, *l, timeKey, lc);
    nextLayers.push_back(std::move(lc));
  }

  // Pass 2: wire cross-layer edges (parent transforms, group->child image
  // composition, Each-group member dependencies, and external effect masks).
  const HierarchyIndex& hier = doc.hierarchy();
  std::unordered_map<int, std::vector<uint32_t>> groupChildImgs;
  std::unordered_map<std::string, std::vector<std::pair<int, uint32_t>>>
      depositedByName;
  for (const DagLayerCache& lc : nextLayers) {
    const Layer* l = doc.layer(lc.lid);
    if (!l) continue;
    const std::string dep = doc.eval_word(lc.lid, "deposit_field", "");
    if (!dep.empty())
      depositedByName[dep].push_back({lc.lid, lc.finalImgId});
    if (l->parent <= 0 || l->parent == lc.lid) continue;
    const Layer* p = doc.layer(l->parent);
    if (p && p->kind == "shape" && p->groupApply == GroupApply::Composite &&
        doc.eval_word(l->parent, "shape", "") == "null") {
      groupChildImgs[l->parent].push_back(lc.finalImgId);
    }
  }
  bool anyAnimEdgeRef = false;
  for (const DagLayerCache& lc : nextLayers) {
    const int lid = lc.lid;
    const Layer* l = doc.layer(lid);
    if (!l) continue;
    const auto& eachGroups = hier.each_of(lid);

    if (const auto tIt = transformNodes.find(lid);
        tIt != transformNodes.end()) {
      std::vector<uint32_t> tInputs = {lc.tInId};
      if (l->parent > 0) {
        const auto pIt = transformNodes.find(l->parent);
        if (pIt != transformNodes.end()) tInputs.push_back(pIt->second);
      }
      for (const EachGroupMember& gm : eachGroups) {
        if (const auto gIt = transformNodes.find(gm.group);
            gIt != transformNodes.end() &&
            std::find(tInputs.begin(), tInputs.end(), gIt->second) ==
                tInputs.end()) {
          tInputs.push_back(gIt->second);
        }
      }
      graph.set_inputs(tIt->second, std::move(tInputs));
    }

    const auto sIt = sourceNodes.find(lid);
    if (sIt == sourceNodes.end()) continue;
    const uint32_t sId = sIt->second;
    {
      std::vector<uint32_t> sInputs = {lc.sInId};
      if (const auto gcIt = groupChildImgs.find(lid);
          gcIt != groupChildImgs.end() && !gcIt->second.empty()) {
        sInputs.insert(sInputs.end(), gcIt->second.begin(), gcIt->second.end());
      }
      for (const EachGroupMember& gm : eachGroups) {
        if (const auto gIt = sourceNodes.find(gm.group);
            gIt != sourceNodes.end() &&
            std::find(sInputs.begin(), sInputs.end(), gIt->second) ==
                sInputs.end()) {
          sInputs.push_back(gIt->second);
        }
      }
      if (sInputs.size() > 1) graph.set_inputs(sId, std::move(sInputs));
    }

    uint32_t prevImgId = sId;
    size_t fxIdx = 0;
    for (const EffectStep& step : l->effects) {
      if (!step.enabled) continue;
      const DagFxCache& fc = lc.fx[fxIdx++];
      std::vector<uint32_t> fInputs = {prevImgId, fc.fInId};
      std::string maskMode =
          doc.eval_word(lid, step.id + ":effect_mask", "");
      std::string maskLayerKey = step.id + ":effect_mask_layer";
      std::string maskFieldKey = step.id + ":effect_mask_field";
      if (maskMode.empty()) {
        maskMode = doc.eval_word(lid, "effect_mask", "auto");
        maskLayerKey = "effect_mask_layer";
        maskFieldKey = "effect_mask_field";
      }
      const auto evalEdgeNum = [&](const std::string& propName) {
        return evalNumber ? evalNumber(lid, propName, time, 0.0)
                          : doc.eval_number(lid, propName, time, 0.0);
      };
      int maskRef = 0;
      if (maskMode == "below") {
        maskRef = layer_below_in_order(doc, lid);
      } else if (maskMode == "layer") {
        if (doc.property_is_animated(lid, maskLayerKey)) anyAnimEdgeRef = true;
        maskRef = (int)std::lround(evalEdgeNum(maskLayerKey));
      } else if (maskMode == "field") {
        std::string fName = doc.eval_word(lid, maskFieldKey, "");
        if (fName.empty() && maskFieldKey != "effect_mask_field")
          fName = doc.eval_word(lid, "effect_mask_field", "");
        if (const auto dIt = depositedByName.find(fName);
            dIt != depositedByName.end()) {
          for (const auto& [depLid, depImg] : dIt->second) {
            if (depLid != lid) fInputs.push_back(depImg);
          }
        }
      }
      if (maskRef > 0 && maskRef != lid) {
        const auto mIt = finalImageNodes.find(maskRef);
        if (mIt != finalImageNodes.end()) fInputs.push_back(mIt->second);
      }
      // Also wire explicit `picture_ref:<n>` and `field:<name>` external texture
      // references so producers evaluate before consumers.
      for (const auto& [pname, prop] : l->properties) {
        const bool matchStep =
            is_effect_prop_for(pname, step.id) ||
            (pname.find(':') == std::string::npos && pname.rfind("js_", 0) == 0);
        if (!matchStep) continue;
        if (prop.hasWord && prop.word.rfind("field:", 0) == 0) {
          const std::string fName = prop.word.substr(6);
          if (const auto dIt = depositedByName.find(fName);
              dIt != depositedByName.end()) {
            for (const auto& [depLid, depImg] : dIt->second)
              if (depLid != lid) fInputs.push_back(depImg);
          }
          continue;
        }
        if (pname.find("picture_ref") == std::string::npos) continue;
        if (prop.keyframes.size() > 1) anyAnimEdgeRef = true;
        const int ref = (int)std::lround(evalEdgeNum(pname));
        if (ref > 0 && ref != lid) {
          const auto mIt = finalImageNodes.find(ref);
          if (mIt != finalImageNodes.end()) fInputs.push_back(mIt->second);
        }
      }
      graph.set_inputs(fc.fId, std::move(fInputs));
      prevImgId = fc.fId;
    }
    // Wire layer-level `temporal_field` driver dependency so driver evaluates before consumer.
    const std::string tMode = doc.eval_word(lid, "temporal_mode", "");
    if (!tMode.empty() && tMode != "none") {
      if (doc.property_is_animated(lid, "temporal_field")) anyAnimEdgeRef = true;
      const int tfRef = (int)std::lround(
          evalNumber ? evalNumber(lid, "temporal_field", time, 0.0)
                     : doc.eval_number(lid, "temporal_field", time, 0.0));
      if (tfRef > 0 && tfRef != lid) {
        if (const auto mIt = finalImageNodes.find(tfRef);
            mIt != finalImageNodes.end()) {
          if (const DagNode* cur = graph.node(prevImgId)) {
            std::vector<uint32_t> merged = cur->inputs;
            merged.push_back(mIt->second);
            graph.set_inputs(prevImgId, std::move(merged));
          }
        }
      }
    }
  }

  graph.prune_unused(liveKeys);

  cache.doc = &doc;
  cache.structureVersion = doc.structure_version();
  cache.selectedLayer = selectedLayer;
  cache.lastTimeKey = timeKey;
  cache.hasAnimatedEdgeRef = anyAnimEdgeRef;
  cache.lastSyncChangedAny = true;
  cache.layers = std::move(nextLayers);
  cache.finalImgByLayer = std::move(finalImageNodes);
  cache.boardNodes = boardNodes;
  cache.topoLayers = graph.topological_layers(cache.boardNodes);
  cache.hashedLayersLastSync = cache.layers.size();
  ++cache.topologyBuilds;
  return boardNodes;
}

}  // namespace motolii::core
