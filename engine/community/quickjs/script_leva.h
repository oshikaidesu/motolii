#ifndef MOTOLII_COMMUNITY_QUICKJS_SCRIPT_LEVA_H_
#define MOTOLII_COMMUNITY_QUICKJS_SCRIPT_LEVA_H_

// Parses leva-style `knobs = { ... }` declarations into standard script parameter headers.

#include <quickjs.h>

#include <map>
#include <string>

namespace motolii {

extern const char* leva_prelude;
std::string leva_head(const std::string& src, std::string* trouble = nullptr);
// Maps `base_x/y/z` color tuples onto JS object `k` as `#rrggbb` strings.
void leva_colours(JSContext* cx, JSValue k,
                  const std::map<std::string, double>& numbers,
                  const std::map<std::string, std::string>& words);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_QUICKJS_SCRIPT_LEVA_H_
