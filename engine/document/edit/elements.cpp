// Elements: a layer kept as a file of its own, put into other projects and
// followed when the file changes. They are
// stored like presets (presets.cpp); this file is the keeping, the adding and
// the following.
#include "document/edit/elements.h"

#include <sqlite3.h>

#include <algorithm>
#include <map>
#include <string>
#include <vector>

#include "document/core_bridge.h"
#include "document/document.h"
#include "document/edit/presets.h"
#include "document/evaluate/shown.h"
#include "document/undo.h"
#include "shelf/shelf_folders.h"

namespace motolii {

namespace {

// Returns when an element's file was last written, in seconds, or -1 if it
// cannot be read. An instance stores this value to know that the file has
// changed since.
double doc_element_written(const std::string& path) {
  std::error_code wrong;
  const auto at = std::filesystem::last_write_time(path, wrong);
  return wrong ? -1.0
               : std::chrono::duration<double>(at.time_since_epoch()).count();
}

bool set_key_num(sqlite3* db, int layer, const char* name, double val) {
  sqlite3_stmt* st = nullptr;
  if (sqlite3_prepare_v2(
          db,
          "insert or replace into keyframe(layer, name, at, value) "
          "values(?, ?, 0, ?)",
          -1, &st, nullptr) != SQLITE_OK)
    return false;
  sqlite3_bind_int(st, 1, layer);
  sqlite3_bind_text(st, 2, name, -1, SQLITE_TRANSIENT);
  sqlite3_bind_double(st, 3, val);
  const bool ok = sqlite3_step(st) == SQLITE_DONE;
  sqlite3_finalize(st);
  return ok;
}

bool set_key_word(sqlite3* db, int layer, const char* name,
                  const std::string& val) {
  sqlite3_stmt* st = nullptr;
  if (sqlite3_prepare_v2(
          db,
          "insert or replace into keyframe(layer, name, at, value) "
          "values(?, ?, 0, ?)",
          -1, &st, nullptr) != SQLITE_OK)
    return false;
  sqlite3_bind_int(st, 1, layer);
  sqlite3_bind_text(st, 2, name, -1, SQLITE_TRANSIENT);
  sqlite3_bind_text(st, 3, val.c_str(), -1, SQLITE_TRANSIENT);
  const bool ok = sqlite3_step(st) == SQLITE_DONE;
  sqlite3_finalize(st);
  return ok;
}

// Records provenance (`element_part`, `element_text`, `element_at`, `retime*`,
// `element_length`) for layers pasted from an element file using in-memory
// `PresetPasteInfo`. Must run inside an active `doc_act`.
bool write_element_marks(Doc& d, const DocPresetPasteInfo& info,
                         double written, bool preserveRetime = false) {
  bool ok = true;
  int rootId = 0;
  for (const auto& [was, id] : info.pasted_as) {
    if (was == 1) {
      rootId = id;
    } else {
      ok = ok && set_key_num(d.file, id, "element_part", (double)was);
    }
    if (const auto tit = info.texts.find(was); tit != info.texts.end()) {
      ok = ok && set_key_word(d.file, id, "element_text", tit->second);
    }
  }
  if (rootId > 0) {
    ok = ok && set_key_num(d.file, rootId, "element_at", written);
    if (!preserveRetime) {
      char* clr = sqlite3_mprintf(
          "delete from keyframe where layer = %d and name in ('retime', "
          "'retime_in', 'retime_out', 'element_length');",
          rootId);
      ok = ok && sqlite3_exec(d.file, clr, nullptr, nullptr, nullptr) ==
                     SQLITE_OK;
      sqlite3_free(clr);
      for (const auto& [k, v] : info.root_retime_words)
        ok = ok && set_key_word(d.file, rootId, k.c_str(), v);
      for (const auto& [k, v] : info.root_retime_nums)
        ok = ok && set_key_num(d.file, rootId, k.c_str(), v);
    } else {
      char* clr = sqlite3_mprintf(
          "delete from keyframe where layer = %d and name = 'element_length';",
          rootId);
      ok = ok && sqlite3_exec(d.file, clr, nullptr, nullptr, nullptr) ==
                     SQLITE_OK;
      sqlite3_free(clr);
    }
    const double elemLen = info.root_duration > 0.0
                               ? info.root_duration
                               : core::kDefaultLayerDuration;
    ok = ok && set_key_num(d.file, rootId, "element_length", elemLen);
  }
  return ok;
}

}  // namespace

bool doc_element_keep(Doc& d, int layer, const std::string& name) {
  if (name.empty() || name.find_first_of("/\\:") != std::string::npos)
    return d.error = "an element's name is a file's name", false;
  std::error_code wrong;
  const auto folders = doc_folders("elements");
  if (folders.empty()) return d.error = "no elements folder available", false;
  const std::filesystem::path dir = folders.back();
  std::filesystem::create_directories(dir, wrong);
  return doc_preset_save(
      d, layer, (dir / (name + ".motolii")).generic_string().c_str(), true);
}

int doc_element_add(Doc& d, const char* path, double now) {
  const auto roots = doc_preset_roots();
  std::string word = path;
  // Store the path as a preset does, with the library's or the user's folder
  // replaced by its placeholder.
  for (const auto& [root, said] : {std::pair{roots.first, "{motolii}/"},
                                   std::pair{roots.second, "{own}/"}})
    if (word.rfind(root, 0) == 0) word = said + word.substr(root.size());
  const double written = doc_element_written(path);
  doc_act(d);
  DocPresetPasteInfo info;
  const int made = doc_preset_paste(d, path, now, "", 0, "", &info);
  bool ok = made > 0 && d.act.ok;
  if (ok) {
    char* clr = sqlite3_mprintf(
        "delete from keyframe where layer = %d and name in ('x', 'y', 'z', "
        "'element');",
        made);
    ok = sqlite3_exec(d.file, clr, nullptr, nullptr, nullptr) == SQLITE_OK;
    sqlite3_free(clr);
    ok = ok && set_key_num(d.file, made, "x", 0.0);
    ok = ok && set_key_num(d.file, made, "y", 0.0);
    ok = ok && set_key_num(d.file, made, "z", 0.0);
    ok = ok && set_key_word(d.file, made, "element", word);
    ok = ok && write_element_marks(d, info, written);
  }
  if (!ok) {
    if (d.error.empty()) d.error = sqlite3_errmsg(d.file);
    d.act.ok = false;
  } else {
    doc_core_invalidate(d);
  }
  return doc_acted(d) && ok ? made : 0;
}

int doc_elements_follow(Doc& d) {
  const auto roots = doc_preset_roots();
  int n = 0;
  for (const int one : doc_layers(d)) {
    std::string path = doc_word(d, one, "element");
    if (path.empty()) continue;
    if (path.rfind("{motolii}/", 0) == 0)
      path = roots.first + path.substr(10);
    else if (path.rfind("{own}/", 0) == 0)
      path = roots.second + path.substr(6);
    const double written = doc_element_written(path);
    if (written < 0 || written == doc_number(d, one, "element_at", 0, -1))
      continue;
    // The element layer, the layers whose parent it is, and their children in
    // turn.
    std::vector<int> held{one};
    std::string gone;
    std::map<int, std::string> keptTexts;
    for (size_t i = 0; i < held.size(); ++i)
      for (const int t : doc_layers(d))
        if (t != held[i] && (int)doc_number(d, t, "parent", 0, 0) == held[i] &&
            std::find(held.begin(), held.end(), t) == held.end()) {
          held.push_back(t);
          char* g = sqlite3_mprintf(
              "delete from keyframe where layer = %d;"
              "delete from layer where id = %d;",
              t, t);
          gone += g;
          sqlite3_free(g);
          const std::string words = doc_word(d, t, "text");
          const int part = (int)doc_number(d, t, "element_part", 0, 0);
          if (part && doc_word(d, t, "kind") == "text" &&
              words != doc_word(d, t, "element_text")) {
            keptTexts[part] = words;
          }
        }
    doc_act(d);
    DocPresetPasteInfo info;
    const int pasted = doc_preset_paste(
        d, path.c_str(), doc_number(d, one, "start", 0, 0), "", one,
        gone.c_str(), &info);
    bool ok = pasted == one && d.act.ok;
    if (ok) {
      ok = write_element_marks(d, info, written, /*preserveRetime=*/true);
      for (const auto& [part, words] : keptTexts) {
        if (const auto it = info.pasted_as.find(part);
            it != info.pasted_as.end()) {
          ok = ok && set_key_word(d.file, it->second, "text", words);
        }
      }
    }
    if (!ok) {
      if (d.error.empty()) d.error = sqlite3_errmsg(d.file);
      d.act.ok = false;
    } else {
      doc_core_invalidate(d);
    }
    if (doc_acted(d) && ok) ++n;
  }
  return n;
}

}  // namespace motolii
