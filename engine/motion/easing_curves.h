#ifndef MOTOLII_MOTION_EASING_CURVES_H_
#define MOTOLII_MOTION_EASING_CURVES_H_

// Easing kinds and curve evaluators (Hold, Linear, Bezier, Bounce, Elastic, Cyclic, Random, Steps, ElasticSteps).

#include <cmath>
#include <string>

namespace motolii {

struct Interp {
  enum Kind {
    Hold,
    Linear,
    Bezier,
    Bounce,
    Elastic,
    Cyclic,
    Random,
    Steps,
    ElasticSteps
  } kind = Linear;
  double p[8] = {0, 0, 0, 0, 0, 0, 0, 0};
};

inline const struct {
  const char* name;
  int numbers;
  const char* names;
  double usual[8], lo[8], hi[8];
} interp_kinds[] = {
    {"Hold", 0, "", {}, {}, {}},
    {"Linear", 0, "", {}, {}, {}},
    {"Bezier",
     4,
     "x1 y1 x2 y2",
     {0.42, 0.0, 0.58, 1.0},
     {0, -0.4, 0, -0.4},
     {1, 1.6, 1, 1.6}},
    {"Bounce", 2, "length bounce", {0.3, 0.8}, {0.01, 0}, {1, 1}},
    {"Elastic", 4, "a b c d", {0.25, 1, 0.5, 1}, {0, 0, 0, 0}, {1, 2, 2, 2}},
    {"Cyclic",
     5,
     "a b c d e",
     {2.0 / 7.0, 0, 0.5, 0, 0},
     {0.01, 0, 0, 0, 0},
     {1, 1, 1, 1, 1}},
    {"Random",
     6,
     "a b c d e f",
     {0.5, 0.5, 0.5, 0.5, 0.5, 0},
     {0, 0, 0, 0, 0, 0},
     {1, 1, 1, 1, 1, 1}},
    {"Steps", 2, "length smoothing", {0.25, 0.0}, {0.02, 0}, {1, 1}},
    {"ElasticSteps", 2, "length magnitude", {0.2, 0.5}, {0.05, 0}, {1, 1}},
};

inline double interp_clamp(double x, double low, double high) {
  return std::fmin(std::fmax(x, low), high);
}

double interp_bezier(double x1, double y1, double x2, double y2, double x);
double interp_ease(const Interp& i, double u);
std::string interp_words(const Interp& is);
int interp_said(const std::string& text, Interp* is,
                std::string* why = nullptr);
// Mirrors cubic-bezier handles `(x1,y1,x2,y2) -> (1-x2,1-y2,1-x1,1-y1)` for reversed spans.
std::string interp_reverse_easing(const std::string& easing);

}  // namespace motolii

#endif  // MOTOLII_MOTION_EASING_CURVES_H_
