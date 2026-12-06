#ifndef MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_GRAPHITE_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_GRAPHITE_H_

// Native Skia (Graphite on Dawn & CPU raster) Canvas2D renderer for 2D sketches
// (p5.js / Dwitter / tixy / Canvas2D). Draws directly into Canvas2D::target
// (WGPUTexture) or a CPU raster surface via one shared replay path.

#include <webgpu/webgpu.h>

#include <memory>
#include <vector>

#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/image_pixels.h"
#include "stage/render/render_stage.h"

class SkCanvas;

namespace motolii {

void sketch_replay_skia(SkCanvas& c, SkiaGraphiteHost* skia, Canvas2D* d,
                        const std::vector<double>& o, float scale,
                        bool forceWipe = false);
bool sketch_draw_graphite(Stage& s, Canvas2D* d, const std::vector<double>& o);
bool sketch_clear_graphite(Stage& s, WGPUTexture target);
std::shared_ptr<const ImagePixels> sketch_rasterize_skia(
    Canvas2D* d, int fw, int fh, float density, const std::vector<double>& o,
    int maxSide);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_GRAPHITE_H_
