// Implements the Stage render facade inside Filament's render module.
#include "stage/render/render_facade.h"

#include <backend/DriverEnums.h>
#include <backend/PixelBufferDescriptor.h>
#include <gltfio/FilamentAsset.h>
#include <utils/EntityManager.h>
#include <utils/Panic.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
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
void stage_param_float(MaterialInstance* mi, const char* name, float v) {
  if (mi) mi->setParameter(name, v);
}
void stage_param_bool(MaterialInstance* mi, const char* name, bool v) {
  if (mi) mi->setParameter(name, v);
}
void stage_param_float2(MaterialInstance* mi, const char* name, const float2& v) {
  if (mi) mi->setParameter(name, v);
}
void stage_param_float3(MaterialInstance* mi, const char* name, const float3& v) {
  if (mi) mi->setParameter(name, v);
}
void stage_param_float4(MaterialInstance* mi, const char* name, const float4& v) {
  if (mi) mi->setParameter(name, v);
}
void stage_param_mat3(MaterialInstance* mi, const char* name, const mat3f& v) {
  if (mi) mi->setParameter(name, v);
}
void stage_param_mat4(MaterialInstance* mi, const char* name, const mat4f& v) {
  if (mi) mi->setParameter(name, v);
}
void stage_param_floats(MaterialInstance* mi, const char* name, const float* v, size_t count) {
  if (mi && v && count) mi->setParameter(name, v, count);
}
void stage_param_ints(MaterialInstance* mi, const char* name, const int* v, size_t count) {
  if (mi && v && count) mi->setParameter(name, v, count);
}
void stage_param_float2s(MaterialInstance* mi, const char* name, const float2* v, size_t count) {
  if (mi && v && count) mi->setParameter(name, v, count);
}
void stage_param_float3s(MaterialInstance* mi, const char* name, const float3* v, size_t count) {
  if (mi && v && count) mi->setParameter(name, v, count);
}
void stage_param_float4s(MaterialInstance* mi, const char* name, const float4* v, size_t count) {
  if (mi && v && count) mi->setParameter(name, v, count);
}
float4 stage_param_get_float4(const MaterialInstance* mi, const char* name) {
  return mi ? mi->getParameter<float4>(name) : float4{0.f, 0.f, 0.f, 0.f};
}
void stage_mi_set_depth(MaterialInstance* mi, bool write, bool culling) {
  if (!mi) return;
  mi->setDepthWrite(write);
  mi->setDepthCulling(culling);
}
void stage_mi_unset_scissor(MaterialInstance* mi) {
  if (mi) mi->unsetScissor();
}
MaterialInstance* stage_mi_duplicate(const MaterialInstance* mi) {
  return mi ? MaterialInstance::duplicate(mi) : nullptr;
}
bool stage_mi_has_param(const MaterialInstance* mi, const char* name) {
  return mi && mi->getMaterial() && mi->getMaterial()->hasParameter(name);
}
bool stage_mi_is_transparent(const MaterialInstance* mi) {
  if (!mi || !mi->getMaterial()) return false;
  const auto bm = mi->getMaterial()->getBlendingMode();
  return bm != filament::BlendingMode::OPAQUE && bm != filament::BlendingMode::MASKED;
}
bool stage_mi_is_default(const MaterialInstance* mi) {
  return mi && mi->getMaterial() && mi == mi->getMaterial()->getDefaultInstance();
}
const Material* stage_mi_material(const MaterialInstance* mi) {
  return mi ? mi->getMaterial() : nullptr;
}
MaterialInstance* stage_mat_create_instance(const Material* m) {
  return m ? m->createInstance() : nullptr;
}
bool stage_mat_has_param(const Material* m, const char* name) {
  return m && m->hasParameter(name);
}
Material* stage_mat_compile_custom(Stage& s, const std::string& matFile,
                                   std::string& why) {
  if (!s.engine) return nullptr;
  std::vector<uint8_t> pkg =
      custom_material_compile(matFile, s.engine->getJobSystem(), why);
  if (pkg.empty()) return nullptr;
  Material* mat = Material::Builder()
                      .package(pkg.data(), pkg.size())
                      .build(*s.engine);
  if (mat)
    mat->compile(Material::CompilerPriorityQueue::HIGH,
                 filament::UserVariantFilterBit::ALL);
  return mat;
}
void stage_destroy_material(Stage& s, Material* m) {
  if (s.engine && m) s.engine->destroy(m);
}

// --- Camera ---
void stage_cam_look_at(Camera* cam, const double3& eye, const double3& center,
                       const double3& up) {
  if (cam) cam->lookAt(eye, center, up);
}
void stage_cam_set_perspective(Camera* cam, double fovDeg, double aspect,
                               double near, double far) {
  if (cam) cam->setProjection(fovDeg, aspect, near, far, Camera::Fov::VERTICAL);
}
void stage_cam_set_ortho(Camera* cam, double left, double right, double bottom,
                         double top, double near, double far) {
  if (cam)
    cam->setProjection(Camera::Projection::ORTHO, left, right, bottom, top,
                       near, far);
}
void stage_cam_set_custom_proj(Camera* cam, const mat4& proj,
                               const mat4& culling, double near, double far) {
  if (cam) cam->setCustomProjection(proj, culling, near, far);
}
void stage_cam_set_model(Camera* cam, const mat4& model) {
  if (cam) cam->setModelMatrix(model);
}
void stage_cam_set_exposure(Camera* cam, float ap, float sh, float iso) {
  if (cam) cam->setExposure(ap, sh, iso);
}
void stage_cam_set_focus(Camera* cam, float distance) {
  if (cam) cam->setFocusDistance(distance);
}
void stage_cam_set_shift(Camera* cam, const double2& shift) {
  if (cam) cam->setShift(shift);
}
mat4 stage_cam_view(const Camera* cam) {
  return cam ? cam->getViewMatrix() : mat4{};
}
mat4 stage_cam_model(const Camera* cam) {
  return cam ? cam->getModelMatrix() : mat4{};
}
mat4 stage_cam_proj(const Camera* cam) {
  return cam ? cam->getProjectionMatrix() : mat4{};
}
mat4 stage_cam_culling_proj(const Camera* cam) {
  return cam ? cam->getCullingProjectionMatrix() : mat4{};
}
double3 stage_cam_pos(const Camera* cam) {
  return cam ? cam->getPosition() : double3{0.0};
}
double3 stage_cam_forward(const Camera* cam) {
  return cam ? double3(cam->getForwardVector()) : double3{0.0, 0.0, -1.0};
}
double stage_cam_near(const Camera* cam) {
  return cam ? cam->getNear() : 0.05;
}
double stage_cam_far(const Camera* cam) {
  return cam ? cam->getCullingFar() : 60.0;
}
double stage_cam_fov_deg(const Camera* cam) {
  return cam ? cam->getFieldOfViewInDegrees(Camera::Fov::VERTICAL) : 30.0;
}
void stage_cam_exposure(const Camera* cam, float* ap, float* sh, float* iso) {
  if (!cam) return;
  if (ap) *ap = cam->getAperture();
  if (sh) *sh = cam->getShutterSpeed();
  if (iso) *iso = cam->getSensitivity();
}

// --- Scene & View ---
Scene* stage_scene_create(Stage& s) {
  return s.engine ? s.engine->createScene() : nullptr;
}
void stage_scene_destroy(Stage& s, Scene* sc) {
  if (s.engine && sc) s.engine->destroy(sc);
}
void stage_scene_add(Scene* sc, utils::Entity e) {
  if (sc) sc->addEntity(e);
}
void stage_scene_remove(Scene* sc, utils::Entity e) {
  if (sc) sc->remove(e);
}
bool stage_scene_has(const Scene* sc, utils::Entity e) {
  return sc && sc->hasEntity(e);
}
void stage_scene_set_ibl(Scene* sc, IndirectLight* ibl) {
  if (sc) sc->setIndirectLight(ibl);
}
IndirectLight* stage_scene_get_ibl(const Scene* sc) {
  return sc ? sc->getIndirectLight() : nullptr;
}
void stage_scene_set_skybox_raw(Scene* sc, Skybox* sky) {
  if (sc) sc->setSkybox(sky);
}

View* stage_view_create(Stage& s) {
  return s.engine ? s.engine->createView() : nullptr;
}
void stage_view_destroy(Stage& s, View* v) {
  if (s.engine && v) s.engine->destroy(v);
}
void stage_view_set_scene(View* v, Scene* sc) {
  if (v) v->setScene(sc);
}
Scene* stage_view_get_scene(View* v) {
  return v ? v->getScene() : nullptr;
}
void stage_view_set_camera(View* v, Camera* cam) {
  if (v) v->setCamera(cam);
}
Camera* stage_view_get_camera(View* v) {
  return (v && v->hasCamera()) ? &v->getCamera() : nullptr;
}
void stage_view_set_rt(View* v, RenderTarget* rt) {
  if (v) v->setRenderTarget(rt);
}
RenderTarget* stage_view_get_rt(const View* v) {
  return v ? v->getRenderTarget() : nullptr;
}
void stage_view_set_layers(View* v, uint8_t select, uint8_t values) {
  if (v) v->setVisibleLayers(select, values);
}
void stage_view_set_post_process(View* v, bool enabled) {
  if (v) v->setPostProcessingEnabled(enabled);
}
void stage_view_set_shadowing(View* v, bool enabled) {
  if (v) v->setShadowingEnabled(enabled);
}
void stage_view_set_shadow_vsm(View* v, bool vsm) {
  if (v)
    v->setShadowType(vsm ? filament::ShadowType::VSM
                         : filament::ShadowType::PCF);
}
void stage_view_set_shadow_pcss(View* v, bool pcss) {
  if (v)
    v->setShadowType(pcss ? filament::ShadowType::PCSS
                          : filament::ShadowType::PCF);
}
void stage_view_set_grading(View* v, ColorGrading* g) {
  if (v) v->setColorGrading(g);
}
void stage_view_configure_layer_post(Stage& s, View* v, bool enable,
                                     const std::vector<std::string>& viewerJson) {
  if (!v) return;
  if (enable) {
    v->setPostProcessingEnabled(true);
    v->setAntiAliasing(View::AntiAliasing::NONE);
    View::MultiSampleAntiAliasingOptions msaa{};
    msaa.enabled = true;
    msaa.sampleCount = 4;
    v->setMultiSampleAntiAliasingOptions(msaa);
    if (s.view) {
      v->setAmbientOcclusionOptions(s.view->getAmbientOcclusionOptions());
      v->setScreenSpaceReflectionsOptions(
          s.view->getScreenSpaceReflectionsOptions());
    }
    v->setBloomOptions({});
    v->setFogOptions({});
    v->setVignetteOptions({});
    v->setTemporalAntiAliasingOptions({});
    v->setDepthOfFieldOptions({});
    stage_apply_view_json(v, viewerJson);
  } else {
    v->setPostProcessingEnabled(false);
    v->setAmbientOcclusionOptions({});
    v->setScreenSpaceReflectionsOptions({});
  }
}
void stage_view_set_dof(View* v, bool enabled, float cocScale,
                        int maxForegroundCoc, float nativeScale) {
  if (!v) return;
  auto dof = v->getDepthOfFieldOptions();
  dof.enabled = enabled;
  dof.cocScale = cocScale;
  dof.maxForegroundCOC = static_cast<uint16_t>(std::max(0, maxForegroundCoc));
  dof.nativeResolution = nativeScale > 0.5f;
  v->setDepthOfFieldOptions(dof);
}
void stage_view_set_dof_coc_scale(View* v, float cocScale) {
  if (!v) return;
  auto dof = v->getDepthOfFieldOptions();
  if (dof.cocScale != cocScale) {
    dof.cocScale = cocScale;
    v->setDepthOfFieldOptions(dof);
  }
}
void stage_view_set_dof_enabled(View* v, bool enabled) {
  if (!v) return;
  auto dof = v->getDepthOfFieldOptions();
  if (dof.enabled != enabled) {
    dof.enabled = enabled;
    v->setDepthOfFieldOptions(dof);
  }
}
void stage_view_set_ao_enabled(View* v, bool enabled, float radius,
                               float intensity, float power) {
  if (!v) return;
  auto ao = v->getAmbientOcclusionOptions();
  ao.enabled = enabled;
  if (radius > 0.f) ao.radius = radius;
  if (intensity >= 0.f) ao.intensity = intensity;
  if (power > 0.f) ao.power = power;
  v->setAmbientOcclusionOptions(ao);
}
void stage_view_set_ao_flag(View* v, bool enabled) {
  if (!v) return;
  auto ao = v->getAmbientOcclusionOptions();
  if (ao.enabled != enabled) {
    ao.enabled = enabled;
    v->setAmbientOcclusionOptions(ao);
  }
}
bool stage_view_ao_enabled(const View* v) {
  return v && v->getAmbientOcclusionOptions().enabled;
}
bool stage_view_dof_enabled(const View* v) {
  return v && v->getDepthOfFieldOptions().enabled;
}
StageDynResState stage_view_get_dyn_res(const View* v) {
  StageDynResState st;
  if (!v) return st;
  const auto o = v->getDynamicResolutionOptions();
  st.enabled = o.enabled;
  st.minX = o.minScale.x;
  st.minY = o.minScale.y;
  st.maxX = o.maxScale.x;
  st.maxY = o.maxScale.y;
  st.quality = (int)o.quality;
  return st;
}
void stage_view_set_dyn_res(View* v, const StageDynResState& st) {
  if (!v) return;
  View::DynamicResolutionOptions o;
  o.enabled = st.enabled;
  o.minScale = float2{st.minX, st.minY};
  o.maxScale = float2{st.maxX, st.maxY};
  o.quality = static_cast<filament::QualityLevel>(st.quality);
  v->setDynamicResolutionOptions(o);
}

// --- Entity / Renderable / Camera / Destruction ---
utils::Entity stage_entity_create() {
  return utils::EntityManager::get().create();
}
void stage_entity_destroy_id(utils::Entity e) {
  if (!e.isNull()) utils::EntityManager::get().destroy(e);
}
void stage_entity_destroy_full(Stage& s, utils::Entity e) {
  if (e.isNull()) return;
  if (s.engine) s.engine->destroy(e);
  utils::EntityManager::get().destroy(e);
}
Camera* stage_camera_create(Stage& s, utils::Entity e) {
  return s.engine ? s.engine->createCamera(e) : nullptr;
}
void stage_camera_destroy(Stage& s, utils::Entity e) {
  if (s.engine && !e.isNull()) s.engine->destroyCameraComponent(e);
}
void stage_destroy_instance_buffer(Stage& s, InstanceBuffer* ib) {
  if (s.engine && ib) s.engine->destroy(ib);
}
void stage_destroy_grading(Stage& s, ColorGrading* cg) {
  if (s.engine && cg) s.engine->destroy(cg);
}
void stage_entity_set_channel(Stage& s, utils::Entity e, uint8_t channel) {
  if (!s.engine) return;
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e)) rm.setChannel(inst, channel);
}
void stage_entity_set_culling(Stage& s, utils::Entity e, bool culling) {
  if (!s.engine) return;
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e)) rm.setCulling(inst, culling);
}
void stage_entity_set_light_channel(Stage& s, utils::Entity e, unsigned ch, bool on) {
  if (!s.engine) return;
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e)) rm.setLightChannel(inst, ch, on);
}
void stage_entity_set_contact_shadows(Stage& s, utils::Entity e, bool on) {
  if (!s.engine) return;
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e)) rm.setScreenSpaceContactShadows(inst, on);
}
uint8_t stage_entity_layer_mask(Stage& s, utils::Entity e) {
  if (!s.engine) return 0;
  auto& rm = s.engine->getRenderableManager();
  const auto inst = rm.getInstance(e);
  return inst ? rm.getLayerMask(inst) : 0;
}
size_t stage_entity_prim_count(Stage& s, utils::Entity e) {
  if (!s.engine) return 0;
  auto& rm = s.engine->getRenderableManager();
  const auto inst = rm.getInstance(e);
  return inst ? rm.getPrimitiveCount(inst) : 0;
}
void stage_entity_set_geometry(Stage& s, utils::Entity e, size_t prim,
                               Mesh* m, size_t offset, size_t count) {
  if (!m || !s.engine) return;
  auto& rm = s.engine->getRenderableManager();
  if (const auto inst = rm.getInstance(e))
    rm.setGeometryAt(inst, prim, RenderableManager::PrimitiveType::TRIANGLES,
                     m->vb, m->ib, offset, count);
}

// --- Texture / Renderer / Solid / Engine / Panic ---
Texture* stage_tex_create_2d(Stage& s, uint32_t w, uint32_t h, uint8_t levels,
                             StageTexFormat fmt, uint32_t usageMask) {
  if (!s.engine || !w || !h) return nullptr;
  return Texture::Builder()
      .width(w)
      .height(h)
      .levels(levels ? levels : 1u)
      .format(to_fil_fmt(fmt))
      .usage(to_fil_usage(usageMask))
      .build(*s.engine);
}
Texture* stage_tex_import_native(Stage& s, uint32_t w, uint32_t h,
                                 uint8_t levels, StageTexFormat fmt,
                                 uint32_t usageMask, intptr_t nativeId) {
  if (!s.engine || !w || !h || !nativeId) return nullptr;
  return Texture::Builder()
      .width(w)
      .height(h)
      .levels(levels ? levels : 1u)
      .sampler(Texture::Sampler::SAMPLER_2D)
      .format(to_fil_fmt(fmt))
      .usage(to_fil_usage(usageMask))
      .import(nativeId)
      .build(*s.engine);
}
bool stage_tex_upload_2d_owned(Stage& s, Texture* tex, uint32_t w, uint32_t h,
                               int channels, void* pixels, size_t bytes,
                               void (*release)(void*, size_t, void*),
                               void* user) {
  if (!s.engine || !tex || !pixels || !w || !h || channels < 1 || channels > 4)
    return false;
  if (w > tex->getWidth() || h > tex->getHeight()) return false;
  const uint64_t need =
      static_cast<uint64_t>(w) * static_cast<uint64_t>(h) *
      static_cast<uint64_t>(channels);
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
void stage_tex_upload_2d(Stage& s, Texture* tex, uint32_t w, uint32_t h,
                         int channels, const void* pixels, size_t bytes) {
  if (!s.engine || !tex || !pixels || !w || !h || channels < 1 || channels > 4)
    return;
  if (w > tex->getWidth() || h > tex->getHeight()) return;
  const uint64_t need =
      static_cast<uint64_t>(w) * static_cast<uint64_t>(h) *
      static_cast<uint64_t>(channels);
  if (need == 0 || bytes < need) return;
  void* copy = std::malloc(bytes);
  if (!copy) return;
  std::memcpy(copy, pixels, bytes);
  if (!stage_tex_upload_2d_owned(
          s, tex, w, h, channels, copy, bytes,
          [](void* b, size_t, void*) { std::free(b); }, nullptr)) {
    std::free(copy);
  }
}
uint32_t stage_tex_width(const Texture* tex) {
  return tex ? (uint32_t)tex->getWidth() : 0u;
}
uint32_t stage_tex_height(const Texture* tex) {
  return tex ? (uint32_t)tex->getHeight() : 0u;
}
uint8_t stage_tex_levels(const Texture* tex) {
  return tex ? (uint8_t)tex->getLevels() : 0u;
}
void stage_tex_gen_mips(Stage& s, Texture* tex) {
  if (s.engine && tex) tex->generateMipmaps(*s.engine);
}

void stage_renderer_end_frame(Stage& s) {
  if (s.renderer) s.renderer->endFrame();
}
void stage_renderer_render(Stage& s, View* v) {
  if (s.renderer && v) s.renderer->render(v);
}
void stage_renderer_render_standalone(Stage& s, View* v) {
  if (s.renderer && v) s.renderer->renderStandaloneView(v);
}
void stage_renderer_render_no_clear(Stage& s, View* v, bool standalone) {
  if (!s.renderer || !v) return;
  const auto was = s.renderer->getClearOptions();
  auto next = was;
  next.clear = false;
  next.discard = false;
  s.renderer->setClearOptions(next);
  if (standalone) s.renderer->renderStandaloneView(v);
  else s.renderer->render(v);
  s.renderer->setClearOptions(was);
}
void stage_renderer_render_offscreen_clear(Stage& s, View* v) {
  if (!s.renderer || !v) return;
  const auto was = s.renderer->getClearOptions();
  auto next = was;
  next.clearColor = {0, 0, 0, 0};
  next.clear = true;
  next.discard = true;
  s.renderer->setClearOptions(next);
  filament_render_offscreen(s, v);
  filament_sync_submit(s);
  s.renderer->setClearOptions(was);
}
double stage_renderer_last_gpu_ms(Stage& s, size_t historyCount) {
  if (!s.renderer) return 0.0;
  std::vector<int64_t> took;
  for (const auto& f : s.renderer->getFrameInfoHistory(historyCount)) {
    if (f.gpuFrameDuration > 0)
      took.push_back(f.gpuFrameDuration);
    else if (f.gpuFrameComplete > 0 && f.backendBeginFrame > 0)
      took.push_back(f.gpuFrameComplete - f.backendBeginFrame);
  }
  if (took.empty()) return 0.0;
  std::nth_element(took.begin(), took.begin() + took.size() / 2, took.end());
  return (double)took[took.size() / 2] / 1e6;
}
void stage_engine_flush(Stage& s) {
  if (s.engine) s.engine->flush();
}
void stage_solid_bounds(const Solid* d, float3* center, float3* halfExtent) {
  if (!d || !d->asset) return;
  const filament::Aabb b = d->asset->getBoundingBox();
  if (center) *center = b.center();
  if (halfExtent) *halfExtent = b.extent();
}
size_t stage_solid_instance_count(const Solid* d) {
  return (d && d->asset) ? d->asset->getAssetInstanceCount() : 0u;
}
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
