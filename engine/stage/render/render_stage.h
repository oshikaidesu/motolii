#ifndef MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
#define MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
// Stage GPU host state, 3D Filament subsystem handles, and stage lifecycle API.

#include <algorithm>
#include <array>
#include <atomic>
#include <functional>
#include <map>
#include <memory>
#include <unordered_map>

#include "gpu/angle_host.h"
#include "gpu/dawn_compositor.h"
#include "gpu/dawn_host.h"
#include "gpu/dawn_pass.h"
#include "gpu/shared_image.h"
#include "gpu/skia_graphite.h"
#include "stage/render/stage_desk.h"
#include "stage/render/stage_handles.h"
#include "stage/render/stage_mesh.h"

namespace filament {
class Camera;
class ColorGrading;
class Engine;
class IndirectLight;
class RenderTarget;
class Renderer;
class Scene;
class Skybox;
class SwapChain;
class View;
namespace backend {
class Platform;
}  // namespace backend
}  // namespace filament

namespace motolii {

struct Canvas2D;
struct StageFxCache;
struct StageIblPrefilter;

struct StageIblPrefilterDeleter {
  void operator()(StageIblPrefilter* p) const;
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

  // --- 1. Dawn / Skia / ANGLE GPU Hosts (primary 2D/FX/compositor pipeline)
  // ---
  int w = 0, h = 0;
  std::shared_ptr<DawnHost> dawn;
  std::shared_ptr<AngleHost> angle;
  std::shared_ptr<SkiaGraphiteHost> skia;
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
  std::shared_ptr<DawnHost> compositorHost;
  std::unique_ptr<DawnCompositor> compositor;
  OwnedTexture dawnMatteTex;
  uint32_t dawnMatteW = 0, dawnMatteH = 0;
  std::function<bool(WGPUTexture target, uint32_t w, uint32_t h, bool deskMode)>
      dawnCompose;
  std::function<bool(WGPUTexture target, uint32_t w, uint32_t h, bool deskMode)>
      dawnOverlay;
  uint64_t dawnComposeCount = 0;
  uint64_t filamentRenderCount = 0;
  std::unique_ptr<DawnPass> place_fsr[2];
  WGPUTexture fsr_mid_wgpu = nullptr;
  uint32_t fsr_mid_w = 0, fsr_mid_h = 0;
  std::array<std::unique_ptr<DawnPass>, 3> edge_screens;
  struct EdgeScratch {
    uint32_t w = 0, h = 0;
    WGPUTexture wgpu[3] = {nullptr, nullptr, nullptr};
  } edge_scratch;
  WGPUTexture behindWgpu = nullptr, behindDepthWgpu = nullptr,
              whiteWgpu = nullptr;
  std::unordered_map<const void*, WGPUTexture> wgpuTextures;
  StageOpaquePtr<StageFxCache> fxCache;
  StageDropHook fxCacheDrop, edgeDrop;
  std::vector<Canvas2D*> continuousVectors;
  void (*continuousRasterize)(Stage&, filament::Scene*, const filament::Camera&,
                              StageViewport) = nullptr;

  // --- 2. Timeline, Playback & Audio Hooks ---
  double now = 0.0, duration = 0.0, frames = 0.0;
  bool by_clock = false;
  int aePreviewMode = 0;
  // Deferred video work run after releasing project lock; null runs
  // immediately.
  std::vector<std::function<void()>>* later = nullptr;
  struct Sound {
    std::string file;
    double from, to, speed, into, on, lasts;
    double gain = 1.0;
    std::vector<float> loud = {};
    std::string audio_fx = "";
    std::vector<float> time_remap = {};
  };
  std::map<const void*, std::function<Sound()>> sounding;
  std::map<const void*, std::function<void(double)>> playing;
  uint64_t frameCount = 0;
  // Edit revision so GPU feedback caches survive timeline scrubbing.
  uint64_t docFeedbackRev = 0;
  bool rollingUp = false;
  std::function<void()> causalRollup;
  // Shared atomic keeps Stage movable across driver/render threads.
  struct BentSync {
    std::atomic<uint64_t> changes{0};
  };
  std::shared_ptr<BentSync> bent = std::make_shared<BentSync>();
  std::map<const void*, std::function<void()>> once;
  std::vector<std::function<void()>> before;
  // Runs before FRenderer::beginFrame to bind effect textures/params.
  std::vector<std::function<void()>> aim, after;
  std::function<void()> over, vizOver, vizLastly;

  // --- 3. Desk Overlay & Physics Scene Mirror ---
  using DeskBox = motolii::DeskBox;
  using DeskCamera = motolii::DeskCamera;
  StageDeskState desk;
  struct SceneBody {
    int layerId = 0, copy = 0;
    std::string name, kind, shape;
    float x = 0.f, y = 0.f, z = 0.f;
    float rx = 0.f, ry = 0.f, rz = 0.f;     // radians
    float hx = 0.5f, hy = 0.5f, hz = 0.5f;  // world half-extents
    float vx = 0.f, vy = 0.f, vz = 0.f, impact = 0.f;
    float color[3] = {1.f, 1.f, 1.f}, opacity = 1.f;
    float mass = -1.f;  // >= 0 when simulated by Jolt Physics
  };
  std::vector<SceneBody> sceneBodies;

  // --- 4. Filament 3D Subsystem (lazy/on-demand 3D PBR/glTF/lights/refraction)
  // ---
  using Renderable = StageRenderable;
  using RenderableList = StageRenderableList;
  StageOpaquePtr<filament::backend::Platform> filamentPlatform;
  StageOpaquePtr<filament::Engine> engine;
  filament::Renderer* renderer = nullptr;
  filament::Scene* scene = nullptr;
  filament::View* view = nullptr;
  // Un-post-processed overlay pass (layerMask 0x04) for post_process == 0
  // layers.
  filament::View* view_overlay = nullptr;
  filament::ColorGrading *overlay_grading = nullptr, *view_grading = nullptr;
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
  filament::Texture *behindDepth = nullptr, *behind = nullptr;
  bool behindRead = false, backdropRead = false;
  // Glass far faces (layer 8), recording face direction (far_side.mat).
  filament::View* view_through = nullptr;
  filament::Texture *through = nullptr, *through_depth = nullptr;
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
  StageOpaquePtr<void> solids, solidMaterials, solidTextures, solidKtx2;
  StageDropHook solidsDrop, pointsDrop;
  std::unique_ptr<StageIblPrefilter, StageIblPrefilterDeleter> iblPrefilter;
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
  // Lazily binds Filament-side resources (e.g. video IOSurface textures) only
  // when Filament renders.
  std::map<const void*, std::function<void()>> beforeFilament;
  bool inFilamentFrame = false, transparentStage = false;
  // 1.f under PBR Neutral so unlit materials invert tone mapping
  // (tone_keep.glsl).
  float toneKeep = 0.f;
  Mesh* backdropMesh = nullptr;
  float backdropHigh = 0.f, backdropAspect = 0.f;
  // Preserves viewer .json overrides against per-frame helpers.
  bool viewerShadowOverride = false, viewerDofOverride = false;

  // --- 5. Frame Outputs & Lifecycle ---
  std::function<bool()> ensureOutRt;
  filament::Texture* drawTarget = nullptr;
  filament::RenderTarget* out = nullptr;
  SharedImage *outShared = nullptr, *vizOut = nullptr;
  WGPUTexture exportWgpu = nullptr;
  filament::Texture* exportTex = nullptr;
  filament::RenderTarget* exportRt = nullptr;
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
  filament::Texture *skyCube = nullptr, *reflections = nullptr,
                    *irradiance = nullptr;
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

filament::Texture* stage_import_texture(Stage& s, WGPUTexture wgpu,
                                        StageTexFormat fmt, uint32_t usageMask);
filament::RenderTarget* stage_make_rt(Stage& s, filament::Texture* color,
                                      filament::Texture* depth = nullptr);
void stage_destroy_texture(Stage& s, filament::Texture*& tex);
void stage_destroy_rt(Stage& s, filament::RenderTarget*& rt);

std::string flat_laid(const char* lay, bool lit = false,
                      const std::string& wear = "");
filament::Material* material(Stage& s, const char* filamat);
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

namespace motolii {

struct StageSpace {
  double w = 0.0;
  double h = 0.0;
  bool valid() const { return w > 0.0 && h > 0.0; }
  double aspect() const { return w / std::max(1.0, h); }
  filament::math::double2 ndc_to_px(double nx, double ny) const {
    return {(0.5 + 0.5 * nx) * w, (0.5 - 0.5 * ny) * h};
  }
  filament::math::double2 px_to_ndc(double x, double y) const {
    return {2.0 * x / w - 1.0, 1.0 - 2.0 * y / h};
  }
};

struct StageTargetSize {
  uint32_t w = 0;
  uint32_t h = 0;
};

inline StageSpace stage_space(const Stage& s) {
  return {(double)s.w, (double)s.h};
}

inline filament::math::mat4 stage_base_proj(const Stage& s,
                                            const filament::Camera* cam) {
  return (s.desk.active && cam == s.camera) ? s.desk.was : stage_cam_proj(cam);
}

inline StageTargetSize stage_target_size(const Stage& s) {
  const bool useDesk = s.desk.w > 0 && s.desk.h > 0;
  return {useDesk ? s.desk.w : (uint32_t)std::max(0, s.w),
          useDesk ? s.desk.h : (uint32_t)std::max(0, s.h)};
}

inline bool stage_scissor_to_uv(const Stage& s, const double box[4],
                                uint32_t targetW, uint32_t targetH,
                                bool deskMode, double outUv[4]) {
  if (s.w <= 0 || s.h <= 0 || targetW == 0 || targetH == 0) return false;
  const auto norm = [&](double v, double orig, double denom, double stageDim) {
    return deskMode ? (orig + v * s.desk.scale) / denom : v / stageDim;
  };
  outUv[0] = norm(box[0], s.desk.x, (double)targetW, (double)s.w);
  outUv[1] = norm(box[1], s.desk.y, (double)targetH, (double)s.h);
  outUv[2] = norm(box[0] + box[2], s.desk.x, (double)targetW, (double)s.w);
  outUv[3] = norm(box[1] + box[3], s.desk.y, (double)targetH, (double)s.h);
  return true;
}

}  // namespace motolii

#endif  // MOTOLII_STAGE_RENDER_RENDER_STAGE_H_
