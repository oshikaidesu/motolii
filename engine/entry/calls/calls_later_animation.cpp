// Keyframe, easing, time-edit, drag/preview, and audio commands for motolii_later.
#include "entry/calls/calls_later_internal.h"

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
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/easings_put.h"
#include "document/edit/hold.h"
#include "document/edit/keys_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/parent.h"
#include "document/edit/paths.h"
#include "document/edit/time_edit.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "document/scripts/expressions.h"
#include "document/evaluate/bodies.h"
#include "document/scripts/script_reads.h"
#include "entry/calls/calls.h"
#include "entry/calls/calls_sound.h"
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

int show_preview(LaterContext& ctx, bool keysOnly, bool multi) {
  Doc& d = doc(ctx.m);
  int ok = 1;
  if (!keysOnly && d.act.depth && d.act.unmatched) {
    d.act.unmatched = false;
    doc_forget(d);
    ok = changes(ctx.m, (int)doc_match(d));
  }
  if (!d.act.depth) return ok;
  if (keysOnly) d.act.unmatched = false;
  auto mark = [&](int t) {
    if (keysOnly) doc_forget_keys(d, t);
    d.changes.changed.insert({t, ""});
  };
  if (multi) {
    std::istringstream in(ctx.word);
    for (int t; in >> t;) mark(t);
  } else {
    mark(ctx.layer);
  }
  if (keysOnly) doc_evaluate(d, d.stage->now);
  snapshot_update(ctx.m);
  snapshot_time(ctx.m);
  return ok;
}

int handle_show(LaterContext& ctx) { return show_preview(ctx, false, false); }
int handle_show_keys(LaterContext& ctx) { return show_preview(ctx, true, false); }
int handle_show_layers(LaterContext& ctx) { return show_preview(ctx, false, true); }
int handle_show_keys_layers(LaterContext& ctx) {
  return show_preview(ctx, true, true);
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

template <typename T>
bool parse_num(const std::string& s, T& out) {
  if (s.empty()) return false;
  char* end = nullptr;
  const double v = std::strtod(s.c_str(), &end);
  if (!end || *end != '\0' || !std::isfinite(v)) return false;
  if constexpr (std::is_integral_v<T>) {
    long iv = std::strtol(s.c_str(), &end, 10);
    if (!end || *end != '\0') return false;
    out = (T)iv;
  } else {
    out = v;
  }
  return true;
}

template <typename Fn>
void each_tab_row(const std::string& text, Fn&& fn) {
  std::istringstream lines(text);
  for (std::string line; std::getline(lines, line);) {
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.empty()) continue;
    std::vector<std::string> cols;
    for (size_t pos = 0;;) {
      const size_t tab = line.find('\t', pos);
      cols.push_back(tab == std::string::npos ? line.substr(pos)
                                              : line.substr(pos, tab - pos));
      if (tab == std::string::npos) break;
      pos = tab + 1;
    }
    fn(cols);
  }
}

std::string unescape_tab_word(const std::string& s) {
  std::string out;
  out.reserve(s.size());
  for (size_t i = 0; i < s.size(); ++i) {
    if (s[i] == '\\' && i + 1 < s.size()) {
      const char n = s[++i];
      out.push_back(n == 't' ? '\t' : n == 'n' ? '\n' : n == 'r' ? '\r' : n);
    } else {
      out.push_back(s[i]);
    }
  }
  return out;
}

// word: "layer\tprop\tfrom\tto\tvalue\teasing\n..." per line.
int handle_slide_keys(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  struct Entry {
    int layer;
    std::string prop, easing, word;
    double from, to, val;
    bool isWord;
  };
  std::vector<Entry> entries;
  each_tab_row(ctx.word, [&](const auto& c) {
    int t = 0;
    double from = 0, to = 0, val = 0;
    if (c.size() >= 5 && parse_num(c[0], t) && parse_num(c[2], from) &&
        parse_num(c[3], to) && parse_num(c[4], val)) {
      const bool isWord = doc_is_word_prop(d, t, c[1].c_str());
      std::string w;
      if (isWord) {
        double exact = from;
        doc_resolve_key_at(d, t, c[1].c_str(), from, &exact);
        w = doc_word_at(d, t, c[1].c_str(), exact);
      }
      entries.push_back({t, c[1], c.size() >= 6 ? c[5] : "", w, from, to, val,
                         isWord});
    }
  });
  std::vector<bool> removed(entries.size(), false);
  for (size_t i = 0; i < entries.size(); ++i)
    removed[i] = doc_unkey(d, entries[i].layer, entries[i].prop.c_str(),
                           entries[i].from);
  std::map<std::pair<int, std::string>, std::vector<double>> placed;
  for (size_t i = 0; i < entries.size(); ++i) {
    if (!removed[i]) continue;
    const Entry& e = entries[i];
    auto& used = placed[{e.layer, e.prop}];
    double target = std::clamp(e.to, 0.0, 1e6);
    while (std::any_of(used.begin(), used.end(),
                       [&](double u) { return std::fabs(u - target) < 1e-6; }))
      target += 1e-4;
    used.push_back(target);
    const char* ease = e.easing.empty() ? "Linear" : e.easing.c_str();
    const bool replaceStayed = doc_keys(d, e.layer, e.prop.c_str()) == 0;
    // Write exact target timestamps so collision offsets are never snapped back onto an earlier key.
    if (e.isWord) {
      if (doc_knows(d, e.layer, e.prop.c_str(), nullptr, e.word.c_str(), false))
        doc_write_word_key(d, e.layer, e.prop.c_str(), target, e.word.c_str(),
                           ease, replaceStayed);
    } else {
      double v = e.val;
      if (doc_knows(d, e.layer, e.prop.c_str(), &v, nullptr, true))
        doc_write_key(d, e.layer, e.prop.c_str(), target, v, ease,
                      replaceStayed);
    }
  }
  return 1;
}

// word: "layer\tprop\tat\n..." per line.
int handle_unkey_batch(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  each_tab_row(ctx.word, [&](const auto& c) {
    int t = 0;
    double at = 0;
    if (c.size() >= 3 && parse_num(c[0], t) && parse_num(c[2], at))
      doc_unkey(d, t, c[1].c_str(), at);
  });
  return 1;
}

// word: "layer\tprop\tat\tvalue[\teasing[\tsrcLayer:srcAt]]\n..." per line.
int handle_paste_keys(LaterContext& ctx) {
  Doc& d = doc(ctx.m);
  struct PasteEntry {
    int layer;
    std::string prop, word, easing;
    double at, val;
    bool isWord;
  };
  // Pass 1: resolve all source word values before any writes so overlapping
  // timestamps (e.g. Alt-drag duplicate) never read back overwritten values.
  std::vector<PasteEntry> entries;
  each_tab_row(ctx.word, [&](const auto& c) {
    int t = 0;
    double at = 0, val = 0;
    if (c.size() < 4 || !parse_num(c[0], t) || !parse_num(c[2], at)) return;
    const std::string easing = c.size() >= 5 ? c[4] : "";
    if (doc_is_word_prop(d, t, c[1].c_str())) {
      std::string w = unescape_tab_word(c[3]);
      if (c.size() >= 6) {
        const size_t sep = c[5].find(':');
        int srcL = 0;
        double srcT = 0;
        double exact = 0;
        if (sep != std::string::npos &&
            parse_num(c[5].substr(0, sep), srcL) &&
            parse_num(c[5].substr(sep + 1), srcT) && doc_knows(d, srcL) &&
            doc_resolve_key_at(d, srcL, c[1].c_str(), srcT, &exact)) {
          w = doc_word_at(d, srcL, c[1].c_str(), exact);
        }
      }
      entries.push_back({t, c[1], std::move(w), easing, at, 0.0, true});
    } else if (parse_num(c[3], val)) {
      entries.push_back({t, c[1], "", easing, at, val, false});
    }
  });
  // Pass 2: apply writes and explicitly set easing (clearing stale easing on Linear).
  for (const PasteEntry& e : entries) {
    if (e.isWord) {
      if (doc_key_word(d, e.layer, e.prop.c_str(), e.at, e.word.c_str(),
                       e.easing.c_str()))
        doc_easing(d, e.layer, e.prop.c_str(), e.at, e.easing.c_str());
    } else if (doc_key(d, e.layer, e.prop.c_str(), e.at, e.val)) {
      doc_easing(d, e.layer, e.prop.c_str(), e.at, e.easing.c_str());
    }
  }
  return 1;
}

// word: "layer\tprop\tat\teasing\n..." per line.
int handle_set_easings(LaterContext& ctx) {
  int ok = 1;
  each_tab_row(ctx.word, [&](const auto& c) {
    int t = 0;
    double at = 0;
    if (c.size() < 4 || !parse_num(c[0], t) || !parse_num(c[2], at) ||
        !easing_is(ctx.m, t, c[1].c_str(), at, c[3].c_str()))
      ok = 0;
  });
  return ok;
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
