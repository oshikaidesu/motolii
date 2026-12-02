#ifndef MOTOLII_GPU_ANGLE_PRELUDE_H_
#define MOTOLII_GPU_ANGLE_PRELUDE_H_
// Spec-compliant thin GLSL preludes for running ISF (.fs), Shadertoy, and raw
// GLSL ES directly on Google ANGLE with zero AST rewriting or SPIR-V/WGSL
// translation.

#include <string>
#include <vector>

namespace motolii {

struct AngleIsfInput {
  std::string name;
  std::string type;  // float, int, long, bool, event, color, point2D, image, audio, audioFFT
  std::string label;
  double def_val[4] = {0, 0, 0, 1};
  double min_val = 0.0;
  double max_val = 1.0;
};

struct AngleIsfPass {
  std::string target;
  bool persistent = false;
  bool float_target = false;
  std::string width_expr;
  std::string height_expr;
};

struct AnglePreparedGlsl {
  std::string source;         // Spec prelude + unmodified user fragment GLSL
  std::string vertex_source;  // Non-empty when paired with a custom ISF .vs
  std::string description;
  std::string credit;
  std::vector<AngleIsfInput> inputs;
  std::vector<AngleIsfPass> passes;
  bool is_isf = false;
  bool is_shadertoy = false;
  bool is_es300 = false;
};

// Prepends the official ISF 2.0 / Shadertoy / GLSL ES prelude without
// modifying or translating the user's shader body.
bool angle_prepare_glsl(const std::string& raw_source, AnglePreparedGlsl& out,
                        std::string* error = nullptr,
                        bool prefer_es300 = true,
                        const std::string& raw_vertex_source = {});

}  // namespace motolii

#endif  // MOTOLII_GPU_ANGLE_PRELUDE_H_
