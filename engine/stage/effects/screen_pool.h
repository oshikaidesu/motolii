#ifndef MOTOLII_STAGE_EFFECTS_SCREEN_POOL_H_
#define MOTOLII_STAGE_EFFECTS_SCREEN_POOL_H_
// Stage-wide shared GPU nodes for effects: compiled WGSL/ISF shader cache,
// automatically fused pointwise shader cache, transient RenderTarget / Texture
// pool, and shared AudioLink bus. 詳細: docs/design/effect_pipeline.md
#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <atomic>
#include <cstdint>
#include <filesystem>
#include <list>
#include <map>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

#include "gpu/dawn_pass.h"
#include "gpu/shared_image.h"
#include "stage/effects/screen_fx.h"
#include "stage/render/render_stage.h"

namespace motolii {

struct WgslAnalysis;

// A single compiled shader program shared by all layers and stacked instances
// that reference the same effect file.
struct SharedScreen {
  std::string file;
  std::filesystem::file_time_type stamp{};
  int seen = -1;
  std::unique_ptr<DawnPass> pass;
  std::unique_ptr<DawnPass> liftedPass;
  std::string liftedField;
  uint32_t liftedOffset = 0, liftedBytes = 0;
  bool liftedFailed = false;
  std::shared_ptr<struct ComputeProgram> computeProg;
  // Async 4x4 transparent-black GPU probe result: -1 unprobed, -2 in flight,
  // 0 preserves transparent input, 1 paints opaque alpha over transparent areas.
  std::shared_ptr<std::atomic<int>> alphaProbe;
  ScreenFx proto;
};

// A compiled single-pass WGSL shader fusing a contiguous run of pointwise
// effects (and optionally the leading linear->sRGB / trailing sRGB->linear
// conversions).
struct FusedScreen {
  std::unique_ptr<DawnPass> pass;
  bool failed = false;
  uint8_t flags = 0;
  std::vector<uint32_t> offsets;
  uint32_t totalBytes = 0;
  std::vector<std::string> files;
  std::vector<std::filesystem::file_time_type> stamps;
};

// A transient BGRA8 or RGBA16F HDR SharedImage slot for layer shot / scratch.
struct PooledLayerSlot {
  uint32_t w = 0, h = 0;
  bool withDepth = false;
  bool hdr = false;
  bool inUse = false;
  uint64_t lastUsedFrame = 0;
  std::shared_ptr<SharedImage> shared;
  filament::Texture* tex = nullptr;
  filament::RenderTarget* colorTarget = nullptr;
  filament::RenderTarget* depthTarget = nullptr;
};

// A transient RGBA8 or RGBA16F slot for non-persistent ISF intermediate passes.
struct PooledTarget {
  uint32_t w = 0, h = 0;
  bool fine = false;
  bool inUse = false;
  uint64_t lastUsedFrame = 0;
  WGPUTexture wgpu = nullptr;
};

// Stage-shared 1D sound texture (deduplicates identical FFT/wave uploads per
// frame across all layers reading the same audio source).
struct SharedSoundTex {
  uint64_t frame = 0;
  uint32_t w = 0;
  WGPUTexture tex = nullptr;
};

// VRChat AudioLink-style stage-wide 128x8 R16F audio bus texture shared by all
// audio-reactive shaders (updated at most once per frame):
//   Row 0..3: Bass / Low-Mid / High-Mid / Treble history (col 0 = now, right =
//   past) Row 4:    128-bin live FFT spectrum (0..1) Row 5:    128-sample live
//   waveform (0..1, centered at 0.5) Row 6:    Overall RMS energy history Row
//   7:    Beat / onset pulse history (transient detector)
struct SharedAudioLink {
  static constexpr uint32_t kCols = 128, kRows = 8;
  uint64_t frame = 0;
  double lastNow = -1e9;
  float smooth[4] = {0, 0, 0, 0};
  float prevEnergy = 0.f;
  float grid[kRows * kCols] = {};
  WGPUTexture tex = nullptr;
};

// Stage-shared named 2D GPU Field texture accumulated per frame by layers with
// `deposit_field`, tagged with Display / Linear / Data semantics.
struct DepositedField {
  bool hasWritten = false;
  uint64_t writtenFrame = 0;
  uint64_t lastUsedFrame = 0;
  uint32_t w = 0, h = 0;
  uint8_t semantics = 0;  // 0=display, 1=linear, 2=data
  WGPUTexture wgpu = nullptr;
  filament::Texture* tex = nullptr;
};

struct StageFxCache {
  uint64_t lastFrame = 0;
  std::map<std::string, SharedScreen> compiled;
  std::unordered_multimap<uint64_t, FusedScreen> fused;
  // Shared DEPTH32F textures keyed by (w << 32) | h (Dawn-owned + imported).
  std::map<uint64_t, std::pair<filament::Texture*, WGPUTexture>> depths;
  // Lists preserve pointer stability across push_back and middle erase while
  // slots are lent to active layers.
  std::list<PooledLayerSlot> layerSlots;
  std::list<PooledTarget> targets;
  std::map<std::string, SharedSoundTex> sounds;
  SharedAudioLink audioLink;
  std::unordered_map<std::string, DepositedField> depositedFields;
  std::unique_ptr<DawnPass> depositPass[2];
  // Unpacks Depth32Float (texture_depth_2d) to RGBA16F for mask/lift sampling.
  std::unique_ptr<DawnPass> depthUnpackPass;
  // Stage-shared flat 2D Canvas2D blit shaders ([0] = sRGB out, [1] = linear
  // out) for bypassing Filament's 3D View render on simple flat layers.
  std::unique_ptr<DawnPass> flatBlit[2];
  // Stage-shared per-step compositing & masking shader (`screen_composite`).
  std::unique_ptr<DawnPass> fxComposite;
  // Stage-shared temporal Field shaders ([0] feedback/datamosh, [1] 24-frame slit-scan).
  std::unique_ptr<DawnPass> temporalPass[2];
  // Stage-shared homography projection copy for external temporal driver fields.
  std::unique_ptr<DawnPass> temporalDriverPass;
  // Stage-shared backdrop projection + linear->sRGB shader for standing-layer
  // transitions (`screen_project_backdrop`).
  std::unique_ptr<DawnPass> backdropProject;
  // Reusable Filament scene/view/material for rasterizing triangulated shape or
  // text meshes used as external effect masks in the consumer's camera space.
  filament::Scene* maskScene = nullptr;
  filament::View* maskView = nullptr;
  filament::MaterialInstance* maskMat = nullptr;
  // Persistent pool of renderable entities reused across frames via
  // RenderableManager::setGeometryAt() to avoid per-frame Entity churn.
  std::vector<utils::Entity> maskPool;
  size_t maskUsed = 0;
  // Stage-shared worker DawnPasses (premul, zmerge, depth_pack, direct WGSL).
  std::map<std::string, std::unique_ptr<DawnPass>> workerScreens;
  // Stage-shared copy (adaptive box filter) and linear<->sRGB tone passes
  // (`placeTone[0]` = sRGB->linear, `placeTone[1]` = linear->sRGB).
  std::unique_ptr<DawnPass> placeCopy;
  std::unique_ptr<DawnPass> placeTone[2];
  // Reusable 4x4 transparent-black probe textures for empirical fillsAlpha detection.
  WGPUTexture probeClearTex = nullptr;
  WGPUTexture probeOutTex = nullptr;
};

// Returns (creating on first use) the Stage's shared GPU effect cache.
StageFxCache& screen_cache(Stage& s);
// Releases every GPU shader, fused program, and pooled texture on `s`.
void screen_cache_off(Stage& s);
// Marks frame start and trims stale pooled textures.
void screen_frame_begin(Stage& s);

// Returns the Stage-wide compiled shader for `file`, compiling once on first
// use and hot-reloading automatically when the file's mtime changes.
SharedScreen& screen_shared(Stage& s, const std::string& file);
// Returns the Stage-wide copy pass (adaptive box filter), creating once on first use.
DawnPass* screen_shared_copy(Stage& s);
// Returns the Stage-wide linear<->sRGB tone pass, creating once on first use.
DawnPass* screen_shared_tone(Stage& s, bool toSrgb);

// Borrows a shared DEPTH24 texture of size `w` x `h`. Owned by StageFxCache.
filament::Texture* screen_pool_depth(Stage& s, uint32_t w, uint32_t h);
// Borrows a transient BGRA8 or RGBA16F HDR layer slot. Return with
// `screen_pool_release_layer`.
PooledLayerSlot* screen_pool_acquire_layer(Stage& s, uint32_t w, uint32_t h,
                                           bool withDepth, bool hdr = false);
void screen_pool_release_layer(Stage& s, PooledLayerSlot* slot);
// Looks up the backing SharedImage for a pooled Filament texture (or nullptr).
SharedImage* screen_pool_find_shared(Stage& s, filament::Texture* tex);
// Pure Dawn premultiplied linear<->sRGB tone conversion across SharedImages.
bool screen_tone_shared(
    Stage& s, SharedImage& src, SharedImage& dst, bool toSrgb,
    SharedImageOrigin out_origin = SharedImageOrigin::TopLeft);
// Pure Dawn copy across SharedImages (handles origin changes via vertex UV).
bool screen_copy_shared(
    Stage& s, SharedImage& src, SharedImage& dst,
    SharedImageOrigin out_origin = SharedImageOrigin::TopLeft,
    const int viewport[4] = nullptr);

// Borrows a transient ISF pass target (RGBA8 or RGBA16F). Return with
// `screen_pool_release_target`.
PooledTarget* screen_pool_acquire_target(Stage& s, uint32_t w, uint32_t h,
                                         bool fine);
void screen_pool_release_target(Stage& s, PooledTarget* t);

// Returns the Stage-wide 128x8 AudioLink bus texture, updating it at most once
// per frame from `fft` (128 bins) and `wave` (128 samples).
WGPUTexture screen_pool_audiolink(
    Stage& s,
    const std::function<std::vector<float>(bool fft, int wide)>& read);
// Returns a Stage-shared 1D R16F sound texture updated at most once per frame
// for `key`.
WGPUTexture screen_pool_sound(
    Stage& s, const std::string& key, bool fft, int wide,
    const std::function<std::vector<float>()>& read);

// Analyzes normalized WGSL produced by `screen_read` and sets `fx.pointwise`
// and its fusion metadata when the shader strictly samples only its own pixel.
void screen_analyze_pointwise(ScreenFx& fx, const std::string& wgsl,
                              const WgslAnalysis* precomputed = nullptr);

// Probes unknown single-pass shaders once with a 4x4 transparent-black input
// and updates `fx.fillsAlpha` from the empirical GPU result (zero-stall async).
void screen_probe_fills_alpha(Stage& s, ScreenFx& fx);

// Blits a straight-sRGB flat Canvas2D texture directly into `to` at normalized
// rectangle `rect` = {u0, v0, 1/uw, 1/vh} with optional linear `wash`,
// bypassing Filament's 3D Renderer::render(v). Outputs premultiplied sRGB when
// `toLinear` is false, or premultiplied linear when `toLinear` is true.
void screen_blit_flat(Stage& s, filament::Texture* from,
                      filament::RenderTarget* to, uint32_t w, uint32_t h,
                      const float rect[4], const float wash[4], bool toLinear);

// Applies per-step compositing & masking (`StepComposite`) in premultiplied
// sRGB space, combining `src` (before step), `fxOut` (after step), and an
// optional external mask texture into `to`.
void screen_composite(Stage& s, filament::Texture* src,
                      filament::Texture* fxOut, filament::Texture* extMask,
                      filament::RenderTarget* to, uint32_t w, uint32_t h,
                      const StepComposite& comp, bool autoSelf);

// Projects the stage's linear backdrop behind a standing layer's local sheet
// via 3x3 clip homography `hMat` (3 rows of 4 floats) into premultiplied sRGB
// `to`. When `toneKeep > 0.5`, undoes `toneKeepLinear` from `view_behind` so
// the sheet's own `toneKeep` does not apply twice.
void screen_project_backdrop(Stage& s, filament::Texture* backdrop,
                             filament::RenderTarget* to, uint32_t w, uint32_t h,
                             const float hMat[12], float toneKeep = 0.f);

// Rasterizes a triangulated shape/text mesh (`Canvas2D::cut`) into `to` using
// the consumer's camera so external effect masks match circles, stars, paths,
// and text pixel-for-pixel.
bool screen_render_mesh_mask(Stage& s, const Mesh* mesh,
                             const filament::math::mat4f& place,
                             filament::Camera* cam, filament::RenderTarget* to,
                             uint32_t w, uint32_t h);

// Draws a contiguous run of pointwise effects (optionally folding linear->sRGB
// or a direct flat-2D Canvas2D blit at entry, and sRGB->linear at exit) in a
// single GPU pass. Returns false if the fused shader could not be compiled.
bool screen_draw_fused(Stage& s, ScreenStack& st, ScreenFx* const* nodes,
                       size_t count, bool foldToSrgb, bool foldToLinear,
                       filament::Texture* from, filament::RenderTarget* to,
                       const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                       bool over = false, const float* flatRect = nullptr,
                       const float* flatWash = nullptr);

// Compiles (once) and caches a Dawn Tint AST spatially-lifted variant of `fx`
// whose `strengthField` is modulated per-pixel by an appended 2D field texture.
DawnPass* screen_lifted_pass(Stage& s, ScreenFx& fx, uint32_t& outLiftOffset,
                             uint32_t& outTotalBytes);

// Applies layer-level Temporal Field processing (`feedback`, `slitscan`, or
// GPU optical-flow `datamosh`) from `curTex` into `outRt`, maintaining ring
// buffer and ping-pong GPU state on `st`.
bool screen_apply_temporal(Stage& s, ScreenStack& st, filament::Texture* curTex,
                           filament::RenderTarget* outRt, uint32_t w,
                           uint32_t h, filament::Camera* cam = nullptr);

// Deposits `srcTex` into the stage-shared named GPU Field bus (`deposit_field`),
// accumulating per frame (`mode`: 0=add, 1=max, 2=replace, 3=alpha) with
// explicit semantics (`0=display`, `1=linear`, `2=data`).
void screen_deposit_field(Stage& s, const std::string& name,
                          filament::Texture* srcTex, uint8_t mode,
                          uint8_t semantics, uint32_t w, uint32_t h);
WGPUTexture screen_read_deposited_field_wgpu(Stage& s, const std::string& name);
filament::Texture* screen_read_deposited_field_tex(Stage& s,
                                                   const std::string& name);

// Projects an external mask texture into `dstWgpu` via 3x3 inverse homography
// (used by `effect_mask_apply = lift` to feed any external layer into Tint AST).
bool screen_project_mask_to_wgpu(Stage& s, filament::Texture* srcTex,
                                 WGPUTexture dstWgpu, const float hMat[12]);

// Unpacks a Depth32Float texture (`texture_depth_2d`) into an RGBA16F `dstWgpu`
// target so `fx_composite` and lifted shaders can sample depth safely.
bool screen_unpack_depth_to_wgpu(Stage& s, filament::Texture* depthTex,
                                 WGPUTexture dstWgpu);

// Releases GPU temporal buffers owned by `st` when temporal mode is disabled.
void screen_release_temporal(Stage& s, ScreenStack& st);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_SCREEN_POOL_H_
