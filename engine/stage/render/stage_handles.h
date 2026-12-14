#ifndef MOTOLII_STAGE_RENDER_STAGE_HANDLES_H_
#define MOTOLII_STAGE_RENDER_STAGE_HANDLES_H_
// Opaque handles, ownership guards, renderable lists, and renderer-neutral
// Stage types.

#include <math/mat4.h>
#include <utils/Entity.h>

#include <cstddef>
#include <cstdint>
#include <type_traits>
#include <utility>
#include <vector>

namespace filament {
class InstanceBuffer;
}  // namespace filament

namespace motolii {

struct Mesh;
struct Stage;

template <typename T>
struct StageOpaquePtr {
  T* ptr = nullptr;
  StageOpaquePtr() = default;
  StageOpaquePtr(T* p) : ptr(p) {}
  StageOpaquePtr(StageOpaquePtr&& o) noexcept
      : ptr(std::exchange(o.ptr, nullptr)) {}
  StageOpaquePtr& operator=(StageOpaquePtr&& o) noexcept {
    ptr = std::exchange(o.ptr, nullptr);
    return *this;
  }
  StageOpaquePtr(const StageOpaquePtr&) = delete;
  StageOpaquePtr& operator=(const StageOpaquePtr&) = delete;
  StageOpaquePtr& operator=(T* p) {
    ptr = p;
    return *this;
  }
  operator T*() const { return ptr; }
  explicit operator bool() const { return ptr != nullptr; }
  bool operator==(std::nullptr_t) const { return ptr == nullptr; }
  bool operator!=(std::nullptr_t) const { return ptr != nullptr; }
  template <typename U,
            std::enable_if_t<std::is_void_v<T> && !std::is_void_v<U>, int> = 0>
  explicit operator U*() const {
    return static_cast<U*>(ptr);
  }
  template <typename U = T, std::enable_if_t<!std::is_void_v<U>, int> = 0>
  U* operator->() const {
    return ptr;
  }
  template <typename U = T, std::enable_if_t<!std::is_void_v<U>, int> = 0>
  U& operator*() const {
    return *ptr;
  }
};

struct StageDropHook {
  using Fn = void (*)(Stage&);
  Fn fn = nullptr;
  StageDropHook() = default;
  StageDropHook(Fn f) : fn(f) {}
  StageDropHook(StageDropHook&& o) noexcept
      : fn(std::exchange(o.fn, nullptr)) {}
  StageDropHook& operator=(StageDropHook&& o) noexcept {
    fn = std::exchange(o.fn, nullptr);
    return *this;
  }
  StageDropHook(const StageDropHook&) = delete;
  StageDropHook& operator=(const StageDropHook&) = delete;
  StageDropHook& operator=(Fn f) {
    fn = f;
    return *this;
  }
  StageDropHook& operator=(std::nullptr_t) {
    fn = nullptr;
    return *this;
  }
  explicit operator bool() const { return fn != nullptr; }
  void operator()(Stage& s) const {
    if (fn) fn(s);
  }
  void reset(Stage& s) {
    if (Fn f = std::exchange(fn, nullptr)) f(s);
  }
};

struct StageOwnedFlag {
  bool active = false;
  StageOwnedFlag() = default;
  StageOwnedFlag(StageOwnedFlag&& o) noexcept
      : active(std::exchange(o.active, false)) {}
  StageOwnedFlag& operator=(StageOwnedFlag&& o) noexcept {
    active = std::exchange(o.active, false);
    return *this;
  }
  StageOwnedFlag(const StageOwnedFlag&) = delete;
  StageOwnedFlag& operator=(const StageOwnedFlag&) = delete;
};

struct StageRenderable {
  utils::Entity thing;
  const Mesh* of;
  int nth;
  filament::math::mat4f place;
  bool matte = false;
  filament::InstanceBuffer* many = nullptr;
  int count = 1;
};

struct StageRenderableList {
  using value_type = StageRenderable;
  using iterator = std::vector<StageRenderable>::iterator;
  using const_iterator = std::vector<StageRenderable>::const_iterator;
  using size_type = size_t;

  std::vector<StageRenderable> items;
  uint64_t eraseGen = 0;

  iterator begin() { return items.begin(); }
  iterator end() { return items.end(); }
  const_iterator begin() const { return items.begin(); }
  const_iterator end() const { return items.end(); }
  size_t size() const { return items.size(); }
  bool empty() const { return items.empty(); }
  StageRenderable& operator[](size_t i) { return items[i]; }
  const StageRenderable& operator[](size_t i) const { return items[i]; }
  StageRenderable& front() { return items.front(); }
  const StageRenderable& front() const { return items.front(); }
  StageRenderable& back() { return items.back(); }
  const StageRenderable& back() const { return items.back(); }
  void reserve(size_t n) { items.reserve(n); }
  void push_back(const StageRenderable& r) { items.push_back(r); }
  void push_back(StageRenderable&& r) { items.push_back(std::move(r)); }
  template <typename... Args>
  StageRenderable& emplace_back(Args&&... args) {
    return items.emplace_back(std::forward<Args>(args)...);
  }
  iterator erase(const_iterator pos) {
    ++eraseGen;
    return items.erase(pos);
  }
  iterator erase(const_iterator first, const_iterator last) {
    ++eraseGen;
    return items.erase(first, last);
  }
  void clear() {
    ++eraseGen;
    items.clear();
  }
};

enum class StageTexFormat : uint8_t {
  Rgba8 = 0,
  Rgba16f = 1,
  Depth32f = 2,
  R8 = 3,
  Rg8 = 4,
  Depth24 = 5
};

enum class StageTexUsage : uint32_t {
  Sampleable = 1u << 0,
  ColorAttachment = 1u << 1,
  DepthAttachment = 1u << 2,
  Uploadable = 1u << 3,
  BlitSrc = 1u << 4,
  BlitDst = 1u << 5,
  GenMipmappable = 1u << 6,
};

struct StageViewport {
  int32_t x = 0, y = 0;
  uint32_t width = 0, height = 0;
};

enum class StageSamplerMode : uint8_t {
  NearestClamp = 0,
  LinearClamp = 1,
  LinearMipClamp = 2,
  LinearRepeat = 3,
  LinearMipRepeat = 4
};
enum class StageLightType : uint8_t { Sun = 0, Spot = 1, Point = 2 };

struct StageLightState {
  StageLightType type = StageLightType::Point;
  filament::math::float3 color{1.f, 1.f, 1.f};
  bool colorLinear = false;
  filament::math::float3 position{0.f, 0.f, 0.f};
  filament::math::float3 direction{0.f, 0.f, -1.f};
  float intensity = 1.f, falloff = 10.f;
  bool castShadows = false;
  float shadowSoftness = 0.f;
  bool contactShadows = false;
  int lightGroup = 0;
  float sunAngularDeg = 1.09f, sunHalo = 10.f, spotConeDeg = 30.f;
};

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_STAGE_HANDLES_H_
