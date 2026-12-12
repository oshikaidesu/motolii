#ifndef MOTOLII_DOCUMENT_EVALUATE_EVALUATE_SHAPE_H_
#define MOTOLII_DOCUMENT_EVALUATE_EVALUATE_SHAPE_H_

// What doc_evaluate does at one time for a shape layer whose path is cut into
// triangles: the path operations with other shapes, its trail and its freehand
// drawing.

#include <math/vec3.h>

#include <string>
#include <vector>

#include "stage/canvas/path_operations.h"

namespace motolii {

struct Doc;
struct DocShownLayer;

// Single source of truth for built-in shape defaults (`wide`, `points`, `inner`).
inline double shape_default_wide(const std::string& shape) {
  return shape == "line" ? 25.0 : shape == "wave" ? 10.0 : 1.0;
}
inline double shape_default_points(const std::string& shape) {
  return shape == "star"       ? 5.0
         : shape == "rect"     ? 4.0
         : shape == "arc"      ? 270.0
         : shape == "squircle" ? 4.0
         : shape == "cog"      ? 12.0
         : shape == "spiral"   ? 3.0
         : shape == "wave"     ? 4.0
                               : 6.0;
}
inline double shape_default_inner(const std::string& shape) {
  return shape == "cog"       ? 0.2
         : shape == "arc"     ? 0.3
         : shape == "spiral"  ? 0.1
         : shape == "chamfer" ? 0.3
         : shape == "rect"    ? 0.0
                              : 0.5;
}

// Reads the layer's ordered `path_ops` stack (empty when unset, in which case
// legacy single properties apply) and resolves the active trim range.
std::vector<PathOpStep> doc_path_op_steps(Doc& d, int layer, double now,
                                          filament::math::float3& trimOut);

// Evaluates the layer's full path deformation state (round, bloat, zigzag,
// offset, rough, resample, voxel, path_smooth, or explicit `path_ops`) at
// time `at`. Single source of truth for rendering, physics, and script SDFs.
PathDeform doc_path_deform(Doc& d, int layer, double at,
                           filament::math::float3* trimOut = nullptr);

// Cuts the path of a layer again when the path changed. `t` is the layer as it
// is on the stage. Does nothing for a layer that is not such a shape.
void evaluate_cut_shape(Doc& d, int layer, DocShownLayer& t, double now);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_EVALUATE_SHAPE_H_
