#ifndef MOTOLII_STAGE_RENDER_RENDER_FACADE_H_
#define MOTOLII_STAGE_RENDER_RENDER_FACADE_H_
// Complete Stage render facade so core callers never invoke Filament/gltfio/utils symbols directly.

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace filament {
class Camera;
class ColorGrading;
class Engine;
class IndirectLight;
class InstanceBuffer;
class Material;
class MaterialInstance;
class RenderTarget;
class Scene;
class Skybox;
class Texture;
class View;
namespace math {
namespace details {
template <typename T> class TVec2;
template <typename T> class TVec3;
template <typename T> class TVec4;
template <typename T> class TMat33;
template <typename T> class TMat44;
}  // namespace details
}  // namespace math
}  // namespace filament
namespace utils {
class Entity;
}  // namespace utils

namespace motolii {

struct Mesh;
struct Solid;
struct Stage;

// --- Material & MaterialInstance ---
void stage_param_float(filament::MaterialInstance* mi, const char* name, float v);
void stage_param_bool(filament::MaterialInstance* mi, const char* name, bool v);
void stage_param_float2(filament::MaterialInstance* mi, const char* name,
                        const filament::math::details::TVec2<float>& v);
void stage_param_float3(filament::MaterialInstance* mi, const char* name,
                        const filament::math::details::TVec3<float>& v);
void stage_param_float4(filament::MaterialInstance* mi, const char* name,
                        const filament::math::details::TVec4<float>& v);
void stage_param_mat3(filament::MaterialInstance* mi, const char* name,
                      const filament::math::details::TMat33<float>& v);
void stage_param_mat4(filament::MaterialInstance* mi, const char* name,
                      const filament::math::details::TMat44<float>& v);
void stage_param_floats(filament::MaterialInstance* mi, const char* name,
                        const float* v, size_t count);
void stage_param_ints(filament::MaterialInstance* mi, const char* name,
                      const int* v, size_t count);
void stage_param_float2s(filament::MaterialInstance* mi, const char* name,
                         const filament::math::details::TVec2<float>* v, size_t count);
void stage_param_float3s(filament::MaterialInstance* mi, const char* name,
                         const filament::math::details::TVec3<float>* v, size_t count);
void stage_param_float4s(filament::MaterialInstance* mi, const char* name,
                         const filament::math::details::TVec4<float>* v, size_t count);
filament::math::details::TVec4<float> stage_param_get_float4(
    const filament::MaterialInstance* mi, const char* name);
void stage_mi_set_depth(filament::MaterialInstance* mi, bool write, bool culling);
void stage_mi_unset_scissor(filament::MaterialInstance* mi);
filament::MaterialInstance* stage_mi_duplicate(const filament::MaterialInstance* mi);
bool stage_mi_has_param(const filament::MaterialInstance* mi, const char* name);
bool stage_mi_is_transparent(const filament::MaterialInstance* mi);
bool stage_mi_is_default(const filament::MaterialInstance* mi);
const filament::Material* stage_mi_material(const filament::MaterialInstance* mi);
filament::MaterialInstance* stage_mat_create_instance(const filament::Material* m);
bool stage_mat_has_param(const filament::Material* m, const char* name);
filament::Material* stage_mat_compile_custom(Stage& s, const std::string& matFile,
                                             std::string& why);
void stage_destroy_material(Stage& s, filament::Material* m);

// --- Camera ---
void stage_cam_look_at(filament::Camera* cam,
                       const filament::math::details::TVec3<double>& eye,
                       const filament::math::details::TVec3<double>& center,
                       const filament::math::details::TVec3<double>& up);
void stage_cam_set_perspective(filament::Camera* cam, double fovDeg, double aspect,
                               double near, double far);
void stage_cam_set_ortho(filament::Camera* cam, double left, double right,
                         double bottom, double top, double near, double far);
void stage_cam_set_custom_proj(filament::Camera* cam,
                               const filament::math::details::TMat44<double>& proj,
                               const filament::math::details::TMat44<double>& culling,
                               double near, double far);
void stage_cam_set_model(filament::Camera* cam,
                         const filament::math::details::TMat44<double>& model);
void stage_cam_set_exposure(filament::Camera* cam, float aperture,
                            float shutterSpeed, float iso);
void stage_cam_set_focus(filament::Camera* cam, float distance);
void stage_cam_set_shift(filament::Camera* cam,
                         const filament::math::details::TVec2<double>& shift);
filament::math::details::TMat44<double> stage_cam_view(const filament::Camera* cam);
filament::math::details::TMat44<double> stage_cam_model(const filament::Camera* cam);
filament::math::details::TMat44<double> stage_cam_proj(const filament::Camera* cam);
filament::math::details::TMat44<double> stage_cam_culling_proj(const filament::Camera* cam);
filament::math::details::TVec3<double> stage_cam_pos(const filament::Camera* cam);
filament::math::details::TVec3<double> stage_cam_forward(const filament::Camera* cam);
double stage_cam_near(const filament::Camera* cam);
double stage_cam_far(const filament::Camera* cam);
double stage_cam_fov_deg(const filament::Camera* cam);
void stage_cam_exposure(const filament::Camera* cam, float* aperture,
                        float* shutterSpeed, float* iso);

// --- Scene & View ---
filament::Scene* stage_scene_create(Stage& s);
void stage_scene_destroy(Stage& s, filament::Scene* sc);
void stage_scene_add(filament::Scene* sc, utils::Entity e);
void stage_scene_remove(filament::Scene* sc, utils::Entity e);
bool stage_scene_has(const filament::Scene* sc, utils::Entity e);
void stage_scene_set_ibl(filament::Scene* sc, filament::IndirectLight* ibl);
filament::IndirectLight* stage_scene_get_ibl(const filament::Scene* sc);
void stage_scene_set_skybox_raw(filament::Scene* sc, filament::Skybox* sky);

filament::View* stage_view_create(Stage& s);
void stage_view_destroy(Stage& s, filament::View* v);
void stage_view_set_scene(filament::View* v, filament::Scene* sc);
filament::Scene* stage_view_get_scene(filament::View* v);
void stage_view_set_camera(filament::View* v, filament::Camera* cam);
filament::Camera* stage_view_get_camera(filament::View* v);
void stage_view_set_rt(filament::View* v, filament::RenderTarget* rt);
filament::RenderTarget* stage_view_get_rt(const filament::View* v);
void stage_view_set_layers(filament::View* v, uint8_t select, uint8_t values);
void stage_view_set_post_process(filament::View* v, bool enabled);
void stage_view_set_shadowing(filament::View* v, bool enabled);
void stage_view_set_shadow_vsm(filament::View* v, bool vsm);
void stage_view_set_shadow_pcss(filament::View* v, bool pcss);
void stage_view_set_grading(filament::View* v, filament::ColorGrading* g);
void stage_view_configure_layer_post(Stage& s, filament::View* v, bool enable,
                                     const std::vector<std::string>& viewerJson);
void stage_view_set_dof(filament::View* v, bool enabled, float cocScale,
                        int maxForegroundCoc, float nativeScale);
void stage_view_set_dof_coc_scale(filament::View* v, float cocScale);
void stage_view_set_dof_enabled(filament::View* v, bool enabled);
void stage_view_set_ao_enabled(filament::View* v, bool enabled, float radius,
                               float intensity, float power);
void stage_view_set_ao_flag(filament::View* v, bool enabled);
bool stage_view_ao_enabled(const filament::View* v);
bool stage_view_dof_enabled(const filament::View* v);
struct StageDynResState {
  bool enabled = false;
  float minX = 1.f, minY = 1.f, maxX = 1.f, maxY = 1.f;
  int quality = 1;
};
StageDynResState stage_view_get_dyn_res(const filament::View* v);
void stage_view_set_dyn_res(filament::View* v, const StageDynResState& st);

// --- Entity / Renderable / Camera / Destruction ---
utils::Entity stage_entity_create();
void stage_entity_destroy_id(utils::Entity e);
void stage_entity_destroy_full(Stage& s, utils::Entity e);
filament::Camera* stage_camera_create(Stage& s, utils::Entity e);
void stage_camera_destroy(Stage& s, utils::Entity e);
void stage_destroy_instance_buffer(Stage& s, filament::InstanceBuffer* ib);
void stage_destroy_grading(Stage& s, filament::ColorGrading* cg);
void stage_entity_set_channel(Stage& s, utils::Entity e, uint8_t channel);
void stage_entity_set_culling(Stage& s, utils::Entity e, bool culling);
void stage_entity_set_light_channel(Stage& s, utils::Entity e, unsigned ch, bool on);
void stage_entity_set_contact_shadows(Stage& s, utils::Entity e, bool on);
uint8_t stage_entity_layer_mask(Stage& s, utils::Entity e);
size_t stage_entity_prim_count(Stage& s, utils::Entity e);
void stage_entity_set_geometry(Stage& s, utils::Entity e, size_t prim,
                               Mesh* m, size_t offset, size_t count);

// --- Texture / Renderer / Solid / Engine / Panic ---
enum class StageTexFormat : uint8_t {
  Rgba8 = 0,
  Rgba16f = 1,
  Depth32f = 2,
  R8 = 3,
  Rg8 = 4,
  Depth24 = 5,
};
enum class StageTexUsage : uint32_t {
  Sampleable = 1u << 0,
  ColorAttachment = 1u << 1,
  DepthAttachment = 1u << 2,
  Uploadable = 1u << 3,
  BlitSrc = 1u << 4,
  BlitDst = 1u << 5,
};
filament::Texture* stage_tex_create_2d(Stage& s, uint32_t w, uint32_t h,
                                       uint8_t levels, StageTexFormat fmt,
                                       uint32_t usageMask);
filament::Texture* stage_tex_import_native(Stage& s, uint32_t w, uint32_t h,
                                           uint8_t levels, StageTexFormat fmt,
                                           uint32_t usageMask, intptr_t nativeId);
void stage_tex_upload_2d(Stage& s, filament::Texture* tex, uint32_t w, uint32_t h,
                         int channels, const void* pixels, size_t bytes);
bool stage_tex_upload_2d_owned(Stage& s, filament::Texture* tex, uint32_t w,
                               uint32_t h, int channels, void* pixels,
                               size_t bytes,
                               void (*release)(void*, size_t, void*),
                               void* user);
uint32_t stage_tex_width(const filament::Texture* tex);
uint32_t stage_tex_height(const filament::Texture* tex);
uint8_t stage_tex_levels(const filament::Texture* tex);
void stage_tex_gen_mips(Stage& s, filament::Texture* tex);

void stage_renderer_end_frame(Stage& s);
void stage_renderer_render(Stage& s, filament::View* v);
void stage_renderer_render_standalone(Stage& s, filament::View* v);
void stage_renderer_render_no_clear(Stage& s, filament::View* v, bool standalone);
void stage_renderer_render_offscreen_clear(Stage& s, filament::View* v);
double stage_renderer_last_gpu_ms(Stage& s, size_t historyCount);
void stage_engine_flush(Stage& s);
void stage_solid_bounds(const Solid* d,
                        filament::math::details::TVec3<float>* center,
                        filament::math::details::TVec3<float>* halfExtent);
size_t stage_solid_instance_count(const Solid* d);
void stage_set_panic_handler(void (*cb)(void*, const char*, const char*, int),
                             void* ctx);

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_RENDER_FACADE_H_
