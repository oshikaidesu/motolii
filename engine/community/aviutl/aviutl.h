#ifndef MOTOLII_COMMUNITY_AVIUTL_AVIUTL_H_
#define MOTOLII_COMMUNITY_AVIUTL_AVIUTL_H_
// AviUtl/AviUtl2 script parsing, parameter extraction, and HLSL/GLSL-to-WGSL compilation.
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

#include "community/quickjs/script.h"

namespace motolii {

bool aviutl_is(const std::string& file);
// Reads script as UTF-8, falling back from CP932 for AviUtl1 files.
std::string aviutl_read_file(const std::string& path);
inline std::string aviutl_path(const std::string& file) {
  return file.substr(0, file.find('#', file.rfind('/') + 1));
}
// Percent-encodes spaces and slashes so script names stay one token in space-delimited lists.
inline const std::pair<const char*, const char*> aviutl_coded[] = {
    {" ", "%20"}, {"/", "%2F"}};
inline std::string aviutl_word(std::string name) {
  for (const auto& [plain, coded] : aviutl_coded)
    for (size_t at; (at = name.find(plain)) != std::string::npos;)
      name.replace(at, 1, coded);
  return name;
}
inline std::string aviutl_unword(std::string word) {
  for (const auto& [plain, coded] : aviutl_coded)
    for (size_t at; (at = word.find(coded)) != std::string::npos;)
      word.replace(at, 3, plain);
  return word;
}
// Extracts `own` (target "@" section) and `all` (whole file, since shaders are shared across sections).
bool aviutl_text(const std::string& file, std::string& own, std::string& all,
                 std::string& why);
// Header-declared script variable (--track@, --check@, --color@, --select@, --value@, or legacy numbered forms).
struct AviutlVar {
  std::string var, kind, expr, label;
  double usual = 0, step = 1;
  bool truth = false, unset = false, named = false;
  std::vector<double> values;
  std::vector<std::string> choices;
};
std::vector<AviutlVar> aviutl_vars(const std::string& text);
std::vector<ScriptParameter> aviutl_parameters(const std::string& file);
// HLSL-to-WGSL shader with cbuffer-to-WGSL float copy map (from/to byte offsets, count floats).
struct AviutlShader {
  std::string wgsl, why;
  int textureCount = 1;
  uint32_t bytes = 0;
  std::vector<uint32_t> from, to, count;
};
const AviutlShader& aviutl_shader(const std::string& hlsl,
                                  const std::string& entry, bool clip);

struct AviutlGlslUniform {
  std::string name;
  uint32_t offset = 0;
  uint32_t bytes = 0;
  uint8_t kind = 0;  // 0 = f32, 1 = i32, 2 = u32
  uint8_t cols = 1;
  uint8_t rows = 1;
  uint32_t colStride = 4;
};

struct AviutlGlslShader {
  std::string wgsl, why;
  int textureCount = 0;
  uint32_t uboBytes = 0;
  std::vector<AviutlGlslUniform> uniforms;
};

const AviutlGlslShader& aviutl_glsl_shader(const std::string& path,
                                           bool forceReload);

void register_aviutl_fx_runtime();

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_AVIUTL_AVIUTL_H_
