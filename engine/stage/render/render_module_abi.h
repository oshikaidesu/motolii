#ifndef MOTOLII_STAGE_RENDER_RENDER_MODULE_ABI_H_
#define MOTOLII_STAGE_RENDER_RENDER_MODULE_ABI_H_
// Function table exported by mod_render_filament.dylib for libmotolii dynamic loading.

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "stage/render/gltf_model.h"
#include "stage/render/point_cloud.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_facade.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct PointsStep;
struct PointsFx;
bool points_is(const std::string& file);
void mesh_points_deform(Stage& s, Mesh* m, const std::vector<PointsStep>& steps,
                        PointsFx*& state);
void mesh_points_restore(Stage& s, Mesh* m, PointsFx*& state);
void points_fx_free(PointsFx*& state);
void points_programs_drop(filament::Engine* engine);

inline constexpr uint32_t kMotoliiRenderAbiVersion = 1;

// Single source of truth for every exported render-module function pointer.
#define MOTOLII_RENDER_FOR_EACH_OP(M)                                          \
  /* render_stage.h */                                                         \
  M(sheet_deep)                                                                \
  M(stage_set_tone_keep)                                                       \
  M(open_stage)                                                                \
  M(close_stage)                                                               \
  M(stage_render_causal_rollup)                                                \
  M(desk_lay)                                                                  \
  M(stage_fit_backdrop)                                                        \
  M(apply_scissor)                                                             \
  M(room_light)                                                                \
  M(room)                                                                      \
  M(hdr_room)                                                                  \
  M(hdr_room_off)                                                              \
  M(white_point)                                                               \
  M(stage_import_texture)                                                      \
  M(stage_make_rt)                                                             \
  M(stage_destroy_texture)                                                     \
  M(stage_destroy_rt)                                                          \
  M(flat_laid)                                                                 \
  M(material)                                                                  \
  M(sketch_mesh)                                                               \
  M(add_parts)                                                                 \
  M(add)                                                                       \
  M(more_parts)                                                                \
  M(reshape)                                                                   \
  M(destroy_mesh_gpu)                                                          \
  M(pos_bounds)                                                                \
  M(stage_bind_texture)                                                        \
  M(stage_bind_texture_wrap)                                                   \
  M(stage_view_viewport)                                                       \
  M(stage_set_view_viewport)                                                   \
  M(stage_copy_view_viewport)                                                  \
  M(stage_view_translucent)                                                    \
  M(stage_set_view_translucent)                                                \
  M(stage_set_dynamic_resolution)                                              \
  M(stage_init_default_view)                                                   \
  M(stage_flush_and_wait)                                                      \
  M(stage_apply_color_grading)                                                 \
  M(stage_apply_view_options)                                                  \
  M(stage_build_linear_grading)                                                \
  M(stage_apply_view_json)                                                     \
  M(stage_create_light)                                                        \
  M(stage_update_light)                                                        \
  M(stage_sync_scene_lights)                                                   \
  M(stage_copy_scene_lights)                                                   \
  M(stage_create_ktx_skybox)                                                   \
  M(stage_set_scene_skybox)                                                    \
  M(stage_indirect_light_intensity)                                            \
  M(stage_set_indirect_light_params)                                           \
  M(stage_set_backdrop_order)                                                  \
  M(stage_entity_set_transform)                                                \
  M(stage_entity_world_transform)                                              \
  M(stage_entity_for_each_material)                                            \
  M(stage_entity_set_material_at)                                              \
  M(stage_entity_material_at)                                                  \
  M(stage_entity_set_shadows)                                                  \
  M(stage_entity_set_layer_mask)                                               \
  M(stage_entity_set_blend_order)                                              \
  M(stage_entity_set_global_blend_order)                                       \
  M(stage_render_continuous_vectors)                                           \
  M(stage_destroy_entity)                                                      \
  M(stage_destroy_material_instance)                                           \
  /* render_layers.h */                                                        \
  M(solid_wear)                                                                \
  M(thick_glass)                                                               \
  M(matte)                                                                     \
  M(release_matte)                                                             \
  M(matte_picture)                                                             \
  M(unmatte_look)                                                              \
  M(matted)                                                                    \
  M(god_view)                                                                  \
  M(time_is)                                                                   \
  M(filament_render_offscreen)                                                 \
  M(filament_sync_submit)                                                      \
  M(stage_run_pre_passes)                                                      \
  M(stage_update_mattes)                                                       \
  M(stage_run_viz)                                                             \
  M(begins)                                                                    \
  M(textures_of)                                                               \
  M(draw)                                                                      \
  M(take_off)                                                                  \
  /* render_draw.h */                                                          \
  M(move)                                                                      \
  M(film)                                                                      \
  M(shoot)                                                                     \
  /* gltf_model.h & point_cloud.h */                                           \
  M(solid_at)                                                                  \
  M(solid_to)                                                                  \
  M(solid)                                                                     \
  M(solid_mesh)                                                                \
  M(plain)                                                                     \
  M(solid_fill)                                                                \
  M(solid_off)                                                                 \
  M(solid_morph)                                                               \
  M(solid_nodes)                                                               \
  M(points)                                                                    \
  M(points_effect)                                                             \
  /* render_facade.h */                                                        \
  M(stage_param_float)                                                         \
  M(stage_param_bool)                                                          \
  M(stage_param_float2)                                                        \
  M(stage_param_float3)                                                        \
  M(stage_param_float4)                                                        \
  M(stage_param_mat3)                                                          \
  M(stage_param_mat4)                                                          \
  M(stage_param_floats)                                                        \
  M(stage_param_ints)                                                          \
  M(stage_param_float2s)                                                       \
  M(stage_param_float3s)                                                       \
  M(stage_param_float4s)                                                       \
  M(stage_param_get_float4)                                                    \
  M(stage_mi_set_depth)                                                        \
  M(stage_mi_unset_scissor)                                                    \
  M(stage_mi_duplicate)                                                        \
  M(stage_mi_has_param)                                                        \
  M(stage_mi_is_transparent)                                                   \
  M(stage_mi_is_default)                                                       \
  M(stage_mi_material)                                                         \
  M(stage_mat_create_instance)                                                 \
  M(stage_mat_has_param)                                                       \
  M(stage_mat_compile_custom)                                                  \
  M(stage_destroy_material)                                                    \
  M(stage_cam_look_at)                                                         \
  M(stage_cam_set_perspective)                                                 \
  M(stage_cam_set_ortho)                                                       \
  M(stage_cam_set_custom_proj)                                                 \
  M(stage_cam_set_model)                                                       \
  M(stage_cam_set_exposure)                                                    \
  M(stage_cam_set_focus)                                                       \
  M(stage_cam_set_shift)                                                       \
  M(stage_cam_view)                                                            \
  M(stage_cam_model)                                                           \
  M(stage_cam_proj)                                                            \
  M(stage_cam_culling_proj)                                                    \
  M(stage_cam_pos)                                                             \
  M(stage_cam_forward)                                                         \
  M(stage_cam_near)                                                            \
  M(stage_cam_far)                                                             \
  M(stage_cam_fov_deg)                                                         \
  M(stage_cam_exposure)                                                        \
  M(stage_scene_create)                                                        \
  M(stage_scene_destroy)                                                       \
  M(stage_scene_add)                                                           \
  M(stage_scene_remove)                                                        \
  M(stage_scene_has)                                                           \
  M(stage_scene_set_ibl)                                                       \
  M(stage_scene_get_ibl)                                                       \
  M(stage_scene_set_skybox_raw)                                                \
  M(stage_view_create)                                                         \
  M(stage_view_destroy)                                                        \
  M(stage_view_set_scene)                                                      \
  M(stage_view_get_scene)                                                      \
  M(stage_view_set_camera)                                                     \
  M(stage_view_get_camera)                                                     \
  M(stage_view_set_rt)                                                         \
  M(stage_view_get_rt)                                                         \
  M(stage_view_set_layers)                                                     \
  M(stage_view_set_post_process)                                               \
  M(stage_view_set_shadowing)                                                  \
  M(stage_view_set_shadow_vsm)                                                 \
  M(stage_view_set_shadow_pcss)                                                \
  M(stage_view_set_grading)                                                    \
  M(stage_view_configure_layer_post)                                           \
  M(stage_view_set_dof)                                                        \
  M(stage_view_set_dof_coc_scale)                                              \
  M(stage_view_set_dof_enabled)                                                \
  M(stage_view_set_ao_enabled)                                                 \
  M(stage_view_set_ao_flag)                                                    \
  M(stage_view_ao_enabled)                                                     \
  M(stage_view_dof_enabled)                                                    \
  M(stage_view_get_dyn_res)                                                    \
  M(stage_view_set_dyn_res)                                                    \
  M(stage_entity_create)                                                       \
  M(stage_entity_destroy_id)                                                   \
  M(stage_entity_destroy_full)                                                 \
  M(stage_camera_create)                                                       \
  M(stage_camera_destroy)                                                      \
  M(stage_destroy_instance_buffer)                                             \
  M(stage_destroy_grading)                                                     \
  M(stage_entity_set_channel)                                                  \
  M(stage_entity_set_culling)                                                  \
  M(stage_entity_set_light_channel)                                            \
  M(stage_entity_set_contact_shadows)                                          \
  M(stage_entity_layer_mask)                                                   \
  M(stage_entity_prim_count)                                                   \
  M(stage_entity_set_geometry)                                                 \
  M(stage_tex_create_2d)                                                       \
  M(stage_tex_import_native)                                                   \
  M(stage_tex_upload_2d)                                                       \
  M(stage_tex_upload_2d_owned)                                                 \
  M(stage_tex_width)                                                           \
  M(stage_tex_height)                                                          \
  M(stage_tex_levels)                                                          \
  M(stage_tex_gen_mips)                                                        \
  M(stage_renderer_end_frame)                                                  \
  M(stage_renderer_render)                                                     \
  M(stage_renderer_render_standalone)                                          \
  M(stage_renderer_render_no_clear)                                            \
  M(stage_renderer_render_offscreen_clear)                                     \
  M(stage_renderer_last_gpu_ms)                                                \
  M(stage_engine_flush)                                                        \
  M(stage_solid_bounds)                                                        \
  M(stage_solid_instance_count)                                                \
  M(stage_set_panic_handler)                                                   \
  /* layer_points.cpp */                                                       \
  M(points_is)                                                                 \
  M(mesh_points_deform)                                                        \
  M(mesh_points_restore)                                                       \
  M(points_fx_free)                                                            \
  M(points_programs_drop)

inline constexpr uint32_t motolii_render_abi_flags() {
  uint32_t f = 0;
#if defined(__SANITIZE_ADDRESS__)
  f |= 1u << 0;
#elif defined(__has_feature)
#if __has_feature(address_sanitizer)
  f |= 1u << 0;
#endif
#endif
#if defined(__SANITIZE_UNDEFINED__)
  f |= 1u << 1;
#elif defined(__has_feature)
#if __has_feature(undefined_behavior_sanitizer)
  f |= 1u << 1;
#endif
#endif
  return f;
}

struct MotoliiRenderOps {
  uint32_t abi_version;
  uint32_t abi_flags;
  size_t abi_size;
  size_t stage_size;
  size_t mesh_size;
  size_t solid_size;
  size_t light_state_size;
  void (*bind_dawn_procs)(const void* proc_table);
  void (*delete_ibl_prefilter)(StageIblPrefilter* p);
#define MOTOLII_RENDER_DECL(fn) decltype(&motolii::fn) fn;
  MOTOLII_RENDER_FOR_EACH_OP(MOTOLII_RENDER_DECL)
#undef MOTOLII_RENDER_DECL
};

using MotoliiModRenderOpsFn = const MotoliiRenderOps* (*)();

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_RENDER_MODULE_ABI_H_
