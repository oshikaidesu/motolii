#ifndef MOTOLII_COMMUNITY_THREE_THREE_MATERIAL_H_
#define MOTOLII_COMMUNITY_THREE_THREE_MATERIAL_H_

// Builds a Filament material source from a three.js ShaderMaterial pair
// through ANGLE's normalized GLSL and reflection.
#include <string>

namespace motolii {

struct ThreeMaterialSpec {
  std::string name;
  std::string vertSrc;
  std::string fragSrc;
  std::string definesJson;
  std::string uniformsJson;
  bool transparent = false;
  int side = 0;
  bool isRaw = false;
};

bool three_build_filament_material(const ThreeMaterialSpec& spec,
                                   std::string& matText, std::string& why);

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_THREE_THREE_MATERIAL_H_
