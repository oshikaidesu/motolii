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

#include "base/json.h"
#include "community/quickjs/script.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/shown.h"
#include "document/evaluate/value_at.h"
#include "document/match.h"
#include "motion/easing_curves.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace {

void doc_note(Doc& d, int size, void* changeset) {
  sqlite3_changeset_iter* it = nullptr;
  if (sqlite3changeset_start(&it, size, changeset) != SQLITE_OK) return;
  int last = -1;
  while (sqlite3changeset_next(it) == SQLITE_ROW) {
    const char* table = nullptr;
    int columns = 0, op = 0, indirect = 0;
    sqlite3changeset_op(it, &table, &columns, &op, &indirect);
    // Easing table edits can affect any layer, so record sentinel -1.
    if (!table || strcmp(table, "keyframe")) {
      d.changes.layers_changed = true;
      if (table && !strcmp(table, "easing")) d.changes.touched.push_back(-1);
      continue;
    }
    sqlite3_value *layer = nullptr, *name = nullptr;
    (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 0,
                                                                        &layer);
    (op == SQLITE_INSERT ? sqlite3changeset_new : sqlite3changeset_old)(it, 1,
                                                                        &name);
    if (!layer || !name) continue;
    const char* nameTxt = (const char*)sqlite3_value_text(name);
    if (!nameTxt) continue;
    const std::string n = nameTxt;
    d.changes.changed.insert({sqlite3_value_int(layer), n});
    sqlite3_value* value = nullptr;
    if (op != SQLITE_UPDATE ||
        (sqlite3changeset_new(it, 3, &value) == SQLITE_OK && value &&
         sqlite3_value_type(value) == SQLITE_TEXT))
      d.changes.reshaped.insert(sqlite3_value_int(layer));
    if (sqlite3_value_int(layer) != last)
      d.changes.touched.push_back(last = sqlite3_value_int(layer));
    if (n == "kind" && op != SQLITE_UPDATE) d.changes.layers_changed = true;
  }
  sqlite3changeset_finalize(it);
}

bool is_structural_property(std::string_view name) {
  return name == "kind" || name == "scale_z" || name == "clip" ||
         name == "parent" || name == "cel" || name == "order" ||
         name == "duration";
}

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

std::string json_escape(std::string_view s) { return json_quote(s); }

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
          << ",\"at\":" << std::setprecision(9)
          << (std::isfinite(at) ? at : 0.0)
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
  const std::string stamp = "pragma " + schema + ".user_version = 1;";
  if (sqlite3_exec(file, stamp.c_str(), nullptr, nullptr, nullptr) == SQLITE_OK)
    return true;
  why = std::string("the document could not be initialized: ") +
        sqlite3_errmsg(file);
  return false;
}
void doc_settle(Doc& d) {
  if (!d.file) return;
  const int changes = sqlite3_total_changes(d.file);
  if (!d.act.write_ahead || d.act.depth || changes == d.act.settled) return;
  int pnLog = 0, pnCkpt = 0;
  if (sqlite3_wal_checkpoint_v2(d.file, "main", SQLITE_CHECKPOINT_TRUNCATE,
                                &pnLog, &pnCkpt) == SQLITE_OK &&
      pnLog == pnCkpt)
    d.act.settled = changes;
}

void doc_close_file(Doc& d) {
  if (d.stage) d.stage->causalRollup = nullptr;
  if (!d.file) return;
  if (d.act.write_ahead)
    sqlite3_exec(d.file, "pragma main.journal_mode = delete", nullptr, nullptr,
                 nullptr);
  sqlite3_close(d.file);
  d.file = nullptr;
}

Doc* doc_open(Stage& s, const char* path) {
  Doc* d = new Doc;
  auto fail = [&]() -> Doc* {
    if (d->file) sqlite3_close(d->file), d->file = nullptr;
    delete d;
    return nullptr;
  };
  // Enable URI filenames so read-only preset ATTACH works without -DSQLITE_USE_URI=1.
  if (sqlite3_open_v2(
          path, &d->file,
          SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI,
          nullptr) != SQLITE_OK)
    return fail();
  sqlite3_exec(d->file,
               "pragma temp_store = memory;"
               "pragma cache_size = -16000;"
               "pragma mmap_size = 67108864;",
               nullptr, nullptr, nullptr);
  sqlite3_busy_timeout(d->file, 2000);
  if (std::string why; !doc_upgrade(d->file, "main", why)) {
    std::fprintf(stderr, "%s: %s\n", path, why.c_str());
    return fail();
  }
  // `setting` is excluded from undo sessions; final insert seeds layer autoincrement.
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
    return fail();
  d->stage = &s;
  s.playing[d] = [d](double now) { doc_evaluate(*d, now); };
  // Causal roll-up for NEEDS_FEEDBACK effects so seeks match sequential playback.
  s.causalRollup = [d]() {
    if (!d || !d->stage || d->stage->rollingUp) return;
    Stage& st = *d->stage;
    const double fps = screen_rate(st);
    if (fps <= 0.0) return;
    const int target_frame = (int)std::llround(std::max(0.0, st.now) * fps);
    if (target_frame <= 0) return;

    int min_start = target_frame;
    bool need_rollup = false;
    bool need_stage_viz = false;

    auto inspect_stack = [&](const ScreenStack& stack, int layer_start,
                             bool is_stage) {
      for (const auto& plugin : stack.rack) {
        if (!plugin) continue;
        const FxCaps caps = plugin->caps();
        if (!caps.needsFeedback) continue;
        if (plugin->hasCachedFrame(st, target_frame)) continue;
        const int last_f = plugin->lastFeedbackFrame(st);
        if (last_f == target_frame - 1) continue;
        int start_f = layer_start;
        if (caps.feedbackWindow > 0)
          start_f = std::max(layer_start, target_frame - caps.feedbackWindow);
        if (last_f >= start_f && last_f < target_frame)
          start_f = last_f + 1;
        if (start_f < target_frame) {
          need_rollup = true;
          min_start = std::min(min_start, start_f);
          if (is_stage) need_stage_viz = true;
        }
      }
    };

    {
      std::lock_guard<std::recursive_timed_mutex> hold(d->lock);
      for (const auto& [layer, e] : d->effects.layerFx) {
        if (e.st.rack.empty()) continue;
        const double lstart = doc_number(*d, layer, "start", 0, 0);
        const double ldur = doc_lasts(*d, layer);
        if (!core::range_contains_sec(core::make_finite_range(lstart, ldur),
                                      st.now))
          continue;
        if (doc_number(*d, layer, "visible", 0, 1) <= 0.5) continue;
        const int layer_start =
            (int)std::llround(std::max(0.0, lstart) * fps);
        inspect_stack(e.st, layer_start, false);
      }
      if (!d->effects.screen.rack.empty()) {
        inspect_stack(d->effects.screen, 0, true);
      }
    }

    if (!need_rollup || min_start >= target_frame) return;

    // Cap interactive preview roll-up while keeping exports and exact mode unbounded.
    int max_steps = 1800;
    if (const char* env = std::getenv("MOTOLII_FEEDBACK_MAX_ROLLUP");
        env && *env) {
      char* end = nullptr;
      const long v = std::strtol(env, &end, 10);
      if (end != env && v > 0) max_steps = (int)v;
    } else if (st.desk.w > 0 && !d->solver.exact &&
               !d->video_export.writing) {
      max_steps = 180;
    }
    if (target_frame - min_start > max_steps) {
      min_start = target_frame - max_steps;
    }

    stage_render_causal_rollup(st, min_start, target_frame, fps,
                               need_stage_viz);
  };
  if (path && *path && strcmp(path, ":memory:") != 0) {
    std::error_code ec;
    const auto abs = std::filesystem::absolute(path, ec);
    if (!ec) d->dir = abs.parent_path();
  }
  d->opening = true;
  if (!doc_match(*d)) std::printf("%s\n", d->error.c_str());
  d->opening = false;
  return d;
}

void doc_act(Doc& d) {
  if (d.act.depth++) return;
  // Scope pragma to main so attached read-only presets are untouched.
  if (!d.act.write_ahead) {
    sqlite3_stmt* mode = nullptr;
    if (sqlite3_prepare_v2(d.file, "pragma main.journal_mode = wal", -1, &mode,
                           nullptr) == SQLITE_OK &&
        sqlite3_step(mode) == SQLITE_ROW) {
      const char* jm = (const char*)sqlite3_column_text(mode, 0);
      d.act.write_ahead = jm && !strcmp(jm, "wal");
    }
    sqlite3_finalize(mode);
    // NORMAL is crash-safe in WAL mode.
    if (d.act.write_ahead)
      sqlite3_exec(d.file, "pragma main.synchronous = normal", nullptr, nullptr,
                   nullptr);
  }
  d.act.ok =
      sqlite3_exec(d.file, "begin", nullptr, nullptr, nullptr) == SQLITE_OK;
  if (d.act.ok &&
      sqlite3session_create(d.file, "main", &d.act.session) == SQLITE_OK &&
      d.act.session) {
    if (sqlite3session_attach(d.act.session, "keyframe") != SQLITE_OK ||
        sqlite3session_attach(d.act.session, "easing") != SQLITE_OK) {
      d.act.ok = false;
    }
  } else {
    d.act.ok = false;
  }
}
bool doc_acted(Doc& d) {
  if (d.act.depth <= 0) return false;
  if (d.act.depth > 1) {
    --d.act.depth;
    return d.act.ok;
  }
  int size = 0;
  void* changed = nullptr;
  if (d.act.session) {
    if (sqlite3session_changeset(d.act.session, &size, &changed) != SQLITE_OK) {
      d.act.ok = false;
      size = 0;
      changed = nullptr;
    }
    sqlite3session_delete(d.act.session);
    d.act.session = nullptr;
  }
  // Record touched properties before evaluation and even on rollback so UI refreshes.
  if (size) doc_note(d, size, changed);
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
  if (d.act.ok && size) {
    ensure_history_table(d.file);
    sqlite3_exec(
        d.file,
        "delete from history_step where n in (select n from undo_step where "
        "undone);"
        "delete from undo_step where undone;",
        nullptr, nullptr, nullptr);
    sqlite3_stmt* keep = nullptr;
    const bool kept =
        sqlite3_prepare_v2(d.file,
                           "insert into undo_step(change, made) values(?, "
                           "(julianday('now') - 2440587.5) * 86400.0)",
                           -1, &keep, nullptr) == SQLITE_OK &&
        sqlite3_bind_blob(keep, 1, changed, size, SQLITE_TRANSIENT) ==
            SQLITE_OK &&
        sqlite3_step(keep) == SQLITE_DONE;
    sqlite3_finalize(keep);
    if (!kept) {
      d.act.ok = false;
      if (d.error.empty()) d.error = sqlite3_errmsg(d.file);
    } else {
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
  }
  sqlite3_free(changed);
  if (d.act.ok) {
    if (sqlite3_exec(d.file, "commit", nullptr, nullptr, nullptr) !=
        SQLITE_OK) {
      d.act.ok = false;
      if (d.error.empty()) d.error = sqlite3_errmsg(d.file);
      sqlite3_exec(d.file, "rollback", nullptr, nullptr, nullptr);
    }
  } else {
    sqlite3_exec(d.file, "rollback", nullptr, nullptr, nullptr);
  }
  // Advance sqlite_changes past undo/history inserts so fast commits skip full rescan.
  if (fast_eval && d.act.ok && d.dag_state.sqlite_changes >= 0)
    d.dag_state.sqlite_changes = sqlite3_total_changes(d.file);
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
  bool ok = d.act.ok;
  if (ok && d.video_export.writing)
    ok = false, d.error =
                    "the document is being written as a film: it is not "
                    "changed until that is done";
  if (ok && !(ok = sqlite3_exec(d.file, change, nullptr, nullptr, nullptr) ==
                   SQLITE_OK))
    d.error = sqlite3_errmsg(d.file);
  sqlite3_free(change);
  // Defer doc_match to outermost doc_acted; flush value caches on nested writes.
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
  if (d.video_export.writing)
    return d.error =
               "the document is being written as a film: it is not changed "
               "until that is done",
           false;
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
        const auto* blob = (const uint8_t*)sqlite3_column_blob(row, 1);
        const int blobBytes = sqlite3_column_bytes(row, 1);
        if (blob && blobBytes > 0) change.assign(blob, blob + blobBytes);
      });
  if (!n)
    return d.error = back ? "nothing to undo" : "nothing to do again", false;
  int size = (int)change.size();
  void* apply = change.data();
  void* inverted = nullptr;
  if (back) {
    if (sqlite3changeset_invert((int)change.size(), change.data(), &size,
                                &inverted) != SQLITE_OK) {
      if (inverted) sqlite3_free(inverted);
      return d.error = "the step could not be inverted", false;
    }
    apply = inverted;
  }
  bool ok =
      sqlite3_exec(d.file, "begin", nullptr, nullptr, nullptr) == SQLITE_OK;
  if (ok) {
    ok = sqlite3changeset_apply(
             d.file, size, apply, nullptr,
             [](void*, int, sqlite3_changeset_iter*) {
               return (int)SQLITE_CHANGESET_ABORT;
             },
             nullptr) == SQLITE_OK;
  }
  if (ok) {
    char* mark = sqlite3_mprintf("update undo_step set undone = %d where n = %d",
                                 back ? 1 : 0, n);
    ok = mark && sqlite3_exec(d.file, mark, nullptr, nullptr, nullptr) ==
                     SQLITE_OK;
    sqlite3_free(mark);
  }
  if (ok) {
    ok = sqlite3_exec(d.file, "commit", nullptr, nullptr, nullptr) == SQLITE_OK;
  }
  if (!ok) {
    sqlite3_exec(d.file, "rollback", nullptr, nullptr, nullptr);
  }
  std::vector<int> fast_layers;
  const bool fast =
      ok && changeset_is_eval_only(d, size, apply, fast_layers);
  if (ok) doc_note(d, size, apply);
  if (inverted) sqlite3_free(inverted);
  if (!ok)
    return d.error = "the step does not fit the document as it is", false;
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
            << ",\"made\":" << std::setprecision(13)
            << (std::isfinite(made) ? made : 0.0)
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

}  // namespace motolii
