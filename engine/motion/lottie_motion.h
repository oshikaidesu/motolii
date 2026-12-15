#ifndef MOTOLII_MOTION_LOTTIE_MOTION_H_
#define MOTOLII_MOTION_LOTTIE_MOTION_H_

// Extracts 2D/3D layer transforms from Lottie files via ThorVG (thorvg_z.patch).

#include <math/mat4.h>
#include <math/vec3.h>
#include <thorvg.h>
#include <thorvg_lottie.h>

#include <cstdint>

namespace motolii {

struct Motion {
  tvg::LottieAnimation* film = nullptr;
  tvg::Picture* image = nullptr;
  float w = 0.f, h = 0.f, frames = 0.f, seconds = 0.f;
};
bool motion_open(Motion& m, const char* lottie);
inline void motion_at(Motion& m, float frame) { m.film->frame(frame); }
bool motion_flat(Motion& m, uint32_t id, tvg::Matrix* place,
                 float* opacity = nullptr);
// Rebuilds AE-order 4x4 placement (pos * Rx * Ry * Rz * skew * scale * anchor).
filament::math::mat4f motion_built(Motion& m, uint32_t id,
                                   float* zoom = nullptr);
filament::math::mat4f motion_in_scene(const filament::math::mat4f& place,
                                      filament::math::float3 corner,
                                      filament::math::float3 right,
                                      filament::math::float3 down);

}  // namespace motolii

#endif  // MOTOLII_MOTION_LOTTIE_MOTION_H_
