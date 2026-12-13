#include "stage/render/render_stage.h"

#include <filament/BufferObject.h>
#include <filament/ColorGrading.h>
#include <filament/IndirectLight.h>
#include <filament/RenderableManager.h>
#include <filament/Skybox.h>
#include <filament/TextureSampler.h>
#include <filament/ToneMapper.h>
#include <filament/TransformManager.h>
#include <filament/Viewport.h>
#include <filament-iblprefilter/IBLPrefilterContext.h>
#include <geometry/SurfaceOrientation.h>
#include <ktxreader/Ktx1Reader.h>
#include <math/half.h>
#include <stb_image.h>
#include <utils/EntityManager.h>
#include <utils/Panic.h>

#include <algorithm>
#include <cmath>
#include <fstream>
#include <map>
#include <mutex>
#include <set>

#include "base/file_read.h"
#include "base/runtime_errors.h"
#include "stage/render/render_layers.h"

namespace motolii {

struct StageIblPrefilter {
  IBLPrefilterContext ctx;
  IBLPrefilterContext::EquirectangularToCubemap eqToCube;
  IBLPrefilterContext::SpecularFilter specFilter;
  IBLPrefilterContext::IrradianceFilter irrFilter;

  explicit StageIblPrefilter(filament::Engine& engine)
      : ctx(engine), eqToCube(ctx), specFilter(ctx), irrFilter(ctx) {}
};

void StageIblPrefilterDeleter::operator()(StageIblPrefilter* p) const {
  delete p;
}

void Stage::release_caches() {
  fxCacheDrop.reset(*this);
  fxCache = nullptr;
  edgeDrop.reset(*this);
  pointsDrop.reset(*this);
  solidsDrop.reset(*this);
  skia.reset();
  iblPrefilter.reset();
}

Stage::~Stage() {
  if (owned.active) close_stage(*this);
}

using filament::Box;
using filament::BufferObject;
using filament::ColorGrading;
using filament::Engine;
using filament::IndexBuffer;
using filament::IndirectLight;
using filament::InstanceBuffer;
using filament::LinearToneMapper;
using filament::Material;
using filament::MaterialInstance;
using filament::RenderableManager;
using filament::Renderer;
using filament::RenderTarget;
using filament::Texture;
using filament::TextureSampler;
using filament::VertexAttribute;
using filament::VertexBuffer;
using filament::View;
using filament::Viewport;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;
using filament::math::quatf;
namespace backend = filament::backend;
namespace geometry = filament::geometry;
namespace math = filament::math;

backend::BufferDescriptor copied(const void* from, size_t bytes) {
  void* copy = malloc(bytes);
  memcpy(copy, from, bytes);
  return backend::BufferDescriptor(
      copy, bytes, [](void* buffer, size_t, void*) { free(buffer); });
}

Stage open_stage(int w, int h) {
  Stage s{};
  s.w = w;
  s.h = h;
  // Motolii owns the Google Dawn device; Filament attaches as a child.
  std::string dawn_err;
  s.dawn = DawnHost::create(&dawn_err);
  if (!s.dawn) {
    report_runtime_error("dawn", "open_stage DawnHost::create failed: " +
                                     dawn_err);
    return s;
  }
  s.engine = Engine::Builder()
                 .backend(Engine::Backend::WEBGPU)
                 .platform(s.dawn->filament_platform())
                 .build();
  if (!s.engine) {
    report_runtime_error("filament", "open_stage Engine creation failed");
    s.dawn.reset();
    return s;
  }
  s.owned.active = true;
  // An image that does nothing to its colours gets them through exactly.
  // Filament may then use its one-dimensional lookup table instead of a coarse
  // block of values. With the block a white of 255 comes out as 249.
  s.engine->setFeatureFlag("engine.color_grading.use_1d_lut", true);
  s.renderer = s.engine->createRenderer();
  s.scene = s.engine->createScene();
  s.view = s.engine->createView();
  s.swap = s.engine->createSwapChain((uint32_t)w, (uint32_t)h, 0);
  // The project's own camera (`film`) is the default Stage camera. When 3D View
  // is toggled on, `god_view` swaps `s.camera` to the separate orbital `s.god`.
  s.filmEntity = utils::EntityManager::get().create();
  s.film = s.engine->createCamera(s.filmEntity);
  s.film->setExposure(16.0f, 1.0f / 125.0f, 100.0f);
  s.camera = s.film;
  s.view->setScene(s.scene);
  s.view->setCamera(s.camera);
  s.view->setViewport({0, 0, (uint32_t)w, (uint32_t)h});
  s.view->setDithering(View::Dithering::TEMPORAL);
  // 4x MSAA already anti-aliases vector meshes; FXAA smears small 2D text and thin strokes.
  s.view->setAntiAliasing(View::AntiAliasing::NONE);
  // Anti-aliases the edges of flat shapes drawn as triangles, see flat_mesh in
  // canvas.h, as Unity and three.js do.
  s.view->setMultiSampleAntiAliasingOptions(
      {.enabled = true, .sampleCount = 4});
  s.view->setScreenSpaceRefractionEnabled(true);
  s.view->setTransparentPickingEnabled(true);
  s.view->setVisibleLayers(0xFF, 0x03);
  Renderer::ClearOptions clear{};
  // Clear to transparent, not black. The stage's own view covers all of it
  // anyway, and an image of one layer alone shows the card where the layer is
  // not.
  clear.clearColor = {0, 0, 0, 0};
  clear.clear = true;
  s.renderer->setClearOptions(clear);
  s.behindWgpu = s.dawn->create_texture(
      (uint32_t)w, (uint32_t)h, WGPUTextureFormat_RGBA16Float,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
          WGPUTextureUsage_CopySrc,
      "stage_behind");
  s.behind = stage_import_texture(
      s, s.behindWgpu, Texture::InternalFormat::RGBA16F,
      Texture::Usage::COLOR_ATTACHMENT | Texture::Usage::SAMPLEABLE);
  s.behindDepthWgpu = s.dawn->create_texture(
      (uint32_t)w, (uint32_t)h, WGPUTextureFormat_Depth32Float,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
      "stage_behind_depth");
  Texture* depth = s.behindDepth = stage_import_texture(
      s, s.behindDepthWgpu, Texture::InternalFormat::DEPTH32F,
      Texture::Usage::DEPTH_ATTACHMENT | Texture::Usage::SAMPLEABLE);
  if (!s.behind || !depth) {
    report_runtime_error("filament",
                         "open_stage failed to create stage_behind textures");
    close_stage(s);
    return s;
  }
  s.view_behind = s.engine->createView();
  s.view_behind->setScene(s.scene);
  // view_behind captures the scene through the project camera, not the orbital
  // working camera, because glass and matte layers project relative to the
  // project's own viewpoint.
  s.view_behind->setCamera(s.film);
  s.view_behind->setViewport({0, 0, (uint32_t)w, (uint32_t)h});
  s.view_behind->setRenderTarget(stage_make_rt(s, s.behind, depth));
  s.view_behind->setPostProcessingEnabled(false);
  s.view_behind->setScreenSpaceRefractionEnabled(false);
  // Capture both main (0x01) and 2D/overlay (0x04) layers so backdrop reads
  // (blends, glass, fill=behind) see 2D layers below; 0x02 stays excluded so
  // moment_fx can mask out layers at or above the reader.
  s.view_behind->setVisibleLayers(0xFF, 0x05);
  s.view_overlay = s.engine->createView();
  s.view_overlay->setScene(s.scene);
  s.view_overlay->setCamera(s.camera);
  s.view_overlay->setViewport({0, 0, (uint32_t)w, (uint32_t)h});
  // LinearToneMapper applies exact linear-to-sRGB OETF with zero tone-mapping,
  // bloom, DOF, fog, AO, or vignette so `post_process == 0` layers stay crisp.
  LinearToneMapper linearTm;
  s.overlay_grading = ColorGrading::Builder()
                          .quality(ColorGrading::QualityLevel::ULTRA)
                          .toneMapper(&linearTm)
                          .build(*s.engine);
  s.view_overlay->setColorGrading(s.overlay_grading);
  s.view_overlay->setPostProcessingEnabled(true);
  s.view_overlay->setScreenSpaceRefractionEnabled(false);
  s.view_overlay->setAntiAliasing(View::AntiAliasing::NONE);
  s.view_overlay->setMultiSampleAntiAliasingOptions(
      {.enabled = true, .sampleCount = 4});
  s.view_overlay->setAmbientOcclusionOptions({.enabled = false});
  s.view_overlay->setBloomOptions({.enabled = false});
  s.view_overlay->setDepthOfFieldOptions({.enabled = false});
  s.view_overlay->setFogOptions({.enabled = false});
  s.view_overlay->setVignetteOptions({.enabled = false});
  s.view_overlay->setBlendMode(View::BlendMode::TRANSLUCENT);
  s.view_overlay->setVisibleLayers(0xFF, 0x04);
  return s;
}

void close_stage(Stage& s) {
  s.owned.active = false;
  if (!s.engine) {
    s.release_caches();
    s.angle.reset();
    s.dawn.reset();
    return;
  }
  s.release_caches();
  if (!s.filmEntity.isNull()) {
    s.engine->destroyCameraComponent(s.filmEntity);
    utils::EntityManager::get().destroy(s.filmEntity);
    s.filmEntity = {};
  }
  if (!s.godEntity.isNull()) {
    s.engine->destroyCameraComponent(s.godEntity);
    utils::EntityManager::get().destroy(s.godEntity);
    s.godEntity = {};
  }
  Engine* e = s.engine;
  e->flushAndWait();
  // Engine::destroy releases every Filament object owned by this dedicated
  // Engine in shutdown order without double-freeing default material instances
  // or shared entities; disable the debug order assertion for teardown.
  e->setFeatureFlag(
      "engine.debug.assert_destroy_material_before_material_instance", false);
  s.renderables.clear();
  s.renderablesByMesh.clear();
  s.renderablesByMeshEraseGen = s.renderables.eraseGen;
  s.renderablesByMeshIndexed = 0;
  s.cuts.clear();
  s.mattes.clear();
  s.rooms.clear();
  s.materials.clear();
  s.white = nullptr;
  release_wgpu_texture(s.dawn.get(), s.fsr_mid_wgpu);
  s.fsr_mid_w = s.fsr_mid_h = 0;
  for (int k = 0; k < 2; ++k) s.place_fsr[k].reset();
  for (auto& sc : s.edge_screens) sc.reset();
  s.wgpuTextures.clear();
  s.backdropMesh = nullptr;
  s.backdropHigh = 0.f;
  s.backdropAspect = 0.f;
  s.god = nullptr;
  s.film = nullptr;
  s.camera = nullptr;
  s.view_through = nullptr;
  s.through = nullptr;
  s.through_depth = nullptr;
  s.view_behind = nullptr;
  s.view_overlay = nullptr;
  s.overlay_grading = nullptr;
  s.view_grading = nullptr;
  s.hasOverlay = false;
  s.behind = nullptr, s.behindDepth = nullptr, s.exportTex = nullptr, s.exportRt = nullptr;
  s.swap = nullptr, s.view = nullptr, s.scene = nullptr, s.renderer = nullptr, s.engine = nullptr;
  Engine::destroy(&e);
  release_wgpu_texture(s.dawn.get(), s.exportWgpu);
  release_wgpu_texture(s.dawn.get(), s.whiteWgpu);
  release_wgpu_texture(s.dawn.get(), s.behindWgpu);
  release_wgpu_texture(s.dawn.get(), s.behindDepthWgpu);
  s.angle.reset();
  s.dawn.reset();
}

void stage_render_causal_rollup(Stage& s, int startFrame, int targetFrame,
                                double fps, bool renderStageViz) {
  if (s.rollingUp || fps <= 0.0 || startFrame >= targetFrame) return;
  const double savedNow = s.now;
  const bool hadDesk = s.desk.active;
  // Restore time, desk viewport, and re-entrancy guard without throwing from dtor.
  struct RollupGuard {
    Stage& s;
    double savedNow;
    bool restoreDesk = false;
    ~RollupGuard() {
      try {
        time_is(s, savedNow);
        if (restoreDesk) desk_lay(s, true);
      } catch (...) {
      }
      s.rollingUp = false;
    }
  };
  s.rollingUp = true;
  RollupGuard guard{s, savedNow, false};
  if (hadDesk) {
    desk_lay(s, false);
    guard.restoreDesk = true;
  }
  for (int f = startFrame; f < targetFrame; ++f) {
    ++s.frameCount;
    time_is(s, (double)f / fps);
    for (const auto& one : s.aim) one();
    stage_run_pre_passes(s);
    if (renderStageViz && s.view && s.vizOver) {
      filament_render_offscreen(s, s.view);
      if (s.over) s.over();
      filament_sync_submit(s);
      s.vizOver();
    }
    for (const auto& one : s.after) one();
  }
}

void apply_scissor(Stage& s, MaterialInstance* look, const double* box,
                   bool desk) {
  if (!look) return;
  const double viewW = desk ? (double)s.desk.w : (double)s.w;
  const double viewH = desk ? (double)s.desk.h : (double)s.h;
  const double x0 = desk ? s.desk.x + box[0] * s.desk.scale : box[0];
  const double y0 = desk ? s.desk.y + box[1] * s.desk.scale : box[1];
  const double w = desk ? box[2] * s.desk.scale : box[2];
  const double h = desk ? box[3] * s.desk.scale : box[3];
  const uint32_t left = (uint32_t)std::clamp(std::floor(x0), 0.0, viewW);
  const uint32_t right =
      (uint32_t)std::clamp(std::ceil(x0 + w), (double)left, viewW);
  const uint32_t top = (uint32_t)std::clamp(std::floor(y0), 0.0, viewH);
  const uint32_t low =
      (uint32_t)std::clamp(std::ceil(y0 + h), (double)top, viewH);
  const uint32_t bottom = (uint32_t)viewH - low;
  look->setScissor(left, bottom, right - left, low - top);
}

void desk_lay(Stage& s, bool on) {
  s.desk.active = on;
  const Viewport at = on ? Viewport{0, 0, s.desk.w, s.desk.h}
                         : Viewport{0, 0, (uint32_t)s.w, (uint32_t)s.h};
  // Only the swapchain-facing views resize to the desk panel; view_behind and
  // view_through render into fixed s.w x s.h offscreen attachments.
  for (View* v : {s.view, s.view_overlay})
    if (v) v->setViewport(at);
  for (const Stage::Scissor& sc : s.scissors)
    apply_scissor(s, sc.look, sc.box, on);
  const double near = s.camera->getNear(), far = s.camera->getCullingFar();
  if (!on)
    return s.camera->setCustomProjection(s.desk.was, s.desk.wasCulled, near,
                                         far);
  s.desk.was = s.camera->getProjectionMatrix(),
  s.desk.wasCulled = s.camera->getCullingProjectionMatrix();
  const double wide = s.w * s.desk.scale, high = s.h * s.desk.scale;
  // Maps the stage's -1..1 range to where the stage lies in the panel's.
  math::mat4 further;
  further[0][0] = wide / s.desk.w, further[1][1] = high / s.desk.h;
  further[3][0] = 2.0 * (s.desk.x + 0.5 * wide) / s.desk.w - 1.0,
  further[3][1] = 1.0 - 2.0 * (s.desk.y + 0.5 * high) / s.desk.h;
  s.camera->setCustomProjection(further * s.desk.was,
                                further * s.desk.wasCulled, near, far);
}

IndirectLight* room_light(Stage& s, const char* ktx, float intensity,
                          const char* cacheKey) {
  if (!ktx || !*ktx) return nullptr;
  const std::string key = (cacheKey && *cacheKey) ? cacheKey : ktx;
  if (auto it = s.rooms.find(key); it != s.rooms.end() && it->second.first) {
    it->second.first->setIntensity(intensity);
    return it->second.first;
  }
  static std::mutex ktx_lock;
  static std::map<std::string, std::vector<uint8_t>> ktxs;
  const std::vector<uint8_t>* bytes = nullptr;
  {
    std::lock_guard<std::mutex> hold(ktx_lock);
    auto& buf = ktxs[ktx];
    if (buf.empty()) buf = read_bytes(ktx);
    if (buf.empty()) return nullptr;
    bytes = &buf;
  }
  auto* bundle = new image::Ktx1Bundle(bytes->data(), (uint32_t)bytes->size());
  float3 sh[9];
  if (!bundle->getSphericalHarmonics(sh)) {
    delete bundle;
    return nullptr;
  }
  Texture* tex = ktxreader::Ktx1Reader::createTexture(s.engine, bundle, false);
  if (!tex) {
    delete bundle;
    return nullptr;
  }
  IndirectLight* ibl = IndirectLight::Builder()
                           .reflections(tex)
                           .irradiance(3, sh)
                           .intensity(intensity)
                           .build(*s.engine);
  s.rooms[key] = {ibl, tex};
  return ibl;
}

bool room(Stage& s, const char* ktx, float intensity) {
  IndirectLight* ibl = room_light(s, ktx, intensity);
  if (!ibl) return false;
  s.scene->setIndirectLight(ibl);
  return true;
}

bool hdr_room(Stage& s, const char* hdrPath, float intensity, HdrRoom* out,
              HdrRoomOptions opts) {
  if (!out || !hdrPath || !*hdrPath) return false;
  int srcW = 0, srcH = 0, comp = 0;
  float* pixels = stbi_loadf(hdrPath, &srcW, &srcH, &comp, 4);
  if (!pixels || srcW <= 0 || srcH <= 0) {
    if (pixels) stbi_image_free(pixels);
    return false;
  }
  float normScale = 1.0f;
  if (opts.autoExpose) {
    // Optionally normalize raw HDR luminance to Filament's studio exposure;
    // users can disable autoExpose to keep raw physical HDR radiance intact.
    double logSum = 0.0;
    size_t lumCount = 0;
    const size_t srcPixels = (size_t)srcW * srcH;
    const size_t stride = std::max<size_t>(1, srcPixels / 16384);
    for (size_t i = 0; i < srcPixels; i += stride) {
      const float* p = pixels + i * 4;
      const float l = 0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2];
      if (std::isfinite(l) && l > 1e-4f) {
        logSum += std::log((double)l);
        ++lumCount;
      }
    }
    const float avgLum =
        lumCount > 0 ? (float)std::exp(logSum / (double)lumCount) : 1.0f;
    normScale = std::clamp(0.25f / std::max(avgLum, 1e-4f), 0.0005f, 20.0f);
  }

  // EquirectangularToCubemap requires width == 2 * height and full mip chain.
  const uint32_t heightCap = opts.maxHeight > 0 ? opts.maxHeight : 4096u;
  uint32_t dstH = (uint32_t)std::clamp<uint32_t>((uint32_t)srcH, 64u, heightCap);
  uint32_t dstW = dstH * 2;
  const size_t total = (size_t)dstW * dstH * 4;
  auto* halfBuf = static_cast<math::half*>(malloc(total * sizeof(math::half)));
  if (!halfBuf) {
    stbi_image_free(pixels);
    return false;
  }
  for (uint32_t y = 0; y < dstH; ++y) {
    const float fy = ((float)y + 0.5f) * (float)srcH / (float)dstH - 0.5f;
    const int y0 = std::clamp((int)std::floor(fy), 0, srcH - 1);
    const int y1 = std::min(y0 + 1, srcH - 1);
    const float ty = std::clamp(fy - (float)y0, 0.f, 1.f);
    for (uint32_t x = 0; x < dstW; ++x) {
      const float fx = ((float)x + 0.5f) * (float)srcW / (float)dstW - 0.5f;
      const int x0 = ((int)std::floor(fx) % srcW + srcW) % srcW;
      const int x1 = (x0 + 1) % srcW;
      const float tx = fx - std::floor(fx);
      const float* p00 = pixels + ((size_t)y0 * srcW + x0) * 4;
      const float* p10 = pixels + ((size_t)y0 * srcW + x1) * 4;
      const float* p01 = pixels + ((size_t)y1 * srcW + x0) * 4;
      const float* p11 = pixels + ((size_t)y1 * srcW + x1) * 4;
      math::half* dst = halfBuf + ((size_t)y * dstW + x) * 4;
      for (int c = 0; c < 3; ++c) {
        const float v0 = p00[c] + (p10[c] - p00[c]) * tx;
        const float v1 = p01[c] + (p11[c] - p01[c]) * tx;
        const float v = (v0 + (v1 - v0) * ty) * normScale;
        dst[c] = math::half(std::isfinite(v) ? std::clamp(v, 0.f, 65000.f) : 0.f);
      }
      dst[3] = math::half(1.f);
    }
  }
  stbi_image_free(pixels);

  const uint8_t levels = (uint8_t)(std::floor(std::log2((double)dstW)) + 1);
  Texture* equirect =
      Texture::Builder()
          .width(dstW)
          .height(dstH)
          .levels(levels)
          .sampler(Texture::Sampler::SAMPLER_2D)
          .format(Texture::InternalFormat::RGBA16F)
          .usage(Texture::Usage::DEFAULT | Texture::Usage::GEN_MIPMAPPABLE)
          .build(*s.engine);
  equirect->setImage(
      *s.engine, 0,
      backend::PixelBufferDescriptor(
          halfBuf, total * sizeof(math::half), backend::PixelDataFormat::RGBA,
          backend::PixelDataType::HALF,
          [](void* buf, size_t, void*) { free(buf); }));
  equirect->generateMipmaps(*s.engine);

  if (!s.iblPrefilter) s.iblPrefilter.reset(new StageIblPrefilter(*s.engine));

  Texture* skyCube = s.iblPrefilter->eqToCube(equirect);
  Texture* reflections = s.iblPrefilter->specFilter(skyCube);
  Texture* irradiance = s.iblPrefilter->irrFilter(skyCube);
  s.engine->destroy(equirect);

  out->skyCube = skyCube;
  out->reflections = reflections;
  out->irradiance = irradiance;
  out->light = IndirectLight::Builder()
                   .reflections(reflections)
                   .irradiance(irradiance)
                   .intensity(intensity)
                   .build(*s.engine);
  out->sky = filament::Skybox::Builder()
                 .environment(skyCube)
                 .intensity(intensity)
                 .showSun(opts.showSun)
                 .build(*s.engine);
  return true;
}

void hdr_room_off(Stage& s, HdrRoom& r) {
  if (!s.engine) return;
  if (r.sky) s.engine->destroy(r.sky), r.sky = nullptr;
  if (r.light) s.engine->destroy(r.light), r.light = nullptr;
  if (r.irradiance) s.engine->destroy(r.irradiance), r.irradiance = nullptr;
  if (r.reflections) s.engine->destroy(r.reflections), r.reflections = nullptr;
  if (r.skyCube) s.engine->destroy(r.skyCube), r.skyCube = nullptr;
}

Texture* stage_import_texture(Stage& s, WGPUTexture wgpu,
                              Texture::InternalFormat fmt,
                              Texture::Usage usage) {
  if (!s.engine || !wgpu) return nullptr;
  const uint32_t w = wgpuTextureGetWidth(wgpu);
  const uint32_t h = wgpuTextureGetHeight(wgpu);
  const uint8_t levels = (uint8_t)std::max(1u, wgpuTextureGetMipLevelCount(wgpu));
  Texture* tex = Texture::Builder()
                     .width(w)
                     .height(h)
                     .levels(levels)
                     .sampler(Texture::Sampler::SAMPLER_2D)
                     .format(fmt)
                     .usage(usage)
                     .import((intptr_t)wgpu)
                     .build(*s.engine);
  if (tex) stage_register_wgpu(s, tex, wgpu);
  return tex;
}

RenderTarget* stage_make_rt(Stage& s, Texture* color, Texture* depth) {
  if (!s.engine || !color) return nullptr;
  RenderTarget::Builder b;
  b.texture(RenderTarget::AttachmentPoint::COLOR, color);
  if (depth) b.texture(RenderTarget::AttachmentPoint::DEPTH, depth);
  RenderTarget* rt = b.build(*s.engine);
  if (rt) {
    if (WGPUTexture wgpu = stage_wgpu_of(s, color)) stage_register_wgpu(s, rt, wgpu);
  }
  return rt;
}

void stage_destroy_texture(Stage& s, Texture*& tex) {
  if (!tex) return;
  stage_unregister_wgpu(s, tex);
  if (s.engine) s.engine->destroy(tex);
  if (s.dawn) s.dawn->bump_texture_gen();
  tex = nullptr;
}

void stage_destroy_rt(Stage& s, RenderTarget*& rt) {
  if (!rt) return;
  stage_unregister_wgpu(s, rt);
  if (s.engine) s.engine->destroy(rt);
  rt = nullptr;
}

Texture* white_point(Stage& s) {
  static const uint8_t one[4] = {255, 255, 255, 255};
  if (!s.white && s.dawn) {
    s.whiteWgpu = s.dawn->create_texture(
        1, 1, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "white_point");
    if (s.whiteWgpu) {
      WGPUTexelCopyTextureInfo dst{};
      dst.texture = s.whiteWgpu;
      WGPUTexelCopyBufferLayout layout{};
      layout.bytesPerRow = 4;
      layout.rowsPerImage = 1;
      const WGPUExtent3D ext{1, 1, 1};
      wgpuQueueWriteTexture(s.dawn_queue(), &dst, one, 4, &layout, &ext);
      s.white = stage_import_texture(s, s.whiteWgpu,
                                     Texture::InternalFormat::RGBA8,
                                     Texture::Usage::SAMPLEABLE);
    }
  }
  return s.white;
}

std::string flat_laid(const char* lay, bool lit, const std::string& wear) {
  // A sheet with its own material has its own blend mode, see
  // doc_sheet_material.
  if (!wear.empty()) return "flat_" + wear + ".filamat";
  if (lit)
    return std::string("flat_lit_") + (lay ? lay : "transparent") + ".filamat";
  return lay ? std::string("flat_") + lay + ".filamat" : "flat.filamat";
}

Material* material(Stage& s, const char* filamat) {
  auto& built = s.materials;
  if (!built.count(filamat)) {
    const std::vector<uint8_t> pkg = read_bytes(filamat);
    built[filamat] = pkg.empty() ? nullptr
                                 : Material::Builder()
                                       .package(pkg.data(), pkg.size())
                                       .build(*s.engine);
    // Compile the shader programs now, not at the first frame that needs them.
    // In the crowd's first minute this dropped 1 to 4 frames, against 3 to 16
    // without.
    if (built[filamat])
      built[filamat]->compile(Material::CompilerPriorityQueue::HIGH);
  }
  return built[filamat];
}

namespace {
// Creates the vertex buffer of mesh `m` with room for `room` points. A mesh
// with per-point colours has two more buffers, for the colours and the second
// texture coordinates.
VertexBuffer* mesh_buffers(Stage& s, Mesh& m, uint32_t room) {
  VertexBuffer::Builder make;
  make.vertexCount(room)
      .bufferCount(m.color.empty() ? 3 : 5)
      .attribute(VertexAttribute::POSITION, 0,
                 VertexBuffer::AttributeType::FLOAT3)
      .attribute(VertexAttribute::TANGENTS, 1,
                 VertexBuffer::AttributeType::FLOAT4)
      .attribute(VertexAttribute::UV0, 2, VertexBuffer::AttributeType::FLOAT2);
  if (!m.color.empty())
    make.attribute(VertexAttribute::COLOR, 3,
                   VertexBuffer::AttributeType::FLOAT4)
        .attribute(VertexAttribute::UV1, 4,
                   VertexBuffer::AttributeType::FLOAT2);
  if (!m.objects) return make.build(*s.engine);
  // One buffer object for each attribute. The caller destroys the old ones.
  VertexBuffer* vb = make.enableBufferObjects().build(*s.engine);
  const uint32_t bytes[3] = {sizeof(float3), sizeof(quatf), sizeof(float2)};
  for (int i = 0; i < 3; ++i) {
    m.object[i] = BufferObject::Builder()
                      .size(room * bytes[i])
                      .bindingType(BufferObject::BindingType::VERTEX)
                      .build(*s.engine);
    vb->setBufferObjectAt(*s.engine, i, m.object[i]);
  }
  return vb;
}

// Cached Filament tangent-frame quaternion for the standard flat 2D normal
// {0, 0, 1}, computed once via SurfaceOrientation so flat meshes skip all
// Builder allocations and per-vertex quaternion packing.
const quatf& flat_z_quat() {
  static const quatf q = [] {
    const float3 n{0.f, 0.f, 1.f};
    quatf out{1.f, 0.f, 0.f, 0.f};
    auto* frames = geometry::SurfaceOrientation::Builder()
                       .vertexCount(1)
                       .normals(&n)
                       .build();
    frames->getQuats(&out, 1);
    delete frames;
    return out;
  }();
  return q;
}

void compute_mesh_quats(Mesh& m) {
  const size_t n = m.pos.size();
  m.quat.resize(n);
  if (n == 0) return;
  if (m.nrm.size() < n) {
    std::fill(m.quat.begin(), m.quat.end(), flat_z_quat());
    return;
  }
  const float3 n0 = m.nrm[0];
  if (std::all_of(m.nrm.begin() + 1, m.nrm.end(),
                  [&](const float3& v) { return v == n0; })) {
    if (n0 == float3{0.f, 0.f, 1.f}) {
      std::fill(m.quat.begin(), m.quat.end(), flat_z_quat());
      return;
    }
    auto* frames = geometry::SurfaceOrientation::Builder()
                       .vertexCount(1)
                       .normals(m.nrm.data())
                       .build();
    frames->getQuats(m.quat.data(), 1);
    delete frames;
    std::fill(m.quat.begin() + 1, m.quat.end(), m.quat[0]);
    return;
  }
  auto* frames = geometry::SurfaceOrientation::Builder()
                     .vertexCount(n)
                     .normals(m.nrm.data())
                     .build();
  frames->getQuats(m.quat.data(), n);
  delete frames;
}

// Writes the selected attribute buffers for the first n points of `m`.
void mesh_points(Stage& s, const Mesh& m, VertexBuffer* vb, size_t n,
                 uint32_t flags = kMeshAll) {
  if (m.objects) {
    if (flags & kMeshPos)
      m.object[0]->setBuffer(*s.engine, copied(m.pos.data(), n * sizeof(float3)));
    if (flags & kMeshQuat)
      m.object[1]->setBuffer(*s.engine, copied(m.quat.data(), n * sizeof(quatf)));
    if (flags & kMeshUv)
      m.object[2]->setBuffer(*s.engine, copied(m.uv.data(), n * sizeof(float2)));
    return;
  }
  if (flags & kMeshPos)
    vb->setBufferAt(*s.engine, 0, copied(m.pos.data(), n * sizeof(float3)));
  if (flags & kMeshQuat)
    vb->setBufferAt(*s.engine, 1, copied(m.quat.data(), n * sizeof(quatf)));
  if (flags & kMeshUv)
    vb->setBufferAt(*s.engine, 2, copied(m.uv.data(), n * sizeof(float2)));
  if (!m.color.empty()) {
    if (flags & kMeshColor)
      vb->setBufferAt(*s.engine, 3, copied(m.color.data(), n * sizeof(float4)));
    if (flags & kMeshUv1)
      vb->setBufferAt(*s.engine, 4, copied(m.uv1.data(), n * sizeof(float2)));
  }
}
}  // namespace

std::pair<float3, float3> pos_bounds(const std::vector<float3>& pos) {
  if (pos.empty()) return {float3{0.f}, float3{0.f}};
  float3 low = pos[0], high = pos[0];
  for (const float3& p : pos) low = min(low, p), high = max(high, p);
  return {low, high};
}

Mesh* sketch_mesh() {
  Mesh* m = new Mesh;
  m->pos.assign(3, float3{0.f}), m->nrm.assign(3, float3{0.f, 0.f, 1.f}),
      m->uv.assign(3, float2{0.f}), m->color.assign(3, float4{0.f}),
      m->uv1.assign(3, float2{0.f}), m->idx = {0, 1, 2};
  return m;
}

void sheet_deep(Mesh* m, float deep) {
  for (size_t i = 0; i < 4; ++i)
    m->pos.push_back(m->pos[i]), m->nrm.push_back(m->nrm[i]),
        m->uv.push_back(m->uv[i]);
  for (size_t i = 0; i < 4; ++i) m->pos[i].z = deep, m->pos[i + 4].z = -deep;
  m->idx = {0, 1, 2, 0, 2, 3, 5, 4, 7, 5, 7, 6, 4, 5, 1, 4, 1, 0,
            5, 6, 2, 5, 2, 1, 6, 7, 3, 6, 3, 2, 7, 4, 0, 7, 0, 3};
}

void destroy_mesh_gpu(Stage& s, Mesh* m) {
  if (!m || !s.engine) return;
  if (m->vb) s.engine->destroy(m->vb), m->vb = nullptr;
  if (m->ib) s.engine->destroy(m->ib), m->ib = nullptr;
  m->vbRoom = 0;
  m->ibRoom = 0;
  m->lastEnds.clear();
  for (int i = 0; i < 3; ++i)
    if (m->object[i]) s.engine->destroy(m->object[i]), m->object[i] = nullptr;
  for (Texture* tex : m->ownedTextures)
    if (tex) s.engine->destroy(tex);
  m->ownedTextures.clear();
}

std::vector<MaterialInstance*> add_parts(Stage& s, Mesh* m, const char* filamat,
                                         std::vector<mat4f> places,
                                         std::vector<uint32_t> ends,
                                         uint8_t layer, bool shadows,
                                         int copies, int order, bool together) {
  Material* mat = material(s, filamat);
  if (!mat) return {};
  if (ends.empty()) ends = {(uint32_t)m->idx.size()};
  VertexBuffer* vb = m->vb;
  IndexBuffer* ib = m->ib;
  if (!vb || !ib) {
    // Release any half-built buffer state before allocating fresh buffers.
    destroy_mesh_gpu(s, m);
    const size_t n = m->pos.size();
    compute_mesh_quats(*m);
    vb = mesh_buffers(s, *m, (uint32_t)n);
    mesh_points(s, *m, vb, n);
    ib = IndexBuffer::Builder()
             .indexCount((uint32_t)std::max<size_t>(1, m->idx.size()))
             .bufferType(IndexBuffer::IndexType::UINT)
             .build(*s.engine);
    if (!m->idx.empty())
      ib->setBuffer(*s.engine,
                    copied(m->idx.data(), m->idx.size() * sizeof(uint32_t)));
    m->vb = vb, m->ib = ib, m->vbRoom = (uint32_t)n,
    m->ibRoom = (uint32_t)std::max<size_t>(1, m->idx.size());
    m->lastEnds = ends;
  } else if (m->lastEnds != ends) {
    m->lastEnds.clear();
  }
  std::vector<MaterialInstance*> looks;
  for (size_t k = 0; k < ends.size(); ++k) {
    MaterialInstance* mi = mat->createInstance();
    // Fully opaque until told otherwise.
    if (mat->hasParameter("opacity")) mi->setParameter("opacity", 1.f);
    if (mat->hasParameter("toneKeep")) {
      const bool isEffected = strncmp(filamat, "effected", 8) == 0;
      mi->setParameter("toneKeep", isEffected ? 0.f : s.toneKeep);
    }
    // A material that can be cut is cut by nothing until `matted` says so.
    if (mat->hasParameter("matteUse")) {
      for (const char* name : {"matte0", "matte1", "matte2", "matte3"})
        mi->setParameter(name, white_point(s), TextureSampler());
      for (const char* name :
           {"matteEye0", "matteEye1", "matteEye2", "matteEye3"})
        mi->setParameter(name, mat4f{});
      // A video's second plane, see video_layer.h.
      if (mat->hasParameter("colours"))
        mi->setParameter("colours", white_point(s), TextureSampler());
      mi->setParameter("matteUse", float4{0.f});
      mi->setParameter("matteSoft", float4{0.f});
    }
    // Nothing is read until the project says which, and there is no bevel until
    // canvas_renderables.h makes one. Filament refuses a sampler that is left
    // unset.
    for (const char* name : {"backdrop", "edge"})
      if (mat->hasParameter(name))
        mi->setParameter(name, white_point(s), TextureSampler());
    looks.push_back(mi);
  }
  // Filament wants a rough bounding box if the entity casts or receives
  // shadows.
  const auto [low, high] = pos_bounds(m->pos);
  // With `together`, the places are drawn in groups of as many as Filament
  // draws in one go, 64, each place being an instance of one entity. A GPU pays
  // for each draw, not for each triangle, so a thousand copies take sixteen
  // draws instead of a thousand. A mesh of two parts, such as a fill and its
  // edge, is not grouped. Filament draws a part for all its instances before
  // the next part, so every edge would lie over every fill, where one copy's
  // fill hid the edge of the copy under it.
  const size_t group =
      together && places.size() > 1 && ends.size() == 1
          ? std::min<size_t>(places.size(),
                             s.engine->getMaxAutomaticInstances())
          : 1;
  for (const mat4f& place : places) {
    const size_t at = (size_t)(&place - places.data());
    if (at % group) continue;
    const size_t count = std::min(group, places.size() - at);
    InstanceBuffer* many = nullptr;
    if (group > 1) {
      many = InstanceBuffer::Builder(count).build(*s.engine);
      many->setLocalTransforms(places.data() + at, count);
    }
    utils::Entity e = utils::EntityManager::get().create();
    s.engine->getTransformManager().create(e, {}, many ? mat4f{} : place);
    RenderableManager::Builder b(ends.size());
    for (size_t k = 0; k < ends.size(); ++k) {
      const uint32_t from = k ? ends[k - 1] : 0;
      b.geometry(k, RenderableManager::PrimitiveType::TRIANGLES, vb, ib, from,
                 ends[k] - from)
          .material(k, looks[k]);
    }
    b.boundingBox(
         {(low + high) * 0.5f, max((high - low) * 0.5f, float3{1e-3f})})
        .culling(false)
        .castShadows(shadows)
        .receiveShadows(shadows)
        .layerMask(0xFF, layer);
    if (many)
      b.instances(count, many);
    else
      b.instances((size_t)copies);
    b.priority((uint8_t)order).build(*s.engine, e);
    s.scene->addEntity(e);
    s.renderables.push_back({e, m, (int)at, place, false, many, (int)count});
  }
  return looks;
}

MaterialInstance* add(Stage& s, Mesh* m, const char* filamat,
                      std::vector<mat4f> places, uint8_t layer, bool shadows,
                      int copies, int order, bool together) {
  const std::vector<MaterialInstance*> looks = add_parts(
      s, m, filamat, places, {}, layer, shadows, copies, order, together);
  return looks.empty() ? nullptr : looks[0];
}

void stage_set_tone_keep(Stage& s, float on, bool force) {
  if (!force && s.toneKeep == on) return;
  s.toneKeep = on;
  auto& faces = s.engine->getRenderableManager();
  for (const Stage::Renderable& built : s.renderables) {
    if (built.matte || !s.scene->hasEntity(built.thing)) continue;
    const auto at = faces.getInstance(built.thing);
    if (!at) continue;
    // Post-process-free overlay entities (0x04) render via linear view_overlay
    // with toneKeep=0; never overwrite them with the main view's toneKeep.
    if (faces.getLayerMask(at) == 0x04) continue;
    for (size_t k = 0; k < faces.getPrimitiveCount(at); ++k) {
      MaterialInstance* mi = faces.getMaterialInstanceAt(at, k);
      if (!mi) continue;
      const Material* mat = mi->getMaterial();
      if (!mat->hasParameter("toneKeep")) continue;
      const char* nm = mat->getName();
      if (nm && strncmp(nm, "Effected", 8) == 0) continue;
      mi->setParameter("toneKeep", on);
    }
  }
}

void more_parts(Stage& s, Mesh* m, size_t parts, MaterialInstance* look) {
  auto& faces = s.engine->getRenderableManager();
  for (size_t idx : stage_renderables_for(s, m)) {
    const Stage::Renderable& built = s.renderables[idx];
    const auto at = faces.getInstance(built.thing);
    const uint8_t mask = faces.getLayerMask(at), order = faces.getPriority(at),
                  channel = faces.getChannel(at);
    const uint16_t blend = faces.getBlendOrderAt(at, 0);
    const bool everywhere = faces.isGlobalBlendOrderEnabledAt(at, 0);
    const Box box = faces.getAxisAlignedBoundingBox(at);
    RenderableManager::Builder b(parts);
    for (size_t k = 0; k < parts; ++k)
      b.geometry(k, RenderableManager::PrimitiveType::TRIANGLES, m->vb, m->ib,
                 0, 0)
          .material(k, look)
          .blendOrder(k, blend)
          .globalBlendOrderEnabled(k, everywhere);
    b.boundingBox(box)
        .culling(false)
        .castShadows(false)
        .receiveShadows(false)
        .layerMask(0xFF, mask)
        .priority(order)
        .channel(channel)
        .build(*s.engine, built.thing);
  }
  if (m) m->lastEnds.clear();
}

void reshape(Stage& s, Mesh* m, const std::vector<uint32_t>& ends,
             uint32_t flags) {
  VertexBuffer* oldVb = nullptr;
  IndexBuffer* oldIb = nullptr;
  const size_t n = m->pos.size();
  if (!n || m->idx.empty()) return;
  filament::BufferObject* oldObject[3] = {nullptr, nullptr, nullptr};
  const bool rebuiltVb = !m->vb || n > m->vbRoom;
  if (rebuiltVb) {
    oldVb = m->vb, m->vbRoom = (uint32_t)(n + n / 4 + 16);
    std::copy(m->object, m->object + 3, oldObject);
    m->vb = mesh_buffers(s, *m, m->vbRoom);
    flags |= kMeshPos | kMeshQuat | kMeshUv | kMeshColor | kMeshUv1;
  }
  const bool rebuiltIb = !m->ib || m->idx.size() > m->ibRoom;
  if (rebuiltIb) {
    oldIb = m->ib,
    m->ibRoom = (uint32_t)(m->idx.size() + m->idx.size() / 4 + 48);
    m->ib = IndexBuffer::Builder()
                .indexCount(m->ibRoom)
                .bufferType(IndexBuffer::IndexType::UINT)
                .build(*s.engine);
    flags |= kMeshIdx;
  }
  if ((flags & kMeshQuat) || m->quat.size() != n) {
    compute_mesh_quats(*m);
    flags |= kMeshQuat;
  }
  mesh_points(s, *m, m->vb, n, flags);
  if (flags & kMeshIdx)
    m->ib->setBuffer(*s.engine,
                     copied(m->idx.data(), m->idx.size() * sizeof(uint32_t)));
  if (rebuiltVb || rebuiltIb || m->lastEnds != ends) {
    auto& faces = s.engine->getRenderableManager();
    for (size_t idx : stage_renderables_for(s, m)) {
      const Stage::Renderable& built = s.renderables[idx];
      const auto at = faces.getInstance(built.thing);
      const size_t primCount = faces.getPrimitiveCount(at);
      for (size_t k = 0; k < primCount; ++k) {
        if (k < ends.size()) {
          const uint32_t from = k ? ends[k - 1] : 0;
          faces.setGeometryAt(at, k, RenderableManager::PrimitiveType::TRIANGLES,
                              m->vb, m->ib, from, ends[k] - from);
        } else {
          faces.setGeometryAt(at, k, RenderableManager::PrimitiveType::TRIANGLES,
                              m->vb, m->ib, 0, 0);
        }
      }
    }
    m->lastEnds = ends;
  }
  if (oldVb) s.engine->destroy(oldVb);
  for (filament::BufferObject* o : oldObject)
    if (o) s.engine->destroy(o);
  if (oldIb) s.engine->destroy(oldIb);
  ++m->revision;
}

}  // namespace motolii
