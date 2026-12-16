// Smoke tests for motion/easing_godot.h and our stand-in math_funcs.h header.

#include "motion/easing_godot.h"

#include <gtest/gtest.h>

#include <cmath>

namespace motolii {
namespace {

constexpr double kTolerance = 1e-12;

TEST(EasingGodot, SineInOutMatchesEndpointsHalfwayAndSymmetry) {
  EXPECT_NEAR(godot::Sine::in_out(0.0, 0.0, 1.0, 1.0), 0.0, kTolerance);
  EXPECT_NEAR(godot::Sine::in_out(0.5, 0.0, 1.0, 1.0), 0.5, kTolerance);
  EXPECT_NEAR(godot::Sine::in_out(1.0, 0.0, 1.0, 1.0), 1.0, kTolerance);
  EXPECT_NEAR(godot::Sine::in_out(1.0, 10.0, 20.0, 2.0), 20.0, kTolerance);
  for (double u : {0.1, 0.25, 0.4}) {
    EXPECT_NEAR(godot::Sine::in_out(u, 0.0, 1.0, 1.0) +
                    godot::Sine::in_out(1.0 - u, 0.0, 1.0, 1.0),
                1.0, kTolerance);
  }
}

}  // namespace
}  // namespace motolii
