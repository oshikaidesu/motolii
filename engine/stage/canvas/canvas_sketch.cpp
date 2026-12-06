#include "stage/canvas/canvas_sketch.h"

#include <filament/Engine.h>
#include <filament/MaterialInstance.h>
#include <filament/Texture.h>
#include <filament/TextureSampler.h>
#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#include "community/script_runner/script_runner.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_sketch_graphite.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Texture;
using filament::TextureSampler;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

// Fetches from the script the bitmaps that the commands in `o` draw and that
// are not cached yet. At most 64 bitmaps are cached, and the oldest is dropped
// first. This runs while the script can still be asked for bitmap data.
void sketch_bitmaps(Canvas2D* d, Script* run, const std::vector<double>& o) {
  for (size_t i = 1; i + 12 <= o.size();
       i += 12 + (size_t)o[i + 9] + (size_t)o[i + 10]) {
    if (o[i] != 4.0) continue;
    const int id = (int)o[i + 18];
    std::lock_guard<std::mutex> hold(d->sketchPicsLock);
    if (d->sketchPics.count(id)) continue;
    auto pic = std::make_shared<std::vector<uint8_t>>(
        run->bytes("__bitmap(" + std::to_string(id) + ")"));
    if (d->sketchPics.size() >= 64) d->sketchPics.erase(d->sketchPics.begin());
    d->sketchPics[id] = std::move(pic);
  }
}

// Allocates a Dawn WGPUTexture + Filament sheet for a 2D sketch rendered via
// Skia Graphite without creating an unused ThorVG WgCanvas.
Canvas2D* make_sketch_surface(Stage& s, int w, int h, float high, bool shown,
                              const char* lay, const Canvas2DFx& fx,
                              float& scaleOut) {
  scaleOut = 1.f;
  if (!s.dawn_device() || !s.ensure_skia() || w <= 0 || h <= 0) return nullptr;
  if (const float most = (float)std::max(w, h); most > 4096.f) {
    scaleOut = 4096.f / most;
    w = std::max(2, (int)std::floor((float)w * scaleOut));
    h = std::max(2, (int)std::floor((float)h * scaleOut));
  }
  const uint8_t mipLevels = canvas_mip_levels((uint32_t)w, (uint32_t)h);
  WGPUTextureDescriptor like{};
  like.size = {(uint32_t)w, (uint32_t)h, 1};
  like.format = WGPUTextureFormat_BGRA8Unorm;
  like.usage = WGPUTextureUsage_RenderAttachment |
               WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc |
               WGPUTextureUsage_CopyDst;
  like.dimension = WGPUTextureDimension_2D;
  like.mipLevelCount = mipLevels;
  like.sampleCount = 1;
  OwnedTexture built(s.dawn.get(),
                     wgpuDeviceCreateTexture(s.dawn_device(), &like));
  if (!built) return nullptr;
  sketch_clear_graphite(s, built.get());

  Canvas2D* d = new Canvas2D;
  d->fx = fx;
  d->canvasWide = (float)w;
  d->canvasHigh = (float)h;
  d->ownHalf = {0.5f * high * (float)w / (float)h, 0.5f * high};
  d->frames = 36000.f;
  d->seconds = 600.f;

  d->texture = Texture::Builder()
                   .width((uint32_t)w)
                   .height((uint32_t)h)
                   .levels(mipLevels)
                   .sampler(Texture::Sampler::SAMPLER_2D)
                   .format(Texture::InternalFormat::RGBA8)
                   .usage(Texture::Usage::SAMPLEABLE |
                          Texture::Usage::GEN_MIPMAPPABLE)
                   .import((intptr_t)built.get())
                   .build(*s.engine);
  if (!d->texture) {
    delete d;
    return nullptr;
  }
  d->target = built.release();
  stage_register_wgpu(s, d->texture, d->target);
  canvas_refresh_mips(s, d);

  d->sheet = new Mesh;
  for (float2 c :
       {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}}) {
    d->sheet->pos.push_back(
        {0.5f * high * (float)w / (float)h * c.x, 0.5f * high * c.y, 0.f});
    d->sheet->nrm.push_back({0, 0, 1});
    d->sheet->uv.push_back(c * 0.5f + 0.5f);
  }
  d->sheet->idx = {0, 1, 2, 0, 2, 3};
  if (fx.thick) {
    sheet_deep(d->sheet, 0.1f * high);
    d->boxed = float3{d->sheet->pos[1].x, d->sheet->pos[2].y, 0.1f * high};
  }
  if (!shown) return d;

  s.playing[d] = [&s, d](double now) {
    canvas_at(s, d, std::fmod((float)now + d->starts, d->seconds));
  };
  d->inLight = fx.lit;
  d->look = add(s, d->sheet, flat_laid(lay, fx.lit, fx.wear).c_str(),
                std::vector<mat4f>((size_t)std::max(1, fx.copies), mat4f{}), 1,
                fx.lit, 1, 4, fx.together);
  if (!d->look) {
    canvas_off(s, d);
    return nullptr;
  }
  d->look->setParameter("picture", d->texture, canvas_sampler());
  if (fx.thick) {
    d->look->setParameter("deep", float4{d->boxed, 0.f});
    d->look->setParameter("deepTurn", float4{1.f, 0.f, 0.f, 1.f});
  }
  if (fx.bevel) {
    edge_make(s, d, (uint32_t)w, (uint32_t)h);
    d->look->setParameter(
        "edge", d->edge[2],
        TextureSampler(TextureSampler::MinFilter::LINEAR,
                       TextureSampler::MagFilter::LINEAR));
  }
  return d;
}

}  // namespace

void sketch_draw(Stage& s, Canvas2D* d, const std::vector<double>& o) {
  if (o.empty()) return;
  if (sketch_draw_graphite(s, d, o)) d->stale = true;
}

std::shared_ptr<const ImagePixels> sketch_rasterize(
    Canvas2D* d, Script* run, const std::vector<double>& o, int maxSide) {
  if (!run || o.empty()) return nullptr;
  return sketch_rasterize_skia(d, run->width(), run->height(), run->density(),
                               o, maxSide);
}

Canvas2D* sketch_canvas(Stage& s, std::shared_ptr<Script> run,
                        const std::string& fontFile, float high,
                        const char* lay, const Canvas2DFx& fx) {
  const int fw = run->width(), fh = run->height();
  if (fw <= 0 || fh <= 0) return nullptr;
  const float fit = (float)std::max(s.w, s.h) / (float)std::max(fw, fh);
  const int w = std::max(2, 2 * (int)std::lround(0.5f * (float)fw * fit));
  const int h = std::max(2, 2 * (int)std::lround(0.5f * (float)fh * fit));
  float capScale = 1.f;
  Canvas2D* d = make_sketch_surface(s, w, h, high, true, lay, fx, capScale);
  if (!d) return nullptr;
  d->sketchFontFile = fontFile;
  // Paint coordinates are in the sketch canvas's own pixels, and
  // pixelDensity(2) gives it twice as many pixels as its width says.
  d->sketchScale = (fit / run->density()) * capScale;
  d->sketchLines = std::make_shared<std::map<int, double>>();
  for (const int line : run->lines()) (*d->sketchLines)[line] = 1.0;
  d->sketchRun = run;
  d->sketchLive = run->asks();
  // Fetches the paint commands for a frame and scales the alpha of each by the
  // current value of the parameter attached to its source line.
  d->sketch = [run, d, lines = d->sketchLines](int at, int had) {
    std::vector<double> o = d->sketchLive ? run->paints_live(at, d->sketchNow)
                                          : run->paints(at, had);
    for (size_t i = 1; i + 12 <= o.size();) {
      double* p = &o[i];
      const size_t n = (size_t)p[9], more = (size_t)p[10];
      if (p[0] <= 4.0)
        if (const auto k = lines->find((int)p[11]);
            k != lines->end() && k->second < 1.0) {
          p[4] *= k->second;
          for (size_t stop = 7; stop + 5 <= more; stop += 5)
            p[12 + n + stop + 4] *= k->second;
        }
      i += 12 + n + more;
    }
    sketch_bitmaps(d, run.get(), o);
    return o;
  };
  return d;
}

Canvas2D* sketch_texture(Stage& s, Script* run, const std::string& fontFile,
                         int pic, int wide, int high) {
  float capScale = 1.f;
  Canvas2D* d =
      make_sketch_surface(s, wide, high, 1.f, false, nullptr, {}, capScale);
  if (!d) return nullptr;
  d->sketchFontFile = fontFile;
  d->sketchScale = capScale;
  d->sketch = [run, d, pic](int at, int had) {
    std::vector<double> o = run->paints(at, had, pic);
    sketch_bitmaps(d, run, o);
    return o;
  };
  return d;
}

}  // namespace motolii
