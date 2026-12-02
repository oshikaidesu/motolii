#ifndef MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_GRAPHITE_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_GRAPHITE_H_

// Native Skia Graphite on Dawn Canvas2D renderer for 2D sketches (p5.js /
// Dwitter / tixy / Canvas2D). Draws directly into Canvas2D::target (WGPUTexture)
// with zero CPU readback and native GPU gradients, clips, blends, and CoreText.

#include <vector>

#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

bool sketch_draw_graphite(Stage& s, Canvas2D* d, const std::vector<double>& o);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_GRAPHITE_H_
