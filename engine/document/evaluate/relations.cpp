#include "document/evaluate/relations.h"

#include <filament/RenderableManager.h>

#include <algorithm>
#include <cmath>
#include <filesystem>
#include <map>
#include <sstream>
#include <string>
#include <unordered_set>
#include <vector>

#include "document/card_table.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/place.h"
#include "document/evaluate/shown.h"
#include "document/marks.h"
#include "document/scripts/expressions.h"
#include "document/scripts/script_reads.h"
#include "document/scripts/scripts.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"

namespace motolii {

namespace math = filament::math;
using filament::MaterialInstance;
using filament::math::float2;

void doc_copy_looks_off(Doc& d, const Mesh* m, MaterialInstance* main) {
  Stage& s = *d.stage;
  auto& faces = s.engine->getRenderableManager();
  for (const Stage::Renderable& made : s.renderables) {
    if (made.of != m) continue;
    const auto found = d.copy_materials.looks.find(made.thing.getId());
    if (found == d.copy_materials.looks.end()) continue;
    if (main)
      faces.setMaterialInstanceAt(faces.getInstance(made.thing), 0, main);
    s.engine->destroy(found->second);
    d.copy_materials.looks.erase(found);
    // The copy's own edge material goes back to the layer's edge material in
    // the same way.
    if (const auto edge = d.copy_materials.edges.find(made.thing.getId());
        edge != d.copy_materials.edges.end()) {
      const DocShownLayer* t = nullptr;
      for (const auto& [id, one] : d.on_stage.shown)
        if (one.drawn && one.drawn->sheet == m) t = &one;
      if (t && t->drawn->edgeLook)
        faces.setMaterialInstanceAt(faces.getInstance(made.thing), 1,
                                    t->drawn->edgeLook);
      s.engine->destroy(edge->second);
      d.copy_materials.edges.erase(edge);
    }
  }
}

// -- layer_reads: what a layer reads of itself and its group. --

double doc_literal(Doc& d, int layer, const char* literal, double at,
                   double otherwise) {
  doc_note_used(d.build_track, layer, literal);
  return doc_number(d, layer, literal, at, otherwise);
}

const std::string& doc_literal_word(Doc& d, int layer, const char* literal) {
  return doc_word_ref(d, layer, literal);
}

const std::vector<AbsentCopy>& doc_absent_copies(Doc& d, int layer,
                                                 double now) {
  DocRelations::AbsentKept& k = d.relations.absentKept[layer];
  const long changes = d.file ? (long)sqlite3_total_changes(d.file) : 0;
  if (k.at == now && k.changes == changes && k.seen == files_changed())
    return k.copies;
  k.at = now, k.changes = changes, k.seen = files_changed();
  k.copies.clear();
  if (!d.stage || doc_word_ref(d, layer, "fx").find(".am") == std::string::npos)
    return k.copies;
  const double begins = doc_literal(d, layer, "start", 0, 0);
  // `k2` converts points of the preview to pixels of the document.
  const double high = doc_comp_high(d), k2 = high / std::max(1, d.stage->h);
  const math::double3 pos = doc_position(d, layer, now);
  const math::double2 at = doc_seen(d, (doc_above(d, layer, now, 0) *
                                        math::double4{pos.x, pos.y, pos.z, 1.0})
                                           .xyz) *
                           k2;
  float2 half{0.5f};
  doc_half(d, layer, &half);
  // Distance from the layer's position to the farthest point of its box,
  // computed as in CopiesOf: half of the longer side times 1.415, about the
  // square root of 2.
  const double reach = std::max(half.x, half.y) *
                       doc_literal(d, layer, "size", now, 1) *
                       doc_point(d, layer, now) * k2 * 1.415;
  // AbsentMotion measures time in milliseconds.
  k.copies = absent_copies(doc_absent_on(d, layer, now), layer, 1000.0 * begins,
                           1000.0 * doc_layer_ends(d, layer), 1000.0 * now,
                           (float)(d.stage->w * k2), (float)high, (float)at.x,
                           (float)at.y, (float)reach);
  return k.copies;
}

std::string doc_text_shown(Doc& d, int layer, double now, bool* moves) {
  doc_register_eval_host();
  std::string result = doc_word_at(d, layer, "text", now);
  if (moves) *moves = doc_keys(d, layer, "text") > 0 || doc_has_signals(d, layer);
  // JS scripts/expressions defining `sourceText(t, k, value)` drive dynamic text.
  for (DocScript* sc : doc_expressions_on(d, layer)) {
    if (!sc || !sc->run || !sc->run->ok() || !sc->run->says_text()) continue;
    if (moves) *moves = true;
    std::map<std::string, double> numbers;
    std::map<std::string, std::string> words;
    for (size_t i = 0; i < sc->parameters.size(); ++i) {
      if (sc->parameters[i].kind == "select") {
        const std::string w = doc_word(d, layer, sc->names[i].c_str());
        words[sc->parameters[i].name] =
            w.empty() ? sc->parameters[i].words.substr(
                            0, sc->parameters[i].words.find(' '))
                      : w;
      } else {
        numbers[sc->parameters[i].name] = doc_number(
            d, layer, sc->names[i].c_str(), now, sc->parameters[i].usual);
      }
    }
    const double raw_fps = doc_number(d, 0, "frame_rate", 0, 60.0);
    const double fps = raw_fps > 0.0 ? raw_fps : 60.0;
    const double bpm = doc_number(d, 0, "bpm", now, 0.0);
    const double bpm_from = doc_number(d, 0, "bpm_from", 0, 0.0);
    const double gone = doc_literal(d, layer, "begin", 0, 0);
    const double begins = doc_literal(d, layer, "start", 0, 0) - gone;
    const double own_t = doc_own_time(d, layer, now, now - begins);
    words["kind"] = "text";
    words["name"] = doc_word(d, layer, "name");
    words["text"] = result;
    numbers["time"] = now;
    numbers["fps"] = fps;
    numbers["frame"] = now * fps;
    numbers["bpm"] = bpm;
    numbers["bpm_from"] = bpm_from;
    numbers["beat"] = bpm > 0.0 ? (now - bpm_from) * bpm / 60.0 : 0.0;
    numbers["start"] = doc_literal(d, layer, "start", 0, 0);
    numbers["duration"] = doc_literal(d, layer, "duration", 0, -1);
    numbers["round"] = d.on_stage.round;
    numbers["id"] = layer;
    numbers["wide"] = doc_comp_wide(d);
    numbers["high"] = doc_comp_high(d);
    doc_script_reads(d, *sc->run);
    result = sc->run->text(own_t, numbers, words, result);
  }
  if (doc_word(d, layer, "fx").find(".am") == std::string::npos) return result;
  const std::vector<AbsentEffect> on = doc_absent_on(d, layer, now);
  if (!absent_text_on(on)) return result;
  if (moves) *moves = true;
  const double begins = doc_literal(d, layer, "start", 0, 0);
  return absent_text(on, layer, 1000.0 * begins,
                     1000.0 * doc_layer_ends(d, layer), 1000.0 * now, 60,
                     result);
}

std::string doc_text_styles_shown(Doc& d, int layer, double now, bool* moves,
                                  const std::string* precomputedWords) {
  doc_register_eval_host();
  std::string result = doc_word(d, layer, "text_styles");
  if (moves) *moves = false;
  bool textLoaded = false;
  std::string liveText;
  for (DocScript* sc : doc_expressions_on(d, layer)) {
    if (!sc || !sc->run || !sc->run->ok() || !sc->run->says_styles()) continue;
    if (moves) *moves = true;
    if (!textLoaded) {
      liveText = precomputedWords ? *precomputedWords
                                  : doc_text_shown(d, layer, now);
      textLoaded = true;
    }
    std::map<std::string, double> numbers;
    std::map<std::string, std::string> words;
    for (size_t i = 0; i < sc->parameters.size(); ++i) {
      if (sc->parameters[i].kind == "select") {
        const std::string w = doc_word(d, layer, sc->names[i].c_str());
        words[sc->parameters[i].name] =
            w.empty() ? sc->parameters[i].words.substr(
                            0, sc->parameters[i].words.find(' '))
                      : w;
      } else {
        numbers[sc->parameters[i].name] = doc_number(
            d, layer, sc->names[i].c_str(), now, sc->parameters[i].usual);
      }
    }
    const double raw_fps = doc_number(d, 0, "frame_rate", 0, 60.0);
    const double fps = raw_fps > 0.0 ? raw_fps : 60.0;
    const double bpm = doc_number(d, 0, "bpm", now, 0.0);
    const double bpm_from = doc_number(d, 0, "bpm_from", 0, 0.0);
    const double gone = doc_literal(d, layer, "begin", 0, 0);
    const double begins = doc_literal(d, layer, "start", 0, 0) - gone;
    const double own_t = doc_own_time(d, layer, now, now - begins);
    words["kind"] = "text";
    words["name"] = doc_word(d, layer, "name");
    words["text"] = liveText;
    words["text_styles"] = result;
    numbers["time"] = now;
    numbers["fps"] = fps;
    numbers["frame"] = now * fps;
    numbers["bpm"] = bpm;
    numbers["bpm_from"] = bpm_from;
    numbers["beat"] = bpm > 0.0 ? (now - bpm_from) * bpm / 60.0 : 0.0;
    numbers["start"] = doc_literal(d, layer, "start", 0, 0);
    numbers["duration"] = doc_literal(d, layer, "duration", 0, -1);
    numbers["round"] = d.on_stage.round;
    numbers["id"] = layer;
    numbers["wide"] = doc_comp_wide(d);
    numbers["high"] = doc_comp_high(d);
    doc_script_reads(d, *sc->run);
    result = sc->run->text_styles(own_t, numbers, words, result);
  }
  return result;
}

bool doc_text_metrics_moves(Doc& d, int layer) {
  if (d.held.touches(layer)) return true;
  for (const char* name :
       {"letter_spacing", "line_spacing", "italic", "wrap_at"}) {
    const DocKeys& k = doc_keys_of(d, layer, name);
    if (k.at.size() > 1 || (!k.at.empty() && k.at.back() != 0.0)) return true;
  }
  return false;
}

std::string doc_text_metrics_sig(Doc& d, int layer, double now) {
  auto q = [&](const char* name, double def, double scale) {
    return std::to_string(
        std::llround(doc_number(d, layer, name, now, def) * scale));
  };
  return q("letter_spacing", 0, 100) + "," + q("line_spacing", 1.2, 1000) +
         "," + q("italic", 0, 100) + "," + q("wrap_at", 0, 100);
}

bool doc_shutter(Doc& d, int layer, double now, double* open, bool* moves) {
  if (doc_word_ref(d, layer, "fx").find(".am") == std::string::npos)
    return false;
  const double begins = doc_literal(d, layer, "start", 0, 0);
  return absent_shutter(doc_absent_on(d, layer, now), layer, 1000.0 * begins,
                        1000.0 * doc_layer_ends(d, layer), 1000.0 * now, 60,
                        open, moves);
}

namespace {

std::vector<int> parse_group_links_raw(Doc& d, int group,
                                       const std::string& raw) {
  std::vector<int> out;
  if (raw.empty()) return out;
  const char* p = raw.c_str();
  while (*p) {
    while (*p && (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r')) ++p;
    if (!*p) break;
    char* end = nullptr;
    const long id = std::strtol(p, &end, 10);
    if (end == p) {
      while (*p && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') ++p;
      continue;
    }
    p = end;
    if (*p && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') {
      while (*p && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r') ++p;
      continue;
    }
    if (id <= 0 || id == group) continue;
    const int lid = (int)id;
    if (doc_literal_word(d, lid, "kind").empty()) continue;
    if (std::find(out.begin(), out.end(), lid) == out.end()) out.push_back(lid);
  }
  return out;
}

bool held_affects_each_topology(const DocHeld& h) {
  if (!h.said.empty()) return true;
  for (const auto& p : h.peers)
    if (!p.said.empty()) return true;
  return false;
}

std::vector<EachGroupMember> compute_each_group_members_live(Doc& d, int layer) {
  std::vector<EachGroupMember> out;
  if (layer <= 0 || doc_group_is_each(d, layer)) return out;
  std::vector<int> chain;
  chain.push_back(layer);
  for (int up = (int)doc_literal(d, layer, "parent", 0, 0), n = 0;
       up > 0 && n < 64; up = (int)doc_literal(d, up, "parent", 0, 0), ++n) {
    if (std::find(chain.begin(), chain.end(), up) != chain.end()) break;
    chain.push_back(up);
  }
  const auto addGroup = [&](int g) {
    for (const auto& e : out)
      if (e.group == g) return;
    std::vector<int> members = doc_group_linked_ids(d, g);
    for (const int id : doc_laid(d)) {
      if (id != g && (int)doc_literal(d, id, "parent", 0, 0) == g &&
          std::find(members.begin(), members.end(), id) == members.end())
        members.push_back(id);
    }
    int idx = 0;
    for (size_t i = 0; i < members.size(); ++i) {
      if (std::find(chain.begin(), chain.end(), members[i]) != chain.end()) {
        idx = (int)i;
        break;
      }
    }
    const int count = std::max(1, (int)members.size());
    out.push_back(EachGroupMember{g, idx, count});
  };
  for (size_t i = 1; i < chain.size(); ++i) {
    if (doc_group_is_each(d, chain[i])) addGroup(chain[i]);
  }
  for (const int g : doc_laid(d)) {
    if (g == layer || !doc_group_is_each(d, g)) continue;
    const std::vector<int> links = doc_group_linked_ids(d, g);
    for (const int id : links) {
      if (std::find(chain.begin(), chain.end(), id) != chain.end()) {
        addGroup(g);
        break;
      }
    }
  }
  return out;
}

void ensure_each_topology(Doc& d) {
  doc_core_refresh(d);
  if (d.relations.each_topo.valid) return;
  auto& topo = d.relations.each_topo;
  topo.valid = true;
  topo.has_any = false;
  topo.linked_ids.clear();
  topo.members_by_layer.clear();
  topo.each_groups.clear();

  const auto& laid = d.core.layer_order();
  if (laid.empty()) return;

  auto word_of = [&](const core::Layer* l, std::string_view key) -> std::string_view {
    if (!l) return {};
    const auto it = l->properties.find(key);
    return (it != l->properties.end() && it->second.hasWord)
               ? std::string_view(it->second.word)
               : std::string_view{};
  };
  auto parent_of = [&](const core::Layer* l) -> int {
    if (!l) return 0;
    const auto it = l->properties.find("parent");
    if (it == l->properties.end() || !it->second.hasNumeric) return 0;
    return (int)it->second.key_value(0);
  };

  std::vector<int> eachGroups;
  std::unordered_map<int, int> parentByLayer;
  parentByLayer.reserve(laid.size());
  std::unordered_map<int, std::vector<int>> directChildren;

  for (const int id : laid) {
    const core::Layer* l = d.core.committed_layer(id);
    if (!l) continue;
    const int p = parent_of(l);
    if (p > 0) {
      parentByLayer[id] = p;
      directChildren[p].push_back(id);
    }
    if (word_of(l, "shape") == "null") {
      const auto lit = l->properties.find("group_links");
      if (lit != l->properties.end() && lit->second.hasWord &&
          !lit->second.word.empty()) {
        auto links = parse_group_links_raw(d, id, lit->second.word);
        if (!links.empty()) topo.linked_ids.emplace(id, std::move(links));
      }
      if (word_of(l, "group_apply") == "each") eachGroups.push_back(id);
    }
  }
  if (eachGroups.empty()) return;
  topo.has_any = true;
  topo.each_groups = eachGroups;

  std::unordered_map<int, std::vector<int>> groupMembers;
  groupMembers.reserve(eachGroups.size());
  std::unordered_map<int, std::vector<int>> linkedGroupsByTarget;
  std::unordered_set<int> eachSet(eachGroups.begin(), eachGroups.end());

  for (const int g : eachGroups) {
    std::vector<int> members;
    if (const auto lit = topo.linked_ids.find(g); lit != topo.linked_ids.end()) {
      members = lit->second;
      for (const int target : lit->second)
        linkedGroupsByTarget[target].push_back(g);
    }
    if (const auto cit = directChildren.find(g); cit != directChildren.end()) {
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
  for (const int layer : laid) {
    if (eachSet.count(layer)) continue;
    chain.clear();
    chain.push_back(layer);
    for (int cur = layer, n = 0; n < 64; ++n) {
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
      int idx = 0;
      for (size_t i = 0; i < members.size(); ++i) {
        if (std::find(chain.begin(), chain.end(), members[i]) != chain.end()) {
          idx = (int)i;
          break;
        }
      }
      out.push_back(EachGroupMember{g, idx, std::max(1, (int)members.size())});
    };

    for (size_t i = 1; i < chain.size(); ++i) {
      if (eachSet.count(chain[i])) addGroup(chain[i]);
    }
    // Preserve stack-order deduplication matching the original scan over eachGroups.
    if (!linkedGroupsByTarget.empty()) {
      bool anyLinked = false;
      for (const int c : chain) {
        if (linkedGroupsByTarget.count(c)) {
          anyLinked = true;
          break;
        }
      }
      if (anyLinked) {
        for (const int g : eachGroups) {
          if (g == layer) continue;
          const auto lit = topo.linked_ids.find(g);
          if (lit == topo.linked_ids.end()) continue;
          for (const int id : lit->second) {
            if (std::find(chain.begin(), chain.end(), id) != chain.end()) {
              addGroup(g);
              break;
            }
          }
        }
      }
    }
    if (!out.empty()) topo.members_by_layer.emplace(layer, std::move(out));
  }
}

}  // namespace

bool doc_group_is_each(Doc& d, int group) {
  if (group <= 0) return false;
  if (!held_affects_each_topology(d.held)) {
    ensure_each_topology(d);
    if (!d.relations.each_topo.has_any) return false;
    const auto& gs = d.relations.each_topo.each_groups;
    return std::find(gs.begin(), gs.end(), group) != gs.end();
  }
  return doc_literal_word(d, group, "shape") == "null" &&
         doc_literal_word(d, group, "group_apply") == "each";
}

std::vector<int> doc_group_linked_ids(Doc& d, int group) {
  if (group <= 0) return {};
  if (!held_affects_each_topology(d.held)) {
    ensure_each_topology(d);
    const auto it = d.relations.each_topo.linked_ids.find(group);
    return it == d.relations.each_topo.linked_ids.end() ? std::vector<int>{}
                                                        : it->second;
  }
  if (doc_literal_word(d, group, "shape") != "null") return {};
  return parse_group_links_raw(d, group,
                               doc_literal_word(d, group, "group_links"));
}

bool doc_has_any_each_groups(Doc& d) {
  if (held_affects_each_topology(d.held)) return true;
  ensure_each_topology(d);
  return d.relations.each_topo.has_any;
}

const std::vector<EachGroupMember>& doc_each_group_members_ref(Doc& d,
                                                               int layer) {
  static const std::vector<EachGroupMember> kEmpty;
  if (layer <= 0) return kEmpty;
  if (held_affects_each_topology(d.held)) {
    static thread_local std::vector<EachGroupMember> liveOut;
    liveOut = compute_each_group_members_live(d, layer);
    return liveOut;
  }
  ensure_each_topology(d);
  if (!d.relations.each_topo.has_any) return kEmpty;
  const auto it = d.relations.each_topo.members_by_layer.find(layer);
  return it == d.relations.each_topo.members_by_layer.end() ? kEmpty
                                                            : it->second;
}

std::vector<EachGroupMember> doc_each_group_members_for(Doc& d, int layer) {
  return doc_each_group_members_ref(d, layer);
}

std::vector<int> doc_each_groups_for(Doc& d, int layer) {
  const auto& members = doc_each_group_members_ref(d, layer);
  std::vector<int> out;
  out.reserve(members.size());
  for (const auto& m : members) out.push_back(m.group);
  return out;
}

EvalCtx doc_each_eval_ctx(Doc& d, int owner, int member, double now) {
  EvalCtx ctx;
  ctx.time = now;
  if (owner <= 0 || member <= 0 || owner == member) return ctx;
  for (const EachGroupMember& gm : doc_each_group_members_ref(d, member)) {
    if (gm.group == owner) {
      ctx.index = gm.index;
      ctx.count = gm.count;
      ctx.x = doc_number(d, member, "x", now, 0);
      ctx.y = doc_number(d, member, "y", now, 0);
      ctx.z = doc_number(d, member, "z", now, 0);
      break;
    }
  }
  return ctx;
}

double doc_group_opacity(Doc& d, int layer, double now) {
  double k = 1.0;
  std::vector<int> seen;
  // Stop after 64 levels so that a cycle of parents terminates.
  for (int cur = layer, up = (int)doc_number(d, layer, "parent", 0, 0), n = 0;
       up && n < 64 && k > 0.0;
       cur = up, up = (int)doc_number(d, up, "parent", 0, 0), ++n)
    if (doc_word_ref(d, up, "shape") == "null") {
      seen.push_back(up);
      k *= doc_number(d, up, "visible", 0, 1) > 0.5
               ? std::clamp(doc_number(d, up, "opacity", now, 1), 0.0, 1.0)
               : 0.0;
      if (ScriptCopy grpCopy; doc_group_array_copy(d, cur, now, &grpCopy))
        k *= std::clamp(grpCopy.opacity, 0.0, 1.0);
    }
  if (k > 0.0 && doc_has_any_each_groups(d)) {
    for (const EachGroupMember& gm : doc_each_group_members_ref(d, layer)) {
      if (k <= 0.0) break;
      if (!seen.empty() &&
          std::find(seen.begin(), seen.end(), gm.group) != seen.end())
        continue;
      seen.push_back(gm.group);
      EvalCtx gctx;
      gctx.time = now;
      gctx.index = gm.index;
      gctx.count = gm.count;
      k *= doc_number(d, gm.group, "visible", 0, 1) > 0.5
               ? std::clamp(doc_number(d, gm.group, "opacity", gctx, 1), 0.0, 1.0)
               : 0.0;
    }
  }
  return k;
}

double doc_absent_opacity(Doc& d, int layer, double now) {
  if (doc_word_ref(d, layer, "fx").find(".am") == std::string::npos) return 1.0;
  const double begins = doc_literal(d, layer, "start", 0, 0);
  return absent_opacity(doc_absent_on(d, layer, now), layer, 1000.0 * begins,
                        1000.0 * doc_layer_ends(d, layer), 1000.0 * now);
}

int doc_members(Doc& d, int layer) {
  const auto t = d.on_stage.shown.find(layer);
  if (t != d.on_stage.shown.end() && t->second.drawn &&
      !t->second.drawn->letters.empty())
    return (int)t->second.drawn->letters.size();
  if (const std::vector<AbsentCopy>& copies =
          doc_absent_copies(d, layer, d.stage ? d.stage->now : 0.0);
      !copies.empty())
    return (int)copies.size();
  return std::max(1, (int)doc_literal(d, layer, "copies", 0, 1));
}

double doc_delay(Doc& d, int layer, int nth) {
  const double stagger = doc_literal(d, layer, "stagger", 0, 0);
  const int n = doc_members(d, layer);
  if (stagger <= 0.0 || n < 2) return 0.0;
  const double along = (double)nth / (double)(n - 1),
               centre = std::fabs(along - 0.5) * 2.0;
  const std::string& from = doc_literal_word(d, layer, "stagger_from");
  return stagger * (from == "centre"  ? centre
                    : from == "end"   ? 1.0 - along
                    : from == "edges" ? 1.0 - centre
                                      : along);
}

math::mat4 doc_above(Doc& d, int layer, double now, int deeper) {
  int parent = (int)doc_literal(d, layer, "parent", 0, 0);
  // Skip `each` parent groups here: their transforms apply locally around each
  // member's own pivot in doc_place rather than orbiting around the group.
  for (int hop = 0; parent > 0 && hop < 64 && doc_group_is_each(d, parent);
       ++hop) {
    parent = (int)doc_literal(d, parent, "parent", 0, 0);
  }
  if (!parent || deeper >= 64) return math::mat4{};
  const auto up = d.on_stage.shown.find(parent),
             self = d.on_stage.shown.find(layer);
  // Allow newly added parents inside an active doc_act transaction (before
  // doc_match populates d.on_stage.shown) so doc_parent preserves world position.
  if (up == d.on_stage.shown.end() &&
      doc_literal_word(d, parent, "kind").empty())
    return math::mat4{};
  const bool upIsCamera = up != d.on_stage.shown.end()
                              ? up->second.camera
                              : doc_literal_word(d, parent, "kind") == "camera";
  const bool selfIs2d = self != d.on_stage.shown.end()
                            ? self->second.space == 2
                            : doc_literal_word(d, layer, "space") == "2d";
  if (upIsCamera && selfIs2d) return math::mat4{};
  return doc_place(d, parent, now, deeper + 1);
}

double doc_letter_middle(Doc& d, int layer, int copy) {
  const auto sh = d.on_stage.shown.find(layer);
  if (copy < 0 || sh == d.on_stage.shown.end() || !sh->second.drawn ||
      copy >= (int)sh->second.drawn->letters.size())
    return 0.0;
  float2 half{0.5f};
  float deep = 0.f;
  doc_half(d, layer, &half, &deep);
  // A line's middle across is the middle of its own box.
  if (sh->second.drawn->lettersDown) {
    if ((size_t)copy >= sh->second.drawn->boxes.size()) return 0.0;
    const float2 b = sh->second.drawn->boxes[(size_t)copy];
    return ((double)b.x + (double)b.y * 0.5 - 0.5) * 2.0 * half.x;
  }
  const float2 l = sh->second.drawn->letters[(size_t)copy];
  return ((double)(l.x + l.y) * 0.5 - 0.5) * 2.0 * half.x;
}

double doc_line_middle(Doc& d, int layer, int copy) {
  const auto sh = d.on_stage.shown.find(layer);
  if (copy < 0 || sh == d.on_stage.shown.end() || !sh->second.drawn ||
      !sh->second.drawn->lettersDown ||
      copy >= (int)sh->second.drawn->letters.size())
    return 0.0;
  float2 half{0.5f};
  doc_half(d, layer, &half);
  // A cut lies halfway between two lines, so a line's own middle is half a
  // line's pitch from the cut above it (below it, for the first line, whose
  // part of the image begins at the image's top). The cuts run down the image
  // from its top; the stage's y runs up.
  const Canvas2D& drawn = *sh->second.drawn;
  const double pitch = drawn.linePitch,
               down = drawn.letters.size() < 2 ? 0.5
                      : copy == 0
                          ? (double)drawn.letters[0].y - 0.5 * pitch
                          : (double)drawn.letters[(size_t)copy].x + 0.5 * pitch;
  return (0.5 - down) * 2.0 * half.y;
}

bool doc_staggered(Doc& d, int layer, double now) {
  doc_register_eval_host();
  // One box in a sketch is placed by the sketch in the same way.
  if (const DocScript* sc =
          doc_script_of(d, doc_literal_word(d, layer, "script"));
      sc && sc->run && sc->run->sketch())
    return true;
  // A layer with no copies but with expressions is its own single copy, index 0
  // of 1.
  if (!doc_expressions_fx(d, layer).empty()) return true;
  return doc_members(d, layer) > 1 ||
         doc_number(d, layer, "stagger", 0, 0) > 0.0;
}

}  // namespace motolii
