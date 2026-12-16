#ifndef MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_INTERNAL_H_
#define MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_INTERNAL_H_

// Internal helpers shared between value_curve.cpp (clock, easing, curve
// interpolation) and value_at.cpp (property, signal, and group resolution).

#include <initializer_list>
#include <string_view>

#include "document/evaluate/value_at.h"

namespace motolii {

namespace core {
struct Property;
}  // namespace core

inline bool value_is_one_of(std::string_view s,
                            std::initializer_list<std::string_view> vals) {
  for (std::string_view v : vals)
    if (s == v) return true;
  return false;
}

const core::Property* doc_prop_of(Doc& d, int layer, const char* name);
double doc_eval_held_prop(Doc& d, int layer, const char* name,
                          const core::Property* p, double at, double otherwise);
DocSample doc_eval_held_word_sample(Doc& d, int layer, const char* name,
                                    const core::Property& p, double at,
                                    double otherwise);
double doc_eval_held_target(Doc& d, int layer, const core::Property* p,
                            double at, double otherwise);

}  // namespace motolii

#endif  // MOTOLII_DOCUMENT_EVALUATE_VALUE_AT_INTERNAL_H_
