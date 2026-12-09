#include "entry/calls.h"

#include <rapidjson/stringbuffer.h>
#include <rapidjson/writer.h>
#include <thorvg.h>

#include <cmath>
#include <algorithm>
#include <cstdio>
#include <string>

#include "base/math_expr.h"

#include "document/cards.h"
#include "document/kinds.h"
#include "document/edit/arrange.h"
#include "document/edit/fx_put.h"
#include "document/edit/layer_edit.h"
#include "document/edit/paths.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/expressions.h"
#include "entry/on_render_thread.h"
#include "media/midi_notes.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/path_operations.h"

using filament::math::mat4;
namespace math = filament::math;

namespace motolii {
bool doc_carry_defer_set(bool on);
}  // namespace motolii

namespace {
struct CarryEvalDeferGuard {
  bool active = false;
  bool prev = false;
  explicit CarryEvalDeferGuard(bool enable) : active(enable) {
    if (active) prev = motolii::doc_carry_defer_set(true);
  }
  ~CarryEvalDeferGuard() {
    if (active) motolii::doc_carry_defer_set(prev);
  }
};
}  // namespace

using namespace motolii;

int motolii_add(Motolii* m, const char* kind, const char* file) {
  return on_render_thread(
      m, [=] { return changes(m, (int)(doc_add(doc(m), kind, file))); });
}
int motolii_remove(Motolii* m, int layer) {
  return on_render_thread(
      m, [=] { return changes(m, (int)(doc_remove(doc(m), layer))); });
}
// The number goes through doc_macro_own to invert any expression driving it.
int motolii_set(Motolii* m, int layer, const char* name, double number) {
  return on_render_thread(m, [=] {
    return changes(
        m, (int)(doc_set(
               doc(m), layer, name,
               doc_macro_own(doc(m), layer, name,
                             doc(m).stage ? doc(m).stage->now : 0.0, number))));
  });
}
int motolii_say(Motolii* m, int layer, const char* name, const char* word) {
  return on_render_thread(
      m, [=] { return changes(m, (int)(doc_say(doc(m), layer, name, word))); });
}
// Sets the keyframe, number converted as in motolii_set.
int motolii_key(Motolii* m, int layer, const char* name, double at,
                double number) {
  return on_render_thread(m, [=] {
    return changes(
        m, (int)(doc_key(doc(m), layer, name, at,
                         doc_macro_own(doc(m), layer, name, at, number))));
  });
}
int motolii_key_word(Motolii* m, int layer, const char* name, double at,
                     const char* word, const char* easing) {
  return on_render_thread(m, [=] {
    return changes(
        m, (int)(doc_key_word(doc(m), layer, name, at, word, easing)));
  });
}
// Turns the notes of a MIDI file into keyframes (midi_notes.h, midi_keys).
// Every keyframe uses Hold easing.
int motolii_midi(Motolii* m, int layer, const char* name, const char* file,
                 const char* kind, int channel, double bpm) {
  std::vector<MidiEvent> events = midi_events(file);
  // Rescale times from the file's own tempo to `bpm`.
  if (bpm > 0) {
    const double by = midi_bpm(file) / bpm;
    for (MidiEvent& e : events) e.at *= by;
  }
  const std::map<double, double> keys = midi_keys(events, kind, channel);
  std::vector<double> at, is;
  for (const auto& [t, v] : keys) at.push_back(t), is.push_back(v);
  if (at.empty())
    return on_render_thread(m, [=, said = std::string(kind)] {
      return (doc(m).error = "no " + said + " keys of notes in " + file +
                             " (kinds: velocity pitch count on bool)",
              0);
    });
  // Replace existing keyframes with the file's notes, as one undo step.
  return on_render_thread(m, [=] {
    Doc& d = doc(m);
    doc_act(d);
    const bool ok = doc_stay(d, layer, name, 0.0) &&
                    doc_key_many(d, layer, name, (int)at.size(), at.data(),
                                 is.data(), "Hold");
    return changes(m, (int)(doc_acted(d) && ok));
  });
}

int motolii_effect(Motolii* m, int layer, const char* name, double at) {
  return on_render_thread(m, [=] {
    return changes(m, (int)(doc_effect(doc(m), layer, name, at)));
  });
}
// Evaluates pure arithmetic text (`0-9 . + - * / () e E` and spaces).
int motolii_work_out(Motolii*, const char* sum, double* is) {
  if (!sum || !is) return 0;
  const std::string said(sum);
  if (said.find_first_not_of("0123456789.+-*/()eE ") != std::string::npos)
    return 0;
  double out = 0.0;
  if (!eval_math_expr(sum, out)) return 0;
  *is = out;
  return 1;
}
// Returns 0 (no such property), 1 (own value), or 2 (driven; *is is the own
// value, not the driven one).
int motolii_shows(Motolii* m, int layer, const char* name, double at,
                  double* is) {
  return by_look(m, [=] { return doc_shows(*m->d, layer, name, at, is); });
}
// Layers in stacking order (furthest back first). Returns total count.
int motolii_layers(Motolii* m, int* layers, int room) {
  return by_look(m, [=] {
    const std::vector<int> all = doc_layers(*m->d);
    for (int i = 0; i < room && i < (int)all.size(); ++i)
      layers[i] = all[(size_t)i];
    return (int)all.size();
  });
}
// Synchronous camera-projected exact hit test; non-blocking (16 ms cap).
int motolii_hits_at(Motolii* m, double x, double y, double slop, int* out,
                    int room) {
  if (!m || !m->d || !m->s || !out || room <= 0) return -1;
  std::unique_lock<std::recursive_timed_mutex> holding(
      m->d->lock, std::chrono::milliseconds(16));
  if (!holding.owns_lock()) return -1;
  return doc_hits_at(*m->d, x, y, m->playback.now, slop, out, room);
}
// String valid until the same thread calls again.
const char* motolii_word(Motolii* m, int layer, const char* name) {
  if (!name) return "";
  return by_look(m, [=] {
    if (!strcmp(name, "name")) return (said_word() = doc_name(*m->d, layer)).c_str();
    std::string stored;
    if (doc_word_stored(*m->d, layer, name, stored))
      return (said_word() = std::move(stored)).c_str();
    std::string w = doc_word(*m->d, layer, name);
    if (w.empty()) w = doc_script_default_word(*m->d, layer, name);
    return (said_word() = std::move(w)).c_str();
  });
}
const char* motolii_word_at(Motolii* m, int layer, const char* name,
                            double at) {
  if (!name) return "";
  const char* r = by_look(m, [=] {
    std::string w = doc_word_at(*m->d, layer, name, at);
    if (w.empty()) w = doc_script_default_word(*m->d, layer, name);
    return (said_word() = std::move(w)).c_str();
  });
  return r ? r : "";
}
static std::string escape_tsv_field(const std::string& s) {
  std::string out;
  out.reserve(s.size());
  for (char ch : s) {
    if (ch == '\\') out += "\\\\";
    else if (ch == '\t') out += "\\t";
    else if (ch == '\n') out += "\\n";
    else if (ch == '\r') out += "\\r";
    else out.push_back(ch);
  }
  return out;
}
const char* motolii_sample(Motolii* m, int layer, const char* name, double at) {
  if (!name) return "";
  const char* r = by_look(m, [=] {
    const DocSample s = doc_sample(*m->d, layer, name, at, 0.0);
    char buf[128];
    if (s.is_word) {
      std::snprintf(buf, sizeof(buf), "\t%.6f\t%s", s.u,
                    transition_name(s.how));
      return (said_word() = "word\t" + escape_tsv_field(s.a_word) + "\t" +
                            escape_tsv_field(s.b_word) + buf)
          .c_str();
    }
    std::snprintf(buf, sizeof(buf), "num\t%.17g\t%.17g\t%.6f\t%s", s.a_num,
                  s.b_num, s.u, transition_name(s.how));
    return (said_word() = buf).c_str();
  });
  return r ? r : "";
}
double motolii_lasts(Motolii* m, int layer) {
  return by_look(m, [=] { return doc_lasts(*m->d, layer); });
}
// Returns total keyframe count (may exceed `room`).
int motolii_key_times(Motolii* m, int layer, const char* name, double* at,
                      int room) {
  return by_look(m, [=] {
    const std::vector<double> all = doc_key_times(*m->d, layer, name);
    for (int i = 0; i < room && i < (int)all.size(); ++i)
      at[i] = all[(size_t)i];
    return (int)all.size();
  });
}
// Fills `path` with n×(x, y, rotate_z, scale) samples from `from` to `to`.
int motolii_path(Motolii* m, int layer, int copy, double from, double to, int n,
                 double* path) {
  return by_look(m, [=] {
    if (!doc_knows(doc(m), layer) || n < 1) return 0;
    for (int i = 0; i < n; ++i) {
      const double at = from + (to - from) * i / n;
      const math::mat4 p =
          doc_place(*m->d, layer, at, 0, copy,
                    copy > 0 || doc_staggered(*m->d, layer, at));
      path[4 * i] = p[3][0], path[4 * i + 1] = p[3][1];
      path[4 * i + 2] = std::atan2(p[0][1], p[0][0]) * 360.0 / (double)TAU,
                   path[4 * i + 3] = length(p[0].xyz);
    }
    return n;
  });
}
// Like motolii_path but entries are (x, y, z, scale) in stage units.
int motolii_path3(Motolii* m, int layer, int copy, double from, double to,
                  int n, double* path) {
  return by_look(m, [=] {
    if (!doc_knows(doc(m), layer) || n < 1) return 0;
    for (int i = 0; i < n; ++i) {
      const double at = from + (to - from) * i / n;
      const math::mat4 p =
          doc_place(*m->d, layer, at, 0, copy,
                    copy > 0 || doc_staggered(*m->d, layer, at));
      path[4 * i] = p[3][0], path[4 * i + 1] = p[3][1],
               path[4 * i + 2] = p[3][2], path[4 * i + 3] = length(p[0].xyz);
    }
    return n;
  });
}
// on < 0: read only (not queued). Otherwise sets and returns the new state.
int motolii_keying(Motolii* m, int on) {
  if (!m) return 0;
  if (on < 0) return (int)m->window.keying.load();
  m->window.keying = on != 0;
  return posted(m, "keying",
                [m, on] {
                  m->d->keying.on = on != 0,
                  m->d->keying.from = m->playback.now;
                  m->window.keying = m->d->keying.on;
                }),
         on != 0;
}
int motolii_drag_start(Motolii* m, int layer) {
  return on_render_thread(m, [=] { return (int)doc_hold(doc(m), layer); });
}
// Queued; see doc_carry for `by` semantics.
int motolii_drag_update(Motolii* m, const char* by, double a, double b) {
  if (by && !strncmp(by, "keys:", 5)) {
    return posted(m, "carry keys", [m, spec = std::string(by + 5)] {
      const CarryEvalDeferGuard defer(m->live != nullptr);
      doc_carry_keys(doc(m), spec);
    });
  }
  if (by && !strncmp(by, "say:", 4)) {
    const char* eq = strchr(by + 4, '=');
    if (eq && eq > by + 4) {
      std::string prop(by + 4, (size_t)(eq - (by + 4)));
      std::string word(eq + 1);
      return posted(m, "carry say:" + prop, [m, prop, word] {
        Doc& d = doc(m);
        const CarryEvalDeferGuard defer(m->live != nullptr);
        if (doc_carry_word(d, prop.c_str(), word.c_str())) {
          d.changes.changed.insert({d.held.layer, ""});
          for (const auto& p : d.held.peers)
            d.changes.changed.insert({p.layer, ""});
        }
      });
    }
  }
  if (!by) return 0;
  return posted(m, std::string("carry ") + by, [m, by = std::string(by), a, b] {
    Doc& d = doc(m);
    const CarryEvalDeferGuard defer(m->live != nullptr);
    if (doc_carry(d, by.c_str(), a, b) && by != "bar" && by != "head" &&
        by != "tail" && by != "span") {
      d.changes.changed.insert({d.held.layer, ""});
      for (const auto& p : d.held.peers)
        d.changes.changed.insert({p.layer, ""});
    }
  });
}
int motolii_work_of(Motolii* m, double* from, double* to) {
  return by_look(m, [=] { return doc_work(*m->d, from, to), 1; });
}
// Format: "x|y position\n" per line.
const char* motolii_guides(Motolii* m) {
  return by_look(m, [=] { return (said_word() = doc_guides(*m->d)).c_str(); });
}
// Format: "time name\n" per line in time order.
const char* motolii_marks(Motolii* m) {
  return by_look(m, [=] { return (said_word() = doc_marks(*m->d)).c_str(); });
}
const char* motolii_mark_colours(Motolii* m) {
  return by_look(
      m, [=] { return (said_word() = doc_mark_colours(*m->d)).c_str(); });
}
// Format: "name value\n" per line.
const char* motolii_settings(Motolii* m) {
  return by_look(m,
                 [=] { return (said_word() = doc_settings(*m->d)).c_str(); });
}
int motolii_fits(Motolii* m) {
  return by_look(m, [=] {
    const int wide = (int)doc_number(*m->d, 0, "wide", 0, (double)m->s->w);
    const int high = (int)doc_number(*m->d, 0, "high", 0, (double)m->s->h);
    return (int)(wide == m->s->w && high == m->s->h);
  });
}
int motolii_size_of(Motolii* m, int* wide, int* high) {
  return by_look(m, [=] { return *wide = m->s->w, *high = m->s->h, 1; });
}
const char* motolii_words(Motolii* m, int layer, const char* name) {
  return by_look(
      m, [=] { return (said_word() = doc_words(*m->d, layer, name)).c_str(); });
}
// All distinct keyframe times of the layer's keyframed properties, ascending.
// Served directly from CoreDocument (`d.core`).
int motolii_layer_key_times(Motolii* m, int layer, double* at, int room) {
  return by_look(m, [=] {
    doc_core_refresh(*m->d);
    const core::Layer* l = doc_core_committed_layer(*m->d, layer);
    if (!l) return 0;
    std::vector<double> times;
    for (const auto& [_, prop] : l->properties) {
      if (!doc_core_is_keyed(prop)) continue;
      const size_t n = prop.key_count();
      for (size_t i = 0; i < n; ++i) times.push_back(prop.key_time(i));
    }
    std::sort(times.begin(), times.end());
    times.erase(std::unique(times.begin(), times.end()), times.end());
    for (int i = 0; i < room && i < (int)times.size(); ++i)
      at[i] = times[(size_t)i];
    return (int)times.size();
  });
}
const char* motolii_moving(Motolii* m, int layer) {
  return by_look(
      m, [=] { return (said_word() = doc_moving(*m->d, layer)).c_str(); });
}
const char* motolii_values(Motolii* m, int layer) {
  return by_look(m,
                 [=] { return (said_word() = doc_has(*m->d, layer)).c_str(); });
}
int motolii_range(Motolii* m, int layer, const char* name, double* low,
                  double* high) {
  return by_look(m,
                 [=] { return (int)doc_range(*m->d, layer, name, low, high); });
}
// Groups changes into one undo step. Previews held back during the group are
// made once when it ends.
int motolii_together(Motolii* m, int on) {
  return on_render_thread(m, [=] {
    if (on < 0) {
      if (!m->d->act.depth) return 0;
      m->d->act.ok = false;
      (void)doc_acted(*m->d);
      if (!m->d->act.depth) m->d->act.together = false;
      m->revision.fetch_add(1, std::memory_order_release);
      try {
        snapshot_update(m), snapshot_time(m);
      } catch (...) {}
      return 1;
    }
    if (on) return doc_act(*m->d), m->d->act.together = true, 1;
    const int done = m->d->act.depth ? (int)doc_acted(*m->d) : 0;
    if (!m->d->act.depth) {
      m->d->act.together = false;
      try {
        snapshot_update(m), snapshot_time(m);
      } catch (...) {}
    }
    return done;
  });
}
// Format: "from\tto\teasing\n" per segment. The app draws; the engine decides.
const char* motolii_layer_stretches(Motolii* m, int layer) {
  return by_look(m, [=] {
    doc_core_refresh(*m->d);
    const core::Layer* l = doc_core_committed_layer(*m->d, layer);
    if (!l) return (said_word() = "").c_str();
    struct Stretch {
      double from, to;
      const std::string* name;
      std::string easing;
    };
    std::vector<Stretch> segs;
    for (const auto& [name, prop] : l->properties) {
      if (!prop.hasNumeric || prop.keyframes.size() < 2) continue;
      for (size_t i = 0; i + 1 < prop.keyframes.size(); ++i) {
        segs.push_back({prop.keyframes[i].time, prop.keyframes[i + 1].time,
                        &name, doc_core_easing_word(prop, i)});
      }
    }
    std::sort(segs.begin(), segs.end(), [](const Stretch& a, const Stretch& b) {
      if (a.from != b.from) return a.from < b.from;
      return *a.name < *b.name;
    });
    std::string all;
    all.reserve(segs.size() * 32);
    for (const Stretch& s : segs) {
      char line[64];
      std::snprintf(line, sizeof line, "%.17g\t%.17g\t", s.from, s.to);
      all += line;
      all += s.easing;
      all.push_back('\n');
    }
    return (said_word() = std::move(all)).c_str();
  });
}

namespace motolii {

namespace {

// Points per stage unit at z=0. Fixed by the 6-unit distance and 30° FoV of
// the stage camera (motolii_open), regardless of the document's own camera.
double point_of(Motolii* m) {
  return m->s->h / (2.0 * 6.0 * std::tan(15.0 * TAU / 360.0));
}

}  // namespace

}  // namespace motolii

double motolii_point(Motolii* m) {
  return by_look(m, [=] { return point_of(m); });
}
// Returns "times from" for converting a property's engine value to the display
// value the app shows: display = engine × times + from.
const char* motolii_reading(Motolii* m, int layer, const char* name) {
  if (!name) return "1 0";
  return by_look(m, [=] {
    const double p = point_of(m), w = m->s->w, h = m->s->h;
    const bool camera = doc_word(*m->d, layer, "kind") == "camera";
    const std::string n = name;
    double times = 1, from = 0;
    const bool isModAmt =
        n.size() > 11 && n.compare(n.size() - 11, 11, "_mod_amount") == 0;
    const bool isModMin =
        n.size() > 8 && n.compare(n.size() - 8, 8, "_mod_min") == 0;
    if (isModAmt || isModMin) {
      const std::string base = n.substr(0, n.size() - (isModAmt ? 11 : 8));
      if (base == "position" || base == "x" || base == "y" || base == "z" ||
          base == "size")
        times = p;
      else if (base == "scale" || base == "scale_x" || base == "scale_y" ||
               base == "scale_z" || base == "opacity")
        times = 100;
      else if (const DocShown* s = doc_shown_of(*m->d, base.c_str())) {
        const std::string look = s->look;
        times = (look == "stage" || look == "down") ? p
                : look == "share"                   ? 100
                                                    : 1;
      }
    } else if (n == "x")
      times = p, from = w / 2;
    else if (n == "y")
      times = -p, from = h / 2;
    else if (n == "z")
      times = p;
    else if (n == "scale_x" || n == "scale_y" || n == "scale_z" ||
             n == "opacity")
      times = 100;
    else if (n == "rotate")
      times = camera ? 1 : -1;
    else if (n == "rotate_x")
      times = camera ? -1 : 1;
    else if (n == "anchor_x")
      times = 50, from = 50;
    else if (n == "anchor_y")
      times = -50, from = 50;
    else if (n == "anchor_z")
      times = -50;
    else if (n == "size")
      times = p;
    else if (const DocShown* s = doc_shown_of(*m->d, name)) {
      const std::string look = s->look;
      times = look == "stage"   ? p
              : look == "down"  ? -p
              : look == "share" ? 100
                                : 1;
    }
    char line[64];
    std::snprintf(line, sizeof line, "%.17g %.17g", times, from);
    return (said_word() = line).c_str();
  });
}
// SVG path of the shape's outline with all operators applied. Coordinates are
// centred at origin, 1 unit high. "" if not a shape.
const char* motolii_shape_svg(Motolii* m, int layer) {
  return by_look(m, [=] {
    return (said_word() = doc_shape_svg(*m->d, layer, /*scaleByHigh=*/false,
                                        /*textAsRect=*/true))
        .c_str();
  });
}
const char* motolii_schema_json() {
  static const std::string kJson = [] {
    rapidjson::StringBuffer buf;
    rapidjson::Writer<rapidjson::StringBuffer> w(buf);
    w.StartObject();
    w.Key("kinds");
    w.String(doc_kinds);
    w.Key("solids");
    w.String(doc_shapes);
    w.Key("props");
    w.StartArray();
    for (const DocValue& v : doc_values) {
      w.StartObject();
      w.Key("name");
      w.String(v.name);
      w.Key("kinds");
      w.String(v.kinds);
      w.Key("word");
      w.Bool(v.words != nullptr);
      if (v.words != nullptr) {
        if (*v.words) {
          w.Key("words");
          w.String(v.words);
        }
      } else {
        w.Key("low");
        w.Double(v.low);
        w.Key("high");
        w.Double(v.high);
      }
      if (v.moves) {
        w.Key("moves");
        w.Bool(true);
      }
      if (v.open) {
        w.Key("open");
        w.Bool(true);
      }
      w.EndObject();
    }
    w.EndArray();
    w.EndObject();
    return std::string(buf.GetString(), buf.GetSize());
  }();
  return kJson.c_str();
}
