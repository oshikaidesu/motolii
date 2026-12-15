#include "document/edit/presets.h"

#include <sqlite3.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <set>
#include <vector>

#include "document/card_table.h"
#include "document/core_bridge.h"
#include "document/document.h"
#include "document/undo.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// The properties that say what a layer is. They are not copied into a preset:
// kind, file, text, a shape's own figure and drawn path, position, parent and
// element.
const char* const doc_preset_kept_out =
    "'kind','file','text','shape','path','x','y','z','parent','element'";

// Properties copied only when they are keyed: a pulse is a preset, a fixed size
// is not.
const char* const doc_preset_placed =
    "'size','scale_x','scale_y','rotate','rotate_x','rotate_y'";

// Properties whose values are another layer's number; see kinds.h.
const char* const doc_preset_links =
    "'parent','mosh_with','copy_on','connect','connect_to','boolean_with','"
    "trail','morph_to','target','effect_mask_layer'";

// Attaches a preset file as schema `preset`. Returns false and sets d.error
// on failure.
bool doc_preset_attach(Doc& d, const char* path, bool read_only) {
  std::string at = path, why;
  auto uri_escape = [](const std::string& raw) {
    std::string out;
    out.reserve(raw.size() + 1);
    if (raw.size() >= 2 && raw[1] == ':') out.push_back('/');
    for (const char rawC : raw) {
      const char c = (rawC == '\\') ? '/' : rawC;
      if (c == '%') out += "%25";
      else if (c == '?') out += "%3F";
      else if (c == '#') out += "%23";
      else out.push_back(c);
    }
    return out;
  };
  char* attach =
      read_only ? sqlite3_mprintf("attach database 'file:%q?mode=ro' as preset",
                                  uri_escape(at).c_str())
                : sqlite3_mprintf("attach database %Q as preset", at.c_str());
  const bool ok =
      sqlite3_exec(d.file, attach, nullptr, nullptr, nullptr) == SQLITE_OK;
  sqlite3_free(attach);
  if (!ok) return d.error = sqlite3_errmsg(d.file), false;
  if (!read_only && !doc_upgrade(d.file, "preset", why))
    return sqlite3_exec(d.file, "detach database preset", nullptr, nullptr,
                        nullptr),
           d.error = why, false;
  return true;
}

// Detaches the preset file.
void doc_preset_detach(Doc& d) {
  sqlite3_exec(d.file, "detach database preset", nullptr, nullptr, nullptr);
}

}  // namespace

std::string remap_exposed_word(const std::string& raw,
                               const std::map<int, int>& idMap) {
  std::istringstream lines(raw);
  std::ostringstream out;
  std::string line;
  bool first = true;
  while (std::getline(lines, line)) {
    std::istringstream in(line);
    std::string key, prop, rest;
    int child = 0;
    if (!(in >> key >> child >> prop)) continue;
    const auto it = idMap.find(child);
    if (it == idMap.end()) continue;
    std::getline(in, rest);
    if (!first) out << '\n';
    first = false;
    out << key << ' ' << it->second << ' ' << prop << rest;
  }
  return out.str();
}

std::string remap_group_links(const std::string& raw, int origLayer,
                              const std::map<int, int>& idMap,
                              bool* changed) {
  if (changed) *changed = false;
  if (raw.empty()) return "";
  std::vector<int> remapped;
  for (int linked : core::parse_group_links(raw, origLayer)) {
    const auto it = idMap.find(linked);
    if (it != idMap.end()) {
      remapped.push_back(it->second);
      if (changed && it->second != linked) *changed = true;
    } else {
      remapped.push_back(linked);
    }
  }
  return core::format_group_links(remapped);
}

// Returns the library's folder and the user's own folder, each with a trailing
// slash, as the words {motolii}/ and {own}/ stand for them, in the order of
// doc_folders. If there is no second folder, the second string is "\x01", which
// matches no path.
std::pair<std::string, std::string> doc_preset_roots() {
  const auto at = doc_folders("looks");
  if (at.empty()) return {"\x01", "\x01"};
  return {at[0].parent_path().generic_string() + "/",
          at.size() > 1 ? at[1].parent_path().generic_string() + "/"
                        : std::string("\x01")};
}

bool doc_preset_save(Doc& d, int layer, const char* path, bool whole,
                     const std::string& only) {
  std::error_code wrong;
  std::filesystem::remove(path, wrong);
  bool ok = doc_preset_attach(d, path, false);
  if (!ok) return false;
  const auto roots = doc_preset_roots();
  char* copy = sqlite3_mprintf(
      "create table preset.keyframe(layer integer, name text, at numeric, "
      "value, easing text, primary key(layer, name, at)) without rowid;"
      "create table preset.easing(name text primary key, expression text) "
      "without rowid;"
      "create table preset.layer(id integer primary key autoincrement); insert "
      "into preset.layer(id) values(1);"
      "insert into preset.keyframe select 1, name, at, case typeof(value) when "
      "'text' then replace(replace(value, %Q, '{motolii}/'), %Q, '{own}/') "
      "else value end, easing from main.keyframe as f where layer = %d and "
      "name not in (%s)"
      " and not (name in (%s) and (select count(*) from main.keyframe where "
      "layer = f.layer and name = f.name) = 1)"
      " and (%Q = '' or instr(' ' || %Q || ' ', ' ' || name || ' ') > 0);"
      "insert into preset.easing select * from main.easing where name in "
      "(select easing from preset.keyframe);",
      roots.first.c_str(), roots.second.c_str(), layer,
      whole ? "'parent'" : doc_preset_kept_out,
      whole ? "''" : doc_preset_placed, only.c_str(), only.c_str());
  ok = sqlite3_exec(d.file, copy, nullptr, nullptr, nullptr) == SQLITE_OK;
  sqlite3_free(copy);
  if (!ok) d.error = sqlite3_errmsg(d.file);
  // With `whole`, the layers whose parent is this layer are carried too, as a
  // group holds its children. Every link between carried layers is renumbered
  // to the numbers in the preset.
  std::map<int, int> here{{layer, 1}};
  // Layers still to visit, starting with the saved layer.
  std::vector<int> walk{layer};
  int next = 2;
  // Copies layer `was` into the preset under the next free number.
  const auto carry = [&](int was) {
    char* one = sqlite3_mprintf(
        "insert into preset.keyframe select %d, name, at, case typeof(value) "
        "when 'text' then replace(replace(value, %Q, '{motolii}/'), %Q, "
        "'{own}/') else value end, easing from main.keyframe where layer = %d;"
        "insert into preset.layer(id) values(%d);",
        next, roots.first.c_str(), roots.second.c_str(), was, next);
    ok =
        ok && sqlite3_exec(d.file, one, nullptr, nullptr, nullptr) == SQLITE_OK;
    sqlite3_free(one);
    here[was] = next++;
  };
  for (size_t i = 0; ok && i < walk.size(); ++i) {
    std::vector<int> held;
    if (whole)
      doc_rows(
          d,
          sqlite3_mprintf(
              "select distinct layer from main.keyframe where name = 'parent' "
              "and cast(value as integer) = %d and layer != %d order by layer",
              walk[i], walk[i]),
          [&](sqlite3_stmt* q) { held.push_back(sqlite3_column_int(q, 0)); });
    for (const int h : held)
      if (!here.count(h)) carry(h), walk.push_back(h);
  }
  // Renumber each link between carried layers to the number it has in the
  // preset. A link from a child layer to a layer that was not carried is
  // deleted.
  if (ok && here.size() > 1) {
    std::string cases, carried;
    for (const auto& [was, at] : here)
      cases += " when " + std::to_string(was) + " then " + std::to_string(at),
          carried += (carried.empty() ? "" : ",") + std::to_string(was);
    char* told = sqlite3_mprintf(
        "delete from preset.keyframe where (layer != 1 or name != 'parent') "
        "and (name in (%s) or name like '%%:effect_mask_layer') and "
        "cast(value as integer) != 0 and cast(value as integer) not in (%s);"
        "update preset.keyframe set value = case cast(value as integer)%s end "
        "where (layer != 1 or name != 'parent') and "
        "(name in (%s) or name like '%%:effect_mask_layer') and "
        "cast(value as integer) in (%s);",
        doc_preset_links, carried.c_str(), cases.c_str(), doc_preset_links,
        carried.c_str());
    ok = sqlite3_exec(d.file, told, nullptr, nullptr, nullptr) == SQLITE_OK;
    sqlite3_free(told);
  }
  // Also remap `exposed` and `group_links` IDs on carried groups so saved
  // Elements retain their published parameter and member bindings across pastes.
  if (ok && here.size() > 1) {
    for (const auto& [wasLayer, presetLayer] : here) {
      const std::string exp = doc_word(d, wasLayer, "exposed");
      if (!exp.empty()) {
        const std::string mapped = remap_exposed_word(exp, here);
        char* upd = sqlite3_mprintf(
            "update preset.keyframe set value = %Q where layer = %d and name = "
            "'exposed';",
            mapped.c_str(), presetLayer);
        ok = ok && sqlite3_exec(d.file, upd, nullptr, nullptr, nullptr) ==
                       SQLITE_OK;
        sqlite3_free(upd);
      }
      const std::string links = doc_word(d, wasLayer, "group_links");
      if (!links.empty()) {
        const std::string mapped = remap_group_links(links, wasLayer, here);
        char* upd = sqlite3_mprintf(
            "update preset.keyframe set value = %Q where layer = %d and name = "
            "'group_links';",
            mapped.c_str(), presetLayer);
        ok = ok && sqlite3_exec(d.file, upd, nullptr, nullptr, nullptr) ==
                       SQLITE_OK;
        sqlite3_free(upd);
      }
    }
  }
  doc_preset_detach(d);
  return ok;
}

namespace {

struct PresetRow {
  int layer = 0;
  std::string name;
  double at = 0.0;
  bool isText = false;
  bool isNull = false;
  double numVal = 0.0;
  std::string textVal;
  bool hasEasing = false;
  std::string easing;
};

struct PresetData {
  std::vector<PresetRow> rows;
  std::vector<std::pair<std::string, std::string>> easings;
};

// Replaces all occurrences of `from` with `to` in `s`.
std::string replace_all_str(std::string s, const std::string& from,
                            const std::string& to) {
  if (from.empty()) return s;
  for (size_t pos = 0; (pos = s.find(from, pos)) != std::string::npos;
       pos += to.size()) {
    s.replace(pos, from.size(), to);
  }
  return s;
}

// Reads a preset SQLite file via an independent read-only connection so
// doc_preset_put / doc_preset_paste can run freely inside an active undo act
// without hitting SQLite's `ATTACH DATABASE inside transaction` restriction.
bool read_preset_file(Doc& d, const char* path, PresetData& out) {
  sqlite3* src = nullptr;
  if (sqlite3_open_v2(path, &src, SQLITE_OPEN_READONLY, nullptr) != SQLITE_OK) {
    d.error = src ? sqlite3_errmsg(src) : "could not open preset";
    if (src) sqlite3_close(src);
    return false;
  }
  sqlite3_stmt* q = nullptr;
  if (sqlite3_prepare_v2(
          src, "select layer, name, at, value, easing from keyframe", -1, &q,
          nullptr) != SQLITE_OK) {
    d.error = sqlite3_errmsg(src);
    sqlite3_close(src);
    return false;
  }
  while (sqlite3_step(q) == SQLITE_ROW) {
    PresetRow r;
    r.layer = sqlite3_column_int(q, 0);
    if (const char* n = (const char*)sqlite3_column_text(q, 1)) r.name = n;
    r.at = sqlite3_column_double(q, 2);
    const int t = sqlite3_column_type(q, 3);
    if (t == SQLITE_NULL) {
      r.isNull = true;
    } else if (t == SQLITE_TEXT) {
      r.isText = true;
      if (const char* v = (const char*)sqlite3_column_text(q, 3)) r.textVal = v;
    } else {
      r.numVal = sqlite3_column_double(q, 3);
    }
    if (sqlite3_column_type(q, 4) != SQLITE_NULL) {
      r.hasEasing = true;
      if (const char* e = (const char*)sqlite3_column_text(q, 4)) r.easing = e;
    }
    out.rows.push_back(std::move(r));
  }
  sqlite3_finalize(q);
  q = nullptr;
  if (sqlite3_prepare_v2(src, "select name, expression from easing", -1, &q,
                         nullptr) == SQLITE_OK) {
    while (sqlite3_step(q) == SQLITE_ROW) {
      const char* n = (const char*)sqlite3_column_text(q, 0);
      const char* e = (const char*)sqlite3_column_text(q, 1);
      if (n) out.easings.emplace_back(n, e ? e : "");
    }
    sqlite3_finalize(q);
  }
  sqlite3_close(src);
  return true;
}

bool is_preset_kept_out(const std::string& name) {
  static const char* const kOut[] = {
      "kind", "file", "text",   "shape",   "path",
      "x",    "y",    "z",      "parent",  "element",
  };
  for (const char* k : kOut)
    if (name == k) return true;
  return false;
}

bool is_preset_link_prop(const std::string& name) {
  static const char* const kLinks[] = {
      "parent",     "mosh_with",    "copy_on",           "connect",
      "connect_to", "boolean_with", "trail",             "morph_to",
      "target",     "effect_mask_layer",
  };
  for (const char* k : kLinks)
    if (name == k) return true;
  constexpr std::string_view kMaskSuffix = ":effect_mask_layer";
  return name.size() > kMaskSuffix.size() &&
         name.compare(name.size() - kMaskSuffix.size(), kMaskSuffix.size(),
                      kMaskSuffix) == 0;
}

bool exec_bind_insert_row(sqlite3* db, int targetLayer, const PresetRow& r,
                          double at, bool forceNum, double forcedNum,
                          const std::pair<std::string, std::string>& roots) {
  sqlite3_stmt* st = nullptr;
  const char* sql =
      "insert or replace into keyframe(layer, name, at, value, easing) "
      "values(?, ?, ?, ?, ?)";
  if (sqlite3_prepare_v2(db, sql, -1, &st, nullptr) != SQLITE_OK) return false;
  sqlite3_bind_int(st, 1, targetLayer);
  sqlite3_bind_text(st, 2, r.name.c_str(), -1, SQLITE_TRANSIENT);
  sqlite3_bind_double(st, 3, at);
  if (forceNum) {
    sqlite3_bind_double(st, 4, forcedNum);
  } else if (r.isNull) {
    sqlite3_bind_null(st, 4);
  } else if (r.isText) {
    std::string expanded =
        replace_all_str(replace_all_str(r.textVal, "{motolii}/", roots.first),
                        "{own}/", roots.second);
    sqlite3_bind_text(st, 4, expanded.c_str(), -1, SQLITE_TRANSIENT);
  } else {
    sqlite3_bind_double(st, 4, r.numVal);
  }
  if (r.hasEasing)
    sqlite3_bind_text(st, 5, r.easing.c_str(), -1, SQLITE_TRANSIENT);
  else
    sqlite3_bind_null(st, 5);
  const bool ok = sqlite3_step(st) == SQLITE_DONE;
  sqlite3_finalize(st);
  return ok;
}

}  // namespace

bool doc_preset_put(Doc& d, int layer, const char* path) {
  PresetData data;
  if (!read_preset_file(d, path, data)) return false;
  const auto roots = doc_preset_roots();
  std::set<std::string> names;
  for (const PresetRow& r : data.rows) {
    if (r.layer == 1 && !is_preset_kept_out(r.name)) names.insert(r.name);
  }
  doc_act(d);
  bool ok = d.act.ok;
  for (const std::string& name : names) {
    sqlite3_stmt* del = nullptr;
    ok = ok &&
         sqlite3_prepare_v2(d.file,
                            "delete from keyframe where layer = ? and name = ?",
                            -1, &del, nullptr) == SQLITE_OK;
    if (del) {
      sqlite3_bind_int(del, 1, layer);
      sqlite3_bind_text(del, 2, name.c_str(), -1, SQLITE_TRANSIENT);
      ok = ok && sqlite3_step(del) == SQLITE_DONE;
      sqlite3_finalize(del);
    }
    if (!ok) break;
  }
  for (const PresetRow& r : data.rows) {
    if (!ok) break;
    if (r.layer != 1 || is_preset_kept_out(r.name)) continue;
    ok = exec_bind_insert_row(d.file, layer, r, r.at, false, 0.0, roots);
  }
  for (const auto& [ename, expr] : data.easings) {
    if (!ok) break;
    sqlite3_stmt* st = nullptr;
    ok = sqlite3_prepare_v2(
             d.file,
             "insert or ignore into easing(name, expression) values(?, ?)", -1,
             &st, nullptr) == SQLITE_OK;
    if (st) {
      sqlite3_bind_text(st, 1, ename.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_bind_text(st, 2, expr.c_str(), -1, SQLITE_TRANSIENT);
      ok = ok && sqlite3_step(st) == SQLITE_DONE;
      sqlite3_finalize(st);
    }
  }
  if (!ok) {
    if (d.error.empty()) d.error = sqlite3_errmsg(d.file);
    d.act.ok = false;
  } else {
    doc_core_invalidate(d);
  }
  return doc_acted(d) && ok;
}

int doc_preset_paste(Doc& d, const char* path, double now, const char* also,
                     int into, const char* before, DocPresetPasteInfo* info) {
  PresetData data;
  if (!read_preset_file(d, path, data)) return 0;
  if (info) *info = DocPresetPasteInfo{};
  const auto roots = doc_preset_roots();
  double was = 0.0;
  bool hasKind = false;
  std::set<int> presetLayers;
  std::set<std::pair<int, std::string>> animatedProps;
  std::set<int> hasStartProp;
  std::set<int> hasPosDurProp;
  for (const PresetRow& r : data.rows) {
    presetLayers.insert(r.layer);
    if (r.at == 0.0 && r.name == "text" && r.isText && info) {
      info->texts[r.layer] = r.textVal;
    }
    if (r.layer == 1 && r.at == 0.0) {
      if (r.name == "start" && !r.isText && !r.isNull) was = r.numVal;
      if (r.name == "kind") hasKind = true;
      if (info) {
        if (r.name == "duration" && !r.isText && !r.isNull && r.numVal > 0.0)
          info->root_duration = r.numVal;
        if (r.name == "retime" || r.name == "retime_in" ||
            r.name == "retime_out") {
          if (r.isText)
            info->root_retime_words[r.name] = r.textVal;
          else if (!r.isNull)
            info->root_retime_nums[r.name] = r.numVal;
        }
      }
    }
    if (r.at != 0.0 || r.hasEasing)
      animatedProps.insert({r.layer, r.name});
    if (r.name == "start") hasStartProp.insert(r.layer);
    if (r.name == "duration" && !r.isText && !r.isNull && r.numVal > 0.0)
      hasPosDurProp.insert(r.layer);
  }
  if (!hasKind) return d.error = "that is no copy of a layer", 0;

  const double by = now - was;
  doc_act(d);
  bool ok = d.act.ok;
  if (ok && before && *before) {
    ok = sqlite3_exec(d.file, before, nullptr, nullptr, nullptr) == SQLITE_OK;
  }
  std::map<int, int> pastedAs;
  if (ok) {
    ok = sqlite3_exec(
             d.file,
             "create temp table if not exists pasted_as(was integer, id "
             "integer); delete from pasted_as;",
             nullptr, nullptr, nullptr) == SQLITE_OK;
  }
  for (int k : presetLayers) {
    if (!ok) break;
    int newId = 0;
    if (into && k == 1) {
      newId = into;
    } else {
      ok = sqlite3_exec(d.file, "insert into layer default values;", nullptr,
                        nullptr, nullptr) == SQLITE_OK;
      if (ok) newId = (int)sqlite3_last_insert_rowid(d.file);
    }
    if (ok) {
      pastedAs[k] = newId;
      char* rec = sqlite3_mprintf("insert into pasted_as values(%d, %d);", k,
                                  newId);
      ok = sqlite3_exec(d.file, rec, nullptr, nullptr, nullptr) == SQLITE_OK;
      sqlite3_free(rec);
    }
  }
  const int rootNewId = pastedAs.count(1) ? pastedAs[1] : 0;
  for (const PresetRow& r : data.rows) {
    if (!ok) break;
    const int targetId = pastedAs[r.layer];
    if (targetId == into) {
      if ((r.name == "exposed" || r.name == "group_links") && r.isText) {
        const std::string mapped =
            r.name == "exposed"
                ? remap_exposed_word(r.textVal, pastedAs)
                : remap_group_links(r.textVal, r.layer, pastedAs);
        char* upd = sqlite3_mprintf(
            "delete from keyframe where layer = %d and name = %Q;"
            "insert into keyframe(layer, name, at, value) values(%d, %Q, "
            "0, %Q);",
            into, r.name.c_str(), into, r.name.c_str(), mapped.c_str());
        ok = ok && sqlite3_exec(d.file, upd, nullptr, nullptr, nullptr) ==
                       SQLITE_OK;
        sqlite3_free(upd);
      } else if (r.name != "parent" && is_preset_link_prop(r.name) &&
                 !r.isText && !r.isNull) {
        const auto it = pastedAs.find((int)std::lround(r.numVal));
        if (it != pastedAs.end()) {
          const bool isAnim = animatedProps.count({r.layer, r.name}) != 0;
          const double nextAt = isAnim ? std::max(0.0, r.at + by) : r.at;
          ok = exec_bind_insert_row(d.file, into, r, nextAt, true,
                                    (double)it->second, roots);
        }
      }
      continue;
    }
    const bool isAnim = animatedProps.count({r.layer, r.name}) != 0;
    // Clamp shifted keyframe timestamps to >= 0.0 so negative ghost keyframes
    // can never be inserted when pasting earlier than the source's start.
    const double nextAt = isAnim ? std::max(0.0, r.at + by) : r.at;
    bool forceNum = false;
    double forcedNum = 0.0;
    PresetRow rowCopy = r;
    if (rowCopy.name == "exposed" && rowCopy.isText) {
      rowCopy.textVal = remap_exposed_word(rowCopy.textVal, pastedAs);
    } else if (rowCopy.name == "group_links" && rowCopy.isText) {
      rowCopy.textVal = remap_group_links(rowCopy.textVal, r.layer, pastedAs);
    }
    if (r.name == "start" && !r.isText && !r.isNull) {
      forceNum = true;
      forcedNum = std::max(0.0, r.numVal + by);
    } else if ((targetId != rootNewId || r.name != "parent") &&
               is_preset_link_prop(r.name) && !r.isText && !r.isNull) {
      const int refWas = (int)std::lround(r.numVal);
      const auto it = pastedAs.find(refWas);
      if (it != pastedAs.end()) {
        forceNum = true;
        forcedNum = (double)it->second;
      }
    }
    ok = exec_bind_insert_row(d.file, targetId, rowCopy, nextAt, forceNum,
                              forcedNum, roots);
  }
  for (const auto& [wasId, newId] : pastedAs) {
    if (!ok) break;
    if (newId == into) continue;
    if (by > 0.0 && !hasStartProp.count(wasId)) {
      PresetRow sr;
      sr.name = "start";
      ok = exec_bind_insert_row(d.file, newId, sr, 0.0, true, std::max(0.0, by),
                                roots);
    }
    if (ok && !hasPosDurProp.count(wasId)) {
      PresetRow dr;
      dr.name = "duration";
      ok = exec_bind_insert_row(d.file, newId, dr, 0.0, true,
                                core::kDefaultLayerDuration, roots);
    }
  }
  for (const auto& [ename, expr] : data.easings) {
    if (!ok) break;
    sqlite3_stmt* st = nullptr;
    ok = sqlite3_prepare_v2(
             d.file,
             "insert or ignore into easing(name, expression) values(?, ?)", -1,
             &st, nullptr) == SQLITE_OK;
    if (st) {
      sqlite3_bind_text(st, 1, ename.c_str(), -1, SQLITE_TRANSIENT);
      sqlite3_bind_text(st, 2, expr.c_str(), -1, SQLITE_TRANSIENT);
      ok = ok && sqlite3_step(st) == SQLITE_DONE;
      sqlite3_finalize(st);
    }
  }
  if (ok && also && *also) {
    ok = sqlite3_exec(d.file, also, nullptr, nullptr, nullptr) == SQLITE_OK;
  }
  if (!ok) {
    if (d.error.empty()) d.error = sqlite3_errmsg(d.file);
    d.act.ok = false;
  } else {
    if (info) info->pasted_as = pastedAs;
    doc_core_invalidate(d);
  }
  return doc_acted(d) && ok ? rootNewId : 0;
}

bool doc_preset_keep(Doc& d, int layer, const std::string& name,
                     const std::string& only) {
  if (name.empty() || name.find_first_of("/\\:") != std::string::npos)
    return d.error = "a preset's name is a file's name", false;
  std::error_code wrong;
  const auto folders = doc_folders("looks");
  if (folders.empty()) return d.error = "no looks folder available", false;
  const std::filesystem::path dir = folders.back();
  std::filesystem::create_directories(dir, wrong);
  // For an effect's card, append the first number that makes the name unused,
  // so that each save is another preset.
  std::string named = name;
  for (int n = 1;
       !only.empty() && (named.empty() || named == name ||
                         std::filesystem::exists(dir / (named + ".motolii")));
       ++n)
    named = name + " " + std::to_string(n);
  return doc_preset_save(d, layer,
                         (dir / (named + ".motolii")).generic_string().c_str(),
                         false, only);
}

int doc_pack(Doc& d, const std::string& folder, const std::string& name) {
  std::error_code wrong;
  std::filesystem::create_directories(folder, wrong);
  const std::filesystem::path to =
      std::filesystem::path(folder) / (name + ".motolii");
  std::filesystem::remove(to, wrong);
  char* copy = sqlite3_mprintf("vacuum into %Q", to.generic_string().c_str());
  const bool copied =
      sqlite3_exec(d.file, copy, nullptr, nullptr, nullptr) == SQLITE_OK;
  sqlite3_free(copy);
  if (!copied) return d.error = sqlite3_errmsg(d.file), -1;
  std::vector<std::string> files;
  doc_rows(d,
           sqlite3_mprintf(
               "select distinct value from keyframe where name in "
               "('file','fill_media','hdr_file') and typeof(value) = 'text'"),
           [&](sqlite3_stmt* q) {
             if (const char* txt = (const char*)sqlite3_column_text(q, 0))
               files.push_back(txt);
           });
  const auto roots = doc_preset_roots();
  sqlite3* pack = nullptr;
  if (sqlite3_open(to.generic_string().c_str(), &pack) != SQLITE_OK)
    return sqlite3_close(pack), d.error = "the package could not be opened", -1;
  int n = 0;
  std::set<std::string> taken;
  sqlite3_exec(pack, "begin;", nullptr, nullptr, nullptr);
  for (const std::string& word : files) {
    const std::string resolved = doc_resolve_file(d, word);
    const std::filesystem::path was =
        std::filesystem::absolute(resolved, wrong);
    const std::string whole = was.generic_string();
    // Skip values that are not files, such as the name of a built-in kind, and
    // files in the library's folders: there is nothing to copy.
    if (!std::filesystem::is_regular_file(was, wrong) ||
        whole.rfind(roots.first, 0) == 0 || whole.rfind(roots.second, 0) == 0)
      continue;
    std::string named = was.filename().generic_string();
    // Rename when two files of the same name come from different folders.
    for (int k = 2; taken.count(named); ++k)
      named = was.stem().generic_string() + " " + std::to_string(k) +
              was.extension().generic_string();
    taken.insert(named);
    if (!std::filesystem::copy_file(
            was, std::filesystem::path(folder) / named,
            std::filesystem::copy_options::overwrite_existing, wrong))
      continue;
    char* told = sqlite3_mprintf(
        "update keyframe set value = %Q where name in "
        "('file','fill_media','hdr_file') and value = %Q",
        named.c_str(), word.c_str());
    sqlite3_exec(pack, told, nullptr, nullptr, nullptr);
    sqlite3_free(told);
    ++n;
  }
  const bool committed =
      sqlite3_exec(pack, "commit;", nullptr, nullptr, nullptr) == SQLITE_OK;
  if (!committed) {
    d.error = sqlite3_errmsg(pack);
    sqlite3_exec(pack, "rollback;", nullptr, nullptr, nullptr);
  }
  sqlite3_close(pack);
  return committed ? n : -1;
}

std::string doc_preset_names() {
  std::string all;
  std::error_code wrong;
  for (const char* kind : {"looks", "elements"})
    for (const auto& f : doc_folder_files(kind, ".motolii")) {
      const std::filesystem::path picture =
          std::filesystem::path(f).replace_extension(".png");
      all += (all.empty() ? "" : "\n") + f.stem().generic_string() + "\t" +
             f.generic_string() +
             (kind[0] == 'l' ? "\tLook\t" : "\tElement\t") +
             (std::filesystem::exists(picture, wrong) ? picture.generic_string()
                                                      : "");
    }
  return all;
}

}  // namespace motolii
