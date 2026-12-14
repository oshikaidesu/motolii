// Implements the Stage render facade inside Filament's render module.
#include "stage/render/render_facade.h"

#include <backend/DriverEnums.h>
#include <backend/PixelBufferDescriptor.h>
#include <gltfio/FilamentAsset.h>
#include <utils/EntityManager.h>
#include <utils/Panic.h>

#include <algorithm>
#include <mutex>

#include "community/playcanvas/splatfx.h"
#include "stage/render/gltf_model.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Camera;
using filament::ColorGrading;
using filament::IndirectLight;
using filament::InstanceBuffer;
using filament::Material;
using filament::MaterialInstance;
using filament::RenderTarget;
using filament::RenderableManager;
using filament::Scene;
using filament::Skybox;
using filament::Texture;
using filament::View;
using filament::math::double2;
using filament::math::double3;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat3f;
using filament::math::mat4;
using filament::math::mat4f;

namespace {

Texture::InternalFormat to_fil_fmt(StageTexFormat f) {
  switch (f) {
    case StageTexFormat::Rgba16f: return Texture::InternalFormat::RGBA16F;
    case StageTexFormat::Depth32f: return Texture::InternalFormat::DEPTH32F;
    case StageTexFormat::Depth24: return Texture::InternalFormat::DEPTH24;
    case StageTexFormat::R8: return Texture::InternalFormat::R8;
    case StageTexFormat::Rg8: return Texture::InternalFormat::RG8;
    default: return Texture::InternalFormat::RGBA8;
  }
}

Texture::Usage to_fil_usage(uint32_t m) {
  using U = Texture::Usage;
  uint32_t out = 0;
  if (m & (uint32_t)StageTexUsage::Sampleable) out |= (uint32_t)U::SAMPLEABLE;
  if (m & (uint32_t)StageTexUsage::ColorAttachment) out |= (uint32_t)U::COLOR_ATTACHMENT;
  if (m & (uint32_t)StageTexUsage::DepthAttachment) out |= (uint32_t)U::DEPTH_ATTACHMENT;
  if (m & (uint32_t)StageTexUsage::Uploadable) out |= (uint32_t)U::UPLOADABLE;
  if (m & (uint32_t)StageTexUsage::BlitSrc) out |= (uint32_t)U::BLIT_SRC;
  if (m & (uint32_t)StageTexUsage::BlitDst) out |= (uint32_t)U::BLIT_DST;
  return static_cast<U>(out);
}

template <typename Fn>
void with_rm(Stage& s, utils::Entity e, Fn&& fn) {
  if (!s.engine) return;
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e)) fn(rm, inst);
}

template <typename R, typename Fn>
R query_rm(Stage& s, utils::Entity e, R fallback, Fn&& fn) {
  if (!s.engine) return fallback;
  auto& rm = s.engine->getRenderableManager();
  const auto inst = rm.getInstance(e);
  return inst ? fn(rm, inst) : fallback;
}

Texture* make_tex_2d(Stage& s, uint32_t w, uint32_t h, uint8_t levels,
                     StageTexFormat fmt, uint32_t usageMask, intptr_t nativeId) {
  auto b = Texture::Builder()
               .width(w)
               .height(h)
               .levels(levels ? levels : 1u)
               .format(to_fil_fmt(fmt))
               .usage(to_fil_usage(usageMask));
  if (nativeId) b.sampler(Texture::Sampler::SAMPLER_2D).import(nativeId);
  return b.build(*s.engine);
}

struct PanicForward {
  void (*cb)(void*, const char*, const char*, int) = nullptr;
  void* ctx = nullptr;
};
std::mutex g_panic_mu;
PanicForward g_panic_fwd;

void filament_panic_bridge(void*, const utils::Panic& p) {
  PanicForward local;
  {
    std::lock_guard<std::mutex> hold(g_panic_mu);
    local = g_panic_fwd;
  }
  if (local.cb) local.cb(local.ctx, p.what(), p.getFile(), p.getLine());
}

}  // namespace

// --- Material & MaterialInstance ---
#define STAGE_PARAM_SET(fn, Type) \
  void fn(MaterialInstance* mi, const char* name, Type v) { if (mi) mi->setParameter(name, v); }
STAGE_PARAM_SET(stage_param_float, float)
STAGE_PARAM_SET(stage_param_bool, bool)
STAGE_PARAM_SET(stage_param_float2, const float2&)
STAGE_PARAM_SET(stage_param_float3, const float3&)
STAGE_PARAM_SET(stage_param_float4, const float4&)
STAGE_PARAM_SET(stage_param_mat3, const mat3f&)
STAGE_PARAM_SET(stage_param_mat4, const mat4f&)
#undef STAGE_PARAM_SET

#define STAGE_PARAM_ARR(fn, Type) \
  void fn(MaterialInstance* mi, const char* name, const Type* v, size_t count) { if (mi && v && count) mi->setParameter(name, v, count); }
STAGE_PARAM_ARR(stage_param_floats, float)
STAGE_PARAM_ARR(stage_param_ints, int)
STAGE_PARAM_ARR(stage_param_float2s, float2)
STAGE_PARAM_ARR(stage_param_float3s, float3)
STAGE_PARAM_ARR(stage_param_float4s, float4)
#undef STAGE_PARAM_ARR

float4 stage_param_get_float4(const MaterialInstance* mi, const char* name) {
  return mi ? mi->getParameter<float4>(name) : float4{0.f, 0.f, 0.f, 0.f};
}
void stage_mi_set_depth(MaterialInstance* mi, bool write, bool culling) {
  if (mi) mi->setDepthWrite(write), mi->setDepthCulling(culling);
}
void stage_mi_unset_scissor(MaterialInstance* mi) { if (mi) mi->unsetScissor(); }
MaterialInstance* stage_mi_duplicate(const MaterialInstance* mi) { return mi ? MaterialInstance::duplicate(mi) : nullptr; }
bool stage_mi_has_param(const MaterialInstance* mi, const char* name) { return mi && mi->getMaterial() && mi->getMaterial()->hasParameter(name); }
bool stage_mi_is_transparent(const MaterialInstance* mi) {
  if (!mi || !mi->getMaterial()) return false;
  const auto bm = mi->getMaterial()->getBlendingMode();
  return bm != filament::BlendingMode::OPAQUE && bm != filament::BlendingMode::MASKED;
}
bool stage_mi_is_default(const MaterialInstance* mi) { return mi && mi->getMaterial() && mi == mi->getMaterial()->getDefaultInstance(); }
const Material* stage_mi_material(const MaterialInstance* mi) { return mi ? mi->getMaterial() : nullptr; }
MaterialInstance* stage_mat_create_instance(const Material* m) { return m ? m->createInstance() : nullptr; }
bool stage_mat_has_param(const Material* m, const char* name) { return m && m->hasParameter(name); }
Material* stage_mat_compile_custom(Stage& s, const std::string& matFile,
                                   std::string& why) {
  if (!s.engine) return nullptr;
  std::vector<uint8_t> pkg = custom_material_compile(matFile, s.engine->getJobSystem(), why);
  if (pkg.empty()) return nullptr;
  Material* mat = Material::Builder().package(pkg.data(), pkg.size()).build(*s.engine);
  if (mat) mat->compile(Material::CompilerPriorityQueue::HIGH, filament::UserVariantFilterBit::ALL);
  return mat;
}
void stage_destroy_material(Stage& s, Material* m) { if (s.engine && m) s.engine->destroy(m); }

// --- Camera ---
void stage_cam_look_at(Camera* cam, const double3& eye, const double3& center, const double3& up) { if (cam) cam->lookAt(eye, center, up); }
void stage_cam_set_perspective(Camera* cam, double fovDeg, double aspect, double near, double far) { if (cam) cam->setProjection(fovDeg, aspect, near, far, Camera::Fov::VERTICAL); }
void stage_cam_set_ortho(Camera* cam, double left, double right, double bottom, double top, double near, double far) { if (cam) cam->setProjection(Camera::Projection::ORTHO, left, right, bottom, top, near, far); }
void stage_cam_set_custom_proj(Camera* cam, const mat4& proj, const mat4& culling, double near, double far) { if (cam) cam->setCustomProjection(proj, culling, near, far); }
void stage_cam_set_model(Camera* cam, const mat4& model) { if (cam) cam->setModelMatrix(model); }
void stage_cam_set_exposure(Camera* cam, float ap, float sh, float iso) { if (cam) cam->setExposure(ap, sh, iso); }
void stage_cam_set_focus(Camera* cam, float distance) { if (cam) cam->setFocusDistance(distance); }
void stage_cam_set_shift(Camera* cam, const double2& shift) { if (cam) cam->setShift(shift); }
mat4 stage_cam_view(const Camera* cam) { return cam ? cam->getViewMatrix() : mat4{}; }
mat4 stage_cam_model(const Camera* cam) { return cam ? cam->getModelMatrix() : mat4{}; }
mat4 stage_cam_proj(const Camera* cam) { return cam ? cam->getProjectionMatrix() : mat4{}; }
mat4 stage_cam_culling_proj(const Camera* cam) { return cam ? cam->getCullingProjectionMatrix() : mat4{}; }
double3 stage_cam_pos(const Camera* cam) { return cam ? cam->getPosition() : double3{0.0}; }
double3 stage_cam_forward(const Camera* cam) { return cam ? double3(cam->getForwardVector()) : double3{0.0, 0.0, -1.0}; }
double stage_cam_near(const Camera* cam) { return cam ? cam->getNear() : 0.05; }
double stage_cam_far(const Camera* cam) { return cam ? cam->getCullingFar() : 60.0; }
double stage_cam_fov_deg(const Camera* cam) { return cam ? cam->getFieldOfViewInDegrees(Camera::Fov::VERTICAL) : 30.0; }
void stage_cam_exposure(const Camera* cam, float* ap, float* sh, float* iso) {
  if (!cam) return;
  if (ap) *ap = cam->getAperture();
  if (sh) *sh = cam->getShutterSpeed();
  if (iso) *iso = cam->getSensitivity();
}

// --- Scene & View ---
Scene* stage_scene_create(Stage& s) { return s.engine ? s.engine->createScene() : nullptr; }
void stage_scene_destroy(Stage& s, Scene* sc) { if (s.engine && sc) s.engine->destroy(sc); }
void stage_scene_add(Scene* sc, utils::Entity e) { if (sc) sc->addEntity(e); }
void stage_scene_remove(Scene* sc, utils::Entity e) { if (sc) sc->remove(e); }
bool stage_scene_has(const Scene* sc, utils::Entity e) { return sc && sc->hasEntity(e); }
void stage_scene_set_ibl(Scene* sc, IndirectLight* ibl) { if (sc) sc->setIndirectLight(ibl); }
IndirectLight* stage_scene_get_ibl(const Scene* sc) { return sc ? sc->getIndirectLight() : nullptr; }
void stage_scene_set_skybox_raw(Scene* sc, Skybox* sky) { if (sc) sc->setSkybox(sky); }

View* stage_view_create(Stage& s) { return s.engine ? s.engine->createView() : nullptr; }
void stage_view_destroy(Stage& s, View* v) { if (s.engine && v) s.engine->destroy(v); }
void stage_view_set_scene(View* v, Scene* sc) { if (v) v->setScene(sc); }
Scene* stage_view_get_scene(View* v) { return v ? v->getScene() : nullptr; }
void stage_view_set_camera(View* v, Camera* cam) { if (v) v->setCamera(cam); }
Camera* stage_view_get_camera(View* v) { return (v && v->hasCamera()) ? &v->getCamera() : nullptr; }
void stage_view_set_rt(View* v, RenderTarget* rt) { if (v) v->setRenderTarget(rt); }
RenderTarget* stage_view_get_rt(const View* v) { return v ? v->getRenderTarget() : nullptr; }
void stage_view_set_layers(View* v, uint8_t select, uint8_t values) { if (v) v->setVisibleLayers(select, values); }
void stage_view_set_post_process(View* v, bool enabled) { if (v) v->setPostProcessingEnabled(enabled); }
void stage_view_set_shadowing(View* v, bool enabled) { if (v) v->setShadowingEnabled(enabled); }
void stage_view_set_shadow_pcss(View* v, bool pcss) { if (v) v->setShadowType(pcss ? filament::ShadowType::PCSS : filament::ShadowType::PCF); }
void stage_view_set_grading(View* v, ColorGrading* g) { if (v) v->setColorGrading(g); }

void stage_view_configure_layer_post(Stage& s, View* v, bool enable,
                                     const std::vector<std::string>& viewerJson) {
  if (!v) return;
  if (!enable) {
    v->setPostProcessingEnabled(false);
    v->setAmbientOcclusionOptions({});
    v->setScreenSpaceReflectionsOptions({});
    return;
  }
  v->setPostProcessingEnabled(true);
  v->setAntiAliasing(View::AntiAliasing::NONE);
  v->setMultiSampleAntiAliasingOptions({.enabled = true, .sampleCount = 4});
  if (s.view) {
    v->setAmbientOcclusionOptions(s.view->getAmbientOcclusionOptions());
    v->setScreenSpaceReflectionsOptions(s.view->getScreenSpaceReflectionsOptions());
  }
  v->setBloomOptions({}), v->setFogOptions({}), v->setVignetteOptions({}),
      v->setTemporalAntiAliasingOptions({}), v->setDepthOfFieldOptions({});
  stage_apply_view_json(v, viewerJson);
}
void stage_view_set_dof_coc_scale(View* v, float cocScale) {
  if (!v) return;
  auto dof = v->getDepthOfFieldOptions();
  if (dof.cocScale != cocScale) dof.cocScale = cocScale, v->setDepthOfFieldOptions(dof);
}
void stage_view_set_dof_enabled(View* v, bool enabled) {
  if (!v) return;
  auto dof = v->getDepthOfFieldOptions();
  if (dof.enabled != enabled) dof.enabled = enabled, v->setDepthOfFieldOptions(dof);
}
void stage_view_set_ao_flag(View* v, bool enabled) {
  if (!v) return;
  auto ao = v->getAmbientOcclusionOptions();
  if (ao.enabled != enabled) ao.enabled = enabled, v->setAmbientOcclusionOptions(ao);
}
StageDynResState stage_view_get_dyn_res(const View* v) {
  if (!v) return {};
  const auto o = v->getDynamicResolutionOptions();
  return {o.enabled, o.minScale.x, o.minScale.y, o.maxScale.x, o.maxScale.y, (int)o.quality};
}
void stage_view_set_dyn_res(View* v, const StageDynResState& st) {
  if (!v) return;
  View::DynamicResolutionOptions o;
  o.enabled = st.enabled;
  o.minScale = {st.minX, st.minY};
  o.maxScale = {st.maxX, st.maxY};
  o.quality = static_cast<filament::QualityLevel>(st.quality);
  v->setDynamicResolutionOptions(o);
}

// --- Entity / Renderable / Camera / Destruction ---
utils::Entity stage_entity_create() { return utils::EntityManager::get().create(); }
void stage_entity_destroy_id(utils::Entity e) { if (!e.isNull()) utils::EntityManager::get().destroy(e); }
void stage_entity_destroy_full(Stage& s, utils::Entity e) {
  if (e.isNull()) return;
  if (s.engine) s.engine->destroy(e);
  utils::EntityManager::get().destroy(e);
}
Camera* stage_camera_create(Stage& s, utils::Entity e) { return s.engine ? s.engine->createCamera(e) : nullptr; }
void stage_camera_destroy(Stage& s, utils::Entity e) { if (s.engine && !e.isNull()) s.engine->destroyCameraComponent(e); }
void stage_destroy_instance_buffer(Stage& s, InstanceBuffer* ib) { if (s.engine && ib) s.engine->destroy(ib); }
void stage_destroy_grading(Stage& s, ColorGrading* cg) { if (s.engine && cg) s.engine->destroy(cg); }
void stage_entity_set_channel(Stage& s, utils::Entity e, uint8_t ch) { with_rm(s, e, [&](auto& rm, auto i) { rm.setChannel(i, ch); }); }
void stage_entity_set_culling(Stage& s, utils::Entity e, bool culling) { with_rm(s, e, [&](auto& rm, auto i) { rm.setCulling(i, culling); }); }
void stage_entity_set_light_channel(Stage& s, utils::Entity e, unsigned ch, bool on) { with_rm(s, e, [&](auto& rm, auto i) { rm.setLightChannel(i, ch, on); }); }
void stage_entity_set_contact_shadows(Stage& s, utils::Entity e, bool on) { with_rm(s, e, [&](auto& rm, auto i) { rm.setScreenSpaceContactShadows(i, on); }); }
uint8_t stage_entity_layer_mask(Stage& s, utils::Entity e) { return query_rm<uint8_t>(s, e, 0, [](auto& rm, auto i) { return rm.getLayerMask(i); }); }
size_t stage_entity_prim_count(Stage& s, utils::Entity e) { return query_rm<size_t>(s, e, 0, [](auto& rm, auto i) { return rm.getPrimitiveCount(i); }); }
void stage_entity_set_geometry(Stage& s, utils::Entity e, size_t prim, Mesh* m, size_t offset, size_t count) {
  if (!m) return;
  with_rm(s, e, [&](auto& rm, auto i) {
    rm.setGeometryAt(i, prim, RenderableManager::PrimitiveType::TRIANGLES, m->vb, m->ib, offset, count);
  });
}

// --- Texture / Renderer / Solid / Engine / Panic ---
Texture* stage_tex_create_2d(Stage& s, uint32_t w, uint32_t h, uint8_t levels,
                             StageTexFormat fmt, uint32_t usageMask) {
  return (s.engine && w && h) ? make_tex_2d(s, w, h, levels, fmt, usageMask, 0) : nullptr;
}
Texture* stage_tex_import_native(Stage& s, uint32_t w, uint32_t h,
                                 uint8_t levels, StageTexFormat fmt,
                                 uint32_t usageMask, intptr_t nativeId) {
  return (s.engine && w && h && nativeId) ? make_tex_2d(s, w, h, levels, fmt, usageMask, nativeId) : nullptr;
}
bool stage_tex_upload_2d_owned(Stage& s, Texture* tex, uint32_t w, uint32_t h,
                               int channels, void* pixels, size_t bytes,
                               void (*release)(void*, size_t, void*),
                               void* user) {
  if (!s.engine || !tex || !pixels || !w || !h || channels < 1 || channels > 4)
    return false;
  if (w > tex->getWidth() || h > tex->getHeight()) return false;
  const uint64_t need = uint64_t(w) * uint64_t(h) * uint64_t(channels);
  if (need == 0 || bytes < need) return false;
  const auto fmt = channels == 1   ? Texture::Format::R
                   : channels == 2 ? Texture::Format::RG
                   : channels == 3 ? Texture::Format::RGB
                                   : Texture::Format::RGBA;
  tex->setImage(*s.engine, 0, 0, 0, w, h,
                Texture::PixelBufferDescriptor(pixels, bytes, fmt,
                                               Texture::Type::UBYTE, release,
                                               user));
  return true;
}
uint32_t stage_tex_width(const Texture* tex) { return tex ? (uint32_t)tex->getWidth() : 0u; }
uint32_t stage_tex_height(const Texture* tex) { return tex ? (uint32_t)tex->getHeight() : 0u; }
uint8_t stage_tex_levels(const Texture* tex) { return tex ? (uint8_t)tex->getLevels() : 0u; }

void stage_renderer_end_frame(Stage& s) { if (s.renderer) s.renderer->endFrame(); }
void stage_renderer_render(Stage& s, View* v) { if (s.renderer && v) s.renderer->render(v); }
static void run_before_filament(Stage& s) {
  for (const auto& [_, fn] : s.beforeFilament)
    if (fn) fn();
}
void stage_renderer_render_standalone(Stage& s, View* v) {
  if (!s.renderer || !v) return;
  run_before_filament(s);
  s.renderer->renderStandaloneView(v);
}
void stage_renderer_render_no_clear(Stage& s, View* v, bool standalone) {
  if (!s.renderer || !v) return;
  if (standalone) run_before_filament(s);
  const auto was = s.renderer->getClearOptions();
  auto next = was;
  next.clear = next.discard = false;
  s.renderer->setClearOptions(next);
  if (standalone) s.renderer->renderStandaloneView(v);
  else s.renderer->render(v);
  s.renderer->setClearOptions(was);
}
void stage_renderer_render_offscreen_clear(Stage& s, View* v) {
  if (!s.renderer || !v) return;
  run_before_filament(s);
  const auto was = s.renderer->getClearOptions();
  auto next = was;
  next.clearColor = {0, 0, 0, 0};
  next.clear = next.discard = true;
  s.renderer->setClearOptions(next);
  filament_render_offscreen(s, v);
  filament_sync_submit(s);
  s.renderer->setClearOptions(was);
}
double stage_renderer_last_gpu_ms(Stage& s, size_t historyCount) {
  if (!s.renderer) return 0.0;
  std::vector<int64_t> took;
  for (const auto& f : s.renderer->getFrameInfoHistory(historyCount)) {
    if (f.gpuFrameDuration > 0) took.push_back(f.gpuFrameDuration);
    else if (f.gpuFrameComplete > 0 && f.backendBeginFrame > 0)
      took.push_back(f.gpuFrameComplete - f.backendBeginFrame);
  }
  if (took.empty()) return 0.0;
  std::nth_element(took.begin(), took.begin() + took.size() / 2, took.end());
  return (double)took[took.size() / 2] / 1e6;
}
void stage_engine_flush(Stage& s) { if (s.engine) s.engine->flush(); }
void stage_solid_bounds(const Solid* d, float3* center, float3* halfExtent) {
  if (!d || !d->asset) return;
  const filament::Aabb b = d->asset->getBoundingBox();
  if (center) *center = b.center();
  if (halfExtent) *halfExtent = b.extent();
}
size_t stage_solid_instance_count(const Solid* d) { return (d && d->asset) ? d->asset->getAssetInstanceCount() : 0u; }
void stage_set_panic_handler(void (*cb)(void*, const char*, const char*, int),
                             void* ctx) {
  if (!cb) {
    utils::Panic::setPanicHandler(nullptr, nullptr);
    std::lock_guard<std::mutex> hold(g_panic_mu);
    g_panic_fwd = {};
    return;
  }
  {
    std::lock_guard<std::mutex> hold(g_panic_mu);
    g_panic_fwd = {cb, ctx};
  }
  utils::Panic::setPanicHandler(filament_panic_bridge, nullptr);
}

}  // namespace motolii
