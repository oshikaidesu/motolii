// Per-layer effect chain planning, shader fusion, step execution, and dual-chain morphing.
#include "stage/layer_effects/layer_fx_internal.h"

#include <algorithm>
#include <vector>

#include "stage/canvas/canvas_cache.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::RenderTarget;
using filament::Scene;
using filament::View;
namespace math = filament::math;

namespace {

struct PlanStep {
  enum Kind { ToSrgb, FlatBlit, Fused, Plugin, ToLinear } kind;
  std::vector<ScreenFx*> fusedNodes;
  FxPlugin* plugin = nullptr;
  bool foldSrgb = false, foldLinear = false, foldFlat = false;
  size_t stepIdx = 0;
  bool compActive = false, autoSelf = false;
  float weight = 1.f, tailOpacity = 1.f;
};

bool is_screen_fx_bypassed(const Stage& s, const ScreenFx& fx,
                           const ScreenNumbers& numbers) {
  if (fx.bypassField < 0 || (size_t)fx.bypassField >= fx.fields.size())
    return false;
  const ScreenFx::Field& f = fx.fields[(size_t)fx.bypassField];
  const float val =
      (fx.paramValsFrame == s.frameCount && f.useCachedVal)
          ? f.paramVal[0]
          : (float)numbers(fx.numbers_key(), f.paramNames[0], f.usual[0]);
  return val <= fx.bypassBelow;
}

std::vector<PlanStep> build_fx_plan(const std::vector<ActiveStep>& sub,
                                    bool headIsOpaqueGenerator, bool useFlat,
                                    bool useFlatTex,
                                    const PooledLayerSlot* flatShotSlot) {
  const bool anyLinear =
      std::any_of(sub.begin(), sub.end(), [](const ActiveStep& a) {
        const ScreenFx* fx = a.plugin ? a.plugin->gpuFx() : nullptr;
        return fx && fx->linearSpace;
      });
  const auto make_plugin_step = [](const ActiveStep& a) -> PlanStep {
    return {PlanStep::Plugin, {}, a.plugin, false, false, false, a.stepIdx,
            a.compActive, a.autoSelf, a.weight, a.tailOpacity};
  };
  std::vector<PlanStep> plan;
  if (anyLinear) {
    bool inLinear = !useFlat;
    if (useFlatTex && !headIsOpaqueGenerator) {
      plan.push_back({PlanStep::FlatBlit});
      inLinear = false;
    }
    for (size_t i = 0; i < sub.size(); ++i) {
      const ScreenFx* fx = sub[i].plugin ? sub[i].plugin->gpuFx() : nullptr;
      const bool wantsLin = fx && fx->linearSpace;
      if (!(i == 0 && headIsOpaqueGenerator)) {
        if (wantsLin && !inLinear) {
          plan.push_back({PlanStep::ToLinear});
          inLinear = true;
        } else if (!wantsLin && inLinear) {
          plan.push_back({PlanStep::ToSrgb});
          inLinear = false;
        }
      }
      plan.push_back(make_plugin_step(sub[i]));
      inLinear = wantsLin;
    }
    if (!inLinear) plan.push_back({PlanStep::ToLinear});
    return plan;
  }

  const auto is_fused_node = [&](size_t idx) {
    ScreenFx* nf = sub[idx].plugin->gpuFx();
    return nf && !sub[idx].compActive && sub[idx].weight >= 0.9999f &&
           nf->pointwise;
  };
  bool srgbFolded = false;
  bool linearFolded = false;
  for (size_t i = 0; i < sub.size();) {
    if (is_fused_node(i)) {
      std::vector<ScreenFx*> nodes;
      size_t j = i;
      for (; j < sub.size() && is_fused_node(j); ++j)
        nodes.push_back(sub[j].plugin->gpuFx());
      const bool atStart = (i == 0);
      const bool atEnd = (j == sub.size());
      if (atStart || atEnd || nodes.size() >= 2) {
        srgbFolded |= atStart;
        linearFolded |= atEnd;
        plan.push_back({PlanStep::Fused, std::move(nodes), nullptr,
                        atStart && !useFlat, atEnd, atStart && useFlatTex});
      } else {
        for (size_t k = i; k < j; ++k) plan.push_back(make_plugin_step(sub[k]));
      }
      i = j;
      continue;
    }
    plan.push_back(make_plugin_step(sub[i++]));
  }
  if (!srgbFolded && !headIsOpaqueGenerator && !flatShotSlot) {
    plan.insert(plan.begin(),
                {useFlatTex ? PlanStep::FlatBlit : PlanStep::ToSrgb});
  }
  if (!linearFolded) plan.push_back({PlanStep::ToLinear});
  return plan;
}

void run_fused_plan_step(Stage& s, ScreenStack& st, const ThingFx* owner,
                         const PlanStep& step, const FxSurface& cur,
                         const FxSurface& dest, const FxSurface& scratchSurf,
                         const FxSurface& finalSurf,
                         const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                         bool wantHdr) {
  const size_t n = step.fusedNodes.size();
  WGPUTexture curW = fx_read_wgpu(cur);
  WGPUTexture destW = fx_write_wgpu(dest);
  if (screen_draw_fused_wgpu(
          s, st, step.fusedNodes.data(), n, step.foldSrgb, step.foldLinear,
          curW, destW, numbers, w, h, false,
          step.foldFlat ? owner->flatRect : nullptr,
          step.foldFlat ? owner->flatWash : nullptr))
    return;

  PooledLayerSlot* tmp = screen_pool_acquire_wgpu_slot(s, w, h, wantHdr);
  WGPUTexture fCur = curW;
  const size_t subTotal = n + ((step.foldSrgb || step.foldFlat) ? 1 : 0) +
                          (step.foldLinear ? 1 : 0);
  size_t subIdx = 0;
  const auto nextDt = [&]() -> WGPUTexture {
    if (((subTotal - subIdx++) % 2) == 1 && fCur != destW) return destW;
    if (tmp && tmp->wgpu() && fCur != tmp->wgpu()) return tmp->wgpu();
    if (scratchSurf.wgpu && fCur != scratchSurf.wgpu) return scratchSurf.wgpu;
    return finalSurf.wgpu;
  };
  const auto runSub = [&](auto&& fn) {
    WGPUTexture dt = nextDt();
    fn(dt);
    fCur = dt;
  };
  if (step.foldFlat) {
    runSub([&](WGPUTexture dt) {
      screen_blit_flat_wgpu(s, fCur, dt, owner->flatRect, owner->flatWash,
                            false);
    });
  } else if (step.foldSrgb) {
    runSub([&](WGPUTexture dt) { screen_tone_wgpu(s, fCur, dt, true); });
  }
  for (ScreenFx* node : step.fusedNodes) {
    node->othersWgpu.clear();
    runSub([&](WGPUTexture dt) {
      screen_draw_wgpu(s, st, *node, fCur, dt, numbers, w, h);
    });
  }
  if (step.foldLinear) screen_tone_wgpu(s, fCur, nextDt(), false);
  if (tmp) screen_pool_release_layer(s, tmp);
}

void run_plugin_plan_step(Stage& s, ScreenStack& st, View* v,
                          const ThingFx* owner, const PlanStep& step,
                          const FxSurface& cur, const FxSurface& dest,
                          WGPUTexture layerDepthW,
                          const ScreenNumbers& numbers,
                          const ScreenTextures& textures, uint32_t w,
                          uint32_t h, bool wantHdr) {
  PooledLayerSlot* compSlot =
      step.compActive ? screen_pool_acquire_wgpu_slot(s, w, h, wantHdr)
                      : nullptr;
  const FxSurface stepDest = compSlot ? fx_surface_of(compSlot) : dest;
  // Force uniform refill when two slots share one compiled ScreenFx at
  // different weights.
  ScreenFx* gpuFx = step.plugin->gpuFx();
  const float prevScale = gpuFx ? gpuFx->strengthScale : 1.f;
  const bool scaleStrength =
      gpuFx && step.weight < 0.9999f && gpuFx->strengthField >= 0;
  if (scaleStrength) {
    gpuFx->strengthScale = step.weight;
    gpuFx->paramBufFrame = 0;
  }
  step.plugin->process(FxProcessContext{
      s, st, cur.wgpu, layerDepthW, stepDest.wgpu, w, h, numbers, textures,
      owner ? owner->workerMesh : nullptr,
      owner ? owner->workerMeshModel : math::mat4{}, false, cur.shared,
      stepDest.shared});
  if (scaleStrength) {
    gpuFx->strengthScale = prevScale;
    gpuFx->paramBufFrame = 0;
  }
  if (!compSlot) return;

  static const StepComposite kDefaultComp;
  const StepComposite* c = layer_fx_step_comp_of(st, step.stepIdx);
  StepComposite comp = c ? *c : kDefaultComp;
  if (step.tailOpacity < 0.9999f) comp.opacity *= step.tailOpacity;
  PooledLayerSlot* maskSlot = nullptr;
  WGPUTexture maskW = comp.externalMaskStack
                          ? thing_fx_seen_wgpu(*comp.externalMaskStack)
                          : (comp.externalMaskCanvas
                                 ? comp.externalMaskCanvas->target
                                 : comp.externalMaskWgpu);
  if (!maskW && comp.externalMaskStack)
    maskW = stage_wgpu_of(s, thing_fx_seen(*comp.externalMaskStack));
  if (!maskW && comp.externalMaskMesh && v &&
      comp.resolvedMask(step.autoSelf) == StepComposite::MaskExternal) {
    maskSlot = screen_pool_acquire_wgpu_slot(s, w, h, false);
    if (maskSlot && screen_render_mesh_mask_wgpu(
                        s, comp.externalMaskMesh, comp.externalMaskPlace,
                        stage_view_get_camera(v), maskSlot->wgpu(), w, h))
      maskW = maskSlot->wgpu();
  }
  screen_composite_wgpu(s, fx_read_wgpu(cur), fx_read_wgpu(stepDest), maskW,
                        fx_write_wgpu(dest), comp, step.autoSelf);
  screen_pool_release_layer(s, maskSlot);
  screen_pool_release_layer(s, compSlot);
}

}  // namespace

const StepComposite* layer_fx_step_comp_of(const ScreenStack& st,
                                           size_t stepIdx) {
  return stepIdx < st.stepComposites.size() ? &st.stepComposites[stepIdx]
                                            : nullptr;
}

bool layer_fx_step_auto_self_of(const ScreenStack& st, size_t stepIdx,
                                const FxPlugin& plugin) {
  if (st.isAdjustmentLayer) return false;
  if (const StepComposite* comp = layer_fx_step_comp_of(st, stepIdx);
      comp && comp->bgOpacity > 1e-4f)
    return true;
  if (const ScreenFx* fx = plugin.gpuFx()) return fx->fillsAlpha;
  const FxCaps caps = plugin.caps();
  return caps.fillsAlpha && !caps.wide;
}

bool layer_fx_is_step0_opaque_generator(const ScreenStack& st) {
  if (st.rack.empty() || !st.rack[0] || !st.rack[0]->caps().opaqueGenerator)
    return false;
  const StepComposite* comp = layer_fx_step_comp_of(st, 0);
  if (comp && comp->opacity <= 1e-4f) return false;
  const bool autoSelf = layer_fx_step_auto_self_of(st, 0, *st.rack[0]);
  return !(comp ? comp->active(autoSelf) : autoSelf);
}

void layer_fx_render_offscreen(Stage& s, View* v, RenderTarget* target) {
  if (s.continuousRasterize && v) {
    if (Scene* sc = stage_view_get_scene(v); sc && stage_view_get_camera(v))
      stage_render_continuous_vectors(s, sc, *stage_view_get_camera(v), v);
  }
  RenderTarget* const was = stage_view_get_rt(v);
  stage_view_set_rt(v, target);
  stage_renderer_render_offscreen_clear(s, v);
  stage_view_set_rt(v, was);
}

std::vector<ActiveStep> layer_fx_collect_active_steps(
    const Stage& s, const ScreenStack& st, const ScreenNumbers& numbers,
    bool doDual) {
  std::vector<ActiveStep> active;
  active.reserve(st.rack.size());
  for (size_t si = 0; si < st.rack.size(); ++si) {
    FxPlugin* plugin = st.rack[si].get();
    if (!plugin) continue;
    const float weight =
        si < st.stepWeights.size() ? std::clamp(st.stepWeights[si], 0.f, 1.f)
                                   : 1.f;
    if (weight <= 1e-4f) continue;
    const StepComposite* comp = layer_fx_step_comp_of(st, si);
    if (comp && comp->opacity <= 1e-4f) continue;
    const bool autoSelf = layer_fx_step_auto_self_of(st, si, *plugin);
    bool compActive = comp ? comp->active(autoSelf) : autoSelf;
    float tailOpacity = 1.f;
    if (ScreenFx* fx = plugin->gpuFx()) {
      if (weight >= 0.9999f && !compActive &&
          is_screen_fx_bypassed(s, *fx, numbers))
        continue;
      if (weight < 0.9999f) {
        if (fx->strengthField < 0) {
          tailOpacity = weight;
          compActive = true;
        } else if (fx->bypassField < 0 && fx->strengthNeutral > 0.f &&
                   weight < 0.12f) {
          // Smooth micro-landing when shader parameter minimum is non-zero.
          tailOpacity = weight / 0.12f;
          compActive = true;
        }
      }
    } else if (weight < 0.9999f) {
      tailOpacity = weight;
      compActive = true;
    }
    active.push_back({plugin, si, compActive, autoSelf, weight, tailOpacity});
  }
  // During causal roll-up, trailing stateless steps after last feedback don't
  // affect future frames.
  if (!doDual && s.rollingUp && !s.backdropRead && !active.empty()) {
    int lastFb = -1;
    for (int i = 0; i < (int)active.size(); ++i) {
      if (active[(size_t)i].plugin &&
          active[(size_t)i].plugin->caps().needsFeedback)
        lastFb = i;
    }
    if (lastFb >= 0 && lastFb + 1 < (int)active.size())
      active.resize((size_t)lastFb + 1);
  }
  return active;
}

void layer_fx_blit_passthrough(const SubchainEnv& env, bool sourceReady,
                               WGPUTexture dstW) {
  if (env.flatShotSlot) {
    screen_tone_wgpu(env.s, env.flatShotSlot->wgpu(), dstW, false);
  } else if (env.useFlatTex) {
    screen_blit_flat_wgpu(env.s, env.owner->flatWgpu, dstW,
                          env.owner->flatRect, env.owner->flatWash, true);
  } else {
    if (!sourceReady) layer_fx_render_offscreen(env.s, env.v, env.st.target);
    WGPUTexture shotW = env.st.shotSlot ? env.st.shotSlot->wgpu()
                                        : stage_wgpu_of(env.s, env.st.shot);
    screen_place_wgpu(env.s, shotW, dstW, env.h);
  }
}

PooledLayerSlot* layer_fx_prepare_backdrop_slot(
    Stage& s, ScreenStack& st, const std::vector<ActiveStep>& active,
    uint32_t w, uint32_t h, bool wantHdr) {
  st.backdropSrgbWgpu = nullptr;
  WGPUTexture backW = st.backdropWgpu;
  if (!backW) return nullptr;
  const bool needsBack = std::any_of(
      active.begin(), active.end(), [](const ActiveStep& a) {
        return a.plugin->caps().hasEndImage ||
               a.plugin->caps().readsBackdropDirect;
      });
  if (!needsBack) return nullptr;
  PooledLayerSlot* slot = screen_pool_acquire_wgpu_slot(s, w, h, wantHdr);
  if (slot) {
    static const float kIdentityH[12] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0};
    screen_project_backdrop_wgpu(
        s, backW, slot->wgpu(),
        st.hasBackdropHomography ? st.backdropHomography : kIdentityH,
        s.toneKeep);
    st.backdropSrgbWgpu = slot->wgpu();
  }
  return slot;
}

bool layer_fx_run_subchain(const SubchainEnv& env,
                           const std::vector<ActiveStep>& sub, bool sourceReady,
                           const FxSurface& finalSurf) {
  if (sub.empty()) {
    layer_fx_blit_passthrough(env, sourceReady, finalSurf.wgpu);
    return true;
  }
  const bool headIsOpaqueGenerator =
      !sub[0].compActive && sub[0].plugin->caps().opaqueGenerator;
  const std::vector<PlanStep> plan = build_fx_plan(
      sub, headIsOpaqueGenerator, env.useFlat, env.useFlatTex, env.flatShotSlot);

  const bool usesDirectDawn = std::any_of(
      sub.begin(), sub.end(),
      [](const ActiveStep& a) { return a.plugin->caps().wantsBottomLeft; });
  if (!sourceReady && !env.useFlat && !headIsOpaqueGenerator)
    layer_fx_render_offscreen(env.s, env.v, env.st.target);
  PooledLayerSlot* scratchSlot =
      plan.size() > 1
          ? screen_pool_acquire_wgpu_slot(env.s, env.w, env.h, env.wantHdr)
          : nullptr;
  const FxSurface scratchSurf = fx_surface_of(scratchSlot);
  FxSurface cur =
      headIsOpaqueGenerator
          ? FxSurface{}
          : (env.flatShotSlot
                 ? fx_surface_of(env.flatShotSlot)
                 : (env.useFlatTex
                        ? FxSurface{env.owner->flatWgpu, nullptr}
                        : (env.st.shotSlot
                               ? fx_surface_of(env.st.shotSlot)
                               : fx_surface_of(env.s, env.st.shot))));
  const size_t total = plan.size();
  if (!finalSurf.wgpu || (total > 1 && !scratchSurf.wgpu)) {
    if (scratchSlot) screen_pool_release_layer(env.s, scratchSlot);
    return false;
  }
  WGPUTexture layerDepthW =
      (!env.useFlat && !headIsOpaqueGenerator && env.st.shotSlot &&
       env.st.shotSlot->withDepth)
          ? stage_wgpu_of(env.s, screen_pool_depth(env.s, env.w, env.h))
          : (env.s.behindDepthWgpu ? env.s.behindDepthWgpu
                                   : stage_wgpu_of(env.s, env.s.behindDepth));
  for (size_t k = 0; k < total; ++k) {
    const FxSurface dest = (((total - k) % 2) == 1) ? finalSurf : scratchSurf;
    const PlanStep& step = plan[k];
    switch (step.kind) {
      case PlanStep::ToSrgb:
      case PlanStep::ToLinear: {
        const bool toSrgb = step.kind == PlanStep::ToSrgb;
        const bool nextBL = toSrgb && (k + 1 < total) &&
                            plan[k + 1].kind == PlanStep::Plugin &&
                            plan[k + 1].plugin &&
                            plan[k + 1].plugin->caps().wantsBottomLeft;
        if (usesDirectDawn && cur.shared && dest.shared) {
          screen_tone_shared(env.s, *cur.shared, *dest.shared, toSrgb,
                             nextBL ? SharedImageOrigin::BottomLeft
                                    : SharedImageOrigin::TopLeft);
        } else {
          screen_tone_wgpu(env.s, fx_read_wgpu(cur), fx_write_wgpu(dest), toSrgb);
        }
        break;
      }
      case PlanStep::FlatBlit:
        screen_blit_flat_wgpu(env.s, fx_read_wgpu(cur), fx_write_wgpu(dest),
                              env.owner->flatRect, env.owner->flatWash, false);
        break;
      case PlanStep::Fused:
        run_fused_plan_step(env.s, env.st, env.owner, step, cur, dest,
                            scratchSurf, finalSurf, env.numbers, env.w, env.h,
                            env.wantHdr);
        break;
      case PlanStep::Plugin:
        run_plugin_plan_step(env.s, env.st, env.v, env.owner, step, cur, dest,
                             layerDepthW, env.numbers, env.textures, env.w,
                             env.h, env.wantHdr);
        break;
    }
    cur = dest;
  }
  screen_pool_release_layer(env.s, scratchSlot);
  return true;
}

bool layer_fx_run_dual_chains(const SubchainEnv& env,
                              const std::vector<ActiveStep>& active,
                              const FxSurface& chainFinal) {
  std::vector<ActiveStep> chainA, chainB;
  for (const ActiveStep& a : active)
    (a.stepIdx < env.st.dualSplit ? chainA : chainB).push_back(a);
  if (!env.useFlat) layer_fx_render_offscreen(env.s, env.v, env.st.target);
  PooledLayerSlot* slotA =
      screen_pool_acquire_wgpu_slot(env.s, env.w, env.h, env.wantHdr);
  PooledLayerSlot* slotB =
      screen_pool_acquire_wgpu_slot(env.s, env.w, env.h, env.wantHdr);
  bool ok = false;
  if (slotA && slotB && chainFinal.wgpu) {
    const FxSurface surfA = fx_surface_of(slotA);
    const FxSurface surfB = fx_surface_of(slotB);
    if (layer_fx_run_subchain(env, chainA, true, surfA) &&
        layer_fx_run_subchain(env, chainB, true, surfB)) {
      StepComposite blend;
      blend.maskAuto = false;
      blend.maskMode = StepComposite::MaskNone;
      blend.opacity = env.st.dualU;
      screen_composite_wgpu(env.s, fx_read_wgpu(surfA), fx_read_wgpu(surfB),
                            nullptr, fx_write_wgpu(chainFinal), blend, false);
      ok = true;
    }
  }
  screen_pool_release_layer(env.s, slotA);
  screen_pool_release_layer(env.s, slotB);
  return ok;
}

}  // namespace motolii
