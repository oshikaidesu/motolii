#ifndef MOTOLII_STAGE_CANVAS_CANVAS_CACHE_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_CACHE_H_

// Per-layer canvas state, shared disk-cache I/O, and path outline helpers.

#include <filament/MaterialInstance.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <thorvg.h>
#include <thorvg_lottie.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "stage/canvas/path_operations.h"
#include "stage/render/render_stage.h"

namespace motolii {

class Script;
struct VectorScene;

// Drawing options for a 2D vector (Skia Graphite) or 3D extruded cut layer.
// Lengths are fractions of the layer height unless noted; see over().
struct Canvas2DFx {
  bool split = false;  // each letter as a separate copy
  bool splitWords = false;
  bool splitLines = false;
  // Draws all copies in one instanced draw, so no copy gets its own color or
  // clear. See add_parts in render.h.
  bool together = false;
  // The layer has depth: the sheet becomes a box and the image is pushed
  // through it. See deep.glsl.
  bool thick = false;
  // The layer is lit by the scene's lights. See flat_lit in flat.mat and
  // doc_lit.
  bool lit = false;
  // Name of the material applied to the layer, with the image as its color.
  // Selects flat_<wear> in flat.mat. See doc_sheet_material. Empty means none.
  std::string wear;
  // Cuts the edges of the box as the project says. See deep.glsl and
  // canvas_edge.h.
  bool bevel = false;
  // Extra outlines, each outside the previous one.
  struct Rim {
    filament::math::float4 color;  // rgb + width fraction of layer height
    std::vector<filament::math::float4> ramp;
    std::vector<float> rampAt;
    int cap = -1, join = -1,
        align = 0;  // align: -1 inside, 0 center, 1 outside
    // dash is the length of each dash; gap is the gap between them. When gap
    // is 0 it equals dash, so a dash set alone draws evenly spaced dashes.
    float dash = 0.f, gap = 0.f, dashFrom = 0.f;
  };
  std::vector<Rim> rims;
  // Primary stroke presence, alignment (-1 inside, 0 center, 1 outside), and
  // optional gradient ramp.
  bool hasEdge = true;
  int edgeAlign = 0;
  std::vector<filament::math::float4> edgeRamp;
  std::vector<float> edgeRampAt;
  // Animated words (Timecode / Count Up / sourceText) bypass static cut meshes.
  bool wordsMove = false;
  // Vertical-rl OpenType typesetting (vert/vrt2/vmtx) when true.
  bool column = false;
  // CSS line-break kinsoku mode ("normal", "strict", "loose", "none").
  std::string kinsoku;
  // Hang trailing punctuation (、。，．) outside the line/column measure.
  bool hanging = false;
  // Auto hyphenation + Unicode soft-hyphen line breaks.
  bool hyphens = false;
  // Shrink font size automatically to fit wrap/box height without squashing.
  bool autoFit = false;
  // Explicit BCP-47 locale override ("ja", "zh-Hans", "zh-Hant", "ko", "en") or "".
  std::string textLocale;
  // CPAL color-font palette index (0 = default).
  int fontPalette = 0;
  // OpenType font-feature-settings combined from metrics + user features.
  std::string fontFeatures;
  // Tab stops (`4L 10R:. 14D:-`), freeform box shape, and wrap-around obstacle.
  std::string tabStops;
  std::string boxShape;
  std::string avoidShape;
  float avoidPad = 0.3f;
  // Non-destructive auto-sizing text backdrop (座布団: block or per-line).
  bool hasTextBg = false;
  filament::math::float4 textBgColor{0.f, 0.f, 0.f, 0.85f};
  int textBgMode = 0;  // 0 = block, 1 = per-line
  float textBgPadX = 0.35f;
  float textBgPadY = 0.18f;
  float textBgRadius = 0.20f;
  // letters: thousandths of an em (css-inline-3). lines: CSS line-height.
  // italic: CSS oblique angle in degrees. wrapWidth: letter heights (0 = no
  // wrap).
  float letters = 0.f, lines = 1.2f, italic = 0.f, wrapWidth = 0.f;
  int wrap = 0;
  // Stroke options (-1 for cap/join = layer default; gap 0 equals dash).
  float dash = 0.f, gap = 0.f, dashFrom = 0.f;
  int cap = -1, join = -1;
  // heads: 1 end, 2 start, 3 both. headShape: 0 arrow, 1 circle, 2 box,
  // 3 chevron, 4 bar; 5+ see canvas_flat.h. headStart: -1 = same as headShape.
  int heads = 0;
  float headSize = 4.f;
  int headShape = 0, headStart = -1;
  float overHigh = 1.f;
  int copies = 1;
  // Two or more colors for a fill gradient (first stop at top, last at bottom).
  std::vector<filament::math::float4> ramp;
  // Position of each ramp color as a fraction of the way along the gradient,
  // like CSS color stop positions and SVG stop offsets. Empty means evenly
  // spaced.
  std::vector<float> rampAt;
  // How colors are mixed between stops: 0 sRGB, 1 OKLab, 2 around the hue, 3
  // not at all.
  int rampBlend = 0;
  // A flat shape filled with nothing, so only its edge is visible.
  bool hollow = false;
  // File of an image that fills a flat shape instead of its color.
  std::string media;
  // Where outlines overlap, leaves a hole every other time, like SVG's
  // fill-rule evenodd. Otherwise the fill rule is nonzero.
  bool evenOdd = false;
  // Max path-operator values over the animation. The image is enlarged to hold
  // the bent outline so it is never cut by the box. 0 = plain size.
  float round = 0.f, bloat = 0.f, zigzag = 0.f;
  float ridges = 5.f, smooth = 0.f, offset = 0.f;
  // Ordered path-operator steps at their extreme values for sizing the canvas.
  std::vector<PathOpStep> pathSteps;
  // radial selects a radial gradient from the center outward instead of linear.
  // rampAngle is clockwise degrees; rampScale scales reach; spread: pad/reflect/repeat.
  bool radial = false;
  float rampAngle = 0.f, rampScale = 1.f;
  int spread = 0;
  // Returns a copy for a layer `high` units tall.
  Canvas2DFx over(float high) const {
    Canvas2DFx f = *this;
    f.overHigh = high;
    return f;
  }
};

// Per-layer 2D/extruded runtime state: `vector` holds Skia Graphite 2D
// continuous rasterization (or viewport-bounded ThorVG for Lottie); `cut` holds
// 3D extruded / triangulated meshes (libtess2).
struct Canvas2D {
  // --- Shared layout, bounds, material & GPU texture ---
  Mesh* sheet = nullptr;
  filament::MaterialInstance* look = nullptr;
  filament::Texture* texture = nullptr;
  WGPUTexture target = nullptr;
  float sheetHigh = 1.f;
  // Width divided by height; path-operator magnitudes normalize across this.
  float wideBy = 1.f;
  // Backing texture dimensions in pixels (or logical dimensions for vectors).
  float canvasHigh = 0.f, canvasWide = 0.f;
  // Unbent logical half-size so non-center anchors stay fixed during bends/trims.
  filament::math::float2 ownHalf{0.f};
  // Depth box half-extents (when `fx.thick` is enabled) and open-box flag.
  filament::math::float3 boxed{0.f};
  bool open = false;
  // flat_lit: surface lighting updated every frame (evaluate.h).
  bool inLight = false;
  // Layer color tint overlaid on its material.
  filament::math::float4 wash{0.f};
  // Drawing options the layer was constructed with.
  Canvas2DFx fx;

  // --- Edge distance field for bevel (canvas_edge.h) ---
  filament::Texture* edge[3] = {};
  WGPUTexture edgeWgpu[3] = {};
  uint32_t edgeW = 0, edgeH = 0;
  // Stroke end positions for Step bevel stairs (deep.glsl).
  filament::math::float4 bands{0.f};
  // Distance field reach in points.
  int edgeReach = 0;
  // Set when the canvas was redrawn since edge distances were last computed.
  std::atomic<bool> stale{true};

  // --- Skia Graphite 2D vector (`vector`, canvas_vector.h) & CPU path outline ---
  std::shared_ptr<VectorScene> vector;
  // CPU outline path owned by shapes/text and mutated by path operators.
  tvg::Shape* shape = nullptr;
  // Pixel scale for stroke widths (logical height for shapes, tall for text).
  float strokeScale = 0.f;
  // Last stroke widths applied by `stroke_at` (fractions of layer height).
  float livePrimaryStroke = -1.f;
  std::vector<float> liveRimStrokes;
  // Last trim parameters: (end cut, start cut, offset along path).
  filament::math::float3 trimmed{0.f};
  // Unbent source path before path operators (see `bend_at`).
  std::vector<tvg::PathCommand> plain;
  std::vector<tvg::Point> plainAt;
  // Path coordinate height and shorter side, in path points.
  float plainHigh = 0.f, plainSide = 0.f;
  // Curve subdivision step limit for deformation, in path points.
  float fine = 0.f;
  // Monotonic revision bumped whenever `outline` or `shape` path changes.
  uint64_t outlineRev = 0;
  // Last applied `bend_at` parameters: round, bloat, zigzag, ridges, smooth,
  // offset, rough, rough_detail, resample, voxel, path_smooth, rough_seed.
  std::array<float, 12> bent{};
  // Ordered path-operator stack as last applied (supports reorder & repeats).
  std::vector<PathOpStep> bentSteps;
  // True when the last applied operator produced pure voxel squares.
  bool bentVoxel = false;
  // Single-entry cache for prepared morph contour pairs.
  struct MorphCache {
    uint64_t hashA = 0, hashB = 0;
    PreparedMorph prepared;
    bool valid = false;
  } morphCache;
  // Related path input: boolean op (`how`: skia_path_operations.cpp, -1 none),
  // morph (`much`: 0..1; `how > 1`: blend steps), or path trace.
  struct Other {
    int how = -1;
    float much = 0.f;
    std::vector<tvg::PathCommand> by;
    std::vector<tvg::Point> at;
    bool operator==(const Other& o) const {
      return how == o.how && much == o.much && by == o.by &&
             at.size() == o.at.size() &&
             std::equal(at.begin(), at.end(), o.at.begin(),
                        [](tvg::Point a, tvg::Point b) {
                          return a.x == b.x && a.y == b.y;
                        });
    }
  } joined, morphed, traced;

  // --- Text layout & live retype (canvas_type.cpp) ---
  // Per-letter/line position as fraction of width (or height if `lettersDown`).
  std::vector<filament::math::float2> letters;
  bool lettersDown = false;
  // Line baseline spacing as a fraction of image height.
  float linePitch = 0.f;
  // Per-letter/line bounding box (x, width) as fractions of image width.
  std::vector<filament::math::float2> boxes;
  // Text height as a multiple of one line.
  float tallBy = 1.f;
  // em: letter size as fraction of height. line: ascent..descent (CSS 2.1 §10.6.1).
  float em = 0.f;
  filament::math::float2 line{0.f, 1.f};
  // Replaces text words in place (driver thread, via `words_at`).
  std::function<void(const std::string&)> retype;
  std::string words;
  std::string textFont;
  // Codepoints verified present in `textFont` so `words_at` skips FFI checks.
  std::array<uint64_t, 2> textKnownAscii{0, 0};
  std::vector<uint32_t> textKnownWide;
  int textKnownGen = -1;
  // Text box width and vertical baseline position in path points.
  float textWide = 0.f, textAt = 0.f;

  // --- 3D extruded & cut mesh (`cut`, canvas_cut.cpp / canvas_flat.cpp) ---
  bool cut = false;
  // CPU outline path for tessellation (not rasterized).
  tvg::Shape* outline = nullptr;
  float cutW = 0.f, edgeWide = 0.f;
  // Side Z subdivisions for extruded cut meshes (1 when static, higher for 3D deform).
  int zSlices = 1;
  bool hollow = false;
  // Fill vertex/index counts in `sheet`; stroke triangles follow after.
  uint32_t fillPoints = 0, fillEnd = 0;
  filament::MaterialInstance* edgeLook = nullptr;
  // Cached flush-stroke partitioning state for `shape_cut`.
  bool cutFlushStroke = false;
  bool cutFlushSplitOk = false;
  float cutFlushEdgeWide = -1.f;
  int cutFlushCap = -1, cutFlushJoin = -1;
  uint64_t cutFlushOutlineRev = 0;
  // LRU cache of triangulated cut frames (total capped by `cuts_most`).
  struct Cut {
    std::vector<tvg::PathCommand> by;
    std::vector<tvg::Point> at;
    std::vector<filament::math::float3> pos, nrm;
    std::vector<filament::math::float2> uv;
    std::vector<uint32_t> idx, ends;
    uint32_t fillPoints = 0, fillEnd = 0;
    size_t bytes = 0;
  };
  struct Cuts {
    std::unordered_map<uint64_t, Cut> all;
    std::deque<uint64_t> order;
    size_t bytes = 0;
    ~Cuts();
  } cuts;

  // --- Script sketch (`sketch`, canvas_sketch.h; main thread unless noted) ---
  std::function<std::vector<double>(int, int)> sketch;
  std::shared_ptr<Script> sketchRun;
  // True when the sketch reads live scene state (layer()/stage/audio/midi).
  bool sketchLive = false;
  uint64_t sketchLiveStamp = 0;
  double sketchNow = 0.0;
  std::shared_ptr<std::map<int, double>> sketchLines;
  int sketchAt = -1;
  // Coordinate scale from sketch pixels into `target` texture pixels.
  float sketchScale = 1.f;
  std::string sketchFontFile;
  // Sketch bitmaps by id (__bitmaps in p5_stand.h): written on main, read on driver.
  std::map<int, std::shared_ptr<std::vector<uint8_t>>> sketchPics;
  std::mutex sketchPicsLock;

  // --- Raster, animation, Lottie & MIDI (`redraw` / `film`; driver thread) ---
  // ThorVG WgCanvas used for Lottie and legacy raster fallback.
  tvg::WgCanvas* canvas = nullptr;
  tvg::Animation* film = nullptr;
  tvg::LottieAnimation* lottie = nullptr;
  // Per-frame redraw hook (e.g. CSS-animated SVG).
  std::function<void(int)> redraw;
  float seconds = 0.f, frames = 0.f;
  float starts = 0.f;
  // Named Lottie marker playback range in file frames.
  float fromFrame = 0.f, toFrame = 0.f;
  int shownAt = -1;
  int targetAt = -1;
  std::string slots;
  uint32_t slotsId = 0;
  std::vector<std::string> markers;
  // 3D layer ids from a Lottie file (`canvas_deep`).
  std::vector<uint32_t> deep;
  // Single-layer Lottie extraction state (`layer_canvas`).
  tvg::Animation* source = nullptr;
  uint32_t layerId = 0;
  tvg::Scene* holder = nullptr;
  tvg::Matrix fit{1, 0, 0, 0, 1, 0, 0, 0, 1};
  // Last MIDI roll note highlights and transforms (`midi_roll.cpp`).
  std::vector<float> lit;
  std::vector<tvg::Matrix> moves;

  // --- Cross-thread boundary (driver thread writes, render/main thread reads) ---
  mutable std::mutex bentMutex;
  filament::math::float4 bentBox{0.f, 0.f, 1.f, 1.f};
  bool bentSeen = false;
  bool read_bent(filament::math::float4& out) const {
    std::lock_guard<std::mutex> hold(bentMutex);
    if (!bentSeen) return false;
    out = bentBox;
    return true;
  }
  // Set when live `words_at` outgrew the sheet and the text layer must rebuild.
  std::atomic<bool> outgrown{false};
};

// Trims the path (wraps past either end). No-op if unchanged.
void trim_at(Stage& s, Canvas2D* d, float cut, float begin = 0.f,
             float offset = 0.f);

// Replaces a shape's plain SVG path data in place (without rebuilding the
// canvas, mesh, or material) and reapplies active bend/cut operators.
bool canvas_update_plain_svg(Stage& s, Canvas2D* d, const char* svgData);

// Bends the shape of `d` with the given parameters via apply_path_steps,
// optionally applying trace/morph/boolean path relations, and syncs the
// updated path to its VectorScene. Null relation pointers keep existing state.
void bend_at(Stage& s, Canvas2D* d, float round, float bloat, float zigzag,
             float ridges, float smooth, float offset,
             const std::vector<PathOpStep>& steps = {},
             const Canvas2D::Other* join = nullptr,
             const Canvas2D::Other* morph = nullptr,
             const Canvas2D::Other* trace = nullptr);

// Updates primary and extra rim stroke widths in place on the driver thread
// (fractions of layer height) without rebuilding the texture unless the strokes
// overflow the padded sheet. No-op if unchanged.
void stroke_at(Stage& s, Canvas2D* d, float primaryW,
               const std::vector<float>& rimW);

// Applies Lottie slot overrides (lottie_slots_json) via ThorVG's slot API.
// No-op if unchanged.
void slots_at(Stage& s, Canvas2D* d, const std::string& slots);
// Updates MIDI roll note highlight (`lit`) and per-note transforms (`moves`).
// No-op if unchanged.
void lit_at(Stage& s, Canvas2D* d, const std::vector<float>& lit,
            const std::vector<tvg::Matrix>& moves,
            filament::math::float3 colour);
// Sets the displayed words of a text (doc_text_shown). No-op if unchanged.
// Returns false if the layer has no retype function or the text outgrew the
// image.
bool words_at(Stage& s, Canvas2D* d, const std::string& words);
// Finds a fallback font covering already-computed deduplicated missing chars.
std::string type_fallback_for_lacks(const std::string& fontFile,
                                    const std::string& lacks,
                                    bool allowTtc = true);
// Disk cache: ~/Library/Caches/Motolii/frames. Each frame is one zstd file,
// named by a hash of its inputs. cache_dir creates the folder on first use and
// trims it to 20 GB.
const std::filesystem::path& cache_dir();
// Number of frames on their way to disk: waiting to be written or still being
// read back.
extern std::atomic<int> cache_unwritten;
// Queues `pixels` to be written to `file` by a thread of its own. The data is
// compressed, written to a file ending in .part, and then renamed.
void cache_write(std::filesystem::path file, std::vector<uint8_t> pixels);
// Reads and decompresses `file` into `pixels`, which is resized to `size`
// bytes. Returns true only if the whole file was read and decompressed to
// exactly `size` bytes.
bool cache_read(const std::filesystem::path& file, std::vector<uint8_t>& pixels,
                size_t size);

// Reads the CPU path outline of `d` (either a triangulated `cut` mesh or a
// continuous `vector` shape/text) and optionally its path-space width.
inline bool canvas_outline_path(const Canvas2D* d,
                                const tvg::PathCommand** cmds,
                                uint32_t* cmdsCnt, const tvg::Point** pts,
                                uint32_t* ptsCnt, float* cutW = nullptr) {
  if (!d || d->plainHigh <= 0.f || d->sheetHigh <= 0.f) return false;
  const tvg::Shape* src = (d->cut && d->outline)    ? d->outline
                          : (d->vector && d->shape) ? d->shape
                                                    : nullptr;
  if (!src) return false;
  *cmds = nullptr;
  *pts = nullptr;
  *cmdsCnt = 0;
  *ptsCnt = 0;
  if (src->path(cmds, cmdsCnt, pts, ptsCnt) != tvg::Result::Success)
    return false;
  if (cutW) *cutW = d->cut ? d->cutW : d->canvasWide;
  return true;
}

// Advances the layer's animation or 2D sketch to `seconds`.
void canvas_at(Stage& s, Canvas2D* d, float seconds);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_CACHE_H_
