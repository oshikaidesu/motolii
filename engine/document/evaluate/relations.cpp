#include "document/evaluate/relations.h"

#include <sqlite3.h>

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
using filament::math::float2;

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
  const CompSize comp = doc_comp_size(d);
  const math::double3 pos = doc_position(d, layer, now);
  const math::double3 worldPos =
      (doc_above(d, layer, now, 0) * math::double4{pos.x, pos.y, pos.z, 1.0})
          .xyz;
  Stage& s = *d.stage;
  filament::Camera* const cam = s.film ? s.film : s.camera;
  if (!cam) return k.copies;
  const math::double4 c = stage_base_proj(s, cam) * stage_cam_view(cam) *
                          math::double4{worldPos, 1.0};
  const double cw = std::max(c.w, 1e-6);
  const math::double2 at{(0.5 + 0.5 * c.x / cw) * comp.w,
                         (0.5 - 0.5 * c.y / cw) * comp.h};
  float2 half{0.5f};
  doc_half(d, layer, &half);
  // Distance from the layer's position to the farthest point of its box,
  // computed as in CopiesOf: half of the longer side times 1.415, about the
  // square root of 2.
  const double reach = std::max(half.x, half.y) *
                       doc_literal(d, layer, "size", now, 1) /
                       std::max(1e-9, doc_stage_pixel(d, layer, now)) * 1.415;
  // AbsentMotion measures time in milliseconds.
  k.copies = absent_copies(doc_absent_on(d, layer, now), layer, 1000.0 * begins,
                           1000.0 * doc_layer_ends(d, layer), 1000.0 * now,
                           (float)comp.w, (float)comp.h, (float)at.x,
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
    numbers["duration"] = doc_lasts(d, layer);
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
  std::string result = doc_word_at(d, layer, "text_styles", now);
  if (moves)
    *moves = doc_keys(d, layer, "text_styles") > 0 || doc_has_signals(d, layer);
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
    numbers["duration"] = doc_lasts(d, layer);
    numbers["round"] = d.on_stage.round;
    numbers["id"] = layer;
    numbers["wide"] = doc_comp_wide(d);
    numbers["high"] = doc_comp_high(d);
    doc_script_reads(d, *sc->run);
    result = sc->run->text_styles(own_t, numbers, words, result);
  }
  return result;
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

bool held_affects_each_topology(const DocHeld& h) {
  if (!h.said.empty()) return true;
  for (const auto& p : h.peers)
    if (!p.said.empty()) return true;
  return false;
}

std::vector<int> filter_live_links(Doc& d, int group, const std::string& raw) {
  std::vector<int> out;
  for (int id : core::parse_group_links(raw, group)) {
    if (!doc_literal_word(d, id, "kind").empty()) out.push_back(id);
  }
  return out;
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
    out.push_back(EachGroupMember{g, idx, std::max(1, (int)members.size())});
  };
  for (size_t i = 1; i < chain.size(); ++i) {
    if (doc_group_is_each(d, chain[i])) addGroup(chain[i]);
  }
  for (const int g : doc_laid(d)) {
    if (g == layer || !doc_group_is_each(d, g)) continue;
    for (const int id : doc_group_linked_ids(d, g)) {
      if (std::find(chain.begin(), chain.end(), id) != chain.end()) {
        addGroup(g);
        break;
      }
    }
  }
  return out;
}

}  // namespace

bool doc_group_is_each(Doc& d, int group) {
  if (group <= 0) return false;
  if (!held_affects_each_topology(d.held)) {
    doc_core_refresh(d);
    return d.core.hierarchy().is_each(group);
  }
  return doc_literal_word(d, group, "shape") == "null" &&
         doc_literal_word(d, group, "group_apply") == "each";
}

std::vector<int> doc_group_linked_ids(Doc& d, int group) {
  if (group <= 0) return {};
  if (!held_affects_each_topology(d.held)) {
    doc_core_refresh(d);
    return d.core.hierarchy().linked_of(group);
  }
  if (doc_literal_word(d, group, "shape") != "null") return {};
  return filter_live_links(d, group, doc_literal_word(d, group, "group_links"));
}

bool doc_has_any_each_groups(Doc& d) {
  if (held_affects_each_topology(d.held)) return true;
  doc_core_refresh(d);
  return d.core.hierarchy().hasAnyEach;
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
  doc_core_refresh(d);
  return d.core.hierarchy().each_of(layer);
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
      ctx.time =
          now - doc_each_group_member_delay(d, owner, gm.index, gm.count, now);
      ctx.index = gm.index;
      ctx.count = gm.count;
      const math::double3 worldPos =
          (doc_above(d, member, now) *
           math::double4{doc_number(d, member, "x", now, 0),
                         doc_number(d, member, "y", now, 0),
                         doc_number(d, member, "z", now, 0), 1.0})
              .xyz;
      ctx.x = worldPos.x;
      ctx.y = worldPos.y;
      ctx.z = worldPos.z;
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
      // Each-mode parent groups evaluate opacity with per-member index/delay below.
      if (!doc_group_is_each(d, up)) {
        seen.push_back(up);
        k *= doc_number(d, up, "visible", 0, 1) > 0.5
                 ? std::clamp(doc_number(d, up, "opacity", now, 1), 0.0, 1.0)
                 : 0.0;
      }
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
      const EvalCtx gctx = doc_each_eval_ctx(d, gm.group, layer, now);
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
  const double now = doc_stage_now(d);
  if (const std::vector<AbsentCopy>& copies = doc_absent_copies(d, layer, now);
      !copies.empty())
    return (int)copies.size();
  return std::max(1, (int)std::lround(doc_number(d, layer, "copies", now, 1)));
}

namespace {

double compute_stagger_offset(double stagger, const std::string& mode,
                              const std::string& from, int nth, int n) {
  if (stagger <= 0.0 || n < 2) return 0.0;
  if (mode == "step") {
    const double mid = 0.5 * (double)(n - 1);
    const double dist = std::fabs((double)nth - mid);
    return stagger * (from == "centre"  ? dist
                      : from == "end"   ? (double)(n - 1 - nth)
                      : from == "edges" ? mid - dist
                                        : (double)nth);
  }
  const double along = (double)nth / (double)(n - 1),
               centre = std::fabs(along - 0.5) * 2.0;
  return stagger * (from == "centre"  ? centre
                    : from == "end"   ? 1.0 - along
                    : from == "edges" ? 1.0 - centre
                                      : along);
}

}  // namespace

double doc_delay(Doc& d, int layer, int nth) {
  const double now = doc_stage_now(d);
  const double stagger = doc_number(d, layer, "stagger", now, 0);
  const int n = doc_members(d, layer);
  if (stagger <= 0.0 || n < 2) return 0.0;
  return compute_stagger_offset(stagger,
                                doc_word_at(d, layer, "stagger_mode", now),
                                doc_word_at(d, layer, "stagger_from", now),
                                nth, n);
}

double doc_each_group_member_delay(Doc& d, int group, int index, int count,
                                   double now) {
  if (group <= 0 || count < 2) return 0.0;
  static thread_local bool in_group_delay = false;
  if (in_group_delay) return 0.0;
  in_group_delay = true;
  const double stagger = doc_number(d, group, "stagger", now, 0.0);
  double delay = 0.0;
  if (stagger > 0.0) {
    delay = compute_stagger_offset(
        stagger, doc_word_at(d, group, "stagger_mode", now),
        doc_word_at(d, group, "stagger_from", now), index, count);
  }
  in_group_delay = false;
  return delay;
}

double doc_each_group_delay(Doc& d, int layer, double now) {
  if (layer <= 0 || !doc_has_any_each_groups(d)) return 0.0;
  static thread_local bool in_each_delay = false;
  if (in_each_delay) return 0.0;
  const auto& gms = doc_each_group_members_ref(d, layer);
  if (gms.empty()) return 0.0;
  in_each_delay = true;
  double total = 0.0;
  for (const EachGroupMember& gm : gms) {
    total += doc_each_group_member_delay(d, gm.group, gm.index, gm.count, now);
  }
  in_each_delay = false;
  return total;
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
  const Canvas2D& drawn = *sh->second.drawn;
  if (!drawn.contourOffsets.empty()) {
    const double stripHalfX = 0.5 * (double)drawn.sheetHigh * (double)drawn.wideBy;
    const float2 l = drawn.letters[(size_t)copy];
    return ((double)(l.x + l.y) * 0.5 - 0.5) * 2.0 * stripHalfX;
  }
  float2 half{0.5f};
  float deep = 0.f;
  doc_half(d, layer, &half, &deep);
  // A line's middle across is the middle of its own box.
  if (drawn.lettersDown) {
    if ((size_t)copy >= drawn.boxes.size()) return 0.0;
    const float2 b = drawn.boxes[(size_t)copy];
    return ((double)b.x + (double)b.y * 0.5 - 0.5) * 2.0 * half.x;
  }
  const float2 l = drawn.letters[(size_t)copy];
  return ((double)(l.x + l.y) * 0.5 - 0.5) * 2.0 * half.x;
}

double doc_line_middle(Doc& d, int layer, int copy, double now) {
  const auto sh = d.on_stage.shown.find(layer);
  if (copy < 0 || sh == d.on_stage.shown.end() || !sh->second.drawn ||
      copy >= (int)sh->second.drawn->letters.size())
    return 0.0;
  const Canvas2D& drawn = *sh->second.drawn;
  const double at = now >= 0.0 ? now : doc_stage_now(d);
  const double piv =
      std::clamp(doc_literal(d, layer, "text_pivot", at, 0.0), -1.0, 1.0);
  if ((size_t)copy < drawn.contourYBounds.size()) {
    const float2 yb = drawn.contourYBounds[(size_t)copy];
    double down = 0.5 * ((double)yb.x + (double)yb.y);
    if (std::fabs(piv) > 1e-6) {
      down = piv > 0.0 ? down + piv * ((double)yb.x - down)
                       : down + (-piv) * ((double)yb.y - down);
    }
    return (0.5 - down) * (double)drawn.sheetHigh;
  }
  if (!drawn.lettersDown) {
    if (std::fabs(piv) <= 1e-6) return 0.0;
    float2 half{0.5f};
    doc_half(d, layer, &half);
    const double v = piv > 0.0 ? 0.5 + piv * ((double)drawn.line.x - 0.5)
                               : 0.5 + (-piv) * ((double)drawn.line.y - 0.5);
    return (0.5 - v) * 2.0 * half.y;
  }
  float2 half{0.5f};
  doc_half(d, layer, &half);
  const double pitch = drawn.linePitch;
  double down = drawn.letters.size() < 2 ? 0.5
                : copy == 0
                    ? (double)drawn.letters[0].y - 0.5 * pitch
                    : (double)drawn.letters[(size_t)copy].x + 0.5 * pitch;
  if (std::fabs(piv) > 1e-6) {
    const float2 slice = drawn.letters[(size_t)copy];
    down = piv > 0.0 ? down + piv * ((double)slice.x - down)
                     : down + (-piv) * ((double)slice.y - down);
  }
  return (0.5 - down) * 2.0 * half.y;
}

math::double3 doc_contour_shift(Doc& d, int layer, int copy) {
  const auto sh = d.on_stage.shown.find(layer);
  if (copy < 0 || sh == d.on_stage.shown.end() || !sh->second.drawn ||
      (size_t)copy >= sh->second.drawn->contourOffsets.size())
    return math::double3{0.0};
  const Canvas2D& drawn = *sh->second.drawn;
  const float2 off = drawn.contourOffsets[(size_t)copy];
  return math::double3{(double)off.x * (double)drawn.sheetHigh,
                       (double)off.y * (double)drawn.sheetHigh, 0.0};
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
         doc_number(d, layer, "stagger", now, 0) > 0.0;
}

}  // namespace motolii
