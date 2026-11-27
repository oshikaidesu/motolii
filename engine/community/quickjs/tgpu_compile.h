#ifndef MOTOLII_COMMUNITY_QUICKJS_TGPU_COMPILE_H_
#define MOTOLII_COMMUNITY_QUICKJS_TGPU_COMPILE_H_

// TypeGPU (.tgpu.js) compiler: evaluates a JavaScript file with a built-in
// TypeGPU-compatible prelude (`tgpu`, `d`) in QuickJS-ng and returns WGSL
// source (preserving leading Motolii `// --...` header directives).

#include <string>

namespace motolii {

// Returns true when `file` ends in `.tgpu.js`.
bool tgpu_is(const std::string& file);

// Compiles a `.tgpu.js` file to WGSL source text. Returns empty string and sets
// `why` on failure.
std::string tgpu_compile_wgsl(const std::string& file, std::string& why);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_QUICKJS_TGPU_COMPILE_H_
