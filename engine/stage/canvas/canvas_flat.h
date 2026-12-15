#ifndef MOTOLII_STAGE_CANVAS_CANVAS_FLAT_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_FLAT_H_

// Flat vector mesh tessellation (libtess2 + Skia stroker), deformation, and Lottie layer sheets.

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>

#include <array>
#include <cstdint>
#include <vector>

#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

// Tessellates fill/stroke into d->sheet; returns per-part index end offsets.
std::vector<uint32_t> shape_cut(Canvas2D* d, float trimFrom, float trimTo,
                                bool refill);
// Creates an MSAA flat vector mesh drawn directly with flat.mat (no raster texture).
Canvas2D* flat_mesh(Stage& s, const char* form, float wide,
                    const filament::math::mat4f& place, float high,
                    filament::math::float3 colour, const char* lay = nullptr,
                    filament::math::float4 edge = filament::math::float4{0.f},
                    const Canvas2DFx& fx = {}, float points = 6.f,
                    float inner = 0.5f, float round = 0.f);
bool flat_recolor(Canvas2D* d, bool edge, filament::math::float3 colour);
// Shared path-deformation pipeline (trace, path ops, morph, Skia boolean, voxel).
void apply_shape_deformation(Canvas2D* d, tvg::Shape* target,
                             const std::array<float, 12>& normBend,
                             const std::vector<PathOpStep>& steps,
                             const Canvas2D::Other& join,
                             const Canvas2D::Other& morph,
                             const Canvas2D::Other& trace);
// Rebuilds cut mesh triangles with trim/bend/boolean/morph/trace (cached by inputs).
void cut_at(Stage& s, Canvas2D* d, filament::math::float3 trim,
            const std::array<float, 12>& bend, Canvas2D::Other join = {},
            Canvas2D::Other morph = {}, Canvas2D::Other trace = {},
            const std::vector<PathOpStep>& steps = {},
            float edgeWide = -1.f, int wantZSlices = 1);
// Renders one Lottie layer on its own sheet (transform applied via lottie_motion.h).
Canvas2D* layer_canvas(Stage& s, const char* file, uint32_t id, float pixel,
                       filament::math::float4* box);
std::vector<uint32_t> canvas_deep(Stage& s, Canvas2D* d);
void layer_at(Stage& s, Canvas2D* d, float frame);
void canvas_sync_filament_texture(Stage& s, Canvas2D* d);
// Releases canvas GPU/ThorVG resources asynchronously after in-flight frames finish.
void canvas_off(Stage& s, Canvas2D* d);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_FLAT_H_
