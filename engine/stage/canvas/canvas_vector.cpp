#include "stage/canvas/canvas_vector.h"

#include <filament/Color.h>
#include <filament/Engine.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/TextureSampler.h>
#include <filament/TransformManager.h>
#include <include/core/SkCanvas.h>
#include <include/core/SkColor.h>
#include <include/core/SkImage.h>
#include <include/core/SkM44.h>
#include <include/core/SkMatrix.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPath.h>
#include <include/core/SkPathBuilder.h>
#include <include/core/SkPathEffect.h>
#include <include/core/SkPathUtils.h>
#include <include/core/SkPixmap.h>
#include <include/core/SkRRect.h>
#include <include/core/SkSamplingOptions.h>
#include <include/core/SkStream.h>
#include <include/core/SkStrokeRec.h>
#include <include/effects/SkDashPathEffect.h>
#include <include/effects/SkGradient.h>
#include <include/effects/SkTrimPathEffect.h>
#include <SkSVGDOM.h>
#include <SkSVGRenderContext.h>
#include <SkShaper_factory.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <limits>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "community/absent_motion/absent_motion.h"
#include "community/css/svg.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/image_pixels.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::Camera;
using filament::Scene;
using filament::Texture;
using filament::TextureSampler;
using filament::Viewport;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

struct VectorScene {
  enum class Kind { Path, Svg, Lottie, MidiRoll } kind = Kind::Path;

  // Logical vector coordinate space [0, logicalW] x [0, logicalH] mapped to
  // [-halfX, +halfX] x [-halfY, +halfY] on `d->sheet`.
  float logicalW = 1.f, logicalH = 1.f;
  float sheetHigh = 1.f;
  float quadMinX = 0.f, quadMinY = 0.f, quadMaxX = 1.f, quadMaxY = 1.f;
  float3 ground{-1.f};

  // True: screen-space continuous rasterization (tight viewport crop + SkM44).
  // False: dynamic projected-resolution local texture (for split/copies/bevel).
  bool screenSpace = true;

  // Path-kind state (Shapes & Text).
  SkPath path;
  // Populated only when `fx.heads != 0` so open-contour arrowheads evaluate
  // exact trimmed endpoints via `sk_ends`.
  std::vector<tvg::PathCommand> pathCmds;
  std::vector<tvg::Point> pathPts;
  float3 fillRgb{1.f};
  float4 edgeRgba{0.f};  // rgb + initial width in logical units
  bool hollow = false;
  bool openLine = false;
  bool isNull = false;
  bool evenOdd = false;
  float openDefaultThick = 0.f;
  bool hasCustomGradBox = false;
  float gradOx = 0.f, gradOy = 0.f, gradW = 1.f, gradH = 1.f;
  Canvas2DFx fx;
  float strokeScale = 1.f;
  float livePrimaryW = 0.f;
  std::vector<float> liveRimW;
  float3 trim{0.f};
  int defaultJoin = 0;  // 0=Miter (shapes), 1=Round (text)
  sk_sp<SkImage> mediaImage;
  std::vector<std::array<float, 8>> textColors;
  float textDx = 0.f, textDy = 0.f;

  // SVG-kind state (official SkSVGDOM).
  sk_sp<SkSVGDOM> svgDom;
  std::shared_ptr<MotoliiSvg> cssSvg;
  int svgFrame = 0;
  int lastParsedSvgFrame = -1;

  // Lottie-kind state (official ThorVG WgCanvas + LottieAnimation).
  tvg::Picture* lottiePaint = nullptr;
  tvg::Shape* lottieGround = nullptr;
  tvg::Scene* lottieRoot = nullptr;
  float lottieSrcW = 1.f, lottieSrcH = 1.f;

  // MidiRoll-kind state (pure Skia Graphite viewport-culled RRect notes).
  std::vector<VectorMidiNote> midiNotes;
  std::vector<float> midiLit;
  std::vector<tvg::Matrix> midiMoves;
  float3 midiBaseColour{0xed / 255.f, 0x9e / 255.f, 0x85 / 255.f};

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

namespace {

constexpr uint32_t kQuantStep = 64u;
constexpr uint32_t kMaxLocalDim = 4096u;

uint32_t quant_up(uint32_t v, uint32_t cap) {
  const uint32_t q = ((v + kQuantStep - 1u) / kQuantStep) * kQuantStep;
  return std::clamp(q, 16u, std::max(16u, cap));
}

SkPath build_sk_path(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt, bool evenOdd) {
  SkPathBuilder pb(evenOdd ? SkPathFillType::kEvenOdd
                           : SkPathFillType::kWinding);
  uint32_t pi = 0;
  for (uint32_t ci = 0; ci < cmdsCnt; ++ci) {
    switch (cmds[ci]) {
      case tvg::PathCommand::MoveTo:
        if (pi < ptsCnt) {
          pb.moveTo(pts[pi].x, pts[pi].y);
          ++pi;
        }
        break;
      case tvg::PathCommand::LineTo:
        if (pi < ptsCnt) {
          pb.lineTo(pts[pi].x, pts[pi].y);
          ++pi;
        }
        break;
      case tvg::PathCommand::CubicTo:
        if (pi + 2 < ptsCnt) {
          pb.cubicTo(pts[pi].x, pts[pi].y, pts[pi + 1].x, pts[pi + 1].y,
                     pts[pi + 2].x, pts[pi + 2].y);
          pi += 3;
        }
        break;
      case tvg::PathCommand::Close:
        pb.close();
        break;
    }
  }
  return pb.detach();
}

// OKLab / HSV / Constant ramp expansion matching canvas_ramp.cpp exactly.
float3 vec_oklab(float3 c) {
  const float3 lin = filament::Color::toLinear<filament::ACCURATE>(c);
  const float l = std::cbrt(0.4122214708f * lin.r + 0.5363325363f * lin.g +
                            0.0514459929f * lin.b),
              m = std::cbrt(0.2119034982f * lin.r + 0.6806995451f * lin.g +
                            0.1073969566f * lin.b),
              s = std::cbrt(0.0883024619f * lin.r + 0.2817188376f * lin.g +
                            0.6299787005f * lin.b);
  return {0.2104542553f * l + 0.7936177850f * m - 0.0040720468f * s,
          1.9779984951f * l - 2.4285922050f * m + 0.4505937099f * s,
          0.0259040371f * l + 0.7827717662f * m - 0.8086757660f * s};
}

float3 vec_srgb(float3 o) {
  const float l = o.x + 0.3963377774f * o.y + 0.2158037573f * o.z,
              m = o.x - 0.1055613458f * o.y - 0.0638541728f * o.z,
              s = o.x - 0.0894841775f * o.y - 1.2914855480f * o.z;
  const float L = l * l * l, M = m * m * m, S = s * s * s;
  const float3 lin{
      std::clamp(4.0767416621f * L - 3.3077115913f * M + 0.2309699292f * S, 0.f,
                 1.f),
      std::clamp(-1.2684380046f * L + 2.6097574011f * M - 0.3413193965f * S,
                 0.f, 1.f),
      std::clamp(-0.0041960863f * L - 0.7034186147f * M + 1.7076147010f * S,
                 0.f, 1.f)};
  return filament::Color::toSRGB<filament::ACCURATE>(lin);
}

float3 vec_hsv(float3 c) {
  const float mx = std::max({c.x, c.y, c.z}), mn = std::min({c.x, c.y, c.z}),
              d = mx - mn;
  float h = 0.f;
  if (d > 0.f)
    h = mx == c.x   ? std::fmod((c.y - c.z) / d, 6.f)
        : mx == c.y ? (c.z - c.x) / d + 2.f
                    : (c.x - c.y) / d + 4.f;
  return {std::fmod(h * 60.f + 360.f, 360.f), mx > 0.f ? d / mx : 0.f, mx};
}

float3 vec_rgb(float3 h) {
  const float c = h.z * h.y,
              x = c * (1.f - std::fabs(std::fmod(h.x / 60.f, 2.f) - 1.f)),
              m = h.z - c;
  const int k = (int)(h.x / 60.f) % 6;
  const float3 p = k == 0   ? float3{c, x, 0}
                   : k == 1 ? float3{x, c, 0}
                   : k == 2 ? float3{0, c, x}
                   : k == 3 ? float3{0, x, c}
                   : k == 4 ? float3{x, 0, c}
                            : float3{c, 0, x};
  return p + m;
}

void expand_ramp(std::vector<float4>& ramp, std::vector<float>& at, int blend) {
  if (blend <= 0 || ramp.size() < 2) return;
  std::vector<float> pos = at.size() == ramp.size() ? at : std::vector<float>();
  if (pos.empty()) {
    pos.reserve(ramp.size());
    for (size_t i = 0; i < ramp.size(); ++i)
      pos.push_back((float)i / (float)(ramp.size() - 1));
  }
  constexpr int between = 8;
  const size_t est = (ramp.size() - 1) * (size_t)(blend == 3 ? 2 : between) + 1;
  std::vector<float4> out;
  std::vector<float> outAt;
  out.reserve(est);
  outAt.reserve(est);
  for (size_t i = 0; i + 1 < ramp.size(); ++i) {
    const float4 a = ramp[i], b = ramp[i + 1];
    if (blend == 3) {
      out.push_back(a), outAt.push_back(pos[i]);
      out.push_back(a), outAt.push_back(std::max(pos[i], pos[i + 1] - 1e-4f));
      continue;
    }
    const float3 pCol = blend == 1 ? vec_oklab(a.xyz) : vec_hsv(a.xyz);
    const float3 qCol = blend == 1 ? vec_oklab(b.xyz) : vec_hsv(b.xyz);
    float dh = qCol.x - pCol.x;
    if (blend != 1) {
      if (dh > 180.f)
        dh -= 360.f;
      else if (dh < -180.f)
        dh += 360.f;
    }
    for (int k = 0; k < between; ++k) {
      const float t = (float)k / between;
      const float3 c =
          blend == 1
              ? vec_srgb(pCol * (1.f - t) + qCol * t)
              : vec_rgb({std::fmod(pCol.x + dh * t + 360.f, 360.f),
                         pCol.y + (qCol.y - pCol.y) * t,
                         pCol.z + (qCol.z - pCol.z) * t});
      out.push_back({c, a.w + (b.w - a.w) * t});
      outAt.push_back(pos[i] + (pos[i + 1] - pos[i]) * t);
    }
  }
  out.push_back(ramp.back()), outAt.push_back(pos.back());
  ramp = std::move(out), at = std::move(outAt);
}

sk_sp<SkShader> sk_ramp(const std::vector<float4>& given, float w, float h,
                        bool radial, float angle, float scale, int spread,
                        const std::vector<float>& givenAt, int blend, float ox,
                        float oy) {
  if (given.size() < 2) return nullptr;
  std::vector<float4> ramp = given;
  std::vector<float> at = givenAt;
  expand_ramp(ramp, at, blend);
  std::vector<SkColor4f> cols;
  std::vector<float> pos;
  cols.reserve(ramp.size());
  pos.reserve(ramp.size());
  for (size_t i = 0; i < ramp.size(); ++i) {
    cols.push_back({std::clamp(ramp[i].x, 0.f, 1.f),
                    std::clamp(ramp[i].y, 0.f, 1.f),
                    std::clamp(ramp[i].z, 0.f, 1.f),
                    std::clamp(ramp[i].w, 0.f, 1.f)});
    pos.push_back(at.size() == ramp.size() ? at[i]
                                           : (float)i / (float)(ramp.size() - 1));
  }
  const SkTileMode tile = spread == 1   ? SkTileMode::kMirror
                          : spread == 2 ? SkTileMode::kRepeat
                                        : SkTileMode::kClamp;
  const SkGradient grad(SkGradient::Colors(cols, pos, tile), {});
  const float cx = ox + 0.5f * w, cy = oy + 0.5f * h;
  const float k = std::max(scale, 0.01f);
  if (radial) {
    const float reach = std::max(1e-3f, 0.5f * std::hypot(w, h) * k);
    return SkShaders::RadialGradient({cx, cy}, reach, grad);
  }
  const float a = angle * TAU / 360.f;
  const float dx = std::sin(a), dy = std::cos(a);
  const float reach =
      std::max(1e-3f, (0.5f * std::fabs(w * dx) + 0.5f * std::fabs(h * dy)) * k);
  const SkPoint pts[2] = {{cx - dx * reach, cy - dy * reach},
                          {cx + dx * reach, cy + dy * reach}};
  return SkShaders::LinearGradient(pts, grad);
}

uint64_t ramp_shader_key(const std::vector<float4>& given, float w, float h,
                         bool radial, float angle, float scale, int spread,
                         const std::vector<float>& givenAt, int blend,
                         float ox, float oy) {
  uint64_t kh = fnv1a64(&w, sizeof(w));
  kh = fnv1a64(&h, sizeof(h), kh);
  kh = fnv1a64(&ox, sizeof(ox), kh);
  kh = fnv1a64(&oy, sizeof(oy), kh);
  kh = fnv1a64(&radial, sizeof(radial), kh);
  kh = fnv1a64(&angle, sizeof(angle), kh);
  kh = fnv1a64(&scale, sizeof(scale), kh);
  kh = fnv1a64(&spread, sizeof(spread), kh);
  kh = fnv1a64(&blend, sizeof(blend), kh);
  const size_t nr = given.size(), na = givenAt.size();
  kh = fnv1a64(&nr, sizeof(nr), kh);
  if (nr) kh = fnv1a64(given.data(), nr * sizeof(float4), kh);
  kh = fnv1a64(&na, sizeof(na), kh);
  if (na) kh = fnv1a64(givenAt.data(), na * sizeof(float), kh);
  return kh ? kh : 1ull;
}

sk_sp<SkShader> sk_ramp_cached(VectorScene::CachedShader& slot,
                               const std::vector<float4>& given, float w,
                               float h, bool radial, float angle, float scale,
                               int spread, const std::vector<float>& givenAt,
                               int blend, float ox, float oy) {
  if (given.size() < 2) return nullptr;
  const uint64_t kh = ramp_shader_key(given, w, h, radial, angle, scale, spread,
                                      givenAt, blend, ox, oy);
  if (slot.key == kh && slot.shader) return slot.shader;
  slot.shader =
      sk_ramp(given, w, h, radial, angle, scale, spread, givenAt, blend, ox, oy);
  slot.key = slot.shader ? kh : 0ull;
  return slot.shader;
}

SkPaint::Cap sk_cap(int cap, SkPaint::Cap fallback) {
  if (cap == (int)tvg::StrokeCap::Butt) return SkPaint::kButt_Cap;
  if (cap == (int)tvg::StrokeCap::Round) return SkPaint::kRound_Cap;
  if (cap == (int)tvg::StrokeCap::Square) return SkPaint::kSquare_Cap;
  return fallback;
}

SkPaint::Join sk_join(int join, SkPaint::Join fallback) {
  if (join == (int)tvg::StrokeJoin::Miter) return SkPaint::kMiter_Join;
  if (join == (int)tvg::StrokeJoin::Round) return SkPaint::kRound_Join;
  if (join == (int)tvg::StrokeJoin::Bevel) return SkPaint::kBevel_Join;
  return fallback;
}

sk_sp<SkPathEffect> sk_trim_effect(float3 trim, bool& emptyOut) {
  emptyOut = false;
  const float from = std::clamp(trim.y, 0.f, 1.f) + trim.z;
  const float to = 1.f - std::clamp(trim.x, 0.f, 1.f) + trim.z;
  if (to - from <= 1e-6f) {
    emptyOut = true;
    return nullptr;
  }
  if (to - from >= 1.f - 1e-6f) return nullptr;
  auto wrap = [](float v) {
    v = std::fmod(v, 1.f);
    return v < 0.f ? v + 1.f : v;
  };
  const float a = wrap(from), b = wrap(to);
  if (std::fabs(b - a) <= 1e-6f) return nullptr;
  if (a < b) return SkTrimPathEffect::Make(a, b, SkTrimPathEffect::Mode::kNormal);
  return SkTrimPathEffect::Make(b, a, SkTrimPathEffect::Mode::kInverted);
}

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

StrokeStack compute_stroke_stack(const VectorScene& v) {
  StrokeStack st;
  const float livePrimary = v.fx.hasEdge ? v.livePrimaryW : 0.f;
  const float primaryW =
      v.openLine ? (livePrimary > 0.f ? livePrimary : v.openDefaultThick)
                 : livePrimary;
  st.primaryW = primaryW;

  const SkPaint::Join defJoin =
      v.defaultJoin == 1 ? SkPaint::kRound_Join : SkPaint::kMiter_Join;
  const SkPaint::Cap defCap =
      v.openLine ? SkPaint::kRound_Cap : SkPaint::kButt_Cap;
  const int primaryAlign = v.openLine ? 0 : v.fx.edgeAlign;

  if (primaryW > 0.f) {
    st.primary = {
        0u,
        true,
        primaryW,
        primaryAlign,
        v.fx.cap,
        v.fx.join,
        v.openLine ? defCap : SkPaint::kButt_Cap,
        defJoin,
        v.fx.dash * v.strokeScale,
        v.fx.gap * v.strokeScale,
        v.fx.dashFrom * v.strokeScale,
    };
  }

  const float baseOut = primaryW <= 0.f     ? 0.f
                        : primaryAlign > 0  ? primaryW
                        : primaryAlign == 0 ? 0.5f * primaryW
                                            : 0.f;
  const float baseIn = primaryW <= 0.f     ? 0.f
                       : v.openLine        ? 0.f
                       : primaryAlign < 0  ? primaryW
                       : primaryAlign == 0 ? 0.5f * primaryW
                                           : 0.f;

  st.maxStrokeOut = baseOut;
  st.hasMiter = (baseOut > 0.f &&
                 (v.fx.join < 0 ? (v.defaultJoin == 0)
                                : v.fx.join == (int)tvg::StrokeJoin::Miter));

  float widerOut = baseOut;
  float widerIn = baseIn;
  for (size_t i = 0; i < v.fx.rims.size(); ++i) {
    const Canvas2DFx::Rim& rim = v.fx.rims[i];
    const float rw = i < v.liveRimW.size()
                         ? v.liveRimW[i]
                         : std::max(0.f, rim.color.w * v.strokeScale);
    if (rw <= 0.f) continue;

    float drawW = rw;
    const bool rimMiter =
        rim.join < 0 || rim.join == (int)tvg::StrokeJoin::Miter;
    if (rim.align > 0) {
      widerOut += rw;
      drawW = widerOut;
      st.maxStrokeOut = std::max(st.maxStrokeOut, widerOut);
      if (rimMiter) st.hasMiter = true;
    } else if (rim.align < 0) {
      widerIn += rw;
      drawW = widerIn;
    } else {
      st.maxStrokeOut = std::max(st.maxStrokeOut, 0.5f * rw);
      if (rimMiter) st.hasMiter = true;
    }

    const StrokeBand band{
        i,
        false,
        drawW,
        rim.align,
        rim.cap,
        rim.join,
        SkPaint::kButt_Cap,
        SkPaint::kMiter_Join,
        rim.dash * v.strokeScale,
        rim.gap * v.strokeScale,
        rim.dashFrom * v.strokeScale,
    };
    if (rim.align > 0)
      st.behind.push_back(band);
    else
      st.ahead.push_back(band);
  }

  st.maxReachOut = st.maxStrokeOut;
  if (v.fx.heads && primaryW > 0.f) {
    st.maxReachOut = std::max(
        st.maxReachOut, (0.65f * std::max(1.f, v.fx.headSize) + 0.5f) * primaryW);
  }
  return st;
}

void draw_stroke_aligned(SkCanvas& c, const SkPath& path,
                         const StrokeBand& band, float3 rgb,
                         const std::vector<float4>& ramp,
                         const std::vector<float>& rampAt,
                         const VectorScene& v,
                         const sk_sp<SkPathEffect>& trimFx, float gradOx,
                         float gradOy, float gradW, float gradH,
                         VectorScene::CachedShader& shaderSlot) {
  if (band.width <= 0.f) return;
  SkPaint p;
  p.setAntiAlias(true);
  p.setStyle(SkPaint::kStroke_Style);
  p.setStrokeWidth(band.align == 0 ? band.width : 2.f * band.width);
  p.setStrokeCap(sk_cap(band.cap, band.fallbackCap));
  p.setStrokeJoin(sk_join(band.join, band.fallbackJoin));
  p.setStrokeMiter(4.f);
  if (ramp.size() > 1) {
    p.setShader(sk_ramp_cached(shaderSlot, ramp, gradW, gradH, v.fx.radial,
                               v.fx.rampAngle, v.fx.rampScale, v.fx.spread,
                               rampAt, v.fx.rampBlend, gradOx, gradOy));
  } else {
    p.setColor4f({std::clamp(rgb.x, 0.f, 1.f), std::clamp(rgb.y, 0.f, 1.f),
                  std::clamp(rgb.z, 0.f, 1.f), 1.f});
  }
  sk_sp<SkPathEffect> fx = trimFx;
  if (band.dash > 0.f) {
    const float intervals[2] = {band.dash,
                                band.gap > 0.f ? band.gap : band.dash};
    sk_sp<SkPathEffect> dashFx =
        SkDashPathEffect::Make({intervals, 2}, band.dashFrom);
    if (dashFx)
      fx = fx ? SkPathEffect::MakeCompose(dashFx, fx) : std::move(dashFx);
  }
  if (fx) p.setPathEffect(fx);

  if (band.align == 0) {
    c.drawPath(path, p);
  } else {
    c.save();
    c.clipPath(path,
               band.align < 0 ? SkClipOp::kIntersect : SkClipOp::kDifference,
               true);
    c.drawPath(path, p);
    c.restore();
  }
}

template <typename Fn>
void for_each_arrowhead_path(const VectorScene& v, float primaryW, Fn&& fn) {
  if (!v.fx.heads || primaryW <= 0.f || v.pathCmds.empty() || v.pathPts.empty())
    return;
  const float from = std::clamp(v.trim.y, 0.f, 1.f) + v.trim.z;
  const float to = 1.f - std::clamp(v.trim.x, 0.f, 1.f) + v.trim.z;
  std::vector<float> ends;
  const int n = sk_ends(v.pathCmds.data(), (uint32_t)v.pathCmds.size(),
                        v.pathPts.data(), (uint32_t)v.pathPts.size(), from, to,
                        ends);
  if (n <= 0) return;

  static const char* const alight[] = {
      "t-line",         "square",          "square-filled",  "diamond",
      "diamond-filled", "arrow-hollow",    "arrow-filled",   "circle-hollow",
      "circle-filled",  "teardrop-hollow", "teardrop-filled"};

  const auto emit_one = [&](float ax, float ay, float dx, float dy,
                            int shape) -> bool {
    const float len = std::hypot(dx, dy);
    const float l = v.fx.headSize * primaryW;
    if (len < 1e-4f || l <= 0.f) return true;
    dx /= len;
    dy /= len;
    if (shape >= 5) {
      std::vector<tvg::PathCommand> hc;
      std::vector<tvg::Point> hpPts;
      if (sk_svg(absent_line_end(ax, ay, dx, dy, 0.5f * l, primaryW, v.fx.cap,
                                 v.fx.join, alight[std::min(shape - 5, 10)])
                     .c_str(),
                 hc, hpPts)) {
        const SkPath sp = build_sk_path(hc.data(), (uint32_t)hc.size(),
                                        hpPts.data(), (uint32_t)hpPts.size(),
                                        false);
        if (!sp.isEmpty()) return fn(sp);
      }
      return true;
    }
    const auto pt = [&](float along, float across) -> SkPoint {
      return {ax + along * l * dx - across * l * dy,
              ay + along * l * dy + across * l * dx};
    };
    const auto add_quad = [&](SkPathBuilder& pb, SkPoint a, SkPoint b,
                              SkPoint d0, SkPoint e0) {
      pb.moveTo(a).lineTo(b).lineTo(d0).lineTo(e0).close();
    };
    SkPathBuilder pb;
    switch (shape) {
      case 1:
        pb.addCircle(ax, ay, 0.4f * l);
        break;
      case 2:
        add_quad(pb, pt(0.35f, -0.35f), pt(0.35f, 0.35f), pt(-0.35f, 0.35f),
                 pt(-0.35f, -0.35f));
        break;
      case 3: {
        const float w = 0.5f * primaryW / l;
        add_quad(pb, pt(0.5f, w), pt(0.5f, -w), pt(-0.4f, -0.45f - w),
                 pt(-0.4f, -0.45f + w));
        add_quad(pb, pt(0.5f, -w), pt(0.5f, w), pt(-0.4f, 0.45f + w),
                 pt(-0.4f, 0.45f - w));
        break;
      }
      case 4: {
        const float w = 0.5f * primaryW / l;
        add_quad(pb, pt(w, -0.45f), pt(w, 0.45f), pt(-w, 0.45f),
                 pt(-w, -0.45f));
        break;
      }
      default:
        pb.moveTo(pt(0.5f, 0.f))
            .lineTo(pt(-0.5f, 0.4f))
            .lineTo(pt(-0.5f, -0.4f))
            .close();
        break;
    }
    const SkPath sp = pb.detach();
    return sp.isEmpty() ? true : fn(sp);
  };

  for (int k = 0; k < n; ++k) {
    const float* e = &ends[8 * (size_t)k];
    if ((v.fx.heads & 1) && !emit_one(e[0], e[1], e[2], e[3], v.fx.headShape))
      return;
    if ((v.fx.heads & 2) &&
        !emit_one(e[4], e[5], e[6], e[7],
                  v.fx.headStart >= 0 ? v.fx.headStart : v.fx.headShape))
      return;
  }
}

void draw_arrowheads(SkCanvas& c, const VectorScene& v, float primaryW,
                     float3 rgb, const std::vector<float4>& ramp,
                     const std::vector<float>& rampAt, float gradOx,
                     float gradOy, float gradW, float gradH,
                     VectorScene::CachedShader& shaderSlot) {
  if (!v.fx.heads || primaryW <= 0.f || v.pathCmds.empty() || v.pathPts.empty())
    return;
  SkPaint hp;
  hp.setAntiAlias(true);
  hp.setStyle(SkPaint::kFill_Style);
  if (ramp.size() > 1) {
    hp.setShader(sk_ramp_cached(shaderSlot, ramp, gradW, gradH, v.fx.radial,
                                v.fx.rampAngle, v.fx.rampScale, v.fx.spread,
                                rampAt, v.fx.rampBlend, gradOx, gradOy));
  } else {
    hp.setColor4f({std::clamp(rgb.x, 0.f, 1.f), std::clamp(rgb.y, 0.f, 1.f),
                   std::clamp(rgb.z, 0.f, 1.f), 1.f});
  }
  for_each_arrowhead_path(v, primaryW, [&](const SkPath& sp) {
    c.drawPath(sp, hp);
    return true;
  });
}

void draw_vector_path_scene(SkCanvas& c, const VectorScene& v) {
  if (v.ground.x >= 0.f) {
    SkPaint bg;
    bg.setColor4f({std::clamp(v.ground.x, 0.f, 1.f),
                   std::clamp(v.ground.y, 0.f, 1.f),
                   std::clamp(v.ground.z, 0.f, 1.f), 1.f});
    c.drawRect(SkRect::MakeWH(v.logicalW, v.logicalH), bg);
  }
  if (v.isNull || v.path.isEmpty()) return;

  bool trimEmpty = false;
  sk_sp<SkPathEffect> trimFx = sk_trim_effect(v.trim, trimEmpty);
  if (trimEmpty) return;

  const float gx = v.hasCustomGradBox ? v.gradOx : 0.f;
  const float gy = v.hasCustomGradBox ? v.gradOy : 0.f;
  const float gw = v.hasCustomGradBox ? v.gradW : v.logicalW;
  const float gh = v.hasCustomGradBox ? v.gradH : v.logicalH;
  const StrokeStack strokes = compute_stroke_stack(v);

  if (v.rimShaderCache.size() < v.fx.rims.size())
    v.rimShaderCache.resize(v.fx.rims.size());
  auto draw_rim = [&](const StrokeBand& band) {
    const Canvas2DFx::Rim& rim = v.fx.rims[band.rimIndex];
    draw_stroke_aligned(c, v.path, band, rim.color.xyz, rim.ramp, rim.rampAt, v,
                        trimFx, 0.f, 0.f, v.logicalW, v.logicalH,
                        v.rimShaderCache[band.rimIndex]);
  };

  // 1. Widest outside rim first so narrower rims stack cleanly on top.
  for (auto it = strokes.behind.rbegin(); it != strokes.behind.rend(); ++it)
    draw_rim(*it);

  // 2. Fill (openLine has no fill; media fill / text color ranges / ramp / solid).
  if (!v.openLine && !v.hollow) {
    if (v.mediaImage) {
      const float iw = (float)v.mediaImage->width();
      const float ih = (float)v.mediaImage->height();
      if (iw > 0.f && ih > 0.f) {
        const float k = std::max(v.logicalW / iw, v.logicalH / ih);
        const SkRect dst = SkRect::MakeXYWH(0.5f * (v.logicalW - iw * k),
                                            0.5f * (v.logicalH - ih * k),
                                            iw * k, ih * k);
        SkPaint mp;
        mp.setAntiAlias(true);
        c.save();
        c.clipPath(v.path, SkClipOp::kIntersect, true);
        c.drawImageRect(v.mediaImage, dst,
                        SkSamplingOptions(SkFilterMode::kLinear,
                                          SkMipmapMode::kLinear),
                        &mp);
        c.restore();
      }
    } else if (!v.textColors.empty()) {
      c.save();
      c.clipPath(v.path, SkClipOp::kIntersect, true);
      SkPaint gp;
      gp.setAntiAlias(true);
      if (v.fx.ramp.size() >= 2) {
        gp.setShader(sk_ramp_cached(v.fillShaderCache, v.fx.ramp, v.logicalW,
                                    v.logicalH, v.fx.radial, v.fx.rampAngle,
                                    v.fx.rampScale, v.fx.spread, v.fx.rampAt,
                                    v.fx.rampBlend, 0.f, 0.f));
      } else {
        gp.setColor4f({std::clamp(v.fillRgb.x, 0.f, 1.f),
                       std::clamp(v.fillRgb.y, 0.f, 1.f),
                       std::clamp(v.fillRgb.z, 0.f, 1.f), 1.f});
      }
      c.drawRect(SkRect::MakeWH(v.logicalW, v.logicalH), gp);
      for (const auto& rc : v.textColors) {
        SkPaint rp;
        rp.setAntiAlias(true);
        rp.setColor4f({std::clamp(rc[4], 0.f, 1.f), std::clamp(rc[5], 0.f, 1.f),
                       std::clamp(rc[6], 0.f, 1.f),
                       std::clamp(rc[7], 0.f, 1.f)});
        c.drawRect(
            SkRect::MakeXYWH(rc[0] + v.textDx, rc[1] + v.textDy, rc[2], rc[3]),
            rp);
      }
      c.restore();
    } else {
      SkPaint fp;
      fp.setAntiAlias(true);
      fp.setStyle(SkPaint::kFill_Style);
      if (v.fx.ramp.size() > 1) {
        fp.setShader(sk_ramp_cached(v.fillShaderCache, v.fx.ramp, gw, gh,
                                    v.fx.radial, v.fx.rampAngle, v.fx.rampScale,
                                    v.fx.spread, v.fx.rampAt, v.fx.rampBlend,
                                    gx, gy));
      } else {
        fp.setColor4f({std::clamp(v.fillRgb.x, 0.f, 1.f),
                       std::clamp(v.fillRgb.y, 0.f, 1.f),
                       std::clamp(v.fillRgb.z, 0.f, 1.f), 1.f});
      }
      if (trimFx) fp.setPathEffect(trimFx);
      c.drawPath(v.path, fp);
    }
  }

  // 3. Primary stroke (or openLine wave/spiral stroke) and open-end arrowheads.
  if (v.openLine) {
    const bool useEdge = v.fx.hasEdge && v.livePrimaryW > 0.f;
    draw_stroke_aligned(
        c, v.path, strokes.primary, useEdge ? v.edgeRgba.xyz : v.fillRgb,
        useEdge ? v.fx.edgeRamp : v.fx.ramp,
        useEdge ? v.fx.edgeRampAt : v.fx.rampAt, v, trimFx, 0.f, 0.f,
        v.logicalW, v.logicalH, v.edgeShaderCache);
    if (v.fx.heads) {
      draw_arrowheads(c, v, strokes.primaryW,
                      useEdge ? v.edgeRgba.xyz : v.fillRgb,
                      useEdge ? v.fx.edgeRamp : v.fx.ramp,
                      useEdge ? v.fx.edgeRampAt : v.fx.rampAt, 0.f, 0.f,
                      v.logicalW, v.logicalH, v.edgeShaderCache);
    }
  } else if (strokes.primaryW > 0.f) {
    draw_stroke_aligned(c, v.path, strokes.primary, v.edgeRgba.xyz,
                        v.fx.edgeRamp, v.fx.edgeRampAt, v, trimFx, gx, gy, gw,
                        gh, v.edgeShaderCache);
    if (v.fx.heads) {
      draw_arrowheads(c, v, strokes.primaryW, v.edgeRgba.xyz, v.fx.edgeRamp,
                      v.fx.edgeRampAt, gx, gy, gw, gh, v.edgeShaderCache);
    }
  }

  // 4. Inside / center rims on top (widest first).
  for (auto it = strokes.ahead.rbegin(); it != strokes.ahead.rend(); ++it)
    draw_rim(*it);
}

void draw_midi_roll_scene(SkCanvas& c, const VectorScene& v) {
  SkPaint bg;
  bg.setColor(SK_ColorBLACK);
  c.drawRect(SkRect::MakeWH(v.logicalW, v.logicalH), bg);
  SkPaint np;
  np.setAntiAlias(true);
  np.setStyle(SkPaint::kFill_Style);
  for (size_t i = 0; i < v.midiNotes.size(); ++i) {
    const VectorMidiNote& n = v.midiNotes[i];
    const float halfIn = 0.5f * std::max(0.f, n.inset);
    const float rx0 = n.x + halfIn;
    const float ry0 = n.y + halfIn;
    const float rw = std::max(1.f, n.w - n.inset);
    const float rh = std::max(1.f, n.h - n.inset);
    const SkRect rect = SkRect::MakeXYWH(rx0, ry0, rw, rh);
    const bool hasMove = i < v.midiMoves.size();
    if (!hasMove && c.quickReject(rect)) continue;
    const float lit = i < v.midiLit.size() ? v.midiLit[i] : 0.f;
    const float3 col = min(v.midiBaseColour + 0.3f * lit, float3{1.f});
    np.setColor4f({std::clamp(col.x, 0.f, 1.f), std::clamp(col.y, 0.f, 1.f),
                   std::clamp(col.z, 0.f, 1.f), 1.f});
    const float rad = 0.5f * rh;
    if (hasMove) {
      const tvg::Matrix& tm = v.midiMoves[i];
      SkMatrix sm;
      sm.setAll(tm.e11, tm.e12, tm.e13, tm.e21, tm.e22, tm.e23, 0.f, 0.f, 1.f);
      c.save();
      c.concat(sm);
      if (!c.quickReject(rect))
        c.drawRRect(SkRRect::MakeRectXY(rect, rad, rad), np);
      c.restore();
    } else {
      c.drawRRect(SkRRect::MakeRectXY(rect, rad, rad), np);
    }
  }
}

void compute_stroke_reach(const VectorScene& v, float& maxOut, bool& hasMiter,
                          float* strokeVisualOut = nullptr) {
  const StrokeStack strokes = compute_stroke_stack(v);
  maxOut = strokes.maxReachOut;
  hasMiter = strokes.hasMiter;
  if (strokeVisualOut) *strokeVisualOut = strokes.maxStrokeOut;
}

mat4f vec_to_model_matrix(const VectorScene& v) {
  const float halfY = 0.5f * v.sheetHigh;
  const float halfX = 0.5f * v.sheetHigh * (v.logicalW / std::max(v.logicalH, 1e-6f));
  return mat4f(float4{2.f * halfX / std::max(v.logicalW, 1e-6f), 0.f, 0.f, 0.f},
               float4{0.f, -2.f * halfY / std::max(v.logicalH, 1e-6f), 0.f, 0.f},
               float4{0.f, 0.f, 1.f, 0.f},
               float4{-halfX, halfY, 0.f, 1.f});
}

// Updates `d->sheet` 4 corners to cover the current logical bounds + stroke
// reach without changing the logical anchor or reallocating any texture.
bool can_expand_sheet(const Canvas2D* d, const VectorScene& v) {
  return v.screenSpace ||
         (!v.fx.thick && !v.fx.bevel && !v.fx.split && d->letters.empty());
}

void update_sheet_bounds(Stage& s, Canvas2D* d, VectorScene& v) {
  if (!d || !d->sheet || d->sheet->pos.size() < 4 || !can_expand_sheet(d, v))
    return;
  float minX = 0.f, minY = 0.f, maxX = v.logicalW, maxY = v.logicalH;
  SkRect tightBounds = SkRect::MakeEmpty();
  float strokeVisualOut = 0.f;
  const bool hasPathBounds =
      v.kind == VectorScene::Kind::Path && !v.path.isEmpty();
  if (hasPathBounds) {
    tightBounds = v.path.computeTightBounds();
    float maxOut = 0.f;
    bool hasMiter = false;
    compute_stroke_reach(v, maxOut, hasMiter, &strokeVisualOut);
    const float reach = maxOut > 0.f ? maxOut * (hasMiter ? 4.f : 1.f) + 2.f : 0.f;
    minX = std::min(minX, tightBounds.left() - reach);
    minY = std::min(minY, tightBounds.top() - reach);
    maxX = std::max(maxX, tightBounds.right() + reach);
    maxY = std::max(maxY, tightBounds.bottom() + reach);
  }
  // Expand with a 20% margin when bounds overflow so small animated path
  // changes stay inside the quad and avoid per-frame reshape() rebuilds.
  const bool outOfBounds =
      minX < v.quadMinX - 1e-3f || minY < v.quadMinY - 1e-3f ||
      maxX > v.quadMaxX + 1e-3f || maxY > v.quadMaxY + 1e-3f;
  const float curW = v.quadMaxX - v.quadMinX;
  const float curH = v.quadMaxY - v.quadMinY;
  const float needW = maxX - minX;
  const float needH = maxY - minY;
  const bool muchSmaller =
      (curW > needW * 2.2f + 1.f) || (curH > needH * 2.2f + 1.f);
  if (outOfBounds || muchSmaller) {
    const float padX = (minX < 0.f || maxX > v.logicalW) ? 0.2f * needW : 0.f;
    const float padY = (minY < 0.f || maxY > v.logicalH) ? 0.2f * needH : 0.f;
    v.quadMinX = minX < 0.f ? minX - padX : minX;
    v.quadMinY = minY < 0.f ? minY - padY : minY;
    v.quadMaxX = maxX > v.logicalW ? maxX + padX : maxX;
    v.quadMaxY = maxY > v.logicalH ? maxY + padY : maxY;
    const mat4f m = vec_to_model_matrix(v);
    const float2 corners[4] = {{v.quadMinX, v.quadMaxY},
                               {v.quadMaxX, v.quadMaxY},
                               {v.quadMaxX, v.quadMinY},
                               {v.quadMinX, v.quadMinY}};
    for (int i = 0; i < 4; ++i) {
      const float4 p = m * float4{corners[i].x, corners[i].y, 0.f, 1.f};
      d->sheet->pos[(size_t)i] = p.xyz;
    }
    if (d->sheet->vb)
      reshape(s, d->sheet, {(uint32_t)d->sheet->idx.size()}, kMeshPos);
  }
  if (hasPathBounds) {
    // Include outer stroke width in visual bounds so stroked shapes (whose
    // built-in paths are inset by half the center stroke) report exact outer
    // extents in shown.cpp / arrange.cpp.
    const SkRect visualBounds =
        strokeVisualOut > 0.f
            ? tightBounds.makeOutset(strokeVisualOut, strokeVisualOut)
            : tightBounds;
    // Normalize bentBox relative to the symmetric sheet extent max(|sheet->pos|)
    // so shown.cpp (doc_half_now / doc_hits_at) and arrange.cpp (doc_outline)
    // reconstruct exact model-space path bounds without double-expansion.
    const float cx = 0.5f * v.logicalW, cy = 0.5f * v.logicalH;
    const float symHalfW = std::max(
        {std::fabs(v.quadMinX - cx), std::fabs(v.quadMaxX - cx), 1e-6f});
    const float symHalfH = std::max(
        {std::fabs(v.quadMinY - cy), std::fabs(v.quadMaxY - cy), 1e-6f});
    const float4 box{0.5f + 0.5f * (visualBounds.left() - cx) / symHalfW,
                     0.5f + 0.5f * (visualBounds.top() - cy) / symHalfH,
                     0.5f + 0.5f * (visualBounds.right() - cx) / symHalfW,
                     0.5f + 0.5f * (visualBounds.bottom() - cy) / symHalfH};
    float4 was{};
    bool first = false;
    {
      std::lock_guard<std::mutex> hold(d->bentMutex);
      was = d->bentBox;
      first = !d->bentSeen;
      d->bentBox = box;
      d->bentSeen = true;
    }
    const float moved =
        std::max({std::fabs(box.x - was.x), std::fabs(box.y - was.y),
                  std::fabs(box.z - was.z), std::fabs(box.w - was.w)});
    if ((first || moved > 1e-4f) && s.bent)
      s.bent->changes.fetch_add(1, std::memory_order_release);
  }
}

void flush_retired(Stage& s, VectorScene& v, bool force) {
  auto it = v.retired.begin();
  while (it != v.retired.end()) {
    if (force || s.frameCount >= it->releaseAtFrame) {
      if (it->wgpu) wgpuTextureRelease(it->wgpu);
      it = v.retired.erase(it);
    } else {
      ++it;
    }
  }
}

TextureSampler continuous_sampler(bool mipmapped) {
  return TextureSampler(
      mipmapped ? TextureSampler::MinFilter::LINEAR_MIPMAP_LINEAR
                : TextureSampler::MinFilter::LINEAR,
      TextureSampler::MagFilter::LINEAR, TextureSampler::WrapMode::CLAMP_TO_EDGE);
}

void for_each_sheet_material(Stage& s, Canvas2D* d,
                             const std::function<void(filament::MaterialInstance*)>& fn) {
  if (!d) return;
  if (d->look) fn(d->look);
  if (!d->sheet || !s.engine) return;
  auto& rm = s.engine->getRenderableManager();
  for (const Stage::Renderable& r : s.renderables) {
    if (r.of != d->sheet) continue;
    if (auto ri = rm.getInstance(r.thing)) {
      const size_t n = rm.getPrimitiveCount(ri);
      for (size_t k = 0; k < n; ++k) {
        if (auto* mi = rm.getMaterialInstanceAt(ri, k); mi && mi != d->look) {
          fn(mi);
        }
      }
    }
  }
}

bool ensure_backing_texture(Stage& s, Canvas2D* d, VectorScene& v,
                            uint32_t wantW, uint32_t wantH, bool mipmapped) {
  if (!s.dawn_device() || wantW == 0 || wantH == 0) return false;
  const uint8_t mips = mipmapped ? canvas_mip_levels(wantW, wantH) : 1u;
  if (d->target && d->texture && v.allocW == wantW && v.allocH == wantH &&
      v.allocMips == mips)
    return true;

  WGPUTextureDescriptor desc{};
  desc.size = {wantW, wantH, 1};
  desc.format = WGPUTextureFormat_BGRA8Unorm;
  desc.usage = WGPUTextureUsage_RenderAttachment |
               WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc |
               WGPUTextureUsage_CopyDst;
  desc.dimension = WGPUTextureDimension_2D;
  desc.mipLevelCount = mips;
  desc.sampleCount = 1;
  WGPUTexture nextWgpu = wgpuDeviceCreateTexture(s.dawn_device(), &desc);
  if (!nextWgpu) return false;

  Texture::Usage usage = Texture::Usage::SAMPLEABLE;
  if (mips > 1) usage = usage | Texture::Usage::GEN_MIPMAPPABLE;
  Texture* nextTex = Texture::Builder()
                         .width(wantW)
                         .height(wantH)
                         .levels(mips)
                         .sampler(Texture::Sampler::SAMPLER_2D)
                         .format(Texture::InternalFormat::RGBA8)
                         .usage(usage)
                         .import((intptr_t)nextWgpu)
                         .build(*s.engine);
  if (!nextTex) {
    wgpuTextureRelease(nextWgpu);
    return false;
  }
  stage_register_wgpu(s, nextTex, nextWgpu);

  Texture* oldTex = d->texture;
  WGPUTexture oldWgpu = d->target;
  d->texture = nextTex;
  d->target = nextWgpu;
  v.allocW = wantW;
  v.allocH = wantH;
  v.allocMips = mips;
  const TextureSampler samp = continuous_sampler(mips > 1);
  for_each_sheet_material(s, d, [&](filament::MaterialInstance* mi) {
    mi->setParameter("picture", d->texture, samp);
  });

  if (oldTex) stage_destroy_texture(s, oldTex);
  if (oldWgpu) v.retired.push_back({oldWgpu, s.frameCount + 3});
  return true;
}

// Clips a 4-vertex quad in clip space against w >= kNearW and projects to
// viewport pixels [0, vpW] x [0, vpH]. Returns false if completely off-screen.
bool project_quad_crop(const mat4f& mvp, const std::vector<float3>& pos,
                       float vpW, float vpH, float& minPx, float& minPy,
                       float& maxPx, float& maxPy, float& minW) {
  constexpr float kNearW = 1e-4f;
  std::array<float4, 8> poly{};
  minW = 1e30f;
  for (size_t i = 0; i < 4; ++i) {
    const float4 c = mvp * float4{pos[i], 1.f};
    poly[i] = c;
    minW = std::min(minW, c.w);
  }
  std::array<float4, 8> clipped{};
  size_t clippedCnt = 0;
  for (size_t i = 0; i < 4; ++i) {
    const float4& a = poly[i];
    const float4& b = poly[(i + 1) & 3u];
    const bool aIn = a.w >= kNearW, bIn = b.w >= kNearW;
    if (aIn) clipped[clippedCnt++] = a;
    if (aIn != bIn) {
      const float t = (kNearW - a.w) / (b.w - a.w);
      clipped[clippedCnt++] = a + (b - a) * t;
    }
  }
  if (clippedCnt == 0) return false;
  minPx = 1e30f;
  minPy = 1e30f;
  maxPx = -1e30f;
  maxPy = -1e30f;
  for (size_t i = 0; i < clippedCnt; ++i) {
    const float4& c = clipped[i];
    const float invW = 1.f / c.w;
    const float px = (c.x * invW * 0.5f + 0.5f) * vpW;
    const float py = (0.5f - c.y * invW * 0.5f) * vpH;
    minPx = std::min(minPx, px);
    minPy = std::min(minPy, py);
    maxPx = std::max(maxPx, px);
    maxPy = std::max(maxPy, py);
  }
  minPx = std::floor(std::max(0.f, minPx - 2.f));
  minPy = std::floor(std::max(0.f, minPy - 2.f));
  maxPx = std::ceil(std::min(vpW, maxPx + 2.f));
  maxPy = std::ceil(std::min(vpH, maxPy + 2.f));
  return maxPx > minPx && maxPy > minPy;
}

void register_continuous(Stage& s, Canvas2D* d) {
  if (!d) return;
  s.continuousRasterize = vector_rasterize_scene;
  if (std::find(s.continuousVectors.begin(), s.continuousVectors.end(), d) ==
      s.continuousVectors.end()) {
    s.continuousVectors.push_back(d);
  }
}

sk_sp<SkSVGDOM> parse_svg_dom(Stage& s, const std::string& bytes) {
  if (bytes.empty()) return nullptr;
  SkMemoryStream stream(bytes.data(), bytes.size(), false);
  SkSVGDOM::Builder builder;
  if (SkiaGraphiteHost* skia = s.ensure_skia()) {
    if (auto fm = skia->font_mgr()) builder.setFontManager(fm);
  }
  builder.setTextShapingFactory(SkShapers::Primitive::Factory());
  return builder.make(stream);
}

SkSize measure_svg_dom(const SkSVGDOM& dom) {
  SkSVGSVG* root = dom.getRoot();
  if (!root) return {0.f, 0.f};
  SkSVGLengthContext lctx({0.f, 0.f});
  SkSize sz = root->intrinsicSize(lctx);
  if (sz.width() <= 0.f || sz.height() <= 0.f) {
    if (const auto& vb = root->getViewBox(); vb.has_value() && !vb->isEmpty()) {
      sz = {vb->width(), vb->height()};
    } else {
      sz = {512.f, 512.f};
    }
  }
  return sz;
}

Canvas2D* finish_vector_canvas(Stage& s, Canvas2D* d,
                               std::shared_ptr<VectorScene> v,
                               const mat4f& place, float high, bool shown,
                               const char* lay, const Canvas2DFx& fx) {
  if (!s.dawn_device() || !s.ensure_skia()) {
    delete d;
    return nullptr;
  }
  v->sheetHigh = high;
  v->screenSpace =
      !fx.thick && !fx.bevel && !fx.split && fx.copies <= 1 && d->letters.empty();
  v->quadMinX = 0.f;
  v->quadMinY = 0.f;
  v->quadMaxX = v->logicalW;
  v->quadMaxY = v->logicalH;

  d->vector = v;
  d->fx = fx;
  d->sheetHigh = high;
  d->canvasWide = v->logicalW;
  d->canvasHigh = v->logicalH;
  d->ownHalf = {0.5f * high * (v->logicalW / std::max(v->logicalH, 1e-6f)),
                0.5f * high};

  // Create initial small backing texture so Filament material binding is valid
  // immediately; `vector_rasterize_scene` resizes/renders at exact viewport
  // resolution on the very first pre-pass before any draw. Only offscreen
  // (`!shown`) and bevelled layers need eager full-res Skia baking here.
  const bool needEagerDraw = !shown || fx.bevel;
  uint32_t initW = 64u, initH = 64u;
  if (!v->screenSpace && needEagerDraw) {
    const float fit = std::min((float)std::max(s.w, s.h), 2048.f) /
                      std::max({v->logicalW, v->logicalH, 1.f});
    initW = std::clamp((uint32_t)std::ceil(v->logicalW * fit), 16u, kMaxLocalDim);
    initH = std::clamp((uint32_t)std::ceil(v->logicalH * fit), 16u, kMaxLocalDim);
  }
  if (!ensure_backing_texture(s, d, *v, initW, initH, !v->screenSpace)) {
    delete d;
    return nullptr;
  }

  d->sheet = new Mesh;
  const float aspect = v->logicalW / std::max(v->logicalH, 1e-6f);
  for (float2 c : {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}}) {
    d->sheet->pos.push_back({0.5f * high * aspect * c.x, 0.5f * high * c.y, 0.f});
    d->sheet->nrm.push_back({0, 0, 1});
    d->sheet->uv.push_back(c * 0.5f + 0.5f);
  }
  d->sheet->idx = {0, 1, 2, 0, 2, 3};
  if (can_expand_sheet(d, *v)) update_sheet_bounds(s, d, *v);

  if (fx.thick) {
    sheet_deep(d->sheet, 0.1f * high);
    d->boxed = float3{d->sheet->pos[1].x, d->sheet->pos[2].y, 0.1f * high};
  }

  // Initial local render for unshown layers or bevel SDF seed.
  if (needEagerDraw) {
    const float qW = std::max(v->quadMaxX - v->quadMinX, 1e-6f);
    const float qH = std::max(v->quadMaxY - v->quadMinY, 1e-6f);
    s.ensure_skia()->draw(d->target, [&](SkCanvas& c) {
      c.clear(SK_ColorTRANSPARENT);
      c.scale((float)v->allocW / qW, (float)v->allocH / qH);
      c.translate(-v->quadMinX, -v->quadMinY);
      if (v->kind == VectorScene::Kind::Svg && v->svgDom) {
        v->svgDom->render(&c);
      } else if (v->kind == VectorScene::Kind::MidiRoll) {
        draw_midi_roll_scene(c, *v);
      } else {
        draw_vector_path_scene(c, *v);
      }
    });
    if (v->allocMips > 1) canvas_refresh_mips(s, d);
  }

  if (d->frames > 1.f) {
    s.playing[d] = [&s, d](double now) {
      canvas_at(s, d, std::fmod((float)now + d->starts, d->seconds));
    };
  }
  if (!shown) {
    register_continuous(s, d);
    return d;
  }

  d->inLight = fx.lit;
  d->look =
      add(s, d->sheet, flat_laid(lay, fx.lit, fx.wear).c_str(),
          std::vector<mat4f>(
              (size_t)std::max(1, d->letters.empty() ? fx.copies
                                                     : (int)d->letters.size()),
              place),
          1, fx.lit, 1, 4, fx.together && d->letters.empty());
  if (!d->look) {
    canvas_off(s, d);
    return nullptr;
  }
  d->look->setParameter("picture", d->texture,
                        continuous_sampler(v->allocMips > 1));
  if (fx.thick) {
    d->look->setParameter("deep", float4{d->boxed, 0.f});
    d->look->setParameter("deepTurn", float4{1.f, 0.f, 0.f, 1.f});
  }
  if (fx.bevel) {
    edge_make(s, d, v->allocW, v->allocH);
    d->look->setParameter("edge", d->edge[2],
                          TextureSampler(TextureSampler::MinFilter::LINEAR,
                                         TextureSampler::MagFilter::LINEAR));
  }
  register_continuous(s, d);
  return d;
}

}  // namespace

Canvas2D* vector_shape(Stage& s, const char* form, float wide,
                       const mat4f& place, float high, float3 colour,
                       const char* lay, float4 edge, const Canvas2DFx& fx,
                       float points, float inner, float round) {
  if (!s.dawn_device() || !s.ensure_skia()) return nullptr;
  Canvas2D* d = new Canvas2D;
  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::Path;
  v->fillRgb = colour;
  v->edgeRgba = edge;
  v->fx = fx;
  v->hollow = fx.hollow;
  v->evenOdd = fx.evenOdd;
  v->isNull = !strcmp(form, "null");
  v->openLine = !strcmp(form, "wave") || !strcmp(form, "spiral");
  v->defaultJoin = 0;

  // Use a clean, resolution-independent logical coordinate height (1000 units)
  // so path operators, dashes, and strokes have consistent precision regardless
  // of initial stage size.
  const float logH = 1000.f;
  const float logW = std::max(1.f, logH * std::max(wide, 1e-3f));
  v->logicalW = logW;
  v->logicalH = logH;

  const float strokeW = fx.hasEdge ? std::max(0.f, edge.w * logH) : 0.f;
  const float insetCap = 0.5f * std::min(logW, logH);
  const float in =
      fx.edgeAlign < 0 ? 0.f
      : fx.edgeAlign > 0
          ? std::min(strokeW, 0.25f * std::min(logW, logH))
          : 0.5f * std::min(strokeW, insetCap);
  const float drawW =
      fx.edgeAlign == 0 && strokeW <= insetCap ? 2.f * in : strokeW;

  v->strokeScale = logH;
  v->openDefaultThick = 0.08f * logH;
  v->livePrimaryW = drawW;
  v->liveRimW.clear();
  for (const Canvas2DFx::Rim& r : fx.rims)
    v->liveRimW.push_back(std::max(0.f, r.color.w * logH));

  d->wideBy = std::max(wide, 1e-3f);
  d->strokeScale = logH;
  d->openLine = v->openLine;
  d->openDefaultThick = v->openDefaultThick;
  d->livePrimaryStroke = fx.hasEdge ? edge.w : 0.f;
  for (const Canvas2DFx::Rim& r : fx.rims)
    d->liveRimStrokes.push_back(r.color.w);

  // Build initial outline via existing `flat_path` (reusing exact built-in
  // shapes + SkParsePath SVG `M...` + path-operator storage in `d->plain`).
  tvg::Initializer::init(0);
  tvg::Shape* shape = tvg::Shape::gen();
  if (!v->isNull) d->shape = shape;
  flat_path(d, shape, form, logW, logH, in, points, inner, round, 0.f);
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t nc = 0, np = 0;
  if (shape->path(&cmds, &nc, &pts, &np) == tvg::Result::Success && nc > 0) {
    v->path = build_sk_path(cmds, nc, pts, np, v->evenOdd);
    if (v->fx.heads) {
      v->pathCmds.assign(cmds, cmds + nc);
      v->pathPts.assign(pts, pts + np);
    }
  }
  ++d->outlineRev;
  if (v->isNull) {
    tvg::Paint::rel(shape);
  }

  if ((form[0] == 'M' || form[0] == 'm') &&
      (fx.ramp.size() > 1 || fx.edgeRamp.size() > 1) && !v->path.isEmpty()) {
    const SkRect b = v->path.computeTightBounds();
    if (b.width() > 1e-3f || b.height() > 1e-3f) {
      v->hasCustomGradBox = true;
      v->gradOx = b.left();
      v->gradOy = b.top();
      v->gradW = std::max(b.width(), 1.f);
      v->gradH = std::max(b.height(), 1.f);
    }
  }

  if (!fx.media.empty() && !v->isNull && !fx.hollow) {
    if (auto px = image_pixels(fx.media);
        px && px->bufW > 0 && px->bufH > 0 &&
        px->rgba.size() == (size_t)px->bufW * (size_t)px->bufH * 4u) {
      const SkImageInfo ii = SkImageInfo::Make(
          px->bufW, px->bufH, kRGBA_8888_SkColorType, kUnpremul_SkAlphaType);
      SkPixmap pm(ii, px->rgba.data(), (size_t)px->bufW * 4u);
      v->mediaImage = SkImages::RasterFromPixmapCopy(pm);
    }
  }

  compute_stroke_reach(*v, d->maxStrokeOut, d->hasMiterStroke);
  return finish_vector_canvas(s, d, std::move(v), place, high, true, lay, fx);
}

Canvas2D* vector_text(Stage& s, VectorTextSpec spec, const mat4f& place,
                      float high, float3 colour, const char* lay, float4 edge,
                      const Canvas2DFx& fx) {
  if (!s.dawn_device() || !s.ensure_skia() || spec.w <= 0.f || spec.h <= 0.f)
    return nullptr;
  Canvas2D* d = new Canvas2D;
  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::Path;
  v->logicalW = spec.w;
  v->logicalH = spec.h;
  v->fillRgb = colour;
  v->edgeRgba = edge;
  v->fx = fx;
  v->hollow = fx.hollow;
  v->evenOdd = fx.evenOdd;
  v->defaultJoin = 1;  // Round join for text (matches canvas_type.cpp)
  v->strokeScale = spec.tall;
  v->livePrimaryW = spec.stroke;
  for (const Canvas2DFx::Rim& r : fx.rims)
    v->liveRimW.push_back(std::max(0.f, r.color.w * spec.tall));
  v->textColors = std::move(spec.colored);
  v->textDx = spec.dx;
  v->textDy = spec.dy;

  tvg::Initializer::init(0);
  tvg::Shape* shape = tvg::Shape::gen();
  d->shape = shape;
  d->plain = std::move(spec.cmds);
  d->plainAt = std::move(spec.pts);
  if (!d->plain.empty() && !d->plainAt.empty()) {
    shape->appendPath(d->plain.data(), (uint32_t)d->plain.size(),
                      d->plainAt.data(), (uint32_t)d->plainAt.size());
    v->path = build_sk_path(d->plain.data(), (uint32_t)d->plain.size(),
                            d->plainAt.data(), (uint32_t)d->plainAt.size(),
                            v->evenOdd);
  }
  ++d->outlineRev;

  d->tallBy = spec.tallBy;
  d->wideBy = spec.w / std::max(spec.h, 1e-6f);
  d->strokeScale = spec.tall;
  d->livePrimaryStroke = edge.w;
  for (const Canvas2DFx::Rim& r : fx.rims)
    d->liveRimStrokes.push_back(r.color.w);
  d->em = spec.em;
  d->plainHigh = spec.h;
  d->plainSide = std::min(spec.w, spec.h);
  d->fine = spec.fine;
  d->line = spec.line;
  d->letters = std::move(spec.letters);
  d->boxes = std::move(spec.boxes);
  d->lettersDown = spec.lettersDown;
  d->linePitch = spec.linePitch;
  d->bands = spec.bands;
  d->words = std::move(spec.words);
  d->textFont = std::move(spec.fontFile);
  d->textWide = spec.textWide;
  d->textAt = spec.textAt;
  if (spec.retype) {
    auto fn = std::move(spec.retype);
    d->retype = [d, fn = std::move(fn)](const std::string& now) {
      fn(d, now);
    };
  }
  compute_stroke_reach(*v, d->maxStrokeOut, d->hasMiterStroke);
  return finish_vector_canvas(s, d, std::move(v), place, high * d->tallBy, true,
                              lay, fx);
}

Canvas2D* vector_svg(Stage& s, const char* file, const std::string& svgText,
                     const mat4f& place, float high, float3 ground, bool shown,
                     const char* lay, const Canvas2DFx& fx) {
  if (!s.dawn_device() || !s.ensure_skia()) return nullptr;
  std::string text = svgText;
  if (text.empty() && file && *file) {
    std::ifstream in(file, std::ios::binary);
    if (in) text.assign(std::istreambuf_iterator<char>(in), {});
  }
  if (text.empty()) return nullptr;

  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::Svg;
  v->ground = ground;
  v->fx = fx;

  Canvas2D* d = new Canvas2D;
  if (text.find("@keyframes") != std::string::npos) {
    std::shared_ptr<MotoliiSvg> css(motolii_svg_new(text.c_str()),
                                    motolii_svg_free);
    if (css) {
      const char* frame0 = motolii_svg_at(css.get(), 0.0);
      auto dom = parse_svg_dom(s, frame0 ? std::string(frame0) : text);
      if (dom) {
        const SkSize sz = measure_svg_dom(*dom);
        if (sz.width() > 0.f && sz.height() > 0.f) {
          dom->setContainerSize(sz);
          v->logicalW = sz.width();
          v->logicalH = sz.height();
          v->svgDom = std::move(dom);
          v->cssSvg = std::move(css);
          v->svgFrame = 0;
          v->lastParsedSvgFrame = 0;
          d->frames = 36000.f;
          d->seconds = 600.f;
          d->redraw = [&s, d](int at) { vector_sync_svg_frame(d, at); };
          return finish_vector_canvas(s, d, std::move(v), place, high, shown,
                                      lay, fx);
        }
      }
    }
  }

  auto dom = parse_svg_dom(s, text);
  if (!dom) {
    delete d;
    return nullptr;
  }
  const SkSize sz = measure_svg_dom(*dom);
  if (sz.width() <= 0.f || sz.height() <= 0.f) {
    delete d;
    return nullptr;
  }
  dom->setContainerSize(sz);
  v->logicalW = sz.width();
  v->logicalH = sz.height();
  v->svgDom = std::move(dom);
  return finish_vector_canvas(s, d, std::move(v), place, high, shown, lay, fx);
}

Canvas2D* vector_midi_roll(Stage& s, float rollW, float rollH,
                           std::vector<VectorMidiNote> notes,
                           const mat4f& place, float high, const char* lay,
                           const Canvas2DFx& fx) {
  if (!s.dawn_device() || !s.ensure_skia() || rollW <= 0.f || rollH <= 0.f)
    return nullptr;
  Canvas2D* d = new Canvas2D;
  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::MidiRoll;
  v->logicalW = rollW;
  v->logicalH = rollH;
  v->fx = fx;
  v->midiNotes = std::move(notes);
  return finish_vector_canvas(s, d, std::move(v), place, high, true, lay, fx);
}

void vector_attach_lottie(Stage& s, Canvas2D* d, float srcW, float srcH,
                          float high, float3 ground, const Canvas2DFx& fx) {
  if (!d || !d->canvas || !d->film || srcW <= 0.f || srcH <= 0.f) return;
  auto v = std::make_shared<VectorScene>();
  v->kind = VectorScene::Kind::Lottie;
  v->logicalW = srcW;
  v->logicalH = srcH;
  v->lottieSrcW = srcW;
  v->lottieSrcH = srcH;
  v->sheetHigh = high;
  v->ground = ground;
  v->fx = fx;
  v->screenSpace = !fx.thick && !fx.bevel && !fx.split && fx.copies <= 1;
  v->quadMinX = 0.f;
  v->quadMinY = 0.f;
  v->quadMaxX = srcW;
  v->quadMaxY = srcH;
  v->allocW = (uint32_t)std::max(1.f, d->canvasWide);
  v->allocH = (uint32_t)std::max(1.f, d->canvasHigh);
  v->allocMips = canvas_mip_levels(v->allocW, v->allocH);
  v->lottiePaint = d->film->picture();
  d->vector = v;
  register_continuous(s, d);
}

void vector_sync_path(Stage& s, Canvas2D* d, const tvg::PathCommand* cmds,
                      uint32_t cmdsCnt, const tvg::Point* pts,
                      uint32_t ptsCnt) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Path) return;
  VectorScene& v = *d->vector;
  v.path = build_sk_path(cmds, cmdsCnt, pts, ptsCnt, v.evenOdd);
  if (v.fx.heads) {
    if (cmds && cmdsCnt > 0 && pts && ptsCnt > 0) {
      v.pathCmds.assign(cmds, cmds + cmdsCnt);
      v.pathPts.assign(pts, pts + ptsCnt);
    } else {
      v.pathCmds.clear();
      v.pathPts.clear();
    }
  }
  ++d->outlineRev;
  ++v.contentVersion;
  v.lastRenderHash = 0;
  if (d->edge[2]) d->stale.store(true, std::memory_order_release);
  update_sheet_bounds(s, d, v);
}

void vector_sync_trim(Canvas2D* d, float3 trim) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Path) return;
  d->vector->trim = trim;
  ++d->vector->contentVersion;
  d->vector->lastRenderHash = 0;
  if (d->edge[2]) d->stale.store(true, std::memory_order_release);
}

void vector_sync_strokes(Stage& s, Canvas2D* d, float primaryW,
                         const std::vector<float>& rimW) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Path) return;
  VectorScene& v = *d->vector;
  const float scale = v.strokeScale > 0.f ? v.strokeScale : v.logicalH;
  v.livePrimaryW = v.fx.hasEdge ? std::max(0.f, primaryW * scale) : 0.f;
  v.liveRimW.resize(v.fx.rims.size(), 0.f);
  for (size_t i = 0; i < v.fx.rims.size() && i < rimW.size(); ++i)
    v.liveRimW[i] = std::max(0.f, rimW[i] * scale);
  compute_stroke_reach(v, d->maxStrokeOut, d->hasMiterStroke);
  ++v.contentVersion;
  v.lastRenderHash = 0;
  if (d->edge[2]) d->stale.store(true, std::memory_order_release);
  update_sheet_bounds(s, d, v);
}

bool vector_sync_color(Canvas2D* d, bool edge, float3 colour) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Path)
    return false;
  VectorScene& v = *d->vector;
  if (edge) {
    if (!v.fx.hasEdge || v.fx.edgeRamp.size() > 1) return false;
    v.edgeRgba.xyz = colour;
  } else {
    if (v.hollow || !v.fx.media.empty() || v.fx.ramp.size() > 1 ||
        !v.textColors.empty())
      return false;
    v.fillRgb = colour;
  }
  ++v.contentVersion;
  v.lastRenderHash = 0;
  return true;
}

void vector_sync_svg_frame(Canvas2D* d, int frame) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Svg) return;
  VectorScene& v = *d->vector;
  if (!v.cssSvg || frame == v.svgFrame) return;
  v.svgFrame = frame;
  ++v.contentVersion;
  v.lastRenderHash = 0;
}

void vector_sync_midi_lit(Canvas2D* d, const std::vector<float>& lit,
                          const std::vector<tvg::Matrix>& moves,
                          float3 baseColour) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::MidiRoll)
    return;
  VectorScene& v = *d->vector;
  v.midiLit = lit;
  v.midiMoves = moves;
  v.midiBaseColour = baseColour;
  ++v.contentVersion;
  v.lastRenderHash = 0;
}

void vector_mark_dirty(Canvas2D* d) {
  if (!d || !d->vector) return;
  ++d->vector->contentVersion;
  d->vector->lastRenderHash = 0;
}

bool vector_hit_test(const Canvas2D* d, float localX, float localY,
                     float slopLocal, bool& exact, float& dist2Local) {
  exact = false;
  dist2Local = 1e30f;
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Path)
    return false;
  const VectorScene& v = *d->vector;
  if (v.isNull || v.path.isEmpty() || v.sheetHigh <= 0.f || v.logicalH <= 0.f)
    return true;
  bool trimEmpty = false;
  sk_sp<SkPathEffect> trimFx = sk_trim_effect(v.trim, trimEmpty);
  if (trimEmpty) return true;

  const float scale = v.logicalH / v.sheetHigh;
  const float px = 0.5f * v.logicalW + localX * scale;
  const float py = 0.5f * v.logicalH - localY * scale;
  const float slop = std::max(0.f, slopLocal * scale);

  const StrokeStack strokes = compute_stroke_stack(v);
  const float reach =
      strokes.maxReachOut * (strokes.hasMiter ? 4.f : 1.f) + slop + 2.f;
  const SkRect bounds = v.path.getBounds().makeOutset(reach, reach);
  if (px < bounds.fLeft || px > bounds.fRight || py < bounds.fTop ||
      py > bounds.fBottom)
    return true;

  SkPath active = v.path;
  if (trimFx) {
    SkPathBuilder tb;
    SkStrokeRec rec(SkStrokeRec::kHairline_InitStyle);
    if (trimFx->filterPath(&tb, v.path, &rec)) active = tb.detach();
  }
  if (active.isEmpty()) return true;

  const bool insideFill = !v.openLine && active.contains(px, py);
  if (!v.openLine && !v.hollow && insideFill) {
    exact = true;
    dist2Local = 0.f;
    return true;
  }

  auto hits_stroke = [&](const StrokeBand& band) -> bool {
    if (band.width <= 0.f) return false;
    if (band.align < 0 && !insideFill) return false;
    if (band.align > 0 && insideFill) return false;
    SkPaint sp;
    sp.setStyle(SkPaint::kStroke_Style);
    sp.setStrokeWidth(band.align == 0 ? band.width : 2.f * band.width);
    sp.setStrokeCap(sk_cap(band.cap, band.fallbackCap));
    sp.setStrokeJoin(sk_join(band.join, band.fallbackJoin));
    sp.setStrokeMiter(4.f);
    if (band.dash > 0.f) {
      const float intervals[2] = {band.dash,
                                  band.gap > 0.f ? band.gap : band.dash};
      if (auto dfx = SkDashPathEffect::Make({intervals, 2}, band.dashFrom))
        sp.setPathEffect(std::move(dfx));
    }
    SkPathBuilder sb;
    if (!skpathutils::FillPathWithPaint(active, sp, &sb)) return false;
    return sb.detach().contains(px, py);
  };

  if (strokes.primaryW > 0.f && hits_stroke(strokes.primary)) {
    exact = true;
    dist2Local = 0.f;
    return true;
  }

  if (v.fx.heads && strokes.primaryW > 0.f) {
    bool hitHead = false;
    for_each_arrowhead_path(v, strokes.primaryW, [&](const SkPath& hp) {
      if (hp.contains(px, py)) {
        hitHead = true;
        return false;
      }
      return true;
    });
    if (hitHead) {
      exact = true;
      dist2Local = 0.f;
      return true;
    }
  }

  for (const StrokeBand& band : strokes.behind) {
    if (hits_stroke(band)) {
      exact = true;
      dist2Local = 0.f;
      return true;
    }
  }
  for (const StrokeBand& band : strokes.ahead) {
    if (hits_stroke(band)) {
      exact = true;
      dist2Local = 0.f;
      return true;
    }
  }

  if (slop <= 0.f) return true;
  const auto measure_path_dist2 = [&](const SkPath& target) -> float {
    float best2 = std::numeric_limits<float>::infinity();
    const auto seg = [&](SkPoint a, SkPoint b) {
      const float abx = b.fX - a.fX, aby = b.fY - a.fY;
      const float apx = px - a.fX, apy = py - a.fY;
      const float l2 = abx * abx + aby * aby;
      const float u =
          l2 > 0.f ? std::clamp((apx * abx + apy * aby) / l2, 0.f, 1.f) : 0.f;
      const float dx = apx - abx * u, dy = apy - aby * u;
      const float d2 = dx * dx + dy * dy;
      if (d2 < best2) best2 = d2;
    };
    SkPathIter it = target.iter();
    while (const std::optional<SkPathIter::Rec> r = it.next()) {
      const SkSpan<const SkPoint> p = r->fPoints;
      switch (r->fVerb) {
        case SkPathVerb::kLine:
        case SkPathVerb::kClose:
          seg(p[0], p[1]);
          break;
        case SkPathVerb::kQuad:
        case SkPathVerb::kConic:
        case SkPathVerb::kCubic: {
          const float w =
              r->fVerb == SkPathVerb::kConic ? r->conicWeight() : 1.f;
          const auto on = [&](float t) {
            const float u = 1.f - t;
            if (p.size() == 4)
              return p[0] * (u * u * u) + p[1] * (3.f * u * u * t) +
                     p[2] * (3.f * u * t * t) + p[3] * (t * t * t);
            if (r->fVerb == SkPathVerb::kConic) {
              const float denom = u * u + 2.f * w * u * t + t * t;
              const float inv = denom > 1e-12f ? 1.f / denom : 1.f;
              return (p[0] * (u * u) + p[1] * (2.f * w * u * t) +
                      p[2] * (t * t)) *
                     inv;
            }
            return p[0] * (u * u) + p[1] * (2.f * u * t) + p[2] * (t * t);
          };
          SkPoint prev = p[0];
          for (int i = 1; i <= 16; ++i) {
            const SkPoint cur =
                i == 16 ? p.back() : on((float)i * (1.f / 16.f));
            seg(prev, cur);
            prev = cur;
          }
          break;
        }
        default:
          break;
      }
    }
    return best2;
  };

  float minDist = std::numeric_limits<float>::infinity();
  const float pathBest2 = measure_path_dist2(active);
  if (std::isfinite(pathBest2)) {
    minDist = std::max(0.f, std::sqrt(pathBest2) - strokes.maxStrokeOut);
  }
  if (v.fx.heads && strokes.primaryW > 0.f) {
    for_each_arrowhead_path(v, strokes.primaryW, [&](const SkPath& hp) {
      const float headBest2 = measure_path_dist2(hp);
      if (std::isfinite(headBest2)) {
        minDist = std::min(minDist, std::sqrt(headBest2));
      }
      return true;
    });
  }
  if (std::isfinite(minDist) && minDist <= slop) {
    const float dLocal = minDist / scale;
    dist2Local = dLocal * dLocal;
  }
  return true;
}

void vector_unregister(Stage& s, Canvas2D* d) {
  if (!d) return;
  std::erase(s.continuousVectors, d);
  if (d->vector) {
    flush_retired(s, *d->vector, true);
    d->vector.reset();
  }
}

void vector_rasterize_scene(Stage& s, Scene* scene, const Camera& cam,
                            Viewport vp) {
  if (!scene || s.continuousVectors.empty() || vp.width == 0 || vp.height == 0)
    return;
  auto& tm = s.engine->getTransformManager();
  const mat4f viewProj =
      mat4f(cam.getProjectionMatrix() * cam.getViewMatrix());
  const float vpW = (float)vp.width;
  const float vpH = (float)vp.height;

  SkiaGraphiteHost* skia = s.ensure_skia();
  bool skiaBatched = false;
  std::vector<Canvas2D*> needMips;

  for (Canvas2D* d : s.continuousVectors) {
    if (!d || !d->vector || !d->sheet || !d->look) continue;
    VectorScene& v = *d->vector;
    flush_retired(s, v, false);

    // Find entity belonging to `d->sheet` inside `scene`.
    std::vector<mat4f> worlds;
    for (const Stage::Renderable& r : s.renderables) {
      if (r.of != d->sheet) continue;
      if (!scene->hasEntity(r.thing)) continue;
      if (auto ti = tm.getInstance(r.thing)) {
        worlds.push_back(tm.getWorldTransform(ti));
      }
    }
    if (worlds.empty()) continue;

    // Update CSS-animated SVG DOM only when svgFrame actually changed.
    if (v.kind == VectorScene::Kind::Svg && v.cssSvg &&
        v.svgFrame != v.lastParsedSvgFrame) {
      if (const char* now = motolii_svg_at(v.cssSvg.get(), v.svgFrame / 60.0)) {
        if (auto dom = parse_svg_dom(s, std::string(now))) {
          dom->setContainerSize({v.logicalW, v.logicalH});
          v.svgDom = std::move(dom);
        }
      }
      v.lastParsedSvgFrame = v.svgFrame;
    }

    if (v.screenSpace && worlds.size() == 1) {
      const mat4f& world = worlds[0];
      const mat4f mvp = viewProj * world;
      float minPx = 0.f, minPy = 0.f, maxPx = 0.f, maxPy = 0.f, minW = 1.f;
      if (!project_quad_crop(mvp, d->sheet->pos, vpW, vpH, minPx, minPy, maxPx,
                             maxPy, minW)) {
        // Completely off-screen: hide via empty screenBox, 0 GPU work.
        if (v.screenBoxActive) {
          for_each_sheet_material(s, d, [](filament::MaterialInstance* mi) {
            mi->setParameter("screenBox", float4{0.f, 0.f, 0.f, 0.f});
          });
          v.screenBoxActive = false;
        }
        continue;
      }
      const float cropX = minPx, cropY = minPy;
      const uint32_t cropW = (uint32_t)std::max(1.f, maxPx - minPx);
      const uint32_t cropH = (uint32_t)std::max(1.f, maxPy - minPy);
      const uint32_t wantW =
          (cropW <= v.allocW && v.allocW <= cropW + 256u && v.allocW <= vp.width)
              ? v.allocW
              : quant_up(cropW, vp.width);
      const uint32_t wantH =
          (cropH <= v.allocH && v.allocH <= cropH + 256u && v.allocH <= vp.height)
              ? v.allocH
              : quant_up(cropH, vp.height);

      // For ThorVG Lottie, screen-space homography requires all quad corners in
      // front of the camera near plane; otherwise fall back to projected-res
      // local rendering cleanly.
      const bool lottieCanScreen =
          v.kind != VectorScene::Kind::Lottie || minW > 0.05f;

      if (lottieCanScreen) {
        const mat4f clipToCrop(
            float4{0.5f * vpW, 0.f, 0.f, 0.f},
            float4{0.f, -0.5f * vpH, 0.f, 0.f}, float4{0.f, 0.f, 1.f, 0.f},
            float4{0.5f * vpW - cropX, 0.5f * vpH - cropY, 0.f, 1.f});
        mat4f total = clipToCrop * mvp * vec_to_model_matrix(v);
        // Normalize the projective matrix so w == 1 at the shape center (or
        // origin). Both Skia Graphite's stroke/curve scale estimator and
        // ThorVG's CPU bounds/transform math expect normalized homogeneous
        // matrices (e33 == 1 for affine/flat planes).
        const float wCenter =
            total[0][3] * (0.5f * v.logicalW) +
            total[1][3] * (0.5f * v.logicalH) + total[3][3];
        const float wNorm =
            std::fabs(wCenter) > 1e-5f ? wCenter : total[3][3];
        if (std::fabs(wNorm) > 1e-6f) total = total * (1.f / wNorm);
        if (std::fabs(total[0][3]) < 1e-6f && std::fabs(total[1][3]) < 1e-6f) {
          total[0][3] = 0.f;
          total[1][3] = 0.f;
          total[3][3] = 1.f;
        }

        uint64_t h = fnv1a64(&v.contentVersion, sizeof(v.contentVersion));
        h = fnv1a64(&wantW, sizeof(wantW), h);
        h = fnv1a64(&wantH, sizeof(wantH), h);
        h = fnv1a64(&cropW, sizeof(cropW), h);
        h = fnv1a64(&cropH, sizeof(cropH), h);
        h = fnv1a64(&total, sizeof(total), h);

        const bool needDraw =
            (h != v.lastRenderHash || !d->target || v.allocW != wantW ||
             v.allocH != wantH || v.allocMips != 1);

        if (needDraw) {
          if (!ensure_backing_texture(s, d, v, wantW, wantH, false)) continue;
          if (v.kind == VectorScene::Kind::Lottie) {
            if (d->canvas && v.lottiePaint) {
              if (d->canvas->target((void*)s.dawn_device(),
                                    (void*)s.dawn_instance(), d->target, wantW,
                                    wantH, tvg::ColorSpace::ABGR8888S,
                                    1) == tvg::Result::Success) {
                // Apply normalized 3x3 projective homography from z=0 plane.
                const tvg::Matrix hom{total[0][0], total[1][0], total[3][0],
                                      total[0][1], total[1][1], total[3][1],
                                      total[0][3], total[1][3], total[3][3]};
                v.lottiePaint->size(v.lottieSrcW, v.lottieSrcH);
                v.lottiePaint->transform(hom);
                d->canvas->viewport(0, 0, (int32_t)cropW, (int32_t)cropH);
                d->canvas->update();
                d->canvas->draw(true);
                d->canvas->sync();
              }
            }
          } else if (skia) {
            if (!skiaBatched) {
              skia->begin_batch();
              skiaBatched = true;
            }
            // Embed the exact 2D-plane projective transform (z' = z) so SkM44
            // is always invertible for shaders/gradients and never clips Z.
            const SkM44 m44(total[0][0], total[1][0], 0.f, total[3][0],
                            total[0][1], total[1][1], 0.f, total[3][1],
                            0.f,         0.f,         1.f, 0.f,
                            total[0][3], total[1][3], 0.f, total[3][3]);
            skia->draw(d->target, [&](SkCanvas& c) {
              c.clear(SK_ColorTRANSPARENT);
              c.save();
              c.clipRect(SkRect::MakeWH((float)cropW, (float)cropH));
              c.concat(m44);
              if (v.kind == VectorScene::Kind::Svg && v.svgDom) {
                if (v.ground.x >= 0.f) {
                  SkPaint bg;
                  bg.setColor4f({std::clamp(v.ground.x, 0.f, 1.f),
                                 std::clamp(v.ground.y, 0.f, 1.f),
                                 std::clamp(v.ground.z, 0.f, 1.f), 1.f});
                  c.drawRect(SkRect::MakeWH(v.logicalW, v.logicalH), bg);
                }
                v.svgDom->render(&c);
              } else if (v.kind == VectorScene::Kind::MidiRoll) {
                draw_midi_roll_scene(c, v);
              } else {
                draw_vector_path_scene(c, v);
              }
              c.restore();
            });
          }
          v.lastRenderHash = h;
        }

        const float4 sb{cropX / vpW, cropY / vpH, vpW / (float)v.allocW,
                        vpH / (float)v.allocH};
        for_each_sheet_material(s, d, [&](filament::MaterialInstance* mi) {
          mi->setParameter("screenBox", sb);
          mi->setParameter("screenEye", viewProj);
        });
        v.screenBoxActive = true;
        continue;
      }
    }

    // Dynamic projected-resolution local texture mode (split text, copies > 1,
    // bevelled layers, or near-plane-crossing Lottie).
    if (v.screenBoxActive) {
      for_each_sheet_material(s, d, [](filament::MaterialInstance* mi) {
        mi->setParameter("screenBox", float4{0.f, 0.f, 0.f, 0.f});
      });
      v.screenBoxActive = false;
    }
    float maxProjW = 0.f, maxProjH = 0.f;
    for (const mat4f& wld : worlds) {
      const mat4f mvp = viewProj * wld;
      float x0, y0, x1, y1, mw;
      if (project_quad_crop(mvp, d->sheet->pos, vpW, vpH, x0, y0, x1, y1, mw)) {
        maxProjW = std::max(maxProjW, x1 - x0);
        maxProjH = std::max(maxProjH, y1 - y0);
      }
    }
    if (maxProjW <= 0.f || maxProjH <= 0.f) continue;
    const float qW = std::max(v.quadMaxX - v.quadMinX, 1e-6f);
    const float qH = std::max(v.quadMaxY - v.quadMinY, 1e-6f);
    const float aspect = qW / qH;
    const float desiredH = std::clamp(
        std::max(maxProjH, maxProjW / std::max(aspect, 1e-3f)), 64.f,
        (float)kMaxLocalDim);
    const float desiredW = std::clamp(desiredH * aspect, 64.f, (float)kMaxLocalDim);
    const uint32_t reqW =
        std::clamp((uint32_t)std::ceil(desiredW), 64u, kMaxLocalDim);
    const uint32_t reqH =
        std::clamp((uint32_t)std::ceil(desiredH), 64u, kMaxLocalDim);
    uint32_t wantW = v.allocW, wantH = v.allocH;
    if (!d->target || v.allocW == 0 || v.allocH == 0 ||
        (v.lastRenderHash == 0 && !v.fx.bevel)) {
      wantW = quant_up(reqW, kMaxLocalDim);
      wantH = quant_up(reqH, kMaxLocalDim);
      v.localShrinkFrames = 0;
    } else if (reqW > v.allocW || reqH > v.allocH) {
      // Grow with headroom to prevent per-frame texture thrashing while zooming.
      wantW = reqW > v.allocW
                  ? quant_up(std::min(kMaxLocalDim, reqW + 128u), kMaxLocalDim)
                  : v.allocW;
      wantH = reqH > v.allocH
                  ? quant_up(std::min(kMaxLocalDim, reqH + 128u), kMaxLocalDim)
                  : v.allocH;
      v.localShrinkFrames = 0;
    } else if (v.allocW <= reqW + 256u && v.allocH <= reqH + 256u) {
      v.localShrinkFrames = 0;
    } else {
      // Debounce shrinkage over consecutive frames before reallocating smaller.
      constexpr uint32_t kShrinkDebounceFrames = 30u;
      if (++v.localShrinkFrames >= kShrinkDebounceFrames) {
        wantW = quant_up(reqW, kMaxLocalDim);
        wantH = quant_up(reqH, kMaxLocalDim);
        v.localShrinkFrames = 0;
      }
    }

    uint64_t h = fnv1a64(&v.contentVersion, sizeof(v.contentVersion));
    h = fnv1a64(&wantW, sizeof(wantW), h);
    h = fnv1a64(&wantH, sizeof(wantH), h);
    h = fnv1a64(&v.quadMinX, sizeof(v.quadMinX), h);
    h = fnv1a64(&v.quadMinY, sizeof(v.quadMinY), h);
    h = fnv1a64(&v.quadMaxX, sizeof(v.quadMaxX), h);
    h = fnv1a64(&v.quadMaxY, sizeof(v.quadMaxY), h);
    if (h == v.lastRenderHash && d->target && v.allocW == wantW &&
        v.allocH == wantH)
      continue;

    if (!ensure_backing_texture(s, d, v, wantW, wantH, true)) continue;
    if (v.kind == VectorScene::Kind::Lottie) {
      if (d->canvas && v.lottiePaint) {
        if (d->canvas->target((void*)s.dawn_device(), (void*)s.dawn_instance(),
                              d->target, wantW, wantH,
                              tvg::ColorSpace::ABGR8888S,
                              1) == tvg::Result::Success) {
          v.lottiePaint->transform(tvg::Matrix{1, 0, 0, 0, 1, 0, 0, 0, 1});
          v.lottiePaint->size((float)wantW, (float)wantH);
          d->canvas->viewport(0, 0, (int32_t)wantW, (int32_t)wantH);
          d->canvas->update();
          d->canvas->draw(true);
          d->canvas->sync();
        }
      }
    } else if (skia) {
      if (!skiaBatched) {
        skia->begin_batch();
        skiaBatched = true;
      }
      skia->draw(d->target, [&](SkCanvas& c) {
        c.clear(SK_ColorTRANSPARENT);
        c.scale((float)wantW / qW, (float)wantH / qH);
        c.translate(-v.quadMinX, -v.quadMinY);
        if (v.kind == VectorScene::Kind::Svg && v.svgDom) {
          v.svgDom->render(&c);
        } else if (v.kind == VectorScene::Kind::MidiRoll) {
          draw_midi_roll_scene(c, v);
        } else {
          draw_vector_path_scene(c, v);
        }
      });
    }
    if (v.allocMips > 1) needMips.push_back(d);
    v.lastRenderHash = h;
  }

  // Submit batched Skia draws before regenerating mipmaps so mips read current pixels.
  if (skiaBatched && skia) skia->end_batch();
  for (Canvas2D* d : needMips) canvas_refresh_mips(s, d);
}

float vector_svg_aspect(const char* file) {
  if (!file || !*file) return 0.f;
  std::ifstream in(file, std::ios::binary);
  if (!in) return 0.f;
  std::string text((std::istreambuf_iterator<char>(in)), {});
  if (text.empty()) return 0.f;
  SkMemoryStream stream(text.data(), text.size(), false);
  auto dom = SkSVGDOM::Builder()
                 .setTextShapingFactory(SkShapers::Primitive::Factory())
                 .make(stream);
  if (!dom) return 0.f;
  const SkSize sz = measure_svg_dom(*dom);
  return sz.height() > 0.f ? sz.width() / sz.height() : 0.f;
}

}  // namespace motolii
