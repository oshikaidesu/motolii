// thorvg_path_operators.cpp: After Effects path operators (round corners,
// pucker & bloat, zig zag, offset paths) using ThorVG's Lottie modifiers.
// Kept separate from other canvas sources because ThorVG's internal headers
// declare names that clash with ours.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <utility>
#include <vector>

#include "stage/canvas/path_operations.h"
#include "tvgLottieModifier.h"

namespace motolii {

// Appends the path to `into` using cubic curves only, as an After Effects path
// does. A line becomes a straight cubic and a closed path ends back at its
// start. These are the only forms the operators understand.
// `sharp` places the handles of a line on its end points
// writes them. Round corners look for that, and pucker & bloat bend from it.
// When false, the handles are spaced evenly along the line, which a zig zag
// needs for its ridges.
// `fine` is the longest piece allowed. Each line and curve is cut into pieces
// no longer than `fine`, so that an operator that bends the path later has
// points along its whole length. A `fine` of 0 leaves everything whole. A
// negative `fine` cuts only the curves and keeps straight lines whole, because
// nothing bends them and a curve only needs to look round.
static void curves(RenderPath& into, const PathCommand* cmds, uint32_t cmdsCnt,
                   const Point* pts, uint32_t ptsCnt, bool sharp, float fine) {
  if (!cmds || !pts || cmdsCnt == 0 || ptsCnt == 0) return;
  Point start{}, at{};
  const bool linesWhole = fine < 0.f;
  fine = std::fabs(fine);
  // Number of pieces a stretch of length `along` is cut into. The count is
  // limited to 1024 and is 1 when the length is not finite. Without these
  // limits, a shape moved very far away or a `fine` near zero once asked for
  // more pieces than memory could hold.
  const auto cut = [&](float along) {
    return fine > 0.f && std::isfinite(along)
               ? (int)std::min(1024.f, std::max(1.f, std::ceil(along / fine)))
               : 1;
  };
  const auto line = [&](const Point& to) {
    const Point from = at;
    const int pieces = linesWhole ? 1 : cut(length(to - from));
    for (int k = 1; k <= pieces; ++k) {
      const Point a = from + (to - from) * ((float)(k - 1) / (float)pieces),
                  b = from + (to - from) * ((float)k / (float)pieces);
      if (sharp)
        into.cubicTo(a, b, b);
      else
        into.cubicTo(a + (b - a) * (1.f / 3.f), a + (b - a) * (2.f / 3.f), b);
    }
  };
  const auto curve = [&](const Point& c1, const Point& c2, const Point& to) {
    const Point c0 = at;
    // When nothing bends the curve later, the piece count follows Wang's
    // formula for the flatness of a cubic, with a tolerance of 1/32 of `fine`.
    // A nearly straight curve stays whole and a round one is cut enough to look
    // round. When something bends the curve later, the count follows its length
    // so that the bending operator has points along it.
    const Point dd1 = c0 - c1 * 2.f + c2, dd2 = c1 - c2 * 2.f + to;
    const float bendsBy = std::max(length(dd1), length(dd2));
    const int pieces =
        linesWhole ? (int)std::clamp(
                         std::ceil(std::sqrt(0.75f * bendsBy / (fine / 32.f))),
                         1.f, 1024.f)
                   : cut(length(c1 - c0) + length(c2 - c1) + length(to - c2));
    if (pieces == 1) return into.cubicTo(c1, c2, to);
    const auto on =
        [&](float t) {  // Returns the point at t and the tangent there.
          const float u = 1.f - t;
          return std::pair<Point, Point>{
              c0 * (u * u * u) + c1 * (3.f * u * u * t) +
                  c2 * (3.f * u * t * t) + to * (t * t * t),
              (c1 - c0) * (3.f * u * u) + (c2 - c1) * (6.f * u * t) +
                  (to - c2) * (3.f * t * t)};
        };
    const float invPieces = 1.f / (float)pieces;
    auto [a, da] = on(0.f);
    float t0 = 0.f;
    for (int k = 1; k <= pieces; ++k) {
      const float t1 = (float)k * invPieces;
      const float d = (t1 - t0) / 3.f;
      const auto [b, db] = on(t1);
      into.cubicTo(a + da * d, b - db * d, b);
      a = b, da = db, t0 = t1;
    }
  };
  for (uint32_t c = 0, p = 0; c < cmdsCnt; ++c) switch (cmds[c]) {
      case PathCommand::MoveTo:
        if (p >= ptsCnt) return;
        into.moveTo(start = at = pts[p++]);
        break;
      case PathCommand::LineTo:
        if (p >= ptsCnt) return;
        line(pts[p]), at = pts[p++];
        break;
      case PathCommand::CubicTo:
        if (p + 2 >= ptsCnt) return;
        curve(pts[p], pts[p + 1], pts[p + 2]), at = pts[p + 2], p += 3;
        break;
      case PathCommand::Close:
        if (!tvg::zero(at - start)) line(start);
        into.close(), at = start;
        break;
    }
}

// Returns whether every point is a finite number. A point that is not finite,
// which can happen when a shape is pushed far past its parameters, makes
// ThorVG's own measuring loop forever, so such a shape is not drawn.
static bool numbers(const Point* p, uint32_t n) {
  for (uint32_t i = 0; i < n; ++i)
    if (!std::isfinite(p[i].x) || !std::isfinite(p[i].y)) return false;
  return true;
}

bool tvg_bend_one(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                  const tvg::Point* pts, uint32_t ptsCnt, int kind, float a,
                  float b, float c, std::vector<tvg::PathCommand>& outCmds,
                  std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (!cmdsCnt || !numbers(pts, ptsCnt) || !std::isfinite(a + b + c))
    return false;
  LottieModifier* mod = nullptr;
  bool sharp = false;
  switch (kind) {
    case 0:
      if (a <= 0.f) return false;
      mod = new LottieRoundnessModifier(a);
      sharp = true;
      break;
    case 1:
      if (a == 0.f) return false;
      mod = new LottiePuckerBloatModifier(a);
      sharp = true;
      break;
    case 2:
      if (a == 0.f) return false;
      mod = new LottieZigZagModifier(a, (int)std::clamp(b, 0.f, 100.f),
                                     c > 0.5f ? LottieZigZagModifier::Smooth
                                              : LottieZigZagModifier::Corner);
      break;
    case 3:
      if (a == 0.f) return false;
      mod = new LottieOffsetModifier(a);
      break;
    default:
      return false;
  }
  RenderPath in, out;
  curves(in, cmds, cmdsCnt, pts, ptsCnt, sharp, 0.f);
  mod->path(in, out, nullptr);
  delete mod;
  if (!out.cmds.count || !numbers(out.pts.data, out.pts.count)) return false;
  outCmds.assign(out.cmds.data, out.cmds.data + out.cmds.count);
  outPts.assign(out.pts.data, out.pts.data + out.pts.count);
  return true;
}

void tvg_finalize_path(tvg::Shape* shape, const tvg::PathCommand* cmds,
                       uint32_t cmdsCnt, const tvg::Point* pts, uint32_t ptsCnt,
                       float fine) {
  shape->reset();
  if (!cmdsCnt || !numbers(pts, ptsCnt) || !std::isfinite(fine)) return;
  if (fine == 0.f) {
    shape->appendPath(cmds, cmdsCnt, pts, ptsCnt);
    return;
  }
  float along = 0.f;
  for (uint32_t i = 1; i < ptsCnt; ++i) along += length(pts[i] - pts[i - 1]);
  RenderPath cut;
  curves(cut, cmds, cmdsCnt, pts, ptsCnt, false,
         std::copysign(std::max(std::fabs(fine), along / 20000.f), fine));
  if (numbers(cut.pts.data, cut.pts.count))
    shape->appendPath(cut.cmds.data, cut.cmds.count, cut.pts.data,
                      cut.pts.count);
}

}  // namespace motolii
