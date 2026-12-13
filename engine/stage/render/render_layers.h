#ifndef MOTOLII_STAGE_RENDER_RENDER_LAYERS_H_
#define MOTOLII_STAGE_RENDER_RENDER_LAYERS_H_
// Layer helpers for the stage: glass and other materials, mattes, drawing a
// frame, and removing meshes.
#include <filament/Camera.h>
#include <filament/MaterialInstance.h>
#include <filament/Texture.h>
#include <math/mat4.h>
#include <math/vec3.h>

#include <cstdint>
#include <string>
#include <vector>

#include "stage/render/render_stage.h"

namespace motolii {

// Adds a solid with a renderer-owned material ("filament_glass", "lacquer", "bubble").
filament::MaterialInstance* solid_wear(
    Stage& s, Mesh* m, std::vector<filament::math::mat4f> places,
    const std::string& wears, filament::math::float3 tone, float ior,
    float split, float swim, float dark, float vivid, float metal);

// Adds two-sided refractive glass (far_side -> far_look -> thick_glass).
filament::MaterialInstance* thick_glass(
    Stage& s, Mesh* m, std::vector<filament::math::mat4f> places);

// Adds a matte cutter rendered in its own scene/camera (matte.glsl).
int matte(Stage& s, Mesh* m, std::vector<filament::math::mat4f> places,
          filament::Texture* frameTexture = nullptr, bool byLight = false,
          float strength = 1.f, int into = -1, const Mesh* on = nullptr);

// Frees a matte slot while keeping indices stable for reuse.
void release_matte(Stage& s, int slot);
void matte_picture(Stage& s, int slot, filament::Texture* frameTexture);
void unmatte_look(Stage& s, filament::MaterialInstance* look);

// Cuts `look` by up to 4 mattes (`inside`: true=inside, false=outside).
bool matted(Stage& s, filament::MaterialInstance* look, int matte,
            bool inside = true, float soft = 0.f);

// Switches between project camera (`film`) and orbital camera (`god`).
filament::Camera* god_view(Stage& s, bool on);
void time_is(Stage& s, double seconds);

// Renders an offscreen View on Filament (render() in-frame, renderStandaloneView() outside).
void filament_render_offscreen(Stage& s, filament::View* view);
void filament_sync_submit(Stage& s);
void stage_run_pre_passes(Stage& s);
void stage_run_viz(Stage& s);
bool begins(Stage& s);
void textures_of(Stage& s);
bool draw(Stage& s, std::vector<uint8_t>* pic = nullptr, bool wait = true);
void take_off(Stage& s, Mesh* m);

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_RENDER_LAYERS_H_
