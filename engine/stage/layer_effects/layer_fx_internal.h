#ifndef MOTOLII_STAGE_LAYER_EFFECTS_LAYER_FX_INTERNAL_H_
#define MOTOLII_STAGE_LAYER_EFFECTS_LAYER_FX_INTERNAL_H_

// Internal surface helpers shared between layer_fx.cpp (per-layer ThingFx)
// and stage_fx.cpp (whole-stage effects).

#include "stage/effects/screen_pool.h"
#include "stage/layer_effects/layer_fx.h"

namespace motolii {

struct FxSurface {
  WGPUTexture wgpu = nullptr;
  SharedImage* shared = nullptr;
};

inline FxSurface fx_surface_of(PooledLayerSlot* slot) {
  return slot ? FxSurface{slot->wgpu(), slot->shared.get()} : FxSurface{};
}

inline FxSurface fx_surface_of(Stage& s, filament::Texture* tex,
                               filament::RenderTarget* rt = nullptr,
                               SharedImage* sh = nullptr) {
  return {sh ? sh->dawn_texture()
             : (tex ? stage_wgpu_of(s, tex) : stage_wgpu_of(s, rt)),
          sh};
}

inline WGPUTexture fx_read_wgpu(const FxSurface& surf) {
  return surf.shared ? surf.shared->begin_dawn(true) : surf.wgpu;
}

inline WGPUTexture fx_write_wgpu(const FxSurface& surf) {
  return surf.shared ? surf.shared->begin_dawn(false) : surf.wgpu;
}

inline void fx_release_bound_slot(Stage& s, PooledLayerSlot*& slot,
                                  filament::Texture*& tex,
                                  filament::RenderTarget*& rt) {
  if (slot) screen_pool_release_layer(s, slot);
  slot = nullptr;
  tex = nullptr;
  rt = nullptr;
}

inline void fx_mark_top_left(SharedImage* sh) {
  if (sh) {
    sh->set_origin(SharedImageOrigin::TopLeft);
    sh->set_cleared(true);
  }
}

struct ActiveStep {
  FxPlugin* plugin = nullptr;
  size_t stepIdx = 0;
  bool compActive = false, autoSelf = false;
  float weight = 1.f, tailOpacity = 1.f;
};

struct SubchainEnv {
  Stage& s;
  ScreenStack& st;
  filament::View* v;
  const ThingFx* owner;
  const ScreenNumbers& numbers;
  const ScreenTextures& textures;
  uint32_t w, h;
  bool useFlat, useFlatTex, wantHdr;
  PooledLayerSlot* flatShotSlot;
};

const StepComposite* layer_fx_step_comp_of(const ScreenStack& st, size_t stepIdx);
bool layer_fx_step_auto_self_of(const ScreenStack& st, size_t stepIdx,
                                const FxPlugin& plugin);
bool layer_fx_is_step0_opaque_generator(const ScreenStack& st);
void layer_fx_render_offscreen(Stage& s, filament::View* v,
                               filament::RenderTarget* target);
std::vector<ActiveStep> layer_fx_collect_active_steps(
    const Stage& s, const ScreenStack& st, const ScreenNumbers& numbers,
    bool doDual);
void layer_fx_blit_passthrough(const SubchainEnv& env, bool sourceReady,
                               WGPUTexture dstW);
PooledLayerSlot* layer_fx_prepare_backdrop_slot(
    Stage& s, ScreenStack& st, const std::vector<ActiveStep>& active,
    uint32_t w, uint32_t h, bool wantHdr);
bool layer_fx_run_subchain(const SubchainEnv& env,
                           const std::vector<ActiveStep>& sub, bool sourceReady,
                           const FxSurface& finalSurf);
bool layer_fx_run_dual_chains(const SubchainEnv& env,
                              const std::vector<ActiveStep>& active,
                              const FxSurface& chainFinal);

}  // namespace motolii

#endif  // MOTOLII_STAGE_LAYER_EFFECTS_LAYER_FX_INTERNAL_H_
