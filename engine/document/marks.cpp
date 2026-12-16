#include "document/marks.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

#include "document/core_bridge.h"
#include "document/document.h"
#include "document/evaluate/value_at.h"
#include "document/undo.h"
#include "media/video/video_layer.h"
#include "stage/render/gltf_model.h"

namespace motolii {

double doc_comp_wide(Doc& d) { return doc_literal(d, 0, "wide", 0, 1920); }
double doc_comp_high(Doc& d) { return doc_literal(d, 0, "high", 0, 1080); }
CompSize doc_comp_size(Doc& d) {
  return {std::max(1.0, doc_comp_wide(d)), std::max(1.0, doc_comp_high(d))};
}

double doc_layer_ends(Doc& d, int layer) {
  const double begins = doc_literal(d, layer, "start", 0, 0),
               lasts = doc_literal(d, layer, "duration", 0,
                                   core::kDefaultLayerDuration);
  return core::range_end_sec(core::make_finite_range(begins, lasts));
}

double doc_seconds(Doc& d) {
  double all = 0.0;
  doc_core_refresh(d);
  // Pure read-only auto-end derived strictly from timeline content (finite
  // layer TimeRanges, keyframes, stage markers). Never reads LoopRange
  // (work_out), so loop edits cannot mutate project length or layers.
  for (const auto& [lid, committed] : d.core.layers()) {
    const core::Layer* live = d.core.layer(lid);
    const core::Layer& src = live ? *live : committed;
    if (lid == 0) {
      if (const auto mit = src.properties.find("mark");
          mit != src.properties.end() && !mit->second.keyframes.empty()) {
        all = std::max(all, mit->second.keyframes.back().time);
      }
      continue;
    }
    all = std::max(all, src.end_time());
    for (const auto& [pname, prop] : src.properties) {
      if (!prop.keyframes.empty()) {
        all = std::max(all, prop.keyframes.back().time);
      }
    }
  }
  return all > 0.0 ? all : core::kEmptyProjectDuration;
}
void doc_work(Doc& d, double* from, double* to) {
  const core::Property* wi = doc_core_prop(d, 0, "work_in");
  const core::Property* wo = doc_core_prop(d, 0, "work_out");
  if ((wi && wi->hasNumeric) || (wo && wo->hasNumeric)) {
    const double in = std::max(0.0, wi && wi->hasNumeric ? wi->number : 0.0);
    const double rawOut =
        wo && wo->hasNumeric ? wo->number : std::max(doc_seconds(d), in + 1e-3);
    *from = in;
    *to = std::max(in + core::kMinLayerDuration, rawOut);
    return;
  }
  *from = 0.0;
  *to = doc_seconds(d);
}
bool doc_work_is(Doc& d, double from, double to) {
  if (!(from >= 0.0 && to > from + 1e-3 && to <= 1e6))
    return d.error = "a work area is from one moment to a later one", false;
  return doc_write_batch(d, [&] {
    return doc_write_number(d, 0, "work_in", from) &&
           doc_write_number(d, 0, "work_out", to);
  });
}
bool doc_work_clear(Doc& d) {
  const bool has_in = doc_core_prop(d, 0, "work_in") != nullptr;
  const bool has_out = doc_core_prop(d, 0, "work_out") != nullptr;
  if (!has_in && !has_out) return true;
  return doc_write_batch(d, [&] {
    bool ok = true;
    if (has_in) ok = doc_erase_prop(d, 0, "work_in") && ok;
    if (has_out) ok = doc_erase_prop(d, 0, "work_out") && ok;
    return ok;
  });
}
bool doc_mark(Doc& d, double at, const char* word) {
  if (!(at >= 0.0 && at <= 1e6))
    return d.error =
               "a mark is at a moment of the stage: from 0 to 1000000 seconds",
           false;
  if (strchr(word, '\n')) return d.error = "a mark's name is one line", false;
  // Stage markers store per-timestamp text labels outside core::Property's
  // single-word model, so they persist directly to layer 0 keyframe rows.
  return doc_change(
      d, *word
             ? sqlite3_mprintf("insert into keyframe(layer, name, at, value) "
                               "values(0, 'mark', %!.17g, %Q) on conflict do "
                               "update set value = excluded.value",
                               at, word)
             : sqlite3_mprintf("delete from keyframe where layer = 0 and name "
                               "in ('mark', 'mark_colour') and at = %!.17g",
                               at));
}
bool doc_mark_colour(Doc& d, double at, int colour) {
  if (colour < 0 || colour > 16)
    return d.error = "a mark's colour is one of 16 (0: none)", false;
  bool there = false;
  doc_rows(d,
           sqlite3_mprintf("select 1 from keyframe where layer = 0 and name = "
                           "'mark' and at = %!.17g",
                           at),
           [&](sqlite3_stmt*) { there = true; });
  if (!there) return d.error = "there is no mark at that moment", false;
  return colour
             ? doc_write_key(d, 0, "mark_colour", at, (double)colour, "", false)
             : doc_erase_key(d, 0, "mark_colour", at);
}
bool doc_guide(Doc& d, const char* axis, double at, bool on) {
  if (strcmp(axis, "x") && strcmp(axis, "y"))
    return d.error = "a guide is x (upright) or y (level)", false;
  if (!(std::fabs(at) <= 1e5))
    return d.error = "a guide is within the picture's reach", false;
  const std::string prop = std::string("guide_") + axis;
  return on ? doc_write_key(d, 0, prop.c_str(), at, 1.0, "", false)
            : doc_erase_key(d, 0, prop.c_str(), at);
}
std::string doc_guides(Doc& d) {
  std::string all;
  doc_core_refresh(d);
  const core::Layer* l0 = doc_core_committed_layer(d, 0);
  if (!l0) return all;
  static constexpr struct {
    const char* prop;
    const char* axis;
  } kAxes[] = {{"guide_x", "x"}, {"guide_y", "y"}};
  for (const auto& a : kAxes) {
    const auto pit = l0->properties.find(a.prop);
    if (pit == l0->properties.end() || !pit->second.hasNumeric) continue;
    const size_t n = pit->second.key_count();
    for (size_t i = 0; i < n; ++i) {
      char line[60];
      // Printed with all its digits, because a guide is found again by where
      // it is.
      std::snprintf(line, sizeof line, "%s %.17g\n", a.axis,
                    pit->second.key_time(i));
      all += line;
    }
  }
  return all;
}
std::string doc_mark_colours(Doc& d) {
  std::string all;
  const core::Property* p = doc_core_prop(d, 0, "mark_colour");
  if (!p || !p->hasNumeric) return all;
  const size_t n = p->key_count();
  for (size_t i = 0; i < n; ++i) {
    char line[60];
    std::snprintf(line, sizeof line, "%.17g %d\n", p->key_time(i),
                  (int)p->key_value(i));
    all += line;
  }
  return all;
}
bool doc_setting(Doc& d, const char* name, const char* word) {
  if (!*name || strchr(name, ' ') || strchr(name, '\n') || strchr(word, '\n'))
    return d.error = "a setting is one word named, one line said", false;
  char* say =
      *word ? sqlite3_mprintf(
                  "insert into setting(name, value) values(%Q, %Q) on conflict "
                  "do update set value = excluded.value",
                  name, word)
            : sqlite3_mprintf("delete from setting where name = %Q", name);
  const bool ok =
      sqlite3_exec(d.file, say, nullptr, nullptr, nullptr) == SQLITE_OK;
  sqlite3_free(say);
  return ok || (d.error = sqlite3_errmsg(d.file), false);
}
std::string doc_settings(Doc& d) {
  std::string all;
  doc_rows(d, sqlite3_mprintf("select name, value from setting order by name"),
           [&](sqlite3_stmt* row) {
             const char* k = (const char*)sqlite3_column_text(row, 0);
             const char* v = (const char*)sqlite3_column_text(row, 1);
             if (k) all += std::string(k) + " " + (v ? v : "") + "\n";
           });
  return all;
}
std::string doc_marks(Doc& d) {
  std::string all;
  doc_rows(
      d,
      sqlite3_mprintf("select at, value from keyframe where layer = 0 and name "
                      "= 'mark' order by at"),
      [&](sqlite3_stmt* row) {
        char at[40];
        // Printed with all its digits, because a mark is found again by its
        // time, to the last digit.
        std::snprintf(at, sizeof at, "%.17g ", sqlite3_column_double(row, 0));
        const char* v = (const char*)sqlite3_column_text(row, 1);
        all += at + std::string(v ? v : "") + "\n";
      });
  return all;
}

bool doc_size(const char* path, int* wide, int* high) {
  sqlite3* file = nullptr;
  sqlite3_stmt* rows = nullptr;
  int w = 0, h = 0;
  if (sqlite3_open_v2(path, &file, SQLITE_OPEN_READONLY, nullptr) ==
          SQLITE_OK &&
      sqlite3_prepare_v2(file,
                         "select name, value from keyframe where layer = 0 "
                         "and name in ('wide', 'high')",
                         -1, &rows, nullptr) == SQLITE_OK)
    while (sqlite3_step(rows) == SQLITE_ROW) {
      const char* col = (const char*)sqlite3_column_text(rows, 0);
      if (!col) continue;
      (strcmp(col, "wide") ? h : w) = sqlite3_column_int(rows, 1);
    }
  sqlite3_finalize(rows);
  sqlite3_close(file);
  return w > 0 && h > 0 ? (*wide = w, *high = h, true) : false;
}
char* doc_size_words(int wide, int high) {
  if (wide < 16 || high < 16 || wide > 8192 || high > 8192 || wide % 2 ||
      high % 2)
    return nullptr;
  return sqlite3_mprintf(
      "insert into keyframe(layer, name, at, value) values(0, 'wide', 0.0, "
      "%d), (0, 'high', 0.0, %d) on conflict do update set value = "
      "excluded.value",
      wide, high);
}
bool doc_size_is(sqlite3* file, int wide, int high) {
  char* say = doc_size_words(wide, high);
  const bool ok =
      say && sqlite3_exec(file, say, nullptr, nullptr, nullptr) == SQLITE_OK;
  sqlite3_free(say);
  return ok;
}

bool doc_ripple_markers(Doc& d, double in, double out) {
  const double gap = out - in;
  return doc_write_batch(d, [&] {
    auto run2 = [&](const char* sql, double a, double b) {
      sqlite3_stmt* st = nullptr;
      if (sqlite3_prepare_v2(d.file, sql, -1, &st, nullptr) != SQLITE_OK)
        return false;
      sqlite3_bind_double(st, 1, a);
      sqlite3_bind_double(st, 2, b);
      const bool ok = sqlite3_step(st) == SQLITE_DONE;
      sqlite3_finalize(st);
      return ok;
    };
    if (!run2("DELETE FROM keyframe WHERE layer = 0 AND "
              "name IN ('mark', 'mark_colour') AND at >= ? AND at < ?",
              in - 1e-9, out - 1e-9) ||
        !run2("UPDATE keyframe SET at = at + ? WHERE layer = 0 AND "
              "name IN ('mark', 'mark_colour') AND at >= ?",
              1e7 - gap, out - 1e-9))
      return false;
    if (sqlite3_exec(d.file,
                     "UPDATE keyframe SET at = at - 1e7 WHERE layer = 0 AND "
                     "name IN ('mark', 'mark_colour') AND at >= 5e6",
                     nullptr, nullptr, nullptr) != SQLITE_OK)
      return false;
    doc_core_reload_layer(d, 0);
    return true;
  });
}

}  // namespace motolii
