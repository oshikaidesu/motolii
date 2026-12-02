#ifndef MOTOLII_GPU_ANGLE_PRELUDE_H_
#define MOTOLII_GPU_ANGLE_PRELUDE_H_
// Pure spec-compliant GLSL preludes for ISF 2.0 (.fs/.vs), Shadertoy, and raw
// GLSL ES 1.00 / 3.00 on Google ANGLE. Zero AST rewriting, zero legacy macros.

#include <string>
#include <vector>

namespace motolii {

struct AngleIsfInput {
  std::string name;
  std::string type;  // float, int, long, bool, event, color, point2D, image, audio, audioFFT
  std::string label;
  double def_val[4] = {0, 0, 0, 1};
  double min_val[4] = {0, 0, 0, 0};
  double max_val[4] = {1, 1, 1, 1};
  std::vector<int> values;
  std::vector<std::string> labels;
};

struct AngleIsfPass {
  std::string target;
  bool persistent = false;
  bool float_target = false;
  std::string width_expr;
  std::string height_expr;
};

struct AnglePreparedGlsl {
  std::string source;         // Official prelude + unmodified user fragment GLSL
  std::string vertex_source;  // Non-empty when paired with a custom ISF .vs
  std::string raw_body;       // User fragment GLSL body without prelude
  std::string description;
  std::string credit;
  std::vector<std::string> categories;
  std::vector<AngleIsfInput> inputs;
  std::vector<AngleIsfPass> passes;
  bool is_isf = false;
  bool is_shadertoy = false;
  bool is_es300 = false;
};

// Prepends only the official ISF 2.0 or Shadertoy uniform/helper prelude
// without rewriting or translating the user's shader body.
bool angle_prepare_glsl(const std::string& raw_source, AnglePreparedGlsl& out,
                        std::string* error = nullptr,
                        const std::string& raw_vertex_source = {});

}  // namespace motolii

#endif  // MOTOLII_GPU_ANGLE_PRELUDE_H_
