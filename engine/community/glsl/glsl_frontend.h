#ifndef MOTOLII_COMMUNITY_GLSL_GLSL_FRONTEND_H_
#define MOTOLII_COMMUNITY_GLSL_GLSL_FRONTEND_H_

// GLSL vertex preprocessing and uniform reflection via Filament's bundled glslang.
#include <map>
#include <string>
#include <vector>

namespace motolii {

struct GlslVar {
  std::string name;
  // GLSL type name: "float", "int", "bool", "vec2", "vec3", "vec4",
  // "mat3", "mat4", "sampler2D", "samplerCube", etc.
  std::string type;
  int arraySize = 1;  // 1 for non-arrays.
};

struct GlslReflection {
  // Source after glslang preprocessing (comments and #line/#version/#extension removed).
  std::string preprocessed;
  std::vector<GlslVar> uniforms;
};

// Preprocesses vertex GLSL via glslang and extracts uniform declarations in order.
// `parsePreamble` is prepended only during AST parsing (e.g. host-provided stubs).
bool glsl_reflect(const std::string& source, const std::string& parsePreamble,
                  GlslReflection& out, std::string& why);

// Strips top-level `uniform` and `precision` declarations at brace depth 0.
std::string glsl_strip_uniform_decls(const std::string& preprocessed);

// Replaces whole-word identifier tokens using `renames` (skipping `.member` fields).
std::string glsl_rename_idents(const std::string& preprocessed,
                               const std::map<std::string, std::string>& renames);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_GLSL_GLSL_FRONTEND_H_
