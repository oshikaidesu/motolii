#ifndef MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
#define MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
// Mesh and Stage types, Filament engine lifecycle, and mesh management.
#include <backend/BufferDescriptor.h>
#include <filament/BufferObject.h>
#include <filament/Camera.h>
#include <filament/ColorGrading.h>
#include <filament/Engine.h>
#include <filament/IndexBuffer.h>
#include <filament/InstanceBuffer.h>
#include <filament/Material.h>
#include <filament/MaterialInstance.h>
#include <filament/RenderTarget.h>
#include <filament/RenderableManager.h>
#include <filament/Renderer.h>
#include <filament/Scene.h>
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
#include "gpu/dawn_pass.h"
#include "gpu/shared_image.h"

namespace motolii {

struct Canvas2D;

inline constexpr float TAU = 6.2831853f;

// A shape that a p5.js sketch draws, in the form the sketch has it. See
// document/evaluate/sketch.h.
struct SketchShape {
  std::vector<filament::math::float3> pos, nrm;
  std::vector<filament::math::float2> uv;
  std::vector<uint32_t> idx, edges;
};
// A value that the sketch passes to its shader(), identified by name.
struct SketchTold {
  std::string name, type;
  int count = 1, size = 1;
};
// The material made for a sketch's shader, the values it takes, and its
// material instances.
struct SketchPaint {
  filament::Material* material = nullptr;
  std::vector<SketchTold> told;
  int size = 0;
  std::vector<filament::MaterialInstance*> looks;
};
// Bitmask selecting which GPU buffers `reshape()` re-uploads.
enum MeshUploadFlags : uint32_t {
  kMeshPos = 1u << 0,
  kMeshQuat = 1u << 1,
  kMeshUv = 1u << 2,
  kMeshIdx = 1u << 3,
  kMeshColor = 1u << 4,
  kMeshUv1 = 1u << 5,
  kMeshAll = 0x3Fu,
};

// The points and triangles of one mesh, and the GPU buffers they were last
// uploaded to.
struct Mesh {
  std::vector<filament::math::float3> pos, nrm;
  std::vector<filament::math::float2> uv;
  std::vector<uint32_t> idx;
  std::vector<filament::math::quatf> quat;
  // Per-point colours for sketch.mat. Most meshes have none.
  std::vector<filament::math::float4> color;
  // A second set of texture coordinates, where each point reads its image.
  std::vector<filament::math::float2> uv1;
  // The buffers as last put in the scene. See add_parts and reshape.
  filament::VertexBuffer* vb = nullptr;
  filament::IndexBuffer* ib = nullptr;
  // How many points and indices the buffers hold. The buffers are written again
  // in place while the mesh fits.
  uint32_t vbRoom = 0, ibRoom = 0;
  // Last primitive index ends bound via setGeometryAt so unchanged reshape()
  // calls can skip re-binding renderable geometry ranges.
  std::vector<uint32_t> lastEnds;
  // True when the points, tangents and texture coordinates each have a buffer
  // object of their own (`object`), so that a compute shader can write the
  // points on the GPU; see layer_points.cpp. Such a mesh has no colours.
  bool objects = false;
  filament::BufferObject* object[3] = {nullptr, nullptr, nullptr};
  // GPU textures owned exclusively by this mesh (e.g. point cloud splat/order
  // tables) and destroyed with its GPU buffers in destroy_mesh_gpu().
  std::vector<filament::Texture*> ownedTextures;
  // Incremented on reshape() so GPU deformers re-upload source attributes only
  // when the base mesh actually changes.
  uint64_t revision = 0;
};

// Gives a sheet depth for volumetric/extruded sampling (deep.glsl).
void sheet_deep(Mesh* m, float deep);
// Copies `bytes` for Filament's async upload thread.
filament::backend::BufferDescriptor copied(const void* from, size_t bytes);

// The state of one Filament engine and the stage it draws: scene, views,
// cameras, helper images, and the entities put on it.
struct Stage;
struct StageFxCache;
struct StageIblPrefilter;

struct StageIblPrefilterDeleter {
  void operator()(StageIblPrefilter* p) const;
};

// Move-nulling pointer slot preserving pointer syntax for subsystem caches.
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

// Move-nulling teardown hook; clears fn before invoking to prevent double-drop.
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

// Move-nulling ownership flag so ~Stage() auto-closes live stages safely.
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
  filament::Engine* engine = nullptr;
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
  // Post-processing-free overlay pass (`layerMask == 0x04`) composited over
  // `view` for foreground 2D layers with `post_process == 0`.
  filament::View* view_overlay = nullptr;
  filament::ColorGrading* overlay_grading = nullptr;
  // Owned ColorGrading currently attached to `view` (destroyed when replaced).
  filament::ColorGrading* view_grading = nullptr;
  bool hasOverlay = false;
  filament::SwapChain* swap = nullptr;
  filament::Camera* camera = nullptr;
  // The project's camera (Camera View). Separate from `camera` (the working
  // orbital camera). 2D layers follow it; mattes are taken through it.
  filament::Camera* film = nullptr;
  // Owns `film`; also the parent for 2D layers in the scene graph.
  utils::Entity filmEntity;
  // The free camera, once it has been requested.
  filament::Camera* god = nullptr;
  utils::Entity godEntity;
  // Scene without glass (layer 2), drawn into `behind` for glass refraction.
  filament::View* view_behind = nullptr;
  // Depth of `behind` (see doc_layers_read).
  filament::Texture* behindDepth = nullptr;
  filament::Texture* behind = nullptr;
  WGPUTexture behindWgpu = nullptr;
  WGPUTexture behindDepthWgpu = nullptr;
  WGPUTexture whiteWgpu = nullptr;
  // Maps Dawn-backed Filament Texture*/RenderTarget* handles to their
  // underlying WGPUTexture so DawnPass executes without Filament DriverApi.
  std::unordered_map<const void*, WGPUTexture> wgpuTextures;
  // Whether anything reads `behind`. Until then it is not drawn.
  bool behindRead = false;
  // Run once per frame after drawing (e.g. restore material instances).
  std::vector<std::function<void()>> after;
  // Whether a layer effect reads `behind`. Causes it to be drawn before
  // effects.
  bool backdropRead = false;
  // Glass far faces (layer 8), recording face direction (far_side.mat).
  filament::View* view_through = nullptr;
  filament::Texture* through = nullptr;
  // Far-face depth; thick_glass.mat measures glass thickness with it.
  filament::Texture* through_depth = nullptr;
  // The stage's time and total composition duration in seconds.
  double now = 0.0;
  double duration = 0.0;
  // Project frame rate. 0 = continuous.
  double frames = 0.0;
  // True: real-time playback. False: frame-accurate stepping.
  bool by_clock = false;
  // Deferred video work, run once the project lock is released (motolii.mm).
  // Null = execute immediately.
  std::vector<std::function<void()>>* later = nullptr;
  // A layer's own sound.
  // file: the audio file.
  // from, to: the part of the file used, in seconds of the file.
  // speed: how fast it plays.
  // into: how far into that part the sound is when it starts.
  // on: the stage time in seconds when it starts.
  // lasts: how long it plays in seconds. A negative value means to the end.
  // gain: volume factor. 1 leaves the volume of the file unchanged.
  // loud: keyframed loudness, one value for each 1/30 s from the start.
  struct Sound {
    std::string file;
    double from, to, speed, into, on, lasts;
    double gain = 1.0;
    std::vector<float> loud = {};
    std::string audio_fx = "";
  };
  // Active sounds by layer. Queried during export.
  std::map<const void*, std::function<Sound()>> sounding;
  // Auto-advancing callbacks (videos, images), keyed by layer.
  std::map<const void*, std::function<void(double)>> playing;
  // One entity on the stage. matte: lives in its own scene for matte rendering.
  // many: Filament instancing buffer (move updates all at once).
  struct Renderable {
    utils::Entity thing;
    const Mesh* of;
    int nth;
    filament::math::mat4f place;
    bool matte = false;
    filament::InstanceBuffer* many = nullptr;
    int count = 1;
  };
  // A matte with its own scene/view/camera. scene == null means the slot is
  // free (release_matte keeps it so indices stay valid). eyeOwned: null when
  // using the shared camera.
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
  // The mattes, drawn before everything else. Null-scene slots are reusable.
  std::vector<Matte> mattes;
  // Matte→material binding. use: 1 inside, -1 outside. soft: blur level.
  struct Cut {
    filament::MaterialInstance* look;
    int slot, matte;
    float use, soft;
  };
  // All matte bindings. Camera matrices set before each frame.
  std::vector<Cut> cuts;
  // A white point: the matte of a layer that nothing cuts.
  filament::Texture* white = nullptr;
  // Per-stage cached KTX room IBL resources keyed by ktx path (owned by Engine).
  std::map<std::string, std::pair<filament::IndirectLight*, filament::Texture*>>
      rooms;
  // Materials made once per stage engine.
  std::map<std::string, filament::Material*> materials;
  // screen_upscale's AMD FSR 1.0 shaders (0 = EASU, 1 = RCAS) and mid target.
  std::unique_ptr<DawnPass> place_fsr[2];
  WGPUTexture fsr_mid_wgpu = nullptr;
  uint32_t fsr_mid_w = 0, fsr_mid_h = 0;
  // Interactive preview resolution policy for native AE plugins (0 = Auto FSR,
  // 1 = Full, 2 = Half FSR). Exports (desk.w == 0) always render full res.
  int aePreviewMode = 0;
  // canvas_edge's three processing passes: seeds, flood, length, plus the
  // scratch ping-pong textures used by live edge_compute().
  std::array<std::unique_ptr<DawnPass>, 3> edge_screens;
  struct EdgeScratch {
    uint32_t w = 0, h = 0;
    WGPUTexture wgpu[3] = {nullptr, nullptr, nullptr};
    filament::Texture* outTex = nullptr;
  } edge_scratch;
  // glTF asset/material/texture loaders (gltf_model.h).
  StageOpaquePtr<void> solids;
  StageOpaquePtr<void> solidMaterials;
  StageOpaquePtr<void> solidTextures;
  StageOpaquePtr<void> solidKtx2;
  StageDropHook solidsDrop;
  // Drops per-Engine points compute programs cached in layer_points.cpp.
  StageDropHook pointsDrop;
  // Cached per-Engine IBL prefilter context + filters (RAII-owned).
  std::unique_ptr<StageIblPrefilter, StageIblPrefilterDeleter> iblPrefilter;
  // Tracks erase/clear mutations so `renderablesByMesh` stays in sync across
  // all callers without requiring every erase site to update the map manually.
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
  // All entities on stage. `move` repositions them.
  RenderableList renderables;
  // O(1) Mesh* -> indices into `renderables`, lazily synced on erase/clear and
  // incrementally extended on push_back.
  mutable std::unordered_map<const Mesh*, std::vector<size_t>>
      renderablesByMesh;
  mutable uint64_t renderablesByMeshEraseGen = 0;
  mutable size_t renderablesByMeshIndexed = 0;
  // Active scissor rects (in composition pixels from top-left) per material so
  // desk_lay can transform them into the preview panel viewport and back.
  struct Scissor {
    filament::MaterialInstance* look = nullptr;
    double box[4] = {0, 0, 0, 0};
  };
  std::vector<Scissor> scissors;
  // Preview panel state: viewport (w/h/x/y/scale/point) and same-frame Skia
  // gizmo geometry so GPU frames and selection/camera chrome never diverge.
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
  // Optional Filament depth pre-pass inside beginFrame/endFrame, set only when
  // a stage effect requires depth (nullptr otherwise).
  std::function<void()> over;
  // Viz Compositor post-process pass (Dawn/ANGLE over SharedImages), executed
  // outside Filament's beginFrame/endFrame after zero-stall submit sync.
  std::function<void()> vizOver;
  // One-shot pre-frame work, keyed by owner (e.g. edge distance,
  // canvas_edge.h).
  std::map<const void*, std::function<void()>> once;
  // Per-layer effect passes (layer_fx.h), drawn before the main view.
  // Live per-frame scene & physics snapshot populated by doc_evaluate() for
  // external GPU/CV workers that declare NEEDS_SCENE = true (Three.js TSL,
  // WebGPU, ANGLE WebGL2, Python OpenCV).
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
  // Run before each frame to set effect images and material parameters
  // (must precede FRenderer::beginFrame).
  std::vector<std::function<void()>> aim;
  // Run last in Viz Compositor phase (Dawn/SharedImage placement to desk).
  std::function<void()> vizLastly;
  // True while inside Filament's beginFrame()..endFrame().
  bool inFilamentFrame = false;
  // Render target texture. Null = screen.
  filament::Texture* drawTarget = nullptr;
  // Final Filament output. Null = screen.
  filament::RenderTarget* out = nullptr;
  // Final SharedImage output for Viz Compositor (Live buffer or null for export).
  SharedImage* outShared = nullptr;
  // SharedImage produced by `vizOver` for desk placement or direct readback.
  SharedImage* vizOut = nullptr;
  // Lazily allocated Dawn-backed RGBA8 target for headless `draw(s, &pic)`.
  WGPUTexture exportWgpu = nullptr;
  filament::Texture* exportTex = nullptr;
  filament::RenderTarget* exportRt = nullptr;
  // Incremented when a bent outline moves.
  // Shared atomics keep Stage movable while eliminating driver↔render races.
  struct BentSync {
    std::atomic<uint64_t> changes{0};
  };
  std::shared_ptr<BentSync> bent = std::make_shared<BentSync>();
  // Incremented each time `begins(s)` starts a rendered frame; used by shared
  // GPU effect caches and transient render-target pools.
  uint64_t frameCount = 0;
  // Differential document edit revision updated by doc_evaluate() so temporal
  // GPU feedback caches survive timeline scrubbing (O(1) GPU blit) and only
  // invalidate when the document or scripts actually change.
  uint64_t docFeedbackRev = 0;
  // Re-entrancy guard & hook for causal timeline roll-up of explicit
  // NEEDS_FEEDBACK effects on discrete seeks/stills.
  bool rollingUp = false;
  std::function<void()> causalRollup;
  // Stage-wide shared compiled shaders, fused pointwise chains, and transient
  // render-target pool (stage/effects/screen_pool.h).
  StageOpaquePtr<StageFxCache> fxCache;
  StageDropHook fxCacheDrop;
  StageDropHook edgeDrop;
  // Continuously rasterized vector layers (stage/canvas/canvas_vector.h),
  // updated on Dawn before Filament renders each scene/view.
  std::vector<Canvas2D*> continuousVectors;
  void (*continuousRasterize)(Stage&, filament::Scene*, const filament::Camera&,
                              filament::Viewport) = nullptr;
  // True when the Stage viewport shows transparency (checkerboard underneath).
  bool transparentStage = false;
  // 1.f when the stage runs PBR Neutral tone mapping, so unlit display-referred
  // materials apply tone_keep.glsl and preserve exact sRGB colors.
  float toneKeep = 0.f;
  // Active stage backdrop quad (managed by evaluate_backdrop), auto-fitted
  // edge-to-edge to whichever camera (`s.god` or `s.film`) draws each pass.
  Mesh* backdropMesh = nullptr;
  float backdropHigh = 0.f;
  float backdropAspect = 0.f;
  // Set by doc_look when a Filament viewer .json explicitly sets shadowType or
  // depthOfField so per-frame helpers do not overwrite the .json choice.
  bool viewerShadowOverride = false;
  bool viewerDofOverride = false;
  StageOwnedFlag owned;
};

// Updates `toneKeep` across all stage-scene unlit materials when the stage
// tone mapper switches between PBR Neutral and other modes.
void stage_set_tone_keep(Stage& s, float on, bool force = false);

// Creates the engine, scene, views and camera of a stage w by h pixels.
Stage open_stage(int w, int h);

// Destroys the per-Stage Filament resources (renderer, scene, views, cameras,
// textures) so the shared engine can outlive the stage.
void close_stage(Stage& s);

// Rolls causal feedback effects forward across frames `[startFrame, targetFrame)`
// at `fps`, restoring `s.now` when done.
void stage_render_causal_rollup(Stage& s, int startFrame, int targetFrame,
                                double fps, bool renderStageViz);

// Switches viewports between the preview panel (on=true) and the stage
// (on=false). Matte cameras are left as they are.
void desk_lay(Stage& s, bool on);

// Fits `s.backdropMesh` edge-to-edge in `cam`'s current viewport/projection so
// solid/gradient/image backdrops never leave black edges or tilt in Boxcam or
// Camera View.
void stage_fit_backdrop(Stage& s, filament::Camera* cam);

// Applies a composition-space scissor box (x, y, w, h from top-left) to `look`
// in either the preview panel viewport (`desk=true`) or stage pixels.
void apply_scissor(Stage& s, filament::MaterialInstance* look,
                   const double* box, bool desk);

// Loads or fetches a cached KTX studio IndirectLight without mutating s.scene.
// Pass a distinct `cacheKey` (e.g. per-layer) when independent rotation or
// intensity is needed alongside the main stage.
filament::IndirectLight* room_light(Stage& s, const char* ktx, float intensity,
                                    const char* cacheKey = nullptr);
// Sets the environment light that the glass mirrors and is lit by: one of the
// studios that come with Filament, converted to a .ktx by cmgen. Returns false
// if the file is missing or has no spherical harmonics.
bool room(Stage& s, const char* ktx, float intensity);

// Runtime GPU-prefiltered IBL + Skybox built from any equirectangular .hdr file
// via Filament's IBLPrefilterContext and stb_image.
struct HdrRoom {
  filament::Texture* skyCube = nullptr;
  filament::Texture* reflections = nullptr;
  filament::Texture* irradiance = nullptr;
  filament::IndirectLight* light = nullptr;
  filament::Skybox* sky = nullptr;
};
struct HdrRoomOptions {
  // Normalize log-average luminance to Filament's studio exposure; set false
  // to preserve raw physical HDR luminance unmodified.
  bool autoExpose = true;
  // Equirectangular height cap (0 = preserve source resolution up to 4096).
  uint32_t maxHeight = 0;
  bool showSun = false;
};
bool hdr_room(Stage& s, const char* hdrPath, float intensity, HdrRoom* out,
              HdrRoomOptions opts = {});
void hdr_room_off(Stage& s, HdrRoom& r);

// Returns a 1x1 white image, created on first use.
filament::Texture* white_point(Stage& s);

// Registers/queries the underlying Dawn WGPUTexture for a Filament Texture* or
// RenderTarget* that was imported from DawnHost or SharedImage.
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
filament::Texture* stage_import_texture(
    Stage& s, WGPUTexture wgpu, filament::Texture::InternalFormat fmt,
    filament::Texture::Usage usage);
filament::RenderTarget* stage_make_rt(Stage& s, filament::Texture* color,
                                      filament::Texture* depth = nullptr);
void stage_destroy_texture(Stage& s, filament::Texture*& tex);
void stage_destroy_rt(Stage& s, filament::RenderTarget*& rt);

// Material filename for a blend mode. lay: nullptr=normal, "add"/"multiply"/
// "screen". lit: lit variant. wear: named material with its own blend.
std::string flat_laid(const char* lay, bool lit = false,
                      const std::string& wear = "");

// Returns the cached material for `filamat`, or nullptr if missing.
filament::Material* material(Stage& s, const char* filamat);
// Creates a placeholder mesh of one triangle for a sketch. It has no real shape
// yet, because document/evaluate/sketch.h makes it again each frame.
Mesh* sketch_mesh();
// Adds mesh `m` at each `places` transform, returning per-part material
// instances. layer: Filament mask (2=skip behind, 8=glass far faces only).
// order: lower = drawn first. copies: per-place instance count.
std::vector<filament::MaterialInstance*> add_parts(
    Stage& s, Mesh* m, const char* filamat,
    std::vector<filament::math::mat4f> places, std::vector<uint32_t> ends,
    uint8_t layer = 1, bool shadows = false, int copies = 1, int order = 4,
    bool together = false);
// Like add_parts for a mesh of one part. Returns its material instance, or
// nullptr on failure.
filament::MaterialInstance* add(
    Stage& s, Mesh* m, const char* filamat,
    std::vector<filament::math::mat4f> places = {filament::math::mat4f{}},
    uint8_t layer = 1, bool shadows = false, int copies = 1, int order = 4,
    bool together = false);

// Adds more parts to mesh `m`, all using `look`. The entity keeps its scene
// position (Filament rebuilds the renderable in place).
void more_parts(Stage& s, Mesh* m, size_t parts,
                filament::MaterialInstance* look);
// Returns indices in `s.renderables` belonging to mesh `m` in O(1) amortized.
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

// Replaces mesh `m`'s geometry. Reuses existing buffers when they fit;
// otherwise allocates 25% larger ones. Old buffers are kept until no frame uses
// them. `flags` controls which GPU attribute/index buffers are re-uploaded.
void reshape(Stage& s, Mesh* m, const std::vector<uint32_t>& ends,
             uint32_t flags = kMeshAll);

// Destroys GPU buffers (`vb`, `ib`, `object[0..2]`) and `ownedTextures` held
// by mesh `m` and nulls their pointers. Safe to call repeatedly.
void destroy_mesh_gpu(Stage& s, Mesh* m);

// AABB of `pos`. Empty → {zero, zero} (Filament requires a bounding box).
std::pair<filament::math::float3, filament::math::float3> pos_bounds(
    const std::vector<filament::math::float3>& pos);

// --- Encapsulated Stage facade (keeps Filament headers out of callers) ---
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

#endif  // MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
