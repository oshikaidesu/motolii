#ifndef MOTOLII_STAGE_RENDER_GLTF_MODEL_H_
#define MOTOLII_STAGE_RENDER_GLTF_MODEL_H_
// glTF 3D model (.glb/.gltf) loader and animation handle on Stage.
#include <filament/MaterialInstance.h>
#include <gltfio/FilamentAsset.h>
#include <math/mat4.h>
#include <math/vec3.h>
#include <utils/Entity.h>

#include <cstddef>
#include <string>
#include <vector>

#include "stage/render/render_stage.h"

namespace motolii {

struct Solid {
  filament::gltfio::FilamentAsset* asset = nullptr;
  filament::math::mat4f fit;
  float seconds = 0.f;
  float starts = 0.f;
  std::vector<std::string> moves;
  std::vector<utils::Entity> parts;
  std::vector<filament::MaterialInstance*> fillLooks;
};

void solid_at(Solid* d, const std::string& name, double seconds,
              size_t nth = 0);
void solid_to(Stage& s, Solid* d, const filament::math::mat4f& place,
              size_t nth = 0);
Solid* solid(Stage& s, const char* file, const filament::math::mat4f& place,
             float high, int many = 1);
Mesh* solid_mesh(const char* file);

struct Surface {
  float metallic = 0.f, roughness = 0.35f, reflectance = 0.5f, coat = 0.f,
        coatRoughness = 0.f, glow = 0.f, sheen = 0.f, anisotropy = 0.f,
        thickness = 0.5f;
};
inline const char* surface_model(const std::string& shading) {
  return shading == "cloth"            ? "solid_cloth.filamat"
         : shading == "subsurface"     ? "solid_subsurface.filamat"
         : shading == "shadow_catcher" ? "shadow_catcher.filamat"
         : shading == "holdout"        ? "holdout.filamat"
                                       : "floor_lit.filamat";
}
void plain(filament::MaterialInstance* look, filament::math::float3 colour,
           const Surface& is = {});
void solid_fill(Stage& s, Solid* d, filament::math::float3 colour,
                const Surface& is = {},
                const char* model = "floor_lit.filamat");
void solid_off(Stage& s, Solid* d);
void solid_morph(Stage& s, Solid* d, const std::vector<float>& weights,
                 size_t nth = 0);
std::vector<std::string> solid_nodes(const Solid* d);

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_GLTF_MODEL_H_
