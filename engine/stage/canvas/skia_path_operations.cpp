// skia_path_operations.cpp: Path operations on 2D shapes, implemented with
// Skia.
// Cavalry draws its shape paths with the same Skia code. The functions here
// provide:
//   - Boolean operations on two paths: union, difference, intersection and
//   exclusion
//     (SkPathOps).
//   - Reading SVG path data (SkParsePath) and editing it like a pen tool:
//   moving points and
//     handles, adding and removing points.
//   - Roughening a path (SkDiscretePathEffect), morphing between two paths,
//   resampling,
//     trimming, placing points along a path, and voxelizing.
//   - Hit testing against a path.
// Editing SVG path data like a pen tool (anchors, handles, adding and removing
// points) is in skia_svg_edit.cpp.
// This file is separate from the rest of the canvas code because Skia's headers
// declare many names that would clash with ours. Only the functions declared in
// path_operations.h are visible to the rest of the engine. Built by skia.sh.
#include <thorvg.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "include/core/SkCanvas.h"
#include "include/core/SkContourMeasure.h"
#include "include/core/SkMatrix.h"
#include "include/core/SkPaint.h"
#include "include/core/SkPath.h"
#include "include/core/SkPathBuilder.h"
#include "include/core/SkRegion.h"
#include "include/core/SkString.h"
#include "include/core/SkStrokeRec.h"
#include "include/core/SkSurface.h"
#include "include/effects/SkDiscretePathEffect.h"
#include "include/effects/SkGradient.h"
#include "include/pathops/SkPathOps.h"
#include "include/utils/SkParsePath.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

static SkPath sk_of(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                    const tvg::Point* pts, uint32_t ptsCnt) {
  SkPathBuilder b;
  if (!cmds || !pts || cmdsCnt == 0 || ptsCnt == 0) return b.detach();
  for (uint32_t c = 0, p = 0; c < cmdsCnt; ++c) switch (cmds[c]) {
      case tvg::PathCommand::MoveTo:
        if (p >= ptsCnt) return b.detach();
        b.moveTo(pts[p].x, pts[p].y), ++p;
        break;
      case tvg::PathCommand::LineTo:
        if (p >= ptsCnt) return b.detach();
        b.lineTo(pts[p].x, pts[p].y), ++p;
        break;
      case tvg::PathCommand::CubicTo:
        if (p + 3 > ptsCnt) return b.detach();
        b.cubicTo(pts[p].x, pts[p].y, pts[p + 1].x, pts[p + 1].y, pts[p + 2].x,
                  pts[p + 2].y),
            p += 3;
        break;
      case tvg::PathCommand::Close:
        b.close();
        break;
    }
  return b.detach();
}

// Appends the Skia path to `cmds` and `pts` as ThorVG commands. ThorVG has only
// cubic curves, so quads and conics are converted to cubics. Returns false if
// nothing was appended.
static bool tvg_of(const SkPath& built, std::vector<tvg::PathCommand>& cmds,
                   std::vector<tvg::Point>& pts) {
  // Appends the quad a, q, e as the cubic with the same shape.
  const auto cubic = [&](SkPoint a, SkPoint q, SkPoint e) {
    cmds.push_back(tvg::PathCommand::CubicTo);
    pts.push_back(
        {a.fX + 2.f / 3.f * (q.fX - a.fX), a.fY + 2.f / 3.f * (q.fY - a.fY)});
    pts.push_back(
        {e.fX + 2.f / 3.f * (q.fX - e.fX), e.fY + 2.f / 3.f * (q.fY - e.fY)});
    pts.push_back({e.fX, e.fY});
  };
  SkPathIter it = built.iter();
  while (const std::optional<SkPathIter::Rec> r = it.next()) {
    const SkSpan<const SkPoint> p = r->fPoints;
    switch (r->fVerb) {
      case SkPathVerb::kMove:
        cmds.push_back(tvg::PathCommand::MoveTo),
            pts.push_back({p[0].fX, p[0].fY});
        break;
      case SkPathVerb::kLine:
        cmds.push_back(tvg::PathCommand::LineTo),
            pts.push_back({p[1].fX, p[1].fY});
        break;
      case SkPathVerb::kQuad:
        cubic(p[0], p[1], p[2]);
        break;
      case SkPathVerb::kConic: {
        SkPoint q[1 + 2 * 8];
        const int n = SkPath::ConvertConicToQuads(p[0], p[1], p[2],
                                                  r->conicWeight(), q, 3);
        for (int i = 0; i < n; ++i) cubic(q[2 * i], q[2 * i + 1], q[2 * i + 2]);
        break;
      }
      case SkPathVerb::kCubic:
        cmds.push_back(tvg::PathCommand::CubicTo);
        for (int i = 1; i < 4; ++i) pts.push_back({p[i].fX, p[i].fY});
        break;
      case SkPathVerb::kClose:
        cmds.push_back(tvg::PathCommand::Close);
        break;
    }
  }
  return !cmds.empty();
}

// Combines path A (ac, ap) with path B (bc, bp) and writes the result to `cmds`
// and `pts`. `op` is an SkPathOp value: 0 is A minus B, 1 is the intersection,
// 2 is the union and 3 is the exclusion (either path but not both). Returns
// false if the result is empty.
bool sk_op(int op, const tvg::PathCommand* ac, uint32_t acn,
           const tvg::Point* ap, uint32_t apn, const tvg::PathCommand* bc,
           uint32_t bcn, const tvg::Point* bp, uint32_t bpn,
           std::vector<tvg::PathCommand>& cmds, std::vector<tvg::Point>& pts) {
  cmds.clear(), pts.clear();
  if (op < 0 || op > (int)kReverseDifference_SkPathOp) return false;
  const SkPath b = sk_of(bc, bcn, bp, bpn);
  // Simplify B first so that overlapping pieces of B become one shape.
  const std::optional<SkPath> one = Simplify(b);
  std::optional<SkPath> built =
      Op(sk_of(ac, acn, ap, apn), one ? *one : b, (SkPathOp)op);
  // Shapes are filled by winding rule, so convert a result that uses another
  // fill type.
  if (built && built->getFillType() != SkPathFillType::kWinding)
    built = AsWinding(*built);
  return built && !built->isEmpty() && tvg_of(*built, cmds, pts);
}

// Parses SVG path data such as "M0 0 L1 1 C... Z" into `cmds` and `pts`.
// Returns false if the data cannot be parsed or is empty.
bool sk_svg(const char* data, std::vector<tvg::PathCommand>& cmds,
            std::vector<tvg::Point>& pts) {
  cmds.clear(), pts.clear();
  if (!data || !*data) return false;
  const std::optional<SkPath> built = SkParsePath::FromSVGString(data);
  return built && !built->isEmpty() && tvg_of(*built, cmds, pts);
}

// Roughens a path with Skia's discrete path effect. The path is cut into pieces
// about `apart` long, and each end is moved by a random offset of up to `far`.
// `seed` makes the result repeatable. Returns false if the effect fails or the
// result is empty.
bool sk_rough(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float apart, float far,
              uint32_t seed, std::vector<tvg::PathCommand>& outCmds,
              std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (!std::isfinite(apart) || !std::isfinite(far) || apart <= 0.f || far < 0.f)
    return false;
  auto effect = SkDiscretePathEffect::Make(apart, far, seed);
  if (!effect) return false;
  SkPathBuilder built;
  SkStrokeRec fill(SkStrokeRec::kFill_InitStyle);
  return effect->filterPath(&built, sk_of(cmds, cmdsCnt, pts, ptsCnt), &fill) &&
         tvg_of(built.detach(), outCmds, outPts);
}

// Morphs path A (ac, ap) into path B (bc, bp)
// the progress from 0 for A to 1 for B. Each outline is sampled at 256 evenly
// spaced points with Skia's contour measure. Two closed outlines are made to
// run in the same direction, and B starts at the point nearest to the start of
// A. The points are then interpolated pairwise. An outline that exists in only
// one path is shown until t reaches 0.5. Returns false if the result is empty.
bool sk_morph(const tvg::PathCommand* ac, uint32_t acn, const tvg::Point* ap,
              uint32_t apn, const tvg::PathCommand* bc, uint32_t bcn,
              const tvg::Point* bp, uint32_t bpn, float t,
              std::vector<tvg::PathCommand>& cmds,
              std::vector<tvg::Point>& pts) {
  constexpr int N = 256;
  cmds.clear(), pts.clear();
  if (!std::isfinite(t)) return false;
  const auto walk = [](const SkPath& path) {
    std::vector<std::pair<std::vector<SkPoint>, bool>> all;
    SkContourMeasureIter it(path, false);
    while (const sk_sp<SkContourMeasure> c = it.next()) {
      std::vector<SkPoint> p(N);
      for (int i = 0; i < N; ++i)
        (void)c->getPosTan(
            c->length() * (float)i / (float)(c->isClosed() ? N : N - 1), &p[i],
            nullptr);
      all.push_back({p, c->isClosed()});
    }
    return all;
  };
  const auto a = walk(sk_of(ac, acn, ap, apn)),
             b = walk(sk_of(bc, bcn, bp, bpn));
  const auto put = [&](const std::vector<SkPoint>& p, bool closed) {
    for (int i = 0; i < N; ++i)
      cmds.push_back(i ? tvg::PathCommand::LineTo : tvg::PathCommand::MoveTo),
          pts.push_back({p[i].fX, p[i].fY});
    if (closed) cmds.push_back(tvg::PathCommand::Close);
  };
  const auto area = [](const std::vector<SkPoint>& p) {
    double s = 0;
    for (int i = 0; i < N; ++i)
      s += (double)p[i].fX * p[(i + 1) % N].fY -
           (double)p[(i + 1) % N].fX * p[i].fY;
    return s;
  };
  for (size_t k = 0; k < std::max(a.size(), b.size()); ++k) {
    if (k >= b.size()) {
      if (t < 0.5f) put(a[k].first, a[k].second);
      continue;
    }
    if (k >= a.size()) {
      if (t >= 0.5f) put(b[k].first, b[k].second);
      continue;
    }
    const std::vector<SkPoint>& p = a[k].first;
    std::vector<SkPoint> q = b[k].first;
    int shift = 0;
    // Two closed outlines: match the direction and the start point.
    if (a[k].second && b[k].second) {
      if ((area(p) < 0) != (area(q) < 0)) std::reverse(q.begin(), q.end());
      double best = 1e300;
      for (int s = 0; s < N; ++s) {
        double sum = 0;
        for (int i = 0; i < N && sum < best; i += 4) {
          const SkPoint e = p[i] - q[(i + s) % N];
          sum += (double)e.fX * e.fX + (double)e.fY * e.fY;
        }
        if (sum < best) best = sum, shift = s;
      }
    }
    std::vector<SkPoint> m(N);
    for (int i = 0; i < N; ++i) m[i] = p[i] + (q[(i + shift) % N] - p[i]) * t;
    put(m, a[k].second || b[k].second);
  }
  return !cmds.empty();
}

// Finds the two ends of each open outline after trimming. `from` and `to` are
// fractions of each outline's own length, as ThorVG trims each outline. Writes
// 8 numbers per outline to `out`: the position and direction of its end as x,
// y, dx, dy, followed by the position and direction of its start as x, y, dx,
// dy. The start direction points away from the outline. Closed outlines and
// outlines trimmed to nothing are skipped. Returns the number of outlines
// written.
int sk_ends(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
            const tvg::Point* pts, uint32_t ptsCnt, float from, float to,
            std::vector<float>& out) {
  out.clear();
  if (!std::isfinite(from) || !std::isfinite(to)) return 0;
  if (to < from) std::swap(from, to);
  from = std::clamp(from, 0.f, 1.f), to = std::clamp(to, 0.f, 1.f);
  SkContourMeasureIter it(sk_of(cmds, cmdsCnt, pts, ptsCnt), false);
  while (const sk_sp<SkContourMeasure> c = it.next()) {
    if (c->isClosed() || to - from < 1e-4f) continue;
    SkPoint e, s;
    SkVector et, st;
    if (!c->getPosTan(c->length() * to, &e, &et) ||
        !c->getPosTan(c->length() * from, &s, &st))
      continue;
    out.insert(out.end(),
               {e.fX, e.fY, et.fX, et.fY, s.fX, s.fY, -st.fX, -st.fY});
  }
  return (int)out.size() / 8;
}

// Resamples a path into straight lines
// outline is walked at `n` evenly spaced points with Skia's contour measure, so
// curves become polygons and every outline has the same number of points.
// Returns false if the result is empty.
bool sk_resample(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                 const tvg::Point* pts, uint32_t ptsCnt, int n,
                 std::vector<tvg::PathCommand>& outCmds,
                 std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (n < 2) return false;
  SkContourMeasureIter it(sk_of(cmds, cmdsCnt, pts, ptsCnt), false);
  while (const sk_sp<SkContourMeasure> c = it.next()) {
    const int steps = c->isClosed() ? n : n - 1;
    for (int i = 0; i <= steps; ++i) {
      if (c->isClosed() && i == steps) break;
      SkPoint p;
      if (!c->getPosTan(c->length() * (float)i / (float)std::max(1, steps), &p,
                        nullptr))
        continue;
      outCmds.push_back(i ? tvg::PathCommand::LineTo
                          : tvg::PathCommand::MoveTo),
          outPts.push_back({p.fX, p.fY});
    }
    if (c->isClosed()) outCmds.push_back(tvg::PathCommand::Close);
  }
  return !outCmds.empty();
}

// Smooths each contour by sampling it evenly and applying iterative Laplacian
// relaxation weighted by `amount` (0..1) so hand-drawn paths can be softened
// non-destructively from the Inspector.
bool sk_smooth(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
               const tvg::Point* pts, uint32_t ptsCnt, float amount,
               std::vector<tvg::PathCommand>& outCmds,
               std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (!std::isfinite(amount)) return false;
  const float a = std::clamp(amount, 0.f, 1.f);
  if (a <= 0.f) return false;
  SkContourMeasureIter it(sk_of(cmds, cmdsCnt, pts, ptsCnt), false);
  while (const sk_sp<SkContourMeasure> c = it.next()) {
    const bool closed = c->isClosed();
    const float len = c->length();
    if (len <= 1e-4f) continue;
    const int samples = std::clamp((int)std::lround(len / 8.f), 16, 256);
    std::vector<SkPoint> ring;
    ring.reserve((size_t)samples + 1);
    const int steps = closed ? samples : samples - 1;
    for (int i = 0; i <= steps; ++i) {
      if (closed && i == steps) break;
      SkPoint p;
      if (c->getPosTan(len * (float)i / (float)std::max(1, steps), &p, nullptr))
        ring.push_back(p);
    }
    if (ring.size() < 3) continue;
    // Scale iteration count quadratically so small values gently polish jitter
    // while high values yield broad, organic curves.
    const int passes = std::max(1, (int)std::lround(1.f + 48.f * a * a));
    const float blend = std::min(0.5f, 0.25f + 0.25f * a);
    std::vector<SkPoint> next(ring.size());
    const size_t n = ring.size();
    for (int pass = 0; pass < passes; ++pass) {
      for (size_t i = 0; i < n; ++i) {
        if (!closed && (i == 0 || i + 1 == n)) {
          next[i] = ring[i];
          continue;
        }
        const SkPoint& prev = ring[(i + n - 1) % n];
        const SkPoint& cur = ring[i];
        const SkPoint& fwd = ring[(i + 1) % n];
        const float mx = 0.5f * (prev.fX + fwd.fX);
        const float my = 0.5f * (prev.fY + fwd.fY);
        next[i] = {cur.fX + (mx - cur.fX) * blend,
                   cur.fY + (my - cur.fY) * blend};
      }
      ring.swap(next);
    }
    for (size_t i = 0; i < n; ++i) {
      outCmds.push_back(i ? tvg::PathCommand::LineTo
                          : tvg::PathCommand::MoveTo);
      outPts.push_back({ring[i].fX, ring[i].fY});
    }
    if (closed) outCmds.push_back(tvg::PathCommand::Close);
  }
  return !outCmds.empty();
}

// Converts the part of each outline between `from` and `to` into short straight
// pieces and closes it with a straight line across. `from` and `to` are
// fractions of the outline length. On a closed outline, values outside 0 to 1
// wrap around. This is the filled area of a trimmed shape, which is how After
// Effects' Trim Paths and Skottie trim a fill. Returns false if the result is
// empty.
bool sk_trim(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
             const tvg::Point* pts, uint32_t ptsCnt, float from, float to,
             std::vector<tvg::PathCommand>& outCmds,
             std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (!std::isfinite(from) || !std::isfinite(to) || to <= from) return false;
  SkContourMeasureIter it(sk_of(cmds, cmdsCnt, pts, ptsCnt), false);
  while (const sk_sp<SkContourMeasure> c = it.next()) {
    const float len = c->length();
    if (len <= 0.f) continue;
    SkPathBuilder seg;
    bool got = false;
    if (c->isClosed()) {
      const float span = std::min(1.f, to - from);
      const float a = from - std::floor(from);
      const float b = a + span;
      if (b <= 1.f) {
        got = c->getSegment(a * len, b * len, &seg, true);
      } else {
        got = c->getSegment(a * len, len, &seg, true);
        got = c->getSegment(0.f, (b - 1.f) * len, &seg, false) || got;
      }
    } else {
      const float a = std::clamp(from, 0.f, 1.f);
      const float b = std::clamp(to, 0.f, 1.f);
      if (b <= a) continue;
      got = c->getSegment(a * len, b * len, &seg, true);
    }
    if (!got) continue;
    seg.close();
    tvg_of(seg.detach(), outCmds, outPts);
  }
  return !outCmds.empty();
}

// Finds `n` places along a path, evenly spaced by length
// Duplicator does on a shape's outline. All outlines are treated as one path,
// one after another. On a closed path the last place does not coincide with the
// first. The places are shifted along the path by `from`, a fraction of the
// total length that wraps around on a closed path. Writes three numbers per
// place to `out`: x, y and the direction of the path there in radians. Returns
// the number of places.
int sk_along(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
             const tvg::Point* pts, uint32_t ptsCnt, int n, float from,
             std::vector<float>& out) {
  out.clear();
  if (!std::isfinite(from) || n < 1) return 0;
  std::vector<sk_sp<SkContourMeasure>> all;
  float total = 0.f;
  bool closed = true;
  SkContourMeasureIter it(sk_of(cmds, cmdsCnt, pts, ptsCnt), false);
  while (sk_sp<SkContourMeasure> c = it.next())
    total += c->length(), closed = closed && c->isClosed(),
                          all.push_back(std::move(c));
  if (all.empty() || total <= 0.f || n < 1) return 0;
  for (int i = 0; i < n; ++i) {
    float at = (float)i / (float)(closed || n < 2 ? n : n - 1) + from;
    at = closed ? at - std::floor(at) : std::clamp(at, 0.f, 1.f);
    float d = at * total;
    for (const sk_sp<SkContourMeasure>& c : all) {
      if (d > c->length() && &c != &all.back()) {
        d -= c->length();
        continue;
      }
      SkPoint p;
      SkVector t;
      if (c->getPosTan(std::min(d, c->length()), &p, &t))
        out.insert(out.end(), {p.fX, p.fY, std::atan2(t.fY, t.fX)});
      break;
    }
  }
  return (int)out.size() / 3;
}

// Replaces a path with squares of side `cell`
// square is included when the middle of its grid cell lies inside the path. The
// path is scan-converted onto the grid with SkRegion, where a pixel is inside
// if its center is. The grid has at most 256 cells on a side, so `cell` is
// raised if needed. Returns false if the path or `cell` is empty.
bool sk_voxel(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
              const tvg::Point* pts, uint32_t ptsCnt, float cell,
              std::vector<tvg::PathCommand>& outCmds,
              std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (!std::isfinite(cell) || cell <= 0.f) return false;
  const SkPath path = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  const SkRect box = path.getBounds();
  if (box.isEmpty()) return false;
  cell = std::max(cell, std::max(box.width(), box.height()) / 256.f);
  const float x0 = std::floor(box.fLeft / cell) * cell,
              y0 = std::floor(box.fTop / cell) * cell;
  // Scale the path so that one grid cell is one pixel.
  const SkPath grid = path.makeTransform(
      SkMatrix::Translate(-x0, -y0).postScale(1.f / cell, 1.f / cell));
  SkRegion in;
  in.setPath(grid, SkRegion(SkIRect::MakeWH(
                       (int)std::ceil((box.fRight - x0) / cell) + 1,
                       (int)std::ceil((box.fBottom - y0) / cell) + 1)));
  for (SkRegion::Iterator it(in); !it.done(); it.next())
    for (int y = it.rect().fTop; y < it.rect().fBottom; ++y)
      for (int x = it.rect().fLeft; x < it.rect().fRight; ++x) {
        const float px = x0 + (float)x * cell, py = y0 + (float)y * cell;
        outCmds.insert(outCmds.end(),
                       {tvg::PathCommand::MoveTo, tvg::PathCommand::LineTo,
                        tvg::PathCommand::LineTo, tvg::PathCommand::LineTo,
                        tvg::PathCommand::Close});
        outPts.insert(outPts.end(), {{px, py},
                                     {px + cell, py},
                                     {px + cell, py + cell},
                                     {px, py + cell}});
      }
  return !outCmds.empty();
}

// Returns whether the point x, y lies inside the path, using Skia's contains
// with the winding rule. If `far` is not null, it receives the distance from
// the point to the outline in the path's own units. Curves are approximated by
// 16 straight pieces for this distance.
bool sk_inside(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
               const tvg::Point* pts, uint32_t ptsCnt, float x, float y,
               float* far) {
  if (!std::isfinite(x) || !std::isfinite(y)) {
    if (far) *far = 1e30f;
    return false;
  }
  const SkPath path = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  const bool hit = path.contains(x, y);
  if (!far) return hit;
  const SkPoint at{x, y};
  float best = 1e30f;
  const auto seg = [&](SkPoint a, SkPoint b) {
    const SkVector ab = b - a, ap = at - a;
    const float l2 = ab.fX * ab.fX + ab.fY * ab.fY,
                u = l2 > 0.f ? std::clamp((ap.fX * ab.fX + ap.fY * ab.fY) / l2,
                                          0.f, 1.f)
                             : 0.f;
    best = std::min(best, SkPoint::Distance(at, a + ab * u));
  };
  SkPathIter it = path.iter();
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
        const float w = r->fVerb == SkPathVerb::kConic ? r->conicWeight() : 1.f;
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
        for (int i = 0; i < 16; ++i)
          seg(on((float)i / 16.f), on((float)(i + 1) / 16.f));
        break;
      }
      default:
        break;
    }
  }
  *far = best;
  return hit;
}

void sk_inside_batch(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt,
                     const std::vector<float>& xy, std::vector<uint8_t>& out) {
  const size_t n = xy.size() / 2;
  out.assign(n, 0);
  if (!n || !cmds || !cmdsCnt || !pts || !ptsCnt) return;
  const SkPath path = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  for (size_t i = 0; i < n; ++i)
    out[i] = path.contains(xy[2 * i], xy[2 * i + 1]) ? 1 : 0;
}

// Converts a filled path to its stroke outline at center alignment (align 0),
// clips it to the fill interior (align -1, inside) or the fill exterior
// (align 1, outside). `cap` and `join` are ThorVG's StrokeCap/StrokeJoin
// values (-1 uses butt/miter). Returns false if the result is empty.
bool sk_stroke_align(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt, float width,
                     int cap, int join, int align,
                     std::vector<tvg::PathCommand>& outCmds,
                     std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (!std::isfinite(width) || width <= 0.f || align == 0) return false;
  const SkPath fill = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  SkPaint paint;
  paint.setStyle(SkPaint::kStroke_Style);
  paint.setStrokeWidth(width);
  if (cap >= 0) paint.setStrokeCap((SkPaint::Cap)std::clamp(cap, 0, 2));
  if (join >= 0) paint.setStrokeJoin((SkPaint::Join)std::clamp(join, 0, 2));
  SkStrokeRec rec(paint);
  SkPathBuilder strokedBuilder;
  if (!rec.applyToPath(&strokedBuilder, fill)) return false;
  const SkPath stroked = strokedBuilder.detach();
  if (stroked.isEmpty()) return false;
  const std::optional<SkPath> simpleFill = Simplify(fill);
  const SkPathOp op = align == -1 ? kIntersect_SkPathOp : kDifference_SkPathOp;
  std::optional<SkPath> result =
      Op(stroked, simpleFill ? *simpleFill : fill, op);
  if (!result || result->isEmpty()) return false;
  if (result->getFillType() != SkPathFillType::kWinding)
    result = AsWinding(*result);
  return result && !result->isEmpty() && tvg_of(*result, outCmds, outPts);
}

bool sk_stroke_outline(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                       const tvg::Point* pts, uint32_t ptsCnt, float width,
                       int cap, int join,
                       std::vector<tvg::PathCommand>& outCmds,
                       std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (!std::isfinite(width) || width <= 0.f) return false;
  const SkPath fill = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  SkPaint paint;
  paint.setStyle(SkPaint::kStroke_Style);
  paint.setStrokeWidth(width);
  if (cap >= 0) paint.setStrokeCap((SkPaint::Cap)std::clamp(cap, 0, 2));
  if (join >= 0) paint.setStrokeJoin((SkPaint::Join)std::clamp(join, 0, 2));
  SkStrokeRec rec(paint);
  SkPathBuilder strokedBuilder;
  if (!rec.applyToPath(&strokedBuilder, fill)) return false;
  const SkPath stroked = strokedBuilder.detach();
  if (stroked.isEmpty()) return false;
  std::optional<SkPath> result = Simplify(stroked);
  if (!result || result->isEmpty()) result = stroked;
  if (result->getFillType() != SkPathFillType::kWinding)
    result = AsWinding(*result);
  return result && !result->isEmpty() && tvg_of(*result, outCmds, outPts);
}

bool sk_sweep_gradient(int w, int h, float bx, float by, float bw, float bh,
                       const double* g, size_t many, uint8_t* outRgba) {
  if (!g || !outRgba || w <= 0 || h <= 0 || bw == 0.f || bh == 0.f || many < 12)
    return false;
  const double det = g[1] * g[4] - g[2] * g[3];
  if (det == 0.0) return false;
  std::vector<SkColor4f> colors;
  std::vector<float> pos;
  for (size_t i = 7; i + 5 <= many; i += 5) {
    pos.push_back((float)g[i]);
    colors.push_back({(float)(g[i + 1] / 255.0), (float)(g[i + 2] / 255.0),
                      (float)(g[i + 3] / 255.0), (float)(g[i + 4] / 255.0)});
  }
  if (colors.empty()) return false;
  // Map gradient local coordinates -> canvas -> w x h pixel surface.
  const SkMatrix gradToCanvas =
      SkMatrix::MakeAll((float)g[1], (float)g[3], (float)g[5], (float)g[2],
                        (float)g[4], (float)g[6], 0.f, 0.f, 1.f);
  SkMatrix canvasToPx;
  canvasToPx.setScaleTranslate((float)w / bw, (float)h / bh, -bx * (float)w / bw,
                               -by * (float)h / bh);
  const SkMatrix localMatrix = SkMatrix::Concat(canvasToPx, gradToCanvas);
  const SkGradient::Colors gradColors(colors, pos, SkTileMode::kClamp);
  const SkGradient::Interpolation interp{
      SkGradient::Interpolation::InPremul::kNo,
      SkGradient::Interpolation::ColorSpace::kSRGB,
      SkGradient::Interpolation::HueMethod::kShorter};
  sk_sp<SkShader> shader = SkShaders::SweepGradient(
      {0.f, 0.f}, 0.f, 360.f, SkGradient(gradColors, interp), &localMatrix);
  if (!shader) return false;
  const SkImageInfo info =
      SkImageInfo::Make(w, h, kRGBA_8888_SkColorType, kUnpremul_SkAlphaType);
  sk_sp<SkSurface> surface =
      SkSurfaces::WrapPixels(info, outRgba, (size_t)w * 4);
  if (!surface) return false;
  SkPaint paint;
  paint.setShader(std::move(shader));
  paint.setBlendMode(SkBlendMode::kSrc);
  surface->getCanvas()->drawPaint(paint);
  return true;
}

}  // namespace motolii
