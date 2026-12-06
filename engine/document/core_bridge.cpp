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

}  // namespace motolii
