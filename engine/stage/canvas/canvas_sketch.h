#ifndef MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_H_

// Draws 2D p5.js sketch command streams onto Skia Graphite / CPU RGBA canvases.

#include <memory>
#include <string>
#include <vector>

#include "community/script_runner/script_runner.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/image_pixels.h"
#include "stage/render/render_stage.h"

namespace motolii {

// Executes command stream `o` onto `d` via Skia Graphite (`o[0] != 0` clears first).
void sketch_draw(Stage& s, Canvas2D* d, const std::vector<double>& o);
// Headless CPU RGBA rasterization (`d` may be null) for script pixel queries.
std::shared_ptr<const ImagePixels> sketch_rasterize(
    Canvas2D* d, Script* run, const std::vector<double>& o,
    int maxSide = 512);
Canvas2D* sketch_canvas(Stage& s, std::shared_ptr<Script> run,
                        const std::string& fontFile, float high,
                        const char* lay, const Canvas2DFx& fx);
// Offscreen createGraphics() texture for WEBGL sketches.
Canvas2D* sketch_texture(Stage& s, Script* run, const std::string& fontFile,
                         int pic, int wide, int high);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_SKETCH_H_
