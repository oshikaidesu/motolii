#ifndef MOTOLII_DOCUMENT_SCRIPTS_RECIPES_H_
#define MOTOLII_DOCUMENT_SCRIPTS_RECIPES_H_

// Reads shelf files (recipes, effects, expressions, easings) and executes recipes.

#include <atomic>
#include <map>
#include <string>
#include <vector>

#include "document/scripts/folders.h"

namespace motolii {

struct Doc;

std::vector<DocRecipe> doc_recipes_read();
std::string doc_recipe_names();
bool doc_files_moved(Doc& d);
// Cached tab-separated shelf listing ("name\tpath\tlabel\timage\thome\tsame\tabout\ttags").
std::string doc_folder_names(const char* folder, const char* extension);
std::atomic<int>& doc_own_easings_made();
// Thread-safe copy of merged bundled + user easing expressions.
std::map<std::string, std::string> doc_own_easings();
std::string doc_recipe_code_path(const std::string& name);
int doc_make(Doc& d, const char* name);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_SCRIPTS_RECIPES_H_
