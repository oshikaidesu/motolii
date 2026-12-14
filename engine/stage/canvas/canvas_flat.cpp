// Cut flat-shape meshes, path deformation pipeline, cut cache, and per-layer Lottie sheets.
#include "stage/canvas/canvas_flat.h"

#include <algorithm>
#include <array>
#include <cmath>

#include "base/hash.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_vector.h"
#include "stage/canvas/path_operations.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

struct OutlinePath {
  const tvg::PathCommand* cmds = nullptr;
  const tvg::Point* pts = nullptr;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
};

OutlinePath outline_path(tvg::Shape* o) {
  OutlinePath r;
  o->path(&r.cmds, &r.cmdsCnt, &r.pts, &r.ptsCnt);
  return r;
}

void outline_put(tvg::Shape* o, const std::vector<tvg::PathCommand>& c,
                 const std::vector<tvg::Point>& p) {
  o->reset();
  o->appendPath(c.data(), (uint32_t)c.size(), p.data(), (uint32_t)p.size());
}

void outline_put_or_reset(tvg::Shape* o, const std::vector<tvg::PathCommand>& c,
                          const std::vector<tvg::Point>& p) {
  if (c.empty())
    o->reset();
  else
    outline_put(o, c, p);
}

uint64_t path_hash(const tvg::PathCommand* cmds, uint32_t cmdsCnt,
                   const tvg::Point* pts, uint32_t ptsCnt) {
  uint64_t h = fnv1a64(&cmdsCnt, sizeof cmdsCnt);
  fnv1a64_mix(h, &ptsCnt, sizeof ptsCnt);
  if (cmds && cmdsCnt) fnv1a64_mix(h, cmds, (size_t)cmdsCnt * sizeof(*cmds));
  if (pts && ptsCnt) fnv1a64_mix(h, pts, (size_t)ptsCnt * sizeof(*pts));
  return h;
}

std::atomic<size_t> cuts_held{0};
constexpr size_t cuts_most = 256ull << 20;

uint64_t cut_key(float3 trim, const std::array<float, 12>& bend,
                 const std::vector<PathOpStep>& steps,
                 const Canvas2D::Other& join, const Canvas2D::Other& morph,
                 const Canvas2D::Other& trace, float edgeWide, int zSlices) {
  uint64_t h = fnv1a64(&trim, sizeof trim);
  fnv1a64_mix(h, &edgeWide, sizeof edgeWide);
  fnv1a64_mix(h, &zSlices, sizeof zSlices);
  fnv1a64_mix(h, bend.data(), sizeof bend);
  if (!steps.empty()) fnv1a64_mix(h, steps.data(), steps.size() * sizeof(PathOpStep));
  for (const Canvas2D::Other* o : {&join, &morph, &trace}) {
    fnv1a64_mix(h, &o->how, sizeof o->how);
    fnv1a64_mix(h, &o->much, sizeof o->much);
    fnv1a64_mix(h, o->by.data(), o->by.size() * sizeof(tvg::PathCommand));
    fnv1a64_mix(h, o->at.data(), o->at.size() * sizeof(tvg::Point));
  }
  return h;
}

}  // namespace

bool apply_path_steps(tvg::Shape* outShape,
                      std::vector<tvg::PathCommand> pathBy,
                      std::vector<tvg::Point> pathAt,
                      const std::vector<PathOpStep>& steps, float side,
                      float high, float fine) {
  bool lastVoxel = false;
  for (const PathOpStep& st : steps) {
    if (pathBy.empty()) break;
    std::vector<tvg::PathCommand> nextBy;
    std::vector<tvg::Point> nextAt;
    const auto* bc = pathBy.data();
    const auto bn = (uint32_t)pathBy.size();
    const auto* ap = pathAt.data();
    const auto an = (uint32_t)pathAt.size();
    auto bend = [&](int kind, float a, float b = 0.f, float c = 0.f) {
      return tvg_bend_one(bc, bn, ap, an, kind, a, b, c, nextBy, nextAt);
    };
    bool ok = false;
    switch (st.kind) {
      case 0:
        if (st.a > 0.f) ok = bend(0, std::clamp(st.a, 0.f, 0.5f) * side);
        break;
      case 1:
        if (st.a != 0.f) ok = bend(1, 100.f * std::clamp(st.a, -4.f, 4.f));
        break;
      case 2:
        if (st.a != 0.f)
          ok = bend(2, std::clamp(st.a, -4.f, 4.f) * high, st.b, st.c);
        break;
      case 3:
        if (st.a != 0.f) ok = bend(3, std::clamp(st.a, -4.f, 4.f) * high);
        break;
      case 4:
        if (st.a > 0.f)
          ok = sk_rough(bc, bn, ap, an, std::max(st.b, 0.005f) * high,
                        std::min(st.a, 0.5f) * high,
                        (uint32_t)std::max(0, (int)std::floor(st.c)), nextBy,
                        nextAt);
        break;
      case 5:
        if (st.a >= 2.f)
          ok = sk_resample(bc, bn, ap, an, std::min((int)st.a, 2048), nextBy,
                           nextAt);
        break;
      case 6:
        if (st.a > 0.f) {
          sk_voxel(bc, bn, ap, an, st.a * high, nextBy, nextAt);
          pathBy = std::move(nextBy), pathAt = std::move(nextAt);
          lastVoxel = !pathBy.empty();
          continue;
        }
        break;
      case 7:
        if (st.a > 0.f) ok = sk_smooth(bc, bn, ap, an, st.a, nextBy, nextAt);
        break;
    }
    if (ok) {
      pathBy = std::move(nextBy), pathAt = std::move(nextAt);
      lastVoxel = false;
    }
  }
  tvg_finalize_path(outShape, pathBy.data(), (uint32_t)pathBy.size(),
                    pathAt.data(), (uint32_t)pathAt.size(),
                    lastVoxel ? 0.f : fine);
  return lastVoxel;
}

Canvas2D::Cuts::~Cuts() { cuts_held -= bytes; }

Canvas2D* flat_mesh(Stage& s, const char* form, float wide, const mat4f& place,
                    float high, float3 colour, const char* lay, float4 edge,
                    const Canvas2DFx& fx, float points, float inner,
                    float round) {
  const int h = 1024, w = std::max(2, (int)std::lround(1024.f * wide));
  Canvas2D* d = new Canvas2D;
  d->fx = fx, d->cutW = (float)w, d->sheetHigh = high, d->hollow = fx.hollow;
  const float in = std::round(
      0.5f * std::min(edge.w * (float)h, 0.5f * (float)std::min(w, h)));
  d->edgeWide = 2.f * in;
  d->outline = tvg::Shape::gen();
  // Negative fine subdivides curves only; straight lines stay whole.
  flat_path(d, d->outline, form, w, h, in, points, inner, round,
            -(float)h / 64.f);
  ++d->outlineRev;
  d->sheet = new Mesh;
  // Per-attribute GPU buffers let 3D point modifiers deform extruded meshes on GPU.
  if (fx.thick) d->sheet->objects = true;
  const std::vector<uint32_t> ends = shape_cut(d, 0.f, 1.f, true);
  d->cut = true, d->wideBy = wide;
  d->ownHalf = {0.5f * high * wide, 0.5f * high};
  if (fx.thick) d->boxed = float3{0.5f * high * wide, 0.5f * high, 0.1f * high};
  return canvas_attach_cut_mesh(s, d, place, ends, colour, lay, edge, fx)
             ? d
             : nullptr;
}

bool flat_recolor(Canvas2D* d, bool edge, float3 colour) {
  if (!d) return false;
  if (d->cut) return canvas_recolor_cut_mesh(d, edge, colour);
  if (d->vector) return vector_sync_color(d, edge, colour);
  return false;
}

void apply_shape_deformation(Canvas2D* d, tvg::Shape* target,
                             const std::array<float, 12>& normBend,
                             const std::vector<PathOpStep>& steps,
                             const Canvas2D::Other& join,
                             const Canvas2D::Other& morph,
                             const Canvas2D::Other& trace) {
  d->bentVoxel = false;
  const float high = d->plainHigh;
  const bool traces = !trace.by.empty();
  std::vector<tvg::PathCommand> pathBy = traces ? trace.by : d->plain;
  std::vector<tvg::Point> pathAt = traces ? trace.at : d->plainAt;
  if (!steps.empty()) {
    d->bentVoxel =
        apply_path_steps(target, std::move(pathBy), std::move(pathAt), steps,
                         d->plainSide, high, d->fine);
  } else {
    std::vector<PathOpStep> legacy;
    if (normBend[10] > 0.f) legacy.push_back({7, normBend[10], 0.f, 0.f});
    if (normBend[8] >= 2.f) legacy.push_back({5, normBend[8], 0.f, 0.f});
    if (normBend[0] > 0.f) legacy.push_back({0, normBend[0], 0.f, 0.f});
    if (normBend[1] != 0.f) legacy.push_back({1, normBend[1], 0.f, 0.f});
    if (normBend[2] != 0.f)
      legacy.push_back({2, normBend[2], normBend[3], normBend[4]});
    if (normBend[5] != 0.f) legacy.push_back({3, normBend[5], 0.f, 0.f});
    if (normBend[6] > 0.f)
      legacy.push_back({4, normBend[6], normBend[7], normBend[11]});
    apply_path_steps(target, std::move(pathBy), std::move(pathAt), legacy,
                     d->plainSide, high, d->fine);
  }
  if (morph.much > 0.f) {
    const auto [cmds, pts, cmdsCnt, ptsCnt] = outline_path(target);
    const uint64_t hA = path_hash(cmds, cmdsCnt, pts, ptsCnt);
    const uint64_t hB = path_hash(morph.by.data(), (uint32_t)morph.by.size(),
                                  morph.at.data(), (uint32_t)morph.at.size());
    if (!d->morphCache.valid || d->morphCache.hashA != hA ||
        d->morphCache.hashB != hB) {
      d->morphCache.prepared = sk_morph_prepare(
          cmds, cmdsCnt, pts, ptsCnt, morph.by.data(),
          (uint32_t)morph.by.size(), morph.at.data(),
          (uint32_t)morph.at.size());
      d->morphCache.hashA = hA, d->morphCache.hashB = hB;
      d->morphCache.valid = true;
    }
    const PreparedMorph& prep = d->morphCache.prepared;
    std::vector<tvg::PathCommand> c;
    std::vector<tvg::Point> p;
    if (morph.how > 1) {
      std::vector<tvg::PathCommand> all;
      std::vector<tvg::Point> at;
      all.reserve(prep.contours.size() * (size_t)(PreparedMorph::kSamples + 1) *
                  (size_t)morph.how);
      at.reserve(prep.contours.size() * (size_t)PreparedMorph::kSamples *
                 (size_t)morph.how);
      for (int k = 0; k < morph.how; ++k)
        if (sk_morph_eval(prep, (float)k / (float)(morph.how - 1), c, p))
          all.insert(all.end(), c.begin(), c.end()),
              at.insert(at.end(), p.begin(), p.end());
      if (!all.empty()) outline_put(target, all, at);
    } else if (sk_morph_eval(prep, std::min(morph.much, 1.f), c, p)) {
      outline_put(target, c, p);
    }
    d->bentVoxel = false;
  }
  if (join.how >= 0) {
    const auto [cmds, pts, cmdsCnt, ptsCnt] = outline_path(target);
    std::vector<tvg::PathCommand> c;
    std::vector<tvg::Point> p;
    sk_op(join.how, cmds, cmdsCnt, pts, ptsCnt, join.by.data(),
          (uint32_t)join.by.size(), join.at.data(), (uint32_t)join.at.size(), c,
          p);
    outline_put_or_reset(target, c, p);
    d->bentVoxel = false;
  }
  if (steps.empty() && normBend[9] > 0.f) {
    const auto [cmds, pts, cmdsCnt, ptsCnt] = outline_path(target);
    std::vector<tvg::PathCommand> c;
    std::vector<tvg::Point> p;
    sk_voxel(cmds, cmdsCnt, pts, ptsCnt, normBend[9] * high, c, p);
    outline_put_or_reset(target, c, p);
    d->bentVoxel = !c.empty();
  }
  ++d->outlineRev;
}

void cut_at(Stage& s, Canvas2D* d, float3 trim,
            const std::array<float, 12>& bend, Canvas2D::Other join,
            Canvas2D::Other morph, Canvas2D::Other trace,
            const std::vector<PathOpStep>& steps, float edgeWide,
            int wantZSlices) {
  if (join.how < 0 || join.by.empty()) join = {};
  if (morph.much <= 0.f || morph.by.empty()) morph = {};
  if (trace.by.empty()) trace = {};
  std::array<float, 12> normBend = bend;
  if (normBend[2] == 0.f) normBend[3] = 0.f, normBend[4] = 0.f;
  if (normBend[6] <= 0.f) normBend[7] = 0.f, normBend[11] = 0.f;
  const float wantEdge = edgeWide >= 0.f ? edgeWide : d->edgeWide;
  const int nextSlices = d->fx.thick ? std::clamp(wantZSlices, 1, 32) : 1;
  const bool edgeChanged = std::fabs(wantEdge - d->edgeWide) > 1e-4f;
  const bool slicesChanged = nextSlices != d->zSlices;
  const bool joins =
      !(join == d->joined) || !(morph == d->morphed) || !(trace == d->traced);
  if (!d->cut || !d->outline ||
      (trim == d->trimmed && normBend == d->bent && steps == d->bentSteps &&
       !joins && !edgeChanged && !slicesChanged))
    return;
  const uint64_t key =
      cut_key(trim, normBend, steps, join, morph, trace, wantEdge, nextSlices);
  if (const auto cached = d->cuts.all.find(key); cached != d->cuts.all.end()) {
    const Canvas2D::Cut& c = cached->second;
    d->trimmed = trim, d->bent = normBend, d->bentSteps = steps,
    d->edgeWide = wantEdge, d->zSlices = nextSlices,
    d->bentVoxel = steps.empty() ? normBend[9] > 0.f
                                 : (steps.back().kind == 6 && steps.back().a > 0.f),
    d->joined = std::move(join), d->morphed = std::move(morph),
    d->traced = std::move(trace);
    outline_put(d->outline, c.by, c.at);
    ++d->outlineRev;
    Mesh& m = *d->sheet;
    m.pos = c.pos, m.nrm = c.nrm, m.uv = c.uv, m.idx = c.idx;
    d->fillPoints = c.fillPoints, d->fillEnd = c.fillEnd;
    reshape(s, d->sheet, c.ends);
    return;
  }
  const bool refillTrim = !d->hollow && !(trim == d->trimmed);
  d->trimmed = trim, d->edgeWide = wantEdge, d->zSlices = nextSlices;
  const bool rebend = normBend != d->bent || steps != d->bentSteps || joins,
             refill = rebend || refillTrim || slicesChanged;
  if (rebend) {
    d->bent = normBend, d->bentSteps = steps, d->joined = join,
    d->morphed = morph, d->traced = trace;
    apply_shape_deformation(d, d->outline, normBend, steps, join, morph, trace);
  }
  const float from = std::clamp(trim.y, 0.f, 1.f) + trim.z,
              to = 1.f - std::clamp(trim.x, 0.f, 1.f) + trim.z;
  const std::vector<uint32_t> ends = shape_cut(d, from, to, refill);
  reshape(s, d->sheet, ends);
  Canvas2D::Cut c;
  const auto [cmds, pts, cmdsCnt, ptsCnt] = outline_path(d->outline);
  const Mesh& m = *d->sheet;
  c.bytes = cmdsCnt * sizeof *cmds + ptsCnt * sizeof *pts +
            m.pos.size() * (2 * sizeof(float3) + sizeof(float2)) +
            m.idx.size() * sizeof(uint32_t) + 128;
  while (cuts_held + c.bytes > cuts_most && !d->cuts.order.empty()) {
    const auto old = d->cuts.all.find(d->cuts.order.front());
    d->cuts.order.pop_front();
    if (old == d->cuts.all.end()) continue;
    d->cuts.bytes -= old->second.bytes, cuts_held -= old->second.bytes;
    d->cuts.all.erase(old);
  }
  if (cuts_held + c.bytes > cuts_most) return;
  c.by.assign(cmds, cmds + cmdsCnt), c.at.assign(pts, pts + ptsCnt),
      c.pos = m.pos, c.nrm = m.nrm, c.uv = m.uv, c.idx = m.idx, c.ends = ends,
      c.fillPoints = d->fillPoints, c.fillEnd = d->fillEnd;
  d->cuts.bytes += c.bytes, cuts_held += c.bytes;
  d->cuts.order.push_back(key);
  d->cuts.all.emplace(key, std::move(c));
}

bool canvas_update_plain_svg(Stage& s, Canvas2D* d, const char* svgData) {
  if (!d || !svgData || !*svgData || d->plainHigh <= 0.f) return false;
  if (!d->cut && !d->shape) return false;
  std::vector<tvg::PathCommand> c;
  std::vector<tvg::Point> p;
  if (!sk_svg(svgData, c, p)) return false;
  const float h = d->plainHigh;
  const float w = d->cut
                      ? d->cutW
                      : (d->vector && d->canvasWide > 0.f
                             ? d->canvasWide
                             : (d->ownHalf.y > 0.f
                                    ? h * d->ownHalf.x / d->ownHalf.y
                                    : h));
  const float cx = 0.5f * w, cy = 0.5f * h;
  for (tvg::Point& at : p) at = {cx + at.x * h, cy + at.y * h};
  d->plain = std::move(c), d->plainAt = std::move(p);
  d->morphCache = {};
  cuts_held -= d->cuts.bytes;
  d->cuts.bytes = 0, d->cuts.all.clear(), d->cuts.order.clear();
  ++d->outlineRev;
  const auto bend = d->bent;
  const auto steps = d->bentSteps;
  // Force rebend/retessellate against the replaced plain path.
  d->bent[0] = -1.f;
  if (d->cut && d->outline) {
    cut_at(s, d, d->trimmed, bend, d->joined, d->morphed, d->traced, steps,
           d->edgeWide, d->zSlices);
  } else {
    bend_at(s, d, bend[0], bend[1], bend[2], bend[3], bend[4], bend[5], steps);
  }
  return true;
}

Canvas2D* layer_canvas(Stage& s, const char* file, uint32_t id, float pixel,
                       float4* box) {
  if (!s.dawn_device()) return nullptr;
  float4 found{0.f};
  tvg::Initializer::init(0);
  tvg::Animation* look = tvg::LottieAnimation::gen();
  // ThorVG builds a frame only when switching frames, so visit frame 1 before 0.
  if (look->picture()->load(file) == tvg::Result::Success &&
      (look->frame(1.f), look->frame(0.f), true))
    if (const tvg::Paint* one = look->picture()->paint(id)) {
      tvg::Paint* copy = one->duplicate();
      copy->transform(tvg::Matrix{1, 0, 0, 0, 1, 0, 0, 0, 1});
      copy->bounds(&found.x, &found.y, &found.z, &found.w);
      tvg::Paint::rel(copy);
    }
  delete look;
  if (found.z <= 0.f || found.w <= 0.f) return nullptr;
  *box = found;
  const float sharp = std::max(1.f, 512.f / found.w);
  return place_canvas(
      s,
      [&](Canvas2D* d, int* w, int* h) -> tvg::Paint* {
        d->source = tvg::LottieAnimation::gen();
        if (d->source->picture()->load(file) != tvg::Result::Success)
          return nullptr;
        d->source->frame(1.f);  // Force subsequent frame(0) to build.
        d->layerId = id;
        d->fit = tvg::Matrix{
            sharp, 0, -found.x * sharp, 0, sharp, -found.y * sharp, 0, 0, 1};
        *w = std::max(2, (int)std::ceil(found.z * sharp)),
        *h = std::max(2, (int)std::ceil(found.w * sharp));
        d->holder = tvg::Scene::gen();
        return d->holder;
      },
      mat4f{}, found.w* pixel, float3{-1.f}, true, nullptr);
}

std::vector<uint32_t> canvas_deep(Stage& s, Canvas2D* d) {
  std::vector<uint32_t> ids;
  tvg::LottieAnimation* film = d ? d->lottie : nullptr;
  if (!film) return ids;
  auto* walk = tvg::Accessor::gen();
  walk->set(
      film->picture(),
      [&](const tvg::Paint* one, void*) {
        float n[19];
        uint32_t above = 0;
        int kind = 0;
        if (one->id &&
            film->pose(one->id, n, &above, &kind) == tvg::Result::Success &&
            kind == 1 &&
            std::find(ids.begin(), ids.end(), one->id) == ids.end())
          ids.push_back(one->id);
        return true;
      },
      nullptr);
  delete walk;
  d->deep = ids;
  return ids;
}

void layer_at(Stage& s, Canvas2D* d, float frame) {
  if (!d || !d->source) return;
  d->source->frame(frame);
  d->holder->remove();
  if (const tvg::Paint* one = d->source->picture()->paint(d->layerId)) {
    tvg::Paint* copy = one->duplicate();
    copy->transform(d->fit);
    d->holder->add(copy);
  }
  canvas_redraw_now(d);
  canvas_refresh_mips(s, d);
}

void canvas_off(Stage& s, Canvas2D* d) {
  s.playing.erase(d);
  s.beforeFilament.erase(d);
  vector_unregister(s, d);
  edge_off(s, d);
  take_off(s, d->sheet);
  delete d->sheet;
  d->sheet = nullptr, d->look = nullptr, d->edgeLook = nullptr;
  const bool hadCanvas = d->canvas != nullptr;
  delete d->canvas, delete d->source, delete d->film;
  if (!hadCanvas && d->shape) tvg::Paint::rel(d->shape), d->shape = nullptr;
  if (d->outline) tvg::Paint::rel(d->outline);
  d->canvas = nullptr, d->source = nullptr, d->film = nullptr,
  d->outline = nullptr;
  if (d->texture) {
    stage_destroy_texture(s, d->texture);
    filament_sync_submit(s);
  }
  release_wgpu_texture(s.dawn.get(), d->target);
  delete d;
}

}  // namespace motolii
