// Tests of RigidBodies written from rigid_bodies.h alone and from physics that
// can be looked up. Each test names the outside fact it checks.

#include "community/jolt/rigid_bodies.h"

#include <gtest/gtest.h>

#include <cstddef>
#include <string>
#include <vector>

namespace motolii {
namespace {

// Jolt's default gravity is (0, -9.81, 0) m/s^2 (PhysicsSystem.h), and the
// header fixes one step at 1/60 s.
constexpr double kGravity = 9.81;
constexpr double kStepSeconds = 1.0 / 60.0;
// Every falling box in these tests is 1 m x 1 m.
constexpr double kHalf = 0.5;
// The floor is 20 m x 1 m around the origin, so its top edge is at y = 0.5.
constexpr double kFloorTop = 0.5;
// Jolt lets resting bodies sink into each other by its penetration slop
// (PhysicsSettings::mPenetrationSlop, 0.02 m), so "touching" is within this.
constexpr double kTouching = 0.05;

RigidBodyTold Box(double x, double y, double mass) {
  RigidBodyTold told;
  told.present = true;
  told.half_wide = kHalf;
  told.half_high = kHalf;
  told.x = x;
  told.y = y;
  told.mass = mass;
  return told;
}

// Mass 0: it stays where it is told and does not fall.
RigidBodyTold Floor() {
  RigidBodyTold told = Box(0, 0, 0);
  told.half_wide = 10;
  return told;
}

// A floor and three boxes above one another. The top one is still in the air
// after one second, so the pile is still forming then.
std::vector<RigidBodyTold> Pile() {
  return {Floor(), Box(0, 2, 1), Box(0, 5, 1), Box(0, 9, 1)};
}

// The pile with a small sideways force on the top box that depends on the
// step, so that "the same inputs" means something.
std::vector<RigidBodyTold> PileAt(int step) {
  std::vector<RigidBodyTold> told = Pile();
  told[3].force_x = step % 2 == 0 ? 1.0 : -1.0;
  return told;
}

void Step(RigidBodies* bodies, const std::vector<RigidBodyTold>& told,
          int count) {
  for (int i = 0; i < count; ++i) bodies->step(told);
}

// The places, one for each body told. Fails, but stays safe to index, when
// the count is not the one expected.
std::vector<RigidBodyPlace> Places(const RigidBodies& bodies,
                                   std::size_t count) {
  std::vector<RigidBodyPlace> places = bodies.places();
  EXPECT_EQ(places.size(), count);
  places.resize(count);
  return places;
}

// Outside fact: a body falling freely from rest drops (1/2) g t^2.
TEST(RigidBodies, FreeFall) {
  const std::vector<RigidBodyTold> told = {Box(3, 100, 1)};
  const int steps = 60;
  const double t = steps * kStepSeconds;
  const double drop = 0.5 * kGravity * t * t;
  RigidBodies bodies;
  bodies.begin(told);
  Step(&bodies, told, steps);
  const RigidBodyPlace place = Places(bodies, 1)[0];
  EXPECT_NEAR(100 - place.y, drop, 0.05 * drop);
  EXPECT_NEAR(place.x, 3, 1e-6);
  EXPECT_NEAR(place.turn, 0, 1e-6);
}

// Outside fact: with restitution 0 (Jolt's default) a dropped box does not
// bounce for ever; it comes to rest touching what holds it up. A body that
// is moved kinematically is not pushed by what lands on it.
TEST(RigidBodies, RestsOnFloor) {
  const std::vector<RigidBodyTold> told = {Floor(), Box(0, 1.5, 1)};
  RigidBodies bodies;
  bodies.begin(told);
  Step(&bodies, told, 150);
  const double y_before = Places(bodies, 2)[1].y;
  Step(&bodies, told, 30);
  const std::vector<RigidBodyPlace> places = Places(bodies, 2);
  EXPECT_NEAR(places[1].y - kHalf, kFloorTop, kTouching);
  EXPECT_NEAR(places[1].y, y_before, 1e-3);
  EXPECT_EQ(places[0].x, 0);
  EXPECT_EQ(places[0].y, 0);
  EXPECT_EQ(places[0].turn, 0);
}

// Outside fact: solid bodies do not pass through each other, so boxes dropped
// one above another end as a pile, each one box height above the one below.
TEST(RigidBodies, Piles) {
  const std::vector<RigidBodyTold> told = Pile();
  RigidBodies bodies;
  bodies.begin(told);
  Step(&bodies, told, 300);
  const std::vector<RigidBodyPlace> places = Places(bodies, 4);
  EXPECT_NEAR(places[1].y - kHalf, kFloorTop, kTouching);
  for (int i = 2; i <= 3; ++i) {
    EXPECT_GT(places[i].y, places[i - 1].y) << "box " << i;
    EXPECT_NEAR(places[i].y - places[i - 1].y, 2 * kHalf, kTouching)
        << "box " << i;
  }
}

// Outside fact: Newton's second law. A steady force F on a mass m at rest
// moves it (1/2) (F / m) t^2, and does nothing across its own direction.
TEST(RigidBodies, ForceMovesAsNewtonSays) {
  RigidBodyTold body = Box(0, 0, 2);
  body.gravity_factor = 0;
  body.force_x = 10;
  const std::vector<RigidBodyTold> told = {body};
  const int steps = 60;
  const double t = steps * kStepSeconds;
  const double moved = 0.5 * (body.force_x / body.mass) * t * t;
  RigidBodies bodies;
  bodies.begin(told);
  Step(&bodies, told, steps);
  const RigidBodyPlace place = Places(bodies, 1)[0];
  EXPECT_NEAR(place.x, moved, 0.05 * moved);
  EXPECT_NEAR(place.y, 0, 1e-6);
}

// Outside fact: BodyInterface::MoveKinematic gives a body the velocity that
// brings it to the target by the end of the step.
TEST(RigidBodies, MassZeroFollowsWhereItIsTold) {
  std::vector<RigidBodyTold> told = {Box(0, 0, 0)};
  RigidBodies bodies;
  bodies.begin(told);
  for (int i = 1; i <= 60; ++i) {
    told[0].x = 0.1 * i;
    bodies.step(told);
    const RigidBodyPlace place = Places(bodies, 1)[0];
    EXPECT_NEAR(place.x, told[0].x, 1e-3) << "step " << i;
    EXPECT_NEAR(place.y, 0, 1e-3) << "step " << i;
  }
}

// Outside fact: gravity does not move a kinematic body, and does move a
// dynamic one: (1/2) g t^2 is 1.23 m in half a second.
TEST(RigidBodies, LetGoFalls) {
  std::vector<RigidBodyTold> told = {Box(0, 10, 0)};
  RigidBodies bodies;
  bodies.begin(told);
  Step(&bodies, told, 30);
  EXPECT_NEAR(Places(bodies, 1)[0].y, 10, 1e-3);
  told[0].mass = 1;
  Step(&bodies, told, 30);
  EXPECT_LT(Places(bodies, 1)[0].y, 10 - 1.0);
}

// Outside fact: a body that is not in the world touches nothing, so a box
// above it falls freely, (1/2) g t^2, and ends below where it would be.
TEST(RigidBodies, NotPresentHoldsNothingUp) {
  RigidBodyTold absent = Floor();
  absent.present = false;
  const std::vector<RigidBodyTold> told = {absent, Box(0, 2, 1)};
  const int steps = 120;
  const double t = steps * kStepSeconds;
  const double drop = 0.5 * kGravity * t * t;
  RigidBodies bodies;
  bodies.begin(told);
  Step(&bodies, told, steps);
  const RigidBodyPlace box = Places(bodies, 2)[1];
  EXPECT_LT(box.y + kHalf, absent.y - absent.half_high);
  EXPECT_NEAR(2 - box.y, drop, 0.05 * drop);
}

// Outside fact: Jolt is deterministic, and a state saved with
// PhysicsSystem::SaveState and restored replays the same steps bit for bit
// (Docs/Architecture.md, "Deterministic Simulation" and "Saving the
// Simulation State").
TEST(RigidBodies, SameInputSameOutput) {
  RigidBodies a;
  a.begin(Pile());
  for (int i = 1; i <= 120; ++i) a.step(PileAt(i));

  RigidBodies b;
  b.begin(Pile());
  for (int i = 1; i <= 60; ++i) b.step(PileAt(i));
  const std::string saved = b.state();
  const double top_when_saved = Places(b, 4)[3].y;
  for (int i = 61; i <= 90; ++i) b.step(PileAt(i));
  // The steps to be undone did move something.
  EXPECT_NE(Places(b, 4)[3].y, top_when_saved);
  b.restore(saved);
  for (int i = 61; i <= 120; ++i) b.step(PileAt(i));

  const std::vector<RigidBodyPlace> places_a = Places(a, 4);
  const std::vector<RigidBodyPlace> places_b = Places(b, 4);
  for (int i = 0; i < 4; ++i) {
    EXPECT_EQ(places_b[i].x, places_a[i].x) << "body " << i;
    EXPECT_EQ(places_b[i].y, places_a[i].y) << "body " << i;
    EXPECT_EQ(places_b[i].turn, places_a[i].turn) << "body " << i;
  }
}

// Outside fact: it is the box that rests on the floor, not the body's own
// point. With the box's middle half a box above the point, the box's bottom
// edge is at the point, so the point itself ends at the floor's top edge.
TEST(RigidBodies, BoxMiddleAwayFromOwnPoint) {
  RigidBodyTold body = Box(0, 1.0, 1);
  body.middle_y = kHalf;
  const std::vector<RigidBodyTold> told = {Floor(), body};
  RigidBodies bodies;
  bodies.begin(told);
  Step(&bodies, told, 180);
  EXPECT_NEAR(Places(bodies, 2)[1].y, kFloorTop, kTouching);
}

// Concave vector silhouette (a U-shaped cup made of 3 convex polygons) lets a
// falling ball drop INSIDE its hollow interior, whereas shape=3 (box) blocks it
// on top of the bounding box rim.
TEST(RigidBodies, ConcaveUSilhouetteCatchesBallInsideCupWhileBoxBlocksAtRim) {
  auto makeCup = [](int shapeMode) {
    RigidBodyTold cup;
    cup.present = true;
    cup.half_wide = 1.0;
    cup.half_high = 1.0;
    cup.x = 0.0;
    cup.y = 0.0;
    cup.mass = 0.0;
    cup.shape = shapeMode;
    // Bottom bar [-1, 1] x [-1, -0.7], left wall [-1, -0.7] x [-0.7, 1],
    // right wall [0.7, 1] x [-0.7, 1] -> open cavity x in (-0.7, 0.7), y > -0.7.
    cup.polygons = {
        {{-1.f, -1.f}, {1.f, -1.f}, {1.f, -0.7f}, {-1.f, -0.7f}},
        {{-1.f, -0.7f}, {-0.7f, -0.7f}, {-0.7f, 1.f}, {-1.f, 1.f}},
        {{0.7f, -0.7f}, {1.f, -0.7f}, {1.f, 1.f}, {0.7f, 1.f}},
    };
    return cup;
  };
  RigidBodyTold ball;
  ball.present = true;
  ball.half_wide = 0.25;
  ball.half_high = 0.25;
  ball.x = 0.0;
  ball.y = 2.0;
  ball.mass = 1.0;
  ball.shape = 1;  // sphere radius 0.25

  RigidBodies simSil;
  const std::vector<RigidBodyTold> toldSil = {makeCup(0), ball};
  simSil.begin(toldSil);
  Step(&simSil, toldSil, 180);
  const RigidBodyPlace inCup = Places(simSil, 2)[1];
  // Rests on the inner floor (-0.7 + radius 0.25 = -0.45), well below rim (1.0).
  EXPECT_NEAR(inCup.y, -0.45, 0.06);

  RigidBodies simBox;
  const std::vector<RigidBodyTold> toldBox = {makeCup(3), ball};
  simBox.begin(toldBox);
  Step(&simBox, toldBox, 180);
  const RigidBodyPlace onRim = Places(simBox, 2)[1];
  // Box collider blocks the ball at rim (1.0 + radius 0.25 = 1.25).
  EXPECT_NEAR(onRim.y, 1.25, 0.06);
}

// A circular vector silhouette rolls smoothly down a tilted ramp instead of
// sitting flat like an axis-aligned box.
TEST(RigidBodies, CircularVectorSilhouetteRollsDownRamp) {
  RigidBodyTold ramp;
  ramp.present = true;
  ramp.half_wide = 5.0;
  ramp.half_high = 0.2;
  ramp.x = 0.0;
  ramp.y = 0.0;
  ramp.turn = -0.35;  // tilted downward to the right
  ramp.mass = 0.0;
  ramp.friction = 0.8;

  RigidBodyTold disc;
  disc.present = true;
  disc.half_wide = 0.4;
  disc.half_high = 0.4;
  disc.x = -1.5;
  disc.y = 1.2;
  disc.mass = 1.0;
  disc.friction = 0.8;
  disc.shape = 0;  // auto silhouette
  std::vector<std::pair<float, float>> ring;
  for (int k = 0; k < 16; ++k) {
    const float a = (float)k * (2.f * 3.14159265f / 16.f);
    ring.emplace_back(0.4f * std::cos(a), 0.4f * std::sin(a));
  }
  disc.polygons.push_back(std::move(ring));

  RigidBodies sim;
  const std::vector<RigidBodyTold> told = {ramp, disc};
  sim.begin(told);
  Step(&sim, told, 90);
  const RigidBodyPlace p = Places(sim, 2)[1];
  EXPECT_GT(p.x, -0.5);             // rolled rightward down the ramp
  EXPECT_GT(std::fabs(p.turn), 1.0); // spun significantly while rolling
}

// A kinematic body whose vector silhouette expands live during simulation wakes
// and pushes a resting dynamic body upward without rebuilding the world.
TEST(RigidBodies, LiveDeformingSilhouettePushesRestingBall) {
  auto makePedestal = [](float topY) {
    RigidBodyTold p;
    p.present = true;
    p.half_wide = 2.0;
    p.half_high = std::max(0.5, (double)topY);
    p.x = 0.0;
    p.y = 0.0;
    p.mass = 0.0;
    p.shape = 0;
    p.polygons.push_back(
        {{-2.f, -0.4f}, {2.f, -0.4f}, {2.f, topY}, {-2.f, topY}});
    return p;
  };
  RigidBodyTold ball;
  ball.present = true;
  ball.half_wide = 0.25;
  ball.half_high = 0.25;
  ball.x = 0.0;
  ball.y = 1.0;
  ball.mass = 1.0;
  ball.shape = 1;  // sphere

  RigidBodies sim;
  std::vector<RigidBodyTold> told = {makePedestal(0.4f), ball};
  sim.begin(told);
  // Let ball settle to sleep on pedestal top (y = 0.4 + 0.25 = 0.65).
  Step(&sim, told, 120);
  const double restingY = Places(sim, 2)[1].y;
  EXPECT_NEAR(restingY, 0.65, 0.06);

  // Morph the pedestal's silhouette upward over 30 frames (0.4 -> 1.3).
  for (int f = 1; f <= 30; ++f) {
    told[0] = makePedestal(0.4f + 0.9f * ((float)f / 30.f));
    sim.step(told);
  }
  Step(&sim, told, 60);
  const double liftedY = Places(sim, 2)[1].y;
  EXPECT_GT(liftedY, 1.45);
}

// A kinematic canvas (stationary root at 0,0) whose internal vector polygon
// moves upward (like a p5.js paddle) transfers true MoveKinematic momentum to a
// dynamic ball and reports live velocity & collision impact telemetry.
TEST(RigidBodies, MovingKinematicPolygonLaunchesBallAndReportsImpact) {
  auto makePaddle = [](float cy) {
    RigidBodyTold p;
    p.present = true;
    p.half_wide = 3.0;
    p.half_high = 3.0;
    p.x = 0.0;
    p.y = 0.0;
    p.mass = 0.0;
    p.shape = 0;
    p.polygons.push_back(
        {{-1.5f, cy - 0.15f}, {1.5f, cy - 0.15f}, {1.5f, cy + 0.15f}, {-1.5f, cy + 0.15f}});
    return p;
  };
  RigidBodyTold ball;
  ball.present = true;
  ball.half_wide = 0.25;
  ball.half_high = 0.25;
  ball.x = 0.0;
  ball.y = 0.8;
  ball.mass = 1.0;
  ball.restitution = 0.5;
  ball.shape = 1;

  RigidBodies sim;
  std::vector<RigidBodyTold> told = {makePaddle(0.0f), ball};
  sim.begin(told);
  Step(&sim, told, 60);  // settle onto paddle at y ≈ 0.40

  double peakVy = 0.0, peakImpact = 0.0;
  for (int f = 1; f <= 20; ++f) {
    told[0] = makePaddle(0.0f + 2.4f * ((float)f / 20.f));  // +7.2 m/s upward!
    sim.step(told);
    const auto pl = Places(sim, 2);
    // Kinematic root stays transparently at (0, 0).
    EXPECT_NEAR(pl[0].x, 0.0, 1e-4);
    EXPECT_NEAR(pl[0].y, 0.0, 1e-4);
    peakVy = std::max(peakVy, pl[1].vy);
    peakImpact = std::max(peakImpact, pl[1].impact);
  }
  EXPECT_GT(peakVy, 4.0);
  EXPECT_GT(peakImpact, 1.0);
}

// Per-subshape surface velocity via Jolt ContactListener pushes resting bodies
// horizontally like a conveyor belt without moving the static collider.
TEST(RigidBodies, SubshapeSurfaceVelocityDrivesRestingBox) {
  RigidBodyTold belt;
  belt.present = true;
  belt.half_wide = 4.0;
  belt.half_high = 0.4;
  belt.x = 0.0;
  belt.y = 0.0;
  belt.mass = 0.0;
  belt.friction = 0.9;
  belt.shape = 0;
  belt.polygons.push_back({{-4.f, -0.4f}, {0.f, -0.4f}, {0.f, 0.4f}, {-4.f, 0.4f}});
  belt.polygons.push_back({{0.f, -0.4f}, {4.f, -0.4f}, {4.f, 0.4f}, {0.f, 0.4f}});
  belt.poly_velocities = {{4.0f, 0.0f}, {-4.0f, 0.0f}};

  RigidBodyTold crate = Box(-2.0, 1.0, 1.0);
  crate.friction = 0.9;

  RigidBodies sim;
  std::vector<RigidBodyTold> told = {belt, crate};
  sim.begin(told);
  Step(&sim, told, 60);
  const auto pl = Places(sim, 2);
  // Left belt piece has +4 m/s surface velocity -> carries crate rightward!
  EXPECT_GT(pl[1].x, -1.2);
}

// Switching an off-center polygon body from kinematic to dynamic keeps its
// world position and collider aligned with zero centroid teleport.
TEST(RigidBodies, KinematicToDynamicOffCenterPolygonDoesNotTeleport) {
  RigidBodyTold poly;
  poly.present = true;
  poly.half_wide = 2.0;
  poly.half_high = 2.0;
  poly.x = 0.0;
  poly.y = 1.0;
  poly.mass = 0.0;
  poly.gravity_factor = 0.0;
  poly.shape = 0;
  poly.polygons = {{{2.f, 3.f}, {3.f, 3.f}, {3.f, 4.f}, {2.f, 4.f}}};

  RigidBodies sim;
  std::vector<RigidBodyTold> told = {poly};
  sim.begin(told);
  Step(&sim, told, 5);
  const RigidBodyPlace before = Places(sim, 1)[0];
  EXPECT_NEAR(before.x, 0.0, 1e-4);
  EXPECT_NEAR(before.y, 1.0, 1e-4);

  told[0].mass = 1.0;
  sim.step(told);
  const RigidBodyPlace after = Places(sim, 1)[0];
  EXPECT_NEAR(after.x, before.x, 1e-3);
  EXPECT_NEAR(after.y, before.y, 1e-3);
}

// Snapshot restore recovers restitution/friction and rebuilds deformed shapes.
TEST(RigidBodies, RestorePreservesRestitutionFrictionAndRebuildsShape) {
  RigidBodyTold floor = Floor();
  floor.friction = 0.9;
  floor.restitution = 0.85;
  RigidBodyTold ball = Box(0, 3.0, 1.0);
  ball.shape = 1;
  ball.friction = 0.9;
  ball.restitution = 0.85;

  RigidBodies ref;
  std::vector<RigidBodyTold> base = {floor, ball};
  ref.begin(base);
  Step(&ref, base, 60);

  RigidBodies sim;
  sim.begin(base);
  Step(&sim, base, 10);
  const std::string snap = sim.state();

  // Mutate restitution, friction, and shape before restoring.
  std::vector<RigidBodyTold> mutated = base;
  mutated[0].restitution = 0.0;
  mutated[0].friction = 0.05;
  mutated[1].restitution = 0.0;
  mutated[1].friction = 0.05;
  mutated[1].half_wide = 1.2;
  mutated[1].half_high = 1.2;
  Step(&sim, mutated, 20);

  sim.restore(snap);
  // Omit explicit restitution/friction (NaN) so restored values must drive bounce.
  std::vector<RigidBodyTold> replay = base;
  replay[0].restitution = std::numeric_limits<double>::quiet_NaN();
  replay[0].friction = std::numeric_limits<double>::quiet_NaN();
  replay[1].restitution = std::numeric_limits<double>::quiet_NaN();
  replay[1].friction = std::numeric_limits<double>::quiet_NaN();
  Step(&sim, replay, 50);

  const auto plRef = Places(ref, 2);
  const auto plSim = Places(sim, 2);
  EXPECT_NEAR(plSim[1].y, plRef[1].y, 0.08);
}

// Degenerate leading polygons do not shift poly_velocities onto the wrong piece.
TEST(RigidBodies, DegeneratePolygonDoesNotShiftPolyVelocities) {
  RigidBodyTold belt;
  belt.present = true;
  belt.half_wide = 4.0;
  belt.half_high = 0.4;
  belt.x = 0.0;
  belt.y = 0.0;
  belt.mass = 0.0;
  belt.friction = 0.9;
  belt.shape = 0;
  // Polygon 0 is degenerate (2 points); polygon 1 is the sole surviving piece.
  belt.polygons.push_back({{0.f, 0.f}, {1.f, 0.f}});
  belt.polygons.push_back({{-4.f, -0.4f}, {4.f, -0.4f}, {4.f, 0.4f}, {-4.f, 0.4f}});
  belt.poly_velocities = {{-8.0f, 0.0f}, {4.0f, 0.0f}};

  RigidBodyTold crate = Box(0.0, 1.0, 1.0);
  crate.friction = 0.9;

  RigidBodies sim;
  std::vector<RigidBodyTold> told = {belt, crate};
  sim.begin(told);
  Step(&sim, told, 60);
  const auto pl = Places(sim, 2);
  // Surviving polygon 1 has +4 m/s rightward velocity, not polygon 0's -8 m/s.
  EXPECT_GT(pl[1].x, 0.8);
}

// Releasing a moving kinematic body to dynamic scales its inherited velocity by
// `inherit_vel` and adds optional initial `vel_x`/`vel_y` kick.
TEST(RigidBodies, KinematicToDynamicInheritsVelocityAndKick) {
  auto runRelease = [](double inheritScale, double kickY) {
    RigidBodyTold b = Box(0.0, 2.0, 0.0);  // kinematic
    b.gravity_factor = 0.0;
    b.linear_damping = 0.0;
    b.inherit_vel = inheritScale;
    RigidBodies sim;
    std::vector<RigidBodyTold> told = {b};
    sim.begin(told);
    // Move rightward at +6 m/s for 10 frames while kinematic.
    for (int f = 1; f <= 10; ++f) {
      told[0].x = 0.1 * f;
      sim.step(told);
    }
    // Release to dynamic on frame 11 with optional upward kick.
    told[0].mass = 1.0;
    if (kickY != 0.0) told[0].vel_y = kickY;
    sim.step(told);
    return Places(sim, 1)[0];
  };

  const RigidBodyPlace full = runRelease(1.0, 0.0);
  const RigidBodyPlace half = runRelease(0.5, 0.0);
  const RigidBodyPlace stopped = runRelease(0.0, 3.0);
  EXPECT_NEAR(full.vx, 6.0, 0.35);
  EXPECT_NEAR(half.vx, 3.0, 0.35);
  EXPECT_NEAR(stopped.vx, 0.0, 0.25);
  EXPECT_NEAR(stopped.vy, 3.0, 0.25);
}

TEST(RigidBodies, Dynamic2DTo3DDofUpgradeAndStateRestore) {
  RigidBodyTold b = Box(0, 1.0, 1.0);
  b.gravity_factor = 0.0;
  b.allow_3d = false;
  RigidBodies sim;
  std::vector<RigidBodyTold> told = {b};
  sim.begin(told);
  for (int f = 0; f < 5; ++f) sim.step(told);
  const std::string snap2d = sim.state();

  // Enable 3D mid-simulation and apply a Z impulse + X torque.
  told[0].allow_3d = true;
  told[0].impulse_z = 3.0;
  told[0].torque_x = 5.0;
  sim.step(told);
  told[0].impulse_z = 0.0;
  told[0].torque_x = 0.0;
  for (int f = 0; f < 10; ++f) sim.step(told);
  const RigidBodyPlace p3d = Places(sim, 1)[0];
  EXPECT_GT(p3d.z, 0.2);
  EXPECT_GT(std::fabs(p3d.rot_x), 0.02);

  // Restoring the 2D snapshot restores Plane2D DOFs so Z stays locked at 0.
  sim.restore(snap2d);
  told[0].allow_3d = false;
  told[0].impulse_z = 3.0;
  sim.step(told);
  const RigidBodyPlace p2d = Places(sim, 1)[0];
  EXPECT_NEAR(p2d.z, 0.0, 1e-5);
}

}  // namespace
}  // namespace motolii
