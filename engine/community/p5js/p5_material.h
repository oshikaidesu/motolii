#ifndef MOTOLII_COMMUNITY_P5JS_P5_MATERIAL_H_
#define MOTOLII_COMMUNITY_P5JS_P5_MATERIAL_H_

// Builds a Filament material source from a p5.js WEBGL shader pair through
// ANGLE's normalized GLSL and reflection.
#include <string>
#include <vector>

namespace motolii {

struct P5MaterialUniform {
  std::string name;
  std::string type;
  int count = 1;
  int size = 1;
};

struct P5MaterialBuild {
  std::vector<P5MaterialUniform> uniforms;
  std::string materialText;
};

bool p5_build_filament_material(const std::string& vertSrc,
                                const std::string& fragSrc,
                                const std::string& toneKeepGlsl,
                                P5MaterialBuild& out, std::string& why);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_P5JS_P5_MATERIAL_H_
