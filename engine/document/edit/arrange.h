#ifndef MOTOLII_DOCUMENT_EDIT_ARRANGE_H_
#define MOTOLII_DOCUMENT_EDIT_ARRANGE_H_

// Layer alignment, canvas fit, projected hulls, and property defaults.

#include <string>
#include <vector>

namespace motolii {

struct Doc;

bool doc_seen_box(Doc& d, int layer, double now, double* box);
bool doc_value_by(Doc& d, int layer, const char* name, double add,
                  double times);
bool doc_align(Doc& d, const std::vector<int>& layers, const std::string& how);
bool doc_fit(Doc& d, int layer, const std::string& how);
bool doc_covers(Doc& d, int layer, double now, double* box);
// Writes up to 64 convex-hull (x, y) pairs in comp px via Andrew's monotone chain.
int doc_outline(Doc& d, int layer, double now, double* xy);
double doc_usual(Doc& d, const char* name);
double doc_usual_on(Doc& d, int layer, const char* name);
bool doc_value(Doc& d, int layer, const char* name, double at, double* is);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EDIT_ARRANGE_H_
