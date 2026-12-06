// Flat shapes: the path of each named form (rect, star, wave, SVG path data...)
// and the continuous Skia Graphite vector shape entry point.

#include <thorvg.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <vector>

#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_vector.h"
#include "stage/canvas/path_operations.h"

namespace motolii {

using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;

void flat_path(Canvas2D* d, tvg::Shape* shape, const char* form, float w,
               float h, float in, float points, float inner, float round,
               float fine) {
  const float cx = 0.5f * (float)w, cy = 0.5f * (float)h, rx = cx - in,
              ry = cy - in;
  // Line width of a wave or spiral: the stroke width, or a fraction of the
  // height.
  const float thick = in > 0.f ? 2.f * in : 0.08f * (float)h;
  // SVG path data given by the user. The coordinates are in units of the height
  // from the center, y pointing down as in SVG. The path is parsed by Skia.
  if (form[0] == 'M' || form[0] == 'm') {
    std::vector<tvg::PathCommand> c;
    std::vector<tvg::Point> p;
    if (sk_svg(form, c, p)) {
      for (tvg::Point& at : p)
        at = {cx + at.x * (float)h, cy + at.y * (float)h};
      shape->appendPath(c.data(), (uint32_t)c.size(), p.data(),
                        (uint32_t)p.size());
    }
  } else if (!strcmp(form, "circle"))
    shape->appendCircle(cx, cy, rx, ry);
  // A line waving across the shape: `points` cycles along its width, with an
  // amplitude of `inner` as a fraction of the half height.
  else if (!strcmp(form, "wave")) {
    const int cycles = std::clamp((int)std::lround(points), 1, 100),
              n = 48 * cycles;
    const float amp = (cy - thick) * std::clamp(inner, 0.f, 1.f);
    for (int k = 0; k <= n; ++k) {
      const float x = thick + ((float)w - 2.f * thick) * (float)k / (float)n,
                  y = cy +
                      amp * std::sin(TAU * (float)cycles * (float)k / (float)n);
      k ? shape->lineTo(x, y) : shape->moveTo(x, y);
    }
  }
  // A line winding out from the center spiral: `points` turns,
  // starting at `inner` of the way out.
  else if (!strcmp(form, "spiral")) {
    const float turns = (float)std::clamp((int)std::lround(points), 1, 50),
                from = std::clamp(inner, 0.f, 0.95f);
    const int n = (int)(96.f * turns);
    for (int k = 0; k <= n; ++k) {
      const float u = (float)k / (float)n, a = -0.25f * TAU + TAU * turns * u,
                  r = from + (1.f - from) * u;
      const float x = cx + (rx - thick) * r * std::cos(a),
                  y = cy + (ry - thick) * r * std::sin(a);
      k ? shape->lineTo(x, y) : shape->moveTo(x, y);
    }
  }
  // Ring: the hole is `inner` of the way out. Arc: `points` degrees of it,
  // `inner` thick, clockwise from straight up.
  else if (!strcmp(form, "ring") || !strcmp(form, "arc")) {
    const bool arc = !strcmp(form, "arc");
    const float hole = arc ? 1.f - std::clamp(inner, 0.02f, 1.f)
                           : std::clamp(inner, 0.f, 0.98f),
                sweep =
                    arc ? TAU * std::clamp((float)points, 1.f, 360.f) / 360.f
                        : TAU;
    const int n = std::max(8, (int)(96.f * sweep / TAU));
    // Go around the outside, then back around the inside. The hole is a
    // separate contour in the opposite direction.
    for (int k = 0; k <= n; ++k) {
      const float a = -0.25f * TAU + sweep * (float)k / (float)n;
      k ? shape->lineTo(cx + rx * std::cos(a), cy + ry * std::sin(a))
        : shape->moveTo(cx + rx * std::cos(a), cy + ry * std::sin(a));
    }
    if (!arc) shape->close();
    if (hole > 0.f) {
      for (int k = n; k >= 0; --k) {
        const float a = -0.25f * TAU + sweep * (float)k / (float)n;
        (k == n && !arc) ? shape->moveTo(cx + rx * hole * std::cos(a),
                                         cy + ry * hole * std::sin(a))
                         : shape->lineTo(cx + rx * hole * std::cos(a),
                                         cy + ry * hole * std::sin(a));
      }
    }
    shape->close();
  }
  // Arrow pointing right: the shaft is `inner` of the height thick and the head
  // is a third of the length.
  else if (!strcmp(form, "arrow")) {
    const float shaft = 0.5f * ry * std::clamp(inner, 0.05f, 1.f),
                head = (float)w - in - std::min(2.f * rx / 3.f, 1.2f * ry);
    const float pts[][2] = {
        {in, cy - shaft},    {head, cy - shaft},    {head, in},
        {(float)w - in, cy}, {head, (float)h - in}, {head, cy + shaft},
        {in, cy + shaft}};
    for (int k = 0; k < 7; ++k)
      k ? shape->lineTo(pts[k][0], pts[k][1])
        : shape->moveTo(pts[k][0], pts[k][1]);
    shape->close();
  }
  // A rect with its corners cut straight
  // Each corner loses `inner` of the shorter half side.
  else if (!strcmp(form, "chamfer")) {
    const float c = std::clamp(inner, 0.f, 1.f) * std::min(rx, ry), x0 = in,
                y0 = in, x1 = (float)w - in, y1 = (float)h - in;
    const float pts[][2] = {{x0 + c, y0}, {x1 - c, y0}, {x1, y0 + c},
                            {x1, y1 - c}, {x1 - c, y1}, {x0 + c, y1},
                            {x0, y1 - c}, {x0, y0 + c}};
    for (int k = 0; k < 8; ++k)
      k ? shape->lineTo(pts[k][0], pts[k][1])
        : shape->moveTo(pts[k][0], pts[k][1]);
    shape->close();
  }
  // A superellipse |x|^p + |y|^p = 1, where p is `points`. <2 gives astroid/star
  // curves, 2 is an ellipse, and higher p is squarer.
  else if (!strcmp(form, "squircle")) {
    const float p = std::clamp(points, 0.1f, 40.f);
    for (int k = 0; k < 128; ++k) {
      const float a = TAU * (float)k / 128.f, c = std::cos(a), sn = std::sin(a);
      const float x = cx +
                      rx * std::copysign(std::pow(std::fabs(c), 2.f / p), c),
                  y = cy +
                      ry * std::copysign(std::pow(std::fabs(sn), 2.f / p), sn);
      k ? shape->lineTo(x, y) : shape->moveTo(x, y);
    }
    shape->close();
  }
  // A cogwheel with `points` teeth, each `inner` of the radius deep and flat on
  // top.
  else if (!strcmp(form, "cog")) {
    const int teeth = std::clamp((int)std::lround(points), 3, 100),
              n = 4 * teeth;
    const float deep = 1.f - std::clamp(inner, 0.02f, 0.9f);
    // Each tooth has four corners: rising, top, falling, bottom.
    for (int k = 0; k < n; ++k) {
      const float a0 = -0.25f * TAU + TAU * (float)k / (float)n,
                  r = (k % 4 == 1 || k % 4 == 2) ? 1.f : deep;
      k ? shape->lineTo(cx + rx * r * std::cos(a0), cy + ry * r * std::sin(a0))
        : shape->moveTo(cx + rx * r * std::cos(a0), cy + ry * r * std::sin(a0));
    }
    shape->close();
  } else if (!strcmp(form, "polygon") || !strcmp(form, "star") ||
             (!strcmp(form, "rect") &&
              ((int)std::lround(points) != 4 || inner > 0.f))) {
    // rect with points != 4 is a polygon; with inner > 0 it is a star.
    // Plain rect (points == 4, inner == 0) falls through to appendRect so it
    // fills the full bounding box instead of the inscribed 1/sqrt(2) square.
    const bool star =
        !strcmp(form, "star") || (!strcmp(form, "rect") && inner > 0.f);
    const int n = std::clamp((int)std::lround(points), 3, 100) * (star ? 2 : 1);
    for (int k = 0; k < n; ++k) {
      // The first point is straight up.
      const float a = -0.5f * TAU / 2.f + TAU * (float)k / (float)n,
                  r = star && (k & 1) ? std::clamp(inner, 0.01f, 1.f) : 1.f;
      k ? shape->lineTo(cx + rx * r * std::cos(a), cy + ry * r * std::sin(a))
        : shape->moveTo(cx + rx * r * std::cos(a), cy + ry * r * std::sin(a));
    }
    shape->close();
  } else {
    // A line (its ends rounded to a stadium) or any unknown form is a rect.
    const float side = std::min((float)w, (float)h) - 2.f * in,
                corner = !strcmp(form, "line") ? 0.5f * side : 0.f;
    shape->appendRect(in, in, (float)w - 2.f * in, (float)h - 2.f * in, corner,
                      corner);
  }
  const tvg::PathCommand* cmds;
  const tvg::Point* pts;
  uint32_t cmdsCnt = 0, ptsCnt = 0;
  shape->path(&cmds, &cmdsCnt, &pts, &ptsCnt);
  d->plain.assign(cmds, cmds + cmdsCnt), d->plainAt.assign(pts, pts + ptsCnt);
  d->plainHigh = (float)h,
  d->plainSide = std::min((float)w, (float)h) - 2.f * in;
  d->fine = fine;
  // Round the corners and cut the path into pieces. Remember the rounding that
  // was used.
  if ((round > 0.f && strcmp(form, "line")) || d->fine != 0.f) {
    std::vector<PathOpStep> steps;
    if (round > 0.f && strcmp(form, "line"))
      steps.push_back({0, round, 0.f, 0.f});
    apply_path_steps(shape, d->plain, d->plainAt, steps, d->plainSide,
                     d->plainHigh, d->fine);
    d->bent[0] = round;
  }
}

Canvas2D* flat(Stage& s, const char* form, float wide, const mat4f& place,
               float high, float3 colour, const char* lay, float4 edge,
               const Canvas2DFx& fx, float points, float inner, float round) {
  return vector_shape(s, form, wide, place, high, colour, lay, edge, fx, points,
                      inner, round);
}

}  // namespace motolii
