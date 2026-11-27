#include "document/match/match_shape.h"

#include <math/mat4.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <sqlite3.h>

#include <cstring>
#include <string>

#include "document/card_table.h"
#include "document/document.h"
#include "document/evaluate/evaluate.h"
#include "document/evaluate/value_at.h"
#include "document/match/rebuild.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_flat.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;
namespace math = filament::math;

namespace {

// A flat colour as large as the stage where layers start: as wide in
// proportion to its height, and as high in stage units.
void stage_sized_colour(LayerBuild& build) {
  Stage& s = build.s;
  DocShownLayer& made = build.made;
  const std::string& fill = build.fill;
  const float3 colour = build.colour;
  const char* lay = build.lay;
  const math::double4 up = build.up;
  const float4 edge = build.edge;
  const Canvas2DFx& fx = build.fx;
  const float high = (float)(2.0 * up.w / up.y);
  made.drawn = flat(s, "rect", (float)s.w / (float)s.h, mat4f{}, high,
                    fill.empty() ? float3{0xd9, 0xd2, 0xc3} / 255.f : colour,
                    lay, float4{edge.xyz, edge.w / high}, fx.over(high));
}

// The numbers that shape a built-in shape, from the layer's values with the
// defaults each shape has: how wide it is against its height, how many points
// or turns it has, how deep its inner part is, and how round its corners are.
struct ShapeNumbers {
  float wide;
  float points;
  float inner, round;
};
ShapeNumbers shape_numbers(Doc& d, int layer, const std::string& shape,
                           bool line, bool wave) {
  float round = 0.f;
  {
    // `round` updates live via bend_at / cut_at.
    DocBuildTrackPause pause(d.build_track);
    round = (float)doc_number(d, layer, "round", 0, 0);
  }
  const double wide = doc_number(d, layer, "wide", 0,
                                 line   ? 25
                                 : wave ? 10
                                        : 1);
  // Read points / inner only for shapes whose flat_path() consumes them.
  const bool uses_points =
      doc_among("wave spiral arc squircle cog polygon star rect", shape);
  const bool uses_inner =
      doc_among("wave spiral ring arc arrow chamfer cog star rect", shape);
  const float points =
      uses_points ? (float)doc_number(d, layer, "points", 0,
                                      shape == "star"       ? 5
                                      : shape == "rect"     ? 4
                                      : shape == "arc"      ? 270
                                      : shape == "squircle" ? 4
                                      : shape == "cog"      ? 12
                                      : shape == "spiral"   ? 3
                                      : wave                ? 4
                                                            : 6)
                  : 6.f;
  const float inner =
      uses_inner ? (float)doc_number(d, layer, "inner", 0,
                                     shape == "cog"       ? 0.2
                                     : shape == "arc"     ? 0.3
                                     : shape == "spiral"  ? 0.1
                                     : shape == "chamfer" ? 0.3
                                     : shape == "rect"    ? 0.0
                                                          : 0.5)
                 : 0.5f;
  return {(float)wide, points, inner, round};
}

// A plain shape, cut into triangles and drawn by Filament like the other
// layers of the scene (flat_mesh).
void mesh_shape(LayerBuild& build, const std::string& form, bool line,
                float high) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  DocShownLayer& made = build.made;
  const std::string &shape = build.shape, &fill = build.fill;
  const float3 colour = build.colour;
  const char* lay = build.lay;
  const float4 edge = build.edge;
  const Canvas2DFx& fx = build.fx;
  const ShapeNumbers n = shape_numbers(d, layer, shape, line, false);
  made.drawn =
      flat_mesh(s, form.c_str(), n.wide, mat4f{}, high,
                fill.empty() ? float3{0xd9, 0xd2, 0xc3} / 255.f : colour, lay,
                float4{edge.xyz, edge.w / high}, fx.over(high), n.points,
                n.inner, n.round);
}

// A shape rendered on the CPU as a ThorVG image.
void canvas_shape(LayerBuild& build, const std::string& form, bool line,
                  bool wave, float high) {
  Doc& d = build.d;
  Stage& s = build.s;
  const int layer = build.layer;
  DocShownLayer& made = build.made;
  const std::string &shape = build.shape, &fill = build.fill;
  const float3 colour = build.colour;
  const char* lay = build.lay;
  const float4 edge = build.edge;
  const Canvas2DFx& fx = build.fx;
  const ShapeNumbers n = shape_numbers(d, layer, shape, line, wave);
  made.drawn = flat(s, form.c_str(), n.wide, mat4f{}, high,
                    fill.empty() ? float3{0xd9, 0xd2, 0xc3} / 255.f : colour,
                    lay, float4{edge.xyz, edge.w / high}, fx.over(high),
                    n.points, n.inner, n.round);
}

// A built-in shape or a path, with its fill, as a mesh when it is plain and
// as a ThorVG image when it is not.
void drawn_shape(LayerBuild& build) {
  const std::string &shape = build.shape, &fill = build.fill;
  Canvas2DFx& fx = build.fx;
  // By default a line is long and thin: 25 times as long as it is thick.
  // Its height is 0.04 units. A wave is a wavy line, ten times as long as
  // it is high.
  const bool line = shape == "line", wave = shape == "wave";
  // No fill: only the edge is drawn, which gives a frame.
  fx.hollow = fill == "none";
  // Filled with an image file; see flat in canvas_renderables.h.
  fx.media = build.word("fill_media");
  fx.evenOdd = build.word("fill_rule") == "evenodd";
  const float high = line ? 0.04f : wave ? 0.3f : 1.f;
  // A plain shape with only an outline in one colour is cut into
  // triangles and drawn by Filament like the other layers of the scene
  // (flat_mesh). A shape with an edge, a ramp, a dash, effects, a trim or
  // a bend is rendered on the CPU as a ThorVG image. A path shape uses
  // its own path as its form. With no path yet it is an empty path.
  std::string form = shape;
  if (shape == "path") {
    const std::string drawn = build.word("path");
    form = drawn.empty() ? "M0 0" : drawn;
    doc_note_used(build.d.build_track, build.layer, "path_falloff");
  }
  // Plain shapes (including Scale Z without bevel) extrude directly as true 3D
  // vector meshes via flat_mesh so sharp spikes and slanted sides stay smooth.
  const bool plain = (!fx.thick || !fx.bevel) && !wave && shape != "spiral" &&
                     shape != "null" && fx.media.empty() &&
                     fx.ramp.size() < 2 && fx.edgeRamp.size() < 2 &&
                     fx.rims.empty() && fx.edgeAlign == 0;
  if (plain)
    mesh_shape(build, form, line, high);
  else
    canvas_shape(build, form, line, wave, high);
}

}  // namespace

void match_shape(LayerBuild& build) {
  const std::string &shape = build.shape, &fill = build.fill,
                    &stroke = build.stroke;
  const long rgb = build.rgb, edgeRgb = build.edgeRgb;
  const bool fxOk = build.fxOk;
  std::string& why = build.why;
  // Null / group container: transparent placeholder with no fill, stroke, or
  // path parameters.
  if (shape == "null") {
    build.made.drawn = flat(build.s, "null", 1.f, mat4f{}, 1.f, float3{0.f},
                            build.lay, float4{0.f}, build.fx.over(1.f));
    return;
  }
  // A flat shape in one colour, drawn as a ThorVG rectangle or circle.
  if (!fill.empty() && fill != "none" && fill != "behind" && rgb < 0)
    why =
        "a shape's fill is six digits, as ff3366, none, or behind (what is "
        "behind it)";
  else if ((!stroke.empty() && edgeRgb < 0) || !fxOk) {
  } else if (shape == "solid")
    stage_sized_colour(build);
  else
    drawn_shape(build);
}

}  // namespace motolii
