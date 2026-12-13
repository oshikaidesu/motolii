// Putting a ThorVG drawing on the stage: the texture, the sheet that shows it,
// and the images and animations that are drawn into it.
#include "stage/canvas/canvas_renderables.h"

#include <filament/Engine.h>
#include <filament/MaterialInstance.h>
#include <filament/Texture.h>
#include <filament/TextureSampler.h>
#include <thorvg.h>
#include <thorvg_lottie.h>
#include <webgpu/webgpu.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iterator>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "base/file_read.h"
#include "base/json.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_vector.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Texture;
using filament::TextureSampler;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

namespace {

// Returns the first frame of a Lottie file, which is the "ip" key at the top
// level of the file. ThorVG does not report it.
float lottie_in(const char* file) {
  const std::string all = read_text(file);
  rapidjson::Document doc;
  if (doc.Parse(all.c_str()).HasParseError() || !doc.IsObject()) return 0.f;
  const auto it = doc.FindMember("ip");
  return it != doc.MemberEnd() && it->value.IsNumber() ? it->value.GetFloat()
                                                       : 0.f;
}

TextureSampler make_canvas_sampler(CanvasSamplerMode mode) {
  if (mode == CanvasSamplerMode::Linear) {
    return TextureSampler(TextureSampler::MinFilter::LINEAR,
                          TextureSampler::MagFilter::LINEAR);
  }
  if (mode == CanvasSamplerMode::ContinuousClamp ||
      mode == CanvasSamplerMode::ContinuousMipClamp) {
    return TextureSampler(
        mode == CanvasSamplerMode::ContinuousMipClamp
            ? TextureSampler::MinFilter::LINEAR_MIPMAP_LINEAR
            : TextureSampler::MinFilter::LINEAR,
        TextureSampler::MagFilter::LINEAR,
        TextureSampler::WrapMode::CLAMP_TO_EDGE);
  }
  TextureSampler sampler(TextureSampler::MinFilter::LINEAR_MIPMAP_LINEAR,
                         TextureSampler::MagFilter::LINEAR);
  sampler.setAnisotropy(8.0f);
  return sampler;
}

}  // namespace

void canvas_refresh_mips(Stage& s, Canvas2D* d) {
  if (d && d->texture && d->texture->getLevels() > 1)
    d->texture->generateMipmaps(*s.engine);
}

bool canvas_import_rgba8(Stage& s, Canvas2D* d, WGPUTexture wgpu,
                         bool mipmapped) {
  if (!d || !wgpu) return false;
  Texture::Usage usage = Texture::Usage::SAMPLEABLE;
  if (mipmapped) usage = usage | Texture::Usage::GEN_MIPMAPPABLE;
  d->texture =
      stage_import_texture(s, wgpu, Texture::InternalFormat::RGBA8, usage);
  return d->texture != nullptr;
}

Texture* canvas_import_edge_tex(Stage& s, WGPUTexture wgpu) {
  return stage_import_texture(
      s, wgpu, Texture::InternalFormat::RGBA16F,
      Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
}

Mesh* canvas_make_quad(float high, float aspect, bool thick,
                       float3* boxedOut) {
  Mesh* m = new Mesh;
  for (float2 c :
       {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}}) {
    m->pos.push_back({0.5f * high * aspect * c.x, 0.5f * high * c.y, 0.f});
    m->nrm.push_back({0, 0, 1});
    m->uv.push_back(c * 0.5f + 0.5f);
  }
  m->idx = {0, 1, 2, 0, 2, 3};
  if (thick) {
    sheet_deep(m, 0.1f * high);
    if (boxedOut) *boxedOut = float3{m->pos[1].x, m->pos[2].y, 0.1f * high};
  }
  return m;
}

bool canvas_attach_sheet(Stage& s, Canvas2D* d, const mat4f& place,
                         const char* lay, const Canvas2DFx& fx,
                         CanvasSamplerMode sampler, uint32_t edgeW,
                         uint32_t edgeH) {
  d->inLight = fx.lit;
  d->look =
      add(s, d->sheet, flat_laid(lay, fx.lit, fx.wear).c_str(),
          std::vector<mat4f>(
              (size_t)std::max(1, d->letters.empty() ? fx.copies
                                                     : (int)d->letters.size()),
              place),
          1, fx.lit, 1, 4, fx.together && d->letters.empty());
  if (!d->look) return false;
  d->look->setParameter("picture", d->texture, make_canvas_sampler(sampler));
  if (fx.thick) {
    d->look->setParameter("deep", float4{d->boxed, 0.f});
    d->look->setParameter("deepTurn", float4{1.f, 0.f, 0.f, 1.f});
  }
  if (fx.bevel) {
    edge_make(s, d, edgeW, edgeH);
    d->look->setParameter("edge", d->edge[2],
                          make_canvas_sampler(CanvasSamplerMode::Linear));
  }
  return true;
}

bool canvas_attach_cut_mesh(Stage& s, Canvas2D* d, const mat4f& place,
                            const std::vector<uint32_t>& ends, float3 colour,
                            const char* lay, float4 edge,
                            const Canvas2DFx& fx) {
  d->wash = float4{canvas_srgb_to_linear(colour), 1.f};
  d->inLight = fx.lit;
  const std::vector<filament::MaterialInstance*> looks =
      add_parts(s, d->sheet, flat_laid(lay, fx.lit, fx.wear).c_str(),
                std::vector<mat4f>((size_t)std::max(1, fx.copies), place), ends,
                1, fx.lit, 1, 4, fx.together);
  if (looks.empty()) return false;
  d->look = looks[0];
  d->edgeLook = looks.size() > 1 ? looks[1] : nullptr;
  for (filament::MaterialInstance* look : looks)
    look->setParameter("picture", white_point(s), TextureSampler());
  d->look->setParameter("wash", d->wash);
  if (d->edgeLook)
    d->edgeLook->setParameter("wash",
                              float4{canvas_srgb_to_linear(edge.xyz), 1.f});
  return true;
}

bool canvas_recolor_cut_mesh(Canvas2D* d, bool edge, float3 colour) {
  const float4 wash{canvas_srgb_to_linear(colour), 1.f};
  if (edge) {
    if (!d->edgeLook) return false;
    d->edgeLook->setParameter("wash", wash);
    return true;
  }
  if (d->hollow || !d->look) return false;
  d->wash = wash;
  d->look->setParameter("wash", d->wash);
  return true;
}

Canvas2D* place_canvas(
    Stage& s, const std::function<tvg::Paint*(Canvas2D*, int*, int*)>& paints,
    const mat4f& place, float high, float3 ground, bool shown, const char* lay,
    const Canvas2DFx& fx) {
  if (!s.dawn_device()) return nullptr;
  Canvas2D* d = new Canvas2D;
  WGPUTexture built = nullptr;
  tvg::Paint* loose = nullptr;
  bool owned = false;
  int w = 0, h = 0;
  float own = high;
  // ThorVG draws directly on DawnHost (ImplicitDeviceSynchronization enabled).
  auto build_on_dawn = [&]() {
    tvg::Initializer::init(0);
    tvg::Paint* p = paints(d, &w, &h);
    if (!p || w <= 0 || h <= 0) return;
    // Scale the sheet for multi-line text, so that `high` stays the height of
    // one line.
    high *= d->tallBy, own = high;
    d->ownHalf = {0.5f * own * (float)w / (float)h, 0.5f * own};
    // Limit the texture to 4096 points on its longer side, which leaves room to
    // spare on the device. The drawing is scaled down and the sheet keeps its
    // size.
    if (const float most = (float)std::max(w, h); most > 4096.f) {
      const float scale = 4096.f / most;
      tvg::Scene* smaller = tvg::Scene::gen();
      smaller->add(p);
      smaller->scale(scale);
      p = smaller;
      w = std::max(2, (int)std::floor((float)w * scale)),
      h = std::max(2, (int)std::floor((float)h * scale));
    }
    d->canvasHigh = (float)h, d->canvasWide = (float)w;
    // If no animation owns the paint, release it here in case the canvas never
    // takes it.
    loose = d->film ? nullptr : p;
    const uint8_t mipLevels = canvas_mip_levels((uint32_t)w, (uint32_t)h);
    WGPUTextureDescriptor like{};
    like.size = {(uint32_t)w, (uint32_t)h, 1};
    // ThorVG's last step writes BGRA.
    like.format = WGPUTextureFormat_BGRA8Unorm;
    // CopyDst: frames cached on disk are uploaded into the texture.
    like.usage = WGPUTextureUsage_RenderAttachment |
                 WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc |
                 WGPUTextureUsage_CopyDst;
    like.dimension = WGPUTextureDimension_2D;
    like.mipLevelCount = mipLevels;
    like.sampleCount = 1;
    built = wgpuDeviceCreateTexture(s.dawn_device(), &like);
    d->target = built;
    d->canvas = tvg::WgCanvas::gen();
    if (!d->canvas ||
        d->canvas->target((void*)s.dawn_device(), (void*)s.dawn_instance(),
                          built, (uint32_t)w, (uint32_t)h,
                          tvg::ColorSpace::ABGR8888S,
                          1) != tvg::Result::Success)
      return;
    if (ground.x >= 0.f) {
      tvg::Shape* under = tvg::Shape::gen();
      under->appendRect(0, 0, (float)w, (float)h);
      under->fill(byte_of(ground.x), byte_of(ground.y), byte_of(ground.z), 255);
      d->canvas->add(under);
    }
    d->canvas->add(p);
    owned = true;
    if (d->film)
      d->frames = d->film->totalFrame(), d->seconds = d->film->duration();
    // If a marker selects a range, play only that range: scale the duration to
    // match.
    if (d->film && d->toFrame > d->fromFrame && d->frames > 0.f)
      d->seconds *= (d->toFrame - d->fromFrame) / d->frames,
          d->frames = d->toFrame - d->fromFrame;
    d->canvas->update();
    d->canvas->draw(true);
    d->canvas->sync();
  };
  build_on_dawn();
  // Setup failed: release whatever was created.
  if (!built || !owned) {
    if (loose) tvg::Paint::rel(loose);
    delete d->canvas;
    delete d->film;
    release_wgpu_texture(s.dawn.get(), built);
    delete d;
    return nullptr;
  }
  canvas_import_rgba8(s, d, built, true);
  canvas_refresh_mips(s, d);
  // The sheet is a quad centered on the origin whose width follows the
  // texture's aspect ratio; thick sheets get depth 0.1 * height each side.
  d->sheet = canvas_make_quad(high, (float)w / (float)h, fx.thick, &d->boxed);
  // An animation advances by itself with the stage's time and loops.
  if (d->frames > 1.f)
    s.playing[d] = [&s, d](double now) {
      canvas_at(s, d, std::fmod((float)now + d->starts, d->seconds));
    };
  if (!shown) return d;
  if (!canvas_attach_sheet(s, d, place, lay, fx,
                           CanvasSamplerMode::TrilinearAniso, (uint32_t)w,
                           (uint32_t)h))
    return nullptr;
  return d;
}

Canvas2D* image_canvas(Stage& s, const char* file, const mat4f& place,
                       float high, float3 ground, bool shown, const char* lay,
                       const Canvas2DFx& fx, const char* marker) {
  // ThorVG ends the program when given a folder, so accept regular files only.
  if (!std::filesystem::is_regular_file(file)) return nullptr;
  const std::string ext =
      std::filesystem::path(file).extension().generic_string();
  const bool lottie = ext == ".json" || ext == ".lot";
  if (ext == ".svg") {
    const std::string text = read_text(file);
    return vector_svg(s, file, text, place, high, ground, shown, lay, fx);
  }
  float lottieSrcW = 0.f, lottieSrcH = 0.f;
  Canvas2D* built = place_canvas(
      s,
      [&](Canvas2D* d, int* w, int* h) -> tvg::Paint* {
        tvg::LottieAnimation* own =
            lottie ? tvg::LottieAnimation::gen() : nullptr;
        d->film = own ? own : tvg::Animation::gen();
        d->lottie = own;
        tvg::Picture* p = d->film->picture();
        float fw = 0.f, fh = 0.f;
        if (p->load(file) != tvg::Result::Success ||
            p->size(&fw, &fh) != tvg::Result::Success || fw <= 0.f || fh <= 0.f)
          return nullptr;
        if (lottie) lottieSrcW = fw, lottieSrcH = fh;
        const float first = lottie ? lottie_in(file) : 0.f;
        // Where each named range begins. A range of zero length runs to the
        // next start, or to the end.
        std::vector<float> starts;
        for (uint32_t i = 0; own && i < own->markersCnt(); ++i) {
          float from = 0.f, to = 0.f;
          if (own->marker(i, &from, &to)) starts.push_back(from);
        }
        // Read each marker's name and pick the one to play.
        for (uint32_t i = 0; own && i < own->markersCnt(); ++i) {
          float from = 0.f, to = 0.f;
          const char* name = own->marker(i, &from, &to);
          if (!name || !*name) continue;
          std::string word(name);
          // A name is one word: strip whitespace, so "End\r\n" becomes "End".
          word.erase(std::remove_if(
                         word.begin(), word.end(),
                         [](char c) { return std::isspace((unsigned char)c); }),
                     word.end());
          d->markers.push_back(word);
          // A marker with no length runs to the next marker or to the end.
          if (to <= from) {
            to = 1e9f;
            for (float b : starts)
              if (b > from) to = std::min(to, b);
          }
          // A marker counts the file's own frames, which begin at its in point.
          // ThorVG counts from 0.
          if (marker && *marker && word == marker)
            d->fromFrame = from - first,
            d->toFrame = std::min(to - first, d->film->totalFrame());
        }
        const float fit = (float)std::max(s.w, s.h) / std::max(fw, fh);
        *w = 2 * (int)std::lround(0.5f * fw * fit);
        *h = 2 * (int)std::lround(0.5f * fh * fit);
        p->size((float)*w, (float)*h);
        return p;
      },
      place, high, ground, shown, lay, fx);
  if (built && lottie && lottieSrcW > 0.f && lottieSrcH > 0.f) {
    vector_attach_lottie(s, built, lottieSrcW, lottieSrcH, high, ground, fx);
  }
  return built;
}

float canvas_aspect(Stage&, const char* file) {
  if (file && std::filesystem::path(file).extension() == ".svg") {
    if (const float a = vector_svg_aspect(file); a > 0.f) return a;
  }
  float pw = 0.f, ph = 0.f;
  tvg::Initializer::init(0);
  tvg::Picture* pic = tvg::Picture::gen();
  if (pic->load(file) == tvg::Result::Success) pic->size(&pw, &ph);
  tvg::Paint::rel(pic);
  return ph > 0.f ? pw / ph : 0.f;
}

}  // namespace motolii
