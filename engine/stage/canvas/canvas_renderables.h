#ifndef MOTOLII_STAGE_CANVAS_CANVAS_RENDERABLES_H_
#define MOTOLII_STAGE_CANVAS_CANVAS_RENDERABLES_H_

// Entry points for 2D vector layers (Skia Graphite / ThorVG Lottie) and 3D
// extruded meshes placed as sheets in the stage.

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <thorvg.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

#include "stage/canvas/canvas_cache.h"
#include "stage/render/render_stage.h"

namespace motolii {

// A colour component in 0..1 as the byte ThorVG takes (clamped against wraparound).
inline uint8_t byte_of(float c) {
  return std::isfinite(c)
             ? (uint8_t)std::lround(255.f * std::clamp(c, 0.f, 1.f))
             : 0;
}

// Full mip chain count so minified text/shapes/images filter cleanly without aliasing.
inline uint8_t canvas_mip_levels(uint32_t w, uint32_t h) {
  uint8_t levels = 1;
  while ((std::max(w, h) >> levels) > 0) ++levels;
  return levels;
}

// Exact IEC 61966-2-1 sRGB <-> linear float3 conversions.
inline filament::math::float3 canvas_srgb_to_linear(filament::math::float3 c) {
  for (size_t i = 0; i < 3; ++i)
    c[i] = c[i] <= 0.04045f ? c[i] / 12.92f
                            : std::pow((c[i] + 0.055f) / 1.055f, 2.4f);
  return c;
}

inline filament::math::float3 canvas_linear_to_srgb(filament::math::float3 c) {
  for (size_t i = 0; i < 3; ++i)
    c[i] = c[i] <= 0.0031308f ? c[i] * 12.92f
                              : 1.055f * std::pow(c[i], 1.f / 2.4f) - 0.055f;
  return c;
}

// Rebuilds GPU mipmaps after a Canvas2D texture is drawn or updated (main thread).
void canvas_refresh_mips(Stage& s, Canvas2D* d);

enum class CanvasSamplerMode : uint8_t {
  TrilinearAniso = 0,
  Linear,
  ContinuousClamp,
  ContinuousMipClamp,
};

// Shared Dawn-to-Stage sheet/texture/material adapters for canvas backends.
bool canvas_import_rgba8(Stage& s, Canvas2D* d, WGPUTexture wgpu,
                         bool mipmapped);
filament::Texture* canvas_import_edge_tex(Stage& s, WGPUTexture wgpu);
Mesh* canvas_make_quad(float high, float aspect, bool thick = false,
                       filament::math::float3* boxedOut = nullptr);
bool canvas_attach_sheet(Stage& s, Canvas2D* d,
                         const filament::math::mat4f& place, const char* lay,
                         const Canvas2DFx& fx, CanvasSamplerMode sampler,
                         uint32_t edgeW, uint32_t edgeH);
bool canvas_attach_cut_mesh(Stage& s, Canvas2D* d,
                            const filament::math::mat4f& place,
                            const std::vector<uint32_t>& ends,
                            filament::math::float3 colour, const char* lay,
                            filament::math::float4 edge, const Canvas2DFx& fx);
bool canvas_recolor_cut_mesh(Canvas2D* d, bool edge,
                             filament::math::float3 colour);

// Pushes the ThorVG canvas' change to its target texture right now (driver
// thread). After this the next `s.renderer->render(s.view)` shows the result.
inline void canvas_redraw_now(Canvas2D* d) {
  d->canvas->update();
  d->canvas->draw(true), d->stale = true;
  d->canvas->sync();
}

// Builds a Canvas2D from a ThorVG paint → Filament texture → flat sheet.
// Returns nullptr on failure or non-WebGPU backend.
// ground.x < 0 = transparent. shown = false builds without adding to scene.
Canvas2D* place_canvas(
    Stage& s, const std::function<tvg::Paint*(Canvas2D*, int*, int*)>& paints,
    const filament::math::mat4f& place, float high,
    filament::math::float3 ground, bool shown, const char* lay,
    const Canvas2DFx& fx = {});

// Adds an image, SVG, Lottie animation or photo to the scene.
// marker: Lottie marker range to loop ("" = whole animation).
Canvas2D* image_canvas(
    Stage& s, const char* file, const filament::math::mat4f& place, float high,
    filament::math::float3 ground = filament::math::float3{-1.f},
    bool shown = true, const char* lay = nullptr, const Canvas2DFx& fx = {},
    const char* marker = "");

// Characters of `words` missing from the font (cmap via skrifa). Cached.
std::string type_lacks(const std::string& fontFile, const std::string& words);
// Returns a fallback font that has every character, or "" if none found.
// Searches bundled fonts then user's own fonts/ folder. Set `allowTtc = false`
// for callers (like ThorVG text) that only load standalone TTF/OTF files.
std::string type_fallback(const std::string& fontFile, const std::string& words,
                          bool allowTtc = true);

// Whether ThorVG can set `words` in the font file. Thread-safe after ThorVG
// init.
bool type_sets(const char* fontFile, const char* words);
// Adds text to the scene (community/css/text.h). Missing characters use a
// fallback font (type_fallback). edge: xyz color, w width as fraction of
// height.
Canvas2D* type(Stage& s, const char* words, const char* fontFile,
               const char* styles, const filament::math::mat4f& place,
               float high,
               filament::math::float3 colour = filament::math::float3{0.f},
               const char* lay = nullptr,
               filament::math::float4 edge = filament::math::float4{0.f},
               float align = 0.f, const Canvas2DFx& fx = {});

// Appends a flat shape path. form: rect, circle, polygon, star, line, wave,
// spiral, ring, arc, arrow, chamfer, squircle, cog, or SVG 'M...' data.
// fine > 0: subdivide curves for deformation; unbent path kept in `d`.
void flat_path(Canvas2D* d, tvg::Shape* shape, const char* form, float w,
               float h, float in, float points, float inner, float round,
               float fine);

// Aspect ratio of the image, or 0 on failure. Driver thread.
float canvas_aspect(Stage& s, const char* file);
Canvas2D* flat(Stage& s, const char* form, float wide,
               const filament::math::mat4f& place, float high,
               filament::math::float3 colour, const char* lay = nullptr,
               filament::math::float4 edge = filament::math::float4{0.f},
               const Canvas2DFx& fx = {}, float points = 4.f, float inner = 0.f,
               float round = 0.f);

}  // namespace motolii

#endif  // MOTOLII_STAGE_CANVAS_CANVAS_RENDERABLES_H_
