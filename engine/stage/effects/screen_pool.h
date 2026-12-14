#ifndef MOTOLII_STAGE_EFFECTS_SCREEN_POOL_H_
#define MOTOLII_STAGE_EFFECTS_SCREEN_POOL_H_
// Stage-wide GPU shader caches, transient texture pools, and AudioLink bus. 詳細: docs/design/effect_pipeline.md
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

namespace filament {
class Camera;
class RenderTarget;
class Texture;
}  // namespace filament

namespace motolii {

struct WgslAnalysis;

struct SharedScreen {
  std::string file;
  std::filesystem::file_time_type stamp{};
  int seen = -1;
  std::unique_ptr<DawnPass> pass;
  std::shared_ptr<struct ComputeProgram> computeProg;
  ScreenFx proto;
};

struct FusedScreen {
  std::unique_ptr<DawnPass> pass;
  bool failed = false;
  uint8_t flags = 0;
  std::vector<uint32_t> offsets;
  uint32_t totalBytes = 0;
  std::vector<std::string> files;
  std::vector<std::filesystem::file_time_type> stamps;
};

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
  WGPUTexture wgpu() const { return shared ? shared->dawn_texture() : nullptr; }
};

struct PooledTarget {
  uint32_t w = 0, h = 0;
  bool fine = false;
  bool inUse = false;
  uint64_t lastUsedFrame = 0;
  WGPUTexture wgpu = nullptr;
};

struct SharedSoundTex {
  uint64_t frame = 0;
  uint32_t w = 0;
  WGPUTexture tex = nullptr;
};

// 128x8 R16F audio bus: rows 0..3 bands, 4 FFT, 5 wave, 6 RMS, 7 onset.
struct SharedAudioLink {
  static constexpr uint32_t kCols = 128, kRows = 8;
  uint64_t frame = 0;
  double lastNow = -1e9;
  float smooth[4] = {0, 0, 0, 0};
  float prevEnergy = 0.f;
  float grid[kRows * kCols] = {};
  WGPUTexture tex = nullptr;
};

struct StageFxCache {
  uint64_t lastFrame = 0;
  std::map<std::string, SharedScreen> compiled;
  std::unordered_multimap<uint64_t, FusedScreen> fused;
  std::map<uint64_t, std::pair<filament::Texture*, WGPUTexture>> depths;
  // std::list keeps slot pointers stable while lent to active layers.
  std::list<PooledLayerSlot> layerSlots;
  std::list<PooledTarget> targets;
  std::map<std::string, SharedSoundTex> sounds;
  SharedAudioLink audioLink;
  std::unique_ptr<DawnPass> flatBlit[2];
  std::unique_ptr<DawnPass> fxComposite;
  std::unique_ptr<DawnPass> backdropProject;
  std::unique_ptr<DawnPass> meshMask;
  std::map<std::string, std::unique_ptr<DawnPass>> workerScreens;
  std::unique_ptr<DawnPass> placeCopy;
  std::unique_ptr<DawnPass> placeRect;
  std::unique_ptr<DawnPass> placeTone[2];
};

StageFxCache& screen_cache(Stage& s);
void screen_cache_off(Stage& s);
void screen_frame_begin(Stage& s);

SharedScreen& screen_shared(Stage& s, const std::string& file);
DawnPass* screen_shared_copy(Stage& s);
DawnPass* screen_shared_tone(Stage& s, bool toSrgb);

filament::Texture* screen_pool_depth(Stage& s, uint32_t w, uint32_t h);
PooledLayerSlot* screen_pool_acquire_layer(Stage& s, uint32_t w, uint32_t h,
                                           bool withDepth, bool hdr = false,
                                           bool forFilament = true);
inline PooledLayerSlot* screen_pool_acquire_wgpu_slot(Stage& s, uint32_t w,
                                                      uint32_t h,
                                                      bool hdr = false) {
  return screen_pool_acquire_layer(s, w, h, false, hdr, false);
}
bool screen_pool_ensure_filament(Stage& s, PooledLayerSlot& slot,
                                 bool withDepth = false);
void screen_pool_release_layer(Stage& s, PooledLayerSlot* slot);
SharedImage* screen_pool_find_shared(Stage& s, WGPUTexture wtex);
bool screen_tone_shared(
    Stage& s, SharedImage& src, SharedImage& dst, bool toSrgb,
    SharedImageOrigin out_origin = SharedImageOrigin::TopLeft);
bool screen_copy_shared(
    Stage& s, SharedImage& src, SharedImage& dst,
    SharedImageOrigin out_origin = SharedImageOrigin::TopLeft,
    const int viewport[4] = nullptr, bool clearDst = true);
bool screen_place_texture(Stage& s, WGPUTexture src, WGPUTexture dst, float x,
                          float y, float w, float h, bool clearDst, bool flipY);
bool screen_place_shared(
    Stage& s, SharedImage& src, SharedImage& dst,
    SharedImageOrigin out_origin, float x, float y, float w, float h,
    bool clearDst = true);

PooledTarget* screen_pool_acquire_target(Stage& s, uint32_t w, uint32_t h,
                                         bool fine);
void screen_pool_release_target(Stage& s, PooledTarget* t);

WGPUTexture screen_pool_audiolink(
    Stage& s,
    const std::function<std::vector<float>(bool fft, int wide)>& read);
WGPUTexture screen_pool_sound(
    Stage& s, const std::string& key, bool fft, int wide,
    const std::function<std::vector<float>()>& read);

void screen_analyze_pointwise(ScreenFx& fx, const std::string& wgsl,
                              const WgslAnalysis* precomputed = nullptr);

void screen_blit_flat_wgpu(Stage& s, WGPUTexture from, WGPUTexture to,
                           const float rect[4], const float wash[4],
                           bool toLinear);
void screen_composite_wgpu(Stage& s, WGPUTexture src, WGPUTexture fxOut,
                           WGPUTexture extMask, WGPUTexture to,
                           const StepComposite& comp, bool autoSelf);
// When toneKeep > 0.5, undoes view_behind toneKeepLinear to avoid double application.
void screen_project_backdrop_wgpu(Stage& s, WGPUTexture backdrop,
                                  WGPUTexture to, const float hMat[12],
                                  float toneKeep = 0.f);
bool screen_render_mesh_mask_wgpu(Stage& s, const Mesh* mesh,
                                  const filament::math::mat4f& place,
                                  filament::Camera* cam, WGPUTexture to,
                                  uint32_t w, uint32_t h);
bool screen_draw_fused_wgpu(Stage& s, ScreenStack& st, ScreenFx* const* nodes,
                            size_t count, bool foldToSrgb, bool foldToLinear,
                            WGPUTexture from, WGPUTexture to,
                            const ScreenNumbers& numbers, uint32_t w,
                            uint32_t h, bool over = false,
                            const float* flatRect = nullptr,
                            const float* flatWash = nullptr);

}  // namespace motolii

#endif  // MOTOLII_STAGE_EFFECTS_SCREEN_POOL_H_
