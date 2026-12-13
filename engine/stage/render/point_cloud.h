#ifndef MOTOLII_STAGE_RENDER_POINT_CLOUD_H_
#define MOTOLII_STAGE_RENDER_POINT_CLOUD_H_
// Loads plain or 3D Gaussian Splatting .ply point clouds (antimatter15/splat layout).
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <math/vec3.h>

#include <memory>
#include <string>

#include "community/playcanvas/splatfx.h"
#include "stage/render/render_stage.h"

namespace motolii {

Mesh* points(Stage& s, const char* file, std::string& why,
             filament::MaterialInstance** looks = nullptr,
             filament::Material* with = nullptr,
             filament::MaterialInstance** plainLook = nullptr,
             filament::math::float3* bounds = nullptr);

filament::Material* points_effect(Stage& s, const std::string& file,
                                  std::shared_ptr<SplatEffect>& fx,
                                  std::string& why);

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_POINT_CLOUD_H_
