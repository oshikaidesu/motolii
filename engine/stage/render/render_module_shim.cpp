// Runtime dlopen shim compiled into libmotolii to forward render calls to mod_render_filament.
#include <algorithm>
#include <atomic>
#include <cstddef>
#include <iterator>
#include <mutex>
#include <string>

#include "base/dynamic_module.h"
#include "base/runtime_errors.h"
#include "gpu/dawn_host.h"
#include "stage/render/render_module_abi.h"

namespace motolii {
namespace {

bool all_render_ops_present(const MotoliiRenderOps& o) {
  const bool ok[] = {
      o.bind_dawn_procs != nullptr,
      o.delete_ibl_prefilter != nullptr,
#define MOTOLII_RENDER_CHK(fn) o.fn != nullptr,
      MOTOLII_RENDER_FOR_EACH_OP(MOTOLII_RENDER_CHK)
#undef MOTOLII_RENDER_CHK
  };
  constexpr size_t kOpSlots =
      (sizeof(MotoliiRenderOps) - offsetof(MotoliiRenderOps, bind_dawn_procs)) /
      sizeof(void (*)());
  static_assert(std::size(ok) == kOpSlots,
                "all_render_ops_present must cover every MotoliiRenderOps slot");
  return std::all_of(std::begin(ok), std::end(ok), [](bool v) { return v; });
}

const MotoliiRenderOps* render_ops() {
  static std::atomic<const MotoliiRenderOps*> cached{nullptr};
  if (const MotoliiRenderOps* ops = cached.load(std::memory_order_acquire))
    return ops;
  static std::mutex mu;
  std::lock_guard<std::mutex> hold(mu);
  if (const MotoliiRenderOps* ops = cached.load(std::memory_order_relaxed))
    return ops;
  std::string err;
  void* sym = load_dynamic_module_symbol(
      "render_filament", "motolii_mod_render_filament_ops", &err);
  if (!sym) {
    report_runtime_error("mod_render_filament",
                         err.empty() ? "symbol missing" : err);
    return nullptr;
  }
  auto fn = reinterpret_cast<MotoliiModRenderOpsFn>(sym);
  const MotoliiRenderOps* loaded = fn ? fn() : nullptr;
  if (!loaded || loaded->abi_version != kMotoliiRenderAbiVersion ||
      loaded->abi_flags != motolii_render_abi_flags() ||
      loaded->abi_size != sizeof(MotoliiRenderOps) ||
      loaded->stage_size != sizeof(Stage) ||
      loaded->mesh_size != sizeof(Mesh) ||
      loaded->solid_size != sizeof(Solid) ||
      loaded->light_state_size != sizeof(StageLightState) ||
      !all_render_ops_present(*loaded)) {
    report_runtime_error("mod_render_filament", "ABI version or table mismatch");
    return nullptr;
  }
  loaded->bind_dawn_procs(motolii_dawn_proc_table());
  cached.store(loaded, std::memory_order_release);
  return loaded;
}

}  // namespace

using filament::Camera;
using filament::ColorGrading;
using filament::Engine;
using filament::IndirectLight;
using filament::InstanceBuffer;
using filament::Material;
using filament::MaterialInstance;
using filament::RenderTarget;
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

void StageIblPrefilterDeleter::operator()(StageIblPrefilter* p) const {
  if (p) if (const auto* o = render_ops()) o->delete_ibl_prefilter(p);
}
void Stage::release_caches() {
  fxCacheDrop.reset(*this); fxCache = nullptr; edgeDrop.reset(*this);
  pointsDrop.reset(*this); solidsDrop.reset(*this); skia.reset(); iblPrefilter.reset();
}
Stage::~Stage() { if (owned.active) close_stage(*this); }

// --- render_stage.h ---
void sheet_deep(Mesh* m, float deep) { if (auto* o = render_ops()) o->sheet_deep(m, deep); }
void stage_set_tone_keep(Stage& s, float on, bool force) { if (auto* o = render_ops()) o->stage_set_tone_keep(s, on, force); }
Stage open_stage(int w, int h) { const auto* o = render_ops(); return o ? o->open_stage(w, h) : Stage{w, h}; }
void close_stage(Stage& s) { if (auto* o = render_ops()) o->close_stage(s); }
void stage_render_causal_rollup(Stage& s, int startFrame, int targetFrame, double fps, bool renderStageViz) {
  if (auto* o = render_ops()) o->stage_render_causal_rollup(s, startFrame, targetFrame, fps, renderStageViz);
}
void desk_lay(Stage& s, bool on) { if (auto* o = render_ops()) o->desk_lay(s, on); }
void stage_fit_backdrop(Stage& s, Camera* cam) { if (auto* o = render_ops()) o->stage_fit_backdrop(s, cam); }
void apply_scissor(Stage& s, MaterialInstance* look, const double* box, bool desk) { if (auto* o = render_ops()) o->apply_scissor(s, look, box, desk); }
IndirectLight* room_light(Stage& s, const char* ktx, float intensity, const char* cacheKey) { const auto* o = render_ops(); return o ? o->room_light(s, ktx, intensity, cacheKey) : nullptr; }
bool room(Stage& s, const char* ktx, float intensity) { const auto* o = render_ops(); return o ? o->room(s, ktx, intensity) : false; }
bool hdr_room(Stage& s, const char* hdrPath, float intensity, HdrRoom* out, HdrRoomOptions opts) { const auto* o = render_ops(); return o ? o->hdr_room(s, hdrPath, intensity, out, opts) : false; }
void hdr_room_off(Stage& s, HdrRoom& r) { if (auto* o = render_ops()) o->hdr_room_off(s, r); }
Texture* white_point(Stage& s) { const auto* o = render_ops(); return o ? o->white_point(s) : nullptr; }
Texture* stage_import_texture(Stage& s, WGPUTexture wgpu, Texture::InternalFormat fmt, Texture::Usage usage) { const auto* o = render_ops(); return o ? o->stage_import_texture(s, wgpu, fmt, usage) : nullptr; }
RenderTarget* stage_make_rt(Stage& s, Texture* color, Texture* depth) { const auto* o = render_ops(); return o ? o->stage_make_rt(s, color, depth) : nullptr; }
void stage_destroy_texture(Stage& s, Texture*& tex) { if (auto* o = render_ops()) o->stage_destroy_texture(s, tex); }
void stage_destroy_rt(Stage& s, RenderTarget*& rt) { if (auto* o = render_ops()) o->stage_destroy_rt(s, rt); }
std::string flat_laid(const char* lay, bool lit, const std::string& wear) { const auto* o = render_ops(); return o ? o->flat_laid(lay, lit, wear) : std::string{}; }
Material* material(Stage& s, const char* filamat) { const auto* o = render_ops(); return o ? o->material(s, filamat) : nullptr; }
Mesh* sketch_mesh() { const auto* o = render_ops(); return o ? o->sketch_mesh() : nullptr; }
std::vector<MaterialInstance*> add_parts(Stage& s, Mesh* m, const char* filamat, std::vector<mat4f> places, std::vector<uint32_t> ends, uint8_t layer, bool shadows, int copies, int order, bool together) {
  const auto* o = render_ops(); return o ? o->add_parts(s, m, filamat, std::move(places), std::move(ends), layer, shadows, copies, order, together) : std::vector<MaterialInstance*>{};
}
MaterialInstance* add(Stage& s, Mesh* m, const char* filamat, std::vector<mat4f> places, uint8_t layer, bool shadows, int copies, int order, bool together) {
  const auto* o = render_ops(); return o ? o->add(s, m, filamat, std::move(places), layer, shadows, copies, order, together) : nullptr;
}
void more_parts(Stage& s, Mesh* m, size_t parts, MaterialInstance* look) { if (auto* o = render_ops()) o->more_parts(s, m, parts, look); }
void reshape(Stage& s, Mesh* m, const std::vector<uint32_t>& ends, uint32_t flags) { if (auto* o = render_ops()) o->reshape(s, m, ends, flags); }
void destroy_mesh_gpu(Stage& s, Mesh* m) { if (auto* o = render_ops()) o->destroy_mesh_gpu(s, m); }
std::pair<float3, float3> pos_bounds(const std::vector<float3>& pos) { const auto* o = render_ops(); return o ? o->pos_bounds(pos) : std::pair<float3, float3>{}; }
void stage_bind_texture(MaterialInstance* look, const char* name, Texture* tex, StageSamplerMode mode) { if (auto* o = render_ops()) o->stage_bind_texture(look, name, tex, mode); }
void stage_bind_texture_wrap(MaterialInstance* look, const char* name, Texture* tex, bool linear, int wrapS, int wrapT) { if (auto* o = render_ops()) o->stage_bind_texture_wrap(look, name, tex, linear, wrapS, wrapT); }
StageViewport stage_view_viewport(const View* v) { const auto* o = render_ops(); return o ? o->stage_view_viewport(v) : StageViewport{}; }
void stage_set_view_viewport(View* v, StageViewport vp) { if (auto* o = render_ops()) o->stage_set_view_viewport(v, vp); }
void stage_copy_view_viewport(View* dst, const View* src) { if (auto* o = render_ops()) o->stage_copy_view_viewport(dst, src); }
bool stage_view_translucent(const View* v) { const auto* o = render_ops(); return o ? o->stage_view_translucent(v) : false; }
void stage_set_view_translucent(View* v, bool translucent) { if (auto* o = render_ops()) o->stage_set_view_translucent(v, translucent); }
void stage_set_dynamic_resolution(Stage& s, float scale) { if (auto* o = render_ops()) o->stage_set_dynamic_resolution(s, scale); }
void stage_init_default_view(Stage& s, int wide, int high) { if (auto* o = render_ops()) o->stage_init_default_view(s, wide, high); }
void stage_flush_and_wait(Stage& s) { if (auto* o = render_ops()) o->stage_flush_and_wait(s); }
bool stage_apply_color_grading(Stage& s, const std::string& toneName, const std::vector<std::string>& viewerJson) { const auto* o = render_ops(); return o ? o->stage_apply_color_grading(s, toneName, viewerJson) : false; }
void stage_apply_view_options(Stage& s, const std::vector<std::string>& viewerJson) { if (auto* o = render_ops()) o->stage_apply_view_options(s, viewerJson); }
ColorGrading* stage_build_linear_grading(Stage& s, const std::string& toneName, const std::vector<std::string>& viewerJson, bool hasJsonGrade) { const auto* o = render_ops(); return o ? o->stage_build_linear_grading(s, toneName, viewerJson, hasJsonGrade) : nullptr; }
void stage_apply_view_json(View* view, const std::vector<std::string>& viewerJson, bool* shadowOverride, bool* dofOverride) { if (auto* o = render_ops()) o->stage_apply_view_json(view, viewerJson, shadowOverride, dofOverride); }
utils::Entity stage_create_light(Stage& s, const StageLightState& st) { const auto* o = render_ops(); return o ? o->stage_create_light(s, st) : utils::Entity{}; }
void stage_update_light(Stage& s, utils::Entity e, const StageLightState& st) { if (auto* o = render_ops()) o->stage_update_light(s, e, st); }
void stage_sync_scene_lights(Stage& s, Scene* dst, IndirectLight* ownIbl, bool shareLights) { if (auto* o = render_ops()) o->stage_sync_scene_lights(s, dst, ownIbl, shareLights); }
void stage_copy_scene_lights(Stage& s, Scene* into) { if (auto* o = render_ops()) o->stage_copy_scene_lights(s, into); }
Skybox* stage_create_ktx_skybox(Stage& s, const uint8_t* data, uint32_t size, float intensity, bool showSun) { const auto* o = render_ops(); return o ? o->stage_create_ktx_skybox(s, data, size, intensity, showSun) : nullptr; }
void stage_set_scene_skybox(Stage& s, Skybox* sky) { if (auto* o = render_ops()) o->stage_set_scene_skybox(s, sky); }
float stage_indirect_light_intensity(const Stage& s) { const auto* o = render_ops(); return o ? o->stage_indirect_light_intensity(s) : 0.f; }
void stage_set_indirect_light_params(Stage& s, float intensity, float rotateRad) { if (auto* o = render_ops()) o->stage_set_indirect_light_params(s, intensity, rotateRad); }
void stage_set_backdrop_order(Stage& s, const Mesh* bm) { if (auto* o = render_ops()) o->stage_set_backdrop_order(s, bm); }
void stage_entity_set_transform(Stage& s, utils::Entity e, const mat4f& place) { if (auto* o = render_ops()) o->stage_entity_set_transform(s, e, place); }
mat4f stage_entity_world_transform(Stage& s, utils::Entity e) { const auto* o = render_ops(); return o ? o->stage_entity_world_transform(s, e) : mat4f{}; }
void stage_entity_for_each_material(Stage& s, utils::Entity e, const std::function<void(MaterialInstance*)>& fn) { if (auto* o = render_ops()) o->stage_entity_for_each_material(s, e, fn); }
void stage_entity_set_material_at(Stage& s, utils::Entity e, size_t prim, MaterialInstance* mi) { if (auto* o = render_ops()) o->stage_entity_set_material_at(s, e, prim, mi); }
MaterialInstance* stage_entity_material_at(Stage& s, utils::Entity e, size_t prim) { const auto* o = render_ops(); return o ? o->stage_entity_material_at(s, e, prim) : nullptr; }
void stage_entity_set_shadows(Stage& s, utils::Entity e, bool cast, bool receive) { if (auto* o = render_ops()) o->stage_entity_set_shadows(s, e, cast, receive); }
void stage_entity_set_layer_mask(Stage& s, utils::Entity e, uint8_t select, uint8_t values) { if (auto* o = render_ops()) o->stage_entity_set_layer_mask(s, e, select, values); }
void stage_entity_set_blend_order(Stage& s, utils::Entity e, size_t prim, uint16_t order) { if (auto* o = render_ops()) o->stage_entity_set_blend_order(s, e, prim, order); }
void stage_entity_set_global_blend_order(Stage& s, utils::Entity e, size_t prim, bool enable) { if (auto* o = render_ops()) o->stage_entity_set_global_blend_order(s, e, prim, enable); }
void stage_render_continuous_vectors(Stage& s, Scene* sc, const Camera& cam, const View* view) { if (auto* o = render_ops()) o->stage_render_continuous_vectors(s, sc, cam, view); }
void stage_destroy_entity(Stage& s, utils::Entity e) { if (auto* o = render_ops()) o->stage_destroy_entity(s, e); }
void stage_destroy_material_instance(Stage& s, MaterialInstance* mi) { if (auto* o = render_ops()) o->stage_destroy_material_instance(s, mi); }

// --- render_layers.h ---
MaterialInstance* solid_wear(Stage& s, Mesh* m, std::vector<mat4f> places, const std::string& wears, float3 tone, float ior, float split, float swim, float dark, float vivid, float metal) {
  const auto* o = render_ops(); return o ? o->solid_wear(s, m, std::move(places), wears, tone, ior, split, swim, dark, vivid, metal) : nullptr;
}
MaterialInstance* thick_glass(Stage& s, Mesh* m, std::vector<mat4f> places) { const auto* o = render_ops(); return o ? o->thick_glass(s, m, std::move(places)) : nullptr; }
int matte(Stage& s, Mesh* m, std::vector<mat4f> places, Texture* frameTexture, bool byLight, float strength, int into, const Mesh* on) {
  const auto* o = render_ops(); return o ? o->matte(s, m, std::move(places), frameTexture, byLight, strength, into, on) : -1;
}
void release_matte(Stage& s, int slot) { if (auto* o = render_ops()) o->release_matte(s, slot); }
void matte_picture(Stage& s, int slot, Texture* frameTexture) { if (auto* o = render_ops()) o->matte_picture(s, slot, frameTexture); }
void unmatte_look(Stage& s, MaterialInstance* look) { if (auto* o = render_ops()) o->unmatte_look(s, look); }
bool matted(Stage& s, MaterialInstance* look, int m, bool inside, float soft) { const auto* o = render_ops(); return o ? o->matted(s, look, m, inside, soft) : false; }
Camera* god_view(Stage& s, bool on) { const auto* o = render_ops(); return o ? o->god_view(s, on) : nullptr; }
void time_is(Stage& s, double seconds) { if (auto* o = render_ops()) o->time_is(s, seconds); }
void filament_render_offscreen(Stage& s, View* view) { if (auto* o = render_ops()) o->filament_render_offscreen(s, view); }
void filament_sync_submit(Stage& s) { if (auto* o = render_ops()) o->filament_sync_submit(s); }
void stage_run_pre_passes(Stage& s) { if (auto* o = render_ops()) o->stage_run_pre_passes(s); }
void stage_update_mattes(Stage& s, bool renderStandalone) { if (auto* o = render_ops()) o->stage_update_mattes(s, renderStandalone); }
void stage_run_viz(Stage& s) { if (auto* o = render_ops()) o->stage_run_viz(s); }
bool begins(Stage& s) { const auto* o = render_ops(); return o ? o->begins(s) : false; }
void textures_of(Stage& s) { if (auto* o = render_ops()) o->textures_of(s); }
bool draw(Stage& s, std::vector<uint8_t>* pic, bool wait) { const auto* o = render_ops(); return o ? o->draw(s, pic, wait) : false; }
void take_off(Stage& s, Mesh* m) { if (auto* o = render_ops()) o->take_off(s, m); }

// --- render_draw.h, gltf_model.h, point_cloud.h ---
void move(Stage& s, const Mesh* m, const std::function<mat4f(int, const mat4f&)>& to, const mat4f* eye) { if (auto* o = render_ops()) o->move(s, m, to, eye); }
bool film(Stage& s, const char* path, int frameCount, const std::function<bool(double)>& pose, const FilmWay& said) { const auto* o = render_ops(); return o ? o->film(s, path, frameCount, pose, said) : false; }
bool shoot(Stage& s, const char* path) { const auto* o = render_ops(); return o ? o->shoot(s, path) : false; }
void solid_at(Solid* d, const std::string& name, double seconds, size_t nth) { if (auto* o = render_ops()) o->solid_at(d, name, seconds, nth); }
void solid_to(Stage& s, Solid* d, const mat4f& place, size_t nth) { if (auto* o = render_ops()) o->solid_to(s, d, place, nth); }
Solid* solid(Stage& s, const char* file, const mat4f& place, float high, int many) { const auto* o = render_ops(); return o ? o->solid(s, file, place, high, many) : nullptr; }
Mesh* solid_mesh(const char* file) { const auto* o = render_ops(); return o ? o->solid_mesh(file) : nullptr; }
void plain(MaterialInstance* look, float3 colour, const Surface& is) { if (auto* o = render_ops()) o->plain(look, colour, is); }
void solid_fill(Stage& s, Solid* d, float3 colour, const Surface& is, const char* model) { if (auto* o = render_ops()) o->solid_fill(s, d, colour, is, model); }
void solid_off(Stage& s, Solid* d) { if (auto* o = render_ops()) o->solid_off(s, d); }
void solid_morph(Stage& s, Solid* d, const std::vector<float>& weights, size_t nth) { if (auto* o = render_ops()) o->solid_morph(s, d, weights, nth); }
std::vector<std::string> solid_nodes(const Solid* d) { const auto* o = render_ops(); return o ? o->solid_nodes(d) : std::vector<std::string>{}; }
Mesh* points(Stage& s, const char* file, std::string& why, MaterialInstance** looks, Material* with, MaterialInstance** plainLook, float3* bounds) { const auto* o = render_ops(); return o ? o->points(s, file, why, looks, with, plainLook, bounds) : nullptr; }
Material* points_effect(Stage& s, const std::string& file, std::shared_ptr<SplatEffect>& fx, std::string& why) { const auto* o = render_ops(); return o ? o->points_effect(s, file, fx, why) : nullptr; }

// --- render_facade.h ---
void stage_param_float(MaterialInstance* mi, const char* name, float v) { if (auto* o = render_ops()) o->stage_param_float(mi, name, v); }
void stage_param_bool(MaterialInstance* mi, const char* name, bool v) { if (auto* o = render_ops()) o->stage_param_bool(mi, name, v); }
void stage_param_float2(MaterialInstance* mi, const char* name, const float2& v) { if (auto* o = render_ops()) o->stage_param_float2(mi, name, v); }
void stage_param_float3(MaterialInstance* mi, const char* name, const float3& v) { if (auto* o = render_ops()) o->stage_param_float3(mi, name, v); }
void stage_param_float4(MaterialInstance* mi, const char* name, const float4& v) { if (auto* o = render_ops()) o->stage_param_float4(mi, name, v); }
void stage_param_mat3(MaterialInstance* mi, const char* name, const mat3f& v) { if (auto* o = render_ops()) o->stage_param_mat3(mi, name, v); }
void stage_param_mat4(MaterialInstance* mi, const char* name, const mat4f& v) { if (auto* o = render_ops()) o->stage_param_mat4(mi, name, v); }
void stage_param_floats(MaterialInstance* mi, const char* name, const float* v, size_t c) { if (auto* o = render_ops()) o->stage_param_floats(mi, name, v, c); }
void stage_param_ints(MaterialInstance* mi, const char* name, const int* v, size_t c) { if (auto* o = render_ops()) o->stage_param_ints(mi, name, v, c); }
void stage_param_float2s(MaterialInstance* mi, const char* name, const float2* v, size_t c) { if (auto* o = render_ops()) o->stage_param_float2s(mi, name, v, c); }
void stage_param_float3s(MaterialInstance* mi, const char* name, const float3* v, size_t c) { if (auto* o = render_ops()) o->stage_param_float3s(mi, name, v, c); }
void stage_param_float4s(MaterialInstance* mi, const char* name, const float4* v, size_t c) { if (auto* o = render_ops()) o->stage_param_float4s(mi, name, v, c); }
float4 stage_param_get_float4(const MaterialInstance* mi, const char* name) { const auto* o = render_ops(); return o ? o->stage_param_get_float4(mi, name) : float4{0.f, 0.f, 0.f, 0.f}; }
void stage_mi_set_depth(MaterialInstance* mi, bool write, bool culling) { if (auto* o = render_ops()) o->stage_mi_set_depth(mi, write, culling); }
void stage_mi_unset_scissor(MaterialInstance* mi) { if (auto* o = render_ops()) o->stage_mi_unset_scissor(mi); }
MaterialInstance* stage_mi_duplicate(const MaterialInstance* mi) { const auto* o = render_ops(); return o ? o->stage_mi_duplicate(mi) : nullptr; }
bool stage_mi_has_param(const MaterialInstance* mi, const char* name) { const auto* o = render_ops(); return o ? o->stage_mi_has_param(mi, name) : false; }
bool stage_mi_is_transparent(const MaterialInstance* mi) { const auto* o = render_ops(); return o ? o->stage_mi_is_transparent(mi) : false; }
bool stage_mi_is_default(const MaterialInstance* mi) { const auto* o = render_ops(); return o ? o->stage_mi_is_default(mi) : false; }
const Material* stage_mi_material(const MaterialInstance* mi) { const auto* o = render_ops(); return o ? o->stage_mi_material(mi) : nullptr; }
MaterialInstance* stage_mat_create_instance(const Material* m) { const auto* o = render_ops(); return o ? o->stage_mat_create_instance(m) : nullptr; }
bool stage_mat_has_param(const Material* m, const char* name) { const auto* o = render_ops(); return o ? o->stage_mat_has_param(m, name) : false; }
Material* stage_mat_compile_custom(Stage& s, const std::string& matFile, std::string& why) {
  const auto* o = render_ops();
  if (!o) { why = "render module unavailable"; return nullptr; }
  return o->stage_mat_compile_custom(s, matFile, why);
}
void stage_destroy_material(Stage& s, Material* m) { if (auto* o = render_ops()) o->stage_destroy_material(s, m); }
void stage_cam_look_at(Camera* cam, const double3& eye, const double3& center, const double3& up) { if (auto* o = render_ops()) o->stage_cam_look_at(cam, eye, center, up); }
void stage_cam_set_perspective(Camera* cam, double fovDeg, double aspect, double near, double far) { if (auto* o = render_ops()) o->stage_cam_set_perspective(cam, fovDeg, aspect, near, far); }
void stage_cam_set_ortho(Camera* cam, double left, double right, double bottom, double top, double near, double far) { if (auto* o = render_ops()) o->stage_cam_set_ortho(cam, left, right, bottom, top, near, far); }
void stage_cam_set_custom_proj(Camera* cam, const mat4& proj, const mat4& culling, double near, double far) { if (auto* o = render_ops()) o->stage_cam_set_custom_proj(cam, proj, culling, near, far); }
void stage_cam_set_model(Camera* cam, const mat4& model) { if (auto* o = render_ops()) o->stage_cam_set_model(cam, model); }
void stage_cam_set_exposure(Camera* cam, float aperture, float shutterSpeed, float iso) { if (auto* o = render_ops()) o->stage_cam_set_exposure(cam, aperture, shutterSpeed, iso); }
void stage_cam_set_focus(Camera* cam, float distance) { if (auto* o = render_ops()) o->stage_cam_set_focus(cam, distance); }
void stage_cam_set_shift(Camera* cam, const double2& shift) { if (auto* o = render_ops()) o->stage_cam_set_shift(cam, shift); }
mat4 stage_cam_view(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_view(cam) : mat4{}; }
mat4 stage_cam_model(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_model(cam) : mat4{}; }
mat4 stage_cam_proj(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_proj(cam) : mat4{}; }
mat4 stage_cam_culling_proj(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_culling_proj(cam) : mat4{}; }
double3 stage_cam_pos(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_pos(cam) : double3{0.0}; }
double3 stage_cam_forward(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_forward(cam) : double3{0.0, 0.0, -1.0}; }
double stage_cam_near(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_near(cam) : 0.05; }
double stage_cam_far(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_far(cam) : 60.0; }
double stage_cam_fov_deg(const Camera* cam) { const auto* o = render_ops(); return o ? o->stage_cam_fov_deg(cam) : 30.0; }
void stage_cam_exposure(const Camera* cam, float* aperture, float* shutterSpeed, float* iso) { if (auto* o = render_ops()) o->stage_cam_exposure(cam, aperture, shutterSpeed, iso); }
Scene* stage_scene_create(Stage& s) { const auto* o = render_ops(); return o ? o->stage_scene_create(s) : nullptr; }
void stage_scene_destroy(Stage& s, Scene* sc) { if (auto* o = render_ops()) o->stage_scene_destroy(s, sc); }
void stage_scene_add(Scene* sc, utils::Entity e) { if (auto* o = render_ops()) o->stage_scene_add(sc, e); }
void stage_scene_remove(Scene* sc, utils::Entity e) { if (auto* o = render_ops()) o->stage_scene_remove(sc, e); }
bool stage_scene_has(const Scene* sc, utils::Entity e) { const auto* o = render_ops(); return o ? o->stage_scene_has(sc, e) : false; }
void stage_scene_set_ibl(Scene* sc, IndirectLight* ibl) { if (auto* o = render_ops()) o->stage_scene_set_ibl(sc, ibl); }
IndirectLight* stage_scene_get_ibl(const Scene* sc) { const auto* o = render_ops(); return o ? o->stage_scene_get_ibl(sc) : nullptr; }
void stage_scene_set_skybox_raw(Scene* sc, Skybox* sky) { if (auto* o = render_ops()) o->stage_scene_set_skybox_raw(sc, sky); }
View* stage_view_create(Stage& s) { const auto* o = render_ops(); return o ? o->stage_view_create(s) : nullptr; }
void stage_view_destroy(Stage& s, View* v) { if (auto* o = render_ops()) o->stage_view_destroy(s, v); }
void stage_view_set_scene(View* v, Scene* sc) { if (auto* o = render_ops()) o->stage_view_set_scene(v, sc); }
Scene* stage_view_get_scene(View* v) { const auto* o = render_ops(); return o ? o->stage_view_get_scene(v) : nullptr; }
void stage_view_set_camera(View* v, Camera* cam) { if (auto* o = render_ops()) o->stage_view_set_camera(v, cam); }
Camera* stage_view_get_camera(View* v) { const auto* o = render_ops(); return o ? o->stage_view_get_camera(v) : nullptr; }
void stage_view_set_rt(View* v, RenderTarget* rt) { if (auto* o = render_ops()) o->stage_view_set_rt(v, rt); }
RenderTarget* stage_view_get_rt(const View* v) { const auto* o = render_ops(); return o ? o->stage_view_get_rt(v) : nullptr; }
void stage_view_set_layers(View* v, uint8_t select, uint8_t values) { if (auto* o = render_ops()) o->stage_view_set_layers(v, select, values); }
void stage_view_set_post_process(View* v, bool enabled) { if (auto* o = render_ops()) o->stage_view_set_post_process(v, enabled); }
void stage_view_set_shadowing(View* v, bool enabled) { if (auto* o = render_ops()) o->stage_view_set_shadowing(v, enabled); }
void stage_view_set_shadow_vsm(View* v, bool vsm) { if (auto* o = render_ops()) o->stage_view_set_shadow_vsm(v, vsm); }
void stage_view_set_shadow_pcss(View* v, bool pcss) { if (auto* o = render_ops()) o->stage_view_set_shadow_pcss(v, pcss); }
void stage_view_set_grading(View* v, ColorGrading* g) { if (auto* o = render_ops()) o->stage_view_set_grading(v, g); }
void stage_view_configure_layer_post(Stage& s, View* v, bool enable, const std::vector<std::string>& viewerJson) { if (auto* o = render_ops()) o->stage_view_configure_layer_post(s, v, enable, viewerJson); }
void stage_view_set_dof(View* v, bool enabled, float cocScale, int maxForegroundCoc, float nativeScale) { if (auto* o = render_ops()) o->stage_view_set_dof(v, enabled, cocScale, maxForegroundCoc, nativeScale); }
void stage_view_set_dof_coc_scale(View* v, float cocScale) { if (auto* o = render_ops()) o->stage_view_set_dof_coc_scale(v, cocScale); }
void stage_view_set_dof_enabled(View* v, bool enabled) { if (auto* o = render_ops()) o->stage_view_set_dof_enabled(v, enabled); }
void stage_view_set_ao_enabled(View* v, bool enabled, float radius, float intensity, float power) { if (auto* o = render_ops()) o->stage_view_set_ao_enabled(v, enabled, radius, intensity, power); }
void stage_view_set_ao_flag(View* v, bool enabled) { if (auto* o = render_ops()) o->stage_view_set_ao_flag(v, enabled); }
bool stage_view_ao_enabled(const View* v) { const auto* o = render_ops(); return o ? o->stage_view_ao_enabled(v) : false; }
bool stage_view_dof_enabled(const View* v) { const auto* o = render_ops(); return o ? o->stage_view_dof_enabled(v) : false; }
StageDynResState stage_view_get_dyn_res(const View* v) { const auto* o = render_ops(); return o ? o->stage_view_get_dyn_res(v) : StageDynResState{}; }
void stage_view_set_dyn_res(View* v, const StageDynResState& st) { if (auto* o = render_ops()) o->stage_view_set_dyn_res(v, st); }
utils::Entity stage_entity_create() { const auto* o = render_ops(); return o ? o->stage_entity_create() : utils::Entity{}; }
void stage_entity_destroy_id(utils::Entity e) { if (auto* o = render_ops()) o->stage_entity_destroy_id(e); }
void stage_entity_destroy_full(Stage& s, utils::Entity e) { if (auto* o = render_ops()) o->stage_entity_destroy_full(s, e); }
Camera* stage_camera_create(Stage& s, utils::Entity e) { const auto* o = render_ops(); return o ? o->stage_camera_create(s, e) : nullptr; }
void stage_camera_destroy(Stage& s, utils::Entity e) { if (auto* o = render_ops()) o->stage_camera_destroy(s, e); }
void stage_destroy_instance_buffer(Stage& s, InstanceBuffer* ib) { if (auto* o = render_ops()) o->stage_destroy_instance_buffer(s, ib); }
void stage_destroy_grading(Stage& s, ColorGrading* cg) { if (auto* o = render_ops()) o->stage_destroy_grading(s, cg); }
void stage_entity_set_channel(Stage& s, utils::Entity e, uint8_t ch) { if (auto* o = render_ops()) o->stage_entity_set_channel(s, e, ch); }
void stage_entity_set_culling(Stage& s, utils::Entity e, bool culling) { if (auto* o = render_ops()) o->stage_entity_set_culling(s, e, culling); }
void stage_entity_set_light_channel(Stage& s, utils::Entity e, unsigned ch, bool on) { if (auto* o = render_ops()) o->stage_entity_set_light_channel(s, e, ch, on); }
void stage_entity_set_contact_shadows(Stage& s, utils::Entity e, bool on) { if (auto* o = render_ops()) o->stage_entity_set_contact_shadows(s, e, on); }
uint8_t stage_entity_layer_mask(Stage& s, utils::Entity e) { const auto* o = render_ops(); return o ? o->stage_entity_layer_mask(s, e) : 0u; }
size_t stage_entity_prim_count(Stage& s, utils::Entity e) { const auto* o = render_ops(); return o ? o->stage_entity_prim_count(s, e) : 0u; }
void stage_entity_set_geometry(Stage& s, utils::Entity e, size_t prim, Mesh* m, size_t offset, size_t count) { if (auto* o = render_ops()) o->stage_entity_set_geometry(s, e, prim, m, offset, count); }
Texture* stage_tex_create_2d(Stage& s, uint32_t w, uint32_t h, uint8_t levels, StageTexFormat fmt, uint32_t usageMask) { const auto* o = render_ops(); return o ? o->stage_tex_create_2d(s, w, h, levels, fmt, usageMask) : nullptr; }
Texture* stage_tex_import_native(Stage& s, uint32_t w, uint32_t h, uint8_t levels, StageTexFormat fmt, uint32_t usageMask, intptr_t nativeId) { const auto* o = render_ops(); return o ? o->stage_tex_import_native(s, w, h, levels, fmt, usageMask, nativeId) : nullptr; }
void stage_tex_upload_2d(Stage& s, Texture* tex, uint32_t w, uint32_t h, int channels, const void* pixels, size_t bytes) { if (auto* o = render_ops()) o->stage_tex_upload_2d(s, tex, w, h, channels, pixels, bytes); }
bool stage_tex_upload_2d_owned(Stage& s, Texture* tex, uint32_t w, uint32_t h, int channels, void* pixels, size_t bytes, void (*release)(void*, size_t, void*), void* user) {
  const auto* o = render_ops(); return o ? o->stage_tex_upload_2d_owned(s, tex, w, h, channels, pixels, bytes, release, user) : false;
}
uint32_t stage_tex_width(const Texture* tex) { const auto* o = render_ops(); return o ? o->stage_tex_width(tex) : 0u; }
uint32_t stage_tex_height(const Texture* tex) { const auto* o = render_ops(); return o ? o->stage_tex_height(tex) : 0u; }
uint8_t stage_tex_levels(const Texture* tex) { const auto* o = render_ops(); return o ? o->stage_tex_levels(tex) : 0u; }
void stage_tex_gen_mips(Stage& s, Texture* tex) { if (auto* o = render_ops()) o->stage_tex_gen_mips(s, tex); }
void stage_renderer_end_frame(Stage& s) { if (auto* o = render_ops()) o->stage_renderer_end_frame(s); }
void stage_renderer_render(Stage& s, View* v) { if (auto* o = render_ops()) o->stage_renderer_render(s, v); }
void stage_renderer_render_standalone(Stage& s, View* v) { if (auto* o = render_ops()) o->stage_renderer_render_standalone(s, v); }
void stage_renderer_render_no_clear(Stage& s, View* v, bool standalone) { if (auto* o = render_ops()) o->stage_renderer_render_no_clear(s, v, standalone); }
void stage_renderer_render_offscreen_clear(Stage& s, View* v) { if (auto* o = render_ops()) o->stage_renderer_render_offscreen_clear(s, v); }
double stage_renderer_last_gpu_ms(Stage& s, size_t historyCount) { const auto* o = render_ops(); return o ? o->stage_renderer_last_gpu_ms(s, historyCount) : 0.0; }
void stage_engine_flush(Stage& s) { if (auto* o = render_ops()) o->stage_engine_flush(s); }
void stage_solid_bounds(const Solid* d, float3* center, float3* halfExtent) { if (auto* o = render_ops()) o->stage_solid_bounds(d, center, halfExtent); }
size_t stage_solid_instance_count(const Solid* d) { const auto* o = render_ops(); return o ? o->stage_solid_instance_count(d) : 0u; }
void stage_set_panic_handler(void (*cb)(void*, const char*, const char*, int), void* ctx) { if (auto* o = render_ops()) o->stage_set_panic_handler(cb, ctx); }

// --- layer_points.cpp ---
bool points_is(const std::string& file) { const auto* o = render_ops(); return o ? o->points_is(file) : false; }
void mesh_points_deform(Stage& s, Mesh* m, const std::vector<PointsStep>& steps, PointsFx*& state) { if (auto* o = render_ops()) o->mesh_points_deform(s, m, steps, state); }
void mesh_points_restore(Stage& s, Mesh* m, PointsFx*& state) { if (auto* o = render_ops()) o->mesh_points_restore(s, m, state); }
void points_fx_free(PointsFx*& state) { if (auto* o = render_ops()) o->points_fx_free(state); }
void points_programs_drop(Engine* engine) { if (auto* o = render_ops()) o->points_programs_drop(engine); }

}  // namespace motolii
