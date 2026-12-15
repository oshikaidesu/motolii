// 2D vector path operations backed by Skia (isolated TU to avoid Skia header clashes).
#include <thorvg.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "include/core/SkContourMeasure.h"
#include "include/core/SkMatrix.h"
#include "include/core/SkPaint.h"
#include "include/core/SkPath.h"
#include "include/core/SkPathBuilder.h"
#include "include/core/SkPathEffect.h"
#include "include/core/SkPathUtils.h"
#include "include/core/SkRegion.h"
#include "include/core/SkString.h"
#include "include/core/SkStrokeRec.h"
#include "include/effects/SkDashPathEffect.h"
#include "include/effects/SkDiscretePathEffect.h"
#include "include/effects/SkTrimPathEffect.h"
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

// ThorVG supports only cubic curves, so quads and conics are promoted.
static bool tvg_of(const SkPath& built, std::vector<tvg::PathCommand>& cmds,
                   std::vector<tvg::Point>& pts) {
  cmds.reserve(cmds.size() + (size_t)built.countVerbs());
  pts.reserve(pts.size() + (size_t)built.countPoints());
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

bool sk_op(int op, const tvg::PathCommand* ac, uint32_t acn,
           const tvg::Point* ap, uint32_t apn, const tvg::PathCommand* bc,
           uint32_t bcn, const tvg::Point* bp, uint32_t bpn,
           std::vector<tvg::PathCommand>& cmds, std::vector<tvg::Point>& pts,
           bool bSimplified) {
  cmds.clear(), pts.clear();
  if (op < 0 || op > (int)kReverseDifference_SkPathOp) return false;
  const SkPath b = sk_of(bc, bcn, bp, bpn);
  // Simplify B so self-overlapping contours behave as one shape.
  const std::optional<SkPath> one = bSimplified ? std::nullopt : Simplify(b);
  std::optional<SkPath> built =
      Op(sk_of(ac, acn, ap, apn), one ? *one : b, (SkPathOp)op);
  // Normalize fill type to winding for downstream ThorVG rendering.
  if (built && built->getFillType() != SkPathFillType::kWinding)
    built = AsWinding(*built);
  return built && !built->isEmpty() && tvg_of(*built, cmds, pts);
}

bool sk_svg(const char* data, std::vector<tvg::PathCommand>& cmds,
            std::vector<tvg::Point>& pts) {
  cmds.clear(), pts.clear();
  if (!data || !*data) return false;
  const std::optional<SkPath> built = SkParsePath::FromSVGString(data);
  return built && !built->isEmpty() && tvg_of(*built, cmds, pts);
}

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

PreparedMorph sk_morph_prepare(const tvg::PathCommand* ac, uint32_t acn,
                               const tvg::Point* ap, uint32_t apn,
                               const tvg::PathCommand* bc, uint32_t bcn,
                               const tvg::Point* bp, uint32_t bpn) {
  constexpr int N = PreparedMorph::kSamples;
  PreparedMorph prep;
  struct Sampled {
    std::array<SkPoint, N> pts{};
    bool closed = false;
  };
  const auto walk = [](const SkPath& path) {
    std::vector<Sampled> all;
    SkContourMeasureIter it(path, false);
    while (const sk_sp<SkContourMeasure> c = it.next()) {
      Sampled s;
      s.closed = c->isClosed();
      const float inv = c->length() / (float)(s.closed ? N : N - 1);
      for (int i = 0; i < N; ++i)
        (void)c->getPosTan(inv * (float)i, &s.pts[(size_t)i], nullptr);
      all.push_back(s);
    }
    return all;
  };
  const auto a = walk(sk_of(ac, acn, ap, apn));
  const auto b = walk(sk_of(bc, bcn, bp, bpn));
  const auto area = [](const std::array<SkPoint, N>& p) {
    double s = 0;
    for (int i = 0; i < N; ++i) {
      const int next = (i + 1) & (N - 1);
      s += (double)p[(size_t)i].fX * p[(size_t)next].fY -
           (double)p[(size_t)next].fX * p[(size_t)i].fY;
    }
    return s;
  };
  const size_t total = std::max(a.size(), b.size());
  prep.contours.reserve(total);
  for (size_t k = 0; k < total; ++k) {
    PreparedMorph::Contour out;
    if (k >= b.size()) {
      out.hasA = true;
      out.closed = a[k].closed;
      for (int i = 0; i < N; ++i)
        out.a[(size_t)i] = {a[k].pts[(size_t)i].fX, a[k].pts[(size_t)i].fY};
      prep.contours.push_back(out);
      continue;
    }
    if (k >= a.size()) {
      out.hasB = true;
      out.closed = b[k].closed;
      for (int i = 0; i < N; ++i)
        out.b[(size_t)i] = {b[k].pts[(size_t)i].fX, b[k].pts[(size_t)i].fY};
      prep.contours.push_back(out);
      continue;
    }
    const std::array<SkPoint, N>& p = a[k].pts;
    std::array<SkPoint, N> q = b[k].pts;
    int shift = 0;
    if (a[k].closed && b[k].closed) {
      if ((area(p) < 0) != (area(q) < 0)) std::reverse(q.begin(), q.end());
      double best = 1e300;
      for (int s = 0; s < N; ++s) {
        double sum = 0;
        for (int i = 0; i < N && sum < best; i += 4) {
          const SkPoint e = p[(size_t)i] - q[(size_t)((i + s) & (N - 1))];
          sum += (double)e.fX * e.fX + (double)e.fY * e.fY;
        }
        if (sum < best) best = sum, shift = s;
      }
    }
    out.hasA = true;
    out.hasB = true;
    out.closed = a[k].closed || b[k].closed;
    for (int i = 0; i < N; ++i) {
      out.a[(size_t)i] = {p[(size_t)i].fX, p[(size_t)i].fY};
      const SkPoint& qs = q[(size_t)((i + shift) & (N - 1))];
      out.b[(size_t)i] = {qs.fX, qs.fY};
    }
    prep.contours.push_back(out);
  }
  return prep;
}

bool sk_morph_eval(const PreparedMorph& prep, float t,
                   std::vector<tvg::PathCommand>& cmds,
                   std::vector<tvg::Point>& pts) {
  constexpr int N = PreparedMorph::kSamples;
  cmds.clear(), pts.clear();
  if (!std::isfinite(t) || prep.empty()) return false;
  cmds.reserve(prep.contours.size() * (size_t)(N + 1));
  pts.reserve(prep.contours.size() * (size_t)N);
  const auto put = [&](const std::array<tvg::Point, N>& p, bool closed) {
    cmds.push_back(tvg::PathCommand::MoveTo);
    pts.push_back(p[0]);
    for (int i = 1; i < N; ++i) {
      cmds.push_back(tvg::PathCommand::LineTo);
      pts.push_back(p[(size_t)i]);
    }
    if (closed) cmds.push_back(tvg::PathCommand::Close);
  };
  for (const PreparedMorph::Contour& c : prep.contours) {
    if (!c.hasB) {
      if (t < 0.5f) put(c.a, c.closed);
      continue;
    }
    if (!c.hasA) {
      if (t >= 0.5f) put(c.b, c.closed);
      continue;
    }
    cmds.push_back(tvg::PathCommand::MoveTo);
    pts.push_back({c.a[0].x + (c.b[0].x - c.a[0].x) * t,
                   c.a[0].y + (c.b[0].y - c.a[0].y) * t});
    for (int i = 1; i < N; ++i) {
      cmds.push_back(tvg::PathCommand::LineTo);
      pts.push_back({c.a[(size_t)i].x + (c.b[(size_t)i].x - c.a[(size_t)i].x) * t,
                     c.a[(size_t)i].y + (c.b[(size_t)i].y - c.a[(size_t)i].y) * t});
    }
    if (c.closed) cmds.push_back(tvg::PathCommand::Close);
  }
  return !cmds.empty();
}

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

bool sk_resample(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                 const tvg::Point* pts, uint32_t ptsCnt, int n,
                 std::vector<tvg::PathCommand>& outCmds,
                 std::vector<tvg::Point>& outPts) {
  outCmds.clear(), outPts.clear();
  if (n < 2) return false;
  SkContourMeasureIter it(sk_of(cmds, cmdsCnt, pts, ptsCnt), false);
  while (const sk_sp<SkContourMeasure> c = it.next()) {
    const int steps = c->isClosed() ? n : n - 1;
    outCmds.reserve(outCmds.size() + (size_t)n + (c->isClosed() ? 1u : 0u));
    outPts.reserve(outPts.size() + (size_t)n);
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
    // Quadratic pass scaling polishes jitter at low values and smooths broadly at high values.
    const int passes = std::max(1, (int)std::lround(1.f + 48.f * a * a));
    const float blend = std::min(0.5f, 0.25f + 0.25f * a);
    std::vector<SkPoint> next(ring.size());
    const size_t n = ring.size();
    for (int pass = 0; pass < passes; ++pass) {
      outCmds.reserve(outCmds.size() + n + (closed ? 1u : 0u));
    outPts.reserve(outPts.size() + n);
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
    outCmds.reserve(outCmds.size() + n + (closed ? 1u : 0u));
    outPts.reserve(outPts.size() + n);
    for (size_t i = 0; i < n; ++i) {
      outCmds.push_back(i ? tvg::PathCommand::LineTo
                          : tvg::PathCommand::MoveTo);
      outPts.push_back({ring[i].fX, ring[i].fY});
    }
    if (closed) outCmds.push_back(tvg::PathCommand::Close);
  }
  return !outCmds.empty();
}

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

int sk_along_at(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                const tvg::Point* pts, uint32_t ptsCnt, const float* dists,
                int n, float from, std::vector<float>& out, float* outTotal,
                bool* outClosed) {
  out.clear();
  if (!std::isfinite(from) || n < 1) return 0;
  std::vector<sk_sp<SkContourMeasure>> all;
  std::vector<float> cum;
  float total = 0.f;
  bool closed = true;
  SkContourMeasureIter it(sk_of(cmds, cmdsCnt, pts, ptsCnt), false);
  while (sk_sp<SkContourMeasure> c = it.next()) {
    total += c->length();
    closed = closed && c->isClosed();
    cum.push_back(total);
    all.push_back(std::move(c));
  }
  if (outTotal) *outTotal = total;
  if (outClosed) *outClosed = closed;
  if (all.empty() || total <= 0.f) return 0;
  out.reserve((size_t)n * 3);
  const float invDenom = 1.f / (float)(closed || n < 2 ? n : n - 1);
  size_t ci = 0;
  float prevD = -1.f;
  for (int i = 0; i < n; ++i) {
    float d = 0.f;
    if (dists) {
      d = std::isfinite(dists[i]) ? dists[i] : 0.f;
      if (closed) d = d - std::floor(d / total) * total;
    } else {
      float at = (float)i * invDenom + from;
      at = closed ? at - std::floor(at) : std::clamp(at, 0.f, 1.f);
      d = at * total;
    }
    const float clamped = std::clamp(d, 0.f, total);
    const float extra = (!closed && dists) ? (d - clamped) : 0.f;
    if (clamped < prevD) ci = 0;
    prevD = clamped;
    while (ci + 1 < all.size() && clamped > cum[ci]) ++ci;
    const float localD = std::clamp(clamped - (ci > 0 ? cum[ci - 1] : 0.f),
                                    0.f, all[ci]->length());
    SkPoint p;
    SkVector t;
    if (all[ci]->getPosTan(localD, &p, &t)) {
      out.push_back(p.fX + t.fX * extra);
      out.push_back(p.fY + t.fY * extra);
      out.push_back(std::atan2(t.fY, t.fX));
    }
  }
  return (int)out.size() / 3;
}

int sk_along(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
             const tvg::Point* pts, uint32_t ptsCnt, int n, float from,
             std::vector<float>& out) {
  return sk_along_at(cmds, cmdsCnt, pts, ptsCnt, nullptr, n, from, out);
}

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
  const SkPath grid = path.makeTransform(
      SkMatrix::Translate(-x0, -y0).postScale(1.f / cell, 1.f / cell));
  SkRegion in;
  in.setPath(grid, SkRegion(SkIRect::MakeWH(
                       (int)std::ceil((box.fRight - x0) / cell) + 1,
                       (int)std::ceil((box.fBottom - y0) / cell) + 1)));
  size_t cells = 0;
  for (SkRegion::Iterator it(in); !it.done(); it.next()) {
    const SkIRect& r = it.rect();
    cells += (size_t)(r.fRight - r.fLeft) * (size_t)(r.fBottom - r.fTop);
  }
  outCmds.reserve(cells * 5);
  outPts.reserve(cells * 4);
  for (SkRegion::Iterator it(in); !it.done(); it.next())
    for (int y = it.rect().fTop; y < it.rect().fBottom; ++y)
      for (int x = it.rect().fLeft; x < it.rect().fRight; ++x) {
        const float px = x0 + (float)x * cell, py = y0 + (float)y * cell;
        outCmds.push_back(tvg::PathCommand::MoveTo);
        outCmds.push_back(tvg::PathCommand::LineTo);
        outCmds.push_back(tvg::PathCommand::LineTo);
        outCmds.push_back(tvg::PathCommand::LineTo);
        outCmds.push_back(tvg::PathCommand::Close);
        outPts.push_back({px, py});
        outPts.push_back({px + cell, py});
        outPts.push_back({px + cell, py + cell});
        outPts.push_back({px, py + cell});
      }
  return !outCmds.empty();
}

bool sk_inside(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
               const tvg::Point* pts, uint32_t ptsCnt, float x, float y,
               float* far) {
  if (!std::isfinite(x) || !std::isfinite(y) || !cmds || !pts || !cmdsCnt ||
      !ptsCnt) {
    if (far) *far = 1e30f;
    return false;
  }
  const SkPath path = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  const SkRect bounds = path.getBounds();
  if (bounds.isEmpty()) {
    if (far) *far = 1e30f;
    return false;
  }
  const bool inBounds = x >= bounds.fLeft && x <= bounds.fRight &&
                        y >= bounds.fTop && y <= bounds.fBottom;
  const bool hit = inBounds && path.contains(x, y);
  if (!far) return hit;
  float best2 = std::numeric_limits<float>::infinity();
  bool anySeg = false;
  const auto seg = [&](SkPoint a, SkPoint b) {
    const float abx = b.fX - a.fX, aby = b.fY - a.fY;
    const float apx = x - a.fX, apy = y - a.fY;
    const float l2 = abx * abx + aby * aby;
    const float u =
        l2 > 0.f ? std::clamp((apx * abx + apy * aby) / l2, 0.f, 1.f) : 0.f;
    const float dx = apx - abx * u, dy = apy - aby * u;
    const float d2 = dx * dx + dy * dy;
    if (d2 < best2) best2 = d2;
    anySeg = true;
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
        SkPoint prev = p[0];
        for (int i = 1; i <= 16; ++i) {
          const SkPoint cur = i == 16 ? p.back() : on((float)i * (1.f / 16.f));
          seg(prev, cur);
          prev = cur;
        }
        break;
      }
      default:
        break;
    }
  }
  *far = anySeg ? std::sqrt(best2) : 1e30f;
  return hit;
}

void sk_inside_batch(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                     const tvg::Point* pts, uint32_t ptsCnt,
                     const std::vector<float>& xy, std::vector<uint8_t>& out) {
  const size_t n = xy.size() / 2;
  out.assign(n, 0);
  if (!n || !cmds || !cmdsCnt || !pts || !ptsCnt) return;
  const SkPath path = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  const SkRect bounds = path.getBounds();
  if (bounds.isEmpty()) return;
  for (size_t i = 0; i < n; ++i) {
    const float px = xy[2 * i], py = xy[2 * i + 1];
    if (px < bounds.fLeft || px > bounds.fRight || py < bounds.fTop ||
        py > bounds.fBottom)
      continue;
    out[i] = path.contains(px, py) ? 1 : 0;
  }
}

bool sk_stroke_outline(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                       const tvg::Point* pts, uint32_t ptsCnt, float width,
                       int cap, int join,
                       std::vector<tvg::PathCommand>& outCmds,
                       std::vector<tvg::Point>& outPts, float dash, float gap,
                       float dashFrom, float trimFrom, float trimTo) {
  outCmds.clear(), outPts.clear();
  if (!std::isfinite(width) || width <= 0.f || !std::isfinite(dash) ||
      !std::isfinite(gap) || !std::isfinite(dashFrom) ||
      !std::isfinite(trimFrom) || !std::isfinite(trimTo))
    return false;
  if (trimTo - trimFrom <= 1e-6f) return false;
  const SkPath fill = sk_of(cmds, cmdsCnt, pts, ptsCnt);
  if (fill.isEmpty()) return false;
  SkPaint paint;
  paint.setStyle(SkPaint::kStroke_Style);
  paint.setStrokeWidth(width);
  if (cap >= 0) paint.setStrokeCap((SkPaint::Cap)std::clamp(cap, 0, 2));
  if (join >= 0) paint.setStrokeJoin((SkPaint::Join)std::clamp(join, 0, 2));
  sk_sp<SkPathEffect> fx;
  if (trimTo - trimFrom < 1.f - 1e-6f) {
    auto wrap = [](float v) {
      v = std::fmod(v, 1.f);
      return v < 0.f ? v + 1.f : v;
    };
    const float a = wrap(trimFrom), b = wrap(trimTo);
    if (std::fabs(b - a) > 1e-6f) {
      fx = a < b ? SkTrimPathEffect::Make(a, b, SkTrimPathEffect::Mode::kNormal)
                 : SkTrimPathEffect::Make(b, a,
                                          SkTrimPathEffect::Mode::kInverted);
    }
  }
  if (dash > 0.f) {
    const float intervals[2] = {dash, gap > 0.f ? gap : dash};
    sk_sp<SkPathEffect> dashFx =
        SkDashPathEffect::Make({intervals, 2}, dashFrom);
    if (dashFx)
      fx = fx ? SkPathEffect::MakeCompose(dashFx, fx) : std::move(dashFx);
  }
  if (fx) paint.setPathEffect(std::move(fx));
  SkPathBuilder strokedBuilder;
  if (!skpathutils::FillPathWithPaint(fill, paint, &strokedBuilder))
    return false;
  const SkPath stroked = strokedBuilder.detach();
  if (stroked.isEmpty()) return false;
  std::optional<SkPath> result = Simplify(stroked);
  if (!result || result->isEmpty()) result = stroked;
  if (result->getFillType() != SkPathFillType::kWinding)
    result = AsWinding(*result);
  return result && !result->isEmpty() && tvg_of(*result, outCmds, outPts);
}

}  // namespace motolii
