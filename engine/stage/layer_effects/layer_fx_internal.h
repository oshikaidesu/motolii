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

}  // namespace motolii

#endif  // MOTOLII_STAGE_LAYER_EFFECTS_LAYER_FX_INTERNAL_H_
