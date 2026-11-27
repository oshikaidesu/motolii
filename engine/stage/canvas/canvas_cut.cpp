// Cutting a flat shape's path into triangles: the fill with libtess2 and the
// edge with ThorVG's stroker, for the range of the path that is shown.
#include <tesselator.h>

#include <cmath>
#include <cstdint>
#include <functional>
#include <unordered_map>

#include "community/absent_motion/absent_motion.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

using filament::ACCURATE;
using filament::Color;
using filament::MaterialInstance;
using filament::sRGBColor;
using filament::TextureSampler;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

// Tessellate the rings into triangles with libtess2. The rings with 3 points or
// more become the contours; `winding` is TESS_WINDING_ODD or
// TESS_WINDING_NONZERO. Calls `point(x, y)` for each vertex in order, so the
// caller writes them into a mesh however it wants, then appends the vertex
// indices (each offset by `base`) to `idx`. Does nothing if the tessellator
// fails.
template <typename Point>
void tess_fill(const std::vector<std::vector<float2>>& rings, int winding,
               uint32_t base, Point point, std::vector<uint32_t>& idx) {
  TESStesselator* t = tessNewTess(nullptr);
  for (const auto& ring : rings)
    if (ring.size() > 2)
      tessAddContour(t, 2, ring.data(), sizeof(float2), (int)ring.size());
  if (tessTesselate(t, winding, TESS_POLYGONS, 3, 2, nullptr)) {
    const TESSreal* v = tessGetVertices(t);
    for (int i = 0; i < tessGetVertexCount(t); ++i)
      point(v[2 * i], v[2 * i + 1]);
    const TESSindex* e = tessGetElements(t);
    for (int i = 0; i < 3 * tessGetElementCount(t); ++i)
      idx.push_back(base + (uint32_t)e[i]);
  }
  tessDeleteTess(t);
}

struct EdgeKey {
  uint64_t a, b;
  bool operator==(const EdgeKey& o) const { return a == o.a && b == o.b; }
};
struct EdgeHash {
  size_t operator()(const EdgeKey& k) const noexcept {
    const uint64_t h =
        k.a * 11400714819323198485ull ^ (k.b * 14029467366897019727ull);
    return (size_t)(h ^ (h >> 33));
  }
};

// Flattens ThorVG path commands into polyline rings for libtess2. Straight
// segments stay exact; cubic curves are subdivided adaptively when long.
void path_to_rings(const tvg::PathCommand* by, uint32_t cnt,
                   const tvg::Point* at,
                   std::vector<std::vector<float2>>& rings) {
  rings.clear();
  rings.emplace_back();
  for (uint32_t c = 0, p = 0; c < cnt; ++c) switch (by[c]) {
      case tvg::PathCommand::MoveTo:
        rings.emplace_back();
        rings.back().push_back({at[p].x, at[p].y});
        ++p;
        break;
      case tvg::PathCommand::LineTo:
        rings.back().push_back({at[p].x, at[p].y});
        ++p;
        break;
      case tvg::PathCommand::CubicTo: {
        const float2 a = rings.back().empty() ? float2{at[p].x, at[p].y}
                                              : rings.back().back(),
                     b{at[p].x, at[p].y}, e{at[p + 1].x, at[p + 1].y},
                     f{at[p + 2].x, at[p + 2].y};
        const float chord = std::hypot(f.x - a.x, f.y - a.y);
        const float ctrl = std::hypot(b.x - a.x, b.y - a.y) +
                           std::hypot(e.x - b.x, e.y - b.y) +
                           std::hypot(f.x - e.x, f.y - e.y);
        const int segs =
            (ctrl - chord) > 0.25f ? std::clamp((int)std::ceil(ctrl / 8.f), 2, 16)
                                   : 1;
        for (int k = 1; k <= segs; ++k) {
          const float u = (float)k / (float)segs, v = 1.f - u;
          rings.back().push_back(v * v * v * a + 3.f * v * v * u * b +
                                 3.f * v * u * u * e + u * u * u * f);
        }
        p += 3;
        break;
      }
      case tvg::PathCommand::Close:
        rings.emplace_back();
        break;
    }
}

// Extrudes a 2D triangulated part [vStart..end), [iStart..end) along Z into a
// continuous watertight 3D solid spanning [-halfZ, +halfZ]. Boundary edges come
// directly from the CCW triangles so holes, CW/CCW SVG contours, and
// self-intersecting path ops all get exact analytical outward side normals.
// When `skipSide` is set, any boundary edge where it returns true (e.g. an
// interior seam shared flush with an adjacent fill or stroke part) emits no
// internal vertical wall.
void extrude_part(Mesh& m, size_t vStart, size_t iStart, float halfZ,
                  const std::function<bool(float2, float2)>& skipSide = {}) {
  const size_t vEnd = m.pos.size(), iEnd = m.idx.size();
  if (vEnd <= vStart || iEnd < iStart + 3 || halfZ <= 0.f) return;
  auto pt_key = [](float3 p) -> uint64_t {
    const auto ix = (uint32_t)(int32_t)std::llround((double)p.x * 1e4);
    const auto iy = (uint32_t)(int32_t)std::llround((double)p.y * 1e4);
    return (uint64_t(ix) << 32) | uint64_t(iy);
  };
  std::vector<uint64_t> vKey(vEnd - vStart);
  for (size_t v = vStart; v < vEnd; ++v) vKey[v - vStart] = pt_key(m.pos[v]);
  std::unordered_map<EdgeKey, int, EdgeHash> counts;
  counts.reserve((iEnd - iStart) * 2);
  std::vector<std::pair<uint32_t, uint32_t>> triEdges;
  triEdges.reserve(iEnd - iStart);
  std::vector<uint32_t> frontIdx;
  frontIdx.reserve(iEnd - iStart);
  for (size_t i = iStart; i + 2 < iEnd; i += 3) {
    uint32_t a = m.idx[i], b = m.idx[i + 1], c = m.idx[i + 2];
    const float3 &pa = m.pos[a], &pb = m.pos[b], &pc = m.pos[c];
    const float area =
        (pb.x - pa.x) * (pc.y - pa.y) - (pb.y - pa.y) * (pc.x - pa.x);
    if (std::fabs(area) < 1e-12f) continue;
    if (area < 0.f) std::swap(b, c);
    frontIdx.push_back(a), frontIdx.push_back(b), frontIdx.push_back(c);
    const uint32_t tri[3] = {a, b, c};
    for (int k = 0; k < 3; ++k) {
      const uint32_t u = tri[k], v = tri[(k + 1) % 3];
      const uint64_t ku = vKey[u - vStart], kv = vKey[v - vStart];
      if (ku == kv) continue;
      ++counts[{ku, kv}];
      triEdges.push_back({u, v});
    }
  }
  if (frontIdx.empty()) return;
  // Front cap at +halfZ, back cap at -halfZ with reversed winding.
  m.idx.resize(iStart);
  m.idx.insert(m.idx.end(), frontIdx.begin(), frontIdx.end());
  for (size_t v = vStart; v < vEnd; ++v) {
    m.pos[v].z = halfZ;
    m.nrm[v] = {0.f, 0.f, 1.f};
  }
  const uint32_t backBase = (uint32_t)m.pos.size();
  m.pos.reserve(m.pos.size() + (vEnd - vStart));
  m.nrm.reserve(m.nrm.size() + (vEnd - vStart));
  m.uv.reserve(m.uv.size() + (vEnd - vStart));
  for (size_t v = vStart; v < vEnd; ++v) {
    m.pos.push_back({m.pos[v].x, m.pos[v].y, -halfZ});
    m.nrm.push_back({0.f, 0.f, -1.f});
    m.uv.push_back(m.uv[v]);
  }
  for (size_t i = 0; i < frontIdx.size(); i += 3) {
    m.idx.push_back(backBase + (frontIdx[i] - (uint32_t)vStart));
    m.idx.push_back(backBase + (frontIdx[i + 2] - (uint32_t)vStart));
    m.idx.push_back(backBase + (frontIdx[i + 1] - (uint32_t)vStart));
  }
  // Collect unmatched boundary edges and their exact outward normals.
  struct BoundEdge {
    uint32_t a, b;
    uint64_t ka, kb;
    float3 n;
  };
  std::vector<BoundEdge> edges;
  edges.reserve(triEdges.size() / 3 + 8);
  std::unordered_map<uint64_t, float3> inNrm, outNrm;
  std::unordered_map<uint64_t, int> inCnt, outCnt;
  for (const auto& [a, b] : triEdges) {
    const uint64_t ka = vKey[a - vStart], kb = vKey[b - vStart];
    int& fwd = counts[{ka, kb}];
    const auto revIt = counts.find({kb, ka});
    const int rev = revIt != counts.end() ? revIt->second : 0;
    if (fwd <= rev) continue;
    fwd = rev;
    const float dx = m.pos[b].x - m.pos[a].x, dy = m.pos[b].y - m.pos[a].y;
    const float len = std::hypot(dx, dy);
    if (len < 1e-7f) continue;
    const float3 n{dy / len, -dx / len, 0.f};
    if (skipSide) {
      const float2 mid{0.5f * (m.pos[a].x + m.pos[b].x),
                       0.5f * (m.pos[a].y + m.pos[b].y)};
      if (skipSide(mid, float2{n.x, n.y})) continue;
    }
    edges.push_back({a, b, ka, kb, n});
    outNrm[ka] = n, ++outCnt[ka];
    inNrm[kb] = n, ++inCnt[kb];
  }
  // Emit side quads: smooth normals across gentle curves (< ~35 deg), crisp
  // flat analytical normals at sharp corners and spikes.
  m.pos.reserve(m.pos.size() + edges.size() * 4);
  m.nrm.reserve(m.nrm.size() + edges.size() * 4);
  m.uv.reserve(m.uv.size() + edges.size() * 4);
  m.idx.reserve(m.idx.size() + edges.size() * 6);
  for (const BoundEdge& e : edges) {
    float3 nA = e.n, nB = e.n;
    if (inCnt[e.ka] == 1 && outCnt[e.ka] == 1) {
      const float3 prev = inNrm[e.ka];
      if (dot(prev, e.n) > 0.82f) nA = normalize(prev + e.n);
    }
    if (inCnt[e.kb] == 1 && outCnt[e.kb] == 1) {
      const float3 next = outNrm[e.kb];
      if (dot(e.n, next) > 0.82f) nB = normalize(e.n + next);
    }
    const uint32_t k = (uint32_t)m.pos.size();
    const float3 &pa = m.pos[e.a], &pb = m.pos[e.b];
    const float2 &uva = m.uv[e.a], &uvb = m.uv[e.b];
    m.pos.push_back({pa.x, pa.y, halfZ}), m.nrm.push_back(nA),
        m.uv.push_back(uva);
    m.pos.push_back({pb.x, pb.y, halfZ}), m.nrm.push_back(nB),
        m.uv.push_back(uvb);
    m.pos.push_back({pb.x, pb.y, -halfZ}), m.nrm.push_back(nB),
        m.uv.push_back(uvb);
    m.pos.push_back({pa.x, pa.y, -halfZ}), m.nrm.push_back(nA),
        m.uv.push_back(uva);
    m.idx.insert(m.idx.end(), {k, k + 3, k + 2, k, k + 2, k + 1});
  }
}

}  // namespace

// Builds the triangles of a flat shape for its current path and appends them to
// d->sheet. The fill comes first, with no triangles if the shape is hollow. It
// is tessellated by libtess2 and rebuilt only when `refill` is true or the mesh
// is empty. The edge follows, generated by ThorVG's own stroker with the dash
// settings of d->fx and the trim range [trimFrom, trimTo]. A vertex has a uv in
// units of the shape's height, measured from its center, and a pos that is the
// same offset scaled to stage units. Returns the index where each part ends:
// the fill, then the edge if there is one. A part without triangles gets one
// empty triangle.
std::vector<uint32_t> shape_cut(Canvas2D* d, float trimFrom, float trimTo,
                                bool refill) {
  const tvg::PathCommand* cmds;
  const tvg::Point* pts;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  d->outline->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
  Mesh& m = *d->sheet;
  const float w = d->cutW, h = d->plainHigh;
  // Appends a vertex for the path point (x, y), given in a w-by-h space with y
  // pointing down.
  const auto point = [&](float x, float y) {
    const float2 at{(x - 0.5f * w) / h, (0.5f * h - y) / h};
    m.pos.push_back({d->sheetHigh * at, 0.f}), m.nrm.push_back({0, 0, 1}),
        m.uv.push_back(at);
  };
  // Gives an otherwise empty part one empty triangle.
  const auto none = [&] {
    if (m.pos.empty()) point(0.5f * w, 0.5f * h);
    for (int k = 0; k < 3; ++k) m.idx.push_back(0);
  };
  // When extruding a shape that has both a solid fill and an untrimmed solid
  // stroke, partition 2D into disjoint fill (F \ S) and stroke (S) at the exact
  // same Z so the two 3D parts meet flush with zero overlap and zero internal
  // seam walls.
  const bool flushStroke = d->fx.thick && !d->hollow && d->edgeWide > 0.f &&
                           !d->bentVoxel && d->fx.dash <= 0.f &&
                           trimFrom <= 0.f && trimTo >= 1.f && !d->fx.heads;
  std::vector<tvg::PathCommand> strokeBy;
  std::vector<tvg::Point> strokeAt;
  const bool splitOk =
      flushStroke &&
      sk_stroke_outline(cmds, cmdsCnt, pts, d->edgeWide,
                        d->fx.cap < 0 ? (int)tvg::StrokeCap::Square : d->fx.cap,
                        d->fx.join < 0 ? (int)tvg::StrokeJoin::Miter
                                       : d->fx.join,
                        strokeBy, strokeAt);
  const auto stage_to_path = [&](float2 p) -> float2 {
    const float s = d->sheetHigh > 0.f ? d->sheetHigh : 1.f;
    return {p.x / s * h + 0.5f * w, 0.5f * h - p.y / s * h};
  };
  if (refill || m.idx.empty() || splitOk) {
    m.pos.clear(), m.nrm.clear(), m.uv.clear(), m.idx.clear();
    // Voxelized path: it is made of squares, each already two triangles, so
    // nothing needs cutting.
    if (!d->hollow && d->bentVoxel) {
      for (uint32_t c = 0, p = 0; c < cmdsCnt; ++c)
        if (cmds[c] == tvg::PathCommand::MoveTo && c + 3 < cmdsCnt) {
          const uint32_t k = (uint32_t)m.pos.size();
          for (uint32_t i = 0; i < 4; ++i) point(pts[p + i].x, pts[p + i].y);
          m.idx.insert(m.idx.end(), {k, k + 1, k + 2, k, k + 2, k + 3});
          p += 4, c += 3;
        }
    } else if (!d->hollow) {
      // Tessellate the outline. Curves are already split into short pieces, so
      // each curve is represented by its end point.
      std::vector<std::vector<float2>> rings;
      // The path left after trimming, closed with a straight line. It is filled
      // instead of the full path when a trim is set.
      std::vector<tvg::PathCommand> partBy;
      std::vector<tvg::Point> partAt;
      const bool part = trimFrom > 0.f || trimTo < 1.f;
      if (part) sk_trim(cmds, cmdsCnt, pts, trimFrom, trimTo, partBy, partAt);
      const tvg::PathCommand* fillBy = part ? partBy.data() : cmds;
      const tvg::Point* fillAt = part ? partAt.data() : pts;
      uint32_t fillCnt = part ? (uint32_t)partBy.size() : cmdsCnt;
      std::vector<tvg::PathCommand> innerBy;
      std::vector<tvg::Point> innerAt;
      bool hasFill = true;
      if (splitOk) {
        hasFill = sk_op(0, fillBy, fillCnt, fillAt, strokeBy.data(),
                        (uint32_t)strokeBy.size(), strokeAt.data(), innerBy,
                        innerAt);
        fillBy = innerBy.data(), fillAt = innerAt.data(),
        fillCnt = (uint32_t)innerBy.size();
      }
      if (hasFill) {
        path_to_rings(fillBy, fillCnt, fillAt, rings);
        tess_fill(rings,
                  (splitOk || !d->fx.evenOdd) ? TESS_WINDING_NONZERO
                                              : TESS_WINDING_ODD,
                  0, point, m.idx);
      }
    }
    if (m.idx.empty())
      none();
    else if (d->fx.thick) {
      std::function<bool(float2, float2)> skipFillSide;
      if (splitOk) {
        const float eps = 0.5f;  // half a path unit into adjacent stroke
        skipFillSide = [&](float2 mid, float2 n) {
          const float2 q = stage_to_path(mid);
          return sk_inside(strokeBy.data(), (uint32_t)strokeBy.size(),
                           strokeAt.data(), q.x + n.x * eps, q.y - n.y * eps,
                           nullptr);
        };
      }
      extrude_part(m, 0, 0, 0.1f * d->sheetHigh, skipFillSide);
    }
    d->fillPoints = (uint32_t)m.pos.size(), d->fillEnd = (uint32_t)m.idx.size();
  } else {
    // Keep the fill built earlier and rebuild only the edge.
    m.pos.resize(d->fillPoints), m.nrm.resize(d->fillPoints),
        m.uv.resize(d->fillPoints), m.idx.resize(d->fillEnd);
  }
  if (d->edgeWide <= 0.f) return {d->fillEnd};
  const size_t edgeVStart = m.pos.size(), edgeIStart = m.idx.size();
  if (splitOk) {
    std::vector<std::vector<float2>> rings;
    path_to_rings(strokeBy.data(), (uint32_t)strokeBy.size(), strokeAt.data(),
                  rings);
    tess_fill(rings, TESS_WINDING_NONZERO, (uint32_t)m.pos.size(), point,
              m.idx);
    if (m.idx.size() == edgeIStart) {
      none();
    } else {
      const float eps = 0.5f;
      const auto skipStrokeInner = [&](float2 mid, float2 n) {
        const float2 q = stage_to_path(mid);
        return sk_inside(cmds, cmdsCnt, pts, q.x + n.x * eps, q.y - n.y * eps,
                         nullptr);
      };
      extrude_part(m, edgeVStart, edgeIStart, 0.1f * d->sheetHigh,
                   skipStrokeInner);
    }
    return {d->fillEnd, (uint32_t)m.idx.size()};
  }
  std::vector<float> xy;
  std::vector<uint32_t> idx;
  // Default join is Miter to match UI enum order ("miter round bevel").
  tvg_edge(cmds, cmdsCnt, pts, ptsCnt, d->edgeWide,
           d->fx.cap < 0 ? (int)tvg::StrokeCap::Square : d->fx.cap,
           d->fx.join < 0 ? (int)tvg::StrokeJoin::Miter : d->fx.join,
           d->fx.dash * h, d->fx.dashFrom * h, trimFrom, trimTo, xy, idx);
  const uint32_t base = (uint32_t)m.pos.size();
  for (size_t i = 0; i < xy.size(); i += 2) point(xy[i], xy[i + 1]);
  for (uint32_t i : idx) m.idx.push_back(base + i);
  // Arrowheads on open outlines: at the end, at the start, or both, wherever
  // the trim leaves them. Each is a shape in the edge's color pointing the way
  // the line goes.
  if (d->fx.heads) {
    // Names of the Alight Motion line ends, indexed by shape - 5.
    static const char* const alight[] = {
        "t-line",         "square",          "square-filled",  "diamond",
        "diamond-filled", "arrow-hollow",    "arrow-filled",   "circle-hollow",
        "circle-filled",  "teardrop-hollow", "teardrop-filled"};
    // Appends one arrowhead of the given shape to the mesh. `at` is the end of
    // the line and `back` is a point behind it that gives the line's direction.
    const auto head = [&](tvg::Point at, tvg::Point back, int shape) {
      float dx = at.x - back.x, dy = at.y - back.y;
      const float len = std::hypot(dx, dy), l = d->fx.headSize * d->edgeWide;
      if (len < 1e-4f) return;
      dx /= len, dy /= len;
      if (shape >= 5) {
        // Shapes 5 and up are Alight Motion's line ends, drawn as in
        // absent_ends.cpp and as long as ours. The outline is tessellated by
        // libtess2 like the fill, with each curve split into 8 pieces.
        std::vector<tvg::PathCommand> c;
        std::vector<tvg::Point> p;
        if (!sk_svg(absent_line_end(at.x, at.y, dx, dy, 0.5f * l, d->edgeWide,
                                    d->fx.cap, d->fx.join,
                                    alight[std::min(shape - 5, 10)])
                        .c_str(),
                    c, p))
          return;
        std::vector<std::vector<float2>> rings(1);
        for (size_t i = 0, q = 0; i < c.size(); ++i) switch (c[i]) {
            case tvg::PathCommand::MoveTo:
              rings.emplace_back();
              rings.back().push_back({p[q].x, p[q].y});
              ++q;
              break;
            case tvg::PathCommand::LineTo:
              rings.back().push_back({p[q].x, p[q].y});
              ++q;
              break;
            case tvg::PathCommand::CubicTo: {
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
              break;
            }
            case tvg::PathCommand::Close:
              rings.emplace_back();
              break;
          }
        tess_fill(rings, TESS_WINDING_NONZERO, (uint32_t)m.pos.size(), point,
                  m.idx);
        return;
      }
      const uint32_t k = (uint32_t)m.pos.size();
      // Adds a vertex at the offsets `along` and `across` in the head's own
      // frame: along the direction of the line and across it, in units of the
      // head length `l`.
      const auto put = [&](float along, float across) {
        point(at.x + along * l * dx - across * l * dy,
              at.y + along * l * dy + across * l * dx);
      };
      const auto quad = [&](uint32_t a) {
        m.idx.insert(m.idx.end(), {a, a + 1, a + 2, a, a + 2, a + 3});
      };
      switch (shape) {
        case 1: {
          // A circle at the end
          put(0.f, 0.f);
          for (int i = 0; i <= 24; ++i)
            put(0.4f * std::cos(TAU * (float)i / 24.f),
                0.4f * std::sin(TAU * (float)i / 24.f));
          for (uint32_t i = 0; i < 24; ++i)
            m.idx.insert(m.idx.end(), {k, k + 1 + i, k + 2 + i});
          break;
        }
        // A square
        case 2:
          put(0.35f, -0.35f), put(0.35f, 0.35f), put(-0.35f, 0.35f),
              put(-0.35f, -0.35f), quad(k);
          break;
        case 3: {
          // An open V as thick as the edge
          const float w = 0.5f * d->edgeWide / l;
          put(0.5f, w), put(0.5f, -w), put(-0.4f, -0.45f - w),
              put(-0.4f, -0.45f + w), quad(k);
          put(0.5f, -w), put(0.5f, w), put(-0.4f, 0.45f + w),
              put(-0.4f, 0.45f - w), quad(k + 4);
          break;
        }
        // A bar across the end.
        case 4:
          put(0.f + 0.5f * d->edgeWide / l, -0.45f),
              put(0.f + 0.5f * d->edgeWide / l, 0.45f),
              put(-0.5f * d->edgeWide / l, 0.45f),
              put(-0.5f * d->edgeWide / l, -0.45f), quad(k);
          break;
        // A triangle
        default:
          put(0.5f, 0.f), put(-0.5f, 0.4f), put(-0.5f, -0.4f),
              m.idx.insert(m.idx.end(), {k, k + 1, k + 2});
      }
    };
    std::vector<float> ends;
    for (int k = 0, n = sk_ends(cmds, cmdsCnt, pts, trimFrom, trimTo, ends);
         k < n; ++k) {
      const float* e = &ends[8 * (size_t)k];
      if (d->fx.heads & 1)
        head({e[0], e[1]}, {e[0] - e[2], e[1] - e[3]}, d->fx.headShape);
      if (d->fx.heads & 2)
        head({e[4], e[5]}, {e[4] - e[6], e[5] - e[7]},
             d->fx.headStart >= 0 ? d->fx.headStart : d->fx.headShape);
    }
  }
  if (idx.empty())
    none();
  else if (d->fx.thick)
    // Offset stroke slightly proud of the fill caps so overlapping center
    // strokes never z-fight with the front/back fill faces.
    extrude_part(m, edgeVStart, edgeIStart, 0.1f * d->sheetHigh * 1.003f);
  return {d->fillEnd, (uint32_t)m.idx.size()};
}

}  // namespace motolii
