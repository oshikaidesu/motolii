// Continuous 2D vector path flattening, libtess2 triangulation, watertight 3D
// extrusion along Z, and local-space contour extraction.
#include "stage/canvas/canvas_extrude.h"

#include <tesselator.h>

#include <algorithm>
#include <cmath>
#include <utility>

#include "stage/canvas/canvas_cache.h"

namespace motolii {

using filament::math::float2;
using filament::math::float3;

namespace {

uint64_t point_key(float3 p) {
  const auto ix = (uint32_t)(int32_t)std::llround((double)p.x * 1e4);
  const auto iy = (uint32_t)(int32_t)std::llround((double)p.y * 1e4);
  return (uint64_t(ix) << 32) | uint64_t(iy);
}

}  // namespace

void path_to_rings(const tvg::PathCommand* by, uint32_t cnt,
                   const tvg::Point* at, std::vector<std::vector<float2>>& rings,
                   uint32_t ptsCnt) {
  rings.clear();
  if (!by || !at || cnt == 0 || ptsCnt == 0) return;
  rings.emplace_back();
  for (uint32_t c = 0, p = 0; c < cnt; ++c) switch (by[c]) {
      case tvg::PathCommand::MoveTo:
        if (p >= ptsCnt) return;
        rings.emplace_back();
        rings.back().push_back({at[p].x, at[p].y});
        ++p;
        break;
      case tvg::PathCommand::LineTo:
        if (p >= ptsCnt) return;
        rings.back().push_back({at[p].x, at[p].y});
        ++p;
        break;
      case tvg::PathCommand::CubicTo: {
        if (p + 2 >= ptsCnt) return;
        const float2 a = rings.back().empty() ? float2{at[p].x, at[p].y}
                                              : rings.back().back(),
                     b{at[p].x, at[p].y}, e{at[p + 1].x, at[p + 1].y},
                     f{at[p + 2].x, at[p + 2].y};
        const float chord = std::hypot(f.x - a.x, f.y - a.y);
        const float ctrl = std::hypot(b.x - a.x, b.y - a.y) +
                           std::hypot(e.x - b.x, e.y - b.y) +
                           std::hypot(f.x - e.x, f.y - e.y);
        const int segs = (ctrl - chord) > 0.25f
                             ? std::clamp((int)std::ceil(ctrl / 8.f), 2, 16)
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

void tess_fill_rings(const std::vector<std::vector<float2>>& rings, int winding,
                     uint32_t base,
                     const std::function<void(float, float)>& point,
                     std::vector<uint32_t>& idx) {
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

void extrude_2d_part(Mesh& m, size_t vStart, size_t iStart, float halfZ,
                     int zSlices, const SideSkipBatch& skipSides) {
  const size_t vEnd = m.pos.size(), iEnd = m.idx.size();
  if (vEnd <= vStart || iEnd < iStart + 3 || halfZ <= 0.f) return;
  const int slices = std::clamp(zSlices, 1, 32);

  // Assign dense vertex IDs [0, U) by quantized 2D position to avoid hash maps.
  const size_t vCount = vEnd - vStart;
  struct KeyVert {
    uint64_t key;
    uint32_t origIdx;
  };
  std::vector<KeyVert> sortedVerts(vCount);
  for (size_t i = 0; i < vCount; ++i)
    sortedVerts[i] = {point_key(m.pos[vStart + i]), (uint32_t)i};
  std::sort(sortedVerts.begin(), sortedVerts.end(),
            [](const KeyVert& x, const KeyVert& y) { return x.key < y.key; });
  std::vector<uint32_t> vId(vCount);
  uint32_t uniqueCount = 0;
  for (size_t i = 0; i < vCount; ++i) {
    if (i > 0 && sortedVerts[i].key != sortedVerts[i - 1].key) ++uniqueCount;
    vId[sortedVerts[i].origIdx] = uniqueCount;
  }
  const uint32_t U = uniqueCount + 1;

  struct DirEdge {
    uint32_t lo, hi, a, b;
    int8_t dir;
  };
  std::vector<DirEdge> dirEdges;
  dirEdges.reserve(iEnd - iStart);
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
      const uint32_t iu = vId[u - vStart], iv = vId[v - vStart];
      if (iu == iv) continue;
      if (iu < iv)
        dirEdges.push_back({iu, iv, u, v, 1});
      else
        dirEdges.push_back({iv, iu, u, v, -1});
    }
  }
  if (frontIdx.empty()) return;

  // Front cap at +halfZ, back cap at -halfZ with reversed winding.
  m.idx.resize(iStart);
  m.idx.reserve(iStart + frontIdx.size() * 2);
  m.idx.insert(m.idx.end(), frontIdx.begin(), frontIdx.end());
  for (size_t v = vStart; v < vEnd; ++v) {
    m.pos[v].z = halfZ;
    m.nrm[v] = {0.f, 0.f, 1.f};
  }
  const uint32_t backBase = (uint32_t)m.pos.size();
  m.pos.reserve(m.pos.size() + vCount);
  m.nrm.reserve(m.nrm.size() + vCount);
  m.uv.reserve(m.uv.size() + vCount);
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

  // Extract unmatched boundary edges via flat sort + adjacent group scan.
  std::sort(dirEdges.begin(), dirEdges.end(),
            [](const DirEdge& x, const DirEdge& y) {
              return x.lo != y.lo ? x.lo < y.lo : x.hi < y.hi;
            });
  struct BoundEdge {
    uint32_t a, b;
    uint32_t idA, idB;
    float3 n;
  };
  std::vector<BoundEdge> edges;
  edges.reserve(dirEdges.size() / 3 + 8);
  for (size_t g = 0; g < dirEdges.size();) {
    const uint32_t lo = dirEdges[g].lo, hi = dirEdges[g].hi;
    int posCnt = 0, negCnt = 0;
    uint32_t posA = 0, posB = 0, negA = 0, negB = 0;
    while (g < dirEdges.size() && dirEdges[g].lo == lo &&
           dirEdges[g].hi == hi) {
      if (dirEdges[g].dir > 0) {
        if (posCnt == 0) posA = dirEdges[g].a, posB = dirEdges[g].b;
        ++posCnt;
      } else {
        if (negCnt == 0) negA = dirEdges[g].a, negB = dirEdges[g].b;
        ++negCnt;
      }
      ++g;
    }
    if (posCnt == negCnt) continue;
    const bool usePos = posCnt > negCnt;
    const uint32_t a = usePos ? posA : negA;
    const uint32_t b = usePos ? posB : negB;
    const uint32_t idA = usePos ? lo : hi;
    const uint32_t idB = usePos ? hi : lo;
    const float dx = m.pos[b].x - m.pos[a].x, dy = m.pos[b].y - m.pos[a].y;
    const float len = std::hypot(dx, dy);
    if (len < 1e-7f) continue;
    const float3 n{dy / len, -dx / len, 0.f};
    edges.push_back({a, b, idA, idB, n});
  }
  if (skipSides && !edges.empty()) {
    std::vector<float2> mids(edges.size()), nrms(edges.size());
    for (size_t i = 0; i < edges.size(); ++i) {
      const BoundEdge& e = edges[i];
      mids[i] = {0.5f * (m.pos[e.a].x + m.pos[e.b].x),
                 0.5f * (m.pos[e.a].y + m.pos[e.b].y)};
      nrms[i] = {e.n.x, e.n.y};
    }
    std::vector<uint8_t> skip;
    skipSides(mids, nrms, skip);
    size_t keep = 0;
    for (size_t i = 0; i < edges.size(); ++i) {
      if (i < skip.size() && skip[i]) continue;
      if (keep != i) edges[keep] = edges[i];
      ++keep;
    }
    edges.resize(keep);
  }

  struct SmoothAcc {
    float3 inNrm{0.f};
    float3 outNrm{0.f};
    uint32_t inCnt = 0;
    uint32_t outCnt = 0;
  };
  std::vector<SmoothAcc> acc(U);
  for (const BoundEdge& e : edges) {
    acc[e.idA].outNrm = e.n, ++acc[e.idA].outCnt;
    acc[e.idB].inNrm = e.n, ++acc[e.idB].inCnt;
  }

  // Emit side strips (`slices` rows from +halfZ to -halfZ): smooth vertex
  // normals across gentle curves (< ~35 deg), crisp flat normals at sharp tips.
  const size_t vertsPerEdge = (size_t)(slices + 1) * 2;
  m.pos.reserve(m.pos.size() + edges.size() * vertsPerEdge);
  m.nrm.reserve(m.nrm.size() + edges.size() * vertsPerEdge);
  m.uv.reserve(m.uv.size() + edges.size() * vertsPerEdge);
  m.idx.reserve(m.idx.size() + edges.size() * (size_t)slices * 6);
  for (const BoundEdge& e : edges) {
    float3 nA = e.n, nB = e.n;
    const SmoothAcc& accA = acc[e.idA];
    if (accA.inCnt == 1 && accA.outCnt == 1 && dot(accA.inNrm, e.n) > 0.82f)
      nA = normalize(accA.inNrm + e.n);
    const SmoothAcc& accB = acc[e.idB];
    if (accB.inCnt == 1 && accB.outCnt == 1 && dot(e.n, accB.outNrm) > 0.82f)
      nB = normalize(e.n + accB.outNrm);
    const uint32_t base = (uint32_t)m.pos.size();
    const float3 &pa = m.pos[e.a], &pb = m.pos[e.b];
    const float2 &uva = m.uv[e.a], &uvb = m.uv[e.b];
    for (int s = 0; s <= slices; ++s) {
      const float z = halfZ * (1.f - 2.f * (float)s / (float)slices);
      m.pos.push_back({pa.x, pa.y, z}), m.nrm.push_back(nA),
          m.uv.push_back(uva);
      m.pos.push_back({pb.x, pb.y, z}), m.nrm.push_back(nB),
          m.uv.push_back(uvb);
    }
    for (int s = 0; s < slices; ++s) {
      const uint32_t r0 = base + (uint32_t)(2 * s);
      const uint32_t r1 = r0 + 2;
      m.idx.push_back(r0);
      m.idx.push_back(r1);
      m.idx.push_back(r1 + 1);
      m.idx.push_back(r0);
      m.idx.push_back(r1 + 1);
      m.idx.push_back(r0 + 1);
    }
  }
}

namespace {
bool contours_from_shape(const Canvas2D* d, tvg::Shape* src,
                         std::vector<std::vector<float>>& out) {
  out.clear();
  if (!d || !src) return false;
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  src->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
  if (!cmds || !pts || cmdsCnt == 0) return false;
  std::vector<std::vector<float2>> rings;
  path_to_rings(cmds, cmdsCnt, pts, rings, ptsCnt);

  // Convert path-space coordinates (y down) to centered stage-space (y up).
  const float ph = d->plainHigh > 0.f ? d->plainHigh : d->canvasHigh;
  if (ph <= 0.f) return false;
  const float pw =
      d->cut ? d->cutW
             : (d->plainHigh > 0.f
                    ? d->ownHalf.x / std::max(d->ownHalf.y, 1e-6f) * ph
                    : d->canvasWide);
  const float scale = d->cut ? d->sheetHigh : (2.f * d->ownHalf.y);
  if (scale <= 0.f) return false;

  for (const auto& ring : rings) {
    if (ring.size() < 3) continue;
    std::vector<float> flat;
    flat.reserve(ring.size() * 2);
    for (const float2& p : ring) {
      const float sx = (p.x - 0.5f * pw) / ph * scale;
      const float sy = (0.5f * ph - p.y) / ph * scale;
      if (!flat.empty() &&
          std::hypot(sx - flat[flat.size() - 2], sy - flat.back()) < 1e-5f)
        continue;
      flat.push_back(sx);
      flat.push_back(sy);
    }
    if (flat.size() >= 6 &&
        std::hypot(flat[0] - flat[flat.size() - 2],
                   flat[1] - flat.back()) < 1e-5f) {
      flat.resize(flat.size() - 2);
    }
    if (flat.size() >= 6) out.push_back(std::move(flat));
  }
  return !out.empty();
}
}  // namespace

bool canvas_vector_contours(const Canvas2D* d,
                            std::vector<std::vector<float>>& out) {
  out.clear();
  if (!d) return false;
  return contours_from_shape(d, d->outline ? d->outline : d->shape, out);
}

namespace {
// Douglas-Peucker simplification for closed 2D rings so curved vector outlines
// yield crisp, low-polygon convex pieces for Jolt without losing concavity.
void rdp_range(const std::vector<float2>& pts, size_t a, size_t b, float eps,
               std::vector<uint8_t>& keep) {
  if (b <= a + 1) return;
  const float2 pa = pts[a], pb = pts[b];
  const float dx = pb.x - pa.x, dy = pb.y - pa.y;
  const float len = std::hypot(dx, dy);
  size_t best = a;
  float bestD = -1.f;
  for (size_t i = a + 1; i < b; ++i) {
    const float d = len > 1e-7f
                        ? std::fabs((pts[i].x - pa.x) * dy -
                                    (pts[i].y - pa.y) * dx) /
                              len
                        : std::hypot(pts[i].x - pa.x, pts[i].y - pa.y);
    if (d > bestD) bestD = d, best = i;
  }
  if (bestD > eps) {
    keep[best] = 1;
    rdp_range(pts, a, best, eps, keep);
    rdp_range(pts, best, b, eps, keep);
  }
}

std::vector<float2> simplify_ring(const std::vector<float2>& ring, float eps) {
  if (ring.size() <= 8 || eps <= 0.f) return ring;
  // Split at the two farthest vertices to preserve closed-loop symmetry.
  size_t i0 = 0, i1 = ring.size() / 2;
  float maxD = -1.f;
  for (size_t i = 1; i < ring.size(); ++i) {
    const float d = std::hypot(ring[i].x - ring[0].x, ring[i].y - ring[0].y);
    if (d > maxD) maxD = d, i1 = i;
  }
  std::vector<uint8_t> keep(ring.size(), 0);
  keep[i0] = keep[i1] = 1;
  rdp_range(ring, i0, i1, eps, keep);
  std::vector<float2> second;
  second.reserve(ring.size() - i1 + 1);
  for (size_t i = i1; i < ring.size(); ++i) second.push_back(ring[i]);
  second.push_back(ring[0]);
  std::vector<uint8_t> keep2(second.size(), 0);
  keep2.front() = keep2.back() = 1;
  rdp_range(second, 0, second.size() - 1, eps, keep2);
  for (size_t k = 1; k + 1 < second.size(); ++k)
    if (keep2[k]) keep[i1 + k] = 1;
  std::vector<float2> out;
  for (size_t i = 0; i < ring.size(); ++i)
    if (keep[i]) out.push_back(ring[i]);
  return out.size() >= 3 ? out : ring;
}
}  // namespace

bool silhouette_polygons_from_raw(const Canvas2D* d,
                                  const std::vector<std::vector<float>>& raw,
                                  int copy, float aboutX, float aboutY,
                                  std::vector<std::vector<float2>>& outPolys) {
  outPolys.clear();
  if (!d || raw.empty()) return false;

  const bool splitCopy = copy >= 0 && (size_t)copy < d->letters.size();
  float sliceX0 = -1e9f, sliceX1 = 1e9f, sliceY0 = -1e9f, sliceY1 = 1e9f;
  if (splitCopy) {
    const float2 cut = d->letters[(size_t)copy];
    const float hx = d->ownHalf.x, hy = d->ownHalf.y;
    if (!d->lettersDown) {
      sliceX0 = (2.f * cut.x - 1.f) * hx;
      sliceX1 = (2.f * cut.y - 1.f) * hx;
      const float pad = std::max(0.01f * (sliceX1 - sliceX0), 1e-4f);
      sliceX0 -= pad;
      sliceX1 += pad;
    } else {
      sliceY1 = (1.f - 2.f * cut.x) * hy;
      sliceY0 = (1.f - 2.f * cut.y) * hy;
      const float pad = std::max(0.01f * (sliceY1 - sliceY0), 1e-4f);
      sliceY0 -= pad;
      sliceY1 += pad;
    }
  }

  std::vector<std::vector<float2>> rings;
  float minX = 1e9f, maxX = -1e9f, minY = 1e9f, maxY = -1e9f;
  for (const auto& flat : raw) {
    if (flat.size() < 6) continue;
    float rMinX = 1e9f, rMaxX = -1e9f, rMinY = 1e9f, rMaxY = -1e9f;
    for (size_t k = 0; k + 1 < flat.size(); k += 2) {
      rMinX = std::min(rMinX, flat[k]);
      rMaxX = std::max(rMaxX, flat[k]);
      rMinY = std::min(rMinY, flat[k + 1]);
      rMaxY = std::max(rMaxY, flat[k + 1]);
    }
    const float midX = 0.5f * (rMinX + rMaxX);
    const float midY = 0.5f * (rMinY + rMaxY);
    if (splitCopy &&
        (midX < sliceX0 || midX > sliceX1 || midY < sliceY0 || midY > sliceY1))
      continue;
    std::vector<float2> ring;
    ring.reserve(flat.size() / 2);
    for (size_t k = 0; k + 1 < flat.size(); k += 2) {
      const float lx = flat[k] - aboutX;
      const float ly = flat[k + 1] - aboutY;
      ring.push_back({lx, ly});
      minX = std::min(minX, lx);
      maxX = std::max(maxX, lx);
      minY = std::min(minY, ly);
      maxY = std::max(maxY, ly);
    }
    if (ring.size() >= 3) rings.push_back(std::move(ring));
  }
  if (rings.empty()) return false;

  const float span = std::max(maxX - minX, maxY - minY);
  const float eps = span * 0.008f;
  TESStesselator* tess = tessNewTess(nullptr);
  for (auto& ring : rings) {
    ring = simplify_ring(ring, eps);
    if (ring.size() >= 3)
      tessAddContour(tess, 2, ring.data(), sizeof(float2), (int)ring.size());
  }
  constexpr int kPolySize = 6;
  const int winding = d->fx.evenOdd ? TESS_WINDING_ODD : TESS_WINDING_NONZERO;
  struct PolyArea {
    float area;
    std::vector<float2> verts;
  };
  std::vector<PolyArea> pieces;
  if (tessTesselate(tess, winding, TESS_POLYGONS, kPolySize, 2, nullptr)) {
    const TESSreal* v = tessGetVertices(tess);
    const TESSindex* elems = tessGetElements(tess);
    const int nElems = tessGetElementCount(tess);
    pieces.reserve((size_t)nElems);
    for (int i = 0; i < nElems; ++i) {
      const TESSindex* p = &elems[i * kPolySize];
      std::vector<float2> poly;
      for (int k = 0; k < kPolySize && p[k] != TESS_UNDEF; ++k) {
        const float2 pt{(float)v[2 * p[k]], (float)v[2 * p[k] + 1]};
        if (!poly.empty() &&
            std::hypot(pt.x - poly.back().x, pt.y - poly.back().y) < 1e-5f)
          continue;
        poly.push_back(pt);
      }
      if (poly.size() < 3) continue;
      float area2 = 0.f;
      for (size_t k = 0; k < poly.size(); ++k) {
        const float2& a = poly[k];
        const float2& b = poly[(k + 1) % poly.size()];
        area2 += a.x * b.y - b.x * a.y;
      }
      const float area = 0.5f * std::fabs(area2);
      if (area < span * span * 1e-5f) continue;
      pieces.push_back({area, std::move(poly)});
    }
  }
  tessDeleteTess(tess);
  if (pieces.empty()) return false;
  if (pieces.size() > 64) {
    std::nth_element(pieces.begin(), pieces.begin() + 64, pieces.end(),
                     [](const PolyArea& a, const PolyArea& b) {
                       return a.area > b.area;
                     });
    pieces.resize(64);
  }
  outPolys.reserve(pieces.size());
  for (auto& p : pieces) outPolys.push_back(std::move(p.verts));
  return !outPolys.empty();
}

bool canvas_silhouette_polygons(const Canvas2D* d, int copy, float aboutX,
                                float aboutY,
                                std::vector<std::vector<float2>>& outPolys) {
  outPolys.clear();
  std::vector<std::vector<float>> raw;
  if (!canvas_vector_contours(d, raw)) return false;
  return silhouette_polygons_from_raw(d, raw, copy, aboutX, aboutY, outPolys);
}

namespace {
bool slice_path_commands(const Canvas2D* d, int copy,
                         const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                         const tvg::Point* pts, uint32_t ptsCnt, double pathW,
                         double pathH, std::vector<tvg::PathCommand>& outCmds,
                         std::vector<tvg::Point>& outPts) {
  if (!d || copy < 0 || (size_t)copy >= d->letters.size()) return false;
  const float2 cut = d->letters[(size_t)copy];
  const bool vertical = d->lettersDown;
  const double lo = (double)cut.x * (vertical ? pathH : pathW);
  const double hi = (double)cut.y * (vertical ? pathH : pathW);
  const double pad = std::max(0.01 * (hi - lo), 1e-3);
  outCmds.clear();
  outPts.clear();
  size_t c = 0, p = 0;
  while (c < cmdsCnt) {
    const size_t cStart = c, pStart = p;
    double minCoord = 1e18, maxCoord = -1e18;
    bool first = true;
    while (c < cmdsCnt) {
      const tvg::PathCommand cmd = cmds[c];
      if (!first && cmd == tvg::PathCommand::MoveTo) break;
      first = false;
      ++c;
      const size_t need = cmd == tvg::PathCommand::CubicTo ? 3
                          : (cmd == tvg::PathCommand::MoveTo ||
                             cmd == tvg::PathCommand::LineTo)
                              ? 1
                              : 0;
      for (size_t k = 0; k < need && p < ptsCnt; ++k, ++p) {
        const double v = vertical ? (double)pts[p].y : (double)pts[p].x;
        minCoord = std::min(minCoord, v);
        maxCoord = std::max(maxCoord, v);
      }
      if (cmd == tvg::PathCommand::Close) break;
    }
    const double mid = 0.5 * (minCoord + maxCoord);
    if (p > pStart && mid >= lo - pad && mid <= hi + pad) {
      outCmds.insert(outCmds.end(), cmds + cStart, cmds + c);
      outPts.insert(outPts.end(), pts + pStart, pts + p);
    }
  }
  return !outCmds.empty() && !outPts.empty();
}

void bend_probe_shape(tvg::Shape* probe, const Canvas2D* d,
                      const PathDeform& deform) {
  const float high = d->plainHigh, side = d->plainSide;
  if (!deform.steps.empty()) {
    apply_path_steps(probe, d->plain, d->plainAt, deform.steps, side, high,
                     d->fine);
  } else {
    std::vector<PathOpStep> legacy;
    if (deform.round > 0.f) legacy.push_back({0, deform.round, 0.f, 0.f});
    if (deform.bloat != 0.f) legacy.push_back({1, deform.bloat, 0.f, 0.f});
    if (deform.zigzag != 0.f)
      legacy.push_back({2, deform.zigzag, deform.ridges, deform.smooth});
    if (deform.offset != 0.f) legacy.push_back({3, deform.offset, 0.f, 0.f});
    apply_path_steps(probe, d->plain, d->plainAt, legacy, side, high, d->fine);
  }
}
}  // namespace

bool canvas_path_at(const Canvas2D* d, const PathDeform& deform, int copy,
                    std::vector<tvg::PathCommand>& outCmds,
                    std::vector<tvg::Point>& outPts, double* pathW,
                    double* pathH, double* sheetH) {
  outCmds.clear();
  outPts.clear();
  if (!d || d->plainHigh <= 0.f) return false;
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  tvg::Shape* probe = nullptr;
  if (d->cut && d->outline && d->sheetHigh > 0.f) {
    d->outline->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
    *pathW = d->cutW;
    *pathH = d->plainHigh;
    *sheetH = d->sheetHigh;
  } else {
    if (!d->plain.empty() && !d->plainAt.empty() &&
        !deform.matches(d->bent, d->bentSteps)) {
      probe = tvg::Shape::gen();
      bend_probe_shape(probe, d, deform);
      probe->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
    } else if (d->shape) {
      d->shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
    }
    if ((!cmds || !pts || cmdsCnt == 0 || ptsCnt == 0) && !d->plain.empty() &&
        !d->plainAt.empty()) {
      cmds = d->plain.data();
      cmdsCnt = (uint32_t)d->plain.size();
      pts = d->plainAt.data();
      ptsCnt = (uint32_t)d->plainAt.size();
    }
    *pathW = d->plainHigh * (d->wideBy > 0.f ? d->wideBy : 1.f);
    *pathH = d->plainHigh;
    *sheetH = std::max(1e-4, 2.0 * (double)d->ownHalf.y);
  }
  bool ok = false;
  if (cmds && pts && cmdsCnt > 0 && ptsCnt > 0) {
    if (copy >= 0 && (size_t)copy < d->letters.size()) {
      ok = slice_path_commands(d, copy, cmds, cmdsCnt, pts, ptsCnt, *pathW,
                               *pathH, outCmds, outPts);
    }
    if (!ok) {
      outCmds.assign(cmds, cmds + cmdsCnt);
      outPts.assign(pts, pts + ptsCnt);
      ok = true;
    }
  }
  if (probe) tvg::Paint::rel(probe);
  return ok;
}

bool canvas_silhouette_polygons_bent(
    const Canvas2D* d, int copy, float aboutX, float aboutY,
    const PathDeform& deform,
    std::vector<std::vector<float2>>& outPolys) {
  outPolys.clear();
  if (!d) return false;
  if (d->cut || d->plain.empty() || d->plainAt.empty() ||
      deform.matches(d->bent, d->bentSteps))
    return canvas_silhouette_polygons(d, copy, aboutX, aboutY, outPolys);
  tvg::Shape* probe = tvg::Shape::gen();
  bend_probe_shape(probe, d, deform);
  std::vector<std::vector<float>> raw;
  const bool got = contours_from_shape(d, probe, raw);
  tvg::Paint::rel(probe);
  if (!got) return false;
  return silhouette_polygons_from_raw(d, raw, copy, aboutX, aboutY, outPolys);
}

bool canvas_sketch_polygons(Canvas2D* d, int frame, double at, float aboutX,
                            float aboutY,
                            std::vector<std::vector<float2>>& outPolys) {
  outPolys.clear();
  if (!d || !d->sketch || d->canvasWide <= 0.f || d->canvasHigh <= 0.f)
    return false;
  const double prevNow = d->sketchNow;
  d->sketchNow = at;
  const std::vector<double> o = d->sketch(std::max(0, frame), -1);
  d->sketchNow = prevNow;
  if (o.size() <= 1) return false;

  const float sc = d->sketchScale > 0.f ? d->sketchScale : 1.f;
  const float cw = d->canvasWide, ch = d->canvasHigh;
  const float hx = d->ownHalf.x > 0.f ? d->ownHalf.x : 0.5f;
  const float hy = d->ownHalf.y > 0.f ? d->ownHalf.y : 0.5f;
  auto to_local = [&](float px, float py) -> float2 {
    return {(px * sc / cw * 2.f - 1.f) * hx,
            (1.f - py * sc / ch * 2.f) * hy};
  };

  std::vector<std::vector<float>> raw;
  for (size_t i = 1; i + 12 <= o.size();) {
    const double* p = &o[i];
    const size_t n = (size_t)p[9], more = (size_t)p[10];
    const double *q = p + 12, *end = q + n;
    if (i + 12 + n + more > o.size()) break;
    const int kind = (int)p[0];
    const double alpha = p[4];
    if ((kind == 1 || kind == 2) && alpha > 5.0 && n >= 3) {
      std::vector<tvg::PathCommand> cmds;
      std::vector<tvg::Point> pts;
      const double* cur = q;
      while (cur < end) {
        switch ((int)*cur) {
          case 0:
            if (cur + 3 > end) { cur = end; break; }
            cmds.push_back(tvg::PathCommand::MoveTo);
            pts.push_back({(float)cur[1], (float)cur[2]});
            cur += 3;
            break;
          case 1:
            if (cur + 3 > end) { cur = end; break; }
            cmds.push_back(tvg::PathCommand::LineTo);
            pts.push_back({(float)cur[1], (float)cur[2]});
            cur += 3;
            break;
          case 2:
            if (cur + 7 > end) { cur = end; break; }
            cmds.push_back(tvg::PathCommand::CubicTo);
            pts.push_back({(float)cur[1], (float)cur[2]});
            pts.push_back({(float)cur[3], (float)cur[4]});
            pts.push_back({(float)cur[5], (float)cur[6]});
            cur += 7;
            break;
          default:
            cmds.push_back(tvg::PathCommand::Close);
            cur += 1;
            break;
        }
      }
      if (!cmds.empty() && !pts.empty()) {
        std::vector<std::vector<float2>> rings;
        path_to_rings(cmds.data(), (uint32_t)cmds.size(), pts.data(), rings,
                      (uint32_t)pts.size());
        if (kind == 1) {
          for (const auto& ring : rings) {
            if (ring.size() < 3) continue;
            float minX = 1e9f, maxX = -1e9f, minY = 1e9f, maxY = -1e9f;
            for (const float2& v : ring) {
              minX = std::min(minX, v.x * sc);
              maxX = std::max(maxX, v.x * sc);
              minY = std::min(minY, v.y * sc);
              maxY = std::max(maxY, v.y * sc);
            }
            // Skip full-canvas background() clears so they never turn the
            // entire canvas into one solid immovable block.
            if ((maxX - minX) >= 0.94f * cw && (maxY - minY) >= 0.94f * ch)
              continue;
            std::vector<float> flat;
            flat.reserve(ring.size() * 2);
            for (const float2& v : ring) {
              const float2 lp = to_local(v.x, v.y);
              flat.push_back(lp.x);
              flat.push_back(lp.y);
            }
            if (flat.size() >= 6) raw.push_back(std::move(flat));
          }
        } else if (kind == 2 && p[6] >= 2.0) {
          // Thicken stroked curves/lines (p[6] = strokeWidth) into ribbon
          // polygons so moving p5.js lines/bars collide cleanly in Jolt.
          const float halfW = 0.5f * (float)p[6];
          for (const auto& ring : rings) {
            if (ring.size() < 2) continue;
            for (size_t k = 0; k + 1 < ring.size(); ++k) {
              const float2 a = ring[k], b = ring[k + 1];
              const float dx = b.x - a.x, dy = b.y - a.y;
              const float len = std::hypot(dx, dy);
              if (len < 1e-3f) continue;
              const float nx = -dy / len * halfW, ny = dx / len * halfW;
              const float2 q0 = to_local(a.x + nx, a.y + ny);
              const float2 q1 = to_local(b.x + nx, b.y + ny);
              const float2 q2 = to_local(b.x - nx, b.y - ny);
              const float2 q3 = to_local(a.x - nx, a.y - ny);
              raw.push_back({q0.x, q0.y, q1.x, q1.y, q2.x, q2.y, q3.x, q3.y});
            }
          }
        }
      }
    }
    i += 12 + n + more;
  }
  if (raw.empty()) return false;
  return silhouette_polygons_from_raw(d, raw, -1, aboutX, aboutY, outPolys);
}

bool canvas_contours_to_polygons(
    const std::vector<std::vector<std::pair<double, double>>>& normContours,
    float halfW, float halfH, float aboutX, float aboutY,
    std::vector<std::vector<float2>>& outPolys) {
  outPolys.clear();
  if (normContours.empty() || halfW <= 0.f || halfH <= 0.f) return false;
  std::vector<std::vector<float2>> rings;
  float minX = 1e9f, maxX = -1e9f, minY = 1e9f, maxY = -1e9f;
  for (const auto& c : normContours) {
    if (c.size() < 3) continue;
    std::vector<float2> ring;
    ring.reserve(c.size());
    for (const auto& [nx, ny] : c) {
      const float lx = ((float)nx * 2.f - 1.f) * halfW - aboutX;
      const float ly = (1.f - (float)ny * 2.f) * halfH - aboutY;
      ring.push_back({lx, ly});
      minX = std::min(minX, lx);
      maxX = std::max(maxX, lx);
      minY = std::min(minY, ly);
      maxY = std::max(maxY, ly);
    }
    if (ring.size() >= 3) rings.push_back(std::move(ring));
  }
  if (rings.empty()) return false;

  const float span = std::max(maxX - minX, maxY - minY);
  const float eps = span * 0.008f;
  TESStesselator* tess = tessNewTess(nullptr);
  for (auto& ring : rings) {
    ring = simplify_ring(ring, eps);
    if (ring.size() >= 3)
      tessAddContour(tess, 2, ring.data(), sizeof(float2), (int)ring.size());
  }
  constexpr int kPolySize = 6;
  const int ok = tessTesselate(tess, TESS_WINDING_NONZERO, TESS_POLYGONS,
                               kPolySize, 2, nullptr);
  if (ok) {
    const float* verts = tessGetVertices(tess);
    const TESSindex* elems = tessGetElements(tess);
    const int nElems = tessGetElementCount(tess);
    outPolys.reserve((size_t)nElems);
    for (int i = 0; i < nElems; ++i) {
      const TESSindex* p = &elems[i * kPolySize];
      std::vector<float2> poly;
      for (int k = 0; k < kPolySize && p[k] != TESS_UNDEF; ++k)
        poly.push_back({verts[p[k] * 2], verts[p[k] * 2 + 1]});
      if (poly.size() >= 3) outPolys.push_back(std::move(poly));
    }
  }
  tessDeleteTess(tess);
  return !outPolys.empty();
}

}  // namespace motolii
