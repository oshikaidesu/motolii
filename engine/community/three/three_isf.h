#ifndef MOTOLII_COMMUNITY_THREE_THREE_ISF_H_
#define MOTOLII_COMMUNITY_THREE_THREE_ISF_H_

// Declares the converter from a three.js screen effect
// (examples/jsm/shaders/*.js) directly to WGSL, which isf.cpp caches like any
// other converted effect.
#include <string>

namespace motolii {

// Returns true if the file is a three.js effect: a .js file containing a
// fragmentShader.
bool three_is(const std::string& file);
// Returns WGSL for the effect in `file`. On failure returns an empty string
// and sets `why` to the reason.
std::string three_wgsl(const std::string& file, std::string& why);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_THREE_THREE_ISF_H_
