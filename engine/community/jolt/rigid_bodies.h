#ifndef MOTOLII_COMMUNITY_JOLT_RIGID_BODIES_H_
#define MOTOLII_COMMUNITY_JOLT_RIGID_BODIES_H_

// Rigid bodies moved by Jolt Physics (third_party/physics/JoltPhysics, MIT) as
// it is: falling, touching, resting and piling up are Jolt's. This adapter
// only tells Jolt, before each step of 1/60 s, what every body was given
// (a force, a mass, where its layer puts it), and reads back where each body
// is. The bodies are boxes that move in one plane, as Jolt's own
// TwoDFunnelTest sample sets them up (EAllowedDOFs::Plane2D).
//
// Lengths are metres, angles radians, masses kilograms and forces newtons:
// Jolt works in SI units (Docs/Architecture.md, "Big Worlds").

#include <limits>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace motolii {

// What one body is told before a step. The names after the box are Jolt's
// own: BodyCreationSettings' mMassPropertiesOverride.mMass, mGravityFactor,
// mRestitution and mFriction, and BodyInterface::AddForce. A value that is
// NaN was not said and stays as Jolt has it.
struct RigidBodyTold {
  // False while the body's layer is not on: it touches nothing, and when it
  // comes back it starts from where it is told, at rest.
  bool present = false;
  // Half extents (metres) and local center offset before rotation.
  double half_wide = 0, half_high = 0, half_deep = 0, middle_x = 0,
         middle_y = 0;
  // World position (metres) and Euler XYZ angles (radians; `turn` is Z).
  double x = 0, y = 0, z = 0, turn = 0, rot_x = 0, rot_y = 0;
  double mass = 0;
  double gravity_factor = std::numeric_limits<double>::quiet_NaN(),
         restitution = std::numeric_limits<double>::quiet_NaN(),
         friction = std::numeric_limits<double>::quiet_NaN();
  double linear_damping = std::numeric_limits<double>::quiet_NaN(),
         angular_damping = std::numeric_limits<double>::quiet_NaN();
  double force_x = 0, force_y = 0, force_z = 0;
  double impulse_x = 0, impulse_y = 0, impulse_z = 0;
  double torque_x = 0, torque_y = 0, torque_z = 0;
  double vel_x = std::numeric_limits<double>::quiet_NaN(),
         vel_y = std::numeric_limits<double>::quiet_NaN(),
         vel_z = std::numeric_limits<double>::quiet_NaN();
  // Velocity scale inherited on Kinematic -> Dynamic release (NaN = 1.0).
  double inherit_vel = std::numeric_limits<double>::quiet_NaN();
  int shape = 0;  // 0=auto(silhouette if polygons else box), 1=sphere, 2=capsule, 3=box, 4=hull
  bool allow_3d = false;
  // Optional convex 2D silhouette polygons (metres, body-local, Y up) from
  // vector shapes, p5.js sketches, OpenCV contours, or text glyphs; used when
  // shape==0 (concave compound) or 4 (single outer convex hull).
  std::vector<std::vector<std::pair<float, float>>> polygons;
  // Optional world-space surface velocity (m/s) applied via Jolt's official
  // ContactSettings::mRelativeLinearSurfaceVelocity (e.g. conveyor belts or
  // independently moving sub-shapes inside a kinematic canvas).
  double surface_vx = 0, surface_vy = 0, surface_vz = 0;
  // Optional per-polygon residual surface velocity (m/s, body-local XY) keyed
  // to `polygons[i]` when multiple shapes move independently inside one canvas.
  std::vector<std::pair<float, float>> poly_velocities;
};

// Where a body's own point is, its Euler XYZ rotation (radians; `turn`=Z),
// plus live post-step physics telemetry (velocities and peak contact impact).
struct RigidBodyPlace {
  double x = 0, y = 0, z = 0, turn = 0, rot_x = 0, rot_y = 0;
  double vx = 0, vy = 0, vz = 0, omega = 0;
  double impact = 0, contact_x = 0, contact_y = 0;
};

// One Jolt PhysicsSystem and the bodies in it.
class RigidBodies {
 public:
  RigidBodies();
  ~RigidBodies();
  // Makes the bodies anew, each where it is told. Nothing has moved yet.
  void begin(const std::vector<RigidBodyTold>& told);
  // Tells every body, in the order of begin(), then steps 1/60 s.
  void step(const std::vector<RigidBodyTold>& told);
  std::vector<RigidBodyPlace> places() const;
  // Everything a later step depends on (PhysicsSystem::SaveState), and back.
  // After restore(state()) the steps that follow give the same result.
  std::string state() const;
  void restore(const std::string& state);

 private:
  struct Own;
  std::unique_ptr<Own> own;
};

}  // namespace motolii

#endif  // MOTOLII_COMMUNITY_JOLT_RIGID_BODIES_H_
