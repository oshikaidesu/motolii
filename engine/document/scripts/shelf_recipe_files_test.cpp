// Tests that C++ shelf discovery and recipe script/layer references resolve cleanly.

#include <gtest/gtest.h>

#include <algorithm>
#include <cstdlib>
#include <filesystem>
#include <sstream>
#include <string>
#include <vector>

#include "base/posix.h"
#include "document/scripts/folders.h"
#include "document/scripts/recipes.h"
#include "shelf/fx_entry.h"
#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

namespace fs = std::filesystem;

fs::path Root() {
  return fs::path(__FILE__)
      .parent_path()
      .parent_path()
      .parent_path()
      .parent_path();
}

std::string FromRoot(const fs::path& path) {
  return path.lexically_normal().lexically_relative(Root()).generic_string();
}

std::vector<DocRecipe> LibraryRecipes() {
  const char* own = std::getenv("MOTOLII_OWN");
  const bool had_own = own != nullptr;
  const std::string kept = had_own ? own : "";
  const fs::path nowhere = fs::path(testing::TempDir()) / "motolii_no_shelves";
  setenv("MOTOLII_OWN", nowhere.generic_string().c_str(), 1);
  std::vector<DocRecipe> recipes = doc_recipes_read();
  if (had_own)
    setenv("MOTOLII_OWN", kept.c_str(), 1);
  else
    unsetenv("MOTOLII_OWN");
  return recipes;
}

void Split(const std::string& line, std::string* call, std::string* word,
           std::string* rest) {
  std::istringstream words(line);
  words >> *call >> *word;
  std::getline(words, *rest);
  rest->erase(0, rest->find_first_not_of(' '));
}

TEST(ShelfFiles, LibraryShelvesAreBesideTheEngine) {
  ASSERT_TRUE(fs::is_directory(Root() / "shelves" / "create"))
      << Root() << " is not the repository's root";
  ASSERT_FALSE(doc_folders("create").empty());
  EXPECT_EQ(fs::weakly_canonical(doc_folders("create").front()),
            fs::weakly_canonical(Root() / "shelves" / "create"));
}

TEST(ShelfFiles, EveryScriptARecipeSaysExists) {
  const std::vector<DocRecipe> recipes = LibraryRecipes();
  int said = 0;
  for (const DocRecipe& recipe : recipes) {
    for (const std::string& line : recipe.lines) {
      std::string call, word, script;
      Split(line, &call, &word, &script);
      if (call != "say" || word != "script" || script == "this") continue;
      ++said;
      if (script.find('/') == std::string::npos) {
        const bool found = std::any_of(
            recipes.begin(), recipes.end(), [&](const DocRecipe& other) {
              return other.code && other.name == script;
            });
        EXPECT_TRUE(found) << FromRoot(recipe.path) << " says the script "
                           << script << ", but no recipe with code has "
                           << "that name";
      } else {
        EXPECT_TRUE(fs::is_regular_file(script_shelf_file(script)))
            << FromRoot(recipe.path) << " says the script " << script
            << ", which is not on the shelves";
      }
    }
  }
  EXPECT_GT(said, 0) << "no recipe says a script: the recipes were not read";
}

TEST(ShelfFiles, EveryFileARecipeMakesALayerFromExists) {
  const std::vector<DocRecipe> recipes = LibraryRecipes();
  int made = 0;
  for (const DocRecipe& recipe : recipes) {
    for (const std::string& line : recipe.lines) {
      std::string call, kind, file;
      Split(line, &call, &kind, &file);
      if (call != "make" && call != "then") continue;
      ++made;
      if (file.find('/') == std::string::npos) continue;
      const fs::path named =
          fs::path(file).is_absolute() ? fs::path(file) : Root() / file;
      EXPECT_TRUE(fs::exists(named))
          << FromRoot(recipe.path) << " makes a " << kind << " from " << file
          << ", which does not exist";
    }
  }
  EXPECT_GT(made, 0) << "no recipe makes a layer: the recipes were not read";
}

}  // namespace
}  // namespace motolii
