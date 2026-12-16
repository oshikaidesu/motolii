#ifndef MOTOLII_DOCUMENT_EVALUATE_SHOWN_H_
#define MOTOLII_DOCUMENT_EVALUATE_SHOWN_H_

// Evaluated stage queries for the app: layer order, bounds, screen projection, and hit testing.

#include <math/mat4.h>
#include <math/vec2.h>
#include <math/vec3.h>

#include <string>
#include <vector>

namespace motolii {

struct Doc;
struct Stage;

filament::math::double2 doc_stage_size(Doc& d);
std::vector<int> doc_layers(Doc& d);
double doc_lasts(Doc& d, int layer);
bool doc_visible(Doc& d, int layer, double at = 0.0);
bool doc_layer_active_at(Doc& d, int layer, double at);
bool doc_group_active_span(Doc& d, int layer, double& start, double& lasts);
std::vector<double> doc_key_times(Doc& d, int layer, const char* name);
bool doc_half(Doc& d, int layer, filament::math::float2* half,
              float* deep = nullptr);
// Unbent logical half-size so path operators never shift non-center pivots.
bool doc_anchor_half(Doc& d, int layer, filament::math::float2* half,
                     float* deep = nullptr);
filament::math::double2 doc_seen(Doc& d, filament::math::double3 p);
std::string doc_gizmo(Doc& d, int layer, double now);
double doc_point(Doc& d, int layer, double now);
filament::math::mat4 doc_shown_at(Doc& d, int layer, double now);
// Writes 8 numbers in comp px: cx, cy, w, h, rotDeg, pivotX, pivotY, depth.
bool doc_frame(Doc& d, int layer, double now, double* frame);
// Projects each glyph quad and the 1-em Jacobian basis of a text layer to comp px.
bool doc_text_glyphs(Doc& d, int layer, double now, std::vector<double>& quads,
                     double basis[4]);
// Returns 0 = absent, 1 = own value, 2 = driven by relation/signal.
int doc_shows(Doc& d, int layer, const char* name, double at, double* is);
int doc_hits_at(Doc& d, double x, double y, double now, double slop, int* out,
                int room);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_SHOWN_H_
