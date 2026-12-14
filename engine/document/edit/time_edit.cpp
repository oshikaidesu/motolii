#include "document/edit/time_edit.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <set>
#include <sstream>

#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/presets.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "document/marks.h"
#include "document/match.h"
#include "document/scripts/scripts.h"
#include "document/undo.h"

namespace motolii {

namespace {

// Moves every animated property of `layer` by `by` seconds
// moves a layer's keyframes. A property counts as animated if it has more than
// one keyframe, a keyframe that is not at time 0, or an easing. A property with
// a single keyframe at time 0 and no easing is a constant and stays. Returns
// false if the change fails.
bool doc_keys_by(Doc& d, int layer, double by) {
  return doc_retime_layer_keys(d, layer, 0.0, 1.0, by);
}

// Moves layer `made`, a new copy of `layer`, to sit directly above `layer`, as
// After Effects' Duplicate and Split Layer do (AbsentMotion: duplicateSelected,
// addAbove). A copy is otherwise created on top of all layers. Returns false on
// failure.
bool doc_lay_above(Doc& d, int made, int layer) {
  const std::vector<int> lie = doc_laid(d);
  const long from = std::find(lie.begin(), lie.end(), made) - lie.begin(),
             under = std::find(lie.begin(), lie.end(), layer) - lie.begin();
  return from == under + 1 ||
         doc_raise(d, made, (int)(under + (from > under ? 1 : 0) - from));
}

// Duplicates `root` and all of its descendants (`doc_under`), remapping
// internal parent/link/group_links references to the new IDs and stacking
// the copied subtree directly above `root`. Must be called inside `doc_act`.
int doc_duplicate_subtree(Doc& d, int root, std::map<int, int>* idMapOut = nullptr) {
  const std::vector<int> under = doc_under(d, root);
  std::set<int> origSet{root};
  for (int id : under) origSet.insert(id);
  // Preserve original relative stacking order from doc_laid (bottom-to-top).
  std::vector<int> ordered;
  ordered.reserve(origSet.size());
  for (int id : doc_laid(d)) {
    if (origSet.count(id)) ordered.push_back(id);
  }
  if (std::find(ordered.begin(), ordered.end(), root) == ordered.end())
    ordered.push_back(root);

  std::map<int, int> idMap;
  bool ok = true;
  for (int id : ordered) {
    const int copy = doc_duplicate(d, id);
    if (!copy) {
      ok = false;
      break;
    }
    idMap[id] = copy;
  }
  if (!ok) return 0;

  static const char* const kRefProps[] = {
      "parent",     "mosh_with",    "copy_on", "connect",
      "connect_to", "boolean_with", "trail",   "morph_to",
  };
  for (const auto& [origId, copyId] : idMap) {
    for (const char* prop : kRefProps) {
      // Root keeps its original parent; descendants and internal links remap.
      if (origId == root && !std::strcmp(prop, "parent")) continue;
      if (!doc_core_prop(d, copyId, prop)) continue;
      const int target = (int)std::lround(doc_number(d, copyId, prop, 0, 0));
      const auto it = idMap.find(target);
      if (it != idMap.end() && it->second != target) {
        if (!doc_write_number(d, copyId, prop, (double)it->second)) {
          if (d.error.empty()) d.error = "subtree remap failed";
          return 0;
        }
      }
    }
    const std::string rawLinks = doc_literal_word(d, copyId, "group_links");
    if (!rawLinks.empty()) {
      bool changed = false;
      const std::string formatted =
          remap_group_links(rawLinks, origId, idMap, &changed);
      if (changed) {
        if (!doc_write_word(d, copyId, "group_links", formatted.c_str())) {
          if (d.error.empty()) d.error = "subtree group_links remap failed";
          return 0;
        }
      }
    }
    const std::string rawExposed = doc_literal_word(d, copyId, "exposed");
    if (!rawExposed.empty()) {
      const std::string mapped = remap_exposed_word(rawExposed, idMap);
      if (mapped != rawExposed) {
        if (!doc_write_word(d, copyId, "exposed", mapped.c_str())) {
          if (d.error.empty()) d.error = "subtree exposed remap failed";
          return 0;
        }
      }
    }
  }

  // Place the copied subtree directly above `root`, keeping its exact relative order.
  std::vector<int> copiedOrdered;
  copiedOrdered.reserve(ordered.size());
  std::set<int> copiedSet;
  for (int id : ordered) {
    const int cid = idMap[id];
    copiedOrdered.push_back(cid);
    copiedSet.insert(cid);
  }
  std::vector<int> lie = doc_laid(d);
  lie.erase(std::remove_if(lie.begin(), lie.end(),
                           [&](int t) { return copiedSet.count(t) != 0; }),
            lie.end());
  auto pos = std::find(lie.begin(), lie.end(), root);
  if (pos != lie.end()) ++pos;
  lie.insert(pos, copiedOrdered.begin(), copiedOrdered.end());
  for (size_t i = 0; i < lie.size(); ++i) {
    if (!doc_write_number(d, lie[i], "order", (double)(i + 1))) {
      if (d.error.empty()) d.error = "subtree order write failed";
      return 0;
    }
  }
  const int rootCopy = idMap[root];
  if (idMapOut) *idMapOut = std::move(idMap);
  return rootCopy;
}

}  // namespace

int doc_copy_above(Doc& d, int layer, double shift_seconds) {
  doc_act(d);
  std::map<int, int> idMap;
  const int made = doc_duplicate_subtree(d, layer, &idMap);
  bool ok = made != 0;
  if (ok && std::fabs(shift_seconds) > 1e-9) {
    for (const auto& [_, copyId] : idMap) {
      if (doc_effectively_locked(d, copyId)) continue;
      const double s0 = doc_number(d, copyId, "start", 0, 0);
      const double s1 = std::max(0.0, s0 + shift_seconds);
      const double actual = s1 - s0;
      ok = ok && doc_set(d, copyId, "start", s1);
      if (ok && std::fabs(actual) > 1e-9)
        ok = ok && doc_keys_by(d, copyId, actual);
      if (!ok) break;
    }
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? made : 0;
}

int doc_split(Doc& d, int layer, double at, bool with_children) {
  if (doc_knows(d, layer) && doc_effectively_locked(d, layer))
    return d.error = "it is locked", 0;
  const double start = doc_number(d, layer, "start", 0, 0),
               lasts = doc_lasts(d, layer),
               end = start + lasts;
  if (!(at > start + 1e-3 && at < end - 1e-3))
    return d.error = "the moment is not inside it", 0;
  doc_act(d);
  const std::vector<int> kids = with_children ? doc_under(d, layer)
                                              : std::vector<int>{};
  std::map<int, int> idMap;
  const int made = kids.empty() ? doc_duplicate(d, layer)
                                : doc_duplicate_subtree(d, layer, &idMap);
  const double origBegin = doc_number(d, layer, "begin", 0, 0);
  bool ok = made && doc_set(d, layer, "duration", at - start) &&
            doc_set(d, made, "start", at) &&
            doc_set(d, made, "duration", end - at);
  // Move the later half's `begin` on forward clips, or the earlier half's
  // `begin` on reversed clips, so the cut is seamless in both directions.
  if (const double on = doc_own_clock(d, layer, at - start); ok && on != 0.0)
    ok = doc_set(d, made, "begin", std::max(0.0, origBegin + on));
  if (const double tailOn = doc_own_clock_tail(d, layer, end - at);
      ok && tailOn != 0.0)
    ok = doc_set(d, layer, "begin", std::max(0.0, origBegin + tailOn));
  if (kids.empty()) {
    // Place the later part directly above the earlier part.
    ok = ok && doc_lay_above(d, made, layer);
  } else if (ok) {
    // Partition and split each descendant across the cut point `at`.
    for (int c : kids) {
      const auto it = idMap.find(c);
      if (it == idMap.end()) continue;
      const int copy = it->second;
      if (doc_effectively_locked(d, c)) {
        ok = ok && doc_remove(d, copy);
        continue;
      }
      const double cs = doc_number(d, c, "start", 0, 0);
      const double cl = doc_lasts(d, c);
      const double ce = cs + cl;
      if (ce <= at + 1e-3) {
        // Entirely before cut: keep original, drop copy in second half.
        ok = ok && doc_remove(d, copy);
      } else if (cs >= at - 1e-3) {
        // Entirely after cut: keep copy in second half, drop original.
        ok = ok && doc_remove(d, c);
      } else {
        // Spans the cut: trim original to `at` and copy to `[at, ce]`.
        const double cOrigBegin = doc_number(d, c, "begin", 0, 0);
        ok = ok && doc_set(d, c, "duration", at - cs) &&
             doc_set(d, copy, "start", at) &&
             doc_set(d, copy, "duration", ce - at);
        if (const double on = doc_own_clock(d, c, at - cs); ok && on != 0.0)
          ok = ok && doc_set(d, copy, "begin", std::max(0.0, cOrigBegin + on));
        if (const double tailOn = doc_own_clock_tail(d, c, ce - at);
            ok && tailOn != 0.0)
          ok = ok && doc_set(d, c, "begin", std::max(0.0, cOrigBegin + tailOn));
      }
      if (!ok) break;
    }
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok ? made : 0;
}

bool doc_extract(Doc& d) {
  double in = 0.0, out = 0.0;
  doc_work(d, &in, &out);
  const double gap = out - in, all = doc_seconds(d);
  if (!(gap > 1e-3) || (in < 1e-3 && out > all - 1e-3))
    return d.error =
               "the work area is all of it: set it to the part to take out",
           false;
  std::vector<int> layers;
  // Collect every unlocked layer in the document.
  doc_core_refresh(d);
  for (const auto& [lid, _] : d.core.layers()) {
    if (lid <= 0) continue;
    const core::Layer* l = doc_core_committed_layer(d, lid);
    if (!l) continue;
    if (const auto kit = l->properties.find("kind");
        kit != l->properties.end() && kit->second.hasWord)
      layers.push_back(lid);
  }
  std::sort(layers.begin(), layers.end());
  doc_act(d);
  bool ok = true;
  // Skip layers whose ancestor is an unlocked Group (`shape == "null"`); the
  // group's own `with_children=true` split/remove/shift keeps descendants
  // parented to the right half so second-half children are never clipped away.
  const auto hasUnlockedGroupAncestor = [&](int lid) {
    int up = (int)doc_number(d, lid, "parent", 0, 0);
    for (int n = 0; up > 0 && n < 64; ++n) {
      if (doc_knows(d, up) && doc_word(d, up, "shape") == "null" &&
          !doc_effectively_locked(d, up))
        return true;
      up = (int)doc_number(d, up, "parent", 0, 0);
    }
    return false;
  };
  const auto removeSubtree = [&](int root) {
    const std::vector<int> under = doc_under(d, root);
    for (int c : under) {
      if (doc_knows(d, c) && !doc_effectively_locked(d, c)) {
        if (!doc_remove(d, c)) return false;
      }
    }
    return doc_knows(d, root) ? doc_remove(d, root) : true;
  };
  const auto shiftSubtree = [&](int root, double delta) {
    std::vector<int> ids{root};
    for (int c : doc_under(d, root)) ids.push_back(c);
    for (int id : ids) {
      if (!doc_knows(d, id) || doc_effectively_locked(d, id)) continue;
      if (!doc_set(d, id, "start",
                   std::max(0.0, doc_number(d, id, "start", 0, 0) + delta)) ||
          !doc_keys_by(d, id, delta))
        return false;
    }
    return true;
  };
  for (const int t : layers) {
    if (!doc_knows(d, t) || doc_effectively_locked(d, t) ||
        hasUnlockedGroupAncestor(t))
      continue;
    const double s = doc_number(d, t, "start", 0, 0),
                 lasts = doc_lasts(d, t),
                 e = s + lasts;
    // `after` is the part of the layer that lies after the work area and moves
    // earlier. It is the layer itself if it starts after the work area.
    int after = s >= out - 1e-3 ? t : 0;
    // If the layer crosses the end of the work area, split it there. The later
    // part is `after`.
    if (!after && e > out + 1e-3)
      ok = ok && (after = doc_split(d, t, out, /*with_children=*/true)) != 0;
    // A layer crossing the start of the work area is split there and the part
    // inside is removed. A layer that starts inside the work area is removed
    // whole, because any part beyond the end was split off above.
    if (s < in - 1e-3 && e > in + 1e-3) {
      const int within = doc_split(d, t, in, /*with_children=*/true);
      ok = ok && within && removeSubtree(within);
    } else if (s >= in - 1e-3 && s < out - 1e-3)
      ok = ok && removeSubtree(t);
    // Move the later part earlier by the length of the gap, with its keyframes.
    if (after) ok = ok && shiftSubtree(after, -gap);
    if (!ok) break;
  }
  // Markers are the 'mark' and 'mark_colour' properties of layer 0. Delete
  // those inside the work area and move later ones earlier by the gap.
  ok = ok && doc_ripple_markers(d, in, out);
  if (!ok) d.act.ok = false;
  return doc_acted(d);
}

bool doc_let_go(Doc& d, bool keep) {
  const DocHeld h = d.held;
  d.held = DocHeld{};
  if (!h.active()) return d.error = "nothing is held", false;
  const bool has_bar_move =
      !h.bar_from_start.empty() && std::fabs(h.bar_shift) > 1e-9;
  const bool has_bar_spans = !h.bar_spans.empty();
  bool has_peer_edit = false;
  for (const auto& p : h.peers) {
    if (!p.tried.empty() || !p.said.empty()) {
      has_peer_edit = true;
      break;
    }
  }
  // Revert or no-op: only rebuild stage meshes if a build-dep property was previewed.
  if (!keep || (h.tried.empty() && h.said.empty() && !has_peer_edit &&
                !has_bar_move && !has_bar_spans)) {
    const auto layerNeedsMatch = [&](int lid,
                                     const std::map<std::string, double>& tr,
                                     const std::map<std::string, std::string>& sd) {
      for (const auto& [name, _] : sd)
        if (name[0] == ' ' || doc_needs_match_for(d, lid, name)) return true;
      for (const auto& [name, _] : tr)
        if (doc_needs_match_for(d, lid, name)) return true;
      return false;
    };
    bool needs_match = layerNeedsMatch(h.layer, h.tried, h.said);
    for (const auto& p : h.peers) {
      if (needs_match) break;
      needs_match = layerNeedsMatch(p.layer, p.tried, p.said);
    }
    if (d.stage) {
      if (needs_match)
        doc_match(d);
      else
        doc_evaluate(d, d.stage->now);
    } else if (d.core.has_any_live_overlay()) {
      for (int lid : d.dag_state.synced_held_layers) {
        if (d.core.clear_live_overlay(lid)) ++d.dag_state.core_layer_sync_count;
      }
      if (d.core.has_any_live_overlay()) d.core.clear_all_live_overlays();
      d.dag_state.synced_had_hold = false;
      d.dag_state.synced_held_layers.clear();
      d.dag_state.derived_cache_revision = d.core.revision();
    }
    return true;
  }
  // Everything the drag changed becomes one undo step. Batch inside together
  // so doc_acted inspects the full changeset once and takes the fast eval path.
  doc_act(d);
  const bool prev_together = d.act.together;
  d.act.together = true;
  bool ok = true;
  if (has_bar_move) {
    for (const auto& [t, s0] : h.bar_from_start) {
      if (doc_effectively_locked(d, t)) continue;
      const double s1 = std::max(0.0, s0 + h.bar_shift);
      const double actual_by = s1 - s0;
      if (!doc_set(d, t, "start", s1)) {
        ok = false;
        break;
      }
      if (std::fabs(actual_by) > 1e-9 && !doc_keys_by(d, t, actual_by)) {
        ok = false;
        break;
      }
    }
  }
  if (has_bar_spans && ok) {
    for (const auto& [t, sp] : h.bar_spans) {
      if (doc_effectively_locked(d, t)) continue;
      if (!doc_set(d, t, "start", sp.start) ||
          !doc_set(d, t, "duration", sp.duration)) {
        ok = false;
        break;
      }
      if (sp.hasBegin && !doc_set(d, t, "begin", sp.begin)) {
        ok = false;
        break;
      }
      if (sp.updateElementLength &&
          !doc_set(d, t, "element_length", sp.duration)) {
        ok = false;
        break;
      }
    }
  }
  const auto commitLayer = [&](int lid, const std::map<std::string, double>& tr,
                               const std::map<std::string, std::string>& sd) {
    if (tr.empty() && sd.empty()) return true;
    const double at = d.stage ? d.stage->now : 0.0;
    const bool spanCovered = h.bar_spans.count(lid) != 0;
    for (const auto& [name, is] : tr) {
      if (has_bar_move && name == "start") continue;
      if (spanCovered &&
          (name == "start" || name == "duration" || name == "begin" ||
           name == "element_length"))
        continue;
      const std::string savedErr = d.error;
      const bool moves =
          doc_knows(d, lid, name.c_str(), nullptr, nullptr, /*key=*/true);
      d.error = savedErr;
      if (!(moves ? doc_put(d, lid, name.c_str(), at, is)
                  : doc_set(d, lid, name.c_str(), is)))
        return false;
    }
    // Text values. Names starting with a space are bookkeeping stored with the
    // drag, such as ' path', which holds the earlier value. They are not written.
    for (const auto& [name, is] : sd)
      if (name[0] != ' ' && !doc_say(d, lid, name.c_str(), is.c_str()))
        return false;
    return true;
  };
  if (ok) {
    ok = commitLayer(h.layer, h.tried, h.said);
    for (const auto& p : h.peers) {
      if (!ok) break;
      if (doc_effectively_locked(d, p.layer)) continue;
      ok = commitLayer(p.layer, p.tried, p.said);
    }
  }
  if (!ok) d.act.ok = false;
  d.act.together = prev_together;
  return doc_acted(d) && ok;
}

bool doc_sequence(Doc& d, double overlap, double rate) {
  std::vector<int> order;
  const std::vector<int> laid = doc_laid(d);
  for (auto t = laid.rbegin(); t != laid.rend(); ++t) {
    const std::string kind = doc_word(d, *t, "kind");
    if (kind != "camera" && kind != "light" &&
        doc_number(d, *t, "visible", 0, 1) > 0.5 &&
        doc_number(d, *t, "lock", 0, 0) <= 0.5 &&
        doc_number(d, *t, "parent", 0, 0) == 0.0 && doc_lasts(d, *t) > 0.0)
      order.push_back(*t);
  }
  if (order.size() < 2)
    return d.error =
               "two layers that have a length are needed to follow one another",
           false;
  // Rounds a time to the nearest frame.
  const double fps = (std::isfinite(rate) && rate > 0.0) ? rate : 60.0;
  const auto frame = [&](double s) { return std::round(s * fps) / fps; };
  double at = frame(doc_number(d, order[0], "start", 0, 0));
  doc_act(d);
  bool ok = true;
  auto shift_with_children = [&](int t, double to) {
    const double was = doc_number(d, t, "start", 0, 0), delta = to - was;
    if (std::fabs(delta) <= 1e-9) return true;
    bool sOk = doc_set(d, t, "start", to) && doc_keys_by(d, t, delta);
    for (const int child : doc_under(d, t)) {
      if (!sOk) break;
      if (doc_effectively_locked(d, child)) continue;
      const double cw = doc_number(d, child, "start", 0, 0);
      const double nextStart = std::max(0.0, cw + delta);
      sOk = doc_set(d, child, "start", nextStart) &&
            doc_keys_by(d, child, nextStart - cw);
    }
    return sOk;
  };
  for (const int t : order) {
    const double lasts = doc_lasts(d, t);
    ok = ok && shift_with_children(t, at);
    at = std::max(at, frame(at + lasts - overlap));
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

bool doc_time_align(Doc& d, const std::vector<int>& layers,
                    const std::string& how, double now) {
  if (layers.empty()) return d.error = "nothing to line up", false;
  // Filter out locked layers (including inherited locks) and descendants whose
  // ancestor is already in the alignment set to avoid double-shifting or rollbacks.
  std::vector<int> editable;
  editable.reserve(layers.size());
  for (const int t : layers) {
    if (!doc_knows(d, t) || doc_effectively_locked(d, t)) continue;
    if (std::find(editable.begin(), editable.end(), t) == editable.end())
      editable.push_back(t);
  }
  std::vector<int> active;
  active.reserve(editable.size());
  for (const int t : editable) {
    bool hasAncestorInSet = false;
    int up = (int)doc_number(d, t, "parent", 0, 0);
    for (int hop = 0; up > 0 && hop < 64; ++hop) {
      if (std::find(editable.begin(), editable.end(), up) != editable.end()) {
        hasAncestorInSet = true;
        break;
      }
      up = (int)doc_number(d, up, "parent", 0, 0);
    }
    if (!hasAncestorInSet) active.push_back(t);
  }
  if (active.empty()) return d.error = "nothing unlocked to line up", false;
  double first = 1e18, last = -1e18;
  for (const int t : active)
    first = std::min(first, doc_number(d, t, "start", 0, 0)),
    last = std::max(last, doc_number(d, t, "start", 0, 0) + doc_lasts(d, t));
  // Snapshot scene auto-end once if explicitly fitting layers to scene length.
  const double sceneEnd = how == "fit_scene_end" ? doc_seconds(d) : 0.0;
  doc_act(d);
  bool ok = true;
  double after = doc_number(d, active[0], "start", 0, 0);
  for (const int t : active) {
    if (!ok) break;
    const double was = doc_number(d, t, "start", 0, 0), lasts = doc_lasts(d, t);
    double to = was;
    if (how == "start")
      to = first;
    else if (how == "end")
      to = last - lasts;
    else if (how == "playhead")
      to = now;
    else if (how == "playhead_end")
      to = now - lasts;
    else if (how == "stagger")
      to = after, after += lasts;
    else if (how == "extend") {
      // If `now` is at or past the end there is nothing to extend.
      if (now >= was + lasts - 1e-3) continue;
      ok = doc_set(d, t, "start", std::max(0.0, now)) &&
           doc_set(d, t, "duration", was + lasts - std::max(0.0, now));
      // Move the playback offset on by how far the layer's own clock has run.
      if (const double on = doc_own_clock(d, t, std::max(0.0, now) - was);
          ok && on != 0.0)
        ok = doc_set(d, t, "begin",
                     std::max(0.0, doc_number(d, t, "begin", 0, 0) + on));
      continue;
    } else if (how == "trim_end") {
      // Final Cut Pro's Trim End: the end moves to `now` if `now` is inside the
      // layer.
      if (now > was + 1e-3 && now < was + lasts - 1e-3) {
        ok = doc_set(d, t, "duration", now - was);
        if (const double tailOn = doc_own_clock_tail(d, t, (was + lasts) - now);
            ok && tailOn != 0.0)
          ok = doc_set(d, t, "begin",
                       std::max(0.0, doc_number(d, t, "begin", 0, 0) + tailOn));
      }
      continue;
    } else if (how == "fit_scene_end") {
      // Explicit user action: match the layer's finite duration to the full scene span.
      ok = doc_set(d, t, "start", 0.0) &&
           doc_set(d, t, "duration", std::max(core::kMinLayerDuration, sceneEnd));
      continue;
    } else {
      ok = false, d.error =
                      "lined up by start, end, playhead, playhead_end, "
                      "stagger, extend, trim_end or fit_scene_end";
      break;
    }
    to = std::max(0.0, to);
    if (const double delta = to - was; std::fabs(delta) > 1e-9) {
      ok = doc_set(d, t, "start", to) && doc_keys_by(d, t, delta);
      for (const int child : doc_under(d, t)) {
        if (!ok) break;
        if (doc_effectively_locked(d, child)) continue;
        const double cw = doc_number(d, child, "start", 0, 0);
        const double nextStart = std::max(0.0, cw + delta);
        ok = doc_set(d, child, "start", nextStart) &&
             doc_keys_by(d, child, nextStart - cw);
      }
    }
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

bool doc_time_stretch(Doc& d, int layer, double speed, const std::string& hold,
                      double now) {
  const double oldSpeed = doc_number(d, layer, "speed", now, 1);
  const double was = std::fabs(oldSpeed), to = std::fabs(speed);
  if (!(to >= 1e-3) || !std::isfinite(to) || !(was >= 1e-3))
    return d.error = "a speed of nothing goes nowhere", false;
  if (hold != "start" && hold != "now" && hold != "end")
    return d.error = "held at start, now or end", false;
  const double start = doc_number(d, layer, "start", 0, 0),
               lasts = doc_lasts(d, layer),
               f = was / to;
  // `at` is the fixed point of the stretch.
  const double at = hold == "start" ? start
                    : hold == "end" ? start + lasts
                                    : std::clamp(now, start, start + lasts);
  const double rawStart = at + (start - at) * f;
  const double newStart = std::max(0.0, rawStart);
  const double clampShift = newStart - rawStart;
  const double newLasts = std::max(core::kMinLayerDuration, lasts * f);
  const bool flipped = (oldSpeed < 0.0) != (speed < 0.0);
  doc_act(d);
  bool ok = doc_set(d, layer, "speed", speed) &&
            doc_set(d, layer, "start", newStart) &&
            doc_set(d, layer, "duration", newLasts) &&
            doc_retime_layer_keys(d, layer, at, f, clampShift);
  if (ok && flipped) {
    // Reversing playback direction mirrors keyframes across the clip span.
    ok = doc_retime_layer_keys(d, layer, newStart + 0.5 * newLasts, -1.0, 0.0);
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

bool doc_reset(Doc& d, int layer, const std::string& names) {
  doc_act(d);
  bool ok = true;
  std::istringstream said(names);
  for (std::string n; ok && said >> n;)
    ok = doc_knows(d, layer, n.c_str()) &&
         doc_erase_prop(d, layer, n.c_str()) &&
         doc_erase_prop(d, layer, (n + "_loop").c_str());
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

bool doc_undo(Doc& d) { return doc_undo_step(d, true); }

bool doc_redo(Doc& d) { return doc_undo_step(d, false); }

}  // namespace motolii
