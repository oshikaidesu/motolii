#ifndef MOTOLII_STAGE_CANVAS_CANVAS_VECTOR_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_VECTOR_H_

// Screen-space continuous rasterization for vector layers:
// - Shapes, Text, and SVG (.svg via official SkSVGDOM) render with Skia
//   Graphite on Motolii's shared Dawn device using the live 4x4 SkM44
//   (Projection * View * LayerModel) into a viewport-bounded tight crop.
// - Lottie (.json / .lot) stays on official ThorVG LottieAnimation + WgCanvas,
//   upgraded to viewport-bounded dynamic rasterization instead of fixed baking.

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <thorvg.h>

#include <array>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

// Creates a continuously rasterized Skia Graphite shape layer (replaces
// fixed-size ThorVG baking for `flat()`).
Canvas2D* vector_shape(Stage& s, const char* form, float wide,
                       const filament::math::mat4f& place, float high,
                       filament::math::float3 colour, const char* lay,
                       filament::math::float4 edge, const Canvas2DFx& fx,
                       float points = 6.f, float inner = 0.5f,
                       float round = 0.f);

// One vector paint layer extracted from a COLRv0/v1 color font glyph.
struct VectorColorLayer {
  std::vector<tvg::PathCommand> cmds;
  std::vector<tvg::Point> pts;
  std::array<float, 4> rgba{1.f, 1.f, 1.f, 1.f};
  int paintKind = 0;  // 0=solid, 1=linear, 2=radial
  std::array<float, 6> gradCoords{0.f, 0.f, 0.f, 0.f, 0.f, 0.f};
  int extend = 0;     // 0=pad, 1=repeat, 2=reflect
  std::vector<std::array<float, 5>> stops;
};

// One OpenType `SVG ` table glyph placed in logical canvas coordinates.
struct VectorSvgGlyphSpec {
  std::string xml;
  float x = 0.f, y = 0.f, size = 0.f, upem = 1000.f;
};

// Descriptor built by `type()` (Blitz + Parley layout) and handed to
// `vector_text()` for continuous Skia Graphite rasterization.
struct VectorTextSpec {
  float w = 0.f, h = 0.f;
  float tall = 0.f;
  float tallBy = 1.f;
  float em = 0.f;
  filament::math::float2 line{0.f, 1.f};
  float fine = -1.f;
  float stroke = 0.f;
  float dx = 0.f, dy = 0.f;
  std::vector<tvg::PathCommand> cmds;
  std::vector<tvg::Point> pts;
  std::vector<std::array<float, 8>> colored;
  std::vector<VectorColorLayer> colorLayers;
  std::vector<VectorSvgGlyphSpec> svgGlyphs;
  // Auto-sizing text backdrop rects `[x, y, w, h, radius]` + RGBA color.
  std::vector<std::array<float, 5>> bgRects;
  std::array<float, 4> bgColor{0.f, 0.f, 0.f, 0.f};
  std::vector<filament::math::float2> letters;
  std::vector<filament::math::float2> boxes;
  std::vector<filament::math::float2> contourOffsets;
  std::vector<filament::math::float2> contourYBounds;
  float layoutWideBy = 0.f;
  std::vector<std::array<float, 4>> glyphBoxes;
  bool lettersDown = false;
  float linePitch = 0.f;
  filament::math::float4 bands{0.f};
  std::string words;
  std::string fontFile;
  float textWide = 0.f, textAt = 0.f;
  std::function<void(Canvas2D*, const std::string&)> retype;
};

// Creates a continuously rasterized Skia Graphite text layer.
Canvas2D* vector_text(Stage& s, VectorTextSpec spec,
                      const filament::math::mat4f& place, float high,
                      filament::math::float3 colour, const char* lay,
                      filament::math::float4 edge, const Canvas2DFx& fx);

// Creates a continuously rasterized Skia Graphite SVG layer via official
// `SkSVGDOM` (including CSS `@keyframes` animated SVGs). Returns nullptr if the
// file cannot be parsed by SkSVGDOM (caller may fall back).
Canvas2D* vector_svg(Stage& s, const char* file, const std::string& svgText,
                     const filament::math::mat4f& place, float high,
                     filament::math::float3 ground, bool shown, const char* lay,
                     const Canvas2DFx& fx);

// One note rectangle in a MIDI piano roll (in roll points, top-left origin).
struct VectorMidiNote {
  float x = 0.f, y = 0.f, w = 0.f, h = 0.f, inset = 0.f;
};

// Creates a continuously rasterized Skia Graphite MIDI piano-roll layer
// (replaces fixed-texture ThorVG SVG node mutation with viewport-culled RRects).
Canvas2D* vector_midi_roll(Stage& s, float rollW, float rollH,
                           std::vector<VectorMidiNote> notes,
                           const filament::math::mat4f& place, float high,
                           const char* lay, const Canvas2DFx& fx);

// Attaches viewport-bounded continuous rasterization to an existing ThorVG
// Lottie `Canvas2D` so zooming re-rasterizes cleanly up to viewport resolution.
void vector_attach_lottie(Stage& s, Canvas2D* d, float srcW, float srcH,
                          float high, filament::math::float3 ground,
                          const Canvas2DFx& fx);

// Synchronizes live path/trim/stroke/SVG-frame/MIDI-lit updates into `d->vector`.
void vector_sync_path(Stage& s, Canvas2D* d, const tvg::PathCommand* cmds,
                      uint32_t cmdsCnt, const tvg::Point* pts, uint32_t ptsCnt);
void vector_sync_trim(Canvas2D* d, filament::math::float3 trim);
void vector_sync_strokes(Stage& s, Canvas2D* d, float primaryW,
                         const std::vector<float>& rimW);
bool vector_sync_color(Canvas2D* d, bool edge, filament::math::float3 colour);
void vector_sync_midi_lit(Canvas2D* d, const std::vector<float>& lit,
                          const std::vector<tvg::Matrix>& moves,
                          filament::math::float3 baseColour);
void vector_mark_dirty(Canvas2D* d);
uint64_t vector_content_version(const Canvas2D* d);

// Exact curve-accurate hit test for Path-kind continuous vector layers in
// layer-local coordinates (z = 0, y up). Returns false when `d` is not a
// Path-kind vector layer (caller should fall back to quad hit testing).
bool vector_hit_test(const Canvas2D* d, float localX, float localY,
                     float slopLocal, bool& exact, float& dist2Local);

// Unregisters `d` from `s.continuousVectors` and releases retired GPU textures.
void vector_unregister(Stage& s, Canvas2D* d);

// Stage pre-pass hook (`Stage::continuousRasterize`): rasterizes all
// continuously-rasterized vectors visible in `scene` for `(cam, vp)`.
void vector_rasterize_scene(Stage& s, filament::Scene* scene,
                            const filament::Camera& cam, StageViewport vp);

// Probes an SVG file's aspect ratio (width / height) via official `SkSVGDOM`.
float vector_svg_aspect(const char* file);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_VECTOR_H_
