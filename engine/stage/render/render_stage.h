#ifndef MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
#define MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
// Mesh and Stage types, Filament engine lifecycle, and mesh management.
#include <backend/BufferDescriptor.h>
#include <filament/Box.h>
#include <filament/BufferObject.h>
#include <filament/Camera.h>
#include <filament/ColorGrading.h>
#include <filament/Engine.h>
#include <filament/IndexBuffer.h>
#include <filament/IndirectLight.h>
#include <filament/InstanceBuffer.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderTarget.h>
#include <filament/RenderableManager.h>
#include <filament/Renderer.h>
#include <filament/Scene.h>
#include <filament/Skybox.h>
#include <filament/SwapChain.h>
#include <filament/Texture.h>
#include <filament/VertexBuffer.h>
#include <filament/View.h>
#include <filament/Viewport.h>
#include <math/mat4.h>
#include <math/quat.h>
#include <math/vec2.h>
#include <math/vec3.h>
#include <math/vec4.h>
#include <utils/Entity.h>

#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <type_traits>
#include <unordered_map>
#include <utility>
#include <vector>

#include "gpu/angle_host.h"
#include "gpu/dawn_host.h"
#include "gpu/skia_graphite.h"
#include "gpu/dawn_compositor.h"
#include "gpu/dawn_pass.h"
#include "gpu/shared_image.h"

namespace filament::backend {
class Platform;
}

namespace motolii {

struct Canvas2D;

inline constexpr float TAU = 6.2831853f;

struct SketchShape {
  std::vector<filament::math::float3> pos, nrm;
  std::vector<filament::math::float2> uv;
  std::vector<uint32_t> idx, edges;
};
struct SketchTold {
  std::string name, type;
  int count = 1, size = 1;
};
struct SketchPaint {
  filament::Material* material = nullptr;
  std::vector<SketchTold> told;
  int size = 0;
  std::vector<filament::MaterialInstance*> looks;
};
enum MeshUploadFlags : uint32_t {
  kMeshPos = 1u << 0,
  kMeshQuat = 1u << 1,
  kMeshUv = 1u << 2,
  kMeshIdx = 1u << 3,
  kMeshColor = 1u << 4,
  kMeshUv1 = 1u << 5,
  kMeshAll = 0x3Fu,
};

struct Mesh {
  std::vector<filament::math::float3> pos, nrm;
  std::vector<filament::math::float2> uv;
  std::vector<uint32_t> idx;
  std::vector<filament::math::quatf> quat;
  std::vector<filament::math::float4> color;
  std::vector<filament::math::float2> uv1;
  filament::VertexBuffer* vb = nullptr;
  filament::IndexBuffer* ib = nullptr;
  uint32_t vbRoom = 0, ibRoom = 0;
  std::vector<uint32_t> lastEnds;
  // Separate BufferObjects for GPU compute writes (layer_points.cpp).
  bool objects = false;
  filament::BufferObject* object[3] = {nullptr, nullptr, nullptr};
  std::vector<filament::Texture*> ownedTextures;
  uint64_t revision = 0;
};

void sheet_deep(Mesh* m, float deep);
// Copies `bytes` for Filament's async upload thread.
filament::backend::BufferDescriptor copied(const void* from, size_t bytes);

struct Stage;
struct StageFxCache;
struct StageIblPrefilter;

struct StageIblPrefilterDeleter {
  void operator()(StageIblPrefilter* p) const;
};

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
  template <typename U, std::enable_if_t<std::is_void_v<T> &&
                                             !std::is_void_v<U>,
                                         int> = 0>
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

struct Stage {
  Stage() = default;
  Stage(int wide, int high) : w(wide), h(high) {}
  Stage(Stage&&) noexcept = default;
  Stage& operator=(Stage&&) = delete;
  Stage(const Stage&) = delete;
  Stage& operator=(const Stage&) = delete;
  ~Stage();

  void release_caches();

  int w = 0, h = 0;
  std::shared_ptr<DawnHost> dawn;
  std::shared_ptr<AngleHost> angle;
  std::shared_ptr<SkiaGraphiteHost> skia;
  StageOpaquePtr<filament::backend::Platform> filamentPlatform;
  StageOpaquePtr<filament::Engine> engine;
  WGPUDevice dawn_device() const { return dawn ? dawn->device() : nullptr; }
  WGPUInstance dawn_instance() const {
    return dawn ? dawn->instance() : nullptr;
  }
  WGPUQueue dawn_queue() const { return dawn ? dawn->queue() : nullptr; }
  AngleHost* ensure_angle() {
    if (!angle) angle = AngleHost::create();
    return angle.get();
  }
  SkiaGraphiteHost* ensure_skia() {
    if (!skia && dawn) skia = SkiaGraphiteHost::create(*dawn);
    return skia.get();
  }
  filament::Renderer* renderer = nullptr;
  filament::Scene* scene = nullptr;
  filament::View* view = nullptr;
  // Un-post-processed overlay pass (layerMask 0x04) for post_process == 0 layers.
  filament::View* view_overlay = nullptr;
  filament::ColorGrading* overlay_grading = nullptr;
  filament::ColorGrading* view_grading = nullptr;
  bool hasOverlay = false;
  filament::SwapChain* swap = nullptr;
  filament::Camera* camera = nullptr;
  // Project camera (Camera View), distinct from orbital `camera`.
  filament::Camera* film = nullptr;
  utils::Entity filmEntity;
  filament::Camera* god = nullptr;
  utils::Entity godEntity;
  // Scene without glass (layer 2), drawn into `behind` for glass refraction.
  filament::View* view_behind = nullptr;
  filament::Texture* behindDepth = nullptr;
  filament::Texture* behind = nullptr;
  WGPUTexture behindWgpu = nullptr;
  WGPUTexture behindDepthWgpu = nullptr;
  WGPUTexture whiteWgpu = nullptr;
  std::unordered_map<const void*, WGPUTexture> wgpuTextures;
  bool behindRead = false;
  std::vector<std::function<void()>> after;
  bool backdropRead = false;
  // Glass far faces (layer 8), recording face direction (far_side.mat).
  filament::View* view_through = nullptr;
  filament::Texture* through = nullptr;
  filament::Texture* through_depth = nullptr;
  double now = 0.0;
  double duration = 0.0;
  double frames = 0.0;
  bool by_clock = false;
  // Deferred video work run after releasing project lock; null runs immediately.
  std::vector<std::function<void()>>* later = nullptr;
  struct Sound {
    std::string file;
    double from, to, speed, into, on, lasts;
    double gain = 1.0;
    std::vector<float> loud = {};
    std::string audio_fx = "";
  };
  std::map<const void*, std::function<Sound()>> sounding;
  std::map<const void*, std::function<void(double)>> playing;
  struct Renderable {
    utils::Entity thing;
    const Mesh* of;
    int nth;
    filament::math::mat4f place;
    bool matte = false;
    filament::InstanceBuffer* many = nullptr;
    int count = 1;
  };
  // scene == nullptr marks a reusable slot so matte indices stay valid.
  struct Matte {
    filament::Scene* scene;
    filament::View* view;
    filament::Texture* frameTexture;
    bool soft;
    filament::Camera* eye;
    utils::Entity on;
    filament::math::mat4f onPlace;
    utils::Entity eyeOwned;
  };
  std::vector<Matte> mattes;
  struct Cut {
    filament::MaterialInstance* look;
    int slot, matte;
    float use, soft;
  };
  std::vector<Cut> cuts;
  filament::Texture* white = nullptr;
  std::map<std::string, std::pair<filament::IndirectLight*, filament::Texture*>>
      rooms;
  std::map<std::string, filament::Material*> materials;
  std::unique_ptr<DawnPass> place_fsr[2];
  WGPUTexture fsr_mid_wgpu = nullptr;
  uint32_t fsr_mid_w = 0, fsr_mid_h = 0;
  int aePreviewMode = 0;
  std::array<std::unique_ptr<DawnPass>, 3> edge_screens;
  struct EdgeScratch {
    uint32_t w = 0, h = 0;
    WGPUTexture wgpu[3] = {nullptr, nullptr, nullptr};
  } edge_scratch;
  StageOpaquePtr<void> solids;
  StageOpaquePtr<void> solidMaterials;
  StageOpaquePtr<void> solidTextures;
  StageOpaquePtr<void> solidKtx2;
  StageDropHook solidsDrop;
  StageDropHook pointsDrop;
  std::unique_ptr<StageIblPrefilter, StageIblPrefilterDeleter> iblPrefilter;
  struct RenderableList {
    using value_type = Renderable;
    using iterator = std::vector<Renderable>::iterator;
    using const_iterator = std::vector<Renderable>::const_iterator;
    using size_type = size_t;

    std::vector<Renderable> items;
    uint64_t eraseGen = 0;

    iterator begin() { return items.begin(); }
    iterator end() { return items.end(); }
    const_iterator begin() const { return items.begin(); }
    const_iterator end() const { return items.end(); }
    size_t size() const { return items.size(); }
    bool empty() const { return items.empty(); }
    Renderable& operator[](size_t i) { return items[i]; }
    const Renderable& operator[](size_t i) const { return items[i]; }
    Renderable& front() { return items.front(); }
    const Renderable& front() const { return items.front(); }
    Renderable& back() { return items.back(); }
    const Renderable& back() const { return items.back(); }
    void reserve(size_t n) { items.reserve(n); }
    void push_back(const Renderable& r) { items.push_back(r); }
    void push_back(Renderable&& r) { items.push_back(std::move(r)); }
    template <typename... Args>
    Renderable& emplace_back(Args&&... args) {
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
  RenderableList renderables;
  mutable std::unordered_map<const Mesh*, std::vector<size_t>>
      renderablesByMesh;
  mutable uint64_t renderablesByMeshEraseGen = 0;
  mutable size_t renderablesByMeshIndexed = 0;
  struct Scissor {
    filament::MaterialInstance* look = nullptr;
    double box[4] = {0, 0, 0, 0};
  };
  std::vector<Scissor> scissors;
  struct DeskBox {
    bool active = false;
    float corners[8] = {};  // 4 corners (x,y) in composition px
    float pivot[2] = {};
    float top[2] = {};
    float center[2] = {};
    bool rotateHandle = true;
    uint32_t color = 0xFFB3C66B;
  };
  struct DeskCamera {
    float frame[8] = {};        // 4 corners (x,y) in composition px
    bool hasFrame = false;
    float look[2] = {};
    bool hasLook = false;
    float eye[2] = {};          // perspective lens eye in composition px
    float frustumBack[8] = {};  // orthographic back-plane corners
    bool hasEye = false;
    bool ortho = false;
    bool picked = false;
    bool handles = true;
    bool blended = false;
    bool isOutput = false;      // active output Boxcam framed by the rangefinder veil
    bool ghost = false;         // passive reference outline only (non-camera mode)
    float tether[4] = {};       // [anchorX, anchorY, centerX, centerY]
    bool hasTether = false;
  };
  struct {
    uint32_t w = 0, h = 0;
    double x = 0, y = 0, scale = 1, point = 1;
    filament::math::mat4 was, wasCulled;
    bool active = false;
    bool workingView = false;
    bool hideMarks = false;
    bool grid = false, safe = false, pivots = false;
    bool hasCrop = false, hasLasso = false, hasSnapX = false, hasSnapY = false;
    float crop[4] = {0, 0, 0, 0};
    float lasso[4] = {0, 0, 0, 0};
    float snapX = 0, snapY = 0;
    std::string grip;
    std::vector<float> guidesX, guidesY;
    std::vector<float> pivotPts;     // pairs (x, y) in comp px
    std::vector<float> pathPts;      // pairs (x, y) in comp px
    std::vector<float> pathHandles;  // quads (hx, hy, ox, oy) in comp px
    DeskBox picked;
    DeskBox hover;
    DeskBox parentBox;
    DeskBox lockBox;
    DeskBox camHoverBox;
    std::vector<DeskBox> multiBoxes;
    std::vector<DeskCamera> cameras;
  } desk;
  std::function<void()> over;
  std::function<void()> vizOver;
  std::shared_ptr<DawnHost> compositorHost;
  std::unique_ptr<DawnCompositor> compositor;
  OwnedTexture dawnMatteTex;
  uint32_t dawnMatteW = 0, dawnMatteH = 0;
  std::function<bool(WGPUTexture target, uint32_t w, uint32_t h, bool deskMode)>
      dawnCompose;
  std::function<bool(WGPUTexture target, uint32_t w, uint32_t h, bool deskMode)>
      dawnOverlay;
  // Lazily binds Filament-side resources (e.g. video IOSurface textures) only when Filament renders.
  std::map<const void*, std::function<void()>> beforeFilament;
  std::function<bool()> ensureOutRt;
  uint64_t dawnComposeCount = 0;
  std::map<const void*, std::function<void()>> once;
  struct SceneBody {
    int layerId = 0;
    int copy = 0;
    std::string name;
    std::string kind;
    std::string shape;
    float x = 0.f, y = 0.f, z = 0.f;
    float rx = 0.f, ry = 0.f, rz = 0.f;  // radians
    float hx = 0.5f, hy = 0.5f, hz = 0.5f;  // world half-extents
    float vx = 0.f, vy = 0.f, vz = 0.f;
    float impact = 0.f;
    float color[3] = {1.f, 1.f, 1.f};
    float opacity = 1.f;
    float mass = -1.f;  // >= 0 when simulated by Jolt Physics
  };
  std::vector<SceneBody> sceneBodies;
  std::vector<std::function<void()>> before;
  // Runs before FRenderer::beginFrame to bind effect textures/params.
  std::vector<std::function<void()>> aim;
  std::function<void()> vizLastly;
  bool inFilamentFrame = false;
  filament::Texture* drawTarget = nullptr;
  filament::RenderTarget* out = nullptr;
  SharedImage* outShared = nullptr;
  SharedImage* vizOut = nullptr;
  WGPUTexture exportWgpu = nullptr;
  filament::Texture* exportTex = nullptr;
  filament::RenderTarget* exportRt = nullptr;
  // Shared atomic keeps Stage movable across driver/render threads.
  struct BentSync {
    std::atomic<uint64_t> changes{0};
  };
  std::shared_ptr<BentSync> bent = std::make_shared<BentSync>();
  uint64_t frameCount = 0;
  // Edit revision so GPU feedback caches survive timeline scrubbing.
  uint64_t docFeedbackRev = 0;
  bool rollingUp = false;
  std::function<void()> causalRollup;
  StageOpaquePtr<StageFxCache> fxCache;
  StageDropHook fxCacheDrop;
  StageDropHook edgeDrop;
  std::vector<Canvas2D*> continuousVectors;
  void (*continuousRasterize)(Stage&, filament::Scene*, const filament::Camera&,
                              filament::Viewport) = nullptr;
  bool transparentStage = false;
  // 1.f under PBR Neutral so unlit materials invert tone mapping (tone_keep.glsl).
  float toneKeep = 0.f;
  Mesh* backdropMesh = nullptr;
  float backdropHigh = 0.f;
  float backdropAspect = 0.f;
  // Preserves viewer .json overrides against per-frame helpers.
  bool viewerShadowOverride = false;
  bool viewerDofOverride = false;
  StageOwnedFlag owned;
};

void stage_set_tone_keep(Stage& s, float on, bool force = false);
Stage open_stage(int w, int h);
void close_stage(Stage& s);
void stage_render_causal_rollup(Stage& s, int startFrame, int targetFrame,
                                double fps, bool renderStageViz);
void desk_lay(Stage& s, bool on);
void stage_fit_backdrop(Stage& s, filament::Camera* cam);
void apply_scissor(Stage& s, filament::MaterialInstance* look,
                   const double* box, bool desk);
filament::IndirectLight* room_light(Stage& s, const char* ktx, float intensity,
                                    const char* cacheKey = nullptr);
bool room(Stage& s, const char* ktx, float intensity);

struct HdrRoom {
  filament::Texture* skyCube = nullptr;
  filament::Texture* reflections = nullptr;
  filament::Texture* irradiance = nullptr;
  filament::IndirectLight* light = nullptr;
  filament::Skybox* sky = nullptr;
};
struct HdrRoomOptions {
  bool autoExpose = true;
  uint32_t maxHeight = 0;
  bool showSun = false;
};
bool hdr_room(Stage& s, const char* hdrPath, float intensity, HdrRoom* out,
              HdrRoomOptions opts = {});
void hdr_room_off(Stage& s, HdrRoom& r);

filament::Texture* white_point(Stage& s);

inline void stage_register_wgpu(Stage& s, const void* handle,
                                WGPUTexture wgpu) {
  if (handle && wgpu) s.wgpuTextures[handle] = wgpu;
}
inline void stage_unregister_wgpu(Stage& s, const void* handle) {
  if (handle) s.wgpuTextures.erase(handle);
}
inline WGPUTexture stage_wgpu_of(const Stage& s, const void* handle) {
  if (!handle) return nullptr;
  auto it = s.wgpuTextures.find(handle);
  return it != s.wgpuTextures.end() ? it->second : nullptr;
}
inline void stage_run_before_filament(Stage& s) {
  for (const auto& [_, fn] : s.beforeFilament)
    if (fn) fn();
}
filament::Texture* stage_import_texture(
    Stage& s, WGPUTexture wgpu, filament::Texture::InternalFormat fmt,
    filament::Texture::Usage usage);
filament::RenderTarget* stage_make_rt(Stage& s, filament::Texture* color,
                                      filament::Texture* depth = nullptr);
void stage_destroy_texture(Stage& s, filament::Texture*& tex);
void stage_destroy_rt(Stage& s, filament::RenderTarget*& rt);

std::string flat_laid(const char* lay, bool lit = false,
                      const std::string& wear = "");
filament::Material* material(Stage& s, const char* filamat);
Mesh* sketch_mesh();
std::vector<filament::MaterialInstance*> add_parts(
    Stage& s, Mesh* m, const char* filamat,
    std::vector<filament::math::mat4f> places, std::vector<uint32_t> ends,
    uint8_t layer = 1, bool shadows = false, int copies = 1, int order = 4,
    bool together = false);
filament::MaterialInstance* add(
    Stage& s, Mesh* m, const char* filamat,
    std::vector<filament::math::mat4f> places = {filament::math::mat4f{}},
    uint8_t layer = 1, bool shadows = false, int copies = 1, int order = 4,
    bool together = false);
void more_parts(Stage& s, Mesh* m, size_t parts,
                filament::MaterialInstance* look);
inline const std::vector<size_t>& stage_renderables_for(const Stage& s,
                                                        const Mesh* m) {
  static const std::vector<size_t> kEmpty;
  if (!m) return kEmpty;
  if (s.renderables.eraseGen != s.renderablesByMeshEraseGen ||
      s.renderables.size() < s.renderablesByMeshIndexed) {
    s.renderablesByMesh.clear();
    for (size_t i = 0; i < s.renderables.size(); ++i)
      s.renderablesByMesh[s.renderables[i].of].push_back(i);
    s.renderablesByMeshEraseGen = s.renderables.eraseGen;
    s.renderablesByMeshIndexed = s.renderables.size();
  } else if (s.renderablesByMeshIndexed < s.renderables.size()) {
    for (size_t i = s.renderablesByMeshIndexed; i < s.renderables.size(); ++i)
      s.renderablesByMesh[s.renderables[i].of].push_back(i);
    s.renderablesByMeshIndexed = s.renderables.size();
  }
  const auto it = s.renderablesByMesh.find(m);
  return it != s.renderablesByMesh.end() ? it->second : kEmpty;
}

void reshape(Stage& s, Mesh* m, const std::vector<uint32_t>& ends,
             uint32_t flags = kMeshAll);
void destroy_mesh_gpu(Stage& s, Mesh* m);
std::pair<filament::math::float3, filament::math::float3> pos_bounds(
    const std::vector<filament::math::float3>& pos);

enum class StageSamplerMode : uint8_t {
  NearestClamp = 0,
  LinearClamp = 1,
  LinearMipClamp = 2,
  LinearRepeat = 3,
  LinearMipRepeat = 4,
};
struct StageViewport {
  int32_t x = 0, y = 0;
  uint32_t width = 0, height = 0;
};
enum class StageLightType : uint8_t { Sun = 0, Spot = 1, Point = 2 };
struct StageLightState {
  StageLightType type = StageLightType::Point;
  filament::math::float3 color{1.f, 1.f, 1.f};
  bool colorLinear = false;
  filament::math::float3 position{0.f, 0.f, 0.f};
  filament::math::float3 direction{0.f, 0.f, -1.f};
  float intensity = 1.f;
  float falloff = 10.f;
  bool castShadows = false;
  float shadowSoftness = 0.f;
  bool contactShadows = false;
  int lightGroup = 0;
  float sunAngularDeg = 1.09f;
  float sunHalo = 10.f;
  float spotConeDeg = 30.f;
};
void stage_bind_texture(filament::MaterialInstance* look, const char* name,
                        filament::Texture* tex,
                        StageSamplerMode mode = StageSamplerMode::NearestClamp);
void stage_bind_texture_wrap(filament::MaterialInstance* look, const char* name,
                             filament::Texture* tex, bool linear, int wrapS,
                             int wrapT);
StageViewport stage_view_viewport(const filament::View* v);
void stage_set_view_viewport(filament::View* v, StageViewport vp);
void stage_copy_view_viewport(filament::View* dst, const filament::View* src);
bool stage_view_translucent(const filament::View* v);
void stage_set_view_translucent(filament::View* v, bool translucent);
void stage_set_dynamic_resolution(Stage& s, float scale);
void stage_init_default_view(Stage& s, int wide, int high);
void stage_flush_and_wait(Stage& s);
bool stage_apply_color_grading(Stage& s, const std::string& toneName,
                               const std::vector<std::string>& viewerJson);
void stage_apply_view_options(Stage& s,
                              const std::vector<std::string>& viewerJson);
filament::ColorGrading* stage_build_linear_grading(
    Stage& s, const std::string& toneName,
    const std::vector<std::string>& viewerJson, bool hasJsonGrade);
void stage_apply_view_json(filament::View* view,
                           const std::vector<std::string>& viewerJson,
                           bool* shadowOverride = nullptr,
                           bool* dofOverride = nullptr);
utils::Entity stage_create_light(Stage& s, const StageLightState& st);
void stage_update_light(Stage& s, utils::Entity e, const StageLightState& st);
void stage_sync_scene_lights(Stage& s, filament::Scene* dst,
                             filament::IndirectLight* ownIbl, bool shareLights);
void stage_copy_scene_lights(Stage& s, filament::Scene* into);
filament::Skybox* stage_create_ktx_skybox(Stage& s, const uint8_t* data,
                                          uint32_t size, float intensity,
                                          bool showSun);
void stage_set_scene_skybox(Stage& s, filament::Skybox* sky);
float stage_indirect_light_intensity(const Stage& s);
void stage_set_indirect_light_params(Stage& s, float intensity,
                                     float rotateRad);
void stage_set_backdrop_order(Stage& s, const Mesh* bm);
void stage_entity_set_transform(Stage& s, utils::Entity e,
                                const filament::math::mat4f& place);
filament::math::mat4f stage_entity_world_transform(Stage& s, utils::Entity e);
void stage_entity_for_each_material(
    Stage& s, utils::Entity e,
    const std::function<void(filament::MaterialInstance*)>& fn);
void stage_entity_set_material_at(Stage& s, utils::Entity e, size_t prim,
                                  filament::MaterialInstance* mi);
filament::MaterialInstance* stage_entity_material_at(Stage& s, utils::Entity e,
                                                     size_t prim);
void stage_entity_set_shadows(Stage& s, utils::Entity e, bool cast,
                              bool receive);
void stage_entity_set_layer_mask(Stage& s, utils::Entity e, uint8_t select,
                                 uint8_t values);
void stage_entity_set_blend_order(Stage& s, utils::Entity e, size_t prim,
                                  uint16_t order);
void stage_entity_set_global_blend_order(Stage& s, utils::Entity e, size_t prim,
                                         bool enable);
void stage_render_continuous_vectors(Stage& s, filament::Scene* sc,
                                     const filament::Camera& cam,
                                     const filament::View* view);
void stage_destroy_entity(Stage& s, utils::Entity e);
void stage_destroy_material_instance(Stage& s, filament::MaterialInstance* mi);

}  // namespace motolii

#include "stage/render/render_facade.h"

#endif  // MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
