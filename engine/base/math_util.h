#ifndef MOTOLII_BASE_MATH_UTIL_H_
#define MOTOLII_BASE_MATH_UTIL_H_
// Shared double-precision angle constants, degree/radian conversions, and
// default stage camera pixel density.

#include <cmath>

namespace motolii {

inline constexpr double kPi = 3.14159265358979323846;
inline constexpr double kTau = 2.0 * kPi;
inline constexpr double kDegToRad = kPi / 180.0;
inline constexpr double kRadToDeg = 180.0 / kPi;

constexpr double deg_to_rad(double deg) { return deg * kDegToRad; }
constexpr double rad_to_deg(double rad) { return rad * kRadToDeg; }

// Pixels per world unit at the default stage camera (distance 6, vertical FoV 30°).
inline double stage_pixels_per_unit(double viewport_height) {
  static const double kDefaultWorldHeight = 12.0 * std::tan(deg_to_rad(15.0));
  return viewport_height / kDefaultWorldHeight;
}

}  // namespace motolii

#endif  // MOTOLII_BASE_MATH_UTIL_H_
