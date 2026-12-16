// In-memory CoreDocument model, live drag overlays, and DAG version tracking.
#include "core/document.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <unordered_set>

namespace motolii::core {

std::vector<int> parse_group_links(std::string_view raw, int selfId) {
  std::vector<int> out;
  if (raw.empty()) return out;
  size_t i = 0;
  const size_t n = raw.size();
  while (i < n) {
    while (i < n &&
           (raw[i] == ' ' || raw[i] == '\t' || raw[i] == '\n' || raw[i] == '\r'))
      ++i;
    if (i >= n) break;
    size_t start = i;
    while (i < n && raw[i] != ' ' && raw[i] != '\t' && raw[i] != '\n' &&
           raw[i] != '\r')
      ++i;
    long val = 0;
    bool valid = (i > start);
    for (size_t k = start; k < i; ++k) {
      if (raw[k] < '0' || raw[k] > '9') {
        valid = false;
        break;
      }
      val = val * 10 + (raw[k] - '0');
      if (val > 2000000000L) {
        valid = false;
        break;
      }
    }
    if (!valid || val <= 0 || (int)val == selfId) continue;
    const int lid = (int)val;
    if (std::find(out.begin(), out.end(), lid) == out.end()) out.push_back(lid);
  }
  return out;
}

std::string format_group_links(const std::vector<int>& ids) {
  std::string out;
  for (size_t i = 0; i < ids.size(); ++i) {
    if (i > 0) out.push_back(' ');
    out += std::to_string(ids[i]);
  }
  return out;
}

namespace {

GroupApply extract_group_apply(const PropertyMap& props) {
  const auto it = props.find("group_apply");
  return (it != props.end() && it->second.hasWord && it->second.word == "each")
             ? GroupApply::Each
             : GroupApply::Composite;
}

std::vector<int> extract_group_links(const PropertyMap& props, int selfId) {
  const auto it = props.find("group_links");
  if (it == props.end() || !it->second.hasWord || it->second.word.empty())
    return {};
  return parse_group_links(it->second.word, selfId);
}

bool is_dag_edge_prop(const std::string& name) {
  return name == "shape" || name == "kind" || name == "group_apply" ||
         name == "group_links" ||
         name.find("effect_mask") != std::string::npos ||
         name.find("picture_ref") != std::string::npos;
}

bool properties_equal(const Property& a, const Property& b) {
  if (a.isWord != b.isWord || a.hasWord != b.hasWord ||
      a.hasNumeric != b.hasNumeric ||
      a.hasExplicitEasing != b.hasExplicitEasing || a.loop != b.loop)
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

void CoreDocument::touch_document() { ++revision_; }

void CoreDocument::touch_structure() {
  ++structureVersion_;
  ++revision_;
}

bool CoreDocument::apply_layer_diff(
    Layer& dst, const Layer& prev, int explicitId, const std::string& kind,
    const std::string& name, int parent, LayerSpace space, bool postProcess,
    double start, double duration, bool visible,
    const std::vector<EffectStep>& effects, const PropertyMap& properties,
    bool& structChanged) {
  bool anyChanged = false;
  const std::string normKind =
      explicitId == 0 ? "stage" : (kind.empty() ? "shape" : kind);
  const GroupApply nextGroupApply =
      explicitId > 0 ? extract_group_apply(properties) : GroupApply::Composite;
  std::vector<int> nextGroupLinks =
      explicitId > 0 ? extract_group_links(properties, explicitId)
                     : std::vector<int>{};
  structChanged = explicitId > 0 &&
                  (prev.parent != parent || prev.visible != visible ||
                   prev.kind != normKind || prev.groupApply != nextGroupApply ||
                   prev.groupLinks != nextGroupLinks);
  const double normStart = std::max(0.0, std::isfinite(start) ? start : 0.0);
  const double normDuration =
      (std::isfinite(duration) && duration > 0.0)
          ? std::max(kMinLayerDuration, duration)
          : kDefaultLayerDuration;
  const bool metaChanged =
      prev.parent != parent || prev.kind != normKind || prev.name != name ||
      prev.space != space || prev.postProcess != postProcess ||
      prev.start != normStart || prev.duration != normDuration ||
      prev.visible != visible || prev.groupApply != nextGroupApply ||
      prev.groupLinks != nextGroupLinks;
  dst.id = explicitId;
  dst.parent = parent;
  dst.kind = normKind;
  dst.name = name;
  dst.space = space;
  dst.postProcess = postProcess;
  dst.start = normStart;
  dst.duration = normDuration;
  dst.visible = visible;
  dst.groupApply = nextGroupApply;
  dst.groupLinks = std::move(nextGroupLinks);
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

  const auto is_field_ref = [](const Property& p) {
    return p.hasWord && p.word.rfind("field:", 0) == 0;
  };
  bool propsChanged = (properties.size() != prev.properties.size());
  for (const auto& [k, oldProp] : prev.properties) {
    if (properties.find(k) == properties.end()) {
      propsChanged = true;
      if (explicitId > 0 && (is_dag_edge_prop(k) || is_field_ref(oldProp)))
        structChanged = true;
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
      if (explicitId > 0 &&
          (is_dag_edge_prop(k) || is_field_ref(prop) ||
           (oldIt != prev.properties.end() && is_field_ref(oldIt->second))))
        structChanged = true;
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
  auto it = layers_.find(explicitId);
  if (it == layers_.end()) {
    Layer l;
    l.id = explicitId;
    l.parent = parent;
    l.kind = explicitId == 0 ? "stage" : (kind.empty() ? "shape" : kind);
    l.name = name;
    l.space = space;
    l.postProcess = postProcess;
    l.start = std::max(0.0, std::isfinite(start) ? start : 0.0);
    l.duration = (std::isfinite(duration) && duration > 0.0)
                     ? std::max(kMinLayerDuration, duration)
                     : kDefaultLayerDuration;
    l.visible = visible;
    l.groupApply =
        explicitId > 0 ? extract_group_apply(properties) : GroupApply::Composite;
    l.groupLinks = explicitId > 0 ? extract_group_links(properties, explicitId)
                                  : std::vector<int>{};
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
                      base.kind != ov.kind ||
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

bool CoreDocument::sync_easings(
    const std::unordered_map<std::string, std::string>& easings) {
  if (easings_ == easings) return false;
  easings_ = easings;
  touch_document();
  return true;
}

bool CoreDocument::mutate_layer_property(
    int layerId, const std::string& key,
    const std::function<bool(PropertyMap&, const std::string&)>& mutate,
    const std::function<void(Layer&, uint64_t&, bool&)>& onMeta) {
  if (layerId < 0 || key.empty() || !mutate) return false;
  auto it = layers_.find(layerId);
  if (it == layers_.end()) {
    PropertyMap tmp;
    if (!mutate(tmp, key) || tmp.empty()) return false;
    Layer l;
    l.id = layerId;
    l.kind = layerId == 0 ? "stage" : "shape";
    l.version = ++versionClock_;
    l.properties = std::move(tmp);
    for (auto& [k, p] : l.properties) p.version = ++versionClock_;
    bool structChanged = (layerId > 0);
    if (onMeta) onMeta(l, versionClock_, structChanged);
    layers_.emplace(layerId, std::move(l));
    if (structChanged)
      touch_structure();
    else
      touch_document();
    return true;
  }

  Layer& l = it->second;
  const auto beforeIt = l.properties.find(key);
  const bool hadProp = (beforeIt != l.properties.end());
  Property prevProp;
  if (hadProp) prevProp = beforeIt->second;

  if (!mutate(l.properties, key)) return false;

  if (l.properties.empty()) {
    erase_layer_entry(layerId);
    return true;
  }

  const auto afterIt = l.properties.find(key);
  const bool hasProp = (afterIt != l.properties.end());
  const bool propChanged =
      (hadProp != hasProp) ||
      (hasProp && !properties_equal(afterIt->second, prevProp));
  if (!propChanged) {
    if (hasProp) afterIt->second.version = prevProp.version;
    return true;
  }

  if (hasProp) afterIt->second.version = ++versionClock_;
  l.version = ++versionClock_;
  bool structChanged = (layerId > 0 && is_dag_edge_prop(key));
  if (onMeta) onMeta(l, versionClock_, structChanged);
  if (structChanged)
    touch_structure();
  else
    touch_document();
  return true;
}

std::vector<std::string> CoreDocument::mutate_layer_properties(
    int layerId,
    const std::function<std::vector<std::string>(PropertyMap&)>& mutate) {
  if (layerId < 0 || !mutate) return {};
  auto it = layers_.find(layerId);
  if (it == layers_.end()) return {};
  Layer& l = it->second;
  std::vector<std::string> touched = mutate(l.properties);
  if (touched.empty()) return {};
  bool structChanged = false;
  for (const std::string& k : touched) {
    if (auto pit = l.properties.find(k); pit != l.properties.end())
      pit->second.version = ++versionClock_;
    if (layerId > 0 && is_dag_edge_prop(k)) structChanged = true;
  }
  l.version = ++versionClock_;
  if (structChanged)
    touch_structure();
  else
    touch_document();
  return touched;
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

bool CoreDocument::property_is_animated(int layerId,
                                        const std::string& name) const {
  const Layer* l = layer(layerId);
  if (!l) return false;
  const auto it = l->properties.find(name);
  if (it == l->properties.end()) return false;
  return it->second.keyframes.size() > 1;
}

bool HierarchyIndex::is_each(int group) const {
  if (!hasAnyEach || group <= 0) return false;
  return std::find(eachGroups.begin(), eachGroups.end(), group) !=
         eachGroups.end();
}

const std::vector<int>& HierarchyIndex::linked_of(int group) const {
  static const std::vector<int> kEmpty;
  const auto it = linkedIds.find(group);
  return it == linkedIds.end() ? kEmpty : it->second;
}

const std::vector<EachGroupMember>& HierarchyIndex::each_of(int layer) const {
  static const std::vector<EachGroupMember> kEmpty;
  if (!hasAnyEach || layer <= 0) return kEmpty;
  const auto it = eachByLayer.find(layer);
  return it == eachByLayer.end() ? kEmpty : it->second;
}

std::vector<int> HierarchyIndex::descendants_of(int root) const {
  std::vector<int> out;
  if (root <= 0) return out;
  std::unordered_set<int> visited;
  visited.insert(root);
  std::vector<int> stack;
  stack.push_back(root);
  while (!stack.empty()) {
    const int cur = stack.back();
    stack.pop_back();
    const auto cit = directChildren.find(cur);
    if (cit == directChildren.end()) continue;
    for (int child : cit->second) {
      if (visited.insert(child).second) {
        out.push_back(child);
        stack.push_back(child);
      }
    }
  }
  return out;
}

bool CoreDocument::is_group_layer(const Layer* l) {
  if (!l || l->kind != "shape") return false;
  const auto sit = l->properties.find("shape");
  return sit != l->properties.end() && sit->second.hasWord &&
         sit->second.word == "null";
}

bool CoreDocument::is_group(int layerId) const {
  return is_group_layer(layer(layerId));
}

const HierarchyIndex& CoreDocument::hierarchy() const {
  if (hierarchyCache_.version == structureVersion_) return hierarchyCache_;

  HierarchyIndex& idx = hierarchyCache_;
  idx.version = structureVersion_;
  idx.hasAnyEach = false;
  idx.directChildren.clear();
  idx.linkedIds.clear();
  idx.eachGroups.clear();
  idx.eachByLayer.clear();

  if (order_.empty()) return idx;

  std::unordered_set<int> existing(order_.begin(), order_.end());
  std::unordered_map<int, int> parentByLayer;
  parentByLayer.reserve(order_.size());

  for (const int id : order_) {
    const Layer* l = layer(id);
    if (!l) continue;
    if (l->parent > 0 && l->parent != id) {
      parentByLayer[id] = l->parent;
      idx.directChildren[l->parent].push_back(id);
    }
    if (is_group_layer(l)) {
      if (!l->groupLinks.empty()) {
        std::vector<int> liveLinks;
        liveLinks.reserve(l->groupLinks.size());
        for (const int target : l->groupLinks) {
          if (target > 0 && target != id && existing.count(target))
            liveLinks.push_back(target);
        }
        if (!liveLinks.empty())
          idx.linkedIds.emplace(id, std::move(liveLinks));
      }
      if (l->groupApply == GroupApply::Each) idx.eachGroups.push_back(id);
    }
  }

  if (idx.eachGroups.empty()) return idx;
  idx.hasAnyEach = true;

  std::unordered_map<int, std::vector<int>> groupMembers;
  groupMembers.reserve(idx.eachGroups.size());
  std::unordered_map<int, std::vector<int>> linkedGroupsByTarget;
  std::unordered_set<int> eachSet(idx.eachGroups.begin(), idx.eachGroups.end());

  for (const int g : idx.eachGroups) {
    std::vector<int> members;
    if (const auto lit = idx.linkedIds.find(g); lit != idx.linkedIds.end()) {
      members = lit->second;
      for (const int target : lit->second)
        linkedGroupsByTarget[target].push_back(g);
    }
    if (const auto cit = idx.directChildren.find(g);
        cit != idx.directChildren.end()) {
      for (const int child : cit->second) {
        if (child != g &&
            std::find(members.begin(), members.end(), child) == members.end())
          members.push_back(child);
      }
    }
    groupMembers.emplace(g, std::move(members));
  }

  std::vector<int> chain;
  chain.reserve(8);
  for (const int lid : order_) {
    if (eachSet.count(lid)) continue;
    chain.clear();
    chain.push_back(lid);
    for (int cur = lid, n = 0; n < 64; ++n) {
      const auto pit = parentByLayer.find(cur);
      if (pit == parentByLayer.end() || pit->second <= 0) break;
      const int up = pit->second;
      if (std::find(chain.begin(), chain.end(), up) != chain.end()) break;
      chain.push_back(up);
      cur = up;
    }

    std::vector<EachGroupMember> out;
    const auto addGroup = [&](int g) {
      for (const auto& e : out)
        if (e.group == g) return;
      const auto& members = groupMembers[g];
      int memberIdx = 0;
      for (size_t i = 0; i < members.size(); ++i) {
        if (std::find(chain.begin(), chain.end(), members[i]) != chain.end()) {
          memberIdx = (int)i;
          break;
        }
      }
      out.push_back(
          EachGroupMember{g, memberIdx, std::max(1, (int)members.size())});
    };

    for (size_t i = 1; i < chain.size(); ++i) {
      if (eachSet.count(chain[i])) addGroup(chain[i]);
    }
    if (!linkedGroupsByTarget.empty()) {
      bool anyLinked = false;
      for (const int c : chain) {
        if (linkedGroupsByTarget.count(c)) {
          anyLinked = true;
          break;
        }
      }
      if (anyLinked) {
        for (const int g : idx.eachGroups) {
          if (g == lid) continue;
          const auto lit = idx.linkedIds.find(g);
          if (lit == idx.linkedIds.end()) continue;
          for (const int id : lit->second) {
            if (std::find(chain.begin(), chain.end(), id) != chain.end()) {
              addGroup(g);
              break;
            }
          }
        }
      }
    }
    if (!out.empty()) idx.eachByLayer.emplace(lid, std::move(out));
  }
  return idx;
}

}  // namespace motolii::core
