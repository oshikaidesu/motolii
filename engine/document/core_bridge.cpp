// Direct SQLite <-> CoreDocument single-source sync + DagGraph evaluation.
#include "document/core_bridge.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "document/cards.h"
#include "document/document.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/value_at.h"
#include "document/undo.h"
#include "motion/easing_curves.h"

namespace motolii {

namespace {

struct StmtGuard {
  sqlite3_stmt* st = nullptr;
  ~StmtGuard() { sqlite3_finalize(st); }
  bool prepare(sqlite3* db, const char* sql) {
    return sqlite3_prepare_v2(db, sql, -1, &st, nullptr) == SQLITE_OK;
  }
  bool step_done() const { return sqlite3_step(st) == SQLITE_DONE; }
  bool step_row() const { return sqlite3_step(st) == SQLITE_ROW; }
};

bool key_time_less(const core::Keyframe& a, const core::Keyframe& b) {
  return a.time < b.time;
}

core::Keyframe* find_key_at(core::Property& p, double at) {
  for (core::Keyframe& kf : p.keyframes)
    if (kf.time == at) return &kf;
  return nullptr;
}

bool any_explicit_easing(const core::Property& p) {
  return std::any_of(p.keyframes.begin(), p.keyframes.end(),
                     [](const core::Keyframe& k) { return !k.easing.empty(); });
}

bool is_loop_prop(std::string_view k) {
  return k.size() > 5 && k.compare(k.size() - 5, 5, "_loop") == 0;
}

core::LayerSpace parse_space(const std::string& w, const std::string& kind) {
  if (w == "2d") return core::LayerSpace::Screen2D;
  if (w == "3d") return core::LayerSpace::World3D;
  if (w == "2.5d") return core::LayerSpace::World25D;
  return kind == "solid" ? core::LayerSpace::World3D
                         : core::LayerSpace::World25D;
}

bool is_held_active(const DocHeld& h) {
  return h.active() || !h.tried.empty() || !h.said.empty() || !h.peers.empty();
}

void clear_idle_overlay(Doc& d, int layer) {
  if (layer > 0 && !is_held_active(d.held) && d.core.has_live_overlay(layer))
    d.core.clear_live_overlay(layer);
}

void set_static_number(core::Property& p, double value) {
  p = core::Property{};
  p.hasNumeric = true;
  p.number = value;
}

void clear_numeric(core::Property& p) {
  p.hasNumeric = false;
  p.number = 0.0;
  p.hasExplicitEasing = false;
  p.loop.clear();
  p.keyframes.clear();
}

void push_unique(std::vector<int>& out, int lid) {
  if (lid > 0 && std::find(out.begin(), out.end(), lid) == out.end())
    out.push_back(lid);
}

void sync_dag_revisions(Doc& d, int changes) {
  d.dag_state.sqlite_changes = changes;
  d.dag_state.derived_cache_revision = d.core.revision();
}

void parse_transition_easing(const std::string& raw, core::Transition& out_tr,
                             std::string& out_curve) {
  const size_t s = std::min(raw.find_first_not_of(" \t"), raw.size());
  const size_t e = std::min(raw.find_first_of(" \t", s), raw.size());
  std::string low = raw.substr(s, e - s);
  for (char& ch : low)
    if (ch >= 'A' && ch <= 'Z') ch = (char)(ch - 'A' + 'a');
  out_tr = core::parse_transition(low);
  if (out_tr != core::Transition::Auto) {
    const size_t next = std::min(raw.find_first_not_of(" \t", e), raw.size());
    out_curve = raw.substr(next);
  } else {
    out_curve = raw;
  }
}

core::Keyframe make_core_keyframe(double at, double val,
                                  const std::string& easing) {
  core::Transition tr = core::Transition::Auto;
  std::string curve;
  parse_transition_easing(easing, tr, curve);
  Interp kind;
  const bool builtin =
      interp_said(curve.empty() ? "Linear" : curve, &kind) == 0;
  core::Keyframe kf;
  kf.time = at;
  kf.value = val;
  kf.easing = easing;
  kf.transition = tr;
  kf.interpKind = static_cast<uint8_t>(kind.kind);
  for (int i = 0; i < 8; ++i) kf.interpParams[(size_t)i] = kind.p[i];
  if (!builtin) kf.ownEasing = curve;
  return kf;
}

core::Keyframe make_core_word_keyframe(double at, const std::string& word,
                                       const std::string& easing) {
  core::Keyframe kf = make_core_keyframe(at, 0.0, easing);
  kf.isWord = true;
  kf.word = word;
  return kf;
}

core::Keyframe make_static_keyframe(const core::Property& p,
                                    const std::string& easing = "") {
  return (p.hasWord && !p.hasNumeric)
             ? make_core_word_keyframe(0.0, p.word, easing)
             : make_core_keyframe(0.0, p.number, easing);
}

void ingest_row_into_props(sqlite3_stmt* st, core::PropertyMap& props) {
  const char* nc = (const char*)sqlite3_column_text(st, 1);
  if (!nc) return;
  const int vtype = sqlite3_column_type(st, 3);
  if (vtype != SQLITE_TEXT && vtype != SQLITE_INTEGER && vtype != SQLITE_FLOAT)
    return;
  const double at = sqlite3_column_double(st, 2);
  const int etype = sqlite3_column_type(st, 4);
  const char* ec =
      etype == SQLITE_NULL ? nullptr : (const char*)sqlite3_column_text(st, 4);
  const std::string easing = ec ? ec : "";
  core::Property& prop = props[nc];
  if (vtype == SQLITE_TEXT) {
    const char* vc = (const char*)sqlite3_column_text(st, 3);
    prop.hasWord = prop.isWord = true;
    prop.word = vc ? vc : "";
    prop.keyframes.push_back(make_core_word_keyframe(at, prop.word, easing));
  } else {
    prop.hasNumeric = true;
    prop.keyframes.push_back(
        make_core_keyframe(at, sqlite3_column_double(st, 3), easing));
  }
  if (etype != SQLITE_NULL) prop.hasExplicitEasing = true;
}

void finalize_single_prop(const core::PropertyMap& props,
                          const std::string& name, core::Property& prop) {
  prop.loop.clear();
  if (prop.keyframes.size() == 1 && prop.keyframes[0].time == 0.0 &&
      !prop.hasExplicitEasing) {
    if (prop.keyframes[0].isWord)
      prop.word = prop.keyframes[0].word;
    else
      prop.number = prop.keyframes[0].value;
    prop.keyframes.clear();
  } else if (!prop.keyframes.empty()) {
    std::sort(prop.keyframes.begin(), prop.keyframes.end(), key_time_less);
    bool gotNum = false, gotWord = false;
    for (const core::Keyframe& kf : prop.keyframes) {
      if (!kf.isWord && !gotNum) prop.number = kf.value, gotNum = true;
      if (kf.isWord && !gotWord) prop.word = kf.word, gotWord = true;
      if (gotNum && gotWord) break;
    }
    if (prop.keyframes.size() > 1) {
      if (const auto lit = props.find(name + "_loop");
          lit != props.end() && lit->second.hasWord)
        prop.loop = lit->second.word;
    }
  }
  prop.isWord = prop.hasWord;
}

void finalize_layer_props(core::PropertyMap& props) {
  for (auto& [name, prop] : props) finalize_single_prop(props, name, prop);
}

double layer_order_value(int lid, const core::PropertyMap& props) {
  const double ord = (double)lid;
  const auto oit = props.find("order");
  if (oit == props.end() || !oit->second.hasNumeric) return ord;
  const core::Property& p = oit->second;
  if (p.keyframes.empty()) return std::isfinite(p.number) ? p.number : ord;
  for (const core::Keyframe& kf : p.keyframes)
    if (kf.time == 0.0) return std::isfinite(kf.value) ? kf.value : ord;
  return ord;
}

std::vector<int> extract_sorted_ids(std::vector<std::pair<double, int>>& items) {
  std::sort(items.begin(), items.end());
  std::vector<int> out;
  out.reserve(items.size());
  for (const auto& [_, id] : items) out.push_back(id);
  return out;
}

std::vector<int> compute_layer_order(const core::CoreDocument& core) {
  std::vector<std::pair<double, int>> items;
  items.reserve(core.layers().size());
  for (const auto& [lid, l] : core.layers()) {
    if (lid <= 0) continue;
    const auto kit = l.properties.find("kind");
    if (kit == l.properties.end() || !kit->second.hasWord) continue;
    items.push_back({layer_order_value(lid, l.properties), lid});
  }
  return extract_sorted_ids(items);
}

std::vector<int> collect_held_layers(const DocHeld& h) {
  std::vector<int> out;
  push_unique(out, h.layer);
  for (const auto& p : h.peers) push_unique(out, p.layer);
  for (const auto& [lid, _] : h.bar_from_start) push_unique(out, lid);
  for (const auto& [lid, _] : h.bar_spans) push_unique(out, lid);
  for (const auto& [lid, moves] : h.key_moves)
    if (!moves.empty()) push_unique(out, lid);
  return out;
}

std::string prop_word_or(const core::PropertyMap& props, std::string_view k,
                         const std::string& def = "") {
  const auto it = props.find(k);
  return (it != props.end() && it->second.hasWord) ? it->second.word : def;
}

double prop_num_or(const core::PropertyMap& props, std::string_view k,
                   double def = 0.0) {
  const auto it = props.find(k);
  if (it == props.end() || !it->second.hasNumeric) return def;
  return it->second.keyframes.empty() ? it->second.number
                                      : it->second.keyframes.front().value;
}

struct LayerMeta {
  std::string kind = "stage";
  std::string name;
  int parent = 0;
  core::LayerSpace space = core::LayerSpace::World25D;
  bool postProcess = true;
  double start = 0.0;
  double duration = core::kDefaultLayerDuration;
  bool visible = true;
  std::string norm_kind() const { return kind.empty() ? "shape" : kind; }
};

LayerMeta read_layer_meta(const core::PropertyMap& props) {
  LayerMeta m;
  m.kind = prop_word_or(props, "kind", "shape");
  m.name = prop_word_or(props, "name", "");
  m.parent = (int)std::lround(prop_num_or(props, "parent", 0.0));
  m.space = parse_space(prop_word_or(props, "space"), m.kind);
  const double defPost = m.space == core::LayerSpace::Screen2D ? 0.0 : 1.0;
  m.postProcess = prop_num_or(props, "post_process", defPost) > 0.5;
  m.start = std::max(0.0, prop_num_or(props, "start", 0.0));
  const double rawDur =
      prop_num_or(props, "duration", core::kDefaultLayerDuration);
  m.duration = rawDur > 0.0 ? std::max(core::kMinLayerDuration, rawDur)
                            : core::kDefaultLayerDuration;
  m.visible = prop_num_or(props, "visible", 1.0) > 0.5;
  return m;
}

std::vector<core::EffectStep> parse_effects_from_props(
    const core::PropertyMap& props) {
  std::set<std::string> offSet;
  const std::string offWord = prop_word_or(props, "fx_off");
  for (size_t pos = 0; pos < offWord.size();) {
    const size_t sep = std::min(offWord.find(';', pos), offWord.size());
    if (sep > pos) offSet.insert(offWord.substr(pos, sep - pos));
    pos = sep + 1;
  }
  std::vector<core::EffectStep> effects;
  const std::string fxWord = prop_word_or(props, "fx");
  for (size_t fxPos = 0, fxIdx = 0; fxPos < fxWord.size();) {
    const size_t sep = std::min(fxWord.find_first_of(";\n", fxPos), fxWord.size());
    std::string entry = fxWord.substr(fxPos, sep - fxPos);
    fxPos = sep + 1;
    const size_t first = entry.find_first_not_of(" \t");
    if (first == std::string::npos) continue;
    entry = entry.substr(first, entry.find_last_not_of(" \t") - first + 1);
    std::string eid = fx_entry_id(entry);
    if (eid.empty()) eid = "step_" + std::to_string(fxIdx);
    const std::string path = fx_entry_path(entry);
    const bool enabled = !offSet.count(entry) && !offSet.count(path) &&
                         !offSet.count(doc_fx_title(entry));
    effects.push_back({std::move(eid), path, enabled, 1});
    ++fxIdx;
  }
  return effects;
}

bool is_meta_prop(std::string_view k) {
  return k == "kind" || k == "name" || k == "parent" || k == "space" ||
         k == "post_process" || k == "start" || k == "duration" ||
         k == "visible" || k == "fx" || k == "fx_off" ||
         k == "group_apply" || k == "group_links";
}

void sync_layer_meta_for_prop(core::Layer& l, const std::string& key,
                              uint64_t& clock, bool& structChanged) {
  if (is_loop_prop(key)) {
    const std::string baseKey = key.substr(0, key.size() - 5);
    if (auto bit = l.properties.find(baseKey);
        bit != l.properties.end() && bit->second.keyframes.size() > 1) {
      const std::string nextLoop = prop_word_or(l.properties, key);
      if (bit->second.loop != nextLoop) {
        bit->second.loop = nextLoop;
        bit->second.version = ++clock;
      }
    }
    return;
  }
  if (l.id <= 0 || !is_meta_prop(key)) return;
  const LayerMeta m = read_layer_meta(l.properties);
  const std::string normKind = m.norm_kind();
  const core::GroupApply groupApply =
      prop_word_or(l.properties, "group_apply") == "each"
          ? core::GroupApply::Each
          : core::GroupApply::Composite;
  std::vector<int> groupLinks = core::parse_group_links(
      prop_word_or(l.properties, "group_links"), l.id);
  if (l.parent != m.parent || l.visible != m.visible || l.kind != normKind ||
      l.groupApply != groupApply || l.groupLinks != groupLinks)
    structChanged = true;
  l.kind = normKind;
  l.name = m.name;
  l.parent = m.parent;
  l.space = m.space;
  l.postProcess = m.postProcess;
  l.start = m.start;
  l.duration = m.duration;
  l.visible = m.visible;
  l.groupApply = groupApply;
  l.groupLinks = std::move(groupLinks);
  if (key == "fx" || key == "fx_off") {
    std::vector<core::EffectStep> nextEffects =
        parse_effects_from_props(l.properties);
    bool fxChanged = (nextEffects.size() != l.effects.size());
    for (size_t i = 0; i < nextEffects.size(); ++i) {
      const auto it = std::find_if(
          l.effects.begin(), l.effects.end(),
          [&](const core::EffectStep& o) { return o.id == nextEffects[i].id; });
      if (it != l.effects.end() && it->file == nextEffects[i].file &&
          it->enabled == nextEffects[i].enabled) {
        nextEffects[i].version = it->version;
        if (i >= l.effects.size() || l.effects[i].id != nextEffects[i].id)
          fxChanged = true;
      } else {
        nextEffects[i].version = ++clock;
        fxChanged = true;
      }
    }
    if (fxChanged) l.effects = std::move(nextEffects), structChanged = true;
  }
}

void sync_layer_from_props(Doc& d, int lid, const core::PropertyMap& props,
                           bool countSync, bool asOverlay = false) {
  const LayerMeta m = lid == 0 ? LayerMeta{} : read_layer_meta(props);
  const std::vector<core::EffectStep> effects =
      lid == 0 ? std::vector<core::EffectStep>{}
               : parse_effects_from_props(props);
  if (asOverlay)
    d.core.set_live_overlay(lid, m.kind, m.name, m.parent, m.space,
                            m.postProcess, m.start, m.duration, m.visible,
                            effects, props);
  else
    d.core.sync_layer(lid, m.kind, m.name, m.parent, m.space, m.postProcess,
                      m.start, m.duration, m.visible, effects, props);
  if (lid != 0 && countSync) ++d.dag_state.core_layer_sync_count;
}

void commit_layer_props(Doc& d, int layer, core::PropertyMap& props,
                        bool update_order, bool count_sync = false) {
  finalize_layer_props(props);
  if (props.empty()) {
    d.core.erase_layer_entry(layer);
    return;
  }
  sync_layer_from_props(d, layer, props, layer != 0 && count_sync);
  if (layer == 0) return;
  clear_idle_overlay(d, layer);
  if (update_order) d.core.set_layer_order(compute_layer_order(d.core));
}

void apply_hold_overlay_to_props(const DocHeld& held, int lid, double fps,
                                 core::PropertyMap& props) {
  const auto overlayHeld = [&](const std::map<std::string, double>& tried,
                               const std::map<std::string, std::string>& said) {
    for (const auto& [k, v] : tried) set_static_number(props[k], v);
    for (const auto& [k, w] : said) {
      core::Property& prop = props[k];
      prop.isWord = prop.hasWord = true;
      prop.word = w;
      prop.keyframes.clear();
      prop.hasExplicitEasing = false;
    }
  };
  if (held.layer == lid) overlayHeld(held.tried, held.said);
  for (const auto& p : held.peers)
    if (p.layer == lid) overlayHeld(p.tried, p.said);
  if (const auto bit = held.bar_from_start.find(lid);
      bit != held.bar_from_start.end())
    set_static_number(props["start"], std::max(0.0, bit->second + held.bar_shift));
  if (const auto sit = held.bar_spans.find(lid); sit != held.bar_spans.end()) {
    set_static_number(props["start"], sit->second.start);
    set_static_number(props["duration"], sit->second.duration);
    if (sit->second.hasBegin) set_static_number(props["begin"], sit->second.begin);
    if (sit->second.updateElementLength)
      set_static_number(props["element_length"], sit->second.duration);
  }
  if (const auto kit = held.key_moves.find(lid);
      kit != held.key_moves.end() && !kit->second.empty()) {
    const double tol = 0.49 / std::max(1.0, fps);
    std::vector<double> next_at;
    for (auto& [pname, prop] : props) {
      const size_t n = prop.key_count();
      if (n == 0) continue;
      next_at.resize(n);
      bool any = false;
      for (size_t i = 0; i < n; ++i) {
        const double curT = prop.key_time(i);
        next_at[i] = curT;
        double best_d = tol;
        const DocHeld::KeyMove* best = nullptr;
        for (const auto& mv : kit->second) {
          if (!mv.property.empty() && mv.property != pname) continue;
          if (const double dist = std::fabs(curT - mv.from); dist <= best_d)
            best_d = dist, best = &mv;
        }
        if (best) next_at[i] = best->to, any = true;
      }
      if (!any) continue;
      if (prop.keyframes.empty())
        prop.keyframes.push_back(make_static_keyframe(prop));
      for (size_t i = 0; i < prop.keyframes.size(); ++i)
        prop.keyframes[i].time = next_at[i];
      std::stable_sort(prop.keyframes.begin(), prop.keyframes.end(),
                       key_time_less);
      if (prop.keyframes.front().isWord)
        prop.word = prop.keyframes.front().word;
      else
        prop.number = prop.keyframes.front().value;
    }
  }
}

// SQLite coalesces DELETE + INSERT on the same PK (layer, name, at) inside an
// active sqlite3session into a single UPDATE (or omits unchanged rows).
bool insert_property_rows(sqlite3* db, int layer, const std::string& name,
                          const core::Property& prop) {
  StmtGuard ins;
  if (!ins.prepare(
          db,
          "INSERT OR REPLACE INTO keyframe(layer, name, at, value, easing) "
          "VALUES(?, ?, ?, ?, ?)"))
    return false;

  auto writeRow = [&](double at, const std::string& easing, bool isWord,
                      double num, const std::string& word) {
    sqlite3_reset(ins.st);
    sqlite3_bind_int(ins.st, 1, layer);
    sqlite3_bind_text(ins.st, 2, name.c_str(), -1, SQLITE_STATIC);
    sqlite3_bind_double(ins.st, 3, at);
    if (isWord)
      sqlite3_bind_text(ins.st, 4, word.c_str(), -1, SQLITE_TRANSIENT);
    else
      sqlite3_bind_double(ins.st, 4, num);
    if (easing.empty())
      sqlite3_bind_null(ins.st, 5);
    else
      sqlite3_bind_text(ins.st, 5, easing.c_str(), -1, SQLITE_TRANSIENT);
    return ins.step_done();
  };

  if (!prop.keyframes.empty()) {
    bool wroteWord = false;
    for (const core::Keyframe& kf : prop.keyframes) {
      if (!writeRow(kf.time, kf.easing, kf.isWord, kf.value, kf.word))
        return false;
      if (kf.isWord) wroteWord = true;
    }
    if (prop.hasWord && !wroteWord &&
        !writeRow(0.0, "", true, 0.0, prop.word))
      return false;
  } else {
    if (prop.hasNumeric && !writeRow(0.0, "", false, prop.number, ""))
      return false;
    if (prop.hasWord && !writeRow(0.0, "", true, 0.0, prop.word)) return false;
  }
  return true;
}

bool delete_keyframe_rows(sqlite3* db, int layer, const std::string* name) {
  StmtGuard del;
  const char* sql = name ? "DELETE FROM keyframe WHERE layer = ? AND name = ?"
                         : "DELETE FROM keyframe WHERE layer = ?";
  if (!del.prepare(db, sql)) return false;
  sqlite3_bind_int(del.st, 1, layer);
  if (name) sqlite3_bind_text(del.st, 2, name->c_str(), -1, SQLITE_STATIC);
  return del.step_done();
}

bool flush_property_to_sqlite(sqlite3* db, int layer, const std::string& name,
                              const core::Property* prop) {
  return delete_keyframe_rows(db, layer, &name) &&
         (!prop || insert_property_rows(db, layer, name, *prop));
}

bool flush_layer_to_sqlite(sqlite3* db, int layer, const core::Layer* l) {
  if (!delete_keyframe_rows(db, layer, nullptr)) return false;
  if (!l) return true;
  for (const auto& [pname, prop] : l->properties)
    if (!insert_property_rows(db, layer, pname, prop)) return false;
  return true;
}

bool flush_easing_to_sqlite(sqlite3* db, const std::string& name,
                            const std::string* expr) {
  StmtGuard st;
  const char* sql =
      expr ? "INSERT INTO easing(name, expression) VALUES(?, ?) "
             "ON CONFLICT(name) DO UPDATE SET expression = excluded.expression"
           : "DELETE FROM easing WHERE name = ?";
  if (!st.prepare(db, sql)) return false;
  sqlite3_bind_text(st.st, 1, name.c_str(), -1, SQLITE_STATIC);
  if (expr) sqlite3_bind_text(st.st, 2, expr->c_str(), -1, SQLITE_STATIC);
  return st.step_done();
}

int insert_layer_row(sqlite3* db) {
  if (sqlite3_exec(db, "INSERT INTO layer DEFAULT VALUES", nullptr, nullptr,
                   nullptr) != SQLITE_OK)
    return 0;
  return (int)sqlite3_last_insert_rowid(db);
}

const core::Property* find_layer_prop(const core::CoreDocument& core, int layer,
                                      const std::string& key) {
  const core::Layer* l = core.committed_layer(layer);
  if (!l) return nullptr;
  const auto it = l->properties.find(key);
  return it == l->properties.end() ? nullptr : &it->second;
}

void recompute_prop_flags(core::Property& p) {
  if (p.keyframes.empty()) return;
  p.hasNumeric = std::any_of(p.keyframes.begin(), p.keyframes.end(),
                             [](const core::Keyframe& k) { return !k.isWord; });
  p.hasWord = std::any_of(p.keyframes.begin(), p.keyframes.end(),
                          [](const core::Keyframe& k) { return k.isWord; });
  p.isWord = p.hasWord;
  if (!p.hasWord) p.word.clear();
  p.hasExplicitEasing = any_explicit_easing(p);
}

void apply_key_upsert_impl(core::Property& p, double at, bool isWord,
                           double value, const std::string& w,
                           const char* explicit_easing, bool replace_stayed) {
  if (explicit_easing && !*explicit_easing) explicit_easing = nullptr;
  if (replace_stayed) p = core::Property{};
  if (p.keyframes.empty() && (isWord ? p.hasWord : p.hasNumeric))
    p.keyframes.push_back(isWord ? make_core_word_keyframe(0.0, p.word, "")
                                 : make_core_keyframe(0.0, p.number, ""));
  const bool newHasEasing = (explicit_easing != nullptr || at == 0.0);
  const std::string newEasing =
      explicit_easing ? std::string(explicit_easing)
                      : (at == 0.0 ? std::string("Linear") : std::string());
  auto makeKf = [&](const std::string& e) {
    return isWord ? make_core_word_keyframe(at, w, e)
                  : make_core_keyframe(at, value, e);
  };
  if (core::Keyframe* kf = find_key_at(p, at)) {
    if (explicit_easing != nullptr || (kf->easing.empty() && newHasEasing)) {
      *kf = makeKf(newEasing);
    } else if (isWord) {
      kf->isWord = true;
      kf->word = w;
    } else {
      kf->isWord = false;
      kf->word.clear();
      kf->value = value;
    }
  } else {
    p.keyframes.push_back(makeKf(newEasing));
  }
  recompute_prop_flags(p);
  if (isWord && (p.word.empty() || at == 0.0)) p.word = w;
}

template <typename Fn>
bool doc_mutate_core(Doc& d, Fn&& mutate_and_flush) {
  if (!d.file) return false;
  const bool was_outermost = (d.act.depth == 0);

  doc_act(d);
  bool ok = d.act.ok;
  if (ok && d.video_export.writing) {
    ok = false;
    d.error =
        "the document is being written as a film: it is not "
        "changed until that is done";
  }
  if (ok) {
    doc_core_refresh(d);
    ok = mutate_and_flush();
    if (!ok && d.error.empty()) d.error = sqlite3_errmsg(d.file);
  }
  if (ok) {
    d.act.unmatched = true;
    doc_clear_derived_caches(d, /*include_place_layout=*/true);
    sync_dag_revisions(d, sqlite3_total_changes(d.file));
  } else {
    d.act.ok = false;
  }

  const bool committed = doc_acted(d) && ok;
  if (committed && was_outermost) {
    // Advance past undo_step/history_step inserts to avoid a redundant SQL scan.
    sync_dag_revisions(d, sqlite3_total_changes(d.file));
  } else if (!committed) {
    doc_core_invalidate(d);
  }
  return committed;
}

// Mutates one property in place inside an active doc_mutate_core transaction.
template <typename MutateFn>
bool mutate_prop_unlocked(Doc& d, int layer, const std::string& key,
                          MutateFn&& mutate) {
  const bool orderAffected = layer > 0 && (key == "order" || key == "kind");
  const bool needsMeta = layer > 0 && (is_meta_prop(key) || is_loop_prop(key));
  const bool mutated = d.core.mutate_layer_property(
      layer, key,
      [&](core::PropertyMap& props, const std::string& k) {
        if (!mutate(props, k)) return false;
        if (auto it = props.find(k); it != props.end())
          finalize_single_prop(props, k, it->second);
        return true;
      },
      needsMeta ? std::function<void(core::Layer&, uint64_t&, bool&)>(
                      [&](core::Layer& l, uint64_t& clock, bool& structChanged) {
                        sync_layer_meta_for_prop(l, key, clock, structChanged);
                      })
                : nullptr);
  if (!mutated) return true;
  clear_idle_overlay(d, layer);
  if (orderAffected) d.core.set_layer_order(compute_layer_order(d.core));
  return flush_property_to_sqlite(d.file, layer, key,
                                  find_layer_prop(d.core, layer, key));
}

template <typename MutateFn>
bool doc_mutate_prop(Doc& d, int layer, const char* name, MutateFn&& mutate) {
  if (!name || !*name) return false;
  const std::string key(name);
  return doc_mutate_core(
      d, [&] { return mutate_prop_unlocked(d, layer, key, mutate); });
}

}  // namespace

const core::Layer* doc_core_committed_layer(const Doc& d, int layer) {
  return d.core.committed_layer(layer);
}

const core::Property* doc_core_prop(Doc& d, int layer, std::string_view name) {
  doc_core_refresh(d);
  const core::Layer* l = d.core.committed_layer(layer);
  if (!l) return nullptr;
  const auto it = l->properties.find(name);
  return it == l->properties.end() ? nullptr : &it->second;
}

void doc_core_refresh(Doc& d) {
  if (!d.file) return;
  const int changes = sqlite3_total_changes(d.file);
  if (d.dag_state.sqlite_changes == changes) {
    if (d.core.revision() != d.dag_state.derived_cache_revision) {
      doc_clear_derived_caches(d);
      d.dag_state.derived_cache_revision = d.core.revision();
    }
    return;
  }

  d.core.clear_all_live_overlays();
  d.dag_state.synced_had_hold = false;
  d.dag_state.synced_held_layers.clear();

  std::vector<std::pair<double, int>> laidItems;
  std::vector<int> presentLayers;
  int curLid = -1;
  core::PropertyMap curProps;
  auto flushLayer = [&] {
    if (curLid < 0) return;
    finalize_layer_props(curProps);
    presentLayers.push_back(curLid);
    if (curLid != 0) {
      if (const auto kit = curProps.find("kind");
          kit != curProps.end() && kit->second.hasWord)
        laidItems.push_back({layer_order_value(curLid, curProps), curLid});
    }
    sync_layer_from_props(d, curLid, curProps, curLid != 0);
    curProps.clear();
  };

  StmtGuard st;
  if (st.prepare(d.file,
                 "select layer, name, at, value, easing from keyframe "
                 "order by layer, name, at")) {
    while (st.step_row()) {
      const int lid = sqlite3_column_int(st.st, 0);
      if (lid != curLid) flushLayer(), curLid = lid;
      ingest_row_into_props(st.st, curProps);
    }
  }
  flushLayer();
  d.core.sync_order_and_prune(extract_sorted_ids(laidItems), &presentLayers);

  std::unordered_map<std::string, std::string> easings;
  StmtGuard est;
  if (est.prepare(d.file, "select name, expression from easing")) {
    while (est.step_row()) {
      const char* n = (const char*)sqlite3_column_text(est.st, 0);
      const char* e = (const char*)sqlite3_column_text(est.st, 1);
      if (n) easings[n] = e ? e : "";
    }
  }
  d.core.sync_easings(easings);

  doc_clear_derived_caches(d);
  sync_dag_revisions(d, changes);
  ++d.dag_state.sql_scans;
}

void doc_core_reload_layer(Doc& d, int layer) {
  if (!d.file) return;
  if (d.dag_state.sqlite_changes < 0) return doc_core_refresh(d);
  d.core.clear_live_overlay(layer);

  core::PropertyMap curProps;
  StmtGuard st;
  if (st.prepare(d.file,
                 "select layer, name, at, value, easing from keyframe "
                 "where layer = ? order by name, at")) {
    sqlite3_bind_int(st.st, 1, layer);
    while (st.step_row()) ingest_row_into_props(st.st, curProps);
  }
  commit_layer_props(d, layer, curProps, true, true);
  sync_dag_revisions(d, sqlite3_total_changes(d.file));
}

void doc_core_invalidate(Doc& d) { d.dag_state.sqlite_changes = -1; }

void doc_core_sync(Doc& d, double now, int selectedLayer) {
  doc_core_refresh(d);

  const bool heldNow = is_held_active(d.held);
  const std::vector<int> curHeld =
      heldNow ? collect_held_layers(d.held) : std::vector<int>{};

  if (heldNow || d.dag_state.synced_had_hold || d.core.has_any_live_overlay()) {
    // Non-destructive live drag/release overlay directly on d.core (0 SQL).
    std::vector<int> touched = curHeld;
    for (int lid : d.dag_state.synced_held_layers) push_unique(touched, lid);
    const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0.0, 60.0));
    for (int lid : touched) {
      const core::Layer* committed = d.core.committed_layer(lid);
      if (!committed) continue;
      if (std::find(curHeld.begin(), curHeld.end(), lid) != curHeld.end()) {
        core::PropertyMap props = committed->properties;
        apply_hold_overlay_to_props(d.held, lid, fps, props);
        sync_layer_from_props(d, lid, props, /*countSync=*/true,
                              /*asOverlay=*/true);
      } else if (d.core.clear_live_overlay(lid)) {
        ++d.dag_state.core_layer_sync_count;
      }
    }
    if (!heldNow && d.core.has_any_live_overlay())
      d.core.clear_all_live_overlays();
    d.dag_state.synced_had_hold = heldNow;
    d.dag_state.synced_held_layers = curHeld;
    d.dag_state.derived_cache_revision = d.core.revision();
  }

  d.dag_state.dirty_transforms.clear();
  d.dag_state.dirty_sources.clear();
  d.dag_state.dirty_fx.clear();

  core::LayerDagHooks hooks;
  hooks.onTransform = [&d](int lid) { d.dag_state.dirty_transforms.insert(lid); };
  hooks.onSource = [&d](int lid) { d.dag_state.dirty_sources.insert(lid); };
  hooks.onEffect = [&d](int lid, const std::string&) {
    d.dag_state.dirty_fx.insert(lid);
    ++d.dag_state.total_fx_recomputes;
  };

  const core::EvalNumberFn evalNum = [&d](int lid, const std::string& propName,
                                          double at, double fallback) {
    return doc_number(d, lid, propName.c_str(), at, fallback);
  };
  const std::vector<uint32_t> boards =
      core::sync_document_dag(d.dag, d.core, now, selectedLayer, hooks, evalNum);

  const auto& cache = d.dag.sync_cache();
  if (cache.lastSyncChangedAny) {
    d.dag.reset_cycle_flag();
    for (uint32_t bid : boards) d.dag.eval(bid);
    d.dag.release_transients();
    d.dag_state.saw_cycle = d.dag.saw_cycle();
  }

  d.dag_state.layer_fx_order = cache.topoLayers;
  for (const auto& lc : cache.layers)
    if (lc.hasEffects && !d.dag_state.dirty_fx.count(lc.lid))
      ++d.dag_state.total_fx_skips;
  ++d.dag_state.frame_eval_count;
}

uint64_t doc_dag_fx_version(const Doc& d, int layer) {
  return d.dag.final_image_version(layer);
}

int doc_create_layer(Doc& d) {
  int made = 0;
  return doc_mutate_core(d, [&] { return (made = insert_layer_row(d.file)) > 0; })
             ? made
             : 0;
}

int doc_duplicate_layer(Doc& d, int src_layer) {
  int made = 0;
  const bool ok = doc_mutate_core(d, [&] {
    if ((made = insert_layer_row(d.file)) <= 0) return false;
    const core::Layer* src = doc_core_committed_layer(d, src_layer);
    if (!src || src->properties.empty()) return true;
    core::PropertyMap copy = src->properties;
    commit_layer_props(d, made, copy, true);
    return flush_layer_to_sqlite(d.file, made, d.core.committed_layer(made));
  });
  return ok ? made : 0;
}

bool doc_erase_layer(Doc& d, int layer) {
  return doc_mutate_core(d, [&] {
    d.core.erase_layer_entry(layer);
    if (!flush_layer_to_sqlite(d.file, layer, nullptr)) return false;
    // Prune references to the erased layer from other groups' `group_links`
    // in the same transaction so undo restores both together.
    std::vector<std::pair<int, std::vector<int>>> pruneTargets;
    for (const auto& [otherId, l] : d.core.layers()) {
      if (otherId <= 0 ||
          std::find(l.groupLinks.begin(), l.groupLinks.end(), layer) ==
              l.groupLinks.end())
        continue;
      std::vector<int> kept;
      kept.reserve(l.groupLinks.size());
      for (int id : l.groupLinks)
        if (id != layer) kept.push_back(id);
      pruneTargets.emplace_back(otherId, std::move(kept));
    }
    for (const auto& [gid, kept] : pruneTargets) {
      const std::string formatted = core::format_group_links(kept);
      if (!mutate_prop_unlocked(
              d, gid, "group_links",
              [&](core::PropertyMap& props, const std::string& k) {
                if (formatted.empty()) return props.erase(k) > 0;
                core::Property& p = props[k];
                p.hasWord = p.isWord = true;
                p.word = formatted;
                clear_numeric(p);
                return true;
              }))
        return false;
    }
    return true;
  });
}

bool doc_write_batch(Doc& d, const std::function<bool()>& fn) {
  return doc_mutate_core(d, fn);
}

bool doc_write_word(Doc& d, int layer, const char* name, const char* word) {
  const char* w = word ? word : "";
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        core::Property& p = props[key];
        p.hasWord = p.isWord = true;
        p.word = w;
        if (!p.keyframes.empty()) {
          p.keyframes.erase(
              std::remove_if(p.keyframes.begin(), p.keyframes.end(),
                             [](const core::Keyframe& kf) {
                               return kf.isWord || kf.time == 0.0;
                             }),
              p.keyframes.end());
        }
        if (p.keyframes.empty()) {
          clear_numeric(p);
        } else {
          p.hasNumeric = std::any_of(
              p.keyframes.begin(), p.keyframes.end(),
              [](const core::Keyframe& k) { return !k.isWord; });
          p.hasExplicitEasing = any_explicit_easing(p);
        }
        return true;
      });
}

bool doc_write_word_key(Doc& d, int layer, const char* name, double at,
                        const char* word, const char* explicit_easing,
                        bool replace_stayed) {
  const std::string w = word ? word : "";
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        apply_key_upsert_impl(props[key], at, true, 0.0, w, explicit_easing,
                              replace_stayed);
        return true;
      });
}

bool doc_write_number(Doc& d, int layer, const char* name, double value) {
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        set_static_number(props[key], value);
        return true;
      });
}

bool doc_write_key(Doc& d, int layer, const char* name, double at, double value,
                   const char* explicit_easing, bool replace_stayed) {
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        apply_key_upsert_impl(props[key], at, false, value, "", explicit_easing,
                              replace_stayed);
        return true;
      });
}

bool doc_write_keys_batch(Doc& d, int layer, const char* name, int n,
                          const double* at, const double* value,
                          const char* easing, bool replace_stayed) {
  if (!name || !*name) return false;
  if (n <= 0) return true;
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        core::Property& p = props[key];
        for (int i = 0; i < n; ++i)
          apply_key_upsert_impl(p, at[i], false, value[i], "", easing,
                                replace_stayed && i == 0);
        return true;
      });
}

bool doc_write_key_value(Doc& d, int layer, const char* name, double at,
                         double value) {
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        auto it = props.find(key);
        if (it == props.end() || !it->second.hasNumeric) return false;
        core::Property& p = it->second;
        if (p.keyframes.empty()) {
          if (at != 0.0) return false;
          p.number = value;
          return true;
        }
        core::Keyframe* kf = find_key_at(p, at);
        if (!kf) return false;
        kf->value = value;
        return true;
      });
}

bool doc_write_key_easing(Doc& d, int layer, const char* name, double at,
                          const char* easing) {
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        auto it = props.find(key);
        if (it == props.end() || (!it->second.hasNumeric && !it->second.hasWord))
          return false;
        core::Property& p = it->second;
        const std::string eStr = easing ? easing : "";
        if (p.keyframes.empty()) {
          if (at != 0.0) return false;
          p.keyframes.push_back(make_static_keyframe(p, eStr));
          p.hasExplicitEasing = !eStr.empty();
          return true;
        }
        core::Keyframe* kf = find_key_at(p, at);
        if (!kf) return false;
        *kf = kf->isWord ? make_core_word_keyframe(kf->time, kf->word, eStr)
                         : make_core_keyframe(kf->time, kf->value, eStr);
        p.hasExplicitEasing = any_explicit_easing(p);
        return true;
      });
}

bool doc_transform_prop(Doc& d, int layer, const char* name, double scale,
                        double offset, bool insert_if_missing) {
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        auto it = props.find(key);
        if (it != props.end() && it->second.hasNumeric) {
          core::Property& p = it->second;
          if (p.keyframes.empty())
            p.number = p.number * scale + offset;
          else
            for (core::Keyframe& kf : p.keyframes)
              kf.value = kf.value * scale + offset;
          return true;
        }
        if (insert_if_missing && it == props.end()) {
          set_static_number(props[key], offset);
          return true;
        }
        return false;
      });
}

bool doc_erase_prop(Doc& d, int layer, const char* name) {
  return doc_mutate_prop(d, layer, name,
                         [](core::PropertyMap& props, const std::string& key) {
                           return props.erase(key) > 0;
                         });
}

bool doc_copy_prop(Doc& d, int layer, const char* src_name,
                   const char* dst_name) {
  if (!src_name || !*src_name || !dst_name || !*dst_name) return false;
  const std::string srcKey(src_name);
  return doc_mutate_prop(
      d, layer, dst_name,
      [&](core::PropertyMap& props, const std::string& dstKey) {
        const auto it = props.find(srcKey);
        if (it == props.end()) return false;
        props[dstKey] = it->second;
        return true;
      });
}

bool doc_erase_key(Doc& d, int layer, const char* name, double at) {
  return doc_mutate_prop(
      d, layer, name, [&](core::PropertyMap& props, const std::string& key) {
        auto it = props.find(key);
        if (it == props.end() || (!it->second.hasNumeric && !it->second.hasWord))
          return false;
        core::Property& p = it->second;
        if (p.keyframes.empty()) {
          if (at != 0.0) return false;
          props.erase(it);
          return true;
        }
        const size_t before = p.keyframes.size();
        p.keyframes.erase(
            std::remove_if(p.keyframes.begin(), p.keyframes.end(),
                           [&](const core::Keyframe& k) { return k.time == at; }),
            p.keyframes.end());
        if (p.keyframes.size() == before) return false;
        if (p.keyframes.empty())
          props.erase(it);
        else
          recompute_prop_flags(p);
        return true;
      });
}

bool doc_write_easing(Doc& d, const char* name, const char* expression) {
  if (!name || !*name) return false;
  const std::string key(name), expr(expression ? expression : "");
  return doc_mutate_core(d, [&] {
    d.core.set_easing(key, expr);
    return flush_easing_to_sqlite(d.file, key, d.core.find_easing(key));
  });
}

bool doc_retime_layer_keys(Doc& d, int layer, double pivot, double scale,
                           double offset) {
  if (scale == 1.0 && offset == 0.0) return true;
  return doc_mutate_core(d, [&] {
    const std::vector<std::string> touched = d.core.mutate_layer_properties(
        layer, [&](core::PropertyMap& props) {
          std::vector<std::string> out;
          for (auto& [pname, p] : props) {
            if (!p.is_keyed()) continue;
            for (core::Keyframe& kf : p.keyframes)
              kf.time = std::max(0.0, pivot + (kf.time - pivot) * scale + offset);
            // Keep the latest-original key on timestamp collisions after clamping
            // to 0.0 so SQLite PRIMARY KEY (layer, name, at) never conflicts.
            std::stable_sort(p.keyframes.begin(), p.keyframes.end(),
                             key_time_less);
            std::vector<core::Keyframe> dedup;
            dedup.reserve(p.keyframes.size());
            for (core::Keyframe& kf : p.keyframes) {
              if (!dedup.empty() && dedup.back().time == kf.time)
                dedup.back() = std::move(kf);
              else
                dedup.push_back(std::move(kf));
            }
            p.keyframes = std::move(dedup);
            finalize_single_prop(props, pname, p);
            out.push_back(pname);
          }
          return out;
        });
    if (touched.empty()) return true;
    clear_idle_overlay(d, layer);
    for (const std::string& pname : touched)
      if (!flush_property_to_sqlite(d.file, layer, pname,
                                    find_layer_prop(d.core, layer, pname)))
        return false;
    return true;
  });
}

// Stage markers (`mark`) store per-timestamp text on layer 0 outside
// core::Property's single-word model, so ripple updates SQLite and reloads 0.
bool doc_ripple_markers(Doc& d, double in, double out) {
  const double gap = out - in;
  return doc_mutate_core(d, [&] {
    auto run2 = [&](const char* sql, double a, double b) {
      StmtGuard st;
      if (!st.prepare(d.file, sql)) return false;
      sqlite3_bind_double(st.st, 1, a);
      sqlite3_bind_double(st.st, 2, b);
      return st.step_done();
    };
    if (!run2("DELETE FROM keyframe WHERE layer = 0 AND "
              "name IN ('mark', 'mark_colour') AND at >= ? AND at < ?",
              in - 1e-9, out - 1e-9) ||
        !run2("UPDATE keyframe SET at = at + ? WHERE layer = 0 AND "
              "name IN ('mark', 'mark_colour') AND at >= ?",
              1e7 - gap, out - 1e-9))
      return false;
    if (sqlite3_exec(d.file,
                     "UPDATE keyframe SET at = at - 1e7 WHERE layer = 0 AND "
                     "name IN ('mark', 'mark_colour') AND at >= 5e6",
                     nullptr, nullptr, nullptr) != SQLITE_OK)
      return false;
    doc_core_reload_layer(d, 0);
    return true;
  });
}

}  // namespace motolii
