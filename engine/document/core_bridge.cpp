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
};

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

void parse_transition_easing(const std::string& raw, core::Transition& out_tr,
                             std::string& out_curve) {
  out_tr = core::Transition::Auto;
  size_t s = 0;
  while (s < raw.size() && (raw[s] == ' ' || raw[s] == '\t')) ++s;
  size_t e = s;
  while (e < raw.size() && raw[e] != ' ' && raw[e] != '\t') ++e;
  std::string low = raw.substr(s, e - s);
  for (char& ch : low)
    if (ch >= 'A' && ch <= 'Z') ch = (char)(ch - 'A' + 'a');
  out_tr = core::parse_transition(low);
  if (out_tr != core::Transition::Auto) {
    while (e < raw.size() && (raw[e] == ' ' || raw[e] == '\t')) ++e;
    out_curve = raw.substr(e);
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
  kf.isWord = false;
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

void ingest_row_into_props(sqlite3_stmt* st, core::PropertyMap& props) {
  const char* nc = (const char*)sqlite3_column_text(st, 1);
  if (!nc) return;
  const std::string name = nc;
  const double at = sqlite3_column_double(st, 2);
  const int vtype = sqlite3_column_type(st, 3);
  const int etype = sqlite3_column_type(st, 4);
  const char* ec =
      etype == SQLITE_NULL ? nullptr : (const char*)sqlite3_column_text(st, 4);
  const std::string easing = ec ? ec : "";

  auto pushKey = [&](core::Property& prop, double num) {
    prop.hasNumeric = true;
    prop.keyframes.push_back(make_core_keyframe(at, num, easing));
    if (etype != SQLITE_NULL) prop.hasExplicitEasing = true;
  };

  if (vtype == SQLITE_TEXT) {
    const char* vc = (const char*)sqlite3_column_text(st, 3);
    core::Property& prop = props[name];
    prop.hasWord = true;
    prop.isWord = true;
    prop.word = vc ? vc : "";
    prop.keyframes.push_back(make_core_word_keyframe(at, prop.word, easing));
    if (etype != SQLITE_NULL) prop.hasExplicitEasing = true;
  } else if (vtype == SQLITE_INTEGER || vtype == SQLITE_FLOAT) {
    pushKey(props[name], sqlite3_column_double(st, 3));
  }
}

void finalize_single_prop(const core::PropertyMap& props,
                          const std::string& name, core::Property& prop) {
  prop.loop.clear();
  if (prop.keyframes.size() == 1 && prop.keyframes[0].time == 0.0 &&
      !prop.hasExplicitEasing) {
    if (prop.keyframes[0].isWord) {
      prop.word = prop.keyframes[0].word;
    } else {
      prop.number = prop.keyframes[0].value;
    }
    prop.keyframes.clear();
  } else if (!prop.keyframes.empty()) {
    std::sort(prop.keyframes.begin(), prop.keyframes.end(),
              [](const core::Keyframe& a, const core::Keyframe& b) {
                return a.time < b.time;
              });
    for (const core::Keyframe& kf : prop.keyframes) {
      if (!kf.isWord) {
        prop.number = kf.value;
        break;
      }
    }
    for (const core::Keyframe& kf : prop.keyframes) {
      if (kf.isWord) {
        prop.word = kf.word;
        break;
      }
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
  double ord = (double)lid;
  const auto oit = props.find("order");
  if (oit == props.end() || !oit->second.hasNumeric) return ord;
  const core::Property& p = oit->second;
  if (p.keyframes.empty()) return std::isfinite(p.number) ? p.number : ord;
  for (const core::Keyframe& kf : p.keyframes) {
    if (kf.time == 0.0) return std::isfinite(kf.value) ? kf.value : ord;
  }
  return ord;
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
  std::sort(items.begin(), items.end());
  std::vector<int> out;
  out.reserve(items.size());
  for (const auto& [_, id] : items) out.push_back(id);
  return out;
}

std::vector<int> collect_held_layers(const DocHeld& h) {
  std::vector<int> out;
  const auto pushUnique = [&](int lid) {
    if (lid > 0 && std::find(out.begin(), out.end(), lid) == out.end())
      out.push_back(lid);
  };
  pushUnique(h.layer);
  for (const auto& p : h.peers) pushUnique(p.layer);
  for (const auto& [lid, _] : h.bar_from_start) pushUnique(lid);
  for (const auto& [lid, _] : h.bar_spans) pushUnique(lid);
  for (const auto& [lid, moves] : h.key_moves)
    if (!moves.empty()) pushUnique(lid);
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

std::vector<core::EffectStep> parse_effects_from_props(
    const core::PropertyMap& props) {
  std::set<std::string> offSet;
  const std::string offWord = prop_word_or(props, "fx_off");
  for (size_t pos = 0; pos < offWord.size();) {
    size_t sep = offWord.find(';', pos);
    if (sep == std::string::npos) sep = offWord.size();
    if (sep > pos) offSet.insert(offWord.substr(pos, sep - pos));
    pos = sep + 1;
  }
  std::vector<core::EffectStep> effects;
  const std::string fxWord = prop_word_or(props, "fx");
  size_t fxIdx = 0;
  for (size_t fxPos = 0; fxPos < fxWord.size();) {
    size_t sep = fxWord.find_first_of(";\n", fxPos);
    if (sep == std::string::npos) sep = fxWord.size();
    std::string entry = fxWord.substr(fxPos, sep - fxPos);
    fxPos = sep + 1;
    while (!entry.empty() && (entry.front() == ' ' || entry.front() == '\t'))
      entry.erase(entry.begin());
    while (!entry.empty() && (entry.back() == ' ' || entry.back() == '\t'))
      entry.pop_back();
    if (entry.empty()) continue;
    std::string eid = fx_entry_id(entry);
    if (eid.empty()) eid = "step_" + std::to_string(fxIdx);
    const std::string path = fx_entry_path(entry);
    const std::string title = doc_fx_title(entry);
    const bool enabled = !offSet.count(entry) && !offSet.count(path) &&
                         !offSet.count(title);
    effects.push_back({eid, path, enabled, 1});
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
  if (key.size() > 5 && key.compare(key.size() - 5, 5, "_loop") == 0) {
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
  const std::string kind = prop_word_or(l.properties, "kind", "shape");
  const std::string normKind = kind.empty() ? "shape" : kind;
  const int parent = (int)std::lround(prop_num_or(l.properties, "parent", 0.0));
  const core::LayerSpace space =
      parse_space(prop_word_or(l.properties, "space"), kind);
  const double defPost = space == core::LayerSpace::Screen2D ? 0.0 : 1.0;
  const bool visible = prop_num_or(l.properties, "visible", 1.0) > 0.5;
  const core::GroupApply groupApply =
      prop_word_or(l.properties, "group_apply") == "each"
          ? core::GroupApply::Each
          : core::GroupApply::Composite;
  std::vector<int> groupLinks = core::parse_group_links(
      prop_word_or(l.properties, "group_links"), l.id);
  if (l.parent != parent || l.visible != visible || l.kind != normKind ||
      l.groupApply != groupApply || l.groupLinks != groupLinks)
    structChanged = true;
  l.kind = normKind;
  l.name = prop_word_or(l.properties, "name", "");
  l.parent = parent;
  l.space = space;
  l.postProcess = prop_num_or(l.properties, "post_process", defPost) > 0.5;
  l.start = std::max(0.0, prop_num_or(l.properties, "start", 0.0));
  const double rawDur =
      prop_num_or(l.properties, "duration", core::kDefaultLayerDuration);
  l.duration = rawDur > 0.0 ? std::max(core::kMinLayerDuration, rawDur)
                            : core::kDefaultLayerDuration;
  l.visible = visible;
  l.groupApply = groupApply;
  l.groupLinks = std::move(groupLinks);
  if (key == "fx" || key == "fx_off") {
    std::vector<core::EffectStep> nextEffects =
        parse_effects_from_props(l.properties);
    bool fxChanged = (nextEffects.size() != l.effects.size());
    for (size_t i = 0; i < nextEffects.size(); ++i) {
      const core::EffectStep* oldFx = nullptr;
      for (const core::EffectStep& old : l.effects) {
        if (old.id == nextEffects[i].id) {
          oldFx = &old;
          break;
        }
      }
      if (oldFx && oldFx->file == nextEffects[i].file &&
          oldFx->enabled == nextEffects[i].enabled) {
        nextEffects[i].version = oldFx->version;
        if (i >= l.effects.size() || l.effects[i].id != nextEffects[i].id)
          fxChanged = true;
      } else {
        nextEffects[i].version = ++clock;
        fxChanged = true;
      }
    }
    if (fxChanged) {
      l.effects = std::move(nextEffects);
      structChanged = true;
    }
  }
}

void sync_layer_from_props(Doc& d, int lid, const core::PropertyMap& props,
                           bool countSync, bool asOverlay = false) {
  if (lid == 0) {
    if (asOverlay)
      d.core.set_live_overlay(0, "stage", "", 0, core::LayerSpace::World25D,
                              true, 0.0, core::kDefaultLayerDuration, true, {},
                              props);
    else
      d.core.sync_layer(0, "stage", "", 0, core::LayerSpace::World25D, true,
                        0.0, core::kDefaultLayerDuration, true, {}, props);
    return;
  }

  const std::string kind = prop_word_or(props, "kind", "shape");
  const std::string name = prop_word_or(props, "name", "");
  const int parent = (int)std::lround(prop_num_or(props, "parent", 0.0));
  const core::LayerSpace space = parse_space(prop_word_or(props, "space"), kind);
  const double defPost = space == core::LayerSpace::Screen2D ? 0.0 : 1.0;
  const bool postProcess = prop_num_or(props, "post_process", defPost) > 0.5;
  const double start = std::max(0.0, prop_num_or(props, "start", 0.0));
  const double rawDur =
      prop_num_or(props, "duration", core::kDefaultLayerDuration);
  const double duration = rawDur > 0.0
                              ? std::max(core::kMinLayerDuration, rawDur)
                              : core::kDefaultLayerDuration;
  const bool visible = prop_num_or(props, "visible", 1.0) > 0.5;
  const std::vector<core::EffectStep> effects = parse_effects_from_props(props);

  if (asOverlay)
    d.core.set_live_overlay(lid, kind, name, parent, space, postProcess, start,
                            duration, visible, effects, props);
  else
    d.core.sync_layer(lid, kind, name, parent, space, postProcess, start,
                      duration, visible, effects, props);
  if (countSync) ++d.dag_state.core_layer_sync_count;
}

void commit_layer_props(Doc& d, int layer, core::PropertyMap& props,
                        bool update_order, bool count_sync = false) {
  finalize_layer_props(props);
  if (layer == 0) {
    if (props.empty()) {
      d.core.erase_layer_entry(0);
    } else {
      sync_layer_from_props(d, 0, props, false);
    }
    return;
  }
  if (props.empty()) {
    d.core.erase_layer_entry(layer);
    return;
  }
  sync_layer_from_props(d, layer, props, count_sync);
  if (!is_held_active(d.held) && d.core.has_live_overlay(layer))
    d.core.clear_live_overlay(layer);
  if (update_order) d.core.set_layer_order(compute_layer_order(d.core));
}

void apply_hold_overlay_to_props(const DocHeld& held, int lid, double fps,
                                 core::PropertyMap& props) {
  const auto overlayHeld = [&](const std::map<std::string, double>& tried,
                               const std::map<std::string, std::string>& said) {
    for (const auto& [k, v] : tried) set_static_number(props[k], v);
    for (const auto& [k, w] : said) {
      core::Property& prop = props[k];
      prop.isWord = true;
      prop.hasWord = true;
      prop.word = w;
      prop.keyframes.clear();
      prop.hasExplicitEasing = false;
    }
  };
  if (held.layer == lid) overlayHeld(held.tried, held.said);
  for (const auto& p : held.peers)
    if (p.layer == lid) overlayHeld(p.tried, p.said);
  if (const auto bit = held.bar_from_start.find(lid);
      bit != held.bar_from_start.end()) {
    set_static_number(props["start"], std::max(0.0, bit->second + held.bar_shift));
  }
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
    for (auto& [pname, prop] : props) {
      if (!prop.hasNumeric && !prop.hasWord) continue;
      const size_t n = prop.key_count();
      if (n == 0) continue;
      bool any = false;
      for (const auto& mv : kit->second) {
        if (!mv.property.empty() && mv.property != pname) continue;
        for (size_t i = 0; i < n; ++i) {
          if (std::fabs(prop.key_time(i) - mv.from) <= tol) {
            any = true;
            break;
          }
        }
        if (any) break;
      }
      if (!any) continue;
      if (prop.keyframes.empty()) {
        if (prop.hasWord && !prop.hasNumeric)
          prop.keyframes.push_back(make_core_word_keyframe(0.0, prop.word, ""));
        else
          prop.keyframes.push_back(make_core_keyframe(0.0, prop.number, ""));
      }
      std::vector<double> next_at(prop.keyframes.size());
      for (size_t i = 0; i < prop.keyframes.size(); ++i) {
        const double curT = prop.keyframes[i].time;
        next_at[i] = curT;
        double best_d = tol;
        const DocHeld::KeyMove* best = nullptr;
        for (const auto& mv : kit->second) {
          if (!mv.property.empty() && mv.property != pname) continue;
          const double dist = std::fabs(curT - mv.from);
          if (dist <= best_d) {
            best_d = dist;
            best = &mv;
          }
        }
        if (best) next_at[i] = best->to;
      }
      for (size_t i = 0; i < prop.keyframes.size(); ++i)
        prop.keyframes[i].time = next_at[i];
      std::stable_sort(prop.keyframes.begin(), prop.keyframes.end(),
                       [](const core::Keyframe& a, const core::Keyframe& b) {
                         return a.time < b.time;
                       });
      if (prop.keyframes.front().isWord)
        prop.word = prop.keyframes.front().word;
      else
        prop.number = prop.keyframes.front().value;
    }
  }
}

// Shared SQLite persistence flushers: every CoreDocument mutation mirrors its
// exact resulting state into SQLite through these helpers (zero per-edit SQL).
// Inside an active sqlite3session, DELETE + INSERT of the same primary key
// (layer, name, at) is coalesced by SQLite into a single UPDATE (or omitted if
// unchanged), preserving changeset_is_eval_only() and history_step diffs.
bool insert_property_rows(sqlite3* db, int layer, const std::string& name,
                          const core::Property& prop) {
  StmtGuard ins;
  if (sqlite3_prepare_v2(
          db,
          "INSERT OR REPLACE INTO keyframe(layer, name, at, value, easing) "
          "VALUES(?, ?, ?, ?, ?)",
          -1, &ins.st, nullptr) != SQLITE_OK)
    return false;

  auto bindRow = [&](double at, const std::string& easing) {
    sqlite3_reset(ins.st);
    sqlite3_bind_int(ins.st, 1, layer);
    sqlite3_bind_text(ins.st, 2, name.c_str(), -1, SQLITE_STATIC);
    sqlite3_bind_double(ins.st, 3, at);
    if (easing.empty())
      sqlite3_bind_null(ins.st, 5);
    else
      sqlite3_bind_text(ins.st, 5, easing.c_str(), -1, SQLITE_TRANSIENT);
  };

  if (!prop.keyframes.empty()) {
    bool wroteWord = false;
    for (const core::Keyframe& kf : prop.keyframes) {
      bindRow(kf.time, kf.easing);
      if (kf.isWord) {
        sqlite3_bind_text(ins.st, 4, kf.word.c_str(), -1, SQLITE_TRANSIENT);
        wroteWord = true;
      } else {
        sqlite3_bind_double(ins.st, 4, kf.value);
      }
      if (sqlite3_step(ins.st) != SQLITE_DONE) return false;
    }
    if (prop.hasWord && !wroteWord) {
      bindRow(0.0, "");
      sqlite3_bind_text(ins.st, 4, prop.word.c_str(), -1, SQLITE_TRANSIENT);
      if (sqlite3_step(ins.st) != SQLITE_DONE) return false;
    }
  } else {
    if (prop.hasNumeric) {
      bindRow(0.0, "");
      sqlite3_bind_double(ins.st, 4, prop.number);
      if (sqlite3_step(ins.st) != SQLITE_DONE) return false;
    }
    if (prop.hasWord) {
      bindRow(0.0, "");
      sqlite3_bind_text(ins.st, 4, prop.word.c_str(), -1, SQLITE_TRANSIENT);
      if (sqlite3_step(ins.st) != SQLITE_DONE) return false;
    }
  }
  return true;
}

bool flush_property_to_sqlite(sqlite3* db, int layer, const std::string& name,
                              const core::Property* prop) {
  {
    StmtGuard del;
    if (sqlite3_prepare_v2(db,
                           "DELETE FROM keyframe WHERE layer = ? AND name = ?",
                           -1, &del.st, nullptr) != SQLITE_OK)
      return false;
    sqlite3_bind_int(del.st, 1, layer);
    sqlite3_bind_text(del.st, 2, name.c_str(), -1, SQLITE_STATIC);
    if (sqlite3_step(del.st) != SQLITE_DONE) return false;
  }
  return !prop || insert_property_rows(db, layer, name, *prop);
}

bool flush_layer_to_sqlite(sqlite3* db, int layer, const core::Layer* l) {
  {
    StmtGuard del;
    if (sqlite3_prepare_v2(db, "DELETE FROM keyframe WHERE layer = ?", -1,
                           &del.st, nullptr) != SQLITE_OK)
      return false;
    sqlite3_bind_int(del.st, 1, layer);
    if (sqlite3_step(del.st) != SQLITE_DONE) return false;
  }
  if (!l) return true;
  for (const auto& [pname, prop] : l->properties) {
    if (!insert_property_rows(db, layer, pname, prop)) return false;
  }
  return true;
}

bool flush_easing_to_sqlite(sqlite3* db, const std::string& name,
                            const std::string* expr) {
  StmtGuard st;
  const char* sql =
      expr ? "INSERT INTO easing(name, expression) VALUES(?, ?) "
             "ON CONFLICT(name) DO UPDATE SET expression = excluded.expression"
           : "DELETE FROM easing WHERE name = ?";
  if (sqlite3_prepare_v2(db, sql, -1, &st.st, nullptr) != SQLITE_OK)
    return false;
  sqlite3_bind_text(st.st, 1, name.c_str(), -1, SQLITE_STATIC);
  if (expr) sqlite3_bind_text(st.st, 2, expr->c_str(), -1, SQLITE_STATIC);
  return sqlite3_step(st.st) == SQLITE_DONE;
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
  p.hasNumeric = std::any_of(
      p.keyframes.begin(), p.keyframes.end(),
      [](const core::Keyframe& k) { return !k.isWord; });
  p.hasWord = std::any_of(
      p.keyframes.begin(), p.keyframes.end(),
      [](const core::Keyframe& k) { return k.isWord; });
  p.isWord = p.hasWord;
  if (!p.hasWord) p.word.clear();
  p.hasExplicitEasing = std::any_of(
      p.keyframes.begin(), p.keyframes.end(),
      [](const core::Keyframe& k) { return !k.easing.empty(); });
}

void apply_key_upsert(core::Property& p, double at, double value,
                      const char* explicit_easing, bool replace_stayed) {
  if (explicit_easing && !*explicit_easing) explicit_easing = nullptr;
  if (replace_stayed) p = core::Property{};
  if (p.hasNumeric && p.keyframes.empty())
    p.keyframes.push_back(make_core_keyframe(0.0, p.number, ""));
  const bool newHasEasing = (explicit_easing != nullptr || at == 0.0);
  const std::string newEasing =
      explicit_easing ? std::string(explicit_easing)
                      : (at == 0.0 ? std::string("Linear") : std::string());
  bool found = false;
  for (core::Keyframe& kf : p.keyframes) {
    if (kf.time == at) {
      kf.isWord = false;
      kf.word.clear();
      kf.value = value;
      if (explicit_easing != nullptr || (kf.easing.empty() && newHasEasing))
        kf = make_core_keyframe(at, value, newEasing);
      found = true;
      break;
    }
  }
  if (!found) p.keyframes.push_back(make_core_keyframe(at, value, newEasing));
  recompute_prop_flags(p);
}

void apply_word_key_upsert(core::Property& p, double at, const std::string& w,
                           const char* explicit_easing, bool replace_stayed) {
  if (explicit_easing && !*explicit_easing) explicit_easing = nullptr;
  if (replace_stayed) p = core::Property{};
  if (p.hasWord && p.keyframes.empty())
    p.keyframes.push_back(make_core_word_keyframe(0.0, p.word, ""));
  const bool newHasEasing = (explicit_easing != nullptr || at == 0.0);
  const std::string newEasing =
      explicit_easing ? std::string(explicit_easing)
                      : (at == 0.0 ? std::string("Linear") : std::string());
  bool found = false;
  for (core::Keyframe& kf : p.keyframes) {
    if (kf.time == at) {
      kf.isWord = true;
      kf.word = w;
      if (explicit_easing != nullptr || (kf.easing.empty() && newHasEasing))
        kf = make_core_word_keyframe(at, w, newEasing);
      found = true;
      break;
    }
  }
  if (!found)
    p.keyframes.push_back(make_core_word_keyframe(at, w, newEasing));
  recompute_prop_flags(p);
  if (p.word.empty() || at == 0.0) p.word = w;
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
    // Synchronize CoreDocument once if externally dirtied (0 scans when clean).
    doc_core_refresh(d);
    ok = mutate_and_flush();
    if (!ok && d.error.empty()) d.error = sqlite3_errmsg(d.file);
  }
  if (ok) {
    d.act.unmatched = true;
    doc_clear_derived_caches(d, /*include_place_layout=*/true);
    d.dag_state.sqlite_changes = sqlite3_total_changes(d.file);
    d.dag_state.derived_cache_revision = d.core.revision();
  } else {
    d.act.ok = false;
  }

  const bool committed = doc_acted(d) && ok;
  if (committed && was_outermost) {
    // Keep sqlite_changes synced past undo_step/history_step inserts so
    // subsequent reads never trigger a redundant full SQLite scan.
    d.dag_state.sqlite_changes = sqlite3_total_changes(d.file);
    d.dag_state.derived_cache_revision = d.core.revision();
  } else if (!committed) {
    doc_core_invalidate(d);
  }
  return committed;
}

// Mutates one property directly in place on CoreDocument (zero whole-layer
// PropertyMap copies) and flushes only that property to SQLite.
template <typename MutateFn>
bool doc_mutate_prop(Doc& d, int layer, const char* name, MutateFn&& mutate) {
  if (!name || !*name) return false;
  const std::string key(name);
  const bool orderAffected = layer > 0 && (key == "order" || key == "kind");
  const bool needsMeta =
      layer > 0 &&
      (is_meta_prop(key) ||
       (key.size() > 5 && key.compare(key.size() - 5, 5, "_loop") == 0));
  return doc_mutate_core(d, [&] {
    const bool mutated = d.core.mutate_layer_property(
        layer, key,
        [&](core::PropertyMap& props, const std::string& k) {
          if (!mutate(props, k)) return false;
          if (auto it = props.find(k); it != props.end())
            finalize_single_prop(props, k, it->second);
          return true;
        },
        needsMeta ? std::function<void(core::Layer&, uint64_t&, bool&)>(
                        [&](core::Layer& l, uint64_t& clock,
                            bool& structChanged) {
                          sync_layer_meta_for_prop(l, key, clock,
                                                   structChanged);
                        })
                  : nullptr);
    if (!mutated) return true;
    if (layer > 0) {
      if (!is_held_active(d.held) && d.core.has_live_overlay(layer))
        d.core.clear_live_overlay(layer);
      if (orderAffected) d.core.set_layer_order(compute_layer_order(d.core));
    }
    return flush_property_to_sqlite(d.file, layer, key,
                                    find_layer_prop(d.core, layer, key));
  });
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
  auto flushLayer = [&]() {
    if (curLid < 0) return;
    finalize_layer_props(curProps);
    presentLayers.push_back(curLid);
    if (curLid == 0) {
      sync_layer_from_props(d, 0, curProps, false);
    } else {
      if (const auto kit = curProps.find("kind");
          kit != curProps.end() && kit->second.hasWord)
        laidItems.push_back({layer_order_value(curLid, curProps), curLid});
      sync_layer_from_props(d, curLid, curProps, true);
    }
    curProps.clear();
  };

  {
    StmtGuard st;
    const char* sql =
        "select layer, name, at, value, easing from keyframe "
        "order by layer, name, at";
    if (sqlite3_prepare_v2(d.file, sql, -1, &st.st, nullptr) == SQLITE_OK) {
      while (sqlite3_step(st.st) == SQLITE_ROW) {
        const int lid = sqlite3_column_int(st.st, 0);
        if (lid != curLid) {
          flushLayer();
          curLid = lid;
        }
        ingest_row_into_props(st.st, curProps);
      }
    }
  }
  flushLayer();

  std::sort(laidItems.begin(), laidItems.end());
  std::vector<int> order;
  order.reserve(laidItems.size());
  for (const auto& [_, id] : laidItems) order.push_back(id);
  d.core.sync_order_and_prune(order, &presentLayers);

  std::unordered_map<std::string, std::string> easings;
  {
    StmtGuard est;
    if (sqlite3_prepare_v2(d.file, "select name, expression from easing", -1,
                           &est.st, nullptr) == SQLITE_OK) {
      while (sqlite3_step(est.st) == SQLITE_ROW) {
        const char* n = (const char*)sqlite3_column_text(est.st, 0);
        const char* e = (const char*)sqlite3_column_text(est.st, 1);
        if (n) easings[n] = e ? e : "";
      }
    }
  }
  d.core.sync_easings(easings);

  // Derived caches stay automatically coherent whenever SQLite advances,
  // eliminating stale-cache bugs even if doc_forget() was skipped.
  doc_clear_derived_caches(d);
  d.dag_state.derived_cache_revision = d.core.revision();
  d.dag_state.sqlite_changes = changes;
  ++d.dag_state.sql_scans;
}

void doc_core_reload_layer(Doc& d, int layer) {
  if (!d.file) return;
  if (d.dag_state.sqlite_changes < 0) {
    doc_core_refresh(d);
    return;
  }
  d.core.clear_live_overlay(layer);

  core::PropertyMap curProps;
  {
    StmtGuard st;
    const char* sql =
        "select layer, name, at, value, easing from keyframe "
        "where layer = ? order by name, at";
    if (sqlite3_prepare_v2(d.file, sql, -1, &st.st, nullptr) == SQLITE_OK) {
      sqlite3_bind_int(st.st, 1, layer);
      while (sqlite3_step(st.st) == SQLITE_ROW)
        ingest_row_into_props(st.st, curProps);
    }
  }
  commit_layer_props(d, layer, curProps, true, true);
  d.dag_state.sqlite_changes = sqlite3_total_changes(d.file);
  d.dag_state.derived_cache_revision = d.core.revision();
}

void doc_core_invalidate(Doc& d) { d.dag_state.sqlite_changes = -1; }

void doc_core_sync(Doc& d, double now, int selectedLayer) {
  doc_core_refresh(d);

  const bool heldNow = is_held_active(d.held);
  const std::vector<int> curHeld =
      heldNow ? collect_held_layers(d.held) : std::vector<int>{};

  if (heldNow || d.dag_state.synced_had_hold || d.core.has_any_live_overlay()) {
    // Live drag / release fast path: apply or clear non-destructive live
    // overlays directly on `d.core` with zero SQLite queries and zero copies
    // of committed state on release.
    std::vector<int> touched = curHeld;
    for (int lid : d.dag_state.synced_held_layers)
      if (std::find(touched.begin(), touched.end(), lid) == touched.end())
        touched.push_back(lid);
    const double fps = std::max(1.0, doc_number(d, 0, "frame_rate", 0.0, 60.0));
    for (int lid : touched) {
      const core::Layer* committed = d.core.committed_layer(lid);
      if (!committed) continue;
      const bool nowHeld =
          std::find(curHeld.begin(), curHeld.end(), lid) != curHeld.end();
      if (nowHeld) {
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
  hooks.onTransform = [&d](int lid) {
    d.dag_state.dirty_transforms.insert(lid);
  };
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
  for (const auto& lc : cache.layers) {
    if (lc.hasEffects && !d.dag_state.dirty_fx.count(lc.lid))
      ++d.dag_state.total_fx_skips;
  }
  ++d.dag_state.frame_eval_count;
}

uint64_t doc_dag_fx_version(const Doc& d, int layer) {
  return d.dag.final_image_version(layer);
}

int doc_create_layer(Doc& d) {
  int made = 0;
  const bool ok = doc_mutate_core(d, [&] {
    if (sqlite3_exec(d.file, "INSERT INTO layer DEFAULT VALUES", nullptr,
                     nullptr, nullptr) != SQLITE_OK)
      return false;
    made = (int)sqlite3_last_insert_rowid(d.file);
    return made > 0;
  });
  return ok ? made : 0;
}

int doc_duplicate_layer(Doc& d, int src_layer) {
  int made = 0;
  const bool ok = doc_mutate_core(d, [&] {
    if (sqlite3_exec(d.file, "INSERT INTO layer DEFAULT VALUES", nullptr,
                     nullptr, nullptr) != SQLITE_OK)
      return false;
    made = (int)sqlite3_last_insert_rowid(d.file);
    if (made <= 0) return false;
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
    // atomically inside the same transaction so undo restores both together.
    std::vector<std::pair<int, std::vector<int>>> pruneTargets;
    for (const auto& [otherId, l] : d.core.layers()) {
      if (otherId <= 0 || l.groupLinks.empty()) continue;
      if (std::find(l.groupLinks.begin(), l.groupLinks.end(), layer) ==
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
      const bool mutated = d.core.mutate_layer_property(
          gid, "group_links",
          [&](core::PropertyMap& props, const std::string& k) {
            if (formatted.empty()) return props.erase(k) > 0;
            core::Property& p = props[k];
            p.hasWord = true;
            p.isWord = true;
            p.word = formatted;
            p.keyframes.clear();
            clear_numeric(p);
            p.hasExplicitEasing = false;
            finalize_single_prop(props, k, p);
            return true;
          },
          [&](core::Layer& l, uint64_t& clock, bool& structChanged) {
            sync_layer_meta_for_prop(l, "group_links", clock, structChanged);
          });
      if (mutated &&
          !flush_property_to_sqlite(d.file, gid, "group_links",
                                    find_layer_prop(d.core, gid, "group_links")))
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
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
        core::Property& p = props[key];
        p.hasWord = true;
        p.isWord = true;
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
          p.hasExplicitEasing = false;
        } else {
          p.hasNumeric = std::any_of(
              p.keyframes.begin(), p.keyframes.end(),
              [](const core::Keyframe& k) { return !k.isWord; });
          p.hasExplicitEasing = std::any_of(
              p.keyframes.begin(), p.keyframes.end(),
              [](const core::Keyframe& k) { return !k.easing.empty(); });
        }
        return true;
      });
}

bool doc_write_word_key(Doc& d, int layer, const char* name, double at,
                        const char* word, const char* explicit_easing,
                        bool replace_stayed) {
  const std::string w = word ? word : "";
  return doc_mutate_prop(
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
        apply_word_key_upsert(props[key], at, w, explicit_easing,
                              replace_stayed);
        return true;
      });
}

bool doc_write_number(Doc& d, int layer, const char* name, double value) {
  return doc_mutate_prop(
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
        set_static_number(props[key], value);
        return true;
      });
}

bool doc_write_key(Doc& d, int layer, const char* name, double at, double value,
                   const char* explicit_easing, bool replace_stayed) {
  return doc_mutate_prop(
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
        apply_key_upsert(props[key], at, value, explicit_easing,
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
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
        core::Property& p = props[key];
        for (int i = 0; i < n; ++i)
          apply_key_upsert(p, at[i], value[i], easing,
                           replace_stayed && i == 0);
        return true;
      });
}

bool doc_write_key_value(Doc& d, int layer, const char* name, double at,
                         double value) {
  return doc_mutate_prop(
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
        auto it = props.find(key);
        if (it == props.end() || !it->second.hasNumeric) return false;
        core::Property& p = it->second;
        if (p.keyframes.empty()) {
          if (at != 0.0) return false;
          p.number = value;
          return true;
        }
        for (core::Keyframe& kf : p.keyframes) {
          if (kf.time == at) {
            kf.value = value;
            return true;
          }
        }
        return false;
      });
}

bool doc_write_key_easing(Doc& d, int layer, const char* name, double at,
                          const char* easing) {
  return doc_mutate_prop(
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
        auto it = props.find(key);
        if (it == props.end() || (!it->second.hasNumeric && !it->second.hasWord))
          return false;
        core::Property& p = it->second;
        const std::string eStr = easing ? easing : "";
        if (p.keyframes.empty()) {
          if (at != 0.0) return false;
          if (p.hasWord && !p.hasNumeric)
            p.keyframes.push_back(make_core_word_keyframe(0.0, p.word, eStr));
          else
            p.keyframes.push_back(make_core_keyframe(0.0, p.number, eStr));
          p.hasExplicitEasing = !eStr.empty();
          return true;
        }
        bool found = false;
        for (core::Keyframe& kf : p.keyframes) {
          if (kf.time == at) {
            kf = kf.isWord ? make_core_word_keyframe(kf.time, kf.word, eStr)
                           : make_core_keyframe(kf.time, kf.value, eStr);
            found = true;
            break;
          }
        }
        if (!found) return false;
        p.hasExplicitEasing = std::any_of(
            p.keyframes.begin(), p.keyframes.end(),
            [](const core::Keyframe& k) { return !k.easing.empty(); });
        return true;
      });
}

bool doc_transform_prop(Doc& d, int layer, const char* name, double scale,
                        double offset, bool insert_if_missing) {
  return doc_mutate_prop(
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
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
  return doc_mutate_prop(
      d, layer, name,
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
      d, layer, name,
      [&](core::PropertyMap& props, const std::string& key) {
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
        if (p.keyframes.empty()) {
          props.erase(it);
        } else {
          p.hasNumeric = std::any_of(
              p.keyframes.begin(), p.keyframes.end(),
              [](const core::Keyframe& k) { return !k.isWord; });
          p.hasWord = std::any_of(
              p.keyframes.begin(), p.keyframes.end(),
              [](const core::Keyframe& k) { return k.isWord; });
          p.isWord = p.hasWord;
          if (!p.hasWord) p.word.clear();
          p.hasExplicitEasing = std::any_of(
              p.keyframes.begin(), p.keyframes.end(),
              [](const core::Keyframe& k) { return !k.easing.empty(); });
        }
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
            for (core::Keyframe& kf : p.keyframes) {
              kf.time = std::max(0.0, pivot + (kf.time - pivot) * scale + offset);
            }
            // If clamping to 0.0 collided multiple earlier keys at the exact
            // same timestamp, keep the last (latest-original) key per timestamp
            // so SQLite PRIMARY KEY (layer, name, at) never conflicts.
            std::stable_sort(p.keyframes.begin(), p.keyframes.end(),
                             [](const core::Keyframe& a, const core::Keyframe& b) {
                               return a.time < b.time;
                             });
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
    if (layer > 0 && !is_held_active(d.held) && d.core.has_live_overlay(layer))
      d.core.clear_live_overlay(layer);
    for (const std::string& pname : touched) {
      if (!flush_property_to_sqlite(d.file, layer, pname,
                                    find_layer_prop(d.core, layer, pname)))
        return false;
    }
    return true;
  });
}

// Stage markers (`mark`) store per-timestamp text labels on layer 0 outside
// core::Property's single-word model, so ripple updates those rows directly
// and reloads layer 0 into d.core.
bool doc_ripple_markers(Doc& d, double in, double out) {
  const double gap = out - in;
  return doc_mutate_core(d, [&] {
    auto run2 = [&](const char* sql, double a, double b) {
      StmtGuard st;
      if (sqlite3_prepare_v2(d.file, sql, -1, &st.st, nullptr) != SQLITE_OK)
        return false;
      sqlite3_bind_double(st.st, 1, a);
      sqlite3_bind_double(st.st, 2, b);
      return sqlite3_step(st.st) == SQLITE_DONE;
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
