#ifndef MOTOLII_DOCUMENT_EVALUATE_MOMENT_FX_INTERNAL_H_
#define MOTOLII_DOCUMENT_EVALUATE_MOMENT_FX_INTERNAL_H_

// Internal helpers shared between moment_fx_query.cpp and moment_fx.cpp.

#include <math/mat4.h>
#include <math/vec2.h>

#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "document/evaluate/moment_fx.h"

namespace motolii {

struct Canvas2D;
struct Mesh;

bool moment_fx_mesh_half_extents(const Mesh* mesh, filament::math::float2& half);
void moment_fx_pack_homography(float out[12], double r00, double r01,
                               double r02, double r10, double r11, double r12,
                               double r20, double r21, double r22);
std::string moment_fx_step_prop_key(const std::string& sid, const char* prop);
std::string moment_fx_step_word_fallback(Doc& d, int owner,
                                         const std::string& sid,
                                         const char* prop,
                                         bool* usedFallback = nullptr);
void moment_fx_parse_hex_rgb(const std::string& word, float out[3]);

int moment_fx_resolve_mask_layer(Doc& d, int layer, const std::string& sid,
                                 double now,
                                 const std::unordered_map<int, int>& belowMap);
bool moment_fx_ortho_model(const ThingFx& fx, filament::math::mat4& outModel);
bool moment_fx_mask_homography(Doc& d, const ThingFx& dst, int refLayer,
                               double now, WGPUTexture& outWgpu,
                               const Canvas2D*& outCanvas,
                               const ScreenStack*& outStack, float outH[12]);
bool moment_fx_layer_grade_spec(Doc& d, int layer, std::string& tmWord,
                                std::vector<std::string>& told);
bool moment_fx_layer_has_grade(Doc& d, int layer);
struct FrameAimCache {
  std::unordered_map<int, int> belowMap;
  std::unordered_set<int> maskSources;
  std::unordered_set<int> parentLayers;
};

inline void moment_fx_norm_rect(const double r[4], const double w[4],
                                double out[4]) {
  const double ww = w[2] - w[0], wh = w[3] - w[1];
  out[0] = (r[0] - w[0]) / ww, out[1] = (r[1] - w[1]) / wh;
  out[2] = (r[2] - r[0]) / ww, out[3] = (r[3] - r[1]) / wh;
}

void moment_fx_refresh_matte_picture(Doc& d, int layer, filament::Texture* pic);
void moment_fx_aim_layer(Stage& s, Doc& d, int layer, ThingFx& e,
                         const FrameAimCache& aimCache);

std::string moment_fx_build_steps(Doc& d, int layer, double now,
                                  ThingFx* outFx = nullptr);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_MOMENT_FX_INTERNAL_H_
