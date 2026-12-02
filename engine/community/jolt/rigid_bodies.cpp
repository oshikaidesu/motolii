#include "community/jolt/rigid_bodies.h"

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
#include <Jolt/Physics/Collision/ObjectLayerPairFilterTable.h>
#include <Jolt/Physics/Collision/Shape/BoxShape.h>
#include <Jolt/Physics/Collision/Shape/CapsuleShape.h>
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
    const std::vector<std::pair<float, float>>& poly, float hd) {
  if (poly.size() < 3) return nullptr;
  float minX = 1e9f, maxX = -1e9f, minY = 1e9f, maxY = -1e9f;
  JPH::Array<JPH::Vec3> pts;
  pts.reserve(poly.size() * 2);
  for (const auto& [x, y] : poly) {
    if (!std::isfinite(x) || !std::isfinite(y)) continue;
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

uint64_t shape_hash(const RigidBodyTold& t) {
  uint64_t h = 14695981039346656037ull;
  const auto mix = [&](uint64_t v) { h = (h ^ v) * 1099511628211ull; };
  const auto mix_f = [&](float v) {
    uint32_t bits = 0;
    const float c = std::isfinite(v) ? (v == 0.f ? 0.f : v) : 0.f;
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
    for (const auto& [x, y] : poly) mix_f(x), mix_f(y);
  }
  return h;
}

JPH::ShapeRefC make_shape(const RigidBodyTold& t) {
  const float hw = std::max(finite_or(t.half_wide, 1e-3f), 1e-3f);
  const float hh = std::max(finite_or(t.half_high, 1e-3f), 1e-3f);
  const float hdRaw = finite_or(t.half_deep, 0.f);
  const float hd =
      t.allow_3d ? std::max(hdRaw > 0.f ? hdRaw : std::min(hw, hh), 1e-3f)
                 : 1.f;
  // Exact concave silhouette (shape==0) or single outer convex hull (shape==4)
  // directly from vector shape / text glyph contours.
  if (!t.polygons.empty() && (t.shape == 0 || t.shape == 4)) {
    if (t.shape == 4) {
      std::vector<std::pair<float, float>> all;
      for (const auto& poly : t.polygons)
        all.insert(all.end(), poly.begin(), poly.end());
      if (JPH::ShapeRefC hull = make_convex_prism(all, hd)) return hull;
    } else {
      JPH::StaticCompoundShapeSettings compound;
      JPH::ShapeRefC single;
      int added = 0;
      for (const auto& poly : t.polygons) {
        if (JPH::ShapeRefC piece = make_convex_prism(poly, hd)) {
          single = piece;
          compound.AddShape(JPH::Vec3::sZero(), JPH::Quat::sIdentity(), piece);
          ++added;
        }
      }
      if (added == 1) return single;
      if (added > 1) {
        auto res = compound.Create();
        if (res.IsValid()) return res.Get();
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
}  // namespace

struct RigidBodies::Own {
  std::unique_ptr<JPH::TempAllocatorImplWithMallocFallback> temp;
  std::unique_ptr<JPH::JobSystemThreadPool> jobs;
  std::unique_ptr<JPH::BroadPhaseLayerInterfaceTable> broad;
  std::unique_ptr<JPH::ObjectLayerPairFilterTable> pairs;
  std::unique_ptr<JPH::ObjectVsBroadPhaseLayerFilterTable> object_broad;
  std::unique_ptr<JPH::PhysicsSystem> system;
  std::vector<JPH::BodyID> ids;
  std::vector<uint8_t> is3d;
  // Whether each body's layer was on at the last step. Kept with the state.
  std::string present;
  std::vector<uint64_t> shapeHashes;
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
}

RigidBodies::~RigidBodies() = default;

void RigidBodies::begin(const std::vector<RigidBodyTold>& told) {
  own->system = std::make_unique<JPH::PhysicsSystem>();
  // 65536 bodies, 65536 body pairs, 65536 contact constraints.
  own->system->Init(65536, 0, 65536, 65536, *own->broad, *own->object_broad,
                    *own->pairs);
  JPH::BodyInterface& bodies = own->system->GetBodyInterface();
  own->ids.clear(), own->is3d.clear(), own->present.clear(),
      own->shapeHashes.clear();
  for (const RigidBodyTold& t : told) {
    JPH::BodyCreationSettings made(
        make_shape(t), at(t), turned(t),
        t.mass > 0 ? JPH::EMotionType::Dynamic : JPH::EMotionType::Kinematic,
        t.present ? kOn : kOff);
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
    own->shapeHashes.push_back(shape_hash(t));
  }
  own->system->OptimizeBroadPhase();
}

void RigidBodies::step(const std::vector<RigidBodyTold>& told) {
  if (!own->system) return;
  JPH::BodyInterface& bodies = own->system->GetBodyInterface();
  const size_t n = std::min({told.size(), own->ids.size(), own->present.size()});
  for (size_t i = 0; i < n; ++i) {
    const RigidBodyTold& t = told[i];
    const JPH::BodyID id = own->ids[i];
    if (id.IsInvalid()) continue;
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
      bodies.SetPositionRotationAndVelocity(id, at(t), turned(t), v0,
                                            JPH::Vec3::sZero());
    }
    const JPH::EMotionType type = t.present && t.mass > 0
                                      ? JPH::EMotionType::Dynamic
                                      : JPH::EMotionType::Kinematic;
    if (bodies.GetMotionType(id) != type)
      bodies.SetMotionType(id, type, JPH::EActivation::Activate);
    if (!t.present) continue;
    const uint64_t sh = shape_hash(t);
    if (i < own->shapeHashes.size() && sh != own->shapeHashes[i]) {
      own->shapeHashes[i] = sh;
      bodies.SetShape(id, make_shape(t), type == JPH::EMotionType::Dynamic,
                      JPH::EActivation::Activate);
      if (type != JPH::EMotionType::Dynamic) {
        for (size_t j = 0; j < n; ++j)
          if (own->present[j] && told[j].mass > 0 && !own->ids[j].IsInvalid())
            bodies.ActivateBody(own->ids[j]);
      }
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
      bodies.MoveKinematic(id, at(t), turned(t), kStep);
      continue;
    }
    const float safeMass = (float)std::clamp(t.mass, 1e-6, 1e20);
    bool massChanged = false;
    {
      JPH::BodyLockWrite lock(own->system->GetBodyLockInterface(), id);
      if (lock.Succeeded()) {
        JPH::MotionProperties* moves = lock.GetBody().GetMotionProperties();
        const float inverse = moves->GetInverseMassUnchecked();
        if (inverse <= 0.f) {
          JPH::MassProperties mp = lock.GetBody().GetShape()->GetMassProperties();
          mp.ScaleToMass(safeMass);
          moves->SetMassProperties(moves->GetAllowedDOFs(), mp);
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
  for (size_t i = 0; i < own->ids.size(); ++i) {
    if (own->ids[i].IsInvalid()) {
      all.push_back({0.0, 0.0, 0.0, 0.0, 0.0, 0.0});
      continue;
    }
    JPH::RVec3 p;
    JPH::Quat q;
    bodies.GetPositionAndRotation(own->ids[i], p, q);
    if (i < own->is3d.size() && own->is3d[i]) {
      const JPH::Vec3 e = q.GetEulerAngles();
      all.push_back({(double)p.GetX(), (double)p.GetY(), (double)p.GetZ(),
                     (double)e.GetZ(), (double)e.GetX(), (double)e.GetY()});
    } else {
      all.push_back({(double)p.GetX(), (double)p.GetY(), 0.0,
                     2.0 * std::atan2((double)q.GetZ(), (double)q.GetW()), 0.0,
                     0.0});
    }
  }
  return all;
}

namespace {
struct SavedBodyMeta {
  uint8_t present = 0;
  uint8_t motionType = 0;
  uint8_t objectLayer = 0;
  uint8_t reserved = 0;
  float mass = 1.f;
  float gravityFactor = 1.f;
  float linearDamping = 0.05f;
  float angularDamping = 0.05f;
};
constexpr char kStateMagic[4] = {'M', 'J', 'S', '2'};
}  // namespace

std::string RigidBodies::state() const {
  if (!own->system) return "";
  JPH::StateRecorderImpl kept;
  own->system->SaveState(kept);
  const std::string joltData = kept.GetData();
  const size_t n = own->ids.size();
  const JPH::BodyInterface& bodies = own->system->GetBodyInterface();
  std::vector<SavedBodyMeta> meta(n);
  for (size_t i = 0; i < n; ++i) {
    SavedBodyMeta& m = meta[i];
    m.present = i < own->present.size() ? (uint8_t)own->present[i] : 0;
    const JPH::BodyID id = own->ids[i];
    if (id.IsInvalid()) continue;
    m.motionType = (uint8_t)bodies.GetMotionType(id);
    m.objectLayer = (uint8_t)bodies.GetObjectLayer(id);
    m.gravityFactor = bodies.GetGravityFactor(id);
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
    const auto* meta = reinterpret_cast<const SavedBodyMeta*>(
        state.data() + sizeof(kStateMagic));
    for (size_t i = 0; i < n; ++i) {
      own->present[i] = (char)meta[i].present;
      const JPH::BodyID id = own->ids[i];
      if (id.IsInvalid()) continue;
      const auto layer = (JPH::ObjectLayer)(meta[i].objectLayer == kOff ? kOff : kOn);
      if (bodies.GetObjectLayer(id) != layer) bodies.SetObjectLayer(id, layer);
      const auto mt = (JPH::EMotionType)meta[i].motionType;
      if (bodies.GetMotionType(id) != mt)
        bodies.SetMotionType(id, mt, JPH::EActivation::DontActivate);
      bodies.SetGravityFactor(id, meta[i].gravityFactor);
      JPH::BodyLockWrite lock(own->system->GetBodyLockInterface(), id);
      if (lock.Succeeded() && lock.GetBody().GetMotionPropertiesUnchecked()) {
        JPH::MotionProperties* mp = lock.GetBody().GetMotionPropertiesUnchecked();
        if (meta[i].mass > 0.f) {
          const float inv = mp->GetInverseMassUnchecked();
          if (inv <= 0.f) {
            JPH::MassProperties props =
                lock.GetBody().GetShape()->GetMassProperties();
            props.ScaleToMass(meta[i].mass);
            mp->SetMassProperties(mp->GetAllowedDOFs(), props);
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
  JPH::StateRecorderImpl kept;
  kept.WriteBytes(state.data() + n, state.size() - n);
  own->system->RestoreState(kept);
}

}  // namespace motolii
