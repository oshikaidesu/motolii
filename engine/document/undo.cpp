#include "document/undo.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <iomanip>
#include <sstream>
#include <string_view>
#include <unordered_set>
#include <vector>

#include "community/quickjs/script.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "motion/easing_curves.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace {

// Records what an undo step changed, so that the app can be told. Each property
// (layer, name) that the changeset touches goes in d.changes.changed, and each
// touched layer goes in d.changes.touched. d.changes.layers_changed is set when
// a layer came or went, that is when its kind was written or removed. The
// changeset is SQLite's own record of the step, so no change is missed.
void doc_note(Doc& d, int size, void* changeset) {
  sqlite3_changeset_iter* it = nullptr;
  if (sqlite3changeset_start(&it, size, changeset) != SQLITE_OK) return;
  int last = -1;
  while (sqlite3changeset_next(it) == SQLITE_ROW) {
    const char* table = nullptr;
    int columns = 0, op = 0, indirect = 0;
    sqlite3changeset_op(it, &table, &columns, &op, &indirect);
    // A change to any table other than keyframe sets layers_changed. A change
    // to the easing table can alter any layer, so -1 is recorded, which means
    // every layer.
    if (!table || strcmp(table, "keyframe")) {
      d.changes.layers_changed = true;
      if (table && !strcmp(table, "easing")) d.changes.touched.push_back(-1);
      continue;
    }
    // Columns 0 and 1 of a keyframe row are the layer and the name. An insert
    // has them in the new row and any other change in the old row.
    sqlite3_value *layer = nullptr, *name = nullptr;
    (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 0,
                                                                        &layer);
    (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 1,
                                                                        &name);
    if (!layer || !name) continue;
    const std::string n = (const char*)sqlite3_value_text(name);
    d.changes.changed.insert({sqlite3_value_int(layer), n});
    // Column 3 is the value; it is in the new row only when it changed.
    sqlite3_value* value = nullptr;
    if (op != SQLITE_UPDATE ||
        (sqlite3changeset_new(it, 3, &value) == SQLITE_OK && value &&
         sqlite3_value_type(value) == SQLITE_TEXT))
      d.changes.reshaped.insert(sqlite3_value_int(layer));
    if (sqlite3_value_int(layer) != last)
      d.changes.touched.push_back(last = sqlite3_value_int(layer));
    // A kind written or removed means that a layer came or went.
    if (n == "kind" && op != SQLITE_UPDATE) d.changes.layers_changed = true;
  }
  sqlite3changeset_finalize(it);
}

// Structural properties that alter scene hierarchy, depth/bevel mode, or
// mattes even if not read as a simple scalar in build_layer.
bool is_structural_property(std::string_view name) {
  return name == "kind" || name == "scale_z" || name == "clip" ||
         name == "parent" || name == "cel" || name == "order" ||
         name == "duration";
}

// Returns true when every row in `changeset` is a numeric keyframe edit on
// already-built layers whose properties are not recorded in any layer's
// DocBuildDeps, collecting touched layers for doc_forget_keys + doc_evaluate.
bool changeset_is_eval_only(Doc& d, int size, void* changeset,
                            std::vector<int>& touched_layers) {
  if (size <= 0 || !changeset || !d.stage) return false;
  sqlite3_changeset_iter* it = nullptr;
  if (sqlite3changeset_start(&it, size, changeset) != SQLITE_OK) return false;
  bool pure = true;
  std::unordered_set<int> seen;
  while (pure && sqlite3changeset_next(it) == SQLITE_ROW) {
    const char* table = nullptr;
    int columns = 0, op = 0, indirect = 0;
    sqlite3changeset_op(it, &table, &columns, &op, &indirect);
    if (!table || strcmp(table, "keyframe") != 0) {
      pure = false;
      break;
    }
    sqlite3_value *layer_v = nullptr, *name_v = nullptr;
    (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(
        it, 0, &layer_v);
    (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(
        it, 1, &name_v);
    if (!layer_v || !name_v) {
      pure = false;
      break;
    }
    const int layer = sqlite3_value_int(layer_v);
    const char* name_c = (const char*)sqlite3_value_text(name_v);
    const auto shown = d.on_stage.shown.find(layer);
    if (layer <= 0 || !name_c || shown == d.on_stage.shown.end() ||
        is_structural_property(name_c) ||
        doc_needs_match_for(d, layer, name_c)) {
      pure = false;
      break;
    }
    sqlite3_value *old_val = nullptr, *new_val = nullptr;
    if (op != SQLITE_INSERT) sqlite3changeset_old(it, 3, &old_val);
    if (op != SQLITE_DELETE) sqlite3changeset_new(it, 3, &new_val);
    if ((old_val && sqlite3_value_type(old_val) == SQLITE_TEXT) ||
        (new_val && sqlite3_value_type(new_val) == SQLITE_TEXT)) {
      pure = false;
      break;
    }
    // Mesh shapes allocate their edge material only when stroke_width > 0.
    if (shown->second.drawn && shown->second.drawn->cut &&
        doc_prop_base(name_c) == "stroke_width") {
      const double ov = old_val ? sqlite3_value_double(old_val) : 0.0;
      const double nv = new_val ? sqlite3_value_double(new_val) : 0.0;
      if ((ov > 0.0) != (nv > 0.0)) {
        pure = false;
        break;
      }
    }
    if (seen.insert(layer).second) touched_layers.push_back(layer);
  }
  sqlite3changeset_finalize(it);
  return pure && !touched_layers.empty();
}

std::string json_escape(std::string_view s) {
  std::string out;
  out.reserve(s.size() + 2);
  out.push_back('"');
  for (unsigned char c : s) {
    if (c == '"')
      out += "\\\"";
    else if (c == '\\')
      out += "\\\\";
    else if (c == '\n')
      out += "\\n";
    else if (c == '\r')
      out += "\\r";
    else if (c == '\t')
      out += "\\t";
    else if (c < 0x20) {
      char buf[8];
      std::snprintf(buf, sizeof(buf), "\\u%04x", (unsigned)c);
      out += buf;
    } else {
      out.push_back((char)c);
    }
  }
  out.push_back('"');
  return out;
}

std::string json_sqlite_val(sqlite3_value* v) {
  if (!v) return "null";
  switch (sqlite3_value_type(v)) {
    case SQLITE_NULL:
      return "null";
    case SQLITE_INTEGER:
      return std::to_string((long long)sqlite3_value_int64(v));
    case SQLITE_FLOAT: {
      const double x = sqlite3_value_double(v);
      if (!std::isfinite(x)) return "null";
      std::ostringstream os;
      os << std::setprecision(12) << x;
      return os.str();
    }
    case SQLITE_TEXT: {
      const char* t = (const char*)sqlite3_value_text(v);
      return json_escape(t ? t : "");
    }
    default:
      return "null";
  }
}

void ensure_history_table(sqlite3* file) {
  if (!file) return;
  sqlite3_exec(
      file,
      "create table if not exists history_step("
      "n integer primary key, made real, summary text, changes text);",
      nullptr, nullptr, nullptr);
}

// Extracts human- & spreadsheet-readable structured diffs from a SQLite
// changeset so edit history persists cleanly across restarts.
void build_history_record(int size, void* changeset, std::string& summary,
                          std::string& json) {
  summary.clear();
  json = "[";
  if (size <= 0 || !changeset) {
    json += "]";
    return;
  }
  sqlite3_changeset_iter* it = nullptr;
  if (sqlite3changeset_start(&it, size, changeset) != SQLITE_OK) {
    json += "]";
    return;
  }
  bool first = true;
  std::vector<int> layers;
  std::vector<std::string> props;
  while (sqlite3changeset_next(it) == SQLITE_ROW) {
    const char* table = nullptr;
    int columns = 0, op = 0, indirect = 0;
    sqlite3changeset_op(it, &table, &columns, &op, &indirect);
    if (!table) continue;
    const char* opName = op == SQLITE_INSERT   ? "insert"
                         : op == SQLITE_UPDATE ? "update"
                         : op == SQLITE_DELETE ? "delete"
                                               : "other";
    if (!strcmp(table, "keyframe")) {
      sqlite3_value *lv = nullptr, *nv = nullptr, *av = nullptr, *ov = nullptr,
                    *vv = nullptr;
      (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 0,
                                                                          &lv);
      (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 1,
                                                                          &nv);
      (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 2,
                                                                          &av);
      if (op != SQLITE_INSERT) sqlite3changeset_old(it, 3, &ov);
      if (op != SQLITE_DELETE) sqlite3changeset_new(it, 3, &vv);
      const int layer = lv ? sqlite3_value_int(lv) : 0;
      const char* nc = nv ? (const char*)sqlite3_value_text(nv) : "";
      const std::string name = nc ? nc : "";
      const double at = av ? sqlite3_value_double(av) : 0.0;
      if (std::find(layers.begin(), layers.end(), layer) == layers.end())
        layers.push_back(layer);
      if (!name.empty() &&
          std::find(props.begin(), props.end(), name) == props.end())
        props.push_back(name);
      if (!first) json.push_back(',');
      first = false;
      std::ostringstream row;
      row << "{\"op\":" << json_escape(opName)
          << ",\"table\":\"keyframe\",\"layer\":" << layer
          << ",\"name\":" << json_escape(name)
          << ",\"at\":" << std::setprecision(9) << at
          << ",\"old\":" << json_sqlite_val(ov)
          << ",\"new\":" << json_sqlite_val(vv) << "}";
      json += row.str();
    } else if (!strcmp(table, "easing")) {
      sqlite3_value *nv = nullptr, *ov = nullptr, *vv = nullptr;
      (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 0,
                                                                          &nv);
      if (op != SQLITE_INSERT) sqlite3changeset_old(it, 1, &ov);
      if (op != SQLITE_DELETE) sqlite3changeset_new(it, 1, &vv);
      const char* nc = nv ? (const char*)sqlite3_value_text(nv) : "";
      const std::string name = nc ? nc : "";
      if (!first) json.push_back(',');
      first = false;
      json += "{\"op\":" + json_escape(opName) +
              ",\"table\":\"easing\",\"name\":" + json_escape(name) +
              ",\"old\":" + json_sqlite_val(ov) +
              ",\"new\":" + json_sqlite_val(vv) + "}";
    }
  }
  sqlite3changeset_finalize(it);
  json.push_back(']');

  std::ostringstream sum;
  if (!layers.empty()) {
    for (size_t i = 0; i < layers.size() && i < 3; ++i) {
      if (i) sum << ',';
      sum << (layers[i] == 0 ? "Stage" : ("L" + std::to_string(layers[i])));
    }
    if (layers.size() > 3) sum << "+";
    if (!props.empty()) {
      sum << ": ";
      for (size_t i = 0; i < props.size() && i < 4; ++i) {
        if (i) sum << ", ";
        sum << props[i];
      }
      if (props.size() > 4) sum << ", ...";
    }
  } else {
    sum << "Edit";
  }
  summary = sum.str();
}

}  // namespace

bool doc_upgrade(sqlite3* file, const std::string& schema, std::string& why) {
  int version = -1;
  sqlite3_stmt* q = nullptr;
  const std::string ask = "pragma " + schema + ".user_version";
  if (sqlite3_prepare_v2(file, ask.c_str(), -1, &q, nullptr) == SQLITE_OK &&
      sqlite3_step(q) == SQLITE_ROW)
    version = sqlite3_column_int(q, 0);
  sqlite3_finalize(q);
  if (version > 1)
    return why = "the document was made by a newer Motolii (version " +
                 std::to_string(version) + ")",
           false;
  if (version == 1) return true;
  // Fresh project: stamp schema version 1 directly (no legacy table shims).
  const std::string stamp = "pragma " + schema + ".user_version = 1;";
  if (sqlite3_exec(file, stamp.c_str(), nullptr, nullptr, nullptr) == SQLITE_OK)
    return true;
  why = std::string("the document could not be initialized: ") +
        sqlite3_errmsg(file);
  return false;
}
void doc_settle(Doc& d) {
  const int changes = sqlite3_total_changes(d.file);
  if (!d.act.write_ahead || d.act.depth || changes == d.act.settled) return;
  d.act.settled = changes;
  sqlite3_wal_checkpoint_v2(d.file, "main", SQLITE_CHECKPOINT_TRUNCATE, nullptr,
                            nullptr);
}

void doc_close_file(Doc& d) {
  if (!d.file) return;
  if (d.act.write_ahead)
    sqlite3_exec(d.file, "pragma main.journal_mode = delete", nullptr, nullptr,
                 nullptr);
  sqlite3_close(d.file);
  d.file = nullptr;
}

Doc* doc_open(Stage& s, const char* path) {
  Doc* d = new Doc;
  if (sqlite3_open(path, &d->file) != SQLITE_OK) return nullptr;
  // Keep temporary sorts, a 16 MiB page cache, and 64 MiB mmap in RAM so
  // project reads avoid disk syscalls.
  sqlite3_exec(d->file,
               "pragma temp_store = memory;"
               "pragma cache_size = -16000;"
               "pragma mmap_size = 67108864;",
               nullptr, nullptr, nullptr);
  // SQL function bezier(u, x1, y1, x2, y2): how far a cubic Bezier easing with
  // handles (x1, y1) and (x2, y2) has gone at u. It is the same function the
  // built-in Bezier easing uses, and an easing defined in the project can call
  // it.
  sqlite3_create_function(
      d->file, "bezier", 5, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nullptr,
      [](sqlite3_context* c, int, sqlite3_value** v) {
        sqlite3_result_double(
            c, interp_bezier(interp_clamp(sqlite3_value_double(v[1]), 0.0, 1.0),
                             sqlite3_value_double(v[2]),
                             interp_clamp(sqlite3_value_double(v[3]), 0.0, 1.0),
                             sqlite3_value_double(v[4]),
                             sqlite3_value_double(v[0])));
      },
      nullptr, nullptr);
  // SQL function anime(text, u): how far an anime.js easing has gone at u,
  // written as anime.js writes it, for example anime('outElastic(1, .3)', u).
  // Implemented in script.h. An invalid easing raises an SQL error.
  sqlite3_create_function(
      d->file, "anime", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nullptr,
      [](sqlite3_context* c, int, sqlite3_value** v) {
        static const std::string bundle =
            (doc_engine("third_party/anime") / "anime.umd.min.js")
                .generic_string();
        std::string error;
        const double went =
            anime_ease(bundle, (const char*)sqlite3_value_text(v[0]),
                       sqlite3_value_double(v[1]), &error);
        if (error.empty())
          sqlite3_result_double(c, went);
        else
          sqlite3_result_error(c, error.c_str(), -1);
      },
      nullptr, nullptr);
  // SQL functions easing(text, u) and way(text, u): how far the easing named by
  // `text` has gone at u, for example easing('Cyclic', u) or easing('Bezier .2
  // 0 0 1', u). Easings can therefore be layered over one another: one through
  // another, multiplied or added, as GSAP's CustomWiggle does with timingEase
  // and amplitudeEase and F-Curve modifier stack and Noise do.
  // Each easing begins at its first keyframe and ends at the next, so what they
  // make does too. `way` is the old name of `easing`. It stays registered
  // because projects and shelves/ease/*.way written before the rename call it
  // (rename_words.md section 3).
  static void (*const ease_by)(sqlite3_context*, int, sqlite3_value**) =
      [](sqlite3_context* c, int, sqlite3_value** v) {
        const char* text = (const char*)sqlite3_value_text(v[0]);
        const std::string said = text ? text : "";
        const double u = sqlite3_value_double(v[1]);
        Interp kind;
        // Outside the open interval (0, 1) the value is returned as it is, so
        // an overshoot beyond the ends stays an overshoot.
        sqlite3_result_double(c, u <= 0.0 || u >= 1.0 ? u
                                 : interp_said(said, &kind) == 0
                                     ? interp_ease(kind, u)
                                     : doc_went_by(*(Doc*)sqlite3_user_data(c),
                                                   said, u, u, 1.0, 0.0, 1.0));
      };
  for (const char* name : {"easing", "way"})
    sqlite3_create_function(d->file, name, 2,
                            SQLITE_UTF8 | SQLITE_DETERMINISTIC, d, ease_by,
                            nullptr, nullptr);
  // Wait up to 2 seconds if another program has the project file locked.
  sqlite3_busy_timeout(d->file, 2000);
  if (std::string why; !doc_upgrade(d->file, "main", why))
    return std::fprintf(stderr, "%s: %s\n", path, why.c_str()), nullptr;
  // In the keyframe table, `easing` is the easing used from that keyframe to
  // the next. The easing table holds the easings defined in this project. The
  // layer table only hands out layer numbers. Because it is autoincrement, a
  // number is never given again. The last statement fills it from the highest
  // layer number in a file that has none. The setting table holds the app's
  // choices for this project. They are not undo steps (see doc_setting).
  if (sqlite3_exec(
          d->file,
          "create table if not exists keyframe(layer integer, name text, at "
          "numeric, value, easing text, primary key(layer, name, at)) without "
          "rowid;"
          "create table if not exists easing(name text primary key, expression "
          "text) without rowid;"
          "create table if not exists undo_step(n integer primary key, change "
          "blob, undone integer default 0, made real);"
          "create table if not exists history_step(n integer primary key, "
          "made real, summary text, changes text);"
          "create table if not exists layer(id integer primary key "
          "autoincrement);"
          "create table if not exists setting(name text primary key, value "
          "text) without rowid;"
          "insert into layer(id) select max(layer) from keyframe where (select "
          "count(*) from layer) = 0 having max(layer) is not null",
          nullptr, nullptr, nullptr) != SQLITE_OK)
    return nullptr;
  d->stage = &s;
  // Evaluate the project on every frame while it plays.
  s.playing[d] = [d](double now) { doc_evaluate(*d, now); };
  // Build the stage from the project. A failure is printed but the project
  // opens.
  if (!doc_match(*d)) std::printf("%s\n", d->error.c_str());
  return d;
}

void doc_act(Doc& d) {
  if (d.act.depth++) return;
  // "main." because without it SQLite changes the attached presets' files too.
  // Refused while a statement is still reading: it is asked again next step.
  if (!d.act.write_ahead) {
    sqlite3_stmt* mode = nullptr;
    if (sqlite3_prepare_v2(d.file, "pragma main.journal_mode = wal", -1, &mode,
                           nullptr) == SQLITE_OK &&
        sqlite3_step(mode) == SQLITE_ROW)
      d.act.write_ahead =
          !strcmp((const char*)sqlite3_column_text(mode, 0), "wal");
    sqlite3_finalize(mode);
    // NORMAL cannot corrupt a file that has the log
    // (sqlite.org/pragma.html#pragma_synchronous): a power cut may lose the
    // steps since doc_settle, not the project.
    if (d.act.write_ahead)
      sqlite3_exec(d.file, "pragma main.synchronous = normal", nullptr, nullptr,
                   nullptr);
  }
  sqlite3_exec(d.file, "begin", nullptr, nullptr, nullptr);
  sqlite3session_create(d.file, "main", &d.act.session);
  sqlite3session_attach(d.act.session, "keyframe");
  sqlite3session_attach(d.act.session, "easing");
  d.act.ok = true;
}
bool doc_acted(Doc& d) {
  if (d.act.depth > 1) {
    --d.act.depth;
    return d.act.ok;
  }
  int size = 0;
  void* changed = nullptr;
  sqlite3session_changeset(d.act.session, &size, &changed);
  sqlite3session_delete(d.act.session);
  d.act.session = nullptr;
  // Record the touched properties before evaluation so solver caches see them
  // immediately, and even on rollback so the app refreshes restored state.
  if (size) doc_note(d, size, changed);
  // Show the changes that were put off on the stage once, all together. Pure
  // numeric value/keyframe edits invalidate only the touched layers and skip
  // doc_match; structural edits fall back to full doc_forget + doc_match.
  bool fast_eval = false;
  if (d.act.unmatched) {
    d.act.unmatched = false;
    if (d.act.ok && size > 0) {
      std::vector<int> fast_layers;
      if (changeset_is_eval_only(d, size, changed, fast_layers)) {
        for (const int t : fast_layers) doc_forget_keys(d, t);
        doc_evaluate(d, d.stage->now);
        fast_eval = true;
      } else {
        doc_forget(d);
        if (d.stage && !doc_match(d)) d.act.ok = false;
      }
    }
  }
  --d.act.depth;
  // A new step discards the steps that were undone and not redone, so history
  // stays a single line.
  if (d.act.ok && size) {
    ensure_history_table(d.file);
    sqlite3_exec(
        d.file,
        "delete from history_step where n in (select n from undo_step where "
        "undone);"
        "delete from undo_step where undone;",
        nullptr, nullptr, nullptr);
    sqlite3_stmt* keep = nullptr;
    // Store the step with the time it was made, in seconds since 1970.
    // doc_edited reads it.
    sqlite3_prepare_v2(d.file,
                       "insert into undo_step(change, made) values(?, "
                       "(julianday('now') - 2440587.5) * 86400.0)",
                       -1, &keep, nullptr);
    sqlite3_bind_blob(keep, 1, changed, size, SQLITE_TRANSIENT);
    sqlite3_step(keep);
    sqlite3_finalize(keep);
    const sqlite3_int64 stepN = sqlite3_last_insert_rowid(d.file);
    std::string summary, changesJson;
    build_history_record(size, changed, summary, changesJson);
    sqlite3_stmt* hst = nullptr;
    if (sqlite3_prepare_v2(
            d.file,
            "insert or replace into history_step(n, made, summary, changes) "
            "values(?, (select made from undo_step where n = ?), ?, ?)",
            -1, &hst, nullptr) == SQLITE_OK) {
      sqlite3_bind_int64(hst, 1, stepN);
      sqlite3_bind_int64(hst, 2, stepN);
      sqlite3_bind_text(hst, 3, summary.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_bind_text(hst, 4, changesJson.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_step(hst);
    }
    sqlite3_finalize(hst);
  }
  sqlite3_free(changed);
  sqlite3_exec(d.file, d.act.ok ? "commit" : "rollback", nullptr, nullptr,
               nullptr);
  // Keep DocMemStore's generation in sync past undo_step/history_step inserts so
  // fast per-layer commits never trigger a redundant full keyframe scan.
  if (fast_eval && d.act.ok && d.dag_state.store.sqlite_changes >= 0)
    d.dag_state.store.sqlite_changes = sqlite3_total_changes(d.file);
  // After a rollback, rebuild the stage from the restored project and keep the
  // error.
  if (!d.act.ok) {
    doc_forget(d);
    const std::string why = d.error;
    if (d.stage) doc_match(d);
    d.error = why;
  }
  return d.act.ok;
}
bool doc_change(Doc& d, char* change, bool later) {
  doc_act(d);
  // If an earlier change in this step was refused, d.error still says why.
  bool ok = d.act.ok;
  // The project cannot be changed while it is being exported.
  if (ok && d.video_export.writing)
    ok = false, d.error =
                    "the document is being written as a film: it is not "
                    "changed until that is done";
  if (ok && !(ok = sqlite3_exec(d.file, change, nullptr, nullptr, nullptr) ==
                   SQLITE_OK))
    d.error = sqlite3_errmsg(d.file);
  sqlite3_free(change);
  // Defer stage rebuild (doc_match) to outermost doc_acted so nested compound
  // edits (explode, SVG/PSD import, relate) rebuild the stage once instead of
  // once per property write. Flush cheap in-memory value caches on nested writes
  // so subsequent reads within the same transaction see the new SQLite rows.
  if (ok && (later || d.act.together || d.act.depth == 1))
    d.act.unmatched = true;
  else if (ok) {
    doc_forget(d);
    d.act.unmatched = true;
  }
  if (!ok) d.act.ok = false;
  return doc_acted(d) && ok;
}

double doc_edited(Doc& d) {
  double all = 0.0, was = -1.0;
  doc_rows(d,
           sqlite3_mprintf(
               "select made from undo_step where made is not null order by n"),
           [&](sqlite3_stmt* row) {
             const double at = sqlite3_column_double(row, 0);
             if (was >= 0.0 && at > was && at - was < 900.0) all += at - was;
             was = at;
           });
  return all;
}
bool doc_undo_step(Doc& d, bool back) {
  int n = 0;
  std::vector<uint8_t> change;
  doc_rows(
      d,
      sqlite3_mprintf(back ? "select n, change from undo_step where not undone "
                             "and change is not null order by n desc limit 1"
                           : "select n, change from undo_step where undone "
                             "order by n limit 1"),
      [&](sqlite3_stmt* row) {
        n = sqlite3_column_int(row, 0);
        change.assign((const uint8_t*)sqlite3_column_blob(row, 1),
                      (const uint8_t*)sqlite3_column_blob(row, 1) +
                          sqlite3_column_bytes(row, 1));
      });
  // Steps whose changeset doc_upgrade cleared are skipped by the query, so undo
  // stops at the upgrade.
  if (!n)
    return d.error = back ? "nothing to undo" : "nothing to do again", false;
  int size = (int)change.size();
  void* apply = change.data();
  // Undo applies the inverse of the changeset. Redo applies it as stored.
  if (back)
    sqlite3changeset_invert((int)change.size(), change.data(), &size, &apply);
  // Any conflict aborts the whole apply.
  const bool ok = sqlite3changeset_apply(
                      d.file, size, apply, nullptr,
                      [](void*, int, sqlite3_changeset_iter*) {
                        return (int)SQLITE_CHANGESET_ABORT;
                      },
                      nullptr) == SQLITE_OK;
  std::vector<int> fast_layers;
  const bool fast =
      ok && changeset_is_eval_only(d, size, apply, fast_layers);
  if (ok) doc_note(d, size, apply);
  if (back) sqlite3_free(apply);
  if (!ok)
    return d.error = "the step does not fit the document as it is", false;
  doc_rows(d, sqlite3_mprintf("update undo_step set undone = %d where n = %d",
                              back ? 1 : 0, n));
  if (fast) {
    for (const int t : fast_layers) doc_forget_keys(d, t);
    doc_evaluate(d, d.stage->now);
    return true;
  }
  doc_forget(d);
  return d.stage ? doc_match(d) : true;
}

std::string doc_history_json(Doc& d) {
  if (!d.file) return "{\"current\":0,\"steps\":[]}";
  ensure_history_table(d.file);
  int currentN = 0;
  std::ostringstream out;
  out << "{\"steps\":[";
  bool first = true;
  doc_rows(
      d,
      sqlite3_mprintf(
          "select u.n, coalesce(u.undone, 0), coalesce(u.made, 0.0), "
          "coalesce(h.summary, ''), coalesce(h.changes, '[]') "
          "from undo_step u left join history_step h on h.n = u.n "
          "where u.change is not null order by u.n"),
      [&](sqlite3_stmt* row) {
        const int n = sqlite3_column_int(row, 0);
        const bool undone = sqlite3_column_int(row, 1) != 0;
        const double made = sqlite3_column_double(row, 2);
        const char* sc = (const char*)sqlite3_column_text(row, 3);
        const char* cc = (const char*)sqlite3_column_text(row, 4);
        if (!undone) currentN = n;
        if (!first) out << ',';
        first = false;
        out << "{\"n\":" << n << ",\"undone\":" << (undone ? "true" : "false")
            << ",\"made\":" << std::setprecision(13) << made
            << ",\"summary\":" << json_escape(sc ? sc : "")
            << ",\"changes\":" << (cc && *cc ? cc : "[]") << "}";
      });
  out << "],\"current\":" << currentN << "}";
  return out.str();
}

bool doc_jump_history(Doc& d, int target_n) {
  if (!d.file) return false;
  if (target_n < 0) return d.error = "invalid history step", false;
  auto current_step = [&]() {
    int cur = 0;
    doc_rows(d,
             sqlite3_mprintf("select coalesce(max(n), 0) from undo_step where "
                             "not undone and change is not null"),
             [&](sqlite3_stmt* row) { cur = sqlite3_column_int(row, 0); });
    return cur;
  };
  int cur = current_step();
  if (cur == target_n) return true;
  if (target_n < cur) {
    while (cur > target_n) {
      if (!doc_undo_step(d, /*back=*/true)) return false;
      const int next = current_step();
      if (next >= cur) return false;
      cur = next;
    }
    return true;
  }
  while (cur < target_n) {
    if (!doc_undo_step(d, /*back=*/false)) return false;
    const int next = current_step();
    if (next <= cur) return false;
    cur = next;
  }
  return true;
}

std::string doc_easing_of(Doc& d, int layer, const char* name, double at) {
  std::string said;
  doc_rows(
      d,
      sqlite3_mprintf("select coalesce(easing, 'Linear') from keyframe where "
                      "layer = %d and name = %Q and at = %!.17g and " DOC_KEYED,
                      layer, name, at, layer, name),
      [&](sqlite3_stmt* row) {
        said = (const char*)sqlite3_column_text(row, 0);
      });
  Interp kind;
  return !said.empty() && interp_said(said, &kind) == 0 ? interp_words(kind)
                                                        : said;
}

}  // namespace motolii
