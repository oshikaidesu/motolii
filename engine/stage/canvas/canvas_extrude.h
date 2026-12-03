#ifndef MOTOLII_STAGE_CANVAS_CANVAS_EXTRUDE_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_EXTRUDE_H_

// Continuous 2D vector path flattening, libtess2 triangulation, watertight 3D
// extrusion along Z, and local-space contour extraction for 3D shelf effects.

#include <math/vec2.h>
#include <thorvg.h>

#include <cstddef>
#include <cstdint>
#include <functional>
#include <vector>

#include "stage/canvas/path_operations.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct Canvas2D;

// Flattens ThorVG path commands into polyline rings for libtess2. Straight
// segments stay exact; curved segments are subdivided adaptively.
void path_to_rings(const tvg::PathCommand* by, uint32_t cnt,
                   const tvg::Point* at,
                   std::vector<std::vector<filament::math::float2>>& rings,
                   uint32_t ptsCnt = UINT32_MAX);

// Tessellates closed 2D rings with libtess2 (`winding` is TESS_WINDING_ODD or
// TESS_WINDING_NONZERO), calling `point(x, y)` for each vertex and appending
// triangle indices offset by `base` to `idx`.
void tess_fill_rings(
    const std::vector<std::vector<filament::math::float2>>& rings, int winding,
    uint32_t base, const std::function<void(float, float)>& point,
    std::vector<uint32_t>& idx);

// Batch filter called once with all candidate boundary edge midpoints and
// outward unit normals in stage XY. Entries marked non-zero in `skip` omit
// their side wall (e.g. an interior seam shared flush between fill and stroke).
using SideSkipBatch = std::function<void(
    const std::vector<filament::math::float2>& mids,
    const std::vector<filament::math::float2>& nrms,
    std::vector<uint8_t>& skip)>;

// Extrudes a 2D triangulated part `[vStart..end), [iStart..end)` in `m` along Z
// into a continuous watertight 3D solid spanning `[-halfZ, +halfZ]` with
// `zSlices >= 1` side subdivisions and exact analytical outward normals.
void extrude_2d_part(Mesh& m, size_t vStart, size_t iStart, float halfZ,
                     int zSlices = 1, const SideSkipBatch& skipSides = {});

// Extracts continuous closed 2D contour rings from a vector Canvas2D in local
// stage coordinates centered at (0, 0) (each ring is packed `[x0, y0, ...]`,
// Y pointing up, matching three.js solid scripts). Returns false if `d` has no
// vector path.
bool canvas_vector_contours(const Canvas2D* d,
                            std::vector<std::vector<float>>& out);

// Decomposes a vector Canvas2D's current (possibly deformed) silhouette into
// convex 2D polygons via libtess2 in local stage coordinates (Y up), recentered
// around `(aboutX, aboutY)`. When `copy >= 0` and `d` is split into letters/
// lines, only contours inside that copy's slice are included.
bool canvas_silhouette_polygons(
    const Canvas2D* d, int copy, float aboutX, float aboutY,
    std::vector<std::vector<filament::math::float2>>& outPolys);

// Extracts the layer's vector path commands and points at an arbitrary
// `PathDeform` state (reusing `d->outline`/`d->shape` when `deform` matches
// `d->bent`, otherwise evaluating on a temporary CPU shape without mutating
// `d`), optionally sliced to split-letter copy `copy >= 0`.
bool canvas_path_at(const Canvas2D* d, const PathDeform& deform, int copy,
                    std::vector<tvg::PathCommand>& outCmds,
                    std::vector<tvg::Point>& outPts, double* pathW,
                    double* pathH, double* sheetH);

// Same as `canvas_silhouette_polygons`, evaluating the layer's path
// deformations at an arbitrary solve time without mutating `d->shape`.
bool canvas_silhouette_polygons_bent(
    const Canvas2D* d, int copy, float aboutX, float aboutY,
    const PathDeform& deform,
    std::vector<std::vector<filament::math::float2>>& outPolys);

// Extracts live convex 2D collider polygons directly from a p5.js/Canvas2D
// sketch's recorded vector path commands at frame `frame` / time `at` (skipping
// full-canvas background fills), in local stage coordinates (Y up).
bool canvas_sketch_polygons(
    Canvas2D* d, int frame, double at, float aboutX, float aboutY,
    std::vector<std::vector<filament::math::float2>>& outPolys);

// Decomposes normalized [0..1] 2D contours (e.g. from OpenCV cv_trace_contours)
// into convex 2D polygons in local stage coordinates centered at (0, 0), Y up.
bool canvas_contours_to_polygons(
    const std::vector<std::vector<std::pair<double, double>>>& normContours,
    float halfW, float halfH, float aboutX, float aboutY,
    std::vector<std::vector<filament::math::float2>>& outPolys);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_EXTRUDE_H_
