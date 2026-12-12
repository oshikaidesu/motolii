#include "entry/snapshot.h"

#include <sqlite3.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <iterator>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

#include "base/json.h"
#include "community/quickjs/script.h"
#include "core/layer_traits.h"
#include "document/card_table.h"
#include "document/document.h"
#include "document/edit/arrange.h"
#include "document/edit/layer_edit.h"
#include "document/edit/paths.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/kinds.h"
#include "document/scripts/expressions.h"
#include "document/scripts/recipes.h"
#include "document/undo.h"
#include "entry/motolii_handle.h"
#include "motion/easing_curves.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// A rapidjson writer that never emits a non-finite number.
struct SnapshotWriter : rapidjson::Writer<rapidjson::StringBuffer> {
  using rapidjson::Writer<rapidjson::StringBuffer>::Writer;
  // rapidjson writes nothing for NaN or infinity, which produces invalid JSON
  // such as
  // "[,619,,]" that the app cannot parse. Write 0 instead.
  bool Double(double v) {
    return rapidjson::Writer<rapidjson::StringBuffer>::Double(
        std::isfinite(v) ? v : 0.0);
  }
};

// Splits a space-separated list into words. A null list gives an empty vector.
std::vector<std::string> snapshot_words(const char* said) {
  std::vector<std::string> all;
  std::istringstream in(said ? said : "");
  for (std::string w; in >> w;) all.push_back(w);
  return all;
}

// Returns every property name of a layer: the values it has, those of its
// effect cards, a fixed set of always-present names, and every name that has a
// keyframe.
std::vector<std::string> snapshot_names(Motolii* m, int layer) {
  std::set<std::string> all;
  for (const std::string& n : snapshot_words(motolii_values(m, layer)))
    all.insert(n);
  for (std::string n : snapshot_words(motolii_cards(m, layer))) {
    if (!n.empty() && n.back() == ';') n.pop_back();
    // A card's own name ends in ':'. A value's begins with a small letter,
    // after the ID of the one use it belongs to where it has one
    // ("a1b2c3:js_blur_size").
    if (n.empty() || n.back() == ':' ||
        !std::islower((unsigned char)fx_entry_path(n)[0]))
      continue;
    all.insert(n);
  }
  for (const char* n :
       {"kind", "name", "file", "fill", "blend", "text", "shape", "path",
        "parent", "space", "stroke", "fx", "script", "mosh"})
    all.insert(n);
  // Includes properties that only exist as keyframes, such as a relation's own,
  // for example x_by.
  doc_core_refresh(*m->d);
  if (const core::Layer* l = doc_core_committed_layer(*m->d, layer)) {
    for (const auto& [name, _] : l->properties) all.insert(name);
  }
  return {all.begin(), all.end()};
}

// Writes one layer's part of the document snapshot as a JSON object, of the
// values named `names`. With `numbers_only`, only what a number set anew or a
// keyframe moved can change: how long it lasts, its resting values and its
// keyframes. Its names, cards, words and ranges are left as they were.
// When `numbers_only && !rows_written` (live drag in memory), immutable
// keyframe structure (`stretches`, `keys`, `keyTimes`, `keyEasings`) is
// omitted so `json_parts_keep` preserves existing parts with zero SQLite reads.
void snapshot_layer(Motolii* m, int layer, SnapshotWriter& w,
                    const std::vector<std::string>& names, bool numbers_only,
                    bool rows_written) {
  Doc& d = *m->d;
  doc_core_refresh(d);
  const core::Layer* layerObj = doc_core_committed_layer(d, layer);
  const core::PropertyMap* layerProps =
      layerObj ? &layerObj->properties : nullptr;
  const bool skipStaticKeys = numbers_only && !rows_written;
  w.StartObject();
  w.Key("lasts"), w.Double(doc_lasts(d, layer));
  if (!numbers_only) {
    w.Key("values"), w.String(motolii_values(m, layer));
    w.Key("moving"), w.String(motolii_moving(m, layer));
    w.Key("cards"), w.String(motolii_cards(m, layer));
    w.Key("more"), w.String(motolii_cards_more(m, layer));
    w.Key("fx"), w.String(motolii_fx_titles(m, layer));
    const core::HierarchyIndex& hier = d.core.hierarchy();
    w.Key("groupApply"),
        w.String(hier.is_each(layer) ? "each" : "composite");
    w.Key("groupLinks"), w.StartArray();
    for (int id : hier.linked_of(layer)) w.Int(id);
    w.EndArray();
  }
  if (!skipStaticKeys) {
    // Build `stretches` and distinct `keys` directly from CoreDocument (0 SQL).
    std::string stretches;
    std::vector<double> distinctTimes;
    if (layerProps) {
      struct Stretch {
        double from, to;
        const std::string* name;
        std::string easing;
      };
      std::vector<Stretch> segs;
      for (const auto& [name, prop] : *layerProps) {
        if (!doc_core_is_keyed(prop)) continue;
        const size_t n = prop.key_count();
        for (size_t i = 0; i < n; ++i) distinctTimes.push_back(prop.key_time(i));
        for (size_t i = 0; i + 1 < n; ++i)
          segs.push_back({prop.key_time(i), prop.key_time(i + 1), &name,
                          doc_core_easing_word(prop, i)});
      }
      std::sort(segs.begin(), segs.end(),
                [](const Stretch& a, const Stretch& b) {
                  if (a.from != b.from) return a.from < b.from;
                  return *a.name < *b.name;
                });
      stretches.reserve(segs.size() * 32);
      for (const Stretch& s : segs) {
        char line[64];
        std::snprintf(line, sizeof line, "%.17g\t%.17g\t", s.from, s.to);
        stretches += line;
        stretches += s.easing;
        stretches.push_back('\n');
      }
      std::sort(distinctTimes.begin(), distinctTimes.end());
      distinctTimes.erase(
          std::unique(distinctTimes.begin(), distinctTimes.end()),
          distinctTimes.end());
    }
    w.Key("stretches"), w.String(stretches.c_str(),
                                 (rapidjson::SizeType)stretches.size());
    w.Key("keys"), w.StartArray();
    for (const double at : distinctTimes) w.Double(at);
    w.EndArray();
  }
  if (!numbers_only) {
    w.Key("word"), w.StartObject();
    for (const std::string& n : names) {
      double lo = 0, hi = 0;
      if (motolii_range(m, layer, n.c_str(), &lo, &hi)) continue;
      if (const std::string s = motolii_word(m, layer, n.c_str()); !s.empty())
        w.Key(n.c_str()), w.String(s.c_str());
    }
    w.EndObject();
  }
  // Resting values: the value at time 0. A property missing here has its
  // default value, the document's "usual", if its layer kind defines one.
  w.Key("value"), w.StartObject();
  // A parameter driven by a macro is written as the macro produces it (see
  // document/scripts/expressions.h).
  // A value held by a drag and without keyframes is written as it is held, so
  // the bars and numbers follow the drag as the stage does (doc_number reads it
  // the same way).
  const DocHeld& held = d.held;
  for (const std::string& n : names)
    if (double v = 0; doc_value(d, layer, n.c_str(), 0, &v)) {
      if (const auto t = held.tried.find(n);
          held.layer == layer && t != held.tried.end()) {
        const auto pit = layerProps ? layerProps->find(std::string_view(n))
                                    : core::PropertyMap::const_iterator{};
        if (!layerProps || pit == layerProps->end() ||
            !doc_core_is_keyed(pit->second))
          v = t->second;
      }
      doc_macro_over(d, layer, n.c_str(), 0, &v), w.Key(n.c_str()),
          w.Double(v);
    }
  w.EndObject();
  if (doc_has_signals(d, layer)) {
    w.Key("base"), w.StartObject();
    for (const std::string& n : names) {
      double base = 0;
      if (doc_signal_base(d, layer, n.c_str(), 0,
                          doc_usual_on(d, layer, n.c_str()), &base))
        w.Key(n.c_str()), w.Double(base);
    }
    w.EndObject();
  }
  if (!numbers_only) {
    w.Key("range"), w.StartObject();
    for (const std::string& n : names)
      if (double lo = 0, hi = 0; motolii_range(m, layer, n.c_str(), &lo, &hi))
        w.Key(n.c_str()), w.StartArray(), w.Double(lo), w.Double(hi),
            w.EndArray();
    w.EndObject();
    w.Key("words"), w.StartObject();
    for (const std::string& n : names)
      if (const std::string s = motolii_words(m, layer, n.c_str()); !s.empty())
        w.Key(n.c_str()), w.String(s.c_str());
    w.EndObject();
    w.Key("reading"), w.StartObject();
    for (const std::string& n : names)
      w.Key(n.c_str()), w.String(motolii_reading(m, layer, n.c_str()));
    w.EndObject();
    // How each property is displayed to the user: the built-in table plus any a
    // script defines (layer-scoped so `pub_*` resolves on this layer).
    w.Key("shown"), w.StartObject();
    for (const std::string& n : names) {
      if (const DocShown* s = doc_shown_of(d, layer, n.c_str())) {
        char line[512] = "";
        std::snprintf(line, sizeof line, "%s\t%s\t%s\t%g\t%g\t%s\t%d", s->look,
                      s->unit, s->label, s->low, s->high,
                      s->fold ? s->fold : "", (int)s->open);
        if (line[0]) w.Key(n.c_str()), w.String(line);
      }
    }
    w.EndObject();
  }
  // For each property that has keyframes, read directly from CoreDocument.
  std::vector<std::pair<const std::string*, const core::Property*>> keyed;
  if (layerProps && !layerProps->empty()) {
    for (const std::string& n : names) {
      if (const auto pit = layerProps->find(std::string_view(n));
          pit != layerProps->end() && doc_core_is_keyed(pit->second)) {
        keyed.emplace_back(&n, &pit->second);
      }
    }
  }
  const auto per_key = [&](const char* key, const auto& one) {
    w.Key(key), w.StartObject();
    for (const auto& [n, prop] : keyed) {
      w.Key(n->c_str()), w.StartArray();
      const size_t nKeys = prop->key_count();
      for (size_t i = 0; i < nKeys; ++i) one(*n, *prop, i);
      w.EndArray();
    }
    w.EndObject();
  };
  if (!skipStaticKeys) {
    // The times of those keyframes.
    per_key("keyTimes",
            [&](const std::string&, const core::Property& p, size_t i) {
              w.Double(p.key_time(i));
            });
  }
  // The value at each keyframe.
  per_key("keyValues",
          [&](const std::string& n, const core::Property& p, size_t i) {
            if (double v = 0; doc_value(d, layer, n.c_str(), p.key_time(i), &v))
              w.Double(v);
            else
              w.Null();
          });
  if (!skipStaticKeys) {
    // The easing of the segment that starts at each keyframe, as text.
    per_key("keyEasings",
            [&](const std::string&, const core::Property& p, size_t i) {
              const std::string easing = doc_core_easing_word(p, i);
              w.String(easing.c_str(), (rapidjson::SizeType)easing.size());
            });
  }
  w.EndObject();
}

// Preserves the document's last error text across a snapshot build.
// Building a snapshot is the engine's own reading, not a request from the
// caller. The error from the caller's last refused call must therefore survive
// whatever these reads do. It is saved on construction and restored on
// destruction, so every exit path restores it. This follows SQLite's error-code
// preserving interfaces (https://sqlite.org/c3ref/errcode.html).
struct SnapshotKeepsWhy {
  Doc& d;
  std::string why = d.error;
  ~SnapshotKeepsWhy() { d.error = why; }
};

// Writes the document snapshot's own part: its length, size and work range,
// what changed, and its layers. What is read from rows alone (the time spent
// editing, markers, settings, guides) is written only with `rows_written`.
void snapshot_own(Motolii* m, rapidjson::StringBuffer& out, bool rows_written,
                  const std::string& changes, const int* layers, int n) {
  SnapshotWriter w(out);
  w.StartObject();
  w.Key("seconds"), w.Double(motolii_seconds(m));
  w.Key("rate"), w.Int(motolii_rate(m));
  {
    int wide = 0, high = 0;
    motolii_size_of(m, &wide, &high);
    w.Key("size"), w.StartArray(), w.Int(wide), w.Int(high), w.EndArray();
  }
  w.Key("fits"), w.Bool(motolii_fits(m) != 0);
  {
    double a = 0, b = 0;
    motolii_work_of(m, &a, &b);
    w.Key("work"), w.StartArray(), w.Double(a), w.Double(b), w.EndArray();
  }
  w.Key("point"), w.Double(motolii_point(m));
  if (rows_written) {
    // Seconds spent editing the project, like Alight Motion's Total Edit Time.
    w.Key("edited"), w.Double(doc_edited(*m->d));
    w.Key("marks"), w.String(motolii_marks(m));
    w.Key("markColours"), w.String(motolii_mark_colours(m));
    w.Key("settings"), w.String(motolii_settings(m));
    w.Key("guides"), w.String(motolii_guides(m));
    const std::string history = doc_history_json(*m->d);
    w.Key("history");
    if (!history.empty())
      w.RawValue(history.c_str(), history.size(), rapidjson::kObjectType);
    else
      w.StartObject(), w.EndObject();
  }
  w.Key("changes"), w.String(changes.c_str());
  w.Key("runtimeError"), w.String(m->runtime_error.c_str());
  w.Key("runtimeErrorSeq"), w.Uint64(m->runtime_error_seq);
  w.Key("layers"), w.StartArray();
  for (int i = 0; i < n; ++i) w.Int(layers[i]);
  w.EndArray();
  w.EndObject();
}

// Writes the document snapshot's tables: what a change to a layer's values
// leaves as it was. See snapshot_update for when they are made.
void snapshot_tables(Motolii* m, rapidjson::StringBuffer& out) {
  SnapshotWriter t(out);
  t.StartObject();
  t.Key("easings"), t.String(motolii_easings(m));
  t.Key("easingNames"), t.String(motolii_easing_names(m));
  t.Key("effectNames"), t.String(motolii_effect_names(m));
  // Each easing's shape, sampled at 65 evenly spaced steps of u from 0 to 1, so
  // the app can draw its curve.
  t.Key("easingCurves"), t.StartObject();
  for (const std::string& easing : snapshot_words(motolii_easing_names(m))) {
    t.Key(easing.c_str()), t.StartArray();
    for (int i = 0; i <= 64; ++i)
      t.Double(motolii_easing_at(m, easing.c_str(), i / 64.0));
    t.EndArray();
  }
  t.EndObject();
  // The default value of each numeric property, used when the document does not
  // set it.
  t.Key("usual"), t.StartObject();
  for (const DocValue& v : doc_values)
    if (!v.words) t.Key(v.name), t.Double(doc_usual(*m->d, v.name));
  t.EndObject();
  // The properties each layer kind has, whether or not they are set. Matches
  // doc_knows.
  t.Key("knows"), t.StartObject();
  for (const core::LayerTraits& tr : core::kLayerTraits) {
    if (tr.kind == core::LayerKind::Unknown) continue;
    const char* kind = tr.name;
    std::string all;
    for (const DocValue& v : doc_values)
      if (doc_among(v.kinds, kind))
        all += std::string(all.empty() ? "" : " ") + v.name;
    t.Key(kind), t.String(all.c_str());
  }
  t.EndObject();
  t.EndObject();
}

}  // namespace

void snapshot_update(Motolii* m) {
  Doc& d = *m->d;
  const SnapshotKeepsWhy keep{d};
  std::set<int> again;
  // A table other than keyframe changed (undo.cpp doc_note): an easing of the
  // document may be among them, so the tables are made again.
  const bool tables_touched = d.changes.layers_changed;
  bool all = d.changes.layers_changed || m->snapshots.layers.empty();
  std::string changes = d.changes.layers_changed ? "layers\n" : "";
  for (const auto& [layer, name] : d.changes.changed) {
    changes += std::to_string(layer) + " " + name + "\n";
    if (name == "name") all = true;
    again.insert(layer);
  }
  const std::string shaping = motolii_shaping(m);
  std::set<int> whole = d.changes.reshaped;
  for (const auto& [layer, name] : d.changes.changed) {
    if (doc_among(shaping, name)) {
      whole.insert(layer);
    } else if (!name.empty()) {
      // Dynamic properties (e.g. *_mod_amount/_mod_min/_mod_phase) must trigger
      // a full layer snapshot when first added so moving/values/keyTimes publish them.
      const auto it = m->snapshots.names.find(layer);
      if (it == m->snapshots.names.end() ||
          std::find(it->second.begin(), it->second.end(), name) ==
              it->second.end()) {
        whole.insert(layer);
      }
    }
  }
  d.changes.changed.clear(), d.changes.layers_changed = false;
  d.changes.reshaped.clear();
  // No row written since the snapshot was last made (a value only held by a
  // drag): what is read from rows alone is as it was, and is not read again.
  const bool rows_written = sqlite3_total_changes(d.file) != m->snapshots.rows;
  m->snapshots.rows = sqlite3_total_changes(d.file);
  const std::vector<int> all_layers = doc_layers(d);
  const int* layers = all_layers.data();
  const int n = (int)all_layers.size();
  // Each layer made again, and whether whole.
  std::map<int, std::pair<std::string, bool>> parts;
  const auto build = [&](int layer) {
    const bool numbers_only = !all && !whole.count(layer) &&
                              m->snapshots.names.count(layer) &&
                              m->snapshots.layers.count(layer);
    if (!numbers_only) m->snapshots.names[layer] = snapshot_names(m, layer);
    rapidjson::StringBuffer out;
    SnapshotWriter w(out);
    snapshot_layer(m, layer, w, m->snapshots.names[layer], numbers_only,
                   rows_written);
    parts[layer] = {{out.GetString(), out.GetSize()}, !numbers_only};
  };
  // Layer 0 is the stage itself; its cards are the stage's.
  if (all || again.count(0)) build(0);
  for (int i = 0; i < n; ++i)
    if (all || again.count(layers[i])) build(layers[i]);
  rapidjson::StringBuffer out;
  snapshot_own(m, out, rows_written, changes, layers, n);
  // The tables are most of the bytes and a change to a layer's values leaves
  // them as they were, so they are made again only for a cause: none made yet,
  // a table other than keyframe changed, or the user's own easings or the
  // shelf's files did.
  const int easings = doc_own_easings_made().load(),
            files = files_changed().load();
  const bool tables_due = tables_touched ||
                          easings != m->snapshots.tablesEasings ||
                          files != m->snapshots.tablesFiles;
  rapidjson::StringBuffer tables_out;
  if (tables_due) snapshot_tables(m, tables_out);
  std::lock_guard<std::mutex> hold(m->snapshots.lock);
  const long v = m->snapshots.version + 1;
  bool differed = json_parts_keep(m->snapshots.document,
                                  {out.GetString(), out.GetSize()}, v, false);
  if (tables_due) {
    differed |= json_parts_keep(m->snapshots.document,
                                {tables_out.GetString(), tables_out.GetSize()},
                                v, false);
    m->snapshots.tablesEasings = easings, m->snapshots.tablesFiles = files;
  }
  for (const auto& [layer, made] : parts)
    differed |=
        json_parts_keep(m->snapshots.layers[layer], made.first, v, made.second);
  std::set<int> are(layers, layers + n);
  are.insert(0);
  // Drop the parts of layers that no longer exist.
  for (auto it = m->snapshots.layers.begin(); it != m->snapshots.layers.end();)
    it = are.count(it->first) ? std::next(it) : m->snapshots.layers.erase(it);
  std::erase_if(m->snapshots.names,
                [&](const auto& held) { return !are.count(held.first); });
  // Nothing the app reads changed, so publish no new snapshot.
  if (!differed) return;
  m->snapshots.version = v;
  m->snapshots.pending |= 1;
}

std::string snapshot_stale(Motolii* m) {
  Doc& d = *m->d;
  const SnapshotKeepsWhy keep{d};
  const std::vector<int> all_layers = doc_layers(d);
  const int* layers = all_layers.data();
  const int n = (int)all_layers.size();
  rapidjson::StringBuffer own, tables;
  snapshot_own(m, own, true, "", layers, n);
  snapshot_tables(m, tables);
  std::map<int, std::string> whole;
  const auto make = [&](int layer) {
    rapidjson::StringBuffer out;
    SnapshotWriter w(out);
    snapshot_layer(m, layer, w, snapshot_names(m, layer), false, true);
    whole[layer] = {out.GetString(), out.GetSize()};
  };
  make(0);
  for (int i = 0; i < n; ++i) make(layers[i]);
  std::lock_guard<std::mutex> hold(m->snapshots.lock);
  std::string stale;
  const auto said = [&](const std::string& of, const JsonParts& held,
                        const std::string& json, bool all) {
    for (const std::string& key : json_parts_stale(held, json, all))
      // What changed is an account of the last step, not of the document.
      if (key != "changes") stale += (stale.empty() ? "" : " ") + of + key;
  };
  said("document/", m->snapshots.document, {own.GetString(), own.GetSize()},
       false);
  said("document/", m->snapshots.document,
       {tables.GetString(), tables.GetSize()}, false);
  static const JsonParts none;
  for (const auto& [layer, json] : whole) {
    const auto held = m->snapshots.layers.find(layer);
    said(std::to_string(layer) + "/",
         held == m->snapshots.layers.end() ? none : held->second, json, true);
  }
  for (const auto& [layer, held] : m->snapshots.layers)
    if (!whole.count(layer))
      stale += (stale.empty() ? "" : " ") + std::to_string(layer) + "/gone";
  return stale;
}

void snapshot_time(Motolii* m, uint64_t deferSyncSeq) {
  Doc& d = *m->d;
  const SnapshotKeepsWhy keep{d};
  const double at = m->playback.now;
  const std::vector<int> all_layers = doc_layers(d);
  const int* layers = all_layers.data();
  const int n = (int)all_layers.size();

  // Binary layout: flat doubles for every layer's hot data.
  // [now, count, ids..., records..., load] where each record is 26 doubles:
  //   bounds[8], seen[4], shows[14] (value, driven pairs × 7),
  // and the load is the last frame's two times in ms: the render thread's own
  // and the GPU's.
  std::vector<double> deferredLayout;
  std::vector<double>& layout =
      deferSyncSeq > 0 ? deferredLayout : m->snapshots.timeLayout.back();
  layout.clear();
  layout.reserve(2 + (size_t)n + (size_t)n * 26 + 2);
  layout.push_back(at);
  layout.push_back(n);
  for (int i = 0; i < n; ++i) layout.push_back(layers[i]);
  static const char* show_names[] = {"x",       "y",       "z",      "rotate",
                                     "scale_x", "scale_y", "opacity"};
  for (int i = 0; i < n; ++i) {
    const int t = layers[i];
    double frame[8], box[4];
    if (doc_frame(d, t, at, frame))
      for (double f : frame) layout.push_back(f);
    else
      for (int j = 0; j < 8; ++j) layout.push_back(NAN);
    if (doc_seen_box(d, t, at, box))
      for (double b : box) layout.push_back(b);
    else
      for (int j = 0; j < 4; ++j) layout.push_back(NAN);
    // The values as shown are worked out for the layers the app shows them
    // of: the picked one, the one under the pointer and the watched ones. With
    // thousands of layers, seven for each on every frame is most of the work.
    const bool read = t == m->window.pick || t == m->window.hover ||
                      m->window.watched.count(t);
    for (const char* name : show_names) {
      double v = 0;
      if (read && doc_shows(d, t, name, at, &v))
        layout.push_back(v), layout.push_back(0.0);
      else
        layout.push_back(NAN), layout.push_back(NAN);
    }
  }

  layout.push_back(m->resolution.frame_ms);
  layout.push_back(m->resolution.gpu_ms);

  // JSON detail: selected/watched layers' values/points/handles, plus every
  // camera layer's gizmo so Edit View renders all cameras from Dart.
  rapidjson::StringBuffer out;
  SnapshotWriter w(out);
  w.StartObject();
  w.Key("layer"), w.StartObject();
  for (int i = 0; i < n; ++i) {
    const int t = layers[i];
    const bool picked = t == m->window.pick;
    const bool watched = m->window.watched.count(t);
    const bool isCamera = doc_literal_word(d, t, "kind") == "camera";
    if (!picked && !watched && !isCamera) continue;
    w.Key(std::to_string(t).c_str()), w.StartObject();
    if (const std::string g = doc_gizmo(d, t, at); !g.empty())
      w.Key("gizmo"), w.String(g.c_str());
    if (picked || watched) {
      const auto moving = snapshot_words(motolii_moving(m, t));
      w.Key("value"), w.StartObject();
      for (const std::string& name : moving)
        if (double v = 0; doc_value(d, t, name.c_str(), at, &v))
          doc_macro_over(d, t, name.c_str(), at, &v), w.Key(name.c_str()),
              w.Double(v);
      w.EndObject();
      {
        const bool hasSig = doc_has_signals(d, t);
        bool wroteWord = false;
        for (const std::string& name : moving) {
          if (!doc_is_word_prop(d, t, name.c_str())) continue;
          if (!hasSig && doc_keys(d, t, name.c_str()) <= 0) continue;
          if (!wroteWord) w.Key("word"), w.StartObject(), wroteWord = true;
          const std::string val = doc_word_at(d, t, name.c_str(), at);
          w.Key(name.c_str()),
              w.String(val.c_str(), (rapidjson::SizeType)val.size());
        }
        if (wroteWord) w.EndObject();
      }
      if (doc_has_signals(d, t)) {
        w.Key("base"), w.StartObject();
        for (const std::string& name : moving) {
          double base = 0;
          if (doc_signal_base(d, t, name.c_str(), at,
                              doc_usual_on(d, t, name.c_str()), &base))
            w.Key(name.c_str()), w.Double(base);
        }
        w.EndObject();
      }
    }
    if (picked) {
      std::vector<double> xy(512), of(512);
      int p = doc_points(d, t, at, xy.data(), (int)(xy.size() / 2));
      if (p > (int)(xy.size() / 2)) {
        xy.resize((size_t)p * 2);
        p = doc_points(d, t, at, xy.data(), p);
      }
      w.Key("points"), w.StartArray();
      for (int k = 0; k < 2 * p; ++k) w.Double(xy[(size_t)k]);
      w.EndArray();
      int h = doc_points(d, t, at, xy.data(),
                         (int)(std::min(xy.size(), of.size()) / 2), true,
                         of.data());
      if (h > (int)(xy.size() / 2) || h > (int)(of.size() / 2)) {
        xy.resize((size_t)h * 2);
        of.resize((size_t)h * 2);
        h = doc_points(d, t, at, xy.data(), h, true, of.data());
      }
      w.Key("handles"), w.StartArray();
      for (int k = 0; k < 2 * h; ++k) w.Double(xy[(size_t)k]);
      w.EndArray();
      w.Key("of"), w.StartArray();
      for (int k = 0; k < 2 * h; ++k) w.Double(of[(size_t)k]);
      w.EndArray();
    }
    w.EndObject();
  }
  w.EndObject();
  w.EndObject();
  std::string detail(out.GetString(), out.GetSize());
  if (deferSyncSeq > 0) {
    m->snapshots.deferredTime.push_back(
        {deferSyncSeq, std::move(deferredLayout), std::move(detail)});
    return;
  }
  m->snapshots.deferredTime.clear();
  std::lock_guard<std::mutex> hold(m->snapshots.lock);
  ++m->snapshots.timeVersion;
  // The detail is handed over again only when it differs: with nothing picked
  // or nothing of it moving, every frame's is the same.
  if (detail != m->snapshots.time)
    m->snapshots.time = std::move(detail),
    m->snapshots.timeDetailVersion = m->snapshots.timeVersion;
  m->snapshots.timeLayout.publish();
  m->snapshots.pending |= 2;
}

void snapshot_commit_through(Motolii* m, uint64_t syncSeq) {
  if (!m || m->snapshots.deferredTime.empty()) return;
  Snapshots::DeferredTime latest;
  bool found = false;
  while (!m->snapshots.deferredTime.empty() &&
         m->snapshots.deferredTime.front().syncSeq <= syncSeq) {
    latest = std::move(m->snapshots.deferredTime.front());
    m->snapshots.deferredTime.pop_front();
    found = true;
  }
  if (!found) return;
  m->snapshots.timeLayout.back() = std::move(latest.layout);
  std::lock_guard<std::mutex> hold(m->snapshots.lock);
  ++m->snapshots.timeVersion;
  if (latest.detail != m->snapshots.time)
    m->snapshots.time = std::move(latest.detail),
    m->snapshots.timeDetailVersion = m->snapshots.timeVersion;
  m->snapshots.timeLayout.publish();
  m->snapshots.pending |= 2;
}

void snapshot_notify(Motolii* m) {
  int pending;
  bool (*post)(int64_t, void*) = nullptr;
  int64_t port = 0;
  {
    std::lock_guard<std::mutex> hold(m->snapshots.lock);
    pending = m->snapshots.pending, m->snapshots.pending = 0;
    post = m->snapshots.post;
    port = m->snapshots.port;
  }
  // The set of stage frames cached on disk changed.
  if (const long k = m->playback.cache.told.load();
      k != m->snapshots.cacheNotified)
    pending |= 4, m->snapshots.cacheNotified = k;
  if (!post) return;
  // With nothing new, a null is posted once a second all the same: only a post
  // tells whether the port is still open.
  const auto now = std::chrono::steady_clock::now();
  if (!pending && now - m->snapshots.posted_at < std::chrono::seconds(1))
    return;
  m->snapshots.posted_at = now;
  // Full Dart_CObject layout (dart_native_api.h: 48 bytes with union padding).
  struct {
    int32_t type;
    int64_t as_int64;
    int64_t pad[4];
  } said{pending ? 3 : 0, pending, {0, 0, 0, 0}};
  if (post(port, &said)) return;
  // The port is closed: whoever listened is gone and will never close this
  // engine, so it ends as motolii_close would have it end.
  {
    std::lock_guard<std::mutex> hold(m->snapshots.lock);
    if (m->snapshots.post == post && m->snapshots.port == port)
      m->snapshots.post = nullptr;
  }
  std::lock_guard<std::mutex> hold(m->render_thread.asked_lock);
  m->render_thread.closing = true;
}

}  // namespace motolii
