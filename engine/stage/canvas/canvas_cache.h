#ifndef MOTOLII_STAGE_CANVAS_CANVAS_CACHE_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_CACHE_H_

// Per-layer canvas state, shared disk-cache I/O, and path outline helpers.

#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <thorvg.h>
#include <thorvg_lottie.h>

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

#include "gpu/wgpu_fwd.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_stage.h"

namespace motolii {

class Script;
struct VectorScene;

// Lengths are fractions of the layer height unless noted.
struct Canvas2DFx {
  bool split = false;
  bool splitWords = false;
  bool splitLines = false;
  bool splitContours = false;
  // Single instanced draw; copies cannot have per-copy color or opacity.
  bool together = false;
  bool thick = false;
  bool lit = false;
  std::string wear;
  bool bevel = false;
  struct Rim {
    filament::math::float4 color;  // rgb + width fraction of layer height
    std::vector<filament::math::float4> ramp;
    std::vector<float> rampAt;
    int cap = -1, join = -1,
        align = 0;  // -1 inside, 0 center, 1 outside
    // gap == 0 defaults to dash.
    float dash = 0.f, gap = 0.f, dashFrom = 0.f;
  };
  std::vector<Rim> rims;
  bool hasEdge = true;
  int edgeAlign = 0;
  std::vector<filament::math::float4> edgeRamp;
  std::vector<float> edgeRampAt;
  // Animated text bypasses static cut meshes.
  bool wordsMove = false;
  bool column = false;
  std::string kinsoku;
  bool hanging = false;
  bool hyphens = false;
  bool autoFit = false;
  std::string textLocale;
  int fontPalette = 0;
  std::string fontFeatures;
  std::string tabStops;
  std::string boxShape;
  std::string avoidShape;
  float avoidPad = 0.3f;
  bool hasTextBg = false;
  filament::math::float4 textBgColor{0.f, 0.f, 0.f, 0.85f};
  int textBgMode = 0;  // 0 = block, 1 = per-line
  float textBgPadX = 0.35f;
  float textBgPadY = 0.18f;
  float textBgRadius = 0.20f;
  // letters: 1/1000 em; italic: deg; wrapWidth: letter heights (0 = no wrap).
  float letters = 0.f, lines = 1.2f, italic = 0.f, wrapWidth = 0.f;
  int wrap = 0;
  float dash = 0.f, gap = 0.f, dashFrom = 0.f;
  int cap = -1, join = -1;
  // heads: 1 end, 2 start, 3 both; headStart -1 matches headShape.
  int heads = 0;
  float headSize = 4.f;
  int headShape = 0, headStart = -1;
  float overHigh = 1.f;
  int copies = 1;
  std::vector<filament::math::float4> ramp;
  std::vector<float> rampAt;
  // 0 sRGB, 1 OKLab, 2 hue, 3 stepped.
  int rampBlend = 0;
  bool hollow = false;
  std::string media;
  bool evenOdd = false;
  // Max path-op values across animation, used to size canvas without clipping.
  float round = 0.f, bloat = 0.f, zigzag = 0.f;
  float ridges = 5.f, smooth = 0.f, offset = 0.f;
  std::vector<PathOpStep> pathSteps;
  bool radial = false;
  float rampAngle = 0.f, rampScale = 1.f;
  int spread = 0;  // 0 pad, 1 reflect, 2 repeat
  Canvas2DFx over(float high) const {
    Canvas2DFx f = *this;
    f.overHigh = high;
    return f;
  }
};

struct Canvas2D {
  Mesh* sheet = nullptr;
  filament::MaterialInstance* look = nullptr;
  filament::Texture* texture = nullptr;
  WGPUTexture target = nullptr;
  float sheetHigh = 1.f;
  float wideBy = 1.f;
  float canvasHigh = 0.f, canvasWide = 0.f;
  // Unbent logical half-size so non-center anchors stay fixed during bends/trims.
  filament::math::float2 ownHalf{0.f};
  filament::math::float3 boxed{0.f};
  bool open = false;
  bool inLight = false;
  filament::math::float4 wash{0.f};
  Canvas2DFx fx;

  filament::Texture* edge[3] = {};
  WGPUTexture edgeWgpu[3] = {};
  uint32_t edgeW = 0, edgeH = 0;
  filament::math::float4 bands{0.f};
  int edgeReach = 0;
  std::atomic<bool> stale{true};

  std::shared_ptr<VectorScene> vector;
  bool vectorCulled = false;
  tvg::Shape* shape = nullptr;
  float strokeScale = 0.f;
  float livePrimaryStroke = -1.f;
  std::vector<float> liveRimStrokes;
  filament::math::float3 trimmed{0.f};
  std::vector<tvg::PathCommand> plain;
  std::vector<tvg::Point> plainAt;
  float plainHigh = 0.f, plainSide = 0.f;
  float fine = 0.f;
  uint64_t outlineRev = 0;
  // round, bloat, zigzag, ridges, smooth, offset, rough, rough_detail, resample, voxel, path_smooth, rough_seed.
  std::array<float, 12> bent{};
  std::vector<PathOpStep> bentSteps;
  bool bentVoxel = false;
  struct MorphCache {
    uint64_t hashA = 0, hashB = 0;
    PreparedMorph prepared;
    bool valid = false;
  } morphCache;
  // how: boolean op (-1 none) or morph blend steps (> 1).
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

  std::vector<filament::math::float2> letters;
  bool lettersDown = false;
  float linePitch = 0.f;
  std::vector<filament::math::float2> boxes;
  std::vector<filament::math::float2> contourOffsets;
  std::vector<filament::math::float2> contourYBounds;
  float layoutWideBy = 0.f;
  std::vector<std::array<float, 4>> glyphBoxes;
  float tallBy = 1.f;
  // em: fraction of height; line: ascent..descent.
  float em = 0.f;
  filament::math::float2 line{0.f, 1.f};
  std::function<void(const std::string&)> retype;
  std::string words;
  std::string textFont;
  // Cached codepoints present in textFont so words_at skips FFI checks.
  std::array<uint64_t, 2> textKnownAscii{0, 0};
  std::vector<uint32_t> textKnownWide;
  int textKnownGen = -1;
  float textWide = 0.f, textAt = 0.f;

  bool cut = false;
  tvg::Shape* outline = nullptr;
  float cutW = 0.f, edgeWide = 0.f;
  int zSlices = 1;
  bool hollow = false;
  uint32_t fillPoints = 0, fillEnd = 0;
  filament::MaterialInstance* edgeLook = nullptr;
  bool cutFlushStroke = false;
  bool cutFlushSplitOk = false;
  float cutFlushEdgeWide = -1.f;
  int cutFlushCap = -1, cutFlushJoin = -1;
  uint64_t cutFlushOutlineRev = 0;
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

  std::function<std::vector<double>(int, int)> sketch;
  std::shared_ptr<Script> sketchRun;
  bool sketchLive = false;
  uint64_t sketchLiveStamp = 0;
  double sketchNow = 0.0;
  std::shared_ptr<std::map<int, double>> sketchLines;
  int sketchAt = -1;
  float sketchScale = 1.f;
  std::string sketchFontFile;
  // Written on main thread, read on driver thread.
  std::map<int, std::shared_ptr<std::vector<uint8_t>>> sketchPics;
  std::mutex sketchPicsLock;

  tvg::WgCanvas* canvas = nullptr;
  tvg::Animation* film = nullptr;
  tvg::LottieAnimation* lottie = nullptr;
  std::function<void(int)> redraw;
  float seconds = 0.f, frames = 0.f;
  float starts = 0.f;
  float fromFrame = 0.f, toFrame = 0.f;
  int shownAt = -1;
  int targetAt = -1;
  std::string slots;
  uint32_t slotsId = 0;
  std::vector<std::string> markers;
  std::vector<uint32_t> deep;
  tvg::Animation* source = nullptr;
  uint32_t layerId = 0;
  tvg::Scene* holder = nullptr;
  tvg::Matrix fit{1, 0, 0, 0, 1, 0, 0, 0, 1};
  std::vector<float> lit;
  std::vector<tvg::Matrix> moves;

  // Driver thread writes, render/main thread reads.
  mutable std::mutex bentMutex;
  filament::math::float4 bentBox{0.f, 0.f, 1.f, 1.f};
  bool bentSeen = false;
  bool read_bent(filament::math::float4& out) const {
    std::lock_guard<std::mutex> hold(bentMutex);
    if (!bentSeen) return false;
    out = bentBox;
    return true;
  }
  std::atomic<bool> outgrown{false};
};

void trim_at(Stage& s, Canvas2D* d, float cut, float begin = 0.f,
             float offset = 0.f);
bool canvas_update_plain_svg(Stage& s, Canvas2D* d, const char* svgData);
// Null relation pointers keep existing state.
void bend_at(Stage& s, Canvas2D* d, float round, float bloat, float zigzag,
             float ridges, float smooth, float offset,
             const std::vector<PathOpStep>& steps = {},
             const Canvas2D::Other* join = nullptr,
             const Canvas2D::Other* morph = nullptr,
             const Canvas2D::Other* trace = nullptr);
void stroke_at(Stage& s, Canvas2D* d, float primaryW,
               const std::vector<float>& rimW);
void slots_at(Stage& s, Canvas2D* d, const std::string& slots);
void lit_at(Stage& s, Canvas2D* d, const std::vector<float>& lit,
            const std::vector<tvg::Matrix>& moves,
            filament::math::float3 colour);
bool words_at(Stage& s, Canvas2D* d, const std::string& words);
std::string type_fallback_for_lacks(const std::string& fontFile,
                                    const std::string& lacks);
// ~/Library/Caches/Motolii/frames (zstd, auto-trimmed to 20 GB).
const std::filesystem::path& cache_dir();
extern std::atomic<int> cache_unwritten;
// Compresses and writes atomically via .part + rename on a background thread.
void cache_write(std::filesystem::path file, std::vector<uint8_t> pixels);
bool cache_read(const std::filesystem::path& file, std::vector<uint8_t>& pixels,
                size_t size);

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

void canvas_at(Stage& s, Canvas2D* d, float seconds);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_CACHE_H_
