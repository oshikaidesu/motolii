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

core::LayerSpace parse_space(const std::string& w, const std::string& kind) {
  if (w == "2d") return core::LayerSpace::Screen2D;
  if (w == "3d") return core::LayerSpace::World3D;
  if (w == "2.5d") return core::LayerSpace::World25D;
  if (kind == "solid") return core::LayerSpace::World3D;
  return core::LayerSpace::World25D;
}

bool is_held_active(const DocHeld& h) {
  return h.active() || !h.tried.empty() || !h.said.empty() || !h.peers.empty();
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
    Interp kind;
    const bool builtin =
        interp_said(easing.empty() ? "Linear" : easing, &kind) == 0;
    core::Keyframe kf;
    kf.time = at;
    kf.value = num;
    kf.easing = easing;
    kf.interpKind = static_cast<uint8_t>(kind.kind);
    for (int i = 0; i < 8; ++i) kf.interpParams[(size_t)i] = kind.p[i];
    if (!builtin) kf.ownEasing = easing;
    prop.keyframes.push_back(std::move(kf));
    if (etype != SQLITE_NULL) prop.hasExplicitEasing = true;
  };

  if (vtype == SQLITE_TEXT) {
    const char* vc = (const char*)sqlite3_column_text(st, 3);
    core::Property& prop = props[name];
    prop.hasWord = true;
    prop.isWord = true;
    prop.word = vc ? vc : "";
    // Preserve numeric fallback for text rows with explicit easing/time
    // metadata (matches legacy SQLite sqlite3_column_double behavior).
    if (etype != SQLITE_NULL || at != 0.0) {
      pushKey(prop, sqlite3_column_double(st, 3));
    }
  } else if (vtype == SQLITE_INTEGER || vtype == SQLITE_FLOAT) {
    core::Property& prop = props[name];
    pushKey(prop, sqlite3_column_double(st, 3));
  }
}

void finalize_layer_props(core::PropertyMap& props) {
  for (auto& [name, prop] : props) {
    if (prop.hasNumeric) {
      if (prop.keyframes.size() == 1 && prop.keyframes[0].time == 0.0 &&
          !prop.hasExplicitEasing) {
        prop.number = prop.keyframes[0].value;
        prop.keyframes.clear();
      } else if (!prop.keyframes.empty()) {
        prop.number = prop.keyframes.front().value;
        if (prop.keyframes.size() > 1) {
          const auto lit = props.find(name + "_loop");
          if (lit != props.end() && lit->second.hasWord)
            prop.loop = lit->second.word;
        }
      }
    }
    prop.isWord = prop.hasWord;
  }
}

double layer_order_value(int lid, const core::PropertyMap& props) {
  double ord = (double)lid;
  const auto oit = props.find("order");
  if (oit == props.end() || !oit->second.hasNumeric) return ord;
  const core::Property& p = oit->second;
  if (p.keyframes.empty()) {
    if (std::isfinite(p.number)) ord = p.number;
    return ord;
  }
  for (const core::Keyframe& kf : p.keyframes) {
    if (kf.time == 0.0) {
      if (std::isfinite(kf.value)) ord = kf.value;
      break;
    }
  }
  return ord;
}

std::vector<int> compute_layer_order(const core::CoreDocument& core,
                                     const DocDagState& state) {
  struct Entry {
    double order;
    int id;
  };
  std::vector<Entry> items;
  items.reserve(core.layers().size());
  for (const auto& [lid, _] : core.layers()) {
    if (lid <= 0) continue;
    const core::Layer* l = doc_core_committed_layer(core, state, lid);
    if (!l) continue;
    const auto kit = l->properties.find("kind");
    if (kit == l->properties.end() || !kit->second.hasWord) continue;
    items.push_back({layer_order_value(lid, l->properties), lid});
  }
  std::sort(items.begin(), items.end(), [](const Entry& a, const Entry& b) {
    return a.order != b.order ? a.order < b.order : a.id < b.id;
  });
  std::vector<int> out;
  out.reserve(items.size());
  for (const Entry& e : items) out.push_back(e.id);
  return out;
}

std::vector<int> collect_held_layers(const DocHeld& h) {
  std::vector<int> out;
  const auto pushUnique = [&](int lid) {
    if (lid <= 0) return;
    if (std::find(out.begin(), out.end(), lid) == out.end()) out.push_back(lid);
  };
  pushUnique(h.layer);
  for (const auto& p : h.peers) pushUnique(p.layer);
  for (const auto& [lid, _] : h.bar_from_start) pushUnique(lid);
  return out;
}

void sync_layer_from_props(Doc& d, int lid, const core::PropertyMap& props,
                           bool countSync) {
  if (lid == 0) {
    d.core.sync_layer(0, "stage", "", 0, core::LayerSpace::World25D, true, 0.0,
                      -1.0, true, {}, props);
    return;
  }

  const auto getWord = [&](std::string_view k,
                           const std::string& def = "") -> std::string {
    const auto it = props.find(k);
    if (it == props.end() || !it->second.hasWord) return def;
    return it->second.word;
  };
  const auto getNum = [&](std::string_view k, double def = 0.0) -> double {
    const auto it = props.find(k);
    if (it == props.end() || !it->second.hasNumeric) return def;
    return it->second.keyframes.empty() ? it->second.number
                                        : it->second.keyframes.front().value;
  };

  const std::string kind = getWord("kind", "shape");
  const std::string name = getWord("name", "");
  const int parent = (int)std::lround(getNum("parent", 0.0));
  const core::LayerSpace space = parse_space(getWord("space"), kind);
  const double defPost = space == core::LayerSpace::Screen2D ? 0.0 : 1.0;
  const bool postProcess = getNum("post_process", defPost) > 0.5;
  const double start = getNum("start", 0.0);
  const double duration = getNum("duration", -1.0);
  const bool visible = getNum("visible", 1.0) > 0.5;

  std::set<std::string> offSet;
  {
    const std::string offWord = getWord("fx_off");
    size_t pos = 0;
    while (pos < offWord.size()) {
      size_t sep = offWord.find(';', pos);
      if (sep == std::string::npos) sep = offWord.size();
      const std::string tok = offWord.substr(pos, sep - pos);
      if (!tok.empty()) offSet.insert(tok);
      pos = sep + 1;
    }
  }

  std::vector<core::EffectStep> effects;
  const std::string fxWord = getWord("fx");
  size_t fxPos = 0;
  size_t fxIdx = 0;
  while (fxPos < fxWord.size()) {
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
    const bool enabled = offSet.find(entry) == offSet.end() &&
                         offSet.find(path) == offSet.end() &&
                         offSet.find(title) == offSet.end();
    effects.push_back({eid, path, enabled, 1});
    ++fxIdx;
  }

  d.core.sync_layer(lid, kind, name, parent, space, postProcess, start,
                    duration, visible, effects, props);
  if (countSync) ++d.dag_state.core_layer_sync_count;
}

void apply_hold_overlay_to_props(const DocHeld& held, int lid,
                                 core::PropertyMap& props) {
  const auto overlayHeld = [&](const std::map<std::string, double>& tried,
                               const std::map<std::string, std::string>& said) {
    for (const auto& [k, v] : tried) {
      core::Property& prop = props[k];
      prop.isWord = false;
      prop.hasWord = false;
      prop.word.clear();
      prop.hasNumeric = true;
      prop.hasExplicitEasing = false;
      prop.loop.clear();
      prop.number = v;
      prop.keyframes.clear();
    }
    for (const auto& [k, w] : said) {
      core::Property& prop = props[k];
      prop.isWord = true;
      prop.hasWord = true;
      prop.word = w;
    }
  };
  if (held.layer == lid) overlayHeld(held.tried, held.said);
  for (const auto& p : held.peers) {
    if (p.layer == lid) overlayHeld(p.tried, p.said);
  }
  if (const auto bit = held.bar_from_start.find(lid);
      bit != held.bar_from_start.end()) {
    core::Property& prop = props["start"];
    prop.isWord = false;
    prop.hasWord = false;
    prop.word.clear();
    prop.hasNumeric = true;
    prop.hasExplicitEasing = false;
    prop.loop.clear();
    prop.number = std::max(0.0, bit->second + held.bar_shift);
    prop.keyframes.clear();
  }
}

}  // namespace

const core::Layer* doc_core_committed_layer(const Doc& d, int layer) {
  return doc_core_committed_layer(d.core, d.dag_state, layer);
}

const core::Property* doc_core_prop(Doc& d, int layer, std::string_view name) {
  doc_core_refresh(d);
  const core::Layer* l = doc_core_committed_layer(d.core, d.dag_state, layer);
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

  d.dag_state.pre_hold_layers.clear();
  d.dag_state.synced_had_hold = false;
  d.dag_state.synced_held_layers.clear();

  struct OrderEntry {
    double order;
    int id;
  };
  std::vector<OrderEntry> laidItems;
  std::vector<int> presentLayers;
  std::string stageBg = "000000";

  int curLid = -1;
  core::PropertyMap curProps;
  auto flushLayer = [&]() {
    if (curLid < 0) return;
    finalize_layer_props(curProps);
    presentLayers.push_back(curLid);
    if (curLid == 0) {
      if (const auto bg = curProps.find("background");
          bg != curProps.end() && bg->second.hasWord)
        stageBg = bg->second.word;
      sync_layer_from_props(d, 0, curProps, false);
    } else {
      const auto kit = curProps.find("kind");
      if (kit != curProps.end() && kit->second.hasWord)
        laidItems.push_back({layer_order_value(curLid, curProps), curLid});
      sync_layer_from_props(d, curLid, curProps, true);
    }
    curProps.clear();
  };

  sqlite3_stmt* st = nullptr;
  const char* sql =
      "select layer, name, at, value, easing from keyframe "
      "order by layer, name, at";
  if (sqlite3_prepare_v2(d.file, sql, -1, &st, nullptr) == SQLITE_OK) {
    while (sqlite3_step(st) == SQLITE_ROW) {
      const int lid = sqlite3_column_int(st, 0);
      if (lid != curLid) {
        flushLayer();
        curLid = lid;
      }
      ingest_row_into_props(st, curProps);
    }
  }
  sqlite3_finalize(st);
  flushLayer();

  if (d.core.settings().background != stageBg) {
    d.core.settings().background = stageBg;
    ++d.core.settings().version;
  }

  std::sort(laidItems.begin(), laidItems.end(),
            [](const OrderEntry& a, const OrderEntry& b) {
              return a.order != b.order ? a.order < b.order : a.id < b.id;
            });
  std::vector<int> order;
  order.reserve(laidItems.size());
  for (const OrderEntry& e : laidItems) order.push_back(e.id);
  d.core.sync_order_and_prune(order, &presentLayers);

  std::unordered_map<std::string, std::string> easings;
  sqlite3_stmt* est = nullptr;
  if (sqlite3_prepare_v2(d.file, "select name, expression from easing", -1,
                         &est, nullptr) == SQLITE_OK) {
    while (sqlite3_step(est) == SQLITE_ROW) {
      const char* n = (const char*)sqlite3_column_text(est, 0);
      const char* e = (const char*)sqlite3_column_text(est, 1);
      if (n) easings[n] = e ? e : "";
    }
  }
  sqlite3_finalize(est);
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
  d.dag_state.pre_hold_layers.erase(layer);

  core::PropertyMap curProps;
  sqlite3_stmt* st = nullptr;
  const char* sql =
      "select layer, name, at, value, easing from keyframe "
      "where layer = ? order by name, at";
  if (sqlite3_prepare_v2(d.file, sql, -1, &st, nullptr) == SQLITE_OK) {
    sqlite3_bind_int(st, 1, layer);
    while (sqlite3_step(st) == SQLITE_ROW) ingest_row_into_props(st, curProps);
  }
  sqlite3_finalize(st);
  finalize_layer_props(curProps);

  if (layer == 0) {
    std::string stageBg = "000000";
    if (curProps.empty()) {
      d.core.erase_layer_entry(0);
    } else {
      if (const auto bg = curProps.find("background");
          bg != curProps.end() && bg->second.hasWord)
        stageBg = bg->second.word;
      sync_layer_from_props(d, 0, curProps, false);
    }
    if (d.core.settings().background != stageBg) {
      d.core.settings().background = stageBg;
      ++d.core.settings().version;
    }
  } else {
    if (curProps.empty()) {
      d.core.erase_layer_entry(layer);
    } else {
      sync_layer_from_props(d, layer, curProps, true);
      d.core.set_layer_order(compute_layer_order(d.core, d.dag_state));
    }
  }
  d.dag_state.sqlite_changes = sqlite3_total_changes(d.file);
  d.dag_state.derived_cache_revision = d.core.revision();
}

void doc_core_invalidate(Doc& d) { d.dag_state.sqlite_changes = -1; }

void doc_core_sync(Doc& d, double now, int selectedLayer) {
  doc_core_refresh(d);

  const bool heldNow = is_held_active(d.held);
  const std::vector<int> curHeld =
      heldNow ? collect_held_layers(d.held) : std::vector<int>{};

  if (heldNow || d.dag_state.synced_had_hold) {
    // Live drag / release fast path: overlay or restore only the held layers
    // directly in `d.core` with zero SQLite queries and zero untouched work.
    std::vector<int> touched = curHeld;
    for (int lid : d.dag_state.synced_held_layers)
      if (std::find(touched.begin(), touched.end(), lid) == touched.end())
        touched.push_back(lid);
    for (int lid : touched) {
      if (!d.core.has_layer(lid)) continue;
      const bool nowHeld =
          std::find(curHeld.begin(), curHeld.end(), lid) != curHeld.end();
      if (nowHeld) {
        auto [it, inserted] =
            d.dag_state.pre_hold_layers.try_emplace(lid, *d.core.layer(lid));
        (void)inserted;
        core::PropertyMap props = it->second.properties;
        apply_hold_overlay_to_props(d.held, lid, props);
        sync_layer_from_props(d, lid, props, true);
      } else {
        auto it = d.dag_state.pre_hold_layers.find(lid);
        if (it != d.dag_state.pre_hold_layers.end()) {
          const core::Layer& orig = it->second;
          d.core.sync_layer(lid, orig.kind, orig.name, orig.parent, orig.space,
                            orig.postProcess, orig.start, orig.duration,
                            orig.visible, orig.effects, orig.properties);
          ++d.dag_state.core_layer_sync_count;
          d.dag_state.pre_hold_layers.erase(it);
        }
      }
    }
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

  const std::vector<uint32_t> boards =
      core::sync_document_dag(d.dag, d.core, now, selectedLayer, hooks);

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

bool doc_save_core_sqlite(Doc& d, const std::string& path, std::string* error) {
  doc_core_sync(d, d.stage ? d.stage->now : 0.0, d.held.layer);
  return d.core.save_sqlite(path, error);
}

namespace {

struct StmtGuard {
  sqlite3_stmt* st = nullptr;
  ~StmtGuard() { sqlite3_finalize(st); }
};

core::Keyframe make_core_keyframe(double at, double val,
                                  const std::string& easing) {
  Interp kind;
  const bool builtin =
      interp_said(easing.empty() ? "Linear" : easing, &kind) == 0;
  core::Keyframe kf;
  kf.time = at;
  kf.value = val;
  kf.easing = easing;
  kf.interpKind = static_cast<uint8_t>(kind.kind);
  for (int i = 0; i < 8; ++i) kf.interpParams[(size_t)i] = kind.p[i];
  if (!builtin) kf.ownEasing = easing;
  return kf;
}

void restore_held_layer_before_write(Doc& d, int layer) {
  auto it = d.dag_state.pre_hold_layers.find(layer);
  if (it == d.dag_state.pre_hold_layers.end()) return;
  const core::Layer& orig = it->second;
  d.core.sync_layer(layer, orig.kind, orig.name, orig.parent, orig.space,
                    orig.postProcess, orig.start, orig.duration, orig.visible,
                    orig.effects, orig.properties);
  d.dag_state.pre_hold_layers.erase(it);
}

core::PropertyMap copy_committed_props(Doc& d, int layer) {
  restore_held_layer_before_write(d, layer);
  const core::Layer* l = d.core.layer(layer);
  return l ? l->properties : core::PropertyMap{};
}

void commit_layer_props(Doc& d, int layer, core::PropertyMap& props,
                        bool update_order) {
  for (auto& [pname, prop] : props) {
    prop.loop.clear();
    if (prop.hasNumeric) {
      if (prop.keyframes.size() == 1 && prop.keyframes[0].time == 0.0 &&
          !prop.hasExplicitEasing) {
        prop.number = prop.keyframes[0].value;
        prop.keyframes.clear();
      } else if (!prop.keyframes.empty()) {
        std::sort(prop.keyframes.begin(), prop.keyframes.end(),
                  [](const core::Keyframe& a, const core::Keyframe& b) {
                    return a.time < b.time;
                  });
        prop.number = prop.keyframes.front().value;
        if (prop.keyframes.size() > 1) {
          const auto lit = props.find(pname + "_loop");
          if (lit != props.end() && lit->second.hasWord)
            prop.loop = lit->second.word;
        }
      }
    }
    prop.isWord = prop.hasWord;
  }

  if (layer == 0) {
    std::string stageBg = "000000";
    if (props.empty()) {
      d.core.erase_layer_entry(0);
    } else {
      if (const auto bg = props.find("background");
          bg != props.end() && bg->second.hasWord)
        stageBg = bg->second.word;
      sync_layer_from_props(d, 0, props, false);
    }
    if (d.core.settings().background != stageBg) {
      d.core.settings().background = stageBg;
      ++d.core.settings().version;
    }
    return;
  }

  if (props.empty()) {
    d.core.erase_layer_entry(layer);
    return;
  }
  sync_layer_from_props(d, layer, props, false);
  if (update_order) {
    d.core.set_layer_order(compute_layer_order(d.core, d.dag_state));
  }
}

void apply_key_upsert(core::Property& p, double at, double value,
                      const char* explicit_easing, bool replace_stayed) {
  if (replace_stayed) p = core::Property{};
  if (p.hasNumeric && p.keyframes.empty()) {
    p.keyframes.push_back(make_core_keyframe(0.0, p.number, ""));
  }
  const bool newHasEasing = (explicit_easing != nullptr || at == 0.0);
  const std::string newEasing =
      explicit_easing ? std::string(explicit_easing)
                      : (at == 0.0 ? std::string("Linear") : std::string());
  bool found = false;
  for (core::Keyframe& kf : p.keyframes) {
    if (kf.time == at) {
      kf.value = value;
      if (kf.easing.empty() && newHasEasing) {
        kf = make_core_keyframe(at, value, newEasing);
        p.hasExplicitEasing = true;
      }
      found = true;
      break;
    }
  }
  if (!found) {
    p.keyframes.push_back(make_core_keyframe(at, value, newEasing));
    if (newHasEasing) p.hasExplicitEasing = true;
  }
  p.hasNumeric = true;
  if (p.hasWord && at == 0.0) {
    p.hasWord = false;
    p.isWord = false;
    p.word.clear();
  }
}

template <typename SqlFn, typename CoreFn>
bool doc_write_tx(Doc& d, bool later, SqlFn&& run_sql, CoreFn&& apply_core) {
  if (!d.file) return false;
  const bool was_outermost = (d.act.depth == 0);
  const bool core_was_synced =
      (d.dag_state.sqlite_changes == sqlite3_total_changes(d.file));

  doc_act(d);
  bool ok = d.act.ok;
  if (ok && d.video_export.writing) {
    ok = false;
    d.error =
        "the document is being written as a film: it is not "
        "changed until that is done";
  }
  if (ok) {
    ok = run_sql();
    if (!ok && d.error.empty()) d.error = sqlite3_errmsg(d.file);
  }
  if (ok) {
    d.act.unmatched = true;
    if (core_was_synced) {
      apply_core();
      doc_clear_derived_caches(d);
      d.place_cache.halves.clear();
      d.place_cache.talls.clear();
      d.place_cache.placing.clear();
      d.dag_state.sqlite_changes = sqlite3_total_changes(d.file);
      d.dag_state.derived_cache_revision = d.core.revision();
    } else if (!later && !d.act.together && d.act.depth > 1) {
      doc_forget(d);
    }
  } else {
    d.act.ok = false;
  }

  const bool committed = doc_acted(d) && ok;
  if (committed && was_outermost && core_was_synced) {
    // Keep sqlite_changes synced past undo_step/history_step inserts so
    // subsequent reads never trigger a redundant full SQLite scan.
    d.dag_state.sqlite_changes = sqlite3_total_changes(d.file);
    d.dag_state.derived_cache_revision = d.core.revision();
  }
  return committed;
}

}  // namespace

int doc_create_layer(Doc& d) {
  int made = 0;
  const bool ok = doc_write_tx(
      d, false,
      [&] {
        if (sqlite3_exec(d.file, "INSERT INTO layer DEFAULT VALUES", nullptr,
                         nullptr, nullptr) != SQLITE_OK)
          return false;
        made = (int)sqlite3_last_insert_rowid(d.file);
        return made > 0;
      },
      [] {});
  return ok ? made : 0;
}

int doc_duplicate_layer(Doc& d, int src_layer) {
  int made = 0;
  const bool ok = doc_write_tx(
      d, false,
      [&] {
        if (sqlite3_exec(d.file, "INSERT INTO layer DEFAULT VALUES", nullptr,
                         nullptr, nullptr) != SQLITE_OK)
          return false;
        made = (int)sqlite3_last_insert_rowid(d.file);
        if (made <= 0) return false;
        StmtGuard st;
        if (sqlite3_prepare_v2(
                d.file,
                "INSERT INTO keyframe(layer, name, at, value, easing) "
                "SELECT ?, name, at, value, easing FROM keyframe WHERE layer = ?",
                -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(st.st, 1, made);
        sqlite3_bind_int(st.st, 2, src_layer);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] {
        const core::Layer* src = doc_core_committed_layer(d, src_layer);
        if (!src || src->properties.empty()) return;
        core::PropertyMap copy = src->properties;
        commit_layer_props(d, made, copy, true);
      });
  return ok ? made : 0;
}

bool doc_erase_layer(Doc& d, int layer, bool later) {
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(d.file, "DELETE FROM keyframe WHERE layer = ?",
                               -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(st.st, 1, layer);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] {
        d.dag_state.pre_hold_layers.erase(layer);
        d.core.erase_layer_entry(layer);
        if (layer == 0 && d.core.settings().background != "000000") {
          d.core.settings().background = "000000";
          ++d.core.settings().version;
        }
      });
}

bool doc_write_word(Doc& d, int layer, const char* name, const char* word,
                    bool later) {
  if (!name || !*name) return false;
  const char* w = word ? word : "";
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(
                d.file,
                "INSERT INTO keyframe(layer, name, at, value) VALUES(?, ?, 0.0, ?) "
                "ON CONFLICT(layer, name, at) DO UPDATE SET value = excluded.value",
                -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(st.st, 1, layer);
        sqlite3_bind_text(st.st, 2, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st.st, 3, w, -1, SQLITE_TRANSIENT);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        core::Property& p = props[name];
        p.hasWord = true;
        p.isWord = true;
        p.word = w;
        if (p.hasNumeric && p.keyframes.empty() && !p.hasExplicitEasing) {
          p.hasNumeric = false;
          p.number = 0.0;
        } else if (p.hasNumeric && !p.keyframes.empty()) {
          p.keyframes.erase(
              std::remove_if(p.keyframes.begin(), p.keyframes.end(),
                             [](const core::Keyframe& kf) {
                               return kf.time == 0.0 && kf.easing.empty();
                             }),
              p.keyframes.end());
          if (p.keyframes.empty()) {
            p.hasNumeric = false;
            p.number = 0.0;
            p.hasExplicitEasing = false;
            p.loop.clear();
          }
        }
        const bool orderAffected = (layer > 0 && std::string_view(name) == "kind");
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_write_number(Doc& d, int layer, const char* name, double value,
                      bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        {
          StmtGuard del;
          if (sqlite3_prepare_v2(
                  d.file,
                  "DELETE FROM keyframe WHERE layer = ? AND name = ? AND at <> 0",
                  -1, &del.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_int(del.st, 1, layer);
          sqlite3_bind_text(del.st, 2, name, -1, SQLITE_TRANSIENT);
          if (sqlite3_step(del.st) != SQLITE_DONE) return false;
        }
        StmtGuard ins;
        if (sqlite3_prepare_v2(
                d.file,
                "INSERT INTO keyframe(layer, name, at, value) VALUES(?, ?, 0.0, ?) "
                "ON CONFLICT(layer, name, at) DO UPDATE SET "
                "value = excluded.value, easing = NULL",
                -1, &ins.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(ins.st, 1, layer);
        sqlite3_bind_text(ins.st, 2, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_double(ins.st, 3, value);
        return sqlite3_step(ins.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        core::Property& p = props[name];
        p.isWord = false;
        p.hasWord = false;
        p.word.clear();
        p.hasNumeric = true;
        p.hasExplicitEasing = false;
        p.loop.clear();
        p.number = value;
        p.keyframes.clear();
        const bool orderAffected = (layer > 0 && std::string_view(name) == "order");
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_write_key(Doc& d, int layer, const char* name, double at, double value,
                   const char* explicit_easing, bool replace_stayed,
                   bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        if (replace_stayed) {
          StmtGuard del;
          if (sqlite3_prepare_v2(
                  d.file, "DELETE FROM keyframe WHERE layer = ? AND name = ?",
                  -1, &del.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_int(del.st, 1, layer);
          sqlite3_bind_text(del.st, 2, name, -1, SQLITE_TRANSIENT);
          if (sqlite3_step(del.st) != SQLITE_DONE) return false;
        }
        StmtGuard ins;
        if (sqlite3_prepare_v2(
                d.file,
                "INSERT INTO keyframe(layer, name, at, value, easing) "
                "VALUES(?, ?, ?, ?, ?) "
                "ON CONFLICT(layer, name, at) DO UPDATE SET "
                "value = excluded.value, easing = coalesce(easing, excluded.easing)",
                -1, &ins.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(ins.st, 1, layer);
        sqlite3_bind_text(ins.st, 2, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_double(ins.st, 3, at);
        sqlite3_bind_double(ins.st, 4, value);
        if (explicit_easing)
          sqlite3_bind_text(ins.st, 5, explicit_easing, -1, SQLITE_TRANSIENT);
        else if (at == 0.0)
          sqlite3_bind_text(ins.st, 5, "Linear", -1, SQLITE_STATIC);
        else
          sqlite3_bind_null(ins.st, 5);
        return sqlite3_step(ins.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        apply_key_upsert(props[name], at, value, explicit_easing,
                         replace_stayed);
        const bool orderAffected = (layer > 0 && std::string_view(name) == "order");
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_write_keys_batch(Doc& d, int layer, const char* name, int n,
                          const double* at, const double* value,
                          const char* easing, bool replace_stayed) {
  if (!name || !*name) return false;
  if (n <= 0) return true;
  return doc_write_tx(
      d, true,
      [&] {
        if (replace_stayed) {
          StmtGuard del;
          if (sqlite3_prepare_v2(
                  d.file, "DELETE FROM keyframe WHERE layer = ? AND name = ?",
                  -1, &del.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_int(del.st, 1, layer);
          sqlite3_bind_text(del.st, 2, name, -1, SQLITE_TRANSIENT);
          if (sqlite3_step(del.st) != SQLITE_DONE) return false;
        }
        StmtGuard ins;
        if (sqlite3_prepare_v2(
                d.file,
                "INSERT INTO keyframe(layer, name, at, value, easing) "
                "VALUES(?, ?, ?, ?, ?) "
                "ON CONFLICT(layer, name, at) DO UPDATE SET "
                "value = excluded.value, easing = coalesce(easing, excluded.easing)",
                -1, &ins.st, nullptr) != SQLITE_OK)
          return false;
        for (int i = 0; i < n; ++i) {
          sqlite3_reset(ins.st);
          sqlite3_bind_int(ins.st, 1, layer);
          sqlite3_bind_text(ins.st, 2, name, -1, SQLITE_STATIC);
          sqlite3_bind_double(ins.st, 3, at[i]);
          sqlite3_bind_double(ins.st, 4, value[i]);
          if (easing)
            sqlite3_bind_text(ins.st, 5, easing, -1, SQLITE_STATIC);
          else if (at[i] == 0.0)
            sqlite3_bind_text(ins.st, 5, "Linear", -1, SQLITE_STATIC);
          else
            sqlite3_bind_null(ins.st, 5);
          if (sqlite3_step(ins.st) != SQLITE_DONE) return false;
        }
        return true;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        core::Property& p = props[name];
        for (int i = 0; i < n; ++i) {
          apply_key_upsert(p, at[i], value[i], easing,
                           replace_stayed && i == 0);
        }
        const bool orderAffected = (layer > 0 && std::string_view(name) == "order");
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_write_key_value(Doc& d, int layer, const char* name, double at,
                         double value, bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(
                d.file,
                "UPDATE keyframe SET value = ? WHERE layer = ? AND name = ? AND at = ?",
                -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_double(st.st, 1, value);
        sqlite3_bind_int(st.st, 2, layer);
        sqlite3_bind_text(st.st, 3, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_double(st.st, 4, at);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        auto it = props.find(name);
        if (it == props.end() || !it->second.hasNumeric) return;
        core::Property& p = it->second;
        if (p.keyframes.empty()) {
          if (at == 0.0) p.number = value;
        } else {
          for (core::Keyframe& kf : p.keyframes) {
            if (kf.time == at) {
              kf.value = value;
              break;
            }
          }
        }
        const bool orderAffected = (layer > 0 && std::string_view(name) == "order");
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_write_key_easing(Doc& d, int layer, const char* name, double at,
                          const char* easing, bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(
                d.file,
                "UPDATE keyframe SET easing = ? WHERE layer = ? AND name = ? AND at = ?",
                -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        if (easing)
          sqlite3_bind_text(st.st, 1, easing, -1, SQLITE_TRANSIENT);
        else
          sqlite3_bind_null(st.st, 1);
        sqlite3_bind_int(st.st, 2, layer);
        sqlite3_bind_text(st.st, 3, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_double(st.st, 4, at);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        auto it = props.find(name);
        if (it == props.end() || !it->second.hasNumeric) return;
        core::Property& p = it->second;
        const std::string eStr = easing ? easing : "";
        if (p.keyframes.empty()) {
          if (at == 0.0) {
            p.keyframes.push_back(make_core_keyframe(0.0, p.number, eStr));
            p.hasExplicitEasing = (easing != nullptr);
          }
        } else {
          for (core::Keyframe& kf : p.keyframes) {
            if (kf.time == at) {
              kf = make_core_keyframe(kf.time, kf.value, eStr);
              break;
            }
          }
          p.hasExplicitEasing =
              (easing != nullptr) ||
              std::any_of(p.keyframes.begin(), p.keyframes.end(),
                          [](const core::Keyframe& k) { return !k.easing.empty(); });
        }
        commit_layer_props(d, layer, props, false);
      });
}

bool doc_transform_prop(Doc& d, int layer, const char* name, double scale,
                        double offset, bool insert_if_missing, bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        {
          StmtGuard upd;
          if (sqlite3_prepare_v2(
                  d.file,
                  "UPDATE keyframe SET value = value * ? + ? "
                  "WHERE layer = ? AND name = ?",
                  -1, &upd.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_double(upd.st, 1, scale);
          sqlite3_bind_double(upd.st, 2, offset);
          sqlite3_bind_int(upd.st, 3, layer);
          sqlite3_bind_text(upd.st, 4, name, -1, SQLITE_TRANSIENT);
          if (sqlite3_step(upd.st) != SQLITE_DONE) return false;
        }
        if (insert_if_missing && sqlite3_changes(d.file) == 0) {
          StmtGuard ins;
          if (sqlite3_prepare_v2(
                  d.file,
                  "INSERT INTO keyframe(layer, name, at, value) "
                  "VALUES(?, ?, 0.0, ?)",
                  -1, &ins.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_int(ins.st, 1, layer);
          sqlite3_bind_text(ins.st, 2, name, -1, SQLITE_TRANSIENT);
          sqlite3_bind_double(ins.st, 3, offset);
          if (sqlite3_step(ins.st) != SQLITE_DONE) return false;
        }
        return true;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        auto it = props.find(name);
        if (it != props.end() && it->second.hasNumeric) {
          core::Property& p = it->second;
          if (p.keyframes.empty()) {
            p.number = p.number * scale + offset;
          } else {
            for (core::Keyframe& kf : p.keyframes)
              kf.value = kf.value * scale + offset;
          }
        } else if (insert_if_missing && it == props.end()) {
          core::Property& p = props[name];
          p.hasNumeric = true;
          p.number = offset;
        } else {
          return;
        }
        const bool orderAffected = (layer > 0 && std::string_view(name) == "order");
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_erase_prop(Doc& d, int layer, const char* name, bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(
                d.file, "DELETE FROM keyframe WHERE layer = ? AND name = ?",
                -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(st.st, 1, layer);
        sqlite3_bind_text(st.st, 2, name, -1, SQLITE_TRANSIENT);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        if (props.erase(std::string(name)) == 0) return;
        const std::string_view sv(name);
        const bool orderAffected = (layer > 0 && (sv == "kind" || sv == "order"));
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_erase_key(Doc& d, int layer, const char* name, double at, bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(
                d.file,
                "DELETE FROM keyframe WHERE layer = ? AND name = ? AND at = ?",
                -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(st.st, 1, layer);
        sqlite3_bind_text(st.st, 2, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_double(st.st, 3, at);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        auto it = props.find(name);
        if (it == props.end() || !it->second.hasNumeric) return;
        core::Property& p = it->second;
        if (p.keyframes.empty()) {
          if (at != 0.0) return;
          p.hasNumeric = false;
          p.number = 0.0;
          p.hasExplicitEasing = false;
          p.loop.clear();
          if (!p.hasWord) props.erase(it);
        } else {
          const size_t before = p.keyframes.size();
          p.keyframes.erase(
              std::remove_if(p.keyframes.begin(), p.keyframes.end(),
                             [&](const core::Keyframe& k) { return k.time == at; }),
              p.keyframes.end());
          if (p.keyframes.size() == before) return;
          if (p.keyframes.empty()) {
            p.hasNumeric = false;
            p.number = 0.0;
            p.hasExplicitEasing = false;
            p.loop.clear();
            if (!p.hasWord) props.erase(it);
          } else {
            p.hasExplicitEasing = std::any_of(
                p.keyframes.begin(), p.keyframes.end(),
                [](const core::Keyframe& k) { return !k.easing.empty(); });
          }
        }
        const bool orderAffected = (layer > 0 && std::string_view(name) == "order");
        commit_layer_props(d, layer, props, orderAffected);
      });
}

bool doc_write_easing(Doc& d, const char* name, const char* expression,
                      bool later) {
  if (!name || !*name) return false;
  const char* expr = expression ? expression : "";
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(
                d.file,
                "INSERT INTO easing(name, expression) VALUES(?, ?) "
                "ON CONFLICT(name) DO UPDATE SET expression = excluded.expression",
                -1, &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_text(st.st, 1, name, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st.st, 2, expr, -1, SQLITE_TRANSIENT);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] { d.core.set_easing(name, expr); });
}

bool doc_erase_easing(Doc& d, const char* name, bool later) {
  if (!name || !*name) return false;
  return doc_write_tx(
      d, later,
      [&] {
        StmtGuard st;
        if (sqlite3_prepare_v2(d.file, "DELETE FROM easing WHERE name = ?", -1,
                               &st.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_text(st.st, 1, name, -1, SQLITE_TRANSIENT);
        return sqlite3_step(st.st) == SQLITE_DONE;
      },
      [&] { d.core.remove_easing(name); });
}

bool doc_retime_layer_keys(Doc& d, int layer, double pivot, double scale,
                           double offset, bool later) {
  if (scale == 1.0 && offset == 0.0) return true;
  return doc_write_tx(
      d, later,
      [&] {
        {
          StmtGuard shift;
          if (sqlite3_prepare_v2(
                  d.file,
                  "UPDATE keyframe "
                  "SET at = 1e7 + ?1 + (at - ?1) * ?2 + ?3 "
                  "WHERE layer = ?4 AND name IN ("
                  "  SELECT name FROM keyframe WHERE layer = ?4 "
                  "  GROUP BY name "
                  "  HAVING count(*) > 1 OR max(at) <> 0 OR max(easing) IS NOT NULL"
                  ")",
                  -1, &shift.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_double(shift.st, 1, pivot);
          sqlite3_bind_double(shift.st, 2, scale);
          sqlite3_bind_double(shift.st, 3, offset);
          sqlite3_bind_int(shift.st, 4, layer);
          if (sqlite3_step(shift.st) != SQLITE_DONE) return false;
        }
        StmtGuard back;
        if (sqlite3_prepare_v2(
                d.file,
                "UPDATE keyframe SET at = at - 1e7 "
                "WHERE layer = ? AND at >= 5e6",
                -1, &back.st, nullptr) != SQLITE_OK)
          return false;
        sqlite3_bind_int(back.st, 1, layer);
        return sqlite3_step(back.st) == SQLITE_DONE;
      },
      [&] {
        core::PropertyMap props = copy_committed_props(d, layer);
        bool any = false;
        for (auto& [pname, p] : props) {
          if (!p.is_keyed()) continue;
          for (core::Keyframe& kf : p.keyframes) {
            kf.time = (1e7 + pivot + (kf.time - pivot) * scale + offset) - 1e7;
          }
          any = true;
        }
        if (any) commit_layer_props(d, layer, props, false);
      });
}

bool doc_ripple_markers(Doc& d, double in, double out) {
  const double gap = out - in;
  return doc_write_tx(
      d, false,
      [&] {
        {
          StmtGuard del;
          if (sqlite3_prepare_v2(
                  d.file,
                  "DELETE FROM keyframe WHERE layer = 0 AND "
                  "name IN ('mark', 'mark_colour') AND at >= ? AND at < ?",
                  -1, &del.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_double(del.st, 1, in - 1e-9);
          sqlite3_bind_double(del.st, 2, out - 1e-9);
          if (sqlite3_step(del.st) != SQLITE_DONE) return false;
        }
        {
          StmtGuard shift;
          if (sqlite3_prepare_v2(
                  d.file,
                  "UPDATE keyframe SET at = at + ? WHERE layer = 0 AND "
                  "name IN ('mark', 'mark_colour') AND at >= ?",
                  -1, &shift.st, nullptr) != SQLITE_OK)
            return false;
          sqlite3_bind_double(shift.st, 1, 1e7 - gap);
          sqlite3_bind_double(shift.st, 2, out - 1e-9);
          if (sqlite3_step(shift.st) != SQLITE_DONE) return false;
        }
        StmtGuard back;
        if (sqlite3_prepare_v2(
                d.file,
                "UPDATE keyframe SET at = at - 1e7 WHERE layer = 0 AND "
                "name IN ('mark', 'mark_colour') AND at >= 5e6",
                -1, &back.st, nullptr) != SQLITE_OK)
          return false;
        return sqlite3_step(back.st) == SQLITE_DONE;
      },
      [&] { doc_core_reload_layer(d, 0); });
}

}  // namespace motolii
