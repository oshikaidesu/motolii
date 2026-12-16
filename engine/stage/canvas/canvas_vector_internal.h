#ifndef MOTOLII_STAGE_CANVAS_CANVAS_VECTOR_INTERNAL_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_VECTOR_INTERNAL_H_

// Internal types and helpers shared across canvas_vector*.cpp.

#include <SkSVGDOM.h>
#include <include/core/SkCanvas.h>
#include <include/core/SkImage.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPath.h>
#include <include/core/SkShader.h>
#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <thorvg.h>

#include <array>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "gpu/wgpu_fwd.h"
#include "stage/canvas/canvas_vector.h"

struct MotoliiSvg;

namespace motolii {

struct VectorScene {
  enum class Kind { Path, Svg, Lottie, MidiRoll } kind = Kind::Path;

  // Logical vector coordinate space [0, logicalW] x [0, logicalH] mapped to
  // [-halfX, +halfX] x [-halfY, +halfY] on `d->sheet`.
  float logicalW = 1.f, logicalH = 1.f;
  float sheetHigh = 1.f;
  float quadMinX = 0.f, quadMinY = 0.f, quadMaxX = 1.f, quadMaxY = 1.f;
  filament::math::float3 ground{-1.f};

  // True: screen-space continuous rasterization (tight viewport crop + SkM44).
  // False: dynamic projected-resolution local texture (for split/copies/bevel).
  bool screenSpace = true;

  // Path-kind state (Shapes & Text).
  SkPath path;
  // Populated only when `fx.heads != 0` so open-contour arrowheads evaluate
  // exact trimmed endpoints via `sk_ends`.
  std::vector<tvg::PathCommand> pathCmds;
  std::vector<tvg::Point> pathPts;
  filament::math::float3 fillRgb{1.f};
  filament::math::float4 edgeRgba{0.f};  // rgb + initial width in logical units
  bool hollow = false;
  bool openLine = false;
  bool isNull = false;
  bool evenOdd = false;
  float openDefaultThick = 0.f;
  bool hasCustomGradBox = false;
  float gradOx = 0.f, gradOy = 0.f, gradW = 1.f, gradH = 1.f;
  Canvas2DFx fx;
  float strokeScale = 1.f;
  float builtStrokeOut = 0.f;
  float livePrimaryW = 0.f;
  std::vector<float> liveRimW;
  filament::math::float3 trim{0.f};
  int defaultJoin = 0;  // 0=Miter (shapes), 1=Round (text)
  sk_sp<SkImage> mediaImage;
  std::vector<std::array<float, 8>> textColors;
  struct SkColorLayer {
    SkPath path;
    std::array<float, 4> rgba{1.f, 1.f, 1.f, 1.f};
    int paintKind = 0;
    std::array<float, 6> gradCoords{0.f, 0.f, 0.f, 0.f, 0.f, 0.f};
    int extend = 0;
    std::vector<std::array<float, 5>> stops;
  };
  struct SkSvgGlyph {
    sk_sp<SkSVGDOM> dom;
    float x = 0.f, y = 0.f, scale = 1.f, size = 0.f;
  };
  std::vector<SkColorLayer> textColorLayers;
  std::vector<SkSvgGlyph> textSvgGlyphs;
  std::vector<std::array<float, 5>> textBgRects;
  std::array<float, 4> textBgColor{0.f, 0.f, 0.f, 0.f};
  float textDx = 0.f, textDy = 0.f;

  // SVG-kind state (official SkSVGDOM).
  sk_sp<SkSVGDOM> svgDom;
  std::shared_ptr<MotoliiSvg> cssSvg;
  int svgFrame = 0;
  int lastParsedSvgFrame = -1;

  // Lottie-kind state (official ThorVG WgCanvas + LottieAnimation).
  tvg::Picture* lottiePaint = nullptr;
  float lottieSrcW = 1.f, lottieSrcH = 1.f;

  // MidiRoll-kind state (pure Skia Graphite viewport-culled RRect notes).
  std::vector<VectorMidiNote> midiNotes;
  std::vector<float> midiLit;
  std::vector<tvg::Matrix> midiMoves;
  filament::math::float3 midiBaseColour{0xed / 255.f, 0x9e / 255.f,
                                        0x85 / 255.f};

  // Cached gradient SkShaders keyed by ramp stops + box to skip per-frame
  // OKLab/HSV expansion and SkShaders::*Gradient allocation.
  struct CachedShader {
    uint64_t key = 0;
    sk_sp<SkShader> shader;
  };
  mutable CachedShader fillShaderCache;
  mutable CachedShader edgeShaderCache;
  mutable std::vector<CachedShader> rimShaderCache;

  // Dynamic GPU backing & dirty tracking.
  uint64_t contentVersion = 1;
  uint64_t lastRenderHash = 0;
  uint32_t allocW = 0, allocH = 0;
  uint8_t allocMips = 1;
  uint32_t localShrinkFrames = 0;
  // Tracks whether `screenBox` was set non-zero so local/offscreen paths skip
  // redundant per-frame `for_each_sheet_material` resets.
  bool screenBoxActive = false;
  // Old WGPUTextures deferred for 2 frames before release so Filament's
  // in-flight WebGPU command buffers never reference freed textures.
  struct RetiredTex {
    WGPUTexture wgpu = nullptr;
    uint64_t releaseAtFrame = 0;
  };
  std::vector<RetiredTex> retired;
};

struct StrokeBand {
  size_t rimIndex = 0;
  bool primary = false;
  float width = 0.f;
  int align = 0;  // -1 inside, 0 center, 1 outside
  int cap = -1;
  int join = -1;
  SkPaint::Cap fallbackCap = SkPaint::kButt_Cap;
  SkPaint::Join fallbackJoin = SkPaint::kMiter_Join;
  float dash = 0.f;
  float gap = 0.f;
  float dashFrom = 0.f;
};

struct StrokeStack {
  float primaryW = 0.f;
  StrokeBand primary;
  std::vector<StrokeBand> behind;  // outside rims (inner-to-outer)
  std::vector<StrokeBand> ahead;   // inside and center rims
  float maxStrokeOut = 0.f;        // outward stroke reach (no arrowheads)
  float maxReachOut = 0.f;         // outward reach including arrowheads
  bool hasMiter = false;
};

namespace vector_detail {

// canvas_vector_stroke.cpp
SkPath build_sk_path(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt, bool evenOdd);
StrokeStack compute_stroke_stack(const VectorScene& v);
void compute_stroke_reach(const VectorScene& v, float& maxOut, bool& hasMiter,
                          float* strokeVisualOut = nullptr);
void draw_vector_path_scene(SkCanvas& c, const VectorScene& v);

// canvas_vector_sources.cpp
void draw_midi_roll_scene(SkCanvas& c, const VectorScene& v);
void sync_css_svg_dom(Stage& s, VectorScene& v);

// canvas_vector.cpp
void register_continuous(Stage& s, Canvas2D* d);
Canvas2D* finish_vector_canvas(Stage& s, Canvas2D* d,
                               std::shared_ptr<VectorScene> v,
                               const filament::math::mat4f& place, float high,
                               bool shown, const char* lay,
                               const Canvas2DFx& fx);

}  // namespace vector_detail

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_VECTOR_INTERNAL_H_
