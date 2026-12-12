#include "community/jolt/rigid_bodies.h"

#include "base/hash.h"

// clang-format off
#include <Jolt/Jolt.h>
// clang-format on
#include <Jolt/Core/Factory.h>
#include <Jolt/Core/JobSystemThreadPool.h>
#include <Jolt/Core/TempAllocator.h>
#include <Jolt/Physics/Body/BodyCreationSettings.h>
#include <Jolt/Physics/Body/BodyInterface.h>
#include <Jolt/Physics/Body/BodyLock.h>
#include <Jolt/Physics/Collision/BroadPhase/BroadPhaseLayerInterfaceTable.h>
#include <Jolt/Physics/Collision/BroadPhase/ObjectVsBroadPhaseLayerFilterTable.h>
#include <Jolt/Physics/Collision/ContactListener.h>
#include <Jolt/Physics/Collision/ObjectLayerPairFilterTable.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/Collision/Shape/CapsuleShape.h>
#include <Jolt/Physics/Collision/Shape/CompoundShape.h>
#include <Jolt/Physics/Collision/Shape/ConvexHullShape.h>
#include <Jolt/Physics/Collision/Shape/RotatedTranslatedShape.h>
#include <Jolt/Physics/Collision/Shape/SphereShape.h>
#include <Jolt/Physics/Collision/Shape/StaticCompoundShape.h>
#include <Jolt/Physics/PhysicsSystem.h>
#include <Jolt/Physics/StateRecorderImpl.h>
#include <Jolt/RegisterTypes.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <thread>

namespace motolii {

namespace {
// The two kinds of body Jolt is told of (its object layers): one that touches
// the others of its kind, and one whose layer is not on, which touches
// nothing.
constexpr JPH::ObjectLayer kOn = 0, kOff = 1;
constexpr float kStep = 1.f / 60.f;

float finite_or(double v, float fallback = 0.f) {
  return std::isfinite(v) ? (float)v : fallback;
}
JPH::Quat turned(const RigidBodyTold& t) {
  if (!t.allow_3d)
    return JPH::Quat::sRotation(JPH::Vec3::sAxisZ(), finite_or(t.turn));
  return JPH::Quat::sRotation(JPH::Vec3::sAxisZ(), finite_or(t.turn)) *
         JPH::Quat::sRotation(JPH::Vec3::sAxisY(), finite_or(t.rot_y)) *
         JPH::Quat::sRotation(JPH::Vec3::sAxisX(), finite_or(t.rot_x));
}
JPH::RVec3 at(const RigidBodyTold& t) {
  return JPH::RVec3(finite_or(t.x), finite_or(t.y),
                    t.allow_3d ? finite_or(t.z) : 0.f);
}
JPH::ShapeRefC make_convex_prism(
    const std::vector<std::pair<float, float>>& poly, float hd, float cx = 0.f,
    float cy = 0.f) {
  if (poly.size() < 3) return nullptr;
  float minX = 1e9f, maxX = -1e9f, minY = 1e9f, maxY = -1e9f;
  JPH::Array<JPH::Vec3> pts;
  pts.reserve(poly.size() * 2);
  for (const auto& [rx, ry] : poly) {
    if (!std::isfinite(rx) || !std::isfinite(ry)) continue;
    const float x = rx - cx, y = ry - cy;
    minX = std::min(minX, x), maxX = std::max(maxX, x);
    minY = std::min(minY, y), maxY = std::max(maxY, y);
    pts.push_back(JPH::Vec3(x, y, -hd));
    pts.push_back(JPH::Vec3(x, y, hd));
  }
  const float span = std::min({maxX - minX, maxY - minY, 2.f * hd});
  if (pts.size() < 6 || span < 1e-4f) return nullptr;
  const float radius = std::min(0.008f, span * 0.15f);
  JPH::ConvexHullShapeSettings settings(pts, radius);
  auto res = settings.Create();
  return res.IsValid() ? res.Get() : nullptr;
}

// For kinematic polygon bodies (e.g. moving p5.js vectors or OpenCV contours
// inside a stationary canvas), compute the polygon set's centroid so Jolt's
// native MoveKinematic tracks internal vector translation with true linear
// velocity and avoids rebuilding shapes on pure translation.
std::pair<float, float> kinematic_poly_centroid(const RigidBodyTold& t) {
  if (t.mass > 0 || t.polygons.empty() || (t.shape != 0 && t.shape != 4))
    return {0.f, 0.f};
  double sx = 0.0, sy = 0.0;
  size_t count = 0;
  for (const auto& poly : t.polygons) {
    for (const auto& [x, y] : poly) {
      if (!std::isfinite(x) || !std::isfinite(y)) continue;
      sx += x, sy += y, ++count;
    }
  }
  if (!count) return {0.f, 0.f};
  return {(float)(sx / (double)count), (float)(sy / (double)count)};
}

JPH::RVec3 body_target_pos(const RigidBodyTold& t, float cx, float cy) {
  if (cx == 0.f && cy == 0.f) return at(t);
  return at(t) + JPH::RVec3(turned(t) * JPH::Vec3(cx, cy, 0.f));
}

uint64_t shape_hash(const RigidBodyTold& t, float cx = 0.f, float cy = 0.f) {
  uint64_t h = kFnv1aOffset;
  const auto mix = [&](uint64_t v) { fnv1a64_mix_u64(h, v); };
  const auto mix_f = [&](float v) {
    uint32_t bits = 0;
    // Quantize to 0.25mm so sub-pixel centroid drift does not churn shapes.
    const float q = std::isfinite(v) ? std::round(v * 4000.f) / 4000.f : 0.f;
    const float c = (q == 0.f ? 0.f : q);
    std::memcpy(&bits, &c, sizeof bits);
    mix(bits);
  };
  mix((uint64_t)(uint32_t)t.shape);
  mix(t.allow_3d ? 1u : 0u);
  mix_f(finite_or(t.half_wide));
  mix_f(finite_or(t.half_high));
  mix_f(finite_or(t.half_deep));
  mix_f(finite_or(t.middle_x));
  mix_f(finite_or(t.middle_y));
  mix((uint64_t)t.polygons.size());
  for (const auto& poly : t.polygons) {
    mix((uint64_t)poly.size());
    for (const auto& [x, y] : poly) mix_f(x - cx), mix_f(y - cy);
  }
  return h;
}

JPH::ShapeRefC make_shape(const RigidBodyTold& t, float cx = 0.f,
                          float cy = 0.f,
                          std::vector<size_t>* keptPolys = nullptr) {
  if (keptPolys) keptPolys->clear();
  const float hw = std::max(finite_or(t.half_wide, 1e-3f), 1e-3f);
  const float hh = std::max(finite_or(t.half_high, 1e-3f), 1e-3f);
  const float hdRaw = finite_or(t.half_deep, 0.f);
  const float hd =
      t.allow_3d ? std::max(hdRaw > 0.f ? hdRaw : std::min(hw, hh), 1e-3f)
                 : 1.f;
  // Exact concave silhouette (shape==0) or single outer convex hull (shape==4)
  // directly from vector shape / p5.js sketch / OpenCV / text glyph contours.
  if (!t.polygons.empty() && (t.shape == 0 || t.shape == 4)) {
    if (t.shape == 4) {
      std::vector<std::pair<float, float>> all;
      for (const auto& poly : t.polygons)
        all.insert(all.end(), poly.begin(), poly.end());
      if (JPH::ShapeRefC hull = make_convex_prism(all, hd, cx, cy)) return hull;
    } else {
      JPH::StaticCompoundShapeSettings compound;
      JPH::ShapeRefC single;
      std::vector<size_t> kept;
      kept.reserve(t.polygons.size());
      for (size_t pi = 0; pi < t.polygons.size(); ++pi) {
        if (JPH::ShapeRefC piece =
                make_convex_prism(t.polygons[pi], hd, cx, cy)) {
          single = piece;
          compound.AddShape(JPH::Vec3::sZero(), JPH::Quat::sIdentity(), piece);
          kept.push_back(pi);
        }
      }
      if (kept.size() == 1) {
        if (keptPolys) *keptPolys = std::move(kept);
        return single;
      }
      if (kept.size() > 1) {
        auto res = compound.Create();
        if (res.IsValid()) {
          if (keptPolys) *keptPolys = std::move(kept);
          return res.Get();
        }
      }
    }
  }
  JPH::Shape* base = nullptr;
  JPH::Quat rot = JPH::Quat::sIdentity();
  if (t.shape == 1) {
    base = new JPH::SphereShape(std::max({hw, hh, 1e-3f}));
  } else if (t.shape == 2) {
    const float r = std::max(std::min(hw, hh), 1e-3f);
    if (hw > hh) {
      const float cyl = std::max(hw - r, 1e-3f);
      base = new JPH::CapsuleShape(cyl, r);
      rot = JPH::Quat::sRotation(JPH::Vec3::sAxisZ(), 0.5f * JPH::JPH_PI);
    } else {
      const float cyl = std::max(hh - r, 1e-3f);
      base = new JPH::CapsuleShape(cyl, r);
    }
  } else {
    base = new JPH::BoxShape(JPH::Vec3(hw, hh, hd));
  }
  return new JPH::RotatedTranslatedShape(
      JPH::Vec3(finite_or(t.middle_x), finite_or(t.middle_y), 0.f), rot, base);
}

// Compresses poly_velocities to match surviving subshape indices after
// degenerate polygons are skipped by make_shape.
std::vector<std::pair<float, float>> filter_poly_velocities(
    const std::vector<std::pair<float, float>>& vels,
    const std::vector<size_t>& keptPolys) {
  if (vels.empty() || keptPolys.empty()) return {};
  std::vector<std::pair<float, float>> out;
  out.reserve(keptPolys.size());
  for (size_t idx : keptPolys) {
    out.push_back(idx < vels.size() ? vels[idx]
                                    : std::pair<float, float>{0.f, 0.f});
  }
  return out;
}
}  // namespace

struct BodyContactStat {
  float impact = 0.f;
  float contactX = 0.f;
  float contactY = 0.f;
  bool hasContact = false;
};

// Thread-safe Jolt ContactListener (strictly read-only on bodies, zero locking
// BodyInterface calls):
// 1. Applies per-body / per-subshape surface velocity via Jolt's official
//    ContactSettings::mRelativeLinearSurfaceVelocity.
// 2. Records peak per-step collision impact speed & contact world coordinates.
class MotoliiContactListener final : public JPH::ContactListener {
 public:
  std::vector<JPH::Vec3> surfaceVels;
  std::vector<std::vector<std::pair<float, float>>> polyVels;
  std::mutex statMu;
  std::vector<BodyContactStat> stats;

  void reset_step(size_t count) {
    std::lock_guard<std::mutex> lock(statMu);
    stats.assign(count, BodyContactStat{});
  }

  JPH::Vec3 surface_vel_of(const JPH::Body& body,
                           const JPH::SubShapeID& subId) const {
    const size_t idx = (size_t)body.GetUserData();
    JPH::Vec3 v = idx < surfaceVels.size() ? surfaceVels[idx] : JPH::Vec3::sZero();
    if (idx < polyVels.size() && !polyVels[idx].empty()) {
      const JPH::Shape* sh = body.GetShape();
      if (sh && sh->GetType() == JPH::EShapeType::Compound) {
        JPH::SubShapeID rem;
        const uint32_t sub =
            static_cast<const JPH::CompoundShape*>(sh)->GetSubShapeIndexFromID(
                subId, rem);
        if (sub < polyVels[idx].size()) {
          const auto& pv = polyVels[idx][sub];
          v += body.GetRotation() * JPH::Vec3(pv.first, pv.second, 0.f);
        }
      } else if (polyVels[idx].size() == 1) {
        const auto& pv = polyVels[idx][0];
        v += body.GetRotation() * JPH::Vec3(pv.first, pv.second, 0.f);
      }
    }
    return v;
  }

  void handle_contact(const JPH::Body& b1, const JPH::Body& b2,
                      const JPH::ContactManifold& manifold,
                      JPH::ContactSettings& ioSettings) {
    const JPH::Vec3 sv1 = surface_vel_of(b1, manifold.mSubShapeID1);
    const JPH::Vec3 sv2 = surface_vel_of(b2, manifold.mSubShapeID2);
    const JPH::Vec3 relSurf = sv2 - sv1;
    if (relSurf.LengthSq() > 1e-8f) {
      ioSettings.mRelativeLinearSurfaceVelocity = relSurf;
    }

    const JPH::RVec3 cp = manifold.mRelativeContactPointsOn1.empty()
                              ? manifold.mBaseOffset
                              : manifold.GetWorldSpaceContactPointOn1(0);
    const JPH::Vec3 v1 = b1.GetPointVelocity(cp) + sv1;
    const JPH::Vec3 v2 = b2.GetPointVelocity(cp) + sv2;
    const float approach =
        std::fabs((v2 - v1).Dot(manifold.mWorldSpaceNormal));
    const float cx = (float)cp.GetX();
    const float cy = (float)cp.GetY();
    const size_t i1 = (size_t)b1.GetUserData();
    const size_t i2 = (size_t)b2.GetUserData();
    std::lock_guard<std::mutex> lock(statMu);
    // Deterministic tie-breaking keeps contact telemetry invariant across worker threads.
    auto bump = [&](size_t idx) {
      if (idx >= stats.size()) return;
      BodyContactStat& best = stats[idx];
      if (!best.hasContact || approach > best.impact ||
          (approach == best.impact &&
           (cx < best.contactX ||
            (cx == best.contactX && cy < best.contactY)))) {
        best.hasContact = true;
        best.impact = approach;
        best.contactX = cx;
        best.contactY = cy;
      }
    };
    bump(i1);
    bump(i2);
  }

  void OnContactAdded(const JPH::Body& b1, const JPH::Body& b2,
                      const JPH::ContactManifold& manifold,
                      JPH::ContactSettings& ioSettings) override {
    handle_contact(b1, b2, manifold, ioSettings);
  }

  void OnContactPersisted(const JPH::Body& b1, const JPH::Body& b2,
                          const JPH::ContactManifold& manifold,
                          JPH::ContactSettings& ioSettings) override {
    handle_contact(b1, b2, manifold, ioSettings);
  }
};

struct RigidBodies::Own {
  std::unique_ptr<JPH::TempAllocatorImplWithMallocFallback> temp;
  std::unique_ptr<JPH::JobSystemThreadPool> jobs;
  std::unique_ptr<JPH::BroadPhaseLayerInterfaceTable> broad;
  std::unique_ptr<JPH::ObjectLayerPairFilterTable> pairs;
  std::unique_ptr<JPH::ObjectVsBroadPhaseLayerFilterTable> object_broad;
  std::unique_ptr<MotoliiContactListener> contactListener;
  std::unique_ptr<JPH::PhysicsSystem> system;
  std::vector<JPH::BodyID> ids;
  std::vector<uint8_t> is3d;
  // Whether each body's layer was on at the last step. Kept with the state.
  std::string present;
  std::vector<uint64_t> shapeHashes;
  std::vector<uint8_t> shapeValid;
  // Surviving input polygon indices per body matching Jolt's subshape order.
  std::vector<std::vector<size_t>> keptPolys;
  // Body-local centroid shift applied to kinematic polygon bodies so
  // MoveKinematic tracks internal vector motion transparently.
  std::vector<std::pair<float, float>> centroids;
};

RigidBodies::RigidBodies() : own(new Own) {
  static std::once_flag once;
  std::call_once(once, [] {
    // The library and this file must have been compiled with the same Jolt
    // switches (deps/jolt.sh); Jolt's own check.
    if (!JPH::VerifyJoltVersionID()) std::abort();
    JPH::RegisterDefaultAllocator();
    JPH::Factory::sInstance = new JPH::Factory();
    JPH::RegisterTypes();
  });
  // 16 MB fast arena with automatic malloc fallback for large body counts.
  own->temp = std::make_unique<JPH::TempAllocatorImplWithMallocFallback>(
      16 * 1024 * 1024);
  const int workers =
      std::max(1, (int)std::thread::hardware_concurrency() - 1);
  own->jobs = std::make_unique<JPH::JobSystemThreadPool>(
      JPH::cMaxPhysicsJobs, JPH::cMaxPhysicsBarriers, workers);
  own->broad = std::make_unique<JPH::BroadPhaseLayerInterfaceTable>(2, 2);
  own->broad->MapObjectToBroadPhaseLayer(kOn, JPH::BroadPhaseLayer(0));
  own->broad->MapObjectToBroadPhaseLayer(kOff, JPH::BroadPhaseLayer(1));
  own->pairs = std::make_unique<JPH::ObjectLayerPairFilterTable>(2);
  own->pairs->EnableCollision(kOn, kOn);
  own->object_broad = std::make_unique<JPH::ObjectVsBroadPhaseLayerFilterTable>(
      *own->broad, 2, *own->pairs, 2);
  own->contactListener = std::make_unique<MotoliiContactListener>();
}

RigidBodies::~RigidBodies() = default;

void RigidBodies::begin(const std::vector<RigidBodyTold>& told) {
  own->system = std::make_unique<JPH::PhysicsSystem>();
  // 65536 bodies, 65536 body pairs, 65536 contact constraints.
  own->system->Init(65536, 0, 65536, 65536, *own->broad, *own->object_broad,
                    *own->pairs);
  own->system->SetContactListener(own->contactListener.get());
  JPH::BodyInterface& bodies = own->system->GetBodyInterface();
  own->ids.clear(), own->is3d.clear(), own->present.clear(),
      own->shapeHashes.clear(), own->shapeValid.clear(), own->keptPolys.clear(),
      own->centroids.clear();
  own->contactListener->surfaceVels.assign(told.size(), JPH::Vec3::sZero());
  own->contactListener->polyVels.assign(told.size(), {});
  own->contactListener->reset_step(told.size());
  for (size_t i = 0; i < told.size(); ++i) {
    const RigidBodyTold& t = told[i];
    const auto [cx, cy] = kinematic_poly_centroid(t);
    std::vector<size_t> kept;
    JPH::BodyCreationSettings made(
        make_shape(t, cx, cy, &kept), body_target_pos(t, cx, cy), turned(t),
        t.mass > 0 ? JPH::EMotionType::Dynamic : JPH::EMotionType::Kinematic,
        t.present ? kOn : kOff);
    made.mUserData = (uint64_t)i;
    made.mAllowedDOFs =
        t.allow_3d ? JPH::EAllowedDOFs::All : JPH::EAllowedDOFs::Plane2D;
    made.mOverrideMassProperties =
        JPH::EOverrideMassProperties::CalculateInertia;
    made.mMassPropertiesOverride.mMass =
        std::isfinite(t.mass) && t.mass > 0
            ? (float)std::clamp(t.mass, 1e-6, 1e20)
            : 1.f;
    if (std::isfinite(t.gravity_factor))
      made.mGravityFactor = (float)t.gravity_factor;
    if (std::isfinite(t.restitution))
      made.mRestitution = std::max(0.f, (float)t.restitution);
    if (std::isfinite(t.friction))
      made.mFriction = std::max(0.f, (float)t.friction);
    if (std::isfinite(t.linear_damping))
      made.mLinearDamping = std::max(0.f, (float)t.linear_damping);
    if (std::isfinite(t.angular_damping))
      made.mAngularDamping = std::max(0.f, (float)t.angular_damping);
    if (std::isfinite(t.vel_x) || std::isfinite(t.vel_y) ||
        std::isfinite(t.vel_z))
      made.mLinearVelocity = JPH::Vec3(
          std::isfinite(t.vel_x) ? (float)t.vel_x : 0.f,
          std::isfinite(t.vel_y) ? (float)t.vel_y : 0.f,
          t.allow_3d && std::isfinite(t.vel_z) ? (float)t.vel_z : 0.f);
    own->ids.push_back(
        bodies.CreateAndAddBody(made, JPH::EActivation::Activate));
    own->is3d.push_back(t.allow_3d ? 1 : 0);
    own->present.push_back(t.present ? 1 : 0);
    own->shapeHashes.push_back(shape_hash(t, cx, cy));
    own->shapeValid.push_back(1);
    own->keptPolys.push_back(std::move(kept));
    own->centroids.emplace_back(cx, cy);
    own->contactListener->surfaceVels[i] =
        JPH::Vec3(finite_or(t.surface_vx), finite_or(t.surface_vy),
                  t.allow_3d ? finite_or(t.surface_vz) : 0.f);
    own->contactListener->polyVels[i] =
        filter_poly_velocities(t.poly_velocities, own->keptPolys[i]);
  }
  own->system->OptimizeBroadPhase();
}

void RigidBodies::step(const std::vector<RigidBodyTold>& told) {
  if (!own->system) return;
  JPH::BodyInterface& bodies = own->system->GetBodyInterface();
  const size_t n = std::min({told.size(), own->ids.size(), own->present.size()});
  own->contactListener->surfaceVels.assign(own->ids.size(), JPH::Vec3::sZero());
  own->contactListener->polyVels.assign(own->ids.size(), {});
  own->contactListener->reset_step(own->ids.size());
  for (size_t i = 0; i < n; ++i) {
    const RigidBodyTold& t = told[i];
    const JPH::BodyID id = own->ids[i];
    if (id.IsInvalid()) continue;
    own->contactListener->surfaceVels[i] =
        JPH::Vec3(finite_or(t.surface_vx), finite_or(t.surface_vy),
                  t.allow_3d ? finite_or(t.surface_vz) : 0.f);
    const auto [cx, cy] = kinematic_poly_centroid(t);
    const bool was = own->present[i] != 0;
    own->present[i] = t.present ? 1 : 0;
    if (bodies.GetObjectLayer(id) != (t.present ? kOn : kOff))
      bodies.SetObjectLayer(id, t.present ? kOn : kOff);
    // A body whose layer is not on, or has just come on, is put where it is
    // told, with its initial velocity if supplied.
    if (!t.present || !was) {
      const JPH::Vec3 v0 =
          t.present && (std::isfinite(t.vel_x) || std::isfinite(t.vel_y) ||
                        std::isfinite(t.vel_z))
              ? JPH::Vec3(
                    std::isfinite(t.vel_x) ? (float)t.vel_x : 0.f,
                    std::isfinite(t.vel_y) ? (float)t.vel_y : 0.f,
                    t.allow_3d && std::isfinite(t.vel_z) ? (float)t.vel_z : 0.f)
              : JPH::Vec3::sZero();
      bodies.SetPositionRotationAndVelocity(id, body_target_pos(t, cx, cy),
                                            turned(t), v0, JPH::Vec3::sZero());
      if (i < own->centroids.size()) own->centroids[i] = {cx, cy};
    }
    const JPH::EMotionType prevType = bodies.GetMotionType(id);
    const JPH::EMotionType type = t.present && t.mass > 0
                                      ? JPH::EMotionType::Dynamic
                                      : JPH::EMotionType::Kinematic;
    const bool becameDynamic =
        was && prevType == JPH::EMotionType::Kinematic &&
        type == JPH::EMotionType::Dynamic;
    if (prevType != type)
      bodies.SetMotionType(id, type, JPH::EActivation::Activate);
    if (!t.present) continue;
    const uint64_t sh = shape_hash(t, cx, cy);
    const std::pair<float, float> oldC =
        i < own->centroids.size() ? own->centroids[i]
                                  : std::pair<float, float>{0.f, 0.f};
    const bool centroidChanged = (cx != oldC.first || cy != oldC.second);
    const bool shapeStale = i < own->shapeValid.size() && !own->shapeValid[i];
    const bool needShape =
        shapeStale ||
        (i < own->shapeHashes.size() && sh != own->shapeHashes[i]) ||
        (type == JPH::EMotionType::Dynamic && centroidChanged);
    if (needShape) {
      if (i < own->shapeHashes.size()) own->shapeHashes[i] = sh;
      if (i < own->shapeValid.size()) own->shapeValid[i] = 1;
      std::vector<size_t> kept;
      bodies.SetShape(id, make_shape(t, cx, cy, &kept),
                      type == JPH::EMotionType::Dynamic,
                      JPH::EActivation::Activate);
      if (i < own->keptPolys.size()) own->keptPolys[i] = std::move(kept);
      if (centroidChanged) {
        if (i < own->centroids.size()) own->centroids[i] = {cx, cy};
        // Keep world-space collider aligned with visual geometry across centroid shifts.
        JPH::RVec3 p;
        JPH::Quat q;
        bodies.GetPositionAndRotation(id, p, q);
        bodies.SetPosition(
            id,
            p + JPH::RVec3(q * JPH::Vec3(cx - oldC.first, cy - oldC.second, 0.f)),
            JPH::EActivation::Activate);
      }
      if (type != JPH::EMotionType::Dynamic) {
        for (size_t j = 0; j < n; ++j)
          if (own->present[j] && told[j].mass > 0 && !own->ids[j].IsInvalid())
            bodies.ActivateBody(own->ids[j]);
      }
    }
    if (i < own->keptPolys.size()) {
      own->contactListener->polyVels[i] =
          filter_poly_velocities(t.poly_velocities, own->keptPolys[i]);
    }
    if (std::isfinite(t.gravity_factor)) {
      const float gf = (float)t.gravity_factor;
      if (std::fabs(bodies.GetGravityFactor(id) - gf) > 1e-6f) {
        bodies.SetGravityFactor(id, gf);
        if (type == JPH::EMotionType::Dynamic) bodies.ActivateBody(id);
      }
    }
    if (std::isfinite(t.restitution))
      bodies.SetRestitution(id, std::max(0.f, (float)t.restitution));
    if (std::isfinite(t.friction))
      bodies.SetFriction(id, std::max(0.f, (float)t.friction));
    if (!std::isfinite(t.mass) || t.mass <= 0) {
      if (i < own->is3d.size()) own->is3d[i] = t.allow_3d ? 1 : 0;
      if (i < own->centroids.size()) own->centroids[i] = {cx, cy};
      bodies.MoveKinematic(id, body_target_pos(t, cx, cy), turned(t), kStep);
      continue;
    }
    if (i < own->is3d.size()) own->is3d[i] = t.allow_3d ? 1 : 0;
    const float safeMass = (float)std::clamp(t.mass, 1e-6, 1e20);
    bool massChanged = false;
    {
      JPH::BodyLockWrite lock(own->system->GetBodyLockInterface(), id);
      if (lock.Succeeded()) {
        JPH::MotionProperties* moves = lock.GetBody().GetMotionProperties();
        const JPH::EAllowedDOFs wantDofs =
            t.allow_3d ? JPH::EAllowedDOFs::All : JPH::EAllowedDOFs::Plane2D;
        const float inverse = moves->GetInverseMassUnchecked();
        if (inverse <= 0.f || moves->GetAllowedDOFs() != wantDofs) {
          JPH::MassProperties mp = lock.GetBody().GetShape()->GetMassProperties();
          mp.ScaleToMass(safeMass);
          moves->SetMassProperties(wantDofs, mp);
          massChanged = true;
        } else if (std::fabs(1.f / inverse - safeMass) > 1e-6f * safeMass) {
          moves->ScaleToMass(safeMass);
          massChanged = true;
        }
        if (std::isfinite(t.linear_damping))
          moves->SetLinearDamping(std::max(0.f, (float)t.linear_damping));
        if (std::isfinite(t.angular_damping))
          moves->SetAngularDamping(std::max(0.f, (float)t.angular_damping));
      }
    }
    if (massChanged) bodies.ActivateBody(id);
    if (becameDynamic) {
      const float scale = std::isfinite(t.inherit_vel) ? (float)t.inherit_vel : 1.f;
      JPH::Vec3 lv = bodies.GetLinearVelocity(id) * scale;
      JPH::Vec3 av = bodies.GetAngularVelocity(id) * scale;
      if (std::isfinite(t.vel_x)) lv.SetX(lv.GetX() + (float)t.vel_x);
      if (std::isfinite(t.vel_y)) lv.SetY(lv.GetY() + (float)t.vel_y);
      if (t.allow_3d && std::isfinite(t.vel_z))
        lv.SetZ(lv.GetZ() + (float)t.vel_z);
      bodies.SetLinearAndAngularVelocity(id, lv, av);
    }
    const auto finite_f = [](double v) {
      return std::isfinite(v) ? (float)v : 0.f;
    };
    const float fx = finite_f(t.force_x), fy = finite_f(t.force_y),
                fz = t.allow_3d ? finite_f(t.force_z) : 0.f;
    if (fx != 0.f || fy != 0.f || fz != 0.f)
      bodies.AddForce(id, JPH::Vec3(fx, fy, fz));
    const float ix = finite_f(t.impulse_x), iy = finite_f(t.impulse_y),
                iz = t.allow_3d ? finite_f(t.impulse_z) : 0.f;
    if (ix != 0.f || iy != 0.f || iz != 0.f)
      bodies.AddImpulse(id, JPH::Vec3(ix, iy, iz));
    const float tx = t.allow_3d ? finite_f(t.torque_x) : 0.f,
                ty = t.allow_3d ? finite_f(t.torque_y) : 0.f,
                tz = finite_f(t.torque_z);
    if (tx != 0.f || ty != 0.f || tz != 0.f)
      bodies.AddTorque(id, JPH::Vec3(tx, ty, tz));
  }
  // One collision step in a step of 1/60 s, as HelloWorld.cpp.
  own->system->Update(kStep, 1, own->temp.get(), own->jobs.get());
}

std::vector<RigidBodyPlace> RigidBodies::places() const {
  std::vector<RigidBodyPlace> all;
  if (!own->system) return all;
  const JPH::BodyInterface& bodies = own->system->GetBodyInterface();
  std::vector<BodyContactStat> statsCopy;
  if (own->contactListener) {
    std::lock_guard<std::mutex> lock(own->contactListener->statMu);
    statsCopy = own->contactListener->stats;
  }
  for (size_t i = 0; i < own->ids.size(); ++i) {
    if (own->ids[i].IsInvalid()) {
      all.push_back({});
      continue;
    }
    JPH::RVec3 p;
    JPH::Quat q;
    bodies.GetPositionAndRotation(own->ids[i], p, q);
    if (i < own->centroids.size()) {
      const auto [cx, cy] = own->centroids[i];
      if (cx != 0.f || cy != 0.f) p -= JPH::RVec3(q * JPH::Vec3(cx, cy, 0.f));
    }
    const JPH::Vec3 lv = bodies.GetLinearVelocity(own->ids[i]);
    const JPH::Vec3 av = bodies.GetAngularVelocity(own->ids[i]);
    const BodyContactStat st =
        i < statsCopy.size() ? statsCopy[i] : BodyContactStat{};
    RigidBodyPlace out;
    out.x = (double)p.GetX();
    out.y = (double)p.GetY();
    out.vx = (double)lv.GetX();
    out.vy = (double)lv.GetY();
    out.omega = (double)av.GetZ();
    out.impact = (double)st.impact;
    out.contact_x = (double)st.contactX;
    out.contact_y = (double)st.contactY;
    if (i < own->is3d.size() && own->is3d[i]) {
      const JPH::Vec3 e = q.GetEulerAngles();
      out.z = (double)p.GetZ();
      out.vz = (double)lv.GetZ();
      out.turn = (double)e.GetZ();
      out.rot_x = (double)e.GetX();
      out.rot_y = (double)e.GetY();
    } else {
      out.turn = 2.0 * std::atan2((double)q.GetZ(), (double)q.GetW());
    }
    all.push_back(out);
  }
  return all;
}

namespace {
struct SavedBodyMeta {
  uint8_t present = 0;
  uint8_t is3d = 0;
  uint8_t motionType = 0;
  uint8_t objectLayer = 0;
  uint8_t hasContact = 0;
  float mass = 1.f;
  float gravityFactor = 1.f;
  float restitution = 0.f;
  float friction = 0.2f;
  float linearDamping = 0.05f;
  float angularDamping = 0.05f;
  float centroidX = 0.f;
  float centroidY = 0.f;
  float impact = 0.f;
  float contactX = 0.f;
  float contactY = 0.f;
  uint64_t shapeHash = 0;
};
constexpr char kStateMagic[4] = {'M', 'J', 'S', '5'};
}  // namespace

std::string RigidBodies::state() const {
  if (!own->system) return "";
  JPH::StateRecorderImpl kept;
  own->system->SaveState(kept);
  const std::string joltData = kept.GetData();
  const size_t n = own->ids.size();
  const JPH::BodyInterface& bodies = own->system->GetBodyInterface();
  std::vector<BodyContactStat> statsCopy;
  if (own->contactListener) {
    std::lock_guard<std::mutex> lock(own->contactListener->statMu);
    statsCopy = own->contactListener->stats;
  }
  std::vector<SavedBodyMeta> meta(n);
  for (size_t i = 0; i < n; ++i) {
    SavedBodyMeta& m = meta[i];
    m.present = i < own->present.size() ? (uint8_t)own->present[i] : 0;
    m.is3d = i < own->is3d.size() ? own->is3d[i] : 0;
    if (i < own->centroids.size()) {
      m.centroidX = own->centroids[i].first;
      m.centroidY = own->centroids[i].second;
    }
    if (i < own->shapeHashes.size()) m.shapeHash = own->shapeHashes[i];
    if (i < statsCopy.size()) {
      m.hasContact = statsCopy[i].hasContact ? 1 : 0;
      m.impact = statsCopy[i].impact;
      m.contactX = statsCopy[i].contactX;
      m.contactY = statsCopy[i].contactY;
    }
    const JPH::BodyID id = own->ids[i];
    if (id.IsInvalid()) continue;
    m.motionType = (uint8_t)bodies.GetMotionType(id);
    m.objectLayer = (uint8_t)bodies.GetObjectLayer(id);
    m.gravityFactor = bodies.GetGravityFactor(id);
    m.restitution = bodies.GetRestitution(id);
    m.friction = bodies.GetFriction(id);
    JPH::BodyLockRead lock(own->system->GetBodyLockInterface(), id);
    if (lock.Succeeded() && lock.GetBody().GetMotionPropertiesUnchecked()) {
      const JPH::MotionProperties* mp = lock.GetBody().GetMotionPropertiesUnchecked();
      const float inv = mp->GetInverseMassUnchecked();
      m.mass = inv > 0.f ? (1.f / inv) : 0.f;
      m.linearDamping = mp->GetLinearDamping();
      m.angularDamping = mp->GetAngularDamping();
    }
  }
  std::string out;
  out.reserve(sizeof(kStateMagic) + n * sizeof(SavedBodyMeta) + joltData.size());
  out.append(kStateMagic, sizeof(kStateMagic));
  if (n > 0)
    out.append(reinterpret_cast<const char*>(meta.data()),
               n * sizeof(SavedBodyMeta));
  out.append(joltData);
  return out;
}

void RigidBodies::restore(const std::string& state) {
  const size_t n = own->ids.size();
  if (!own->system) return;
  const size_t headerBytes = sizeof(kStateMagic) + n * sizeof(SavedBodyMeta);
  if (state.size() >= headerBytes &&
      std::memcmp(state.data(), kStateMagic, sizeof(kStateMagic)) == 0) {
    JPH::BodyInterface& bodies = own->system->GetBodyInterface();
    own->present.resize(n);
    own->is3d.resize(n, 0);
    own->centroids.resize(n, {0.f, 0.f});
    own->shapeHashes.resize(n, 0);
    own->shapeValid.resize(n, 0);
    const auto* meta = reinterpret_cast<const SavedBodyMeta*>(
        state.data() + sizeof(kStateMagic));
    if (own->contactListener) {
      std::lock_guard<std::mutex> lock(own->contactListener->statMu);
      own->contactListener->stats.assign(n, BodyContactStat{});
      for (size_t i = 0; i < n; ++i) {
        own->contactListener->stats[i] = {meta[i].impact, meta[i].contactX,
                                          meta[i].contactY,
                                          meta[i].hasContact != 0};
      }
    }
    for (size_t i = 0; i < n; ++i) {
      own->present[i] = (char)meta[i].present;
      own->is3d[i] = meta[i].is3d;
      own->centroids[i] = {meta[i].centroidX, meta[i].centroidY};
      // Invalidate cached shape whenever the live body deformed since the snapshot.
      if (own->shapeHashes[i] != meta[i].shapeHash) own->shapeValid[i] = 0;
      const JPH::BodyID id = own->ids[i];
      if (id.IsInvalid()) continue;
      const auto layer = (JPH::ObjectLayer)(meta[i].objectLayer == kOff ? kOff : kOn);
      if (bodies.GetObjectLayer(id) != layer) bodies.SetObjectLayer(id, layer);
      const auto mt = (JPH::EMotionType)meta[i].motionType;
      if (bodies.GetMotionType(id) != mt)
        bodies.SetMotionType(id, mt, JPH::EActivation::DontActivate);
      bodies.SetGravityFactor(id, meta[i].gravityFactor);
      bodies.SetRestitution(id, meta[i].restitution);
      bodies.SetFriction(id, meta[i].friction);
      JPH::BodyLockWrite lock(own->system->GetBodyLockInterface(), id);
      if (lock.Succeeded() && lock.GetBody().GetMotionPropertiesUnchecked()) {
        JPH::MotionProperties* mp = lock.GetBody().GetMotionPropertiesUnchecked();
        const JPH::EAllowedDOFs wantDofs =
            meta[i].is3d ? JPH::EAllowedDOFs::All : JPH::EAllowedDOFs::Plane2D;
        if (meta[i].mass > 0.f) {
          const float inv = mp->GetInverseMassUnchecked();
          if (inv <= 0.f || mp->GetAllowedDOFs() != wantDofs) {
            JPH::MassProperties props =
                lock.GetBody().GetShape()->GetMassProperties();
            props.ScaleToMass(meta[i].mass);
            mp->SetMassProperties(wantDofs, props);
          } else {
            mp->ScaleToMass(meta[i].mass);
          }
        }
        mp->SetLinearDamping(meta[i].linearDamping);
        mp->SetAngularDamping(meta[i].angularDamping);
      }
    }
    JPH::StateRecorderImpl kept;
    kept.WriteBytes(state.data() + headerBytes, state.size() - headerBytes);
    own->system->RestoreState(kept);
    return;
  }
  if (state.size() < n) return;
  own->present = state.substr(0, n);
  own->shapeValid.assign(n, 0);
  JPH::StateRecorderImpl kept;
  kept.WriteBytes(state.data() + n, state.size() - n);
  own->system->RestoreState(kept);
}

}  // namespace motolii
