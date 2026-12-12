// Core Skia Graphite vector shapes, sheet bounds, live sync, GPU resource
// lifecycle, and continuous scene rasterizer.
#include "stage/canvas/canvas_vector_internal.h"

#include <filament/Engine.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderableManager.h>
#include <filament/TextureSampler.h>
#include <filament/TransformManager.h>
#include <include/core/SkCanvas.h>
#include <include/core/SkColor.h>
#include <include/core/SkImage.h>
#include <include/core/SkM44.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPixmap.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <functional>
#include <memory>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "base/runtime_errors.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/image_pixels.h"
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

namespace {

constexpr uint32_t kQuantStep = 64u;
constexpr uint32_t kMaxLocalDim = 4096u;

uint32_t quant_up(uint32_t v, uint32_t cap) {
  const uint32_t q = ((v + kQuantStep - 1u) / kQuantStep) * kQuantStep;
  return std::clamp(q, 16u, std::max(16u, cap));
}

mat4f vec_to_model_matrix(const VectorScene& v) {
  const float halfY = 0.5f * v.sheetHigh;
  const float halfX =
      0.5f * v.sheetHigh * (v.logicalW / std::max(v.logicalH, 1e-6f));
  return mat4f(
      float4{2.f * halfX / std::max(v.logicalW, 1e-6f), 0.f, 0.f, 0.f},
      float4{0.f, -2.f * halfY / std::max(v.logicalH, 1e-6f), 0.f, 0.f},
      float4{0.f, 0.f, 1.f, 0.f}, float4{-halfX, halfY, 0.f, 1.f});
}

bool can_expand_sheet(const Canvas2D* d, const VectorScene& v) {
  return v.screenSpace ||
         (!v.fx.thick && !v.fx.bevel && !v.fx.split && d->letters.empty());
}

// Updates `d->sheet` 4 corners to cover the current logical bounds + stroke
// reach without changing the logical anchor or reallocating any texture.
void update_sheet_bounds(Stage& s, Canvas2D* d, VectorScene& v) {
  if (!d || !d->sheet || d->sheet->pos.size() < 4 || !can_expand_sheet(d, v))
    return;
  float minX = 0.f, minY = 0.f, maxX = v.logicalW, maxY = v.logicalH;
  SkRect tightBounds = SkRect::MakeEmpty();
  float strokeVisualOut = 0.f;
  const bool hasMainPath =
      v.kind == VectorScene::Kind::Path && !v.path.isEmpty();
  const bool hasExtraText =
      v.kind == VectorScene::Kind::Path &&
      (!v.textColorLayers.empty() || !v.textSvgGlyphs.empty() ||
       (v.textBgColor[3] > 0.f && !v.textBgRects.empty()));
  const bool hasPathBounds = hasMainPath || hasExtraText;
  if (hasMainPath) {
    tightBounds = v.path.computeTightBounds();
    float maxOut = 0.f;
    bool hasMiter = false;
    vector_detail::compute_stroke_reach(v, maxOut, hasMiter, &strokeVisualOut);
    const float reach =
        maxOut > 0.f ? maxOut * (hasMiter ? 4.f : 1.f) + 2.f : 0.f;
    minX = std::min(minX, tightBounds.left() - reach);
    minY = std::min(minY, tightBounds.top() - reach);
    maxX = std::max(maxX, tightBounds.right() + reach);
    maxY = std::max(maxY, tightBounds.bottom() + reach);
  }
  if (hasExtraText) {
    auto join_rect = [&](const SkRect& r) {
      if (r.isEmpty()) return;
      if (tightBounds.isEmpty())
        tightBounds = r;
      else
        tightBounds.join(r);
      minX = std::min(minX, r.left());
      minY = std::min(minY, r.top());
      maxX = std::max(maxX, r.right());
      maxY = std::max(maxY, r.bottom());
    };
    if (v.textBgColor[3] > 0.f) {
      for (const auto& br : v.textBgRects)
        join_rect(SkRect::MakeXYWH(br[0], br[1], br[2], br[3]));
    }
    for (const auto& cl : v.textColorLayers) {
      if (!cl.path.isEmpty()) join_rect(cl.path.computeTightBounds());
    }
    for (const auto& sg : v.textSvgGlyphs) {
      if (sg.size > 0.f)
        join_rect(SkRect::MakeLTRB(sg.x, sg.y - sg.size, sg.x + sg.size,
                                   sg.y + 0.25f * sg.size));
    }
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
  if (hasPathBounds && !tightBounds.isEmpty()) {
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
      release_wgpu_texture(s.dawn.get(), it->wgpu);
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

void for_each_sheet_material(
    Stage& s, Canvas2D* d,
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
  OwnedTexture nextWgpu(s.dawn.get(),
                        wgpuDeviceCreateTexture(s.dawn_device(), &desc));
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
                         .import((intptr_t)nextWgpu.get())
                         .build(*s.engine);
  if (!nextTex) return false;
  WGPUTexture ownedWgpu = nextWgpu.release();
  stage_register_wgpu(s, nextTex, ownedWgpu);

  Texture* oldTex = d->texture;
  WGPUTexture oldWgpu = d->target;
  d->texture = nextTex;
  d->target = ownedWgpu;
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

void draw_vector_content(SkCanvas& c, const VectorScene& v,
                         bool drawSvgGround) {
  if (v.kind == VectorScene::Kind::Svg && v.svgDom) {
    if (drawSvgGround && v.ground.x >= 0.f) {
      SkPaint bg;
      bg.setColor4f({std::clamp(v.ground.x, 0.f, 1.f),
                     std::clamp(v.ground.y, 0.f, 1.f),
                     std::clamp(v.ground.z, 0.f, 1.f), 1.f});
      c.drawRect(SkRect::MakeWH(v.logicalW, v.logicalH), bg);
    }
    v.svgDom->render(&c);
  } else if (v.kind == VectorScene::Kind::MidiRoll) {
    vector_detail::draw_midi_roll_scene(c, v);
  } else {
    vector_detail::draw_vector_path_scene(c, v);
  }
}

}  // namespace

namespace vector_detail {

void register_continuous(Stage& s, Canvas2D* d) {
  if (!d) return;
  s.continuousRasterize = vector_rasterize_scene;
  if (std::find(s.continuousVectors.begin(), s.continuousVectors.end(), d) ==
      s.continuousVectors.end()) {
    s.continuousVectors.push_back(d);
  }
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
  v->screenSpace = !fx.thick && !fx.bevel && !fx.split && fx.copies <= 1 &&
                   d->letters.empty();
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
    initW =
        std::clamp((uint32_t)std::ceil(v->logicalW * fit), 16u, kMaxLocalDim);
    initH =
        std::clamp((uint32_t)std::ceil(v->logicalH * fit), 16u, kMaxLocalDim);
  }
  if (!ensure_backing_texture(s, d, *v, initW, initH, !v->screenSpace)) {
    delete d;
    return nullptr;
  }

  d->sheet = new Mesh;
  const float aspect = v->logicalW / std::max(v->logicalH, 1e-6f);
  for (float2 c :
       {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}}) {
    d->sheet->pos.push_back(
        {0.5f * high * aspect * c.x, 0.5f * high * c.y, 0.f});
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
      draw_vector_content(c, *v, false);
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

}  // namespace vector_detail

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
    v->path = vector_detail::build_sk_path(cmds, nc, pts, np, v->evenOdd);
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

  return vector_detail::finish_vector_canvas(s, d, std::move(v), place, high,
                                             true, lay, fx);
}

void vector_sync_path(Stage& s, Canvas2D* d, const tvg::PathCommand* cmds,
                      uint32_t cmdsCnt, const tvg::Point* pts,
                      uint32_t ptsCnt) {
  if (!d || !d->vector || d->vector->kind != VectorScene::Kind::Path) return;
  VectorScene& v = *d->vector;
  v.path = vector_detail::build_sk_path(cmds, cmdsCnt, pts, ptsCnt, v.evenOdd);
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
        !v.textColors.empty() || !v.textColorLayers.empty() ||
        !v.textSvgGlyphs.empty())
      return false;
    v.fillRgb = colour;
  }
  ++v.contentVersion;
  v.lastRenderHash = 0;
  return true;
}

void vector_mark_dirty(Canvas2D* d) {
  if (!d || !d->vector) return;
  ++d->vector->contentVersion;
  d->vector->lastRenderHash = 0;
}

void vector_unregister(Stage& s, Canvas2D* d) {
  if (!d) return;
  std::erase(s.continuousVectors, d);
  if (d->vector) {
    // Wait for FEngine::loop to drain queued texture imports/destroys before
    // releasing retired WGPUTextures, preventing NativeTextureAddRef UAF.
    if (!d->vector->retired.empty()) filament_sync_submit(s);
    flush_retired(s, *d->vector, true);
    d->vector.reset();
  }
}

void vector_rasterize_scene(Stage& s, Scene* scene, const Camera& cam,
                            Viewport vp) {
  if (!scene || s.continuousVectors.empty() || vp.width == 0 || vp.height == 0)
    return;
  auto& tm = s.engine->getTransformManager();
  const mat4f viewProj = mat4f(cam.getProjectionMatrix() * cam.getViewMatrix());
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

    vector_detail::sync_css_svg_dom(s, v);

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
          (cropH <= v.allocH && v.allocH <= cropH + 256u &&
           v.allocH <= vp.height)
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
        const float wCenter = total[0][3] * (0.5f * v.logicalW) +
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
              if (const auto res = d->canvas->target(
                      (void*)s.dawn_device(), (void*)s.dawn_instance(),
                      d->target, wantW, wantH, tvg::ColorSpace::ABGR8888S, 1);
                  res == tvg::Result::Success) {
                // Apply normalized 3x3 projective homography from z=0 plane.
                const tvg::Matrix hom{total[0][0], total[1][0], total[3][0],
                                      total[0][1], total[1][1], total[3][1],
                                      total[0][3], total[1][3], total[3][3]};
                v.lottiePaint->size(v.lottieSrcW, v.lottieSrcH);
                v.lottiePaint->transform(hom);
                d->canvas->viewport(0, 0, (int32_t)cropW, (int32_t)cropH);
                if (d->canvas->update() != tvg::Result::Success ||
                    d->canvas->draw(true) != tvg::Result::Success ||
                    d->canvas->sync() != tvg::Result::Success) {
                  report_runtime_error("thorvg",
                                       "Lottie screen-space render failed");
                }
              } else {
                report_runtime_error(
                    "thorvg", "Lottie screen-space WgCanvas::target failed (" +
                                  std::to_string((int)res) + ")");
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
              draw_vector_content(c, v, true);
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
    const float desiredW =
        std::clamp(desiredH * aspect, 64.f, (float)kMaxLocalDim);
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
        if (const auto res = d->canvas->target(
                (void*)s.dawn_device(), (void*)s.dawn_instance(), d->target,
                wantW, wantH, tvg::ColorSpace::ABGR8888S, 1);
            res == tvg::Result::Success) {
          v.lottiePaint->transform(tvg::Matrix{1, 0, 0, 0, 1, 0, 0, 0, 1});
          v.lottiePaint->size((float)wantW, (float)wantH);
          d->canvas->viewport(0, 0, (int32_t)wantW, (int32_t)wantH);
          if (d->canvas->update() != tvg::Result::Success ||
              d->canvas->draw(true) != tvg::Result::Success ||
              d->canvas->sync() != tvg::Result::Success) {
            report_runtime_error("thorvg", "Lottie local render failed");
          }
        } else {
          report_runtime_error("thorvg",
                               "Lottie local WgCanvas::target failed (" +
                                   std::to_string((int)res) + ")");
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
        draw_vector_content(c, v, false);
      });
    }
    if (v.allocMips > 1) needMips.push_back(d);
    v.lastRenderHash = h;
  }

  // Submit batched Skia draws before regenerating mipmaps so mips read current pixels.
  if (skiaBatched && skia) skia->end_batch();
  for (Canvas2D* d : needMips) canvas_refresh_mips(s, d);
}

}  // namespace motolii
