// Synchronizes Doc -> CoreDocument -> DagGraph on every evaluated frame.
#include "document/core_bridge.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <string>
#include <vector>

#include "document/document.h"
#include "document/evaluate/fx_list.h"
#include "document/evaluate/value_at.h"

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
  return h.active() || !h.tried.empty() || !h.said.empty();
}

void sync_core_from_sqlite(Doc& d) {
  if (!d.file) return;
  const std::vector<int>& laid = doc_laid(d);
  std::vector<int> order;
  order.reserve(laid.size());
  for (int id : laid)
    if (id > 0) order.push_back(id);

  // One fast sequential scan of keyframe rows builds per-layer properties.
  struct RawLayer {
    std::map<std::string, core::Property> props;
  };
  std::map<int, RawLayer> raw;
  std::string stageBg = "000000";

  sqlite3_stmt* st = nullptr;
  const char* sql =
      "select layer, name, at, value, easing from keyframe "
      "order by layer, name, at";
  if (sqlite3_prepare_v2(d.file, sql, -1, &st, nullptr) == SQLITE_OK) {
    while (sqlite3_step(st) == SQLITE_ROW) {
      const int lid = sqlite3_column_int(st, 0);
      const char* nc = (const char*)sqlite3_column_text(st, 1);
      if (!nc) continue;
      const std::string name = nc;
      const double at = sqlite3_column_double(st, 2);
      const int vtype = sqlite3_column_type(st, 3);
      const char* ec = (const char*)sqlite3_column_text(st, 4);
      const std::string easing = ec ? ec : "";

      if (lid == 0) {
        if (name == "background" && vtype == SQLITE_TEXT) {
          const char* vc = (const char*)sqlite3_column_text(st, 3);
          if (vc) stageBg = vc;
        }
        continue;
      }

      auto& prop = raw[lid].props[name];
      if (vtype == SQLITE_TEXT) {
        const char* vc = (const char*)sqlite3_column_text(st, 3);
        prop.isWord = true;
        prop.word = vc ? vc : "";
      } else if (vtype == SQLITE_INTEGER || vtype == SQLITE_FLOAT) {
        const double num = sqlite3_column_double(st, 3);
        if (prop.keyframes.empty() && !prop.isWord && at == 0.0 &&
            easing.empty()) {
          prop.number = num;
        } else {
          if (prop.keyframes.empty() && prop.number != 0.0) {
            prop.keyframes.push_back({0.0, prop.number, ""});
          }
          prop.keyframes.push_back({at, num, easing});
        }
      }
    }
  }
  sqlite3_finalize(st);

  if (d.core.settings().background != stageBg) {
    d.core.settings().background = stageBg;
    ++d.core.settings().version;
  }

  // Apply live drag / hover-preview overlay in memory without touching SQLite.
  const auto overlayHeld = [&](int lid,
                               const std::map<std::string, double>& tried,
                               const std::map<std::string, std::string>& said) {
    if (lid <= 0) return;
    auto& hp = raw[lid].props;
    for (const auto& [k, v] : tried) {
      auto& prop = hp[k];
      prop.isWord = false;
      prop.number = v;
      prop.keyframes.clear();
    }
    for (const auto& [k, w] : said) {
      auto& prop = hp[k];
      prop.isWord = true;
      prop.word = w;
    }
  };
  overlayHeld(d.held.layer, d.held.tried, d.held.said);
  for (const auto& p : d.held.peers) overlayHeld(p.layer, p.tried, p.said);
  for (const auto& [lid, startVal] : d.held.bar_from_start) {
    auto it = raw.find(lid);
    if (it == raw.end()) continue;
    auto& prop = it->second.props["start"];
    prop.isWord = false;
    prop.number = doc_number(d, lid, "start", 0.0, startVal);
  }

  for (int lid : order) {
    auto& props = raw[lid].props;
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

    // Build ordered effect steps from Doc's fx entries + fx_off list.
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
  d.core.sync_order_and_prune(order);
}

}  // namespace

void doc_core_sync(Doc& d, double now, int selectedLayer) {
  const int changes = d.file ? sqlite3_total_changes(d.file) : -1;
  const bool heldNow = is_held_active(d.held);
  // Skip SQLite scan completely on pure playback frames (zero edits & no drag).
  if (changes != d.dag_state.synced_sqlite_changes || heldNow ||
      d.dag_state.synced_had_hold) {
    sync_core_from_sqlite(d);
    d.dag_state.synced_sqlite_changes = changes;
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
