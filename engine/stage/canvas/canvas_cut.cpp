// Flat shape triangulation (libtess2 fill + Skia stroker edge + arrowheads).
#include <tesselator.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

#include "community/absent_motion/absent_motion.h"
#include "stage/canvas/canvas_extrude.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

using filament::math::float2;

std::vector<uint32_t> shape_cut(Canvas2D* d, float trimFrom, float trimTo,
                                bool refill) {
  const tvg::PathCommand* cmds;
  const tvg::Point* pts;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  d->outline->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
  Mesh& m = *d->sheet;
  const float w = d->cutW, h = d->plainHigh;
  const auto point = [&](float x, float y) {
    const float2 at{(x - 0.5f * w) / h, (0.5f * h - y) / h};
    m.pos.push_back({d->sheetHigh * at, 0.f}), m.nrm.push_back({0, 0, 1}),
        m.uv.push_back(at);
  };
  const auto none = [&] {
    if (m.pos.empty()) point(0.5f * w, 0.5f * h);
    m.idx.insert(m.idx.end(), {0, 0, 0});
  };
  const auto fill_path = [&](const tvg::PathCommand* c, uint32_t cn,
                             const tvg::Point* p, uint32_t pn, int winding,
                             uint32_t base) {
    std::vector<std::vector<float2>> rings;
    path_to_rings(c, cn, p, rings, pn);
    tess_fill_rings(rings, winding, base, point, m.idx);
  };
  const auto make_side_skip = [&](const tvg::PathCommand* c, uint32_t cn,
                                  const tvg::Point* p,
                                  uint32_t pn) -> SideSkipBatch {
    return [=](const std::vector<float2>& mids, const std::vector<float2>& nrms,
               std::vector<uint8_t>& skip) {
      const float s = d->sheetHigh > 0.f ? d->sheetHigh : 1.f;
      std::vector<float> probe(mids.size() * 2);
      for (size_t i = 0; i < mids.size(); ++i) {
        probe[2 * i] = mids[i].x / s * h + 0.5f * w + nrms[i].x * 0.5f;
        probe[2 * i + 1] = 0.5f * h - mids[i].y / s * h - nrms[i].y * 0.5f;
      }
      sk_inside_batch(c, cn, p, pn, probe, skip);
    };
  };
  // Partition extruded solid fill (F \ S) and untrimmed stroke (S) at the same
  // Z so both 3D parts meet flush with no overlap or internal seam walls.
  const int strokeCap =
      d->fx.cap < 0 ? (int)tvg::StrokeCap::Square : d->fx.cap;
  const int strokeJoin =
      d->fx.join < 0 ? (int)tvg::StrokeJoin::Miter : d->fx.join;
  const bool flushStroke = d->fx.thick && !d->hollow && d->edgeWide > 0.f &&
                           !d->bentVoxel && d->fx.dash <= 0.f &&
                           trimFrom <= 0.f && trimTo >= 1.f && !d->fx.heads;
  const bool flushUnchanged =
      !refill && !m.idx.empty() && d->cutFlushStroke == flushStroke &&
      d->cutFlushOutlineRev == d->outlineRev &&
      (!flushStroke ||
       (std::fabs(d->cutFlushEdgeWide - d->edgeWide) <= 1e-6f &&
        d->cutFlushCap == strokeCap && d->cutFlushJoin == strokeJoin));
  if (flushStroke && flushUnchanged && d->cutFlushSplitOk &&
      m.idx.size() > d->fillEnd)
    return {d->fillEnd, (uint32_t)m.idx.size()};
  std::vector<tvg::PathCommand> strokeBy;
  std::vector<tvg::Point> strokeAt;
  const bool splitOk =
      flushStroke &&
      sk_stroke_outline(cmds, cmdsCnt, pts, ptsCnt, d->edgeWide, strokeCap,
                        strokeJoin, strokeBy, strokeAt);
  const bool needFill =
      refill || m.idx.empty() || !flushUnchanged ||
      (splitOk != d->cutFlushSplitOk);
  if (needFill) {
    m.pos.clear(), m.nrm.clear(), m.uv.clear(), m.idx.clear();
    if (!d->hollow && d->bentVoxel) {
      for (uint32_t c = 0, p = 0; c < cmdsCnt; ++c)
        if (cmds[c] == tvg::PathCommand::MoveTo && c + 3 < cmdsCnt &&
            p + 3 < ptsCnt) {
          const uint32_t k = (uint32_t)m.pos.size();
          for (uint32_t i = 0; i < 4; ++i) point(pts[p + i].x, pts[p + i].y);
          m.idx.insert(m.idx.end(), {k, k + 1, k + 2, k, k + 2, k + 3});
          p += 4, c += 3;
        }
    } else if (!d->hollow) {
      std::vector<tvg::PathCommand> partBy, innerBy;
      std::vector<tvg::Point> partAt, innerAt;
      const bool part = trimFrom > 0.f || trimTo < 1.f;
      if (part)
        sk_trim(cmds, cmdsCnt, pts, ptsCnt, trimFrom, trimTo, partBy, partAt);
      const tvg::PathCommand* fillBy = part ? partBy.data() : cmds;
      const tvg::Point* fillAt = part ? partAt.data() : pts;
      uint32_t fillCnt = part ? (uint32_t)partBy.size() : cmdsCnt;
      uint32_t fillPtsCnt = part ? (uint32_t)partAt.size() : ptsCnt;
      bool hasFill = true;
      if (splitOk) {
        hasFill = sk_op(0, fillBy, fillCnt, fillAt, fillPtsCnt, strokeBy.data(),
                        (uint32_t)strokeBy.size(), strokeAt.data(),
                        (uint32_t)strokeAt.size(), innerBy, innerAt, true);
        fillBy = innerBy.data(), fillAt = innerAt.data();
        fillCnt = (uint32_t)innerBy.size(),
        fillPtsCnt = (uint32_t)innerAt.size();
      }
      if (hasFill)
        fill_path(fillBy, fillCnt, fillAt, fillPtsCnt,
                  (splitOk || !d->fx.evenOdd) ? TESS_WINDING_NONZERO
                                              : TESS_WINDING_ODD,
                  0);
    }
    if (m.idx.empty())
      none();
    else if (d->fx.thick)
      extrude_2d_part(
          m, 0, 0, 0.1f * d->sheetHigh, d->zSlices,
          splitOk ? make_side_skip(strokeBy.data(), (uint32_t)strokeBy.size(),
                                   strokeAt.data(), (uint32_t)strokeAt.size())
                  : SideSkipBatch{});
    d->fillPoints = (uint32_t)m.pos.size(), d->fillEnd = (uint32_t)m.idx.size();
    d->cutFlushStroke = flushStroke, d->cutFlushSplitOk = splitOk;
    d->cutFlushEdgeWide = d->edgeWide, d->cutFlushCap = strokeCap;
    d->cutFlushJoin = strokeJoin, d->cutFlushOutlineRev = d->outlineRev;
  } else {
    m.pos.resize(d->fillPoints), m.nrm.resize(d->fillPoints),
        m.uv.resize(d->fillPoints), m.idx.resize(d->fillEnd);
  }
  if (d->edgeWide <= 0.f) return {d->fillEnd};
  const size_t edgeVStart = m.pos.size(), edgeIStart = m.idx.size();
  if (splitOk) {
    fill_path(strokeBy.data(), (uint32_t)strokeBy.size(), strokeAt.data(),
              (uint32_t)strokeAt.size(), TESS_WINDING_NONZERO,
              (uint32_t)m.pos.size());
    if (m.idx.size() == edgeIStart)
      none();
    else
      extrude_2d_part(m, edgeVStart, edgeIStart, 0.1f * d->sheetHigh,
                      d->zSlices, make_side_skip(cmds, cmdsCnt, pts, ptsCnt));
    return {d->fillEnd, (uint32_t)m.idx.size()};
  }
  std::vector<tvg::PathCommand> edgeBy;
  std::vector<tvg::Point> edgeAt;
  if (sk_stroke_outline(cmds, cmdsCnt, pts, ptsCnt, d->edgeWide, strokeCap,
                        strokeJoin, edgeBy, edgeAt, d->fx.dash * h,
                        d->fx.gap * h, d->fx.dashFrom * h, trimFrom, trimTo))
    fill_path(edgeBy.data(), (uint32_t)edgeBy.size(), edgeAt.data(),
              (uint32_t)edgeAt.size(), TESS_WINDING_NONZERO,
              (uint32_t)m.pos.size());
  if (d->fx.heads) {
    static constexpr const char* kLineEnds[] = {
        "t-line",         "square",          "square-filled",  "diamond",
        "diamond-filled", "arrow-hollow",    "arrow-filled",   "circle-hollow",
        "circle-filled",  "teardrop-hollow", "teardrop-filled"};
    const auto head = [&](tvg::Point at, tvg::Point back, int shape) {
      float dx = at.x - back.x, dy = at.y - back.y;
      const float len = std::hypot(dx, dy), l = d->fx.headSize * d->edgeWide;
      if (len < 1e-4f) return;
      dx /= len, dy /= len;
      if (shape >= 5) {
        std::vector<tvg::PathCommand> c;
        std::vector<tvg::Point> p;
        if (!sk_svg(absent_line_end(at.x, at.y, dx, dy, 0.5f * l, d->edgeWide,
                                    d->fx.cap, d->fx.join,
                                    kLineEnds[std::min(shape - 5, 10)])
                        .c_str(),
                    c, p))
          return;
        std::vector<std::vector<float2>> rings(1);
        for (size_t i = 0, q = 0; i < c.size(); ++i) {
          if (c[i] == tvg::PathCommand::MoveTo ||
              c[i] == tvg::PathCommand::LineTo) {
            if (q >= p.size()) break;
            if (c[i] == tvg::PathCommand::MoveTo) rings.emplace_back();
            rings.back().push_back({p[q].x, p[q].y});
            ++q;
          } else if (c[i] == tvg::PathCommand::CubicTo) {
            if (q + 2 >= p.size()) break;
            const float2 a = rings.back().empty() ? float2{p[q].x, p[q].y}
                                                  : rings.back().back(),
                         b{p[q].x, p[q].y}, e{p[q + 1].x, p[q + 1].y},
                         f{p[q + 2].x, p[q + 2].y};
            for (int k = 1; k <= 8; ++k) {
              const float u = (float)k / 8.f, v = 1.f - u;
              rings.back().push_back(v * v * v * a + 3.f * v * v * u * b +
                                     3.f * v * u * u * e + u * u * u * f);
            }
            q += 3;
          } else if (c[i] == tvg::PathCommand::Close) {
            rings.emplace_back();
          }
        }
        tess_fill_rings(rings, TESS_WINDING_NONZERO, (uint32_t)m.pos.size(),
                        point, m.idx);
        return;
      }
      const uint32_t k = (uint32_t)m.pos.size();
      const auto put = [&](float along, float across) {
        point(at.x + along * l * dx - across * l * dy,
              at.y + along * l * dy + across * l * dx);
      };
      const auto quad = [&](uint32_t a) {
        m.idx.insert(m.idx.end(), {a, a + 1, a + 2, a, a + 2, a + 3});
      };
      const float hw = 0.5f * d->edgeWide / l;
      switch (shape) {
        case 1:
          put(0.f, 0.f);
          for (int i = 0; i <= 24; ++i)
            put(0.4f * std::cos(TAU * (float)i / 24.f),
                0.4f * std::sin(TAU * (float)i / 24.f));
          for (uint32_t i = 0; i < 24; ++i)
            m.idx.insert(m.idx.end(), {k, k + 1 + i, k + 2 + i});
          break;
        case 2:
          put(0.35f, -0.35f), put(0.35f, 0.35f), put(-0.35f, 0.35f),
              put(-0.35f, -0.35f), quad(k);
          break;
        case 3:
          put(0.5f, hw), put(0.5f, -hw), put(-0.4f, -0.45f - hw),
              put(-0.4f, -0.45f + hw), quad(k);
          put(0.5f, -hw), put(0.5f, hw), put(-0.4f, 0.45f + hw),
              put(-0.4f, 0.45f - hw), quad(k + 4);
          break;
        case 4:
          put(hw, -0.45f), put(hw, 0.45f), put(-hw, 0.45f), put(-hw, -0.45f),
              quad(k);
          break;
        default:
          put(0.5f, 0.f), put(-0.5f, 0.4f), put(-0.5f, -0.4f),
              m.idx.insert(m.idx.end(), {k, k + 1, k + 2});
      }
    };
    std::vector<float> ends;
    for (int k = 0,
             n = sk_ends(cmds, cmdsCnt, pts, ptsCnt, trimFrom, trimTo, ends);
         k < n; ++k) {
      const float* e = &ends[8 * (size_t)k];
      if (d->fx.heads & 1)
        head({e[0], e[1]}, {e[0] - e[2], e[1] - e[3]}, d->fx.headShape);
      if (d->fx.heads & 2)
        head({e[4], e[5]}, {e[4] - e[6], e[5] - e[7]},
             d->fx.headStart >= 0 ? d->fx.headStart : d->fx.headShape);
    }
  }
  if (m.idx.size() == edgeIStart)
    none();
  else if (d->fx.thick)
    // Dashed/trimmed strokes fall back to a tiny Z offset to avoid cap overlap.
    extrude_2d_part(m, edgeVStart, edgeIStart, 0.1f * d->sheetHigh * 1.003f,
                    d->zSlices);
  return {d->fillEnd, (uint32_t)m.idx.size()};
}

}  // namespace motolii
