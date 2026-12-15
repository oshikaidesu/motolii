#ifndef MOTOLII_COMMUNITY_QUICKJS_SCRIPT_H_
#define MOTOLII_COMMUNITY_QUICKJS_SCRIPT_H_

// QuickJS-backed anime.js easing evaluator; runtime-agnostic script types and
// header parsers live in shelf/fx_entry.h.

#include <string>

#include "shelf/fx_entry.h"

namespace motolii {

// Evaluates an anime.js easing expression at u in [0, 1]; returns u on error.
double anime_ease(const std::string& bundle, const std::string& said, double u,
                  std::string* trouble);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_QUICKJS_SCRIPT_H_
