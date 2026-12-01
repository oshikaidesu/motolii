#ifndef MOTOLII_COMMUNITY_CSS_TYPE_FALLBACK_H_
#define MOTOLII_COMMUNITY_CSS_TYPE_FALLBACK_H_

// Choosing a font that can set every character of a text.
#include <string>

namespace motolii {

// Characters of `words` missing from the font (cmap via skrifa). Cached.
std::string type_lacks(const std::string& fontFile, const std::string& words);
// Returns a fallback font that has every character, or "" if none found.
// Searches bundled fonts then user's own fonts/ folder. Set `allowTtc = false`
// for callers (like ThorVG text) that only load standalone TTF/OTF files.
std::string type_fallback(const std::string& fontFile, const std::string& words,
                          bool allowTtc = true);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_CSS_TYPE_FALLBACK_H_
