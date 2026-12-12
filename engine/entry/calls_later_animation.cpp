// Keyframe, easing, time-edit, drag/preview, and audio commands for motolii_later.
#include "entry/calls_later_internal.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <sstream>
#include <string>
#include <tuple>
#include <vector>

#include "document/cards.h"
#include "document/document.h"
#include "document/edit/easings_put.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/parent.h"
#include "document/edit/paths.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/scripts/expressions.h"
#include "document/evaluate/bodies.h"
#include "document/scripts/script_reads.h"
#include "entry/calls.h"
#include "entry/calls_sound.h"
#include "entry/motolii_handle.h"
#include "entry/snapshot.h"
#include "entry/window.h"

namespace motolii {
namespace {

// With space-separated ids in word: layer > 0 holds lead + peers; <= 0 holds bars.
int handle_drag_start(LaterContext& ctx) {
  const int target = ctx.layer < 0 ? ctx.m->later.last_added : ctx.layer;
  if (!ctx.word.empty()) {
    std::vector<int> ids;
    std::istringstream in(ctx.word);
    for (int id; in >> id;) ids.push_back(id);
    return (int)(target > 0 ? doc_hold_layers(doc(ctx.m), target, ids)
                            : doc_hold_bars(doc(ctx.m), ids));
  }
  return (int)doc_hold(doc(ctx.m), target);
}

// name "effect" | "keys" | "say:<prop>" | numeric prop: in-memory drag preview.
int handle_drag_update(LaterContext& ctx) {
  const bool isWord = ctx.name.rfind("say:", 0) == 0;
  const double b = ctx.word.empty() ? 0.0 : std::strtod(ctx.word.c_str(), nullptr);
  const int ok =
      (int)(ctx.name == "effect" ? doc_carry_effect(doc(ctx.m), ctx.word.c_str())
            : ctx.name == "keys" ? doc_carry_keys(doc(ctx.m), ctx.word)
            : isWord
                ? doc_carry_word(doc(ctx.m), ctx.name.c_str() + 4, ctx.word.c_str())
                : doc_carry(doc(ctx.m), ctx.name.c_str(), ctx.number, b));
  if (ok) {
    Doc& d = *ctx.m->d;
    d.changes.changed.insert({d.held.layer, ""});
    for (const auto& p : d.held.peers) d.changes.changed.insert({p.layer, ""});
    ctx.m->revision.fetch_add(1, std::memory_order_release);
    snapshot_update(ctx.m), snapshot_time(ctx.m);
  }
  return ok;
}

// number: nonzero keeps the drag as an undo step, 0 reverts.
int handle_drag_end(LaterContext& ctx) {
  // A reverted drag changes no row; rebuild previews from current state.
  const int held = doc(ctx.m).held.layer;
  std::vector<int> peer_ids;
  for (const auto& p : doc(ctx.m).held.peers) peer_ids.push_back(p.layer);
  std::vector<int> bar_ids;
  for (const auto& [id, _] : doc(ctx.m).held.bar_from_start)
    bar_ids.push_back(id);
  for (const auto& [id, _] : doc(ctx.m).held.bar_spans) bar_ids.push_back(id);
  const int ok = changes(ctx.m, (int)doc_let_go(doc(ctx.m), ctx.number != 0.0));
  if (ctx.number == 0.0 &&
      (held >= 0 || !peer_ids.empty() || !bar_ids.empty())) {
    if (held >= 0) {
      ctx.m->d->changes.changed.insert({held, ""});
      ctx.m->d->changes.reshaped.insert(held);
    }
    for (const int id : peer_ids) {
      ctx.m->d->changes.changed.insert({id, ""});
      ctx.m->d->changes.reshaped.insert(id);
    }
    for (const int id : bar_ids) ctx.m->d->changes.changed.insert({id, ""});
    snapshot_update(ctx.m);
  }
  return ok;
}

// Mid-drag preview: shows the open undo step without ending it.
int handle_show(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  int ok = 1;
  if (d.act.depth && d.act.unmatched)
    d.act.unmatched = false, doc_forget(d),
    ok = changes(ctx.m, (int)doc_match(d));
  // Also update previews; what changed is known only when the step ends.
  if (d.act.depth)
    d.changes.changed.insert({ctx.layer, ""}), snapshot_update(ctx.m),
        snapshot_time(ctx.m);
  return ok;
}

// Like "show" but only keyframe times changed: scoped cache clear.
int handle_show_keys(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  if (d.act.depth) {
    d.act.unmatched = false;
    doc_forget_keys(d, ctx.layer);
    doc_evaluate(d, d.stage->now);
    d.changes.changed.insert({ctx.layer, ""}), snapshot_update(ctx.m),
        snapshot_time(ctx.m);
  }
  return 1;
}

int handle_show_layers(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  int ok = 1;
  if (d.act.depth && d.act.unmatched)
    d.act.unmatched = false, doc_forget(d),
    ok = changes(ctx.m, (int)doc_match(d));
  if (d.act.depth) {
    std::istringstream in(ctx.word);
    int t;
    while (in >> t) d.changes.changed.insert({t, ""});
    snapshot_update(ctx.m), snapshot_time(ctx.m);
  }
  return ok;
}

int handle_show_keys_layers(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  if (d.act.depth) {
    d.act.unmatched = false;
    std::istringstream in(ctx.word);
    int t;
    while (in >> t) {
      doc_forget_keys(d, t);
      d.changes.changed.insert({t, ""});
    }
    doc_evaluate(d, d.stage->now);
    snapshot_update(ctx.m), snapshot_time(ctx.m);
  }
  return 1;
}

int handle_key_here(LaterContext& ctx) {
  return changes(
      ctx.m, (int)doc_key_here(doc(ctx.m), ctx.layer, ctx.name.c_str(), ctx.number));
}

int handle_key(LaterContext& ctx) {
  return changes(
      ctx.m,
      (int)doc_key(doc(ctx.m), ctx.layer, ctx.name.c_str(),
                   std::atof(ctx.word.c_str()),
                   doc_macro_own(doc(ctx.m), ctx.layer, ctx.name.c_str(),
                                 std::atof(ctx.word.c_str()), ctx.number)));
}

int handle_unkey(LaterContext& ctx) {
  return changes(
      ctx.m, (int)doc_unkey(doc(ctx.m), ctx.layer, ctx.name.c_str(), ctx.number));
}

int handle_stay(LaterContext& ctx) {
  return changes(
      ctx.m, (int)doc_stay(doc(ctx.m), ctx.layer, ctx.name.c_str(), ctx.number));
}

int handle_easing(LaterContext& ctx) {
  return easing_is(ctx.m, ctx.layer, ctx.name.c_str(), ctx.number,
                   ctx.word.c_str());
}

// Defines a custom easing as an SQL expression.
int handle_define(LaterContext& ctx) {
  return define_is(ctx.m, ctx.name.c_str(), ctx.word.c_str());
}

// word: "layer\tprop\tfrom\tto\tvalue\teasing\n..." per line.
// Two passes so overlapping target times never overwrite an unmoved key.
int handle_slide_keys(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  std::istringstream lines(ctx.word);
  std::string line;
  std::vector<std::tuple<int, std::string, double, double, double, std::string>>
      entries;
  while (std::getline(lines, line)) {
    if (line.empty()) continue;
    int t = 0;
    char prop[128] = {}, easing[256] = {};
    double from = 0, to = 0, val = 0;
    if (std::sscanf(line.c_str(), "%d\t%127[^\t]\t%lf\t%lf\t%lf\t%255[^\n]", &t,
                    prop, &from, &to, &val, easing) >= 5) {
      entries.emplace_back(t, prop, from, to, val, easing[0] ? easing : "");
    }
  }
  std::vector<bool> removed(entries.size(), false);
  for (size_t i = 0; i < entries.size(); ++i) {
    const auto& [t, prop, from, to, val, easing] = entries[i];
    removed[i] = doc_unkey(d, t, prop.c_str(), from);
  }
  // Keep colliding target timestamps separated by a sub-frame epsilon so
  // compressing multiple keys to the same frame never silently drops earlier keys.
  std::map<std::pair<int, std::string>, std::vector<double>> placed;
  for (size_t i = 0; i < entries.size(); ++i) {
    if (!removed[i]) continue;
    const auto& [t, prop, from, to, val, easing] = entries[i];
    auto& used = placed[{t, prop}];
    double target = to;
    while (std::any_of(used.begin(), used.end(), [&](double u) {
      return std::fabs(u - target) < 1e-6;
    })) {
      target += 1e-4;
    }
    used.push_back(target);
    doc_key(d, t, prop.c_str(), target, val);
    if (!easing.empty()) doc_easing(d, t, prop.c_str(), target, easing.c_str());
  }
  return 1;
}

// word: "layer\tprop\tat\n..." per line.
int handle_unkey_batch(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  std::istringstream lines(ctx.word);
  std::string line;
  while (std::getline(lines, line)) {
    if (line.empty()) continue;
    int t = 0;
    char prop[128] = {};
    double at = 0;
    if (std::sscanf(line.c_str(), "%d\t%127[^\t]\t%lf", &t, prop, &at) >= 3)
      doc_unkey(d, t, prop, at);
  }
  return 1;
}

// word: "layer\tprop\tat\tvalue[\teasing]\n..." per line.
int handle_paste_keys(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  std::istringstream lines(ctx.word);
  std::string line;
  while (std::getline(lines, line)) {
    if (line.empty()) continue;
    int t = 0;
    char prop[128] = {}, easing[256] = {};
    double at = 0, val = 0;
    if (std::sscanf(line.c_str(), "%d\t%127[^\t]\t%lf\t%lf\t%255[^\n]", &t,
                    prop, &at, &val, easing) >= 4) {
      doc_key(d, t, prop, at, val);
      if (easing[0]) doc_easing(d, t, prop, at, easing);
    }
  }
  return 1;
}

// word: "layer\tprop\tat\teasing\n..." per line.
int handle_set_easings(LaterContext& ctx) {
  std::istringstream lines(ctx.word);
  std::string line;
  while (std::getline(lines, line)) {
    if (line.empty()) continue;
    int t = 0;
    char prop[128] = {}, easing[256] = {};
    double at = 0;
    if (std::sscanf(line.c_str(), "%d\t%127[^\t]\t%lf\t%255[^\n]", &t, prop,
                    &at, easing) >= 4)
      easing_is(ctx.m, t, prop, at, easing);
  }
  return 1;
}

// word: "hold playheadTime". number: new speed.
int handle_time_stretch(LaterContext& ctx) {
  std::istringstream in(ctx.word);
  std::string hold;
  double now = 0.0;
  in >> hold >> now;
  return changes(
      ctx.m, (int)doc_time_stretch(doc(ctx.m), ctx.layer, ctx.number, hold, now));
}

// number: playhead time.
int handle_time_align(LaterContext& ctx) {
  std::istringstream in(ctx.word);
  std::string how;
  in >> how;
  std::vector<int> layers;
  for (int t; in >> t;) layers.push_back(t);
  return changes(ctx.m,
                 (int)doc_time_align(doc(ctx.m), layers, how, ctx.number));
}

int handle_duck(LaterContext& ctx) {
  return changes(ctx.m, (int)duck(ctx.m, ctx.layer));
}

int handle_extract_sound(LaterContext& ctx) {
  return ctx.m->later.last_added =
             changes(ctx.m, doc_extract_sound(doc(ctx.m), ctx.layer));
}

// word: "<mode> [from] [to]" (e.g. "planar", "face 0 5").
int handle_track_bake(LaterContext& ctx) {
  std::istringstream in(ctx.word);
  std::string mode = "planar";
  double from = 0.0, to = 0.0;
  in >> mode >> from >> to;
  return ctx.m->later.last_added =
             changes(ctx.m, doc_track_bake(doc(ctx.m), ctx.layer, mode, from, to));
}

int handle_bake_bodies(LaterContext& ctx) {
  return changes(ctx.m, (int)doc_bake_bodies(doc(ctx.m), ctx.layer));
}

constexpr LaterEntry kAnimationHandlers[] = {
    {"drag_start", handle_drag_start, false},
    {"drag_update", handle_drag_update},
    {"drag_end", handle_drag_end},
    {"show", handle_show},
    {"show_keys", handle_show_keys},
    {"show_layers", handle_show_layers},
    {"show_keys_layers", handle_show_keys_layers},
    {"key_here", handle_key_here},
    {"key", handle_key},
    {"unkey", handle_unkey},
    {"stay", handle_stay},
    {"easing", handle_easing},
    {"define", handle_define},
    {"slide_keys", handle_slide_keys},
    {"unkey_batch", handle_unkey_batch},
    {"paste_keys", handle_paste_keys},
    {"set_easings", handle_set_easings},
    {"time_stretch", handle_time_stretch},
    {"time_align", handle_time_align},
    {"duck", handle_duck},
    {"extract_sound", handle_extract_sound},
    {"track_bake", handle_track_bake},
    {"bake_bodies", handle_bake_bodies},
};

}  // namespace

std::span<const LaterEntry> later_animation_handlers() {
  return kAnimationHandlers;
}

}  // namespace motolii
