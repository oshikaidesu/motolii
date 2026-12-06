// In-memory CoreDocument implementation, transactions, and clean SQLite I/O.
#include "core/document.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <cstdio>

namespace motolii::core {

namespace {

constexpr double kKeyTimeEpsilon = 1e-6;

bool exec_sql(sqlite3* db, const char* sql, std::string* error) {
  char* msg = nullptr;
  const int rc = sqlite3_exec(db, sql, nullptr, nullptr, &msg);
  if (rc != SQLITE_OK) {
    if (error) *error = msg ? msg : sqlite3_errmsg(db);
    sqlite3_free(msg);
    return false;
  }
  return true;
}

bool is_dag_edge_prop(const std::string& name) {
  return name.find("effect_mask") != std::string::npos ||
         name.find("picture_ref") != std::string::npos;
}

bool properties_equal(const Property& a, const Property& b) {
  if (a.isWord != b.isWord || a.hasWord != b.hasWord ||
      a.hasNumeric != b.hasNumeric ||
      a.hasExplicitEasing != b.hasExplicitEasing ||
      a.expression != b.expression || a.loop != b.loop)
    return false;
  if ((a.hasWord || a.isWord) && a.word != b.word) return false;
  if (a.hasNumeric || !a.isWord) {
    if (a.number != b.number || a.keyframes.size() != b.keyframes.size())
      return false;
    for (size_t i = 0; i < a.keyframes.size(); ++i) {
      if (a.keyframes[i].time != b.keyframes[i].time ||
          a.keyframes[i].value != b.keyframes[i].value ||
          a.keyframes[i].easing != b.keyframes[i].easing ||
          a.keyframes[i].interpKind != b.keyframes[i].interpKind ||
          a.keyframes[i].interpParams != b.keyframes[i].interpParams ||
          a.keyframes[i].ownEasing != b.keyframes[i].ownEasing)
        return false;
    }
  }
  return true;
}

}  // namespace

CoreDocument::CoreDocument() = default;

CoreDocument::Snapshot CoreDocument::capture() const {
  return Snapshot{settings_, order_, layers_, easings_, nextLayerId_,
                  nextEffectId_};
}

void CoreDocument::touch_document() { ++revision_; }

void CoreDocument::touch_structure() {
  ++structureVersion_;
  ++revision_;
}

void CoreDocument::before_mutation() {
  if (txDepth_ > 0) {
    txMutated_ = true;
    return;
  }
  txBefore_ = capture();
}

void CoreDocument::after_auto_mutation() {
  if (txDepth_ > 0) return;
  if (txBefore_) {
    undoStack_.push_back(std::move(*txBefore_));
    txBefore_.reset();
    redoStack_.clear();
  }
}

void CoreDocument::restore_with_bumped_versions(const Snapshot& target) {
  overlays_.clear();
  const auto prevLayers = std::move(layers_);
  const bool orderChanged = (order_ != target.order);
  settings_ = target.settings;
  settings_.version = ++versionClock_;
  order_ = target.order;
  layers_ = target.layers;
  easings_ = target.easings;
  nextLayerId_ = target.nextLayerId;
  nextEffectId_ = target.nextEffectId;

  bool structChanged = orderChanged || prevLayers.size() != layers_.size();

  // Bump versions for any layer/property/effect that differs from the previous
  // state so downstream Reactive DAG nodes strictly re-evaluate on rollback/undo.
  for (auto& [id, layer] : layers_) {
    const auto prevIt = prevLayers.find(id);
    if (prevIt == prevLayers.end()) {
      structChanged = true;
      layer.version = ++versionClock_;
      for (auto& [k, prop] : layer.properties) prop.version = ++versionClock_;
      for (auto& fx : layer.effects) fx.version = ++versionClock_;
      continue;
    }
    const Layer& prev = prevIt->second;
    if (layer.parent != prev.parent || layer.visible != prev.visible ||
        layer.effects.size() != prev.effects.size()) {
      structChanged = true;
    }
    const bool metaChanged =
        layer.parent != prev.parent || layer.kind != prev.kind ||
        layer.name != prev.name || layer.space != prev.space ||
        layer.postProcess != prev.postProcess || layer.start != prev.start ||
        layer.duration != prev.duration || layer.visible != prev.visible ||
        layer.effects.size() != prev.effects.size();
    bool anyChanged =
        metaChanged || prev.properties.size() != layer.properties.size();
    for (auto& [k, prop] : layer.properties) {
      const auto pIt = prev.properties.find(k);
      if (pIt == prev.properties.end() || !properties_equal(prop, pIt->second)) {
        prop.version = ++versionClock_;
        anyChanged = true;
        if (is_dag_edge_prop(k)) structChanged = true;
      } else {
        prop.version = pIt->second.version;
      }
    }
    if (!structChanged) {
      for (const auto& [k, _] : prev.properties) {
        if (is_dag_edge_prop(k) &&
            layer.properties.find(k) == layer.properties.end()) {
          structChanged = true;
          break;
        }
      }
    }
    for (size_t i = 0; i < layer.effects.size(); ++i) {
      if (i >= prev.effects.size() ||
          layer.effects[i].id != prev.effects[i].id ||
          layer.effects[i].file != prev.effects[i].file ||
          layer.effects[i].enabled != prev.effects[i].enabled) {
        layer.effects[i].version = ++versionClock_;
        anyChanged = true;
        structChanged = true;
      } else {
        layer.effects[i].version = prev.effects[i].version;
      }
    }
    layer.version = anyChanged ? ++versionClock_ : prev.version;
  }
  if (structChanged) touch_structure();
  else touch_document();
}

int CoreDocument::add_layer(const std::string& kind, const std::string& name,
                            LayerSpace space) {
  before_mutation();
  Layer l;
  l.id = nextLayerId_++;
  l.kind = kind.empty() ? "shape" : kind;
  l.name = name.empty() ? (l.kind + " " + std::to_string(l.id)) : name;
  l.space = space;
  l.postProcess = (space != LayerSpace::Screen2D);
  l.version = ++versionClock_;
  order_.push_back(l.id);
  layers_.emplace(l.id, std::move(l));
  touch_structure();
  after_auto_mutation();
  return order_.back();
}

bool CoreDocument::apply_layer_diff(
    Layer& dst, const Layer& prev, int explicitId, const std::string& kind,
    const std::string& name, int parent, LayerSpace space, bool postProcess,
    double start, double duration, bool visible,
    const std::vector<EffectStep>& effects, const PropertyMap& properties,
    bool& structChanged) {
  bool anyChanged = false;
  structChanged =
      explicitId > 0 && (prev.parent != parent || prev.visible != visible);
  const std::string normKind =
      explicitId == 0 ? "stage" : (kind.empty() ? "shape" : kind);
  const bool metaChanged =
      prev.parent != parent || prev.kind != normKind || prev.name != name ||
      prev.space != space || prev.postProcess != postProcess ||
      prev.start != start || prev.duration != duration ||
      prev.visible != visible;
  dst.id = explicitId;
  dst.parent = parent;
  dst.kind = normKind;
  dst.name = name;
  dst.space = space;
  dst.postProcess = postProcess;
  dst.start = start;
  dst.duration = duration;
  dst.visible = visible;
  if (metaChanged) anyChanged = true;

  std::vector<EffectStep> nextEffects = effects;
  bool fxChanged = (nextEffects.size() != prev.effects.size());
  for (size_t i = 0; i < nextEffects.size(); ++i) {
    const EffectStep* oldFx = nullptr;
    for (const EffectStep& old : prev.effects) {
      if (old.id == nextEffects[i].id) {
        oldFx = &old;
        break;
      }
    }
    if (oldFx && oldFx->file == nextEffects[i].file &&
        oldFx->enabled == nextEffects[i].enabled) {
      nextEffects[i].version = oldFx->version;
      if (i >= prev.effects.size() || prev.effects[i].id != nextEffects[i].id)
        fxChanged = true;
    } else {
      nextEffects[i].version = ++versionClock_;
      fxChanged = true;
    }
  }
  if (fxChanged) {
    dst.effects = std::move(nextEffects);
    anyChanged = true;
    if (explicitId > 0) structChanged = true;
  } else if (&dst != &prev) {
    dst.effects = std::move(nextEffects);
  }

  bool propsChanged = (properties.size() != prev.properties.size());
  for (const auto& [k, _] : prev.properties) {
    if (properties.find(k) == properties.end()) {
      propsChanged = true;
      if (explicitId > 0 && is_dag_edge_prop(k)) structChanged = true;
    }
  }
  PropertyMap nextProps = properties;
  for (auto& [k, prop] : nextProps) {
    const auto oldIt = prev.properties.find(k);
    if (oldIt != prev.properties.end() && properties_equal(prop, oldIt->second)) {
      prop.version = oldIt->second.version;
    } else {
      prop.version = ++versionClock_;
      propsChanged = true;
      if (explicitId > 0 && is_dag_edge_prop(k)) structChanged = true;
    }
  }
  if (propsChanged) {
    dst.properties = std::move(nextProps);
    anyChanged = true;
  } else if (&dst != &prev) {
    dst.properties = std::move(nextProps);
  }

  if (anyChanged) {
    dst.version = ++versionClock_;
  } else if (&dst != &prev) {
    dst.version = prev.version;
  }
  return anyChanged;
}

bool CoreDocument::sync_layer(
    int explicitId, const std::string& kind, const std::string& name,
    int parent, LayerSpace space, bool postProcess, double start,
    double duration, bool visible, const std::vector<EffectStep>& effects,
    const PropertyMap& properties) {
  if (explicitId < 0) return false;
  if (explicitId > 0 && explicitId >= nextLayerId_) nextLayerId_ = explicitId + 1;
  auto it = layers_.find(explicitId);
  if (it == layers_.end()) {
    Layer l;
    l.id = explicitId;
    l.parent = parent;
    l.kind = explicitId == 0 ? "stage" : (kind.empty() ? "shape" : kind);
    l.name = name;
    l.space = space;
    l.postProcess = postProcess;
    l.start = start;
    l.duration = duration;
    l.visible = visible;
    l.version = ++versionClock_;
    l.effects = effects;
    for (EffectStep& s : l.effects) s.version = ++versionClock_;
    l.properties = properties;
    for (auto& [k, p] : l.properties) p.version = ++versionClock_;
    layers_.emplace(explicitId, std::move(l));
    if (explicitId == 0)
      touch_document();
    else
      touch_structure();
    return true;
  }

  bool structChanged = false;
  const bool anyChanged = apply_layer_diff(
      it->second, it->second, explicitId, kind, name, parent, space,
      postProcess, start, duration, visible, effects, properties,
      structChanged);
  if (anyChanged) {
    if (structChanged)
      touch_structure();
    else
      touch_document();
  }
  return anyChanged;
}

bool CoreDocument::set_live_overlay(
    int explicitId, const std::string& kind, const std::string& name,
    int parent, LayerSpace space, bool postProcess, double start,
    double duration, bool visible, const std::vector<EffectStep>& effects,
    const PropertyMap& properties) {
  if (explicitId < 0) return false;
  const auto baseIt = layers_.find(explicitId);
  if (baseIt == layers_.end()) return false;

  bool structChanged = false;
  auto ovIt = overlays_.find(explicitId);
  if (ovIt != overlays_.end()) {
    const bool anyChanged = apply_layer_diff(
        ovIt->second, ovIt->second, explicitId, kind, name, parent, space,
        postProcess, start, duration, visible, effects, properties,
        structChanged);
    if (anyChanged) {
      if (structChanged)
        touch_structure();
      else
        touch_document();
    }
    return anyChanged;
  }

  Layer ov;
  const bool anyChanged = apply_layer_diff(
      ov, baseIt->second, explicitId, kind, name, parent, space, postProcess,
      start, duration, visible, effects, properties, structChanged);
  if (!anyChanged) return false;
  overlays_.emplace(explicitId, std::move(ov));
  if (structChanged)
    touch_structure();
  else
    touch_document();
  return true;
}

bool CoreDocument::clear_live_overlay(int layerId) {
  auto ovIt = overlays_.find(layerId);
  if (ovIt == overlays_.end()) return false;
  const Layer ov = std::move(ovIt->second);
  overlays_.erase(ovIt);

  auto baseIt = layers_.find(layerId);
  if (baseIt == layers_.end()) {
    if (layerId > 0)
      touch_structure();
    else
      touch_document();
    return true;
  }

  Layer& base = baseIt->second;
  bool structChanged =
      layerId > 0 && (base.parent != ov.parent || base.visible != ov.visible ||
                      base.effects.size() != ov.effects.size());
  bool anyChanged =
      base.parent != ov.parent || base.kind != ov.kind ||
      base.name != ov.name || base.space != ov.space ||
      base.postProcess != ov.postProcess || base.start != ov.start ||
      base.duration != ov.duration || base.visible != ov.visible ||
      base.effects.size() != ov.effects.size() ||
      base.properties.size() != ov.properties.size();

  // Bump versions in place only where committed state differs from the cleared
  // overlay so DagGraph re-evaluates affected nodes while skipping untouched ones.
  for (auto& [k, prop] : base.properties) {
    const auto pIt = ov.properties.find(k);
    if (pIt == ov.properties.end() || !properties_equal(prop, pIt->second)) {
      prop.version = ++versionClock_;
      anyChanged = true;
      if (layerId > 0 && is_dag_edge_prop(k)) structChanged = true;
    } else if (prop.version < pIt->second.version) {
      prop.version = pIt->second.version;
    }
  }
  for (const auto& [k, _] : ov.properties) {
    if (base.properties.find(k) == base.properties.end()) {
      anyChanged = true;
      if (layerId > 0 && is_dag_edge_prop(k)) structChanged = true;
    }
  }
  for (size_t i = 0; i < base.effects.size(); ++i) {
    const EffectStep* oldFx = nullptr;
    for (const EffectStep& o : ov.effects) {
      if (o.id == base.effects[i].id) {
        oldFx = &o;
        break;
      }
    }
    if (!oldFx || oldFx->file != base.effects[i].file ||
        oldFx->enabled != base.effects[i].enabled) {
      base.effects[i].version = ++versionClock_;
      anyChanged = true;
      if (layerId > 0) structChanged = true;
    } else if (i >= ov.effects.size() ||
               ov.effects[i].id != base.effects[i].id) {
      anyChanged = true;
      if (layerId > 0) structChanged = true;
    } else if (base.effects[i].version < oldFx->version) {
      base.effects[i].version = oldFx->version;
    }
  }

  if (anyChanged || base.version <= ov.version) base.version = ++versionClock_;
  if (structChanged)
    touch_structure();
  else
    touch_document();
  return true;
}

void CoreDocument::clear_all_live_overlays() {
  if (overlays_.empty()) return;
  std::vector<int> ids;
  ids.reserve(overlays_.size());
  for (const auto& [id, _] : overlays_) ids.push_back(id);
  for (int id : ids) clear_live_overlay(id);
}

bool CoreDocument::has_live_overlay(int layerId) const {
  return overlays_.find(layerId) != overlays_.end();
}

void CoreDocument::sync_order_and_prune(const std::vector<int>& order,
                                        const std::vector<int>* keepIds) {
  bool structChanged = (order_ != order);
  bool docChanged = false;
  for (auto it = layers_.begin(); it != layers_.end();) {
    if (it->first == 0) {
      if (keepIds &&
          std::find(keepIds->begin(), keepIds->end(), 0) == keepIds->end()) {
        overlays_.erase(0);
        it = layers_.erase(it);
        docChanged = true;
      } else {
        ++it;
      }
      continue;
    }
    const bool inOrder =
        std::find(order.begin(), order.end(), it->first) != order.end();
    const bool inKeep =
        keepIds &&
        std::find(keepIds->begin(), keepIds->end(), it->first) != keepIds->end();
    if (!inOrder && !inKeep) {
      overlays_.erase(it->first);
      it = layers_.erase(it);
      structChanged = true;
    } else {
      ++it;
    }
  }
  if (structChanged) {
    order_ = order;
    touch_structure();
  } else if (docChanged) {
    touch_document();
  }
}

void CoreDocument::set_layer_order(const std::vector<int>& order) {
  if (order_ != order) {
    order_ = order;
    touch_structure();
  }
}

bool CoreDocument::erase_layer_entry(int layerId) {
  overlays_.erase(layerId);
  auto it = layers_.find(layerId);
  const auto oit = std::find(order_.begin(), order_.end(), layerId);
  if (it == layers_.end() && oit == order_.end()) return false;
  if (it != layers_.end()) layers_.erase(it);
  if (oit != order_.end()) {
    order_.erase(oit);
    touch_structure();
  } else {
    touch_document();
  }
  return true;
}

const std::string* CoreDocument::find_easing(std::string_view name) const {
  // Linear scan avoided via string lookup (easings table is small and
  // unordered_map<std::string, std::string> keeps header ABI simple).
  const auto it = easings_.find(std::string(name));
  return it == easings_.end() ? nullptr : &it->second;
}

void CoreDocument::set_easing(const std::string& name,
                              const std::string& expression) {
  if (name.empty()) return;
  auto it = easings_.find(name);
  if (it != easings_.end() && it->second == expression) return;
  easings_[name] = expression;
  touch_document();
}

void CoreDocument::remove_easing(const std::string& name) {
  if (easings_.erase(name) > 0) touch_document();
}

void CoreDocument::clear_easings() {
  if (!easings_.empty()) {
    easings_.clear();
    touch_document();
  }
}

bool CoreDocument::sync_easings(
    const std::unordered_map<std::string, std::string>& easings) {
  if (easings_ == easings) return false;
  easings_ = easings;
  touch_document();
  return true;
}

void CoreDocument::ensure_layer_exists(int layerId, const std::string& kind) {
  if (layerId < 0 || has_layer(layerId)) return;
  Layer l;
  l.id = layerId;
  l.kind = layerId == 0 ? "stage" : (kind.empty() ? "shape" : kind);
  l.version = ++versionClock_;
  layers_.emplace(layerId, std::move(l));
  if (layerId > 0) {
    if (layerId >= nextLayerId_) nextLayerId_ = layerId + 1;
    if (std::find(order_.begin(), order_.end(), layerId) == order_.end())
      order_.push_back(layerId);
    touch_structure();
  } else {
    touch_document();
  }
}

bool CoreDocument::upsert_numeric_key(int layerId, const std::string& name,
                                      double time, double value,
                                      const std::string* explicitEasing) {
  auto it = layers_.find(layerId);
  if (it == layers_.end() || name.empty() || !std::isfinite(time) ||
      !std::isfinite(value))
    return false;
  Property& p = it->second.properties[name];
  if (explicitEasing == nullptr && time == 0.0 && p.keyframes.empty() &&
      !p.hasExplicitEasing) {
    if (p.hasNumeric && !p.isWord && p.number == value) return true;
    p.hasNumeric = true;
    if (!p.hasWord) p.isWord = false;
    p.number = value;
  } else {
    if (p.hasNumeric && p.keyframes.empty() &&
        std::fabs(time) > kKeyTimeEpsilon) {
      p.keyframes.push_back(Keyframe{0.0, p.number, ""});
    }
    const std::string easingStr = explicitEasing ? *explicitEasing : "";
    bool replaced = false;
    for (Keyframe& k : p.keyframes) {
      if (std::fabs(k.time - time) <= kKeyTimeEpsilon) {
        k.time = time;
        k.value = value;
        if (explicitEasing) k.easing = easingStr;
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      p.keyframes.push_back(Keyframe{time, value, easingStr});
      std::sort(p.keyframes.begin(), p.keyframes.end(),
                [](const Keyframe& a, const Keyframe& b) {
                  return a.time < b.time;
                });
    }
    p.hasNumeric = true;
    if (!p.hasWord) p.isWord = false;
    if (explicitEasing != nullptr) p.hasExplicitEasing = true;
    p.number = p.keyframes.front().value;
  }
  p.version = ++versionClock_;
  it->second.version = ++versionClock_;
  if (layerId > 0 && is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  return true;
}

bool CoreDocument::set_property_word(int layerId, const std::string& name,
                                     const std::string& value) {
  auto it = layers_.find(layerId);
  if (it == layers_.end() || name.empty()) return false;
  Property& p = it->second.properties[name];
  if (p.hasWord && p.isWord && p.word == value) return true;
  p.hasWord = true;
  p.isWord = true;
  p.word = value;
  if (name == "kind" && layerId > 0 && !value.empty()) it->second.kind = value;
  if (name == "name") it->second.name = value;
  p.version = ++versionClock_;
  it->second.version = ++versionClock_;
  if (layerId > 0 && is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  return true;
}

bool CoreDocument::erase_property(int layerId, const std::string& name) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  auto pit = it->second.properties.find(name);
  if (pit == it->second.properties.end()) return false;
  it->second.properties.erase(pit);
  it->second.version = ++versionClock_;
  if (layerId > 0 && is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  return true;
}

bool CoreDocument::erase_keyframe_at(int layerId, const std::string& name,
                                     double time) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  auto pit = it->second.properties.find(name);
  if (pit == it->second.properties.end() || !pit->second.hasNumeric)
    return false;
  Property& p = pit->second;
  if (p.keyframes.empty()) {
    if (std::fabs(time) > kKeyTimeEpsilon) return false;
    p.hasNumeric = false;
    p.number = 0.0;
    p.hasExplicitEasing = false;
    p.loop.clear();
    if (!p.hasWord) {
      it->second.properties.erase(pit);
    } else {
      p.version = ++versionClock_;
    }
  } else {
    const size_t before = p.keyframes.size();
    p.keyframes.erase(
        std::remove_if(p.keyframes.begin(), p.keyframes.end(),
                       [&](const Keyframe& k) {
                         return std::fabs(k.time - time) <= kKeyTimeEpsilon;
                       }),
        p.keyframes.end());
    if (p.keyframes.size() == before) return false;
    if (p.keyframes.empty()) {
      p.hasNumeric = false;
      p.number = 0.0;
      p.hasExplicitEasing = false;
      p.loop.clear();
      if (!p.hasWord) {
        it->second.properties.erase(pit);
      } else {
        p.version = ++versionClock_;
      }
    } else {
      p.number = p.keyframes.front().value;
      p.version = ++versionClock_;
    }
  }
  it->second.version = ++versionClock_;
  if (layerId > 0 && is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  return true;
}

bool CoreDocument::remove_layer(int layerId) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  before_mutation();
  overlays_.erase(layerId);
  layers_.erase(it);
  order_.erase(std::remove(order_.begin(), order_.end(), layerId), order_.end());
  for (auto& [id, l] : layers_) {
    if (l.parent == layerId) {
      l.parent = 0;
      l.version = ++versionClock_;
    }
  }
  touch_structure();
  after_auto_mutation();
  return true;
}

bool CoreDocument::has_layer(int layerId) const {
  return layers_.find(layerId) != layers_.end();
}

const Layer* CoreDocument::layer(int layerId) const {
  if (const auto ov = overlays_.find(layerId); ov != overlays_.end())
    return &ov->second;
  const auto it = layers_.find(layerId);
  return it == layers_.end() ? nullptr : &it->second;
}

const Layer* CoreDocument::committed_layer(int layerId) const {
  const auto it = layers_.find(layerId);
  return it == layers_.end() ? nullptr : &it->second;
}

bool CoreDocument::set_parent(int layerId, int parentId) {
  auto it = layers_.find(layerId);
  if (it == layers_.end() || parentId == layerId) return false;
  if (parentId > 0 && !has_layer(parentId)) return false;
  // Prevent parenting cycles.
  for (int up = parentId, hops = 0; up > 0 && hops < 64; ++hops) {
    if (up == layerId) return false;
    const Layer* p = committed_layer(up);
    up = p ? p->parent : 0;
  }
  if (it->second.parent == parentId) return true;
  before_mutation();
  it->second.parent = parentId;
  it->second.version = ++versionClock_;
  touch_structure();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_space(int layerId, LayerSpace space) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  if (it->second.space == space) return true;
  before_mutation();
  it->second.space = space;
  it->second.postProcess = (space != LayerSpace::Screen2D);
  it->second.version = ++versionClock_;
  touch_document();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_post_process(int layerId, bool enabled) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  if (it->second.postProcess == enabled) return true;
  before_mutation();
  it->second.postProcess = enabled;
  it->second.version = ++versionClock_;
  touch_document();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_timing(int layerId, double start, double duration) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  if (it->second.start == start && it->second.duration == duration) return true;
  before_mutation();
  it->second.start = start;
  it->second.duration = duration;
  it->second.version = ++versionClock_;
  touch_document();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_visible(int layerId, bool visible) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  if (it->second.visible == visible) return true;
  before_mutation();
  it->second.visible = visible;
  it->second.version = ++versionClock_;
  touch_structure();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_number(int layerId, const std::string& name,
                              double value) {
  auto it = layers_.find(layerId);
  if (it == layers_.end() || name.empty() || !std::isfinite(value))
    return false;
  if (const auto pit = it->second.properties.find(name);
      pit != it->second.properties.end() && !pit->second.isWord &&
      pit->second.hasNumeric && pit->second.keyframes.empty() &&
      pit->second.number == value)
    return true;
  before_mutation();
  Property& p = layers_.at(layerId).properties[name];
  p.isWord = false;
  p.hasWord = false;
  p.word.clear();
  p.hasNumeric = true;
  p.hasExplicitEasing = false;
  p.loop.clear();
  p.number = value;
  p.keyframes.clear();
  p.version = ++versionClock_;
  layers_.at(layerId).version = ++versionClock_;
  if (is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_word(int layerId, const std::string& name,
                            const std::string& value) {
  auto it = layers_.find(layerId);
  if (it == layers_.end() || name.empty()) return false;
  if (const auto pit = it->second.properties.find(name);
      pit != it->second.properties.end() && pit->second.isWord &&
      pit->second.hasWord && pit->second.word == value)
    return true;
  before_mutation();
  Property& p = layers_.at(layerId).properties[name];
  p.isWord = true;
  p.hasWord = true;
  p.word = value;
  p.version = ++versionClock_;
  layers_.at(layerId).version = ++versionClock_;
  if (is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_keyframe(int layerId, const std::string& name,
                                double time, double value,
                                const std::string& easing) {
  auto it = layers_.find(layerId);
  if (it == layers_.end() || name.empty() || !std::isfinite(time) ||
      !std::isfinite(value))
    return false;
  before_mutation();
  Property& p = layers_.at(layerId).properties[name];
  p.isWord = false;
  p.hasNumeric = true;
  if (!easing.empty()) p.hasExplicitEasing = true;
  bool replaced = false;
  for (Keyframe& k : p.keyframes) {
    if (std::fabs(k.time - time) <= kKeyTimeEpsilon) {
      k.time = time;
      k.value = value;
      if (!easing.empty()) k.easing = easing;
      replaced = true;
      break;
    }
  }
  if (!replaced) {
    p.keyframes.push_back(Keyframe{time, value, easing});
    std::sort(p.keyframes.begin(), p.keyframes.end(),
              [](const Keyframe& a, const Keyframe& b) {
                return a.time < b.time;
              });
  }
  p.number = value;
  p.version = ++versionClock_;
  layers_.at(layerId).version = ++versionClock_;
  if (is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  after_auto_mutation();
  return true;
}

bool CoreDocument::remove_keyframe(int layerId, const std::string& name,
                                   double time) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  auto pIt = it->second.properties.find(name);
  if (pIt == it->second.properties.end()) return false;
  const auto& keys = pIt->second.keyframes;
  const auto found = std::find_if(keys.begin(), keys.end(), [&](const Keyframe& k) {
    return std::fabs(k.time - time) <= kKeyTimeEpsilon;
  });
  if (found == keys.end()) return false;
  before_mutation();
  auto& mutableKeys = layers_.at(layerId).properties.at(name).keyframes;
  mutableKeys.erase(
      std::remove_if(mutableKeys.begin(), mutableKeys.end(),
                     [&](const Keyframe& k) {
                       return std::fabs(k.time - time) <= kKeyTimeEpsilon;
                     }),
      mutableKeys.end());
  layers_.at(layerId).properties.at(name).version = ++versionClock_;
  layers_.at(layerId).version = ++versionClock_;
  if (is_dag_edge_prop(name))
    touch_structure();
  else
    touch_document();
  after_auto_mutation();
  return true;
}

std::string CoreDocument::add_effect(int layerId, const std::string& file,
                                     const std::string& explicitId) {
  auto it = layers_.find(layerId);
  if (it == layers_.end() || file.empty()) return {};
  before_mutation();
  EffectStep step;
  step.id = explicitId.empty() ? ("fx_" + std::to_string(nextEffectId_++))
                               : explicitId;
  step.file = file;
  step.enabled = true;
  step.version = ++versionClock_;
  const std::string outId = step.id;
  layers_.at(layerId).effects.push_back(std::move(step));
  layers_.at(layerId).version = ++versionClock_;
  touch_structure();
  after_auto_mutation();
  return outId;
}

bool CoreDocument::remove_effect(int layerId, const std::string& effectId) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  const auto& fxs = it->second.effects;
  const bool exists = std::any_of(fxs.begin(), fxs.end(),
                                  [&](const EffectStep& s) {
                                    return s.id == effectId;
                                  });
  if (!exists) return false;
  before_mutation();
  auto& mutableFx = layers_.at(layerId).effects;
  mutableFx.erase(
      std::remove_if(mutableFx.begin(), mutableFx.end(),
                     [&](const EffectStep& s) { return s.id == effectId; }),
      mutableFx.end());
  layers_.at(layerId).version = ++versionClock_;
  touch_structure();
  after_auto_mutation();
  return true;
}

bool CoreDocument::set_effect_enabled(int layerId, const std::string& effectId,
                                      bool enabled) {
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return false;
  for (const EffectStep& s : it->second.effects) {
    if (s.id == effectId) {
      if (s.enabled == enabled) return true;
      before_mutation();
      for (EffectStep& m : layers_.at(layerId).effects) {
        if (m.id == effectId) {
          m.enabled = enabled;
          m.version = ++versionClock_;
          break;
        }
      }
      layers_.at(layerId).version = ++versionClock_;
      touch_structure();
      after_auto_mutation();
      return true;
    }
  }
  return false;
}

bool CoreDocument::translate_layers(const std::vector<int>& layerIds, double dx,
                                    double dy, double dz, double time) {
  if (layerIds.empty()) return false;
  bool any = false;
  for (int id : layerIds) {
    if (has_layer(id)) {
      any = true;
      break;
    }
  }
  if (!any) return false;
  auto shiftAxis = [&](int id, const char* axis, double delta) {
    if (delta == 0.0 || !std::isfinite(delta)) return;
    auto lit = layers_.find(id);
    if (lit == layers_.end()) return;
    auto pit = lit->second.properties.find(axis);
    if (pit != lit->second.properties.end() && !pit->second.isWord &&
        !pit->second.keyframes.empty()) {
      before_mutation();
      Property& p = layers_.at(id).properties.at(axis);
      for (Keyframe& kf : p.keyframes) kf.value += delta;
      p.number += delta;
      p.version = ++versionClock_;
      layers_.at(id).version = ++versionClock_;
      touch_document();
      after_auto_mutation();
      return;
    }
    const double cur = eval_number(id, axis, time, 0.0);
    set_number(id, axis, cur + delta);
  };
  begin_transaction();
  for (int id : layerIds) {
    if (!has_layer(id)) continue;
    shiftAxis(id, "x", dx);
    shiftAxis(id, "y", dy);
    shiftAxis(id, "z", dz);
  }
  commit_transaction();
  return true;
}

double CoreDocument::eval_number(int layerId, const std::string& name,
                                 double time, double fallback) const {
  const Layer* l = layer(layerId);
  if (!l) return fallback;
  const auto it = l->properties.find(name);
  if (it == l->properties.end() || (!it->second.hasNumeric && it->second.isWord))
    return fallback;
  const Property& p = it->second;
  if (p.keyframes.empty()) return p.number;
  if (p.keyframes.size() == 1 || time <= p.keyframes.front().time)
    return p.keyframes.front().value;
  if (time >= p.keyframes.back().time) return p.keyframes.back().value;
  for (size_t i = 0; i + 1 < p.keyframes.size(); ++i) {
    const Keyframe& a = p.keyframes[i];
    const Keyframe& b = p.keyframes[i + 1];
    if (time >= a.time && time <= b.time) {
      const double span = b.time - a.time;
      const double u = span > 1e-12 ? (time - a.time) / span : 0.0;
      return a.value + (b.value - a.value) * u;
    }
  }
  return p.keyframes.back().value;
}

std::string CoreDocument::eval_word(int layerId, const std::string& name,
                                    const std::string& fallback) const {
  const Layer* l = layer(layerId);
  if (!l) return fallback;
  const auto it = l->properties.find(name);
  if (it == l->properties.end() || (!it->second.hasWord && !it->second.isWord))
    return fallback;
  return it->second.word;
}

uint64_t CoreDocument::property_version(int layerId,
                                        const std::string& name) const {
  const Layer* l = layer(layerId);
  if (!l) return 0;
  const auto it = l->properties.find(name);
  return it == l->properties.end() ? 0 : it->second.version;
}

bool CoreDocument::property_is_animated(int layerId,
                                        const std::string& name) const {
  const Layer* l = layer(layerId);
  if (!l) return false;
  const auto it = l->properties.find(name);
  if (it == l->properties.end()) return false;
  return it->second.keyframes.size() > 1 || !it->second.expression.empty();
}

void CoreDocument::begin_transaction() {
  if (txDepth_ == 0) {
    txBefore_ = capture();
    txMutated_ = false;
  }
  ++txDepth_;
}

bool CoreDocument::commit_transaction() {
  if (txDepth_ <= 0) return false;
  --txDepth_;
  if (txDepth_ == 0) {
    if (txMutated_ && txBefore_) {
      undoStack_.push_back(std::move(*txBefore_));
      redoStack_.clear();
    }
    txBefore_.reset();
    txMutated_ = false;
  }
  return true;
}

bool CoreDocument::rollback_transaction() {
  if (txDepth_ <= 0) return false;
  txDepth_ = 0;
  txMutated_ = false;
  if (txBefore_) {
    const Snapshot prev = std::move(*txBefore_);
    txBefore_.reset();
    restore_with_bumped_versions(prev);
  }
  return true;
}

bool CoreDocument::undo() {
  if (txDepth_ > 0 || undoStack_.empty()) return false;
  Snapshot target = std::move(undoStack_.back());
  undoStack_.pop_back();
  redoStack_.push_back(capture());
  restore_with_bumped_versions(target);
  return true;
}

bool CoreDocument::redo() {
  if (txDepth_ > 0 || redoStack_.empty()) return false;
  Snapshot target = std::move(redoStack_.back());
  redoStack_.pop_back();
  undoStack_.push_back(capture());
  restore_with_bumped_versions(target);
  return true;
}

bool CoreDocument::save_sqlite(const std::string& path,
                               std::string* error) const {
  sqlite3* db = nullptr;
  if (sqlite3_open(path.c_str(), &db) != SQLITE_OK) {
    if (error) *error = db ? sqlite3_errmsg(db) : "sqlite3_open failed";
    if (db) sqlite3_close(db);
    return false;
  }
  const auto finish = [&](bool ok) {
    sqlite3_close(db);
    return ok;
  };
  static const char* const kSchema = R"(
    BEGIN IMMEDIATE;
    DROP TABLE IF EXISTS core_keyframe;
    DROP TABLE IF EXISTS core_prop;
    DROP TABLE IF EXISTS core_fx;
    DROP TABLE IF EXISTS core_layer;
    DROP TABLE IF EXISTS core_meta;
    CREATE TABLE core_meta(
      width INTEGER, height INTEGER, frame_rate REAL, duration REAL,
      background TEXT, next_layer_id INTEGER, next_effect_id INTEGER
    );
    CREATE TABLE core_layer(
      id INTEGER PRIMARY KEY, ord INTEGER, parent INTEGER, kind TEXT,
      name TEXT, space INTEGER, post_process INTEGER, start REAL,
      duration REAL, visible INTEGER
    );
    CREATE TABLE core_prop(
      layer_id INTEGER, name TEXT, is_word INTEGER, number REAL, word TEXT,
      expression TEXT, PRIMARY KEY(layer_id, name)
    );
    CREATE TABLE core_keyframe(
      layer_id INTEGER, name TEXT, time REAL, value REAL, easing TEXT,
      PRIMARY KEY(layer_id, name, time)
    );
    CREATE TABLE core_fx(
      layer_id INTEGER, ord INTEGER, id TEXT, file TEXT, enabled INTEGER,
      PRIMARY KEY(layer_id, ord)
    );
  )";
  if (!exec_sql(db, kSchema, error)) return finish(false);

  sqlite3_stmt* stmt = nullptr;
  auto prep = [&](const char* sql) {
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, nullptr) != SQLITE_OK) {
      if (error) *error = sqlite3_errmsg(db);
      return false;
    }
    return true;
  };
  if (!prep("INSERT INTO core_meta VALUES(?,?,?,?,?,?,?)")) return finish(false);
  sqlite3_bind_int(stmt, 1, settings_.width);
  sqlite3_bind_int(stmt, 2, settings_.height);
  sqlite3_bind_double(stmt, 3, settings_.frameRate);
  sqlite3_bind_double(stmt, 4, settings_.duration);
  sqlite3_bind_text(stmt, 5, settings_.background.c_str(), -1, SQLITE_TRANSIENT);
  sqlite3_bind_int(stmt, 6, nextLayerId_);
  sqlite3_bind_int(stmt, 7, nextEffectId_);
  const bool metaOk = sqlite3_step(stmt) == SQLITE_DONE;
  sqlite3_finalize(stmt);
  if (!metaOk) {
    if (error) *error = sqlite3_errmsg(db);
    return finish(false);
  }

  for (size_t idx = 0; idx < order_.size(); ++idx) {
    const Layer* l = committed_layer(order_[idx]);
    if (!l) continue;
    if (!prep("INSERT INTO core_layer VALUES(?,?,?,?,?,?,?,?,?,?)"))
      return finish(false);
    sqlite3_bind_int(stmt, 1, l->id);
    sqlite3_bind_int(stmt, 2, (int)idx);
    sqlite3_bind_int(stmt, 3, l->parent);
    sqlite3_bind_text(stmt, 4, l->kind.c_str(), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, l->name.c_str(), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 6, (int)l->space);
    sqlite3_bind_int(stmt, 7, l->postProcess ? 1 : 0);
    sqlite3_bind_double(stmt, 8, l->start);
    sqlite3_bind_double(stmt, 9, l->duration);
    sqlite3_bind_int(stmt, 10, l->visible ? 1 : 0);
    const bool ok = sqlite3_step(stmt) == SQLITE_DONE;
    sqlite3_finalize(stmt);
    if (!ok) {
      if (error) *error = sqlite3_errmsg(db);
      return finish(false);
    }
    for (const auto& [pname, p] : l->properties) {
      if (!prep("INSERT INTO core_prop VALUES(?,?,?,?,?,?)"))
        return finish(false);
      sqlite3_bind_int(stmt, 1, l->id);
      sqlite3_bind_text(stmt, 2, pname.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_bind_int(stmt, 3, p.isWord ? 1 : 0);
      sqlite3_bind_double(stmt, 4, p.number);
      sqlite3_bind_text(stmt, 5, p.word.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_bind_text(stmt, 6, p.expression.c_str(), -1, SQLITE_TRANSIENT);
      const bool pOk = sqlite3_step(stmt) == SQLITE_DONE;
      sqlite3_finalize(stmt);
      if (!pOk) return finish(false);
      for (const Keyframe& k : p.keyframes) {
        if (!prep("INSERT INTO core_keyframe VALUES(?,?,?,?,?)"))
          return finish(false);
        sqlite3_bind_int(stmt, 1, l->id);
        sqlite3_bind_text(stmt, 2, pname.c_str(), -1, SQLITE_TRANSIENT);
        sqlite3_bind_double(stmt, 3, k.time);
        sqlite3_bind_double(stmt, 4, k.value);
        sqlite3_bind_text(stmt, 5, k.easing.c_str(), -1, SQLITE_TRANSIENT);
        const bool kOk = sqlite3_step(stmt) == SQLITE_DONE;
        sqlite3_finalize(stmt);
        if (!kOk) return finish(false);
      }
    }
    for (size_t fi = 0; fi < l->effects.size(); ++fi) {
      const EffectStep& fx = l->effects[fi];
      if (!prep("INSERT INTO core_fx VALUES(?,?,?,?,?)")) return finish(false);
      sqlite3_bind_int(stmt, 1, l->id);
      sqlite3_bind_int(stmt, 2, (int)fi);
      sqlite3_bind_text(stmt, 3, fx.id.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_bind_text(stmt, 4, fx.file.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_bind_int(stmt, 5, fx.enabled ? 1 : 0);
      const bool fOk = sqlite3_step(stmt) == SQLITE_DONE;
      sqlite3_finalize(stmt);
      if (!fOk) return finish(false);
    }
  }
  return finish(exec_sql(db, "COMMIT;", error));
}

bool CoreDocument::load_sqlite(const std::string& path, std::string* error) {
  sqlite3* db = nullptr;
  if (sqlite3_open_v2(path.c_str(), &db, SQLITE_OPEN_READONLY, nullptr) !=
      SQLITE_OK) {
    if (error) *error = db ? sqlite3_errmsg(db) : "sqlite3_open_v2 failed";
    if (db) sqlite3_close(db);
    return false;
  }
  const auto finish = [&](bool ok) {
    sqlite3_close(db);
    return ok;
  };
  Snapshot loaded;
  sqlite3_stmt* stmt = nullptr;
  auto prep = [&](const char* sql) {
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, nullptr) != SQLITE_OK) {
      if (error) *error = sqlite3_errmsg(db);
      return false;
    }
    return true;
  };
  auto colText = [](sqlite3_stmt* s, int idx) -> std::string {
    const auto* t = reinterpret_cast<const char*>(sqlite3_column_text(s, idx));
    return t ? std::string(t) : std::string();
  };

  if (!prep("SELECT width,height,frame_rate,duration,background,next_layer_id,"
            "next_effect_id FROM core_meta LIMIT 1"))
    return finish(false);
  if (sqlite3_step(stmt) == SQLITE_ROW) {
    loaded.settings.width = sqlite3_column_int(stmt, 0);
    loaded.settings.height = sqlite3_column_int(stmt, 1);
    loaded.settings.frameRate = sqlite3_column_double(stmt, 2);
    loaded.settings.duration = sqlite3_column_double(stmt, 3);
    loaded.settings.background = colText(stmt, 4);
    loaded.nextLayerId = sqlite3_column_int(stmt, 5);
    loaded.nextEffectId = sqlite3_column_int(stmt, 6);
  }
  sqlite3_finalize(stmt);

  if (!prep("SELECT id,parent,kind,name,space,post_process,start,duration,"
            "visible FROM core_layer ORDER BY ord ASC"))
    return finish(false);
  while (sqlite3_step(stmt) == SQLITE_ROW) {
    Layer l;
    l.id = sqlite3_column_int(stmt, 0);
    l.parent = sqlite3_column_int(stmt, 1);
    l.kind = colText(stmt, 2);
    l.name = colText(stmt, 3);
    l.space = static_cast<LayerSpace>(sqlite3_column_int(stmt, 4));
    l.postProcess = sqlite3_column_int(stmt, 5) != 0;
    l.start = sqlite3_column_double(stmt, 6);
    l.duration = sqlite3_column_double(stmt, 7);
    l.visible = sqlite3_column_int(stmt, 8) != 0;
    loaded.order.push_back(l.id);
    loaded.layers.emplace(l.id, std::move(l));
  }
  sqlite3_finalize(stmt);

  if (!prep("SELECT layer_id,name,is_word,number,word,expression FROM core_prop"))
    return finish(false);
  while (sqlite3_step(stmt) == SQLITE_ROW) {
    const int lid = sqlite3_column_int(stmt, 0);
    auto it = loaded.layers.find(lid);
    if (it == loaded.layers.end()) continue;
    Property p;
    p.isWord = sqlite3_column_int(stmt, 2) != 0;
    p.hasWord = p.isWord;
    p.hasNumeric = !p.isWord;
    p.number = sqlite3_column_double(stmt, 3);
    p.word = colText(stmt, 4);
    p.expression = colText(stmt, 5);
    it->second.properties[colText(stmt, 1)] = std::move(p);
  }
  sqlite3_finalize(stmt);

  if (!prep("SELECT layer_id,name,time,value,easing FROM core_keyframe "
            "ORDER BY time ASC"))
    return finish(false);
  while (sqlite3_step(stmt) == SQLITE_ROW) {
    const int lid = sqlite3_column_int(stmt, 0);
    auto it = loaded.layers.find(lid);
    if (it == loaded.layers.end()) continue;
    std::string easing = colText(stmt, 4);
    Property& prop = it->second.properties[colText(stmt, 1)];
    prop.hasNumeric = true;
    if (!easing.empty()) prop.hasExplicitEasing = true;
    prop.keyframes.push_back(Keyframe{sqlite3_column_double(stmt, 2),
                                      sqlite3_column_double(stmt, 3),
                                      std::move(easing)});
  }
  sqlite3_finalize(stmt);

  if (!prep("SELECT layer_id,id,file,enabled FROM core_fx ORDER BY ord ASC"))
    return finish(false);
  while (sqlite3_step(stmt) == SQLITE_ROW) {
    const int lid = sqlite3_column_int(stmt, 0);
    auto it = loaded.layers.find(lid);
    if (it == loaded.layers.end()) continue;
    EffectStep fx;
    fx.id = colText(stmt, 1);
    fx.file = colText(stmt, 2);
    fx.enabled = sqlite3_column_int(stmt, 3) != 0;
    it->second.effects.push_back(std::move(fx));
  }
  sqlite3_finalize(stmt);

  txDepth_ = 0;
  txMutated_ = false;
  txBefore_.reset();
  undoStack_.clear();
  redoStack_.clear();
  restore_with_bumped_versions(loaded);
  return finish(true);
}

}  // namespace motolii::core
