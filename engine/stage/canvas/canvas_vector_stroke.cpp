// Skia path building, gradient ramps, stroke stacks, arrowheads, and exact
// curve hit-testing for continuous vector layers.
#include "stage/canvas/canvas_vector_internal.h"

#include <include/core/SkCanvas.h>
#include <include/core/SkColor.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPath.h>
#include <include/core/SkPathBuilder.h>
#include <include/core/SkPathEffect.h>
#include <include/core/SkPathUtils.h>
#include <include/core/SkRRect.h>
#include <include/core/SkSamplingOptions.h>
#include <include/core/SkStrokeRec.h>
#include <include/effects/SkDashPathEffect.h>
#include <include/effects/SkGradient.h>
#include <include/effects/SkTrimPathEffect.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <optional>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "community/absent_motion/absent_motion.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

using filament::math::float3;
using filament::math::float4;

namespace {

SkColor4f clamped_color(float r, float g, float b, float a = 1.f) {
  return {std::clamp(r, 0.f, 1.f), std::clamp(g, 0.f, 1.f),
          std::clamp(b, 0.f, 1.f), std::clamp(a, 0.f, 1.f)};
}
SkColor4f clamped_color(float3 c) { return clamped_color(c.x, c.y, c.z); }
SkColor4f clamped_color(float4 c) { return clamped_color(c.x, c.y, c.z, c.w); }

template <typename... Ts>
void mix_vals(uint64_t& h, const Ts&... vs) {
  (fnv1a64_mix(h, &vs, sizeof(vs)), ...);
}

// OKLab / HSV / Constant ramp expansion matching canvas_ramp.cpp.
float3 vec_oklab(float3 c) {
  const float3 lin = canvas_srgb_to_linear(c);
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
  return canvas_linear_to_srgb({
      std::clamp(4.0767416621f * L - 3.3077115913f * M + 0.2309699292f * S, 0.f, 1.f),
      std::clamp(-1.2684380046f * L + 2.6097574011f * M - 0.3413193965f * S, 0.f, 1.f),
      std::clamp(-0.0041960863f * L - 0.7034186147f * M + 1.7076147010f * S, 0.f, 1.f)});
}

float3 vec_hsv(float3 c) {
  const float mx = std::max({c.x, c.y, c.z}), mn = std::min({c.x, c.y, c.z}),
              d = mx - mn;
  const float h = d <= 0.f  ? 0.f
                  : mx == c.x ? std::fmod((c.y - c.z) / d, 6.f)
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
    if (blend != 1) dh += dh > 180.f ? -360.f : (dh < -180.f ? 360.f : 0.f);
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

sk_sp<SkShader> sk_ramp_cached(VectorScene::CachedShader& slot,
                               const std::vector<float4>& given,
                               const std::vector<float>& givenAt,
                               const VectorScene& v, float ox, float oy,
                               float w, float h) {
  if (given.size() < 2) return nullptr;
  const Canvas2DFx& fx = v.fx;
  uint64_t kh = kFnv1aOffset;
  const size_t nr = given.size(), na = givenAt.size();
  mix_vals(kh, w, h, ox, oy, fx.radial, fx.rampAngle, fx.rampScale, fx.spread,
           fx.rampBlend, nr);
  if (nr) fnv1a64_mix(kh, given.data(), nr * sizeof(float4));
  mix_vals(kh, na);
  if (na) fnv1a64_mix(kh, givenAt.data(), na * sizeof(float));
  if (!kh) kh = 1ull;
  if (slot.key == kh && slot.shader) return slot.shader;

  std::vector<float4> ramp = given;
  std::vector<float> at = givenAt;
  expand_ramp(ramp, at, fx.rampBlend);
  std::vector<SkColor4f> cols;
  std::vector<float> pos;
  cols.reserve(ramp.size());
  pos.reserve(ramp.size());
  for (size_t i = 0; i < ramp.size(); ++i) {
    cols.push_back(clamped_color(ramp[i]));
    pos.push_back(at.size() == ramp.size()
                      ? at[i]
                      : (float)i / (float)(ramp.size() - 1));
  }
  const SkTileMode tile = fx.spread == 1   ? SkTileMode::kMirror
                          : fx.spread == 2 ? SkTileMode::kRepeat
                                           : SkTileMode::kClamp;
  const SkGradient grad(SkGradient::Colors(cols, pos, tile), {});
  const float cx = ox + 0.5f * w, cy = oy + 0.5f * h;
  const float k = std::max(fx.rampScale, 0.01f);
  if (fx.radial) {
    slot.shader = SkShaders::RadialGradient(
        {cx, cy}, std::max(1e-3f, 0.5f * std::hypot(w, h) * k), grad);
  } else {
    const float a = fx.rampAngle * TAU / 360.f;
    const float dx = std::sin(a), dy = std::cos(a);
    const float reach = std::max(
        1e-3f, (0.5f * std::fabs(w * dx) + 0.5f * std::fabs(h * dy)) * k);
    const SkPoint pts[2] = {{cx - dx * reach, cy - dy * reach},
                            {cx + dx * reach, cy + dy * reach}};
    slot.shader = SkShaders::LinearGradient(pts, grad);
  }
  slot.key = slot.shader ? kh : 0ull;
  return slot.shader;
}

void set_paint_fill(SkPaint& p, float3 rgb, const std::vector<float4>& ramp,
                    const std::vector<float>& rampAt, const VectorScene& v,
                    float ox, float oy, float w, float h,
                    VectorScene::CachedShader& slot) {
  if (ramp.size() > 1)
    p.setShader(sk_ramp_cached(slot, ramp, rampAt, v, ox, oy, w, h));
  else
    p.setColor4f(clamped_color(rgb));
}

SkPaint::Cap sk_cap(int cap, SkPaint::Cap fallback) {
  return cap == (int)tvg::StrokeCap::Butt     ? SkPaint::kButt_Cap
         : cap == (int)tvg::StrokeCap::Round  ? SkPaint::kRound_Cap
         : cap == (int)tvg::StrokeCap::Square ? SkPaint::kSquare_Cap
                                              : fallback;
}

SkPaint::Join sk_join(int join, SkPaint::Join fallback) {
  return join == (int)tvg::StrokeJoin::Miter   ? SkPaint::kMiter_Join
         : join == (int)tvg::StrokeJoin::Round ? SkPaint::kRound_Join
         : join == (int)tvg::StrokeJoin::Bevel ? SkPaint::kBevel_Join
                                               : fallback;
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
  return a < b ? SkTrimPathEffect::Make(a, b, SkTrimPathEffect::Mode::kNormal)
               : SkTrimPathEffect::Make(b, a, SkTrimPathEffect::Mode::kInverted);
}

SkPath apply_trim(const SkPath& path, const sk_sp<SkPathEffect>& trimFx) {
  if (!trimFx) return path;
  SkPathBuilder tb;
  SkStrokeRec rec(SkStrokeRec::kHairline_InitStyle);
  return trimFx->filterPath(&tb, path, &rec) ? tb.detach() : path;
}

SkPaint make_stroke_paint(const StrokeBand& band, sk_sp<SkPathEffect> trimFx,
                          bool antiAlias) {
  SkPaint p;
  if (antiAlias) p.setAntiAlias(true);
  p.setStyle(SkPaint::kStroke_Style);
  p.setStrokeWidth(band.align == 0 ? band.width : 2.f * band.width);
  p.setStrokeCap(sk_cap(band.cap, band.fallbackCap));
  p.setStrokeJoin(sk_join(band.join, band.fallbackJoin));
  p.setStrokeMiter(4.f);
  sk_sp<SkPathEffect> fx = std::move(trimFx);
  if (band.dash > 0.f) {
    const float intervals[2] = {band.dash,
                                band.gap > 0.f ? band.gap : band.dash};
    if (auto dashFx = SkDashPathEffect::Make({intervals, 2}, band.dashFrom))
      fx = fx ? SkPathEffect::MakeCompose(dashFx, fx) : std::move(dashFx);
  }
  if (fx) p.setPathEffect(std::move(fx));
  return p;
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
  SkPaint p = make_stroke_paint(band, trimFx, true);
  set_paint_fill(p, rgb, ramp, rampAt, v, gradOx, gradOy, gradW, gradH,
                 shaderSlot);
  SkPath drawPath = path;
  // Graphite inflates kStroke_Style under perspective CTM; expand locally to fill.
  if (c.getTotalMatrix().hasPerspective()) {
    SkPathBuilder filled;
    if (skpathutils::FillPathWithPaint(path, p, &filled)) {
      drawPath = filled.detach();
      p.setStyle(SkPaint::kFill_Style);
      p.setPathEffect(nullptr);
    }
  }
  if (band.align == 0) {
    c.drawPath(drawPath, p);
  } else {
    c.save();
    c.clipPath(path,
               band.align < 0 ? SkClipOp::kIntersect : SkClipOp::kDifference,
               true);
    c.drawPath(drawPath, p);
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
        const SkPath sp = vector_detail::build_sk_path(
            hc.data(), (uint32_t)hc.size(), hpPts.data(),
            (uint32_t)hpPts.size(), false);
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
        add_quad(pb, pt(0.35f, -0.35f), pt(0.35f, 0.35f),
                 pt(-0.35f, 0.35f), pt(-0.35f, -0.35f));
        break;
      case 3: {
        const float w = 0.5f * primaryW / l;
        add_quad(pb, pt(0.5f, w), pt(0.5f, -w),
                 pt(-0.4f, -0.45f - w), pt(-0.4f, -0.45f + w));
        add_quad(pb, pt(0.5f, -w), pt(0.5f, w),
                 pt(-0.4f, 0.45f + w), pt(-0.4f, 0.45f - w));
        break;
      }
      case 4: {
        const float w = 0.5f * primaryW / l;
        add_quad(pb, pt(w, -0.45f), pt(w, 0.45f),
                 pt(-w, 0.45f), pt(-w, -0.45f));
        break;
      }
      default:
        pb.moveTo(pt(0.5f, 0.f)).lineTo(pt(-0.5f, 0.4f))
            .lineTo(pt(-0.5f, -0.4f)).close();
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
  set_paint_fill(hp, rgb, ramp, rampAt, v, gradOx, gradOy, gradW, gradH,
                 shaderSlot);
  for_each_arrowhead_path(v, primaryW, [&](const SkPath& sp) {
    c.drawPath(sp, hp);
    return true;
  });
}

}  // namespace

namespace vector_detail {

SkPath build_sk_path(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt, bool evenOdd) {
  SkPathBuilder pb(evenOdd ? SkPathFillType::kEvenOdd
                           : SkPathFillType::kWinding);
  uint32_t pi = 0;
  for (uint32_t ci = 0; ci < cmdsCnt; ++ci) {
    switch (cmds[ci]) {
      case tvg::PathCommand::MoveTo:
        if (pi < ptsCnt) pb.moveTo(pts[pi].x, pts[pi].y), ++pi;
        break;
      case tvg::PathCommand::LineTo:
        if (pi < ptsCnt) pb.lineTo(pts[pi].x, pts[pi].y), ++pi;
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
    st.primary = {0u, true, primaryW, primaryAlign, v.fx.cap, v.fx.join,
                  v.openLine ? defCap : SkPaint::kButt_Cap, defJoin,
                  v.fx.dash * v.strokeScale, v.fx.gap * v.strokeScale,
                  v.fx.dashFrom * v.strokeScale};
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
  float widerOut = baseOut, widerIn = baseIn;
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
    const StrokeBand band{i, false, drawW, rim.align, rim.cap, rim.join,
                          SkPaint::kButt_Cap, SkPaint::kMiter_Join,
                          rim.dash * v.strokeScale, rim.gap * v.strokeScale,
                          rim.dashFrom * v.strokeScale};
    (rim.align > 0 ? st.behind : st.ahead).push_back(band);
  }
  st.maxReachOut = st.maxStrokeOut;
  if (v.fx.heads && primaryW > 0.f) {
    st.maxReachOut = std::max(
        st.maxReachOut,
        (0.65f * std::max(1.f, v.fx.headSize) + 0.5f) * primaryW);
  }
  return st;
}

void compute_stroke_reach(const VectorScene& v, float& maxOut, bool& hasMiter,
                          float* strokeVisualOut) {
  const StrokeStack strokes = compute_stroke_stack(v);
  maxOut = strokes.maxReachOut;
  hasMiter = strokes.hasMiter;
  if (strokeVisualOut) *strokeVisualOut = strokes.maxStrokeOut;
}

void draw_vector_path_scene(SkCanvas& c, const VectorScene& v) {
  if (v.ground.x >= 0.f) {
    SkPaint bg;
    bg.setColor4f(clamped_color(v.ground));
    c.drawRect(SkRect::MakeWH(v.logicalW, v.logicalH), bg);
  }
  if (v.isNull || (v.path.isEmpty() && v.textColorLayers.empty() &&
                   v.textSvgGlyphs.empty()))
    return;

  // 0. Non-destructive auto-sizing text backdrop (block or per-line).
  if (!v.textBgRects.empty() && v.textBgColor[3] > 0.f) {
    SkPaint bp;
    bp.setAntiAlias(true);
    bp.setStyle(SkPaint::kFill_Style);
    bp.setColor4f(clamped_color(v.textBgColor[0], v.textBgColor[1],
                                v.textBgColor[2], v.textBgColor[3]));
    for (const auto& r : v.textBgRects) {
      const SkRect rect = SkRect::MakeXYWH(r[0], r[1], r[2], r[3]);
      if (r[4] > 0.5f)
        c.drawRRect(SkRRect::MakeRectXY(rect, r[4], r[4]), bp);
      else
        c.drawRect(rect, bp);
    }
  }

  bool trimEmpty = false;
  sk_sp<SkPathEffect> trimFx = sk_trim_effect(v.trim, trimEmpty);
  if (trimEmpty) return;

  const float gx = v.hasCustomGradBox ? v.gradOx : 0.f,
              gy = v.hasCustomGradBox ? v.gradOy : 0.f;
  const float gw = v.hasCustomGradBox ? v.gradW : v.logicalW,
              gh = v.hasCustomGradBox ? v.gradH : v.logicalH;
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

  // 2. Fill (openLine has no fill; media / text color ranges / ramp / solid).
  if (!v.openLine && !v.hollow) {
    if (v.mediaImage) {
      const float iw = (float)v.mediaImage->width(),
                  ih = (float)v.mediaImage->height();
      if (iw > 0.f && ih > 0.f) {
        const float k = std::max(v.logicalW / iw, v.logicalH / ih);
        const SkRect dst = SkRect::MakeXYWH(0.5f * (v.logicalW - iw * k),
                                            0.5f * (v.logicalH - ih * k),
                                            iw * k, ih * k);
        SkPaint mp;
        mp.setAntiAlias(true);
        c.save();
        c.clipPath(apply_trim(v.path, trimFx), SkClipOp::kIntersect, true);
        c.drawImageRect(v.mediaImage, dst,
                        SkSamplingOptions(SkFilterMode::kLinear,
                                          SkMipmapMode::kLinear),
                        &mp);
        c.restore();
      }
    } else if (!v.textColors.empty()) {
      c.save();
      c.clipPath(apply_trim(v.path, trimFx), SkClipOp::kIntersect, true);
      SkPaint gp;
      gp.setAntiAlias(true);
      set_paint_fill(gp, v.fillRgb, v.fx.ramp, v.fx.rampAt, v, 0.f, 0.f,
                     v.logicalW, v.logicalH, v.fillShaderCache);
      SkRect fillRect = SkRect::MakeWH(v.logicalW, v.logicalH);
      fillRect.join(v.path.getBounds());
      c.drawRect(fillRect, gp);
      for (const auto& rc : v.textColors) {
        SkPaint rp;
        rp.setAntiAlias(true);
        rp.setColor4f(clamped_color(rc[4], rc[5], rc[6], rc[7]));
        c.drawRect(
            SkRect::MakeXYWH(rc[0] + v.textDx, rc[1] + v.textDy, rc[2], rc[3]),
            rp);
      }
      c.restore();
    } else {
      SkPaint fp;
      fp.setAntiAlias(true);
      fp.setStyle(SkPaint::kFill_Style);
      set_paint_fill(fp, v.fillRgb, v.fx.ramp, v.fx.rampAt, v, gx, gy, gw, gh,
                     v.fillShaderCache);
      if (trimFx) fp.setPathEffect(trimFx);
      c.drawPath(v.path, fp);
    }

    // COLRv0/v1 color-font layers and OpenType `SVG ` table glyphs.
    for (const auto& cl : v.textColorLayers) {
      SkPaint cp;
      cp.setAntiAlias(true);
      cp.setStyle(SkPaint::kFill_Style);
      cp.setColor4f(
          clamped_color(cl.rgba[0], cl.rgba[1], cl.rgba[2], cl.rgba[3]));
      if (cl.paintKind != 0 && cl.stops.size() >= 2) {
        std::vector<SkColor4f> cols;
        std::vector<float> pos;
        cols.reserve(cl.stops.size());
        pos.reserve(cl.stops.size());
        for (const auto& st : cl.stops) {
          float p = std::isfinite(st[0]) ? std::clamp(st[0], 0.f, 1.f) : 0.f;
          if (!pos.empty() && p < pos.back()) p = pos.back();
          pos.push_back(p);
          cols.push_back(clamped_color(st[1], st[2], st[3], st[4]));
        }
        const SkTileMode tile = cl.extend == 1   ? SkTileMode::kRepeat
                                : cl.extend == 2 ? SkTileMode::kMirror
                                                 : SkTileMode::kClamp;
        const SkGradient grad(SkGradient::Colors(cols, pos, tile), {});
        sk_sp<SkShader> sh;
        if (cl.paintKind == 1) {
          const SkPoint pts[2] = {{cl.gradCoords[0], cl.gradCoords[1]},
                                  {cl.gradCoords[2], cl.gradCoords[3]}};
          sh = SkShaders::LinearGradient(pts, grad);
        } else if (cl.paintKind == 2) {
          sh = SkShaders::TwoPointConicalGradient(
              {cl.gradCoords[0], cl.gradCoords[1]}, cl.gradCoords[2],
              {cl.gradCoords[3], cl.gradCoords[4]}, cl.gradCoords[5], grad);
        }
        if (sh) cp.setShader(std::move(sh));
      }
      c.drawPath(cl.path, cp);
    }
    for (const auto& sg : v.textSvgGlyphs) {
      if (!sg.dom) continue;
      c.save();
      c.translate(sg.x, sg.y);
      c.scale(sg.scale, sg.scale);
      sg.dom->render(&c);
      c.restore();
    }
  }

  // 3. Primary stroke (or openLine stroke) and open-end arrowheads.
  if (v.openLine || strokes.primaryW > 0.f) {
    const bool useEdge = !v.openLine || (v.fx.hasEdge && v.livePrimaryW > 0.f);
    const float3 rgb = useEdge ? v.edgeRgba.xyz : v.fillRgb;
    const auto& ramp = useEdge ? v.fx.edgeRamp : v.fx.ramp;
    const auto& rampAt = useEdge ? v.fx.edgeRampAt : v.fx.rampAt;
    const float ox = v.openLine ? 0.f : gx, oy = v.openLine ? 0.f : gy;
    const float sw = v.openLine ? v.logicalW : gw;
    const float sh = v.openLine ? v.logicalH : gh;
    draw_stroke_aligned(c, v.path, strokes.primary, rgb, ramp, rampAt, v,
                        trimFx, ox, oy, sw, sh, v.edgeShaderCache);
    if (v.fx.heads)
      draw_arrowheads(c, v, strokes.primaryW, rgb, ramp, rampAt, ox, oy, sw, sh,
                      v.edgeShaderCache);
  }

  // 4. Inside / center rims on top (widest first).
  for (auto it = strokes.ahead.rbegin(); it != strokes.ahead.rend(); ++it)
    draw_rim(*it);
}

}  // namespace vector_detail

bool vector_hit_test(const Canvas2D* d, float localX, float localY,
                     float slopLocal, bool& exact, float& dist2Local) {
  exact = false;
  dist2Local = 1e30f;
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Path)
    return false;
  const VectorScene& v = *d->vector;
  const bool hasExtraText = !v.textColorLayers.empty() ||
                            !v.textSvgGlyphs.empty() || !v.textBgRects.empty();
  if (v.isNull || (v.path.isEmpty() && !hasExtraText) || v.sheetHigh <= 0.f ||
      v.logicalH <= 0.f)
    return true;
  bool trimEmpty = false;
  sk_sp<SkPathEffect> trimFx = sk_trim_effect(v.trim, trimEmpty);
  if (trimEmpty) return true;

  const auto hit = [&]() {
    exact = true;
    dist2Local = 0.f;
    return true;
  };
  const float scale = v.logicalH / v.sheetHigh;
  const float px = 0.5f * v.logicalW + localX * scale;
  const float py = 0.5f * v.logicalH - localY * scale;
  const float slop = std::max(0.f, slopLocal * scale);

  // Backdrop boxes, COLR layers, and SVG glyphs remain clickable without outline path.
  if (v.textBgColor[3] > 0.f)
    for (const auto& br : v.textBgRects)
      if (px >= br[0] - slop && px <= br[0] + br[2] + slop &&
          py >= br[1] - slop && py <= br[1] + br[3] + slop)
        return hit();
  for (const auto& cl : v.textColorLayers)
    if (cl.path.contains(px, py)) return hit();
  for (const auto& sg : v.textSvgGlyphs)
    if (sg.size > 0.f && px >= sg.x - slop && px <= sg.x + sg.size + slop &&
        py >= sg.y - sg.size - slop && py <= sg.y + 0.25f * sg.size + slop)
      return hit();
  if (v.path.isEmpty()) return true;

  const StrokeStack strokes = vector_detail::compute_stroke_stack(v);
  const float reach =
      strokes.maxReachOut * (strokes.hasMiter ? 4.f : 1.f) + slop + 2.f;
  const SkRect bounds = v.path.getBounds().makeOutset(reach, reach);
  if (px < bounds.fLeft || px > bounds.fRight || py < bounds.fTop ||
      py > bounds.fBottom)
    return true;

  const SkPath active = apply_trim(v.path, trimFx);
  if (active.isEmpty()) return true;

  const bool insideFill = !v.openLine && active.contains(px, py);
  if (!v.openLine && !v.hollow && insideFill) return hit();

  const auto hits_stroke = [&](const StrokeBand& band) -> bool {
    if (band.width <= 0.f || (band.align < 0 && !insideFill) ||
        (band.align > 0 && insideFill))
      return false;
    SkPathBuilder sb;
    return skpathutils::FillPathWithPaint(
               active, make_stroke_paint(band, nullptr, false), &sb) &&
           sb.detach().contains(px, py);
  };

  if (strokes.primaryW > 0.f && hits_stroke(strokes.primary)) return hit();
  if (v.fx.heads && strokes.primaryW > 0.f) {
    bool hitHead = false;
    for_each_arrowhead_path(v, strokes.primaryW, [&](const SkPath& hp) {
      if (hp.contains(px, py)) {
        hitHead = true;
        return false;
      }
      return true;
    });
    if (hitHead) return hit();
  }
  for (const auto* list : {&strokes.behind, &strokes.ahead})
    for (const StrokeBand& band : *list)
      if (hits_stroke(band)) return hit();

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
      best2 = std::min(best2, dx * dx + dy * dy);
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
              return (p[0] * (u * u) + p[1] * (2.f * w * u * t) +
                      p[2] * (t * t)) *
                     (denom > 1e-12f ? 1.f / denom : 1.f);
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
  if (const float pathBest2 = measure_path_dist2(active);
      std::isfinite(pathBest2))
    minDist = std::max(0.f, std::sqrt(pathBest2) - strokes.maxStrokeOut);
  if (v.fx.heads && strokes.primaryW > 0.f) {
    for_each_arrowhead_path(v, strokes.primaryW, [&](const SkPath& hp) {
      if (const float headBest2 = measure_path_dist2(hp);
          std::isfinite(headBest2))
        minDist = std::min(minDist, std::sqrt(headBest2));
      return true;
    });
  }
  if (std::isfinite(minDist) && minDist <= slop) {
    const float dLocal = minDist / scale;
    dist2Local = dLocal * dLocal;
  }
  return true;
}

}  // namespace motolii
