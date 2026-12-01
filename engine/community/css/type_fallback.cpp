// Choosing a fallback font by which characters a font can set.
#include "community/css/type_fallback.h"

#include <algorithm>
#include <filesystem>
#include <system_error>
#include <vector>

#include "community/css/text.h"
#include "shelf/shelf_folders.h"

namespace motolii {

std::string type_lacks(const std::string& fontFile, const std::string& words) {
  if (fontFile.empty() || words.empty()) return "";
  const int32_t need =
      motolii_font_lacks_read(fontFile.c_str(), words.c_str(), nullptr, 0);
  if (need <= 0) return "";
  std::string lacks((size_t)need + 1, '\0');
  motolii_font_lacks_read(fontFile.c_str(), words.c_str(), lacks.data(),
                          need + 1);
  lacks.resize((size_t)need);
  return lacks;
}

std::string type_fallback(const std::string& fontFile, const std::string& words,
                          bool allowTtc) {
  if (type_lacks(fontFile, words).empty()) return "";
  for (const std::filesystem::path& dir : doc_folders("fonts")) {
    std::error_code wrong;
    std::vector<std::filesystem::path> fonts;
    for (const auto& e : std::filesystem::directory_iterator(dir, wrong))
      if (const std::string x = e.path().extension().generic_string();
          x == ".otf" || x == ".ttf" || x == ".OTF" || x == ".TTF" ||
          (allowTtc && (x == ".ttc" || x == ".TTC")))
        fonts.push_back(e.path());
    std::sort(fonts.begin(), fonts.end());
    for (const auto& f : fonts)
      if (f != std::filesystem::path(fontFile) &&
          type_lacks(f.generic_string(), words).empty())
        return f.generic_string();
  }
  return "";
}

}  // namespace motolii
