#ifndef MOTOLII_DOCUMENT_EDIT_PATHS_H_
#define MOTOLII_DOCUMENT_EDIT_PATHS_H_

// Path shape coordinate planes, pen/curve/brush tools, and SVG/PSD/text converters.

#include <math/vec2.h>

#include <string>

namespace motolii {

struct Doc;

// Shape plane in image points; own()/at() map to/from unit-height SVG-y-down local coords.
struct DocPlane {
  filament::math::double2 o, ex, ey;
  double det;
  bool seen;
  DocPlane(Doc& d, int layer, double now);
  filament::math::double2 own(double px, double py) const {
    const double u = px - o.x, v = py - o.y;
    return {(u * ey.y - v * ey.x) / det, -(ex.x * v - ex.y * u) / det};
  }
  filament::math::double2 at(double fx, double fy) const {
    return o + ex * fx - ey * fy;
  }
};
// Writes up to room x,y pairs (or curve handles + owning points in of).
int doc_points(Doc& d, int layer, double now, double* xy, int room,
               bool handles = false, double* of = nullptr);
// Adds/edits a pen point (hx,hy = handle offset; layer 0 starts a new path shape).
int doc_pen(Doc& d, int layer, double x, double y, double hx, double hy);
// Mutes video and creates a hidden audio-only copy (hidden videos still play audio).
int doc_extract_sound(Doc& d, int layer);
// Fits cubic Beziers (curve-fit-nd) to freehand stroke: "<error> x0 y0 ...".
int doc_curve(Doc& d, const char* said);
// tool: 0 pen, 1 brush, 2 fill, 3 eraser (erases from layer `into`).
int doc_brush(Doc& d, const char* said, int into = 0);
// Converts a text or primitive shape (baking active path ops) into an editable path.
bool doc_to_path(Doc& d, int layer);
// scaleByHigh: doc units vs unit-height; textAsRect: unit rect preview for text.
std::string doc_shape_svg(Doc& d, int layer, bool scaleByHigh,
                          bool textAsRect = false, double* outWide = nullptr,
                          double* outHigh = nullptr);
// mode: "letters" or "strokes"; hides original text under a new parent Null.
int doc_text_explode(Doc& d, int layer, const char* mode);
// Imports SVG shapes into a Null group; returns 0 if untranslatable so caller falls back to picture.
int doc_svg_paths(Doc& d, const char* file);
int doc_psd_import(Doc& d, const char* file);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_PATHS_H_
