#ifndef MOTOLII_CORE_TIMELINE_H_
#define MOTOLII_CORE_TIMELINE_H_
// Single source of truth for finite timeline intervals and rational time, built
// directly on Pixar/ASWF opentime (Apache-2.0). No negative/infinite sentinel
// durations exist inside Motolii's core model.

#include <algorithm>
#include <cmath>

#include "opentime/rationalTime.h"
#include "opentime/timeRange.h"

namespace motolii::core {

inline constexpr double kDefaultLayerDuration = 5.0;
inline constexpr double kEmptyProjectDuration = 8.0;
inline constexpr double kMinLayerDuration = 1e-3;
inline constexpr double kMaxTimelineSeconds = 1e6;

// Constructs a finite, non-negative, strictly positive opentime::TimeRange.
inline opentime::TimeRange make_finite_range(double startSec,
                                             double durationSec,
                                             double rate = 60.0) {
  const double r = (std::isfinite(rate) && rate > 0.0) ? rate : 60.0;
  const double s =
      std::clamp(std::isfinite(startSec) ? startSec : 0.0, 0.0,
                 kMaxTimelineSeconds);
  const double d =
      std::clamp((std::isfinite(durationSec) && durationSec > 0.0)
                     ? durationSec
                     : kDefaultLayerDuration,
                 kMinLayerDuration, kMaxTimelineSeconds);
  return opentime::TimeRange(opentime::RationalTime::from_seconds(s, r),
                             opentime::RationalTime::from_seconds(d, r));
}

inline opentime::RationalTime time_from_seconds(double sec,
                                                double rate = 60.0) {
  const double r = (std::isfinite(rate) && rate > 0.0) ? rate : 60.0;
  return opentime::RationalTime::from_seconds(std::isfinite(sec) ? sec : 0.0,
                                              r);
}

inline double range_start_sec(const opentime::TimeRange& r) {
  return r.start_time().to_seconds();
}

inline double range_duration_sec(const opentime::TimeRange& r) {
  return r.duration().to_seconds();
}

inline double range_end_sec(const opentime::TimeRange& r) {
  return r.end_time_exclusive().to_seconds();
}

// Half-open [start, end) containment using opentime::TimeRange (no -1 branch).
inline bool range_contains_sec(const opentime::TimeRange& r, double sec) {
  const double s = range_start_sec(r);
  const double e = range_end_sec(r);
  return std::isfinite(sec) && sec >= s && sec < e;
}

inline opentime::TimeRange range_shift(const opentime::TimeRange& r,
                                       double deltaSec) {
  const double rate = r.start_time().rate();
  return make_finite_range(std::max(0.0, range_start_sec(r) + deltaSec),
                           range_duration_sec(r), rate);
}

inline opentime::TimeRange range_from_bounds(double startSec, double endSec,
                                             double rate = 60.0) {
  const double s = std::max(0.0, std::isfinite(startSec) ? startSec : 0.0);
  const double e = std::max(s + kMinLayerDuration,
                            std::isfinite(endSec) ? endSec : s + kMinLayerDuration);
  return make_finite_range(s, e - s, rate);
}

// Independent loop interval — never reads or writes project auto-end or layers.
struct LoopRange {
  bool enabled = true;
  opentime::TimeRange range = make_finite_range(0.0, kEmptyProjectDuration);
};

}  // namespace motolii::core

#endif  // MOTOLII_CORE_TIMELINE_H_
