#include "base/runtime_errors.h"
#include "stage/render/render_layers.h"

#include <backend/DriverEnums.h>
#include <filament/Camera.h>
#include <filament/Color.h>
#include <filament/Engine.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderTarget.h>
#include <filament/Fence.h>
#include <filament/RenderableManager.h>
#include <filament/Renderer.h>
#include <filament/Scene.h>
#include <filament/Texture.h>
#include <filament/TextureSampler.h>
#include <filament/TransformManager.h>
#include <filament/View.h>
#include <filament/Viewport.h>
#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <utils/EntityManager.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <string>
#include <thread>
#include <vector>

#include "stage/render/render_stage.h"

namespace motolii {

using filament::ACCURATE;
using filament::Camera;
using filament::Color;
using filament::MaterialInstance;
using filament::RenderTarget;
using filament::sRGBColor;
using filament::Texture;
using filament::TextureSampler;
using filament::View;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;
namespace backend = filament::backend;

namespace {
// Returns a typical thickness of the solid: four times its volume divided by
// its surface area. That is two thirds of the width for a ball, the width for a
// bar, and twice the thickness for a sheet. The glass materials below take
// their depth from it, so the caller does not have to supply one.
float usual_depth(const Mesh* m) {
  double volume = 0, surface = 0;
  for (size_t i = 0; i + 2 < m->idx.size(); i += 3) {
    const float3 a = m->pos[m->idx[i]], b = m->pos[m->idx[i + 1]],
                 c = m->pos[m->idx[i + 2]];
    volume += dot(a, cross(b, c)) / 6.0;
    surface += length(cross(b - a, c - a)) / 2.0;
  }
  if (surface <= 1e-6) return 0.f;
  return (float)(4.0 * std::fabs(volume) / surface);
}

// Adds glass rendered with Filament's own refraction, absorption, dispersion
// and reflection of the environment (own_glass.mat). Its depth comes from the
// mesh itself. Returns the material instance, or nullptr if the material could
// not be built. colour: the colour white light has after travelling a typical
// depth of this glass. {1, 1, 1} is clear. crushed: how strongly the faces lean
// in different directions. 0 is smooth. Thin, bent solids such as blades,
// ribbons and sheets look good in it. Unlike thick_glass it does not show its
// own far side.
MaterialInstance* own_glass(Stage& s, Mesh* m, std::vector<mat4f> places,
                            float3 colour = float3{1.f}, float crushed = 0.f) {
  MaterialInstance* mi = add(s, m, "own_glass.filamat", places, 2);
  if (!mi) return nullptr;
  // The depth is exaggerated eight times so that what is behind the glass swims
  // in it; clamp positive so open sheets never divide by zero.
  const float scale = places.empty() ? 1.f : length(places[0][0].xyz);
  const float deep = std::max(1e-4f, 8.f * usual_depth(m) * scale);
  mi->setParameter("thickness", deep);
  mi->setParameter("absorb", float3{-std::log(std::max(colour.x, 1e-3f)),
                                    -std::log(std::max(colour.y, 1e-3f)),
                                    -std::log(std::max(colour.z, 1e-3f))} /
                                 deep);
  mi->setParameter("lean", crushed);
  mi->setParameter("film", 0.f);
  mi->setParameter("split", 0.5f);
  return mi;
}
}  // namespace

MaterialInstance* solid_wear(Stage& s, Mesh* m, std::vector<mat4f> places,
                             const std::string& wears, float3 tone, float ior,
                             float split, float swim, float dark, float vivid,
                             float metal) {
  MaterialInstance* mi = nullptr;
  if (wears == "filament_glass") {
    // With dark at 4 the glass colour is exactly tone.
    const float3 left =
        float3{std::pow(tone.x, 0.25f * dark), std::pow(tone.y, 0.25f * dark),
               std::pow(tone.z, 0.25f * dark)};
    if (!(mi = own_glass(s, m, places, left, 0.06f * swim))) return nullptr;
    mi->setParameter("ior", ior), mi->setParameter("split", split),
        mi->setParameter("film", std::clamp(vivid / 3.f, 0.f, 1.f));
  } else if (wears == "lacquer") {
    if (!(mi = add(s, m, "blade.filamat", places))) return nullptr;
    const float3 own = Color::toLinear<ACCURATE>(sRGBColor{tone});
    mi->setParameter("dark", own * 0.3f), mi->setParameter("light", own),
        mi->setParameter("metal", metal), mi->setParameter("hatch", 0.f);
  } else if (wears == "bubble") {
    if (!(mi = add(s, m, "bubble_worn.filamat", places))) return nullptr;
    mi->setParameter("strength", vivid);
  }
  return mi;
}

MaterialInstance* thick_glass(Stage& s, Mesh* m, std::vector<mat4f> places) {
  if (!s.view_through) {
    s.through = Texture::Builder()
                    .width(s.w)
                    .height(s.h)
                    .levels(1)
                    .usage(Texture::Usage::COLOR_ATTACHMENT |
                           Texture::Usage::SAMPLEABLE)
                    .format(Texture::InternalFormat::RGBA16F)
                    .build(*s.engine);
    s.through_depth = Texture::Builder()
                          .width(s.w)
                          .height(s.h)
                          .levels(1)
                          .usage(Texture::Usage::DEPTH_ATTACHMENT |
                                 Texture::Usage::SAMPLEABLE)
                          .format(Texture::InternalFormat::DEPTH32F)
                          .build(*s.engine);
    s.view_through = s.engine->createView();
    s.view_through->setScene(s.scene);
    s.view_through->setCamera(s.camera);
    s.view_through->setViewport({0, 0, (uint32_t)s.w, (uint32_t)s.h});
    s.view_through->setRenderTarget(
        RenderTarget::Builder()
            .texture(RenderTarget::AttachmentPoint::COLOR, s.through)
            .texture(RenderTarget::AttachmentPoint::DEPTH, s.through_depth)
            .build(*s.engine));
    s.view_through->setPostProcessingEnabled(false);
    s.view_through->setVisibleLayers(0xFF, 0x08);
  }
  MaterialInstance* back = add(s, m, "far_side.filamat", places, 8);
  // Layer 16 is drawn only in the image of the scene without the glass.
  MaterialInstance* look = add(s, m, "far_look.filamat", places, 16);
  MaterialInstance* front = add(s, m, "thick_glass.filamat", places, 2);
  if (!back || !look || !front) {
    take_off(s, m);
    return nullptr;
  }
  back->setCullingMode(backend::CullingMode::FRONT);
  look->setCullingMode(backend::CullingMode::FRONT);
  s.view_behind->setVisibleLayers(0x10, 0x10);
  const TextureSampler smooth(TextureSampler::MinFilter::LINEAR,
                              TextureSampler::MagFilter::LINEAR,
                              TextureSampler::WrapMode::CLAMP_TO_EDGE);
  const TextureSampler exact(TextureSampler::MinFilter::NEAREST,
                             TextureSampler::MagFilter::NEAREST,
                             TextureSampler::WrapMode::CLAMP_TO_EDGE);
  front->setParameter("behind", s.behind, smooth);
  s.behindRead = true;
  front->setParameter("farSide", s.through, smooth);
  front->setParameter("farDepth", s.through_depth, exact);
  // A typical thickness of the solid: four times its volume over its surface
  // area. It is computed once here. A path through the glass much longer than
  // this is the glass seen along itself, and goes dark.
  const float usual = usual_depth(m) * length(places[0][0].xyz);
  // A bar or a sheet has places where it is seen along itself. A lump such as a
  // ball or a gem has none: its longest path is straight through the middle,
  // about 1.5 times `usual`. So the closer the solid is to a lump, measured as
  // its typical depth against how far it reaches, the longer a path must be
  // before it counts as long. This keeps the middle of a gem clear.
  float3 mid{0.f};
  for (float3 p : m->pos) mid += p;
  mid = mid / (float)m->pos.size();
  float reach = 0.f;
  for (float3 p : m->pos) reach = std::max(reach, length(p - mid));
  // lump is about 0.67 for a ball, 0.38 for a cube and 0.1 for a ring of bar.
  const float lump = usual / (2.f * reach * length(places[0][0].xyz));
  const float longFrom =
      1.f + 0.7f * std::min(std::max((lump - 0.3f) / 0.25f, 0.f), 1.f);
  front->setParameter("ior", 1.5f);
  front->setParameter("thickness", 0.8f * usual);
  // What is behind the glass swims in it, exaggerated. At 1 letters melt.
  front->setParameter("swim", 0.5f);
  front->setParameter("usual", usual);
  front->setParameter("longFrom", longFrom);
  // How fast it darkens. At 7 a ring seen edge-on gets two navy bruises. At 3
  // the dark areas are pale lilac.
  front->setParameter("dark", 4.f);
  // At 14 a yellow haze appears far beside every dark area. At 20 an orange
  // stain runs along every edge.
  front->setParameter("edgeFire", 13.f);
  // At 0.2 the colours turn to blocks.
  front->setParameter("split", 0.10f);
  // Each sample is one colour of the rainbow. 8 samples cost 0.6 ms more.
  front->setParameter("samples", 6.f);
  // Applied after the darkening, so the rainbow at the edge is the most vivid
  // part. From 1.35 up it looks neon.
  front->setParameter("vivid", 1.3f);
  // The glass's own environment light from studio.glsl. It is the same wherever
  // the glass is put.
  front->setParameter("roomGain", 1.f);
  return front;
}

void release_matte(Stage& s, int slot) {
  if (slot < 0 || slot >= (int)s.mattes.size()) return;
  Stage::Matte& m = s.mattes[(size_t)slot];
  if (!m.scene) return;  // already free
  // Rebind any surviving MaterialInstance referencing this slot's frameTexture
  // back to white_point(s) before destroying the texture, preventing Filament
  // descriptor-set PreconditionPanic / UAF on the next render pass.
  static const char* const matteNames[] = {"matte0", "matte1", "matte2",
                                           "matte3"};
  Texture* wp = white_point(s);
  const TextureSampler wpSamp;
  for (const Stage::Cut& c : s.cuts) {
    if (c.matte != slot || !c.look) continue;
    if (c.look->getMaterial()->hasParameter("matteUse")) {
      if (c.slot >= 0 && c.slot < 4)
        c.look->setParameter(matteNames[c.slot], wp, wpSamp);
      c.look->setParameter("matteUse", float4{0.f});
    }
  }
  std::erase_if(s.cuts, [slot](const Stage::Cut& c) { return c.matte == slot; });
  // View::setRenderTarget only replaces its pointer without destroying the old target.
  if (m.view) {
    filament::RenderTarget* rt = m.view->getRenderTarget();
    m.view->setRenderTarget(nullptr);
    if (rt) s.engine->destroy(rt);
    s.engine->destroy(m.view);
  }
  if (m.frameTexture) s.engine->destroy(m.frameTexture);
  if (m.scene) s.engine->destroy(m.scene);
  // The camera this matte made for itself (one riding on a mesh). The project
  // camera (eye == s.film) is not the matte's to destroy.
  if (m.eye && m.eye != s.film && !m.eyeOwned.isNull()) {
    s.engine->destroyCameraComponent(m.eyeOwned);
    utils::EntityManager::get().destroy(m.eyeOwned);
  }
  m = Stage::Matte{};  // scene = nullptr marks the slot free for reuse.
}

void matte_picture(Stage& s, int slot, Texture* frameTexture) {
  if (slot < 0 || slot >= (int)s.mattes.size()) return;
  const Stage::Matte& m = s.mattes[(size_t)slot];
  if (!m.scene) return;
  auto& rm = s.engine->getRenderableManager();
  Texture* const tex = frameTexture ? frameTexture : white_point(s);
  const TextureSampler linear(TextureSampler::MinFilter::LINEAR,
                              TextureSampler::MagFilter::LINEAR);
  for (const Stage::Renderable& r : s.renderables) {
    if (!r.matte || !m.scene->hasEntity(r.thing)) continue;
    if (auto ri = rm.getInstance(r.thing)) {
      if (auto* mi = rm.getMaterialInstanceAt(ri, 0)) {
        mi->setParameter("picture", tex, linear);
      }
    }
  }
}

int matte(Stage& s, Mesh* m, std::vector<mat4f> places, Texture* frameTexture,
          bool byLight, float strength, int into, const Mesh* on) {
  auto& tm = s.engine->getTransformManager();
  const bool createdSlot = into < 0;
  if (createdSlot) {
    Stage::Matte built{};
    // A matte in the project camera's image has twice the resolution of the
    // screen.
    uint32_t w = 2 * (uint32_t)s.w, h = 2 * (uint32_t)s.h;
    built.eye = s.film;
    built.onPlace = mat4f{};
    for (const Stage::Renderable& d : s.renderables) {
      if (!on || d.of != on) continue;
      const auto [low, high] = pos_bounds(on->pos);
      // A camera in front of the mesh, looking along its z axis at all of it,
      // that moves with the mesh.
      utils::Entity e = utils::EntityManager::get().create();
      tm.create(e, tm.getInstance(d.thing),
                mat4f::translation(float3{0.f, 0.f, high.z + 1.f}));
      built.eye = s.engine->createCamera(e);
      built.eyeOwned = e;
      built.eye->setProjection(Camera::Projection::ORTHO, low.x, high.x, low.y,
                               high.y, 0.1, double(high.z - low.z) + 2.0);
      // Pixels per unit chosen so that the longer side has the screen's
      // resolution.
      const float fine =
          (float)std::max(s.w, s.h) / std::max(high.x - low.x, high.y - low.y);
      w = 2 * (uint32_t)std::lround(0.5f * fine * (high.x - low.x));
      h = 2 * (uint32_t)std::lround(0.5f * fine * (high.y - low.y));
      built.on = d.thing;
      built.onPlace = d.place;
      break;
    }
    uint8_t levels = 1;
    while ((std::max(w, h) >> levels) > 0) ++levels;
    built.frameTexture =
        Texture::Builder()
            .width(w)
            .height(h)
            .levels(levels)
            .format(Texture::InternalFormat::R8)
            .usage(Texture::Usage::COLOR_ATTACHMENT |
                   Texture::Usage::SAMPLEABLE | Texture::Usage::GEN_MIPMAPPABLE)
            .build(*s.engine);
    built.scene = s.engine->createScene();
    built.view = s.engine->createView();
    built.view->setScene(built.scene);
    built.view->setCamera(built.eye);
    built.view->setViewport({0, 0, w, h});
    built.view->setRenderTarget(
        RenderTarget::Builder()
            .texture(RenderTarget::AttachmentPoint::COLOR, built.frameTexture)
            .build(*s.engine));
    built.view->setPostProcessingEnabled(false);
    // Reuse the first free slot a release_matte left behind, else grow the
    // vector. Existing cuts' matte indices past a free slot stay valid because
    // the slot keeps its index, only its contents change.
    int free = -1;
    for (int i = 0; i < (int)s.mattes.size(); ++i)
      if (!s.mattes[(size_t)i].scene) {
        free = i;
        break;
      }
    if (free >= 0) {
      s.mattes[(size_t)free] = built;
      into = free;
    } else {
      s.mattes.push_back(built);
      into = (int)s.mattes.size() - 1;
    }
  }
  Stage::Matte& to = s.mattes[(size_t)into];
  MaterialInstance* shape = add(s, m, "matte.filamat", places);
  if (!shape) {
    if (createdSlot) release_matte(s, into);
    return -1;
  }
  // Move the shape into the matte's own scene so that it appears in no other
  // image.
  for (size_t i = s.renderables.size() - places.size();
       i < s.renderables.size(); ++i) {
    s.scene->remove(s.renderables[i].thing);
    to.scene->addEntity(s.renderables[i].thing);
    s.renderables[i].matte = true;
    if (to.eye == s.film) continue;
    // For a matte on a mesh, the place is relative to that mesh from now on.
    s.renderables[i].place = inverse(to.onPlace) * s.renderables[i].place;
    tm.setParent(tm.getInstance(s.renderables[i].thing), tm.getInstance(to.on));
    tm.setTransform(tm.getInstance(s.renderables[i].thing),
                    s.renderables[i].place);
  }
  shape->setParameter("picture", frameTexture ? frameTexture : white_point(s),
                      TextureSampler(TextureSampler::MinFilter::LINEAR,
                                     TextureSampler::MagFilter::LINEAR));
  shape->setParameter("byLight", byLight ? 1.f : 0.f);
  shape->setParameter("strength", strength);
  // A solid draws its near faces only, so that it covers once.
  if (!frameTexture) shape->setCullingMode(backend::CullingMode::BACK);
  return into;
}

void unmatte_look(Stage& s, MaterialInstance* look) {
  if (!look) return;
  std::erase_if(s.cuts, [look](const Stage::Cut& c) { return c.look == look; });
  if (look->getMaterial()->hasParameter("matteUse")) {
    Texture* wp = white_point(s);
    const TextureSampler wpSamp;
    for (const char* name : {"matte0", "matte1", "matte2", "matte3"})
      look->setParameter(name, wp, wpSamp);
    look->setParameter("matteUse", float4{0.f});
    look->setParameter("matteSoft", float4{0.f});
  }
}

bool matted(Stage& s, MaterialInstance* look, int matte, bool inside,
            float soft) {
  static const char* const names[] = {"matte0", "matte1", "matte2", "matte3"};
  // Collect what already cuts this material instance from the stage's list.
  float4 use{0.f}, softs{0.f};
  int n = 0;
  for (const Stage::Cut& c : s.cuts)
    if (c.look == look) use[c.slot] = c.use, softs[c.slot] = c.soft, ++n;
  if (n == 4 || !look->getMaterial()->hasParameter("matteUse")) return false;
  look->setParameter(
      names[n], s.mattes[(size_t)matte].frameTexture,
      TextureSampler(TextureSampler::MinFilter::LINEAR_MIPMAP_LINEAR,
                     TextureSampler::MagFilter::LINEAR,
                     TextureSampler::WrapMode::CLAMP_TO_EDGE));
  use[n] = inside ? 1.f : -1.f;
  // A mip level of the matte's image. Each level is half the size of the one
  // before.
  softs[n] = std::log2(1.f + 2.f * std::max(soft, 0.f));
  look->setParameter("matteUse", use);
  look->setParameter("matteSoft", softs);
  if (soft > 0.f) s.mattes[(size_t)matte].soft = true;
  s.cuts.push_back({look, n, matte, use[n], softs[n]});
  return true;
}

Camera* god_view(Stage& s, bool on) {
  if (on && !s.god) {
    s.godEntity = utils::EntityManager::get().create();
    s.god = s.engine->createCamera(s.godEntity);
    s.god->setExposure(16.0f, 1.0f / 125.0f, 100.0f);
  }
  if (Camera* eye = on ? s.god : s.film; eye != s.camera) {
    s.camera = eye;
    for (View* v : {s.view, s.view_behind, s.view_through, s.view_overlay})
      if (v) v->setCamera(s.camera);
  }
  return s.camera;
}

void time_is(Stage& s, double seconds) {
  // A project with a given frame rate is seen only at whole frames, as with the
  // project frame rate in Alight Motion and the composition frame rate in After
  // Effects.
  s.now = s.frames > 0.0 ? std::floor(seconds * s.frames + 1e-6) / s.frames
                         : seconds;
  seconds = s.now;
  // Copy the keys first and look each one up again before calling it, because a
  // callback can recreate or remove entries while this loop runs. See
  // doc_evaluate.
  std::vector<const void*> all;
  for (const auto& [who, goes] : s.playing) all.push_back(who);
  for (const void* who : all)
    if (const auto it = s.playing.find(who); it != s.playing.end())
      it->second(seconds);
}

void filament_render_offscreen(Stage& s, View* view) {
  if (!s.renderer || !view) return;
  if (s.inFilamentFrame) {
    s.renderer->render(view);
  } else {
    s.renderer->renderStandaloneView(view);
  }
}

void filament_sync_submit(Stage& s) {
  if (!s.engine) return;
  // FFence::wait() only waits for FEngine::loop's CPU command queue to pass
  // this point (after WebGPUDriver::flush/commit calls wgpuQueueSubmit),
  // without stalling the CPU for GPU execution completion.
  filament::Fence::waitAndDestroy(s.engine->createFence(),
                                  filament::Fence::Mode::FLUSH);
}

void stage_run_pre_passes(Stage& s) {
  // Continuously rasterize vector layers (Skia Graphite / ThorVG Lottie) on
  // Dawn for the live camera & viewport before backdrop/FX/main Filament draws.
  if (s.continuousRasterize) {
    if (s.scene && s.camera && s.view)
      s.continuousRasterize(s, s.scene, *s.camera, s.view->getViewport());
    if (s.hasOverlay && s.view_overlay && s.view_overlay->getScene() &&
        s.camera && s.view) {
      s.continuousRasterize(s, s.view_overlay->getScene(), *s.camera,
                            s.view->getViewport());
    }
    for (const Stage::Matte& m : s.mattes) {
      if (m.scene && m.view && m.eye)
        s.continuousRasterize(s, m.scene, *m.eye, m.view->getViewport());
    }
  }
  // Render mattes before backdrop/FX pre-passes so group FX and view_behind
  // sample the current frame's matte instead of a 1-frame-stale texture.
  if (!s.mattes.empty() &&
      (s.backdropRead || !s.once.empty() || !s.before.empty())) {
    for (Stage::Matte& m : s.mattes) {
      if (!m.view) continue;
      filament_render_offscreen(s, m.view);
      if (m.soft && m.frameTexture) m.frameTexture->generateMipmaps(*s.engine);
    }
  }
  // Offscreen per-layer producers & effects run outside beginFrame/endFrame so
  // Filament submits via renderStandaloneView() and Dawn/ANGLE passes consume
  // SharedImages over MTLSharedEvent with zero GPU stalls.
  if (s.backdropRead) {
    filament_render_offscreen(s, s.view_behind);
    filament_sync_submit(s);
  }
  for (const auto& [of, one] : s.once) one();
  s.once.clear();
  for (const auto& one : s.before) one();
}

void stage_run_viz(Stage& s) {
  s.vizOut = nullptr;
  if (!s.vizOver && !s.vizLastly) return;
  filament_sync_submit(s);
  if (s.vizOver) s.vizOver();
  if (s.vizLastly) s.vizLastly();
}

bool begins(Stage& s) {
  // Causal timeline roll-up: if any active NEEDS_FEEDBACK effect missed its
  // GPU frame history cache (e.g., cold discrete jump `at 2.0; still` or
  // forward scrub), simulate the minimal required causal window offscreen
  // BEFORE aiming and rendering the target frame.
  if (s.causalRollup && !s.rollingUp) s.causalRollup();
  ++s.frameCount;
  static const char* const eyes[] = {"matteEye0", "matteEye1", "matteEye2",
                                     "matteEye3"};
  // Aim offscreen views once per frame before pre-passes & beginFrame.
  for (const auto& one : s.aim) one();
  for (const Stage::Cut& c : s.cuts) {
    if (c.matte < 0 || c.matte >= (int)s.mattes.size()) continue;
    const Camera* eye = s.mattes[(size_t)c.matte].eye;
    if (!eye || !c.look) continue;
    c.look->setParameter(
        eyes[c.slot], mat4f(eye->getProjectionMatrix() * eye->getViewMatrix()));
  }
  stage_run_pre_passes(s);
  for (int tries = 0; !s.renderer->beginFrame(s.swap); ++tries) {
    if (tries >= 400) {
      report_runtime_error("filament",
                           "Renderer::beginFrame timed out after 400 tries");
      return false;
    }
    std::this_thread::sleep_for(std::chrono::microseconds(250));
  }
  s.inFilamentFrame = true;
  return true;
}

void textures_of(Stage& s) {
  for (Stage::Matte& m : s.mattes) {
    if (!m.view) continue;
    s.renderer->render(m.view);
    if (m.soft) m.frameTexture->generateMipmaps(*s.engine);
  }
  // The image of what is behind is drawn only once glass or paper reads it,
  // because it is a whole pass over the points of every entity.
  if (s.behindRead) {
    stage_fit_backdrop(s, s.film);
    s.renderer->render(s.view_behind);
  }
  if (s.view_through) s.renderer->render(s.view_through);
  // Fit backdrop to the active view camera (widened desk `s.god` or `s.film`)
  // so infinite canvas and Camera View both fill edge-to-edge without seams.
  stage_fit_backdrop(s, s.camera);
  // A single view, because everything is in the stage's own scene.
  s.renderer->render(s.view);
  // Composite post-processing-free overlay layers (`post_process == 0`) on top
  // without clearing `view`'s color buffer.
  if (s.hasOverlay && s.view_overlay) {
    const auto clearWas = s.renderer->getClearOptions();
    auto overlayClear = clearWas;
    overlayClear.clear = false;
    overlayClear.discard = false;
    s.renderer->setClearOptions(overlayClear);
    s.view_overlay->setRenderTarget(s.view->getRenderTarget());
    s.view_overlay->setViewport(s.view->getViewport());
    s.view_overlay->setCamera(&s.view->getCamera());
    s.renderer->render(s.view_overlay);
    s.renderer->setClearOptions(clearWas);
  }
  for (const auto& one : s.after) one();
  if (s.over) s.over();
}

void stage_fit_backdrop(Stage& s, filament::Camera* cam) {
  if (!s.backdropMesh || !cam || s.backdropHigh <= 0.f ||
      s.backdropAspect <= 0.f)
    return;
  using filament::math::double3;
  using filament::math::double4;
  using filament::math::mat4;
  using filament::math::mat4f;
  const mat4 proj = cam->getProjectionMatrix();
  const mat4 invProj = inverse(proj);
  const double near = cam->getNear();
  const double far = cam->getCullingFar();
  const double depth =
      std::clamp(6.0, near * 2.0, std::max(near * 4.0, far * 0.5));
  const double4 pClip = proj * double4{0.0, 0.0, -depth, 1.0};
  const double cz = pClip.z, cw = pClip.w;
  if (!std::isfinite(cz) || !std::isfinite(cw) || std::fabs(cw) < 1e-9) return;
  const double4 q0 = invProj * double4{0.0, 0.0, cz, cw};
  const double4 qR = invProj * double4{cw, 0.0, cz, cw};
  const double4 qT = invProj * double4{0.0, cw, cz, cw};
  if (std::fabs(q0.w) < 1e-9 || std::fabs(qR.w) < 1e-9 ||
      std::fabs(qT.w) < 1e-9)
    return;
  const double cx = q0.x / q0.w;
  const double cy = q0.y / q0.w;
  const double halfW = std::fabs(qR.x / qR.w - cx);
  const double halfH = std::fabs(qT.y / qT.w - cy);
  if (!std::isfinite(cx) || !std::isfinite(cy) || !std::isfinite(halfW) ||
      !std::isfinite(halfH) || halfW <= 0.0 || halfH <= 0.0)
    return;
  const double sx = (2.0 * halfW * 1.002) /
                    ((double)s.backdropHigh * (double)s.backdropAspect);
  const double sy = (2.0 * halfH * 1.002) / (double)s.backdropHigh;
  const mat4f world(cam->getModelMatrix() *
                    mat4::translation(double3{cx, cy, -depth}) *
                    mat4::scaling(double3{sx, sy, 1.0}));
  auto& tm = s.engine->getTransformManager();
  for (size_t idx : stage_renderables_for(s, s.backdropMesh)) {
    Stage::Renderable& r = s.renderables[idx];
    r.place = world;
    if (const auto ti = tm.getInstance(r.thing)) tm.setTransform(ti, world);
  }
}

bool draw(Stage& s, std::vector<uint8_t>* pic, bool wait) {
  if (s.w <= 0 || s.h <= 0) return false;
  if (pic) {
    const size_t need = (size_t)s.w * (size_t)s.h * 4u;
    if (pic->size() < need) pic->resize(need);
  }
  if (!begins(s)) return false;
  const bool vizHandlesOutput = (s.vizOver != nullptr);
  RenderTarget* savedRt = nullptr;
  WGPUTexture readTarget = nullptr;
  if (pic && !vizHandlesOutput && s.dawn) {
    savedRt = s.view->getRenderTarget();
    if (savedRt) {
      readTarget = stage_wgpu_of(s, savedRt);
    } else {
      if (s.exportWgpu &&
          (wgpuTextureGetWidth(s.exportWgpu) != (uint32_t)s.w ||
           wgpuTextureGetHeight(s.exportWgpu) != (uint32_t)s.h)) {
        stage_destroy_rt(s, s.exportRt);
        stage_destroy_texture(s, s.exportTex);
        release_wgpu_texture(s.dawn.get(), s.exportWgpu);
      }
      if (!s.exportRt) {
        WGPUTexture w = s.dawn->create_texture(
            (uint32_t)s.w, (uint32_t)s.h, WGPUTextureFormat_RGBA8Unorm,
            WGPUTextureUsage_RenderAttachment |
                WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopySrc,
            "stage_export");
        Texture* t = w ? stage_import_texture(
                             s, w, Texture::InternalFormat::RGBA8,
                             Texture::Usage::COLOR_ATTACHMENT |
                                 Texture::Usage::SAMPLEABLE)
                       : nullptr;
        RenderTarget* rt = t ? stage_make_rt(s, t) : nullptr;
        if (rt) {
          s.exportWgpu = w;
          s.exportTex = t;
          s.exportRt = rt;
        } else {
          stage_destroy_texture(s, t);
          release_wgpu_texture(s.dawn.get(), w);
        }
      }
      if (s.exportRt) {
        s.view->setRenderTarget(s.exportRt);
        readTarget = s.exportWgpu;
      }
    }
  }
  textures_of(s);
  if (pic && !vizHandlesOutput && !savedRt && s.exportRt)
    s.view->setRenderTarget(nullptr);
  s.renderer->endFrame();
  s.inFilamentFrame = false;
  stage_run_viz(s);
  if (pic) {
    bool readOk = false;
    if (vizHandlesOutput && s.vizOut && s.dawn) {
      if (WGPUTexture tex = s.vizOut->begin_dawn(true)) {
        readOk = s.dawn->readback_rgba8(
            tex, (uint32_t)s.w, (uint32_t)s.h, pic->data(),
            s.vizOut->origin() == SharedImageOrigin::BottomLeft);
      }
    } else if (!vizHandlesOutput && readTarget && s.dawn) {
      filament_sync_submit(s);
      readOk = s.dawn->readback_rgba8(readTarget, (uint32_t)s.w, (uint32_t)s.h,
                                      pic->data(), /*flip_y=*/false);
    }
    return readOk;
  }
  if (wait) {
    if (s.vizOver || s.vizLastly) {
      if (s.dawn) s.dawn->wait_idle();
    } else {
      s.engine->flushAndWait();
    }
  }
  return true;
}

void take_off(Stage& s, Mesh* m) {
  if (!m) return;
  auto& looks = s.engine->getRenderableManager();
  std::vector<MaterialInstance*> owned;
  for (size_t i = s.renderables.size(); i-- > 0;) {
    if (s.renderables[i].of != m) continue;
    const utils::Entity thing = s.renderables[i].thing;
    if (const auto ri = looks.getInstance(thing)) {
      const size_t prims = looks.getPrimitiveCount(ri);
      for (size_t k = 0; k < prims; ++k) {
        MaterialInstance* mi = looks.getMaterialInstanceAt(ri, k);
        if (mi && mi != mi->getMaterial()->getDefaultInstance() &&
            std::find(owned.begin(), owned.end(), mi) == owned.end()) {
          owned.push_back(mi);
        }
      }
    }
    s.scene->remove(thing);
    s.engine->destroy(thing);
    utils::EntityManager::get().destroy(thing);
    // The instance buffer is destroyed after the entity that draws with it.
    if (s.renderables[i].many) s.engine->destroy(s.renderables[i].many);
    s.renderables.erase(s.renderables.begin() + (long)i);
  }
  for (MaterialInstance* look : owned) {
    // No matte camera matrix or scissor is set on it any more.
    std::erase_if(s.cuts, [look](const Stage::Cut& c) { return c.look == look; });
    std::erase_if(s.scissors,
                  [look](const Stage::Scissor& sc) { return sc.look == look; });
    // The material instance goes with its entities.
    s.engine->destroy(look);
  }
  destroy_mesh_gpu(s, m);
}

void stage_bind_texture(MaterialInstance* look, const char* name, Texture* tex,
                        StageSamplerMode mode) {
  if (!look || !tex) return;
  TextureSampler samp;
  switch (mode) {
    case StageSamplerMode::LinearClamp:
      samp = TextureSampler(TextureSampler::MinFilter::LINEAR,
                            TextureSampler::MagFilter::LINEAR,
                            TextureSampler::WrapMode::CLAMP_TO_EDGE);
      break;
    case StageSamplerMode::LinearMipClamp:
      samp = TextureSampler(TextureSampler::MinFilter::LINEAR_MIPMAP_LINEAR,
                            TextureSampler::MagFilter::LINEAR,
                            TextureSampler::WrapMode::CLAMP_TO_EDGE);
      break;
    case StageSamplerMode::LinearRepeat:
      samp = TextureSampler(TextureSampler::MinFilter::LINEAR,
                            TextureSampler::MagFilter::LINEAR,
                            TextureSampler::WrapMode::REPEAT);
      break;
    case StageSamplerMode::LinearMipRepeat:
      samp = TextureSampler(TextureSampler::MinFilter::LINEAR_MIPMAP_LINEAR,
                            TextureSampler::MagFilter::LINEAR,
                            TextureSampler::WrapMode::REPEAT);
      break;
    default:
      break;
  }
  look->setParameter(name, tex, samp);
}

void stage_bind_texture_wrap(MaterialInstance* look, const char* name,
                             Texture* tex, bool linear, int wrapS, int wrapT) {
  if (!look || !tex) return;
  constexpr TextureSampler::WrapMode wraps[] = {
      TextureSampler::WrapMode::CLAMP_TO_EDGE, TextureSampler::WrapMode::REPEAT,
      TextureSampler::WrapMode::MIRRORED_REPEAT};
  TextureSampler samp(
      linear ? TextureSampler::MinFilter::LINEAR
             : TextureSampler::MinFilter::NEAREST,
      linear ? TextureSampler::MagFilter::LINEAR
             : TextureSampler::MagFilter::NEAREST);
  samp.setWrapModeS(wraps[std::clamp(wrapS, 0, 2)]);
  samp.setWrapModeT(wraps[std::clamp(wrapT < 0 ? wrapS : wrapT, 0, 2)]);
  look->setParameter(name, tex, samp);
}

StageViewport stage_view_viewport(const View* v) {
  if (!v) return {};
  const filament::Viewport vp = v->getViewport();
  return {vp.left, vp.bottom, vp.width, vp.height};
}

void stage_set_view_viewport(View* v, StageViewport vp) {
  if (v) v->setViewport({vp.x, vp.y, vp.width, vp.height});
}

void stage_copy_view_viewport(View* dst, const View* src) {
  if (dst && src) dst->setViewport(src->getViewport());
}

bool stage_view_translucent(const View* v) {
  return v && v->getBlendMode() == View::BlendMode::TRANSLUCENT;
}

void stage_set_view_translucent(View* v, bool translucent) {
  if (v)
    v->setBlendMode(translucent ? View::BlendMode::TRANSLUCENT
                                : View::BlendMode::OPAQUE);
}

void stage_flush_and_wait(Stage& s) {
  if (s.engine) s.engine->flushAndWait();
}

void stage_entity_set_transform(Stage& s, utils::Entity e, const mat4f& place) {
  auto& tm = s.engine->getTransformManager();
  tm.setTransform(tm.getInstance(e), place);
}

mat4f stage_entity_world_transform(Stage& s, utils::Entity e) {
  auto& tm = s.engine->getTransformManager();
  return tm.getWorldTransform(tm.getInstance(e));
}

void stage_entity_for_each_material(
    Stage& s, utils::Entity e,
    const std::function<void(MaterialInstance*)>& fn) {
  auto& rm = s.engine->getRenderableManager();
  const auto inst = rm.getInstance(e);
  if (!inst) return;
  for (size_t k = 0; k < rm.getPrimitiveCount(inst); ++k)
    fn(rm.getMaterialInstanceAt(inst, k));
}

void stage_entity_set_material_at(Stage& s, utils::Entity e, size_t prim,
                                  MaterialInstance* mi) {
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e))
    rm.setMaterialInstanceAt(inst, prim, mi);
}

MaterialInstance* stage_entity_material_at(Stage& s, utils::Entity e,
                                           size_t prim) {
  auto& rm = s.engine->getRenderableManager();
  const auto inst = rm.getInstance(e);
  return inst ? rm.getMaterialInstanceAt(inst, prim) : nullptr;
}

void stage_entity_set_shadows(Stage& s, utils::Entity e, bool cast,
                              bool receive) {
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e)) {
    rm.setCastShadows(inst, cast);
    rm.setReceiveShadows(inst, receive);
  }
}

void stage_entity_set_layer_mask(Stage& s, utils::Entity e, uint8_t select,
                                 uint8_t values) {
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e))
    rm.setLayerMask(inst, select, values);
}

void stage_entity_set_blend_order(Stage& s, utils::Entity e, size_t prim,
                                  uint16_t order) {
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e))
    rm.setBlendOrderAt(inst, prim, order);
}

void stage_entity_set_global_blend_order(Stage& s, utils::Entity e, size_t prim,
                                         bool enable) {
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e))
    rm.setGlobalBlendOrderEnabledAt(inst, prim, enable);
}

void stage_render_continuous_vectors(Stage& s, filament::Scene* sc,
                                     const Camera& cam, const View* view) {
  if (s.continuousRasterize && view)
    s.continuousRasterize(s, sc, cam, view->getViewport());
}

void stage_destroy_entity(Stage& s, utils::Entity e) {
  if (s.engine) s.engine->destroy(e);
}

void stage_destroy_material_instance(Stage& s, MaterialInstance* mi) {
  if (s.engine && mi) s.engine->destroy(mi);
}

}  // namespace motolii
