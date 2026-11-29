// Single in-memory read store (DocMemStore) + CoreDocument / DagGraph sync.
#include "document/core_bridge.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <utility>
#include <vector>

#include "document/document.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/value_at.h"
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

void ingest_keyframe_row(sqlite3_stmt* st, DocMemStore& store) {
  const int lid = sqlite3_column_int(st, 0);
  const char* nc = (const char*)sqlite3_column_text(st, 1);
  if (!nc) return;
  const std::string name = nc;
  const double at = sqlite3_column_double(st, 2);
  const int vtype = sqlite3_column_type(st, 3);
  const int etype = sqlite3_column_type(st, 4);
  const char* ec =
      etype == SQLITE_NULL ? nullptr : (const char*)sqlite3_column_text(st, 4);
  const std::string easing = ec ? ec : "";

  auto& prop = store.raw_props[lid][name];
  if (vtype == SQLITE_TEXT) {
    const char* vc = (const char*)sqlite3_column_text(st, 3);
    const std::string text = vc ? vc : "";
    store.words[lid][name] = text;
    prop.isWord = true;
    prop.word = text;
    // Preserve numeric fallback for text rows with explicit easing/time metadata
    // if queried via doc_keys_of (matches legacy SQLite column_double behavior).
    if (etype != SQLITE_NULL || at != 0.0) {
      auto& k = store.keys[lid][name];
      k.at.push_back(at);
      k.value.push_back(sqlite3_column_double(st, 3));
      Interp kind;
      const bool builtin =
          interp_said(easing.empty() ? "Linear" : easing, &kind) == 0;
      k.interp.push_back(kind);
      k.own.push_back(builtin ? "" : easing);
      if (etype != SQLITE_NULL) k.has_explicit_easing = true;
    }
  } else if (vtype == SQLITE_INTEGER || vtype == SQLITE_FLOAT) {
    const double num = sqlite3_column_double(st, 3);
    auto& k = store.keys[lid][name];
    k.at.push_back(at);
    k.value.push_back(num);
    Interp kind;
    const bool builtin =
        interp_said(easing.empty() ? "Linear" : easing, &kind) == 0;
    k.interp.push_back(kind);
    k.own.push_back(builtin ? "" : easing);
    if (etype != SQLITE_NULL) k.has_explicit_easing = true;

    if (prop.keyframes.empty() && !prop.isWord && at == 0.0 && easing.empty()) {
      prop.number = num;
    } else {
      if (prop.keyframes.empty() && prop.number != 0.0) {
        prop.keyframes.push_back({0.0, prop.number, ""});
      }
      prop.keyframes.push_back({at, num, easing});
    }
  }
}

void attach_loop_modes(DocMemStore& store, int lid) {
  auto kit = store.keys.find(lid);
  if (kit == store.keys.end()) return;
  auto wit = store.words.find(lid);
  if (wit == store.words.end()) return;
  for (auto& [name, k] : kit->second) {
    if (k.at.size() > 1) {
      auto lit = wit->second.find(name + "_loop");
      if (lit != wit->second.end()) k.loop = lit->second;
    }
  }
}

void rebuild_laid_order(DocMemStore& store) {
  struct Entry {
    double order;
    int id;
  };
  std::vector<Entry> items;
  items.reserve(store.words.size());
  for (const auto& [lid, wmap] : store.words) {
    if (lid <= 0) continue;
    if (wmap.find("kind") == wmap.end()) continue;
    double ord = (double)lid;
    if (const auto kit = store.keys.find(lid); kit != store.keys.end()) {
      if (const auto oit = kit->second.find("order"); oit != kit->second.end()) {
        for (size_t i = 0; i < oit->second.at.size(); ++i) {
          if (oit->second.at[i] == 0.0) {
            ord = oit->second.value[i];
            break;
          }
        }
      }
    }
    items.push_back({ord, lid});
  }
  std::sort(items.begin(), items.end(), [](const Entry& a, const Entry& b) {
    return a.order != b.order ? a.order < b.order : a.id < b.id;
  });
  store.laid.clear();
  store.laid.reserve(items.size());
  for (const auto& e : items) store.laid.push_back(e.id);
}

void sync_core_from_mem_store(Doc& d) {
  const DocMemStore& store = d.dag_state.store;
  if (d.core.settings().background != store.stage_bg) {
    d.core.settings().background = store.stage_bg;
    ++d.core.settings().version;
  }

  // Copy per-layer props only when an active drag overlay mutates them;
  // untouched layers reference store.raw_props directly with zero SQLite reads.
  const auto overlayHeld =
      [&](int lid, const std::map<std::string, double>& tried,
          const std::map<std::string, std::string>& said,
          std::map<std::string, core::Property>& out) {
        if (lid <= 0) return;
        for (const auto& [k, v] : tried) {
          auto& prop = out[k];
          prop.isWord = false;
          prop.number = v;
          prop.keyframes.clear();
        }
        for (const auto& [k, w] : said) {
          auto& prop = out[k];
          prop.isWord = true;
          prop.word = w;
        }
      };

  static const std::map<std::string, core::Property> kEmptyProps;
  for (int lid : store.laid) {
    const auto rit = store.raw_props.find(lid);
    const std::map<std::string, core::Property>* baseProps =
        rit != store.raw_props.end() ? &rit->second : &kEmptyProps;

    std::map<std::string, core::Property> overlaid;
    const std::map<std::string, core::Property>* propsPtr = baseProps;
    const bool hasHold = d.held.touches(lid);
    if (hasHold) {
      overlaid = *baseProps;
      if (d.held.layer == lid)
        overlayHeld(lid, d.held.tried, d.held.said, overlaid);
      for (const auto& p : d.held.peers) {
        if (p.layer == lid) overlayHeld(lid, p.tried, p.said, overlaid);
      }
      if (const auto bit = d.held.bar_from_start.find(lid);
          bit != d.held.bar_from_start.end()) {
        auto& prop = overlaid["start"];
        prop.isWord = false;
        prop.number = std::max(0.0, bit->second + d.held.bar_shift);
        prop.keyframes.clear();
      }
      propsPtr = &overlaid;
    }

    const auto& props = *propsPtr;
    const auto getWord = [&](const char* k,
                             const std::string& def = "") -> std::string {
      const auto it = props.find(k);
      if (it == props.end() || !it->second.isWord) return def;
      return it->second.word;
    };
    const auto getNum = [&](const char* k, double def = 0.0) -> double {
      const auto it = props.find(k);
      if (it == props.end() || it->second.isWord) return def;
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
      const bool enabled = offSet.find(entry) == offSet.end() &&
                           offSet.find(path) == offSet.end();
      effects.push_back({eid, path, enabled, 1});
      ++fxIdx;
    }

    d.core.sync_layer(lid, kind, name, parent, space, postProcess, start,
                      duration, visible, effects, props);
  }
  d.core.sync_order_and_prune(store.laid);
}

}  // namespace

void doc_core_refresh_store(Doc& d) {
  if (!d.file) return;
  const int changes = sqlite3_total_changes(d.file);
  DocMemStore& store = d.dag_state.store;
  if (store.sqlite_changes == changes) return;

  store.words.clear();
  store.keys.clear();
  store.raw_props.clear();
  store.stage_bg = "000000";

  sqlite3_stmt* st = nullptr;
  const char* sql =
      "select layer, name, at, value, easing from keyframe "
      "order by layer, name, at";
  if (sqlite3_prepare_v2(d.file, sql, -1, &st, nullptr) == SQLITE_OK) {
    while (sqlite3_step(st) == SQLITE_ROW) ingest_keyframe_row(st, store);
  }
  sqlite3_finalize(st);

  for (const auto& [lid, _] : store.keys) attach_loop_modes(store, lid);
  if (const auto w0 = store.words.find(0); w0 != store.words.end()) {
    if (const auto bg = w0->second.find("background"); bg != w0->second.end())
      store.stage_bg = bg->second;
  }
  rebuild_laid_order(store);

  // Derived macro caches stay coherent automatically whenever the store refreshes.
  d.value_cache.macro_maps.clear();
  d.value_cache.macro_sources.clear();

  store.sqlite_changes = changes;
  ++store.generation;
  ++store.sql_scans;
}

void doc_core_reload_layer(Doc& d, int layer) {
  if (!d.file) return;
  DocMemStore& store = d.dag_state.store;
  if (store.sqlite_changes < 0) {
    doc_core_refresh_store(d);
    return;
  }
  store.words.erase(layer);
  store.keys.erase(layer);
  store.raw_props.erase(layer);

  sqlite3_stmt* st = nullptr;
  const char* sql =
      "select layer, name, at, value, easing from keyframe "
      "where layer = ? order by name, at";
  if (sqlite3_prepare_v2(d.file, sql, -1, &st, nullptr) == SQLITE_OK) {
    sqlite3_bind_int(st, 1, layer);
    while (sqlite3_step(st) == SQLITE_ROW) ingest_keyframe_row(st, store);
  }
  sqlite3_finalize(st);

  attach_loop_modes(store, layer);
  if (layer == 0) {
    store.stage_bg = "000000";
    if (const auto w0 = store.words.find(0); w0 != store.words.end()) {
      if (const auto bg = w0->second.find("background"); bg != w0->second.end())
        store.stage_bg = bg->second;
    }
  } else {
    rebuild_laid_order(store);
  }
  store.sqlite_changes = sqlite3_total_changes(d.file);
  ++store.generation;
}

void doc_core_invalidate_store(Doc& d) {
  d.dag_state.store.sqlite_changes = -1;
}

void doc_core_sync(Doc& d, double now, int selectedLayer) {
  doc_core_refresh_store(d);
  const bool heldNow = is_held_active(d.held);
  if (d.dag_state.synced_store_generation != d.dag_state.store.generation ||
      heldNow || d.dag_state.synced_had_hold) {
    sync_core_from_mem_store(d);
    d.dag_state.synced_store_generation = d.dag_state.store.generation;
    d.dag_state.synced_had_hold = heldNow;
  }

  d.dag_state.dirty_transforms.clear();
  d.dag_state.dirty_sources.clear();
  d.dag_state.dirty_fx.clear();
  d.dag.reset_cycle_flag();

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

  for (uint32_t bid : boards) d.dag.eval(bid);
  d.dag.release_transients();

  d.dag_state.saw_cycle = d.dag.saw_cycle();
  d.dag_state.layer_fx_order = d.dag.topological_layers(boards);
  d.dag_state.fx_node_version.clear();
  for (int lid : d.core.layer_order()) {
    const core::Layer* l = d.core.layer(lid);
    if (!l) continue;
    const std::string pfx = "L" + std::to_string(lid) + ":";
    const core::DagNode* imgNode = nullptr;
    for (auto it = l->effects.rbegin(); it != l->effects.rend(); ++it) {
      if (!it->enabled) continue;
      imgNode = d.dag.find(pfx + "fx:" + it->id);
      if (imgNode) break;
    }
    if (!imgNode) imgNode = d.dag.find(pfx + "source");
    if (imgNode) d.dag_state.fx_node_version[lid] = imgNode->version;
    if (!l->effects.empty() && !d.dag_state.dirty_fx.count(lid))
      ++d.dag_state.total_fx_skips;
  }
  ++d.dag_state.frame_eval_count;
}

uint64_t doc_dag_fx_version(const Doc& d, int layer) {
  const auto it = d.dag_state.fx_node_version.find(layer);
  return it == d.dag_state.fx_node_version.end() ? 0 : it->second;
}

bool doc_save_core_sqlite(Doc& d, const std::string& path, std::string* error) {
  doc_core_sync(d, d.stage ? d.stage->now : 0.0, d.held.layer);
  return d.core.save_sqlite(path, error);
}

}  // namespace motolii
