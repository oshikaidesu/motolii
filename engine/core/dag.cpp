// Reactive DAG evaluation and CoreDocument-to-DAG wiring.
#include "core/dag.h"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace motolii::core {

namespace {

inline void mix_u64(uint64_t& h, uint64_t v) {
  h ^= v;
  h *= 1099511628211ull;
}

inline void mix_str(uint64_t& h, const std::string& s) {
  for (unsigned char c : s) {
    h ^= c;
    h *= 1099511628211ull;
  }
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
  for (size_t i = 0; i < ord.size(); ++i) {
    if (ord[i] == layerId) return i > 0 ? ord[i - 1] : 0;
  }
  return 0;
}

}  // namespace

DagNode& DagGraph::ensure_node(const std::string& key, DagNodeKind kind,
                               int layerId, const std::string& effectId) {
  const auto it = byKey_.find(key);
  if (it != byKey_.end()) {
    DagNode& n = nodes_[it->second];
    n.kind = kind;
    n.layerId = layerId;
    n.effectId = effectId;
    return n;
  }
  DagNode n;
  n.id = (uint32_t)nodes_.size();
  n.key = key;
  n.kind = kind;
  n.layerId = layerId;
  n.effectId = effectId;
  nodes_.push_back(std::move(n));
  byKey_[key] = nodes_.back().id;
  return nodes_.back();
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

void DagGraph::set_external_version(uint32_t id, uint64_t version) {
  if (id >= nodes_.size()) return;
  DagNode& n = nodes_[id];
  if (n.externalVersion != version || n.version == 0) {
    n.externalVersion = version;
    n.version = version == 0 ? 1 : version;
    n.dirty = false;
  }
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
    if (n.compute) n.compute();
    n.lastInputVersions.resize(n.inputs.size());
    for (size_t i = 0; i < n.inputs.size(); ++i) {
      const uint32_t depId = n.inputs[i];
      n.lastInputVersions[i] = depId < nodes_.size() ? nodes_[depId].version : 0;
    }
    n.dirty = false;
    ++n.computeCount;
    ++n.version;
  }
  n.visiting = false;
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
    if (!n.retainOutput && n.releaseTransient) n.releaseTransient();
  }
}

void DagGraph::prune_unused(const std::set<std::string>& liveKeys) {
  for (auto it = byKey_.begin(); it != byKey_.end();) {
    if (liveKeys.find(it->first) == liveKeys.end()) {
      DagNode& dead = nodes_[it->second];
      if (dead.releaseTransient) dead.releaseTransient();
      dead.compute = nullptr;
      dead.releaseTransient = nullptr;
      dead.inputs.clear();
      dead.lastInputVersions.clear();
      it = byKey_.erase(it);
    } else {
      ++it;
    }
  }
}

std::vector<uint32_t> sync_document_dag(DagGraph& graph,
                                        const CoreDocument& doc, double time,
                                        int selectedLayer,
                                        const LayerDagHooks& hooks) {
  std::set<std::string> liveKeys;
  std::unordered_map<int, uint32_t> transformNodes;
  std::unordered_map<int, uint32_t> finalImageNodes;
  std::vector<uint32_t> boardNodes;

  // Quantize time to microsecond bucket for animated properties.
  const uint64_t timeKey = (uint64_t)std::llround(time * 1e6);

  // Pass 1: create all per-layer nodes and external input hashes.
  for (int lid : doc.layer_order()) {
    const Layer* l = doc.layer(lid);
    if (!l || !l->visible) continue;
    const std::string pfx = "L" + std::to_string(lid) + ":";

    uint64_t transformHash = 14695981039346656037ull;
    uint64_t sourceHash = 14695981039346656037ull;
    mix_str(sourceHash, l->kind);
    mix_u64(transformHash, (uint64_t)l->space);
    mix_u64(transformHash, l->postProcess ? 1ull : 0ull);
    mix_u64(transformHash, (uint64_t)l->parent);

    // Collect effect IDs so we separate source vs per-effect properties cleanly.
    std::set<std::string> fxIds;
    for (const EffectStep& s : l->effects) fxIds.insert(s.id);

    for (const auto& [pname, prop] : l->properties) {
      bool belongsToFx = false;
      for (const std::string& fid : fxIds) {
        if (is_effect_prop_for(pname, fid)) {
          belongsToFx = true;
          break;
        }
      }
      if (belongsToFx) continue;
      const bool anim = !prop.keyframes.empty() || !prop.expression.empty();
      if (is_transform_prop(pname)) {
        mix_str(transformHash, pname);
        mix_u64(transformHash, prop.version);
        if (anim) mix_u64(transformHash, timeKey);
      } else {
        mix_str(sourceHash, pname);
        mix_u64(sourceHash, prop.version);
        if (anim) mix_u64(sourceHash, timeKey);
      }
    }

    const std::string tInKey = pfx + "transform_in";
    const std::string tKey = pfx + "transform";
    const std::string sInKey = pfx + "source_in";
    const std::string sKey = pfx + "source";
    liveKeys.insert({tInKey, tKey, sInKey, sKey});

    const uint32_t tInId = graph.ensure_node(tInKey, DagNodeKind::External, lid).id;
    graph.set_external_version(tInId, transformHash);
    DagNode& tNode = graph.ensure_node(tKey, DagNodeKind::Transform, lid);
    const uint32_t tId = tNode.id;
    tNode.retainOutput = true;
    tNode.compute = hooks.onTransform
                        ? std::function<void()>([cb = hooks.onTransform, lid] {
                            cb(lid);
                          })
                        : nullptr;
    transformNodes[lid] = tId;

    const uint32_t sInId = graph.ensure_node(sInKey, DagNodeKind::External, lid).id;
    graph.set_external_version(sInId, sourceHash);
    DagNode& sNode = graph.ensure_node(sKey, DagNodeKind::Source, lid);
    const uint32_t sId = sNode.id;
    sNode.retainOutput = true;
    sNode.compute = hooks.onSource
                        ? std::function<void()>([cb = hooks.onSource, lid] {
                            cb(lid);
                          })
                        : nullptr;
    graph.set_inputs(sId, {sInId});

    uint32_t curImgId = sId;
    size_t enabledCount = 0;
    for (const EffectStep& step : l->effects)
      if (step.enabled) ++enabledCount;

    size_t seenEnabled = 0;
    for (const EffectStep& step : l->effects) {
      if (!step.enabled) continue;
      ++seenEnabled;
      const bool isLast = (seenEnabled == enabledCount);
      uint64_t fxHash = 14695981039346656037ull;
      mix_str(fxHash, step.file);
      mix_u64(fxHash, step.version);
      for (const auto& [pname, prop] : l->properties) {
        if (!is_effect_prop_for(pname, step.id)) continue;
        mix_str(fxHash, pname);
        mix_u64(fxHash, prop.version);
        if (!prop.keyframes.empty() || !prop.expression.empty())
          mix_u64(fxHash, timeKey);
      }
      const std::string fInKey = pfx + "fx_in:" + step.id;
      const std::string fKey = pfx + "fx:" + step.id;
      liveKeys.insert({fInKey, fKey});

      const uint32_t fInId =
          graph.ensure_node(fInKey, DagNodeKind::External, lid, step.id).id;
      graph.set_external_version(fInId, fxHash);
      DagNode& fNode = graph.ensure_node(fKey, DagNodeKind::Effect, lid, step.id);
      const uint32_t fId = fNode.id;
      // Keep final output for every layer and intermediates only for the active layer.
      fNode.retainOutput = isLast || (lid == selectedLayer);
      fNode.compute = hooks.onEffect
                          ? std::function<void()>(
                                [cb = hooks.onEffect, lid, eid = step.id] {
                                  cb(lid, eid);
                                })
                          : nullptr;
      fNode.releaseTransient =
          hooks.onReleaseEffect
              ? std::function<void()>(
                    [cb = hooks.onReleaseEffect, lid, eid = step.id] {
                      cb(lid, eid);
                    })
              : nullptr;
      graph.set_inputs(fId, {curImgId, fInId});
      curImgId = fId;
    }
    finalImageNodes[lid] = curImgId;

    const std::string bKey = pfx + "board";
    liveKeys.insert(bKey);
    DagNode& bNode = graph.ensure_node(bKey, DagNodeKind::Board, lid);
    const uint32_t bId = bNode.id;
    bNode.retainOutput = true;
    bNode.compute = hooks.onBoard
                        ? std::function<void()>([cb = hooks.onBoard, lid] {
                            cb(lid);
                          })
                        : nullptr;
    graph.set_inputs(bId, {tId, curImgId});
    boardNodes.push_back(bId);
  }

  // Pass 2: wire cross-layer edges (parent transforms & external effect masks).
  for (int lid : doc.layer_order()) {
    const Layer* l = doc.layer(lid);
    if (!l || !l->visible) continue;
    const std::string pfx = "L" + std::to_string(lid) + ":";

    const uint32_t tInId = graph.find(pfx + "transform_in")->id;
    const uint32_t tId = transformNodes[lid];
    std::vector<uint32_t> tInputs = {tInId};
    if (l->parent > 0) {
      const auto pIt = transformNodes.find(l->parent);
      if (pIt != transformNodes.end()) tInputs.push_back(pIt->second);
    }
    graph.set_inputs(tId, std::move(tInputs));

    uint32_t prevImgId = graph.find(pfx + "source")->id;
    for (const EffectStep& step : l->effects) {
      if (!step.enabled) continue;
      DagNode* fNode = graph.find(pfx + "fx:" + step.id);
      DagNode* fInNode = graph.find(pfx + "fx_in:" + step.id);
      if (!fNode || !fInNode) continue;
      std::vector<uint32_t> fInputs = {prevImgId, fInNode->id};
      std::string maskMode =
          doc.eval_word(lid, step.id + ":effect_mask", "");
      std::string maskLayerKey = step.id + ":effect_mask_layer";
      if (maskMode.empty()) {
        maskMode = doc.eval_word(lid, "effect_mask", "auto");
        maskLayerKey = "effect_mask_layer";
      }
      int maskRef = 0;
      if (maskMode == "below") {
        maskRef = layer_below_in_order(doc, lid);
      } else if (maskMode == "layer") {
        maskRef =
            (int)std::lround(doc.eval_number(lid, maskLayerKey, time, 0.0));
      }
      if (maskRef > 0 && maskRef != lid) {
        const auto mIt = finalImageNodes.find(maskRef);
        if (mIt != finalImageNodes.end()) fInputs.push_back(mIt->second);
      }
      // Also wire explicit `picture_ref:<n>` external texture references (e.g.
      // `// --picture@endImage`) so producers evaluate before consumers.
      for (const auto& [pname, prop] : l->properties) {
        if (!is_effect_prop_for(pname, step.id)) continue;
        if (pname.find("picture_ref") == std::string::npos) continue;
        const int ref = (int)std::lround(doc.eval_number(lid, pname, time, 0.0));
        if (ref > 0 && ref != lid) {
          const auto mIt = finalImageNodes.find(ref);
          if (mIt != finalImageNodes.end()) fInputs.push_back(mIt->second);
        }
      }
      graph.set_inputs(fNode->id, std::move(fInputs));
      prevImgId = fNode->id;
    }
  }

  graph.prune_unused(liveKeys);
  return boardNodes;
}

}  // namespace motolii::core
