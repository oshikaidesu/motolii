#ifndef MOTOLII_COMMUNITY_GLSL_ANGLE_TRANSLATE_H_
#define MOTOLII_COMMUNITY_GLSL_ANGLE_TRANSLATE_H_

// ESSL translation through ANGLE's shader translator, then Tint's WGSL writer.
#include <cstdint>
#include <string>
#include <vector>

namespace motolii {

enum class AngleStage { Vertex, Fragment };
enum class AngleSpec { WebGL1, WebGL2 };

struct AngleVariable {
  std::string name;
  std::string mappedName;
  uint32_t type = 0;  // GL type enum.
  std::vector<uint32_t> arraySizes;
  std::vector<AngleVariable> fields;
  bool active = false;
  bool builtIn = false;
  bool opaque = false;
  int descriptorSet = -1;
  int binding = -1;         // The texture binding for a combined sampler; otherwise the resource binding.
  int textureBinding = -1;  // WGSL texture half of a combined sampler.
  int samplerBinding = -1;  // WGSL sampler half of a combined sampler.
};

struct AngleReflection {
  std::vector<AngleVariable> uniforms;
  std::vector<AngleVariable> attributes;
  std::vector<AngleVariable> inputVaryings;
  std::vector<AngleVariable> outputVaryings;
  std::vector<AngleVariable> outputVariables;
  int defaultUniformsBinding = -1;
  int driverUniformsBinding = -1;
  bool driverUniformsImmediate = false;
  bool driverUniformsActive = false;
};

struct AngleTranslation {
  std::vector<uint32_t> spirv;
  std::string wgsl;
  AngleReflection reflection;
};

struct AngleGlslTranslation {
  std::string glsl;
  AngleReflection reflection;
};

// Compiles one ESSL shader to SPIR-V with ANGLE, assigns Motolii's group-0
// binding contract in the SPIR-V itself, and converts the result to WGSL with Tint.
// Opaque uniform k is texture 2k and sampler 2k+1; the default uniform block is 2N.
bool angle_translate(const std::string& source, AngleStage stage, AngleSpec spec,
                     AngleTranslation& out, std::string& why);

// Compiles one ESSL 100 or ESSL 300 shader to ANGLE's normalized GLSL 330 text.
bool angle_translate_glsl(const std::string& source, AngleStage stage, AngleSpec spec,
                          AngleGlslTranslation& out, std::string& why);

// GLSL's own spelling of one GL type enum from ANGLE reflection, or nullptr.
const char* angle_glsl_type_name(uint32_t type);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_GLSL_ANGLE_TRANSLATE_H_
