#ifndef MOTOLII_COMMUNITY_GLSL_GLSL_FRONTEND_H_
#define MOTOLII_COMMUNITY_GLSL_GLSL_FRONTEND_H_

// Real GLSL preprocessing and AST reflection powered by Filament's bundled
// glslang compiler (replacing ad-hoc regex parsers and hand-rolled #if logic).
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
  // Source after glslang's real preprocessor (#include and #if/#ifdef resolved,
  // comments stripped, #line/#version/#extension removed).
  std::string preprocessed;
  std::vector<GlslVar> uniforms;
  std::vector<GlslVar> inputs;   // varying / in / attribute
  std::vector<GlslVar> outputs;  // fragment out (GLSL ES 300)
  // Top-level user-defined functions, globals, and structs (excluding `main`).
  std::vector<std::string> userDecls;
};

// Thread-safe one-time glslang::InitializeProcess().
void glsl_init();

// Runs glslang's real preprocessor (resolving #include via `includes` when
// provided) and AST parser to extract uniforms, stage I/O, and top-level
// declarations in exact source order.
// `definesPreamble` is prepended during preprocessing (e.g. `#define FOO 1\n`).
// `parsePreamble` is prepended only during AST parsing (e.g. host-provided
// built-in function stubs such as Three.js's linearToOutputTexel/luminance).
bool glsl_reflect(const std::string& source, bool isVertex,
                  const std::string& definesPreamble,
                  const std::string& parsePreamble,
                  const std::map<std::string, std::string>* includes,
                  GlslReflection& out, std::string& why);

// Strips top-level storage-qualified declarations (uniform / varying / in /
// out / attribute / precision) at brace depth 0 from glslang-preprocessed GLSL
// using a deterministic token/brace scanner (zero regex).
std::string glsl_strip_decls(const std::string& preprocessed,
                             bool stripUniforms, bool stripVaryings,
                             bool stripOutputs = false);

// Replaces whole-word identifier tokens using `renames` (skipping `.member`
// field names after `.`), without regex.
std::string glsl_rename_idents(const std::string& preprocessed,
                               const std::map<std::string, std::string>& renames);

// Rewrites `texture(samplerName, ...)` and `texture2D(samplerName, ...)` calls
// to `replacement(...)` using a token scanner (zero regex).
std::string glsl_rewrite_sampler_calls(const std::string& preprocessed,
                                       const std::string& samplerName,
                                       const std::string& replacement);

// Inserts `prologue` immediately after the opening `{` of `void main(...)`.
std::string glsl_inject_main_prologue(const std::string& preprocessed,
                                      const std::string& prologue);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_GLSL_GLSL_FRONTEND_H_
