#ifndef MOTOLII_DOCUMENT_EDIT_PRESETS_H_
#define MOTOLII_DOCUMENT_EDIT_PRESETS_H_

// Preset save/apply/paste, layer copy/paste, and project packaging via SQLite ATTACH/VACUUM.

#include <map>
#include <string>
#include <utility>

namespace motolii {

struct Doc;

// Saves layer preset (`whole`: full copy minus parent; `only`: space-separated property filter).
bool doc_preset_save(Doc& d, int layer, const char* path, bool whole = false,
                     const std::string& only = "");
bool doc_preset_put(Doc& d, int layer, const char* path);
// Provenance returned from paste so callers avoid re-querying a detached preset DB.
struct DocPresetPasteInfo {
  std::map<int, int> pasted_as;
  std::map<int, std::string> texts;
  std::map<std::string, std::string> root_retime_words;
  std::map<std::string, double> root_retime_nums;
  double root_duration = 0.0;
};

std::string remap_exposed_word(const std::string& raw,
                               const std::map<int, int>& idMap);
std::string remap_group_links(const std::string& raw, int origLayer,
                              const std::map<int, int>& idMap,
                              bool* changed = nullptr);

// Pastes copy at `now` (`before`/`also`: SQL hooks using `pasted_as`; `into`: target layer ID).
int doc_preset_paste(Doc& d, const char* path, double now,
                     const char* also = "", int into = 0,
                     const char* before = "",
                     DocPresetPasteInfo* info = nullptr);
bool doc_preset_keep(Doc& d, int layer, const std::string& name,
                     const std::string& only = "");
// Returns {motolii}/ and {own}/ roots ("\x01" sentinel when no user folder exists).
std::pair<std::string, std::string> doc_preset_roots();
int doc_pack(Doc& d, const std::string& folder, const std::string& name);
// Lists shelf presets/elements as "name\tpath\tlabel\tpicture" lines.
std::string doc_preset_names();
}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_PRESETS_H_
