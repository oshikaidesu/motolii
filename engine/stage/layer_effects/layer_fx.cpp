#include "stage/layer_effects/layer_fx.h"
#include <algorithm>

#include <filament/TextureSampler.h>
#include <filament/Viewport.h>
#include <utils/EntityManager.h>

#include "base/hash.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/effects/angle_plugin.h"
#include "stage/effects/fx_runtime.h"
#include "stage/effects/screen_pool.h"
#include "stage/layer_effects/fx_kind.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::Camera;
using filament::Renderer;
using filament::RenderTarget;
using filament::Scene;
using filament::Texture;
using filament::TextureSampler;
using filament::View;
using filament::Viewport;
using filament::math::float2;
using filament::math::float3;
using filament::math::float4;
using filament::math::mat4f;
namespace backend = filament::backend;
namespace math = filament::math;

namespace {

class GpuShaderPlugin final : public FxPlugin {
 public:
  GpuShaderPlugin(std::string entry, std::string id, ScreenFx* fx)
      : key_(std::move(entry)), id_(std::move(id)), fx_(fx) {}
  std::string key() const override { return key_; }
  std::string instanceId() const override { return id_; }
  ScreenFx* gpuFx() const override { return fx_; }
  FxCaps caps() const override {
    FxCaps c;
    c.gpuShader = true;
    c.cacheable = true;
    if (fx_) {
      c.needsDepth = fx_->depthMask != 0;
      for (const std::string& nm : fx_->others) {
        if (nm == "backdrop") {
          c.readsBehind = true;
          c.readsBackdropDirect = true;
        } else if (nm == "endImage") {
          c.readsBehind = true;
          c.hasEndImage = true;
        }
      }
    }
    return c;
  }
  void refresh(Stage& s) override {
    if (!fx_) return;
    screen_fresh(s, *fx_);
    screen_probe_fills_alpha(s, *fx_);
  }
  void process(const FxProcessContext& ctx) override {
    if (!fx_) return;
    fx_->othersNow.clear();
    for (const std::string& nm : fx_->others) {
      if (nm == "sdf" && !ctx.isStage)
        fx_->othersNow.push_back(
            edge_compute(ctx.stage, ctx.inputColor, ctx.width, ctx.height, 64));
      else if (nm == "depth" && ctx.isStage)
        fx_->othersNow.push_back(ctx.inputDepth);
      else
        fx_->othersNow.push_back(
            ctx.textures ? ctx.textures(fx_->numbers_key(), nm) : nullptr);
    }
    screen_draw(ctx.stage, ctx.stack, *fx_, ctx.inputColor, ctx.outputTarget,
                ctx.numbers, ctx.width, ctx.height);
  }

 private:
  std::string key_, id_;
  ScreenFx* fx_ = nullptr;
};

class AnglePlugin final : public FxPlugin {
 public:
  AnglePlugin(std::string entry, std::string id,
              std::shared_ptr<AnglePluginRun> run)
      : key_(std::move(entry)), id_(std::move(id)), run_(std::move(run)) {}
  std::string key() const override { return key_; }
  std::string instanceId() const override { return id_; }
  FxCaps caps() const override {
    FxCaps c;
    if (run_) {
      c.readsBehind = run_->reads_behind;
      c.readsBackdropDirect = run_->reads_backdrop;
      c.hasEndImage = run_->has_end_image;
      c.opaqueGenerator = !run_->has_image_inputs;
      c.cacheable =
          !run_->has_image_inputs && !run_->has_persistent && !run_->has_audio;
      c.wantsBottomLeft = true;
    }
    return c;
  }
  void refresh(Stage& s) override {
    if (run_) angle_plugin_refresh(s, *run_);
  }
  void mixCacheKey(Stage& s, const ScreenNumbers& numbers,
                   uint64_t& hash) const override {
    if (!run_) return;
    fnv1a64_mix(hash, &s.now, sizeof(s.now));
    fnv1a64_mix(hash, &run_->fs_stamp, sizeof(run_->fs_stamp));
    const std::string nkey = run_->numbers_key();
    for (const auto& inp : run_->prep.inputs) {
      if (inp.type == "image" || inp.type == "audio" || inp.type == "audioFFT")
        continue;
      if (inp.type == "point2D" || inp.type == "color") {
        const int n = (inp.type == "point2D") ? 2 : 4;
        const char* comp = (inp.type == "point2D") ? "xy" : "rgba";
        for (int i = 0; i < n; ++i) {
          const double v =
              numbers ? numbers(nkey, inp.name + "." + comp[i], inp.def_val[i])
                      : inp.def_val[i];
          fnv1a64_mix(hash, &v, sizeof(v));
        }
      } else {
        const double v = numbers ? numbers(nkey, inp.name, inp.def_val[0])
                                 : inp.def_val[0];
        fnv1a64_mix(hash, &v, sizeof(v));
      }
    }
  }
  void process(const FxProcessContext& ctx) override {
    if (run_) angle_plugin_draw(ctx, *run_);
  }

 private:
  std::string key_, id_;
  std::shared_ptr<AnglePluginRun> run_;
};

}  // namespace

void thing_effects(Stage& s, ScreenStack& st, const std::string& files) {
  if (st.files == files) return;
  st.files = files;
  const auto prevRack = std::move(st.rack);
  st.fx.clear();
  st.rack.clear();
  st.stepIds.clear();
  st.stepComposites.clear();
  st.readsBehind = false, st.readsBackdropDirect = false,
  st.hasEndImage = false, st.wide = false;

  const auto find_prev = [&](const std::string& k) -> std::shared_ptr<FxPlugin> {
    for (const auto& p : prevRack)
      if (p && p->key() == k) return p;
    return nullptr;
  };
  const std::vector<std::string> entries = script_files(files);
  for (const std::string& entry : entries) {
    const FxKind kind = fx_kind(entry);
    if (kind == FxKind::None) continue;
    const std::string id = fx_entry_id(entry);
    const std::string path = fx_entry_path(entry);
    std::shared_ptr<FxPlugin> slot;
    if (const FxRuntimeProvider* rt = find_fx_runtime(kind)) {
      slot = find_prev(rt->reuseKey(entry, path));
      if (!slot)
        slot = rt->createPlugin(s, entry, id, path, prevRack, st.rack);
    } else if (kind == FxKind::Isf) {
      if (s.ensure_angle() != nullptr) {
        slot = find_prev(entry);
        if (!slot)
          slot = std::make_shared<AnglePlugin>(entry, id,
                                               angle_plugin_open(s, entry));
      }
    } else if (fx_is_gpu_shader(kind)) {
      ScreenFx* built = screen_built(s, st, entry);
      if (built->gpuPass || (built->isCompute && built->computeProg)) {
        st.fx.push_back(built);
        slot = std::make_shared<GpuShaderPlugin>(entry, id, built);
      }
    }
    if (!slot) continue;
    const FxCaps c = slot->caps();
    st.readsBehind |= c.readsBehind;
    st.readsBackdropDirect |= c.readsBackdropDirect;
    st.hasEndImage |= c.hasEndImage;
    st.wide |= c.wide;
    st.rack.push_back(std::move(slot));
    st.stepIds.push_back(id);
  }
  for (const FxRuntimeProvider* rt : all_fx_runtimes()) {
    if (rt) rt->finalizeRack(entries, st.rack);
  }
  st.allPointwiseTight =
      !st.rack.empty() && !st.hasExternalSteps() && !st.readsBehind &&
      !st.wide &&
      std::all_of(st.fx.begin(), st.fx.end(), [](const ScreenFx* f) {
        return f && f->pointwise &&
               (f->preservesZeroAlpha || f->preservesAlpha);
      });
}

void thing_fx_textures(Stage& s, ScreenStack& st, View* v, bool needShot) {
  const Viewport vp = v->getViewport();
  const uint32_t w = (uint32_t)std::max(1, vp.left + (int)vp.width),
                 h = (uint32_t)std::max(1, vp.bottom + (int)vp.height);
  const bool needOut = !st.rack.empty() || st.temporalMode > 0;
  const bool wantShot = needShot || !needOut;
  // Use 16-bit Float HDR textures for pure GPU effect stacks; keep BGRA8 for
  // external runtime plugins that read 4B/px back.
  const bool wantHdr = !st.hasExternalSteps();
  const bool shotOk =
      !wantShot || (st.shot && st.shotSlot && st.shotSlot->hdr == wantHdr &&
                    st.shot->getWidth() == w && st.shot->getHeight() == h);
  const bool outOk =
      !needOut || (st.between[0] && st.outSlot && st.outSlot->hdr == wantHdr &&
                   st.between[0]->getWidth() == w &&
                   st.between[0]->getHeight() == h);
  if (shotOk && outOk) return;

  // Back per-layer `shot` and `between[0]` with StageFxCache layer slots so
  // cut exits/entries and resizes reuse hot GPU textures without triggering
  // texture destruction or descriptor-set invalidation spikes.
  if (!shotOk) {
    if (st.shotSlot) {
      screen_pool_release_layer(s, st.shotSlot);
      st.shotSlot = nullptr;
      st.shot = nullptr;
      st.target = nullptr;
    }
    if (wantShot) {
      st.shotSlot = screen_pool_acquire_layer(s, w, h, true, wantHdr);
      st.shot = st.shotSlot ? st.shotSlot->tex : nullptr;
      st.target = st.shotSlot ? st.shotSlot->depthTarget : nullptr;
    }
  }
  if (!outOk) {
    st.seen = nullptr;
    if (st.outSlot) {
      screen_pool_release_layer(s, st.outSlot);
      st.outSlot = nullptr;
      st.between[0] = nullptr;
      st.betweenTarget[0] = nullptr;
    }
    if (needOut) {
      st.outSlot = screen_pool_acquire_layer(s, w, h, false, wantHdr);
      st.between[0] = st.outSlot ? st.outSlot->tex : nullptr;
      st.betweenTarget[0] = st.outSlot ? st.outSlot->colorTarget : nullptr;
    }
  }
}

void thing_effects_draw(Stage& s, ScreenStack& st, View* v,
                        const ScreenNumbers& numbers,
                        const ScreenTextures& textures, ThingFx* owner) {
  if (owner && owner->culled) return;
  screen_frame_begin(s);
  if (st.temporalMode == 0 && st.temporalAllocMode != 0)
    screen_release_temporal(s, st);
  const bool useFlat =
      owner && owner->flatBypass && owner->flatTex && !st.rack.empty();
  thing_fx_textures(s, st, v, !useFlat);
  const Viewport vp = v->getViewport();
  const uint32_t w = (uint32_t)std::max(1, vp.left + (int)vp.width),
                 h = (uint32_t)std::max(1, vp.bottom + (int)vp.height);
  const auto renderLayer = [&](RenderTarget* target) {
    if (s.continuousRasterize && v && v->getScene())
      s.continuousRasterize(s, v->getScene(), v->getCamera(), v->getViewport());
    RenderTarget* const was = v->getRenderTarget();
    const Renderer::ClearOptions clearWas = s.renderer->getClearOptions();
    Renderer::ClearOptions clear = clearWas;
    clear.clearColor = {0, 0, 0, 0}, clear.clear = true, clear.discard = true;
    s.renderer->setClearOptions(clear);
    v->setRenderTarget(target);
    filament_render_offscreen(s, v);
    filament_sync_submit(s);
    v->setRenderTarget(was);
    s.renderer->setClearOptions(clearWas);
  };

  if (st.rack.empty()) {
    renderLayer(st.target);
    if (st.temporalMode > 0 && st.betweenTarget[0] &&
        screen_apply_temporal(s, st, st.shot, st.betweenTarget[0], w, h,
                              v ? &v->getCamera() : nullptr)) {
      st.seen = st.between[0];
    } else {
      st.seen = st.shot;
    }
    if (!st.depositField.empty() && st.seen)
      screen_deposit_field(s, st.depositField, st.seen, st.depositMode,
                           st.depositSemantics, w, h);
    if (owner) owner->cacheValid = false;
    return;
  }

  for (const auto& plugin : st.rack)
    if (plugin) plugin->refresh(s);
  st.allPointwiseTight =
      !st.hasExternalSteps() && !st.readsBehind && !st.wide &&
      std::all_of(st.fx.begin(), st.fx.end(), [](const ScreenFx* f) {
        return f && f->pointwise &&
               (f->preservesZeroAlpha || f->preservesAlpha);
      });

  const auto step_comp = [&](size_t stepIdx) -> const StepComposite* {
    return stepIdx < st.stepComposites.size() ? &st.stepComposites[stepIdx]
                                              : nullptr;
  };
  const auto step_auto_self = [&](size_t stepIdx,
                                  const FxPlugin& plugin) -> bool {
    if (st.isAdjustmentLayer) return false;
    if (const StepComposite* comp = step_comp(stepIdx);
        comp && comp->bgOpacity > 1e-4f)
      return true;
    const ScreenFx* fx = plugin.gpuFx();
    return fx && fx->fillsAlpha;
  };
  const bool step0OpaqueGenerator = [&]() {
    if (st.rack.empty() || !st.rack[0] || !st.rack[0]->caps().opaqueGenerator)
      return false;
    const StepComposite* comp = step_comp(0);
    if (comp && comp->opacity <= 1e-4f) return false;
    const bool autoSelf = step_auto_self(0, *st.rack[0]);
    return !(comp ? comp->active(autoSelf) : autoSelf);
  }();
  uint64_t fullKey = 0;
  const bool hasAnimatedMaskEdge = std::any_of(
      st.stepComposites.begin(), st.stepComposites.end(), [](const StepComposite& c) {
        return c.maskEdgeMode >= 2 || c.collapseMode != 0;
      });
  const bool canCache =
      owner && owner->cacheEligible && st.allExternalCacheable() &&
      (!owner->cacheNeedsGeneratorHead || step0OpaqueGenerator) &&
      st.dualCollapseMode == 0 && st.temporalMode == 0 &&
      st.depositField.empty() && !hasAnimatedMaskEdge &&
      st.between[0] && st.between[0]->getWidth() == w &&
      st.between[0]->getHeight() == h;
  if (canCache) {
    fullKey = owner->cacheBaseKey;
    fnv1a64_mix(fullKey, &w, sizeof(w));
    fnv1a64_mix(fullKey, &h, sizeof(h));
    for (const auto& plugin : st.rack)
      if (plugin) plugin->mixCacheKey(s, numbers, fullKey);
    for (ScreenFx* fx : st.fx) {
      const auto stampTicks = fx->stamp.time_since_epoch().count();
      fnv1a64_mix(fullKey, &stampTicks, sizeof(stampTicks));
      fnv1a64_mix(fullKey, &fx->gpuPass, sizeof(fx->gpuPass));
      fnv1a64_mix(fullKey, &fx->fillsAlpha, sizeof(fx->fillsAlpha));
      if (fx->bytes > 0) {
        std::copy(fx->source ? st.own : st.frame,
                  (fx->source ? st.own : st.frame) + 4, fx->frame);
        std::copy(fx->frame, fx->frame + 4, fx->pass);
        fx->paramBuf.resize(fx->bytes / 4);
        screen_fill_parameters(s, *fx, numbers, fx->paramBuf.data(), 0, w, h);
        fx->paramBufFrame = s.frameCount;
        fx->paramBufW = w;
        fx->paramBufH = h;
        fx->paramBufPass = 0;
        if (fx->usesTime || !fx->hasTimeFields) {
          fnv1a64_mix(fullKey, fx->paramBuf.data(), fx->bytes);
        } else {
          const size_t nFloats = fx->bytes / 4;
          for (size_t fi = 0; fi < nFloats; ++fi) {
            const bool skip =
                fi < 64
                    ? ((fx->timeSkipBits >> fi) & 1ull) != 0
                    : (fi < fx->timeSkipMask.size() && fx->timeSkipMask[fi] != 0);
            if (!skip) fnv1a64_mix(fullKey, &fx->paramBuf[fi], sizeof(float));
          }
        }
      }
    }
    fnv1a64_mix(fullKey, &st.isAdjustmentLayer, sizeof(st.isAdjustmentLayer));
    fnv1a64_mix(fullKey, &st.dualActive, sizeof(st.dualActive));
    fnv1a64_mix(fullKey, &st.dualSplit, sizeof(st.dualSplit));
    fnv1a64_mix(fullKey, &st.dualU, sizeof(st.dualU));
    for (float sw : st.stepWeights) fnv1a64_mix(fullKey, &sw, sizeof(sw));
    for (const StepComposite& c : st.stepComposites) {
      fnv1a64_mix(fullKey, &c.maskMode, sizeof(c.maskMode));
      fnv1a64_mix(fullKey, &c.maskAuto, sizeof(c.maskAuto));
      fnv1a64_mix(fullKey, &c.maskInvert, sizeof(c.maskInvert));
      fnv1a64_mix(fullKey, &c.outputMode, sizeof(c.outputMode));
      fnv1a64_mix(fullKey, &c.outputInvert, sizeof(c.outputInvert));
      fnv1a64_mix(fullKey, c.bgColor, sizeof(c.bgColor));
      fnv1a64_mix(fullKey, &c.bgOpacity, sizeof(c.bgOpacity));
      fnv1a64_mix(fullKey, &c.blendMode, sizeof(c.blendMode));
      fnv1a64_mix(fullKey, &c.opacity, sizeof(c.opacity));
      fnv1a64_mix(fullKey, &c.collapseMode, sizeof(c.collapseMode));
      fnv1a64_mix(fullKey, &c.collapseScale, sizeof(c.collapseScale));
      fnv1a64_mix(fullKey, &c.maskEdgeMode, sizeof(c.maskEdgeMode));
      fnv1a64_mix(fullKey, &c.maskLift, sizeof(c.maskLift));
      fnv1a64_mix(fullKey, c.maskFieldName.data(), c.maskFieldName.size());
      fnv1a64_mix(fullKey, &c.externalMask, sizeof(c.externalMask));
    }
    if (owner->cacheValid && st.seen == st.between[0] && owner->cacheW == w &&
        owner->cacheH == h && owner->cacheLastKey == fullKey) {
      return;
    }
  } else if (owner) {
    owner->cacheValid = false;
  }

  const auto is_bypassed = [&](const ScreenFx& fx) -> bool {
    if (fx.bypassField < 0 || (size_t)fx.bypassField >= fx.fields.size())
      return false;
    const ScreenFx::Field& f = fx.fields[(size_t)fx.bypassField];
    const float val =
        (fx.paramValsFrame == s.frameCount && f.useCachedVal)
            ? f.paramVal[0]
            : (float)numbers(fx.numbers_key(), f.paramNames[0], f.usual[0]);
    return val <= fx.bypassBelow;
  };
  struct ActiveStep {
    FxPlugin* plugin = nullptr;
    size_t stepIdx = 0;
    bool compActive = false;
    bool autoSelf = false;
    float weight = 1.f;
    float tailOpacity = 1.f;
    WGPUTexture liftField = nullptr;
    float liftU = 0.f;
    float liftDir = 1.f;
    bool extLift = false;
  };
  std::vector<ActiveStep> active;
  active.reserve(st.rack.size());
  for (size_t si = 0; si < st.rack.size(); ++si) {
    FxPlugin* plugin = st.rack[si].get();
    if (!plugin) continue;
    const float weight =
        si < st.stepWeights.size() ? std::clamp(st.stepWeights[si], 0.f, 1.f)
                                   : 1.f;
    if (weight <= 1e-4f) continue;
    const StepComposite* comp = step_comp(si);
    if (comp && comp->opacity <= 1e-4f) continue;
    const bool autoSelf = step_auto_self(si, *plugin);
    bool compActive = comp ? comp->active(autoSelf) : autoSelf;
    float tailOpacity = 1.f;
    bool extLift = false;
    if (ScreenFx* fx = plugin->gpuFx()) {
      if (comp && comp->maskLift &&
          comp->resolvedMask(autoSelf) == StepComposite::MaskExternal &&
          fx->strengthField >= 0) {
        uint32_t liftOff = 0, liftBytes = 0;
        const bool hasLiftSource =
            !comp->maskFieldName.empty()
                ? (comp->maskFieldName == "depth" ||
                   screen_read_deposited_field_wgpu(s, comp->maskFieldName) !=
                       nullptr)
                : (comp->externalMask != nullptr ||
                   comp->externalMaskMesh != nullptr);
        if (hasLiftSource && screen_lifted_pass(s, *fx, liftOff, liftBytes)) {
          extLift = true;
          compActive =
              comp->outputMode != StepComposite::OutputEffect ||
              comp->bgOpacity > 1e-4f ||
              comp->blendMode != StepComposite::BlendNormal;
        }
      }
      if (!extLift && weight >= 0.9999f && !compActive && is_bypassed(*fx))
        continue;
      if (weight < 0.9999f) {
        if (fx->strengthField < 0) {
          tailOpacity = weight;
          compActive = true;
        } else if (fx->bypassField < 0 && fx->strengthNeutral > 0.f &&
                   weight < 0.12f) {
          // Smooth micro-landing only in the final 12% for shaders whose
          // parameter minimum is non-zero (e.g. halftone cell=2).
          tailOpacity = weight / 0.12f;
          compActive = true;
        }
      }
    } else if (weight < 0.9999f) {
      tailOpacity = weight;
      compActive = true;
    }
    active.push_back(
        {plugin, si, compActive, autoSelf, weight, tailOpacity, nullptr, 0.f,
         1.f, extLift});
  }
  const bool doDual =
      st.dualActive && st.dualU > 1e-4f && st.dualU < 1.f - 1e-4f &&
      st.dualSplit <= st.rack.size();
  // During causal timeline roll-up of intermediate frames (f < target), trailing
  // stateless effects after the last NEEDS_FEEDBACK step do not affect future
  // frames — skip them until the target frame renders (3x faster multi-stage chains).
  if (!doDual && s.rollingUp && !s.backdropRead && st.temporalMode == 0 &&
      st.depositField.empty() && !active.empty()) {
    int lastFb = -1;
    for (int i = 0; i < (int)active.size(); ++i)
      if (active[(size_t)i].plugin &&
          active[(size_t)i].plugin->caps().needsFeedback)
        lastFb = i;
    if (lastFb >= 0 && lastFb + 1 < (int)active.size())
      active.resize((size_t)lastFb + 1);
  }
  if (active.empty()) {
    if (st.temporalMode > 0) {
      if (useFlat) {
        PooledLayerSlot* tmp =
            screen_pool_acquire_layer(s, w, h, false, !st.hasExternalSteps());
        if (tmp) {
          screen_blit_flat(s, owner->flatTex, tmp->colorTarget, w, h,
                           owner->flatRect, owner->flatWash, /*toLinear=*/true);
          screen_apply_temporal(s, st, tmp->tex, st.betweenTarget[0], w, h,
                                v ? &v->getCamera() : nullptr);
          screen_pool_release_layer(s, tmp);
        }
      } else {
        renderLayer(st.target);
        screen_apply_temporal(s, st, st.shot, st.betweenTarget[0], w, h,
                              v ? &v->getCamera() : nullptr);
      }
      st.seen = st.between[0];
      if (!st.depositField.empty() && st.seen)
        screen_deposit_field(s, st.depositField, st.seen, st.depositMode,
                             st.depositSemantics, w, h);
      if (owner) owner->cacheValid = false;
      return;
    }
    if (useFlat) {
      screen_blit_flat(s, owner->flatTex, st.betweenTarget[0], w, h,
                       owner->flatRect, owner->flatWash, /*toLinear=*/true);
    } else {
      renderLayer(st.target);
      screen_place(s, st.shot, st.betweenTarget[0], w, h, nullptr);
    }
    st.seen = st.between[0];
    if (!st.depositField.empty() && st.seen)
      screen_deposit_field(s, st.depositField, st.seen, st.depositMode,
                           st.depositSemantics, w, h);
    if (canCache) {
      owner->cacheValid = true;
      owner->cacheLastKey = fullKey;
      owner->cacheW = w;
      owner->cacheH = h;
    }
    return;
  }

  struct PlanStep {
    enum Kind { ToSrgb, FlatBlit, Fused, Plugin, ToLinear } kind;
    std::vector<ScreenFx*> fusedNodes;
    FxPlugin* plugin = nullptr;
    bool foldSrgb = false, foldLinear = false, foldFlat = false;
    size_t stepIdx = 0;
    bool compActive = false;
    bool autoSelf = false;
    float weight = 1.f;
    float tailOpacity = 1.f;
    WGPUTexture liftField = nullptr;
    float liftU = 0.f;
    float liftDir = 1.f;
    bool extLift = false;
  };
  const bool wantHdr = !st.hasExternalSteps();
  PooledLayerSlot* backdropSlot = nullptr;
  st.backdropSrgb = nullptr;
  if (st.backdropTex) {
    const bool needsBackdrop = std::any_of(
        active.begin(), active.end(), [](const ActiveStep& a) {
          return a.plugin->caps().hasEndImage ||
                 a.plugin->caps().readsBackdropDirect;
        });
    if (needsBackdrop) {
      backdropSlot = screen_pool_acquire_layer(s, w, h, false, wantHdr);
      if (backdropSlot) {
        static const float kIdentityH[12] = {1, 0, 0, 0, 0, 1,
                                             0, 0, 0, 0, 1, 0};
        screen_project_backdrop(
            s, st.backdropTex, backdropSlot->colorTarget, w, h,
            st.hasBackdropHomography ? st.backdropHomography : kIdentityH,
            s.toneKeep);
        st.backdropSrgb = backdropSlot->tex;
      }
    }
  }
  const auto run_subchain = [&](const std::vector<ActiveStep>& sub,
                                bool sourceReady, RenderTarget* finalRt,
                                Texture* finalTex,
                                SharedImage* finalSh) -> bool {
    if (sub.empty()) {
      if (useFlat) {
        screen_blit_flat(s, owner->flatTex, finalRt, w, h, owner->flatRect,
                         owner->flatWash, /*toLinear=*/true);
      } else {
        if (!sourceReady) renderLayer(st.target);
        screen_place(s, st.shot, finalRt, w, h, nullptr);
      }
      return true;
    }
    const bool headIsOpaqueGenerator =
        !sub.empty() && !sub[0].compActive &&
        sub[0].plugin->caps().opaqueGenerator;
    const bool anyLinear = std::any_of(sub.begin(), sub.end(), [](const ActiveStep& a) {
      const ScreenFx* fx = a.plugin ? a.plugin->gpuFx() : nullptr;
      return fx && fx->linearSpace;
    });
    std::vector<PlanStep> plan;
    if (anyLinear) {
      bool inLinear = !useFlat;
      if (useFlat && !headIsOpaqueGenerator) {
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
        plan.push_back({PlanStep::Plugin, {}, sub[i].plugin, false, false,
                        false, sub[i].stepIdx, sub[i].compActive,
                        sub[i].autoSelf, sub[i].weight, sub[i].tailOpacity,
                        sub[i].liftField, sub[i].liftU, sub[i].liftDir,
                        sub[i].extLift});
        inLinear = wantsLin;
      }
      if (!inLinear) plan.push_back({PlanStep::ToLinear});
    } else {
      bool srgbFolded = false, linearFolded = false;
      for (size_t i = 0; i < sub.size();) {
        if (ScreenFx* fx = sub[i].plugin->gpuFx();
            fx && !sub[i].compActive && sub[i].weight >= 0.9999f &&
            !sub[i].liftField && !sub[i].extLift && fx->pointwise) {
          std::vector<ScreenFx*> nodes;
          size_t j = i;
          while (j < sub.size()) {
            ScreenFx* nextFx = sub[j].plugin->gpuFx();
            if (!nextFx || sub[j].compActive || sub[j].weight < 0.9999f ||
                sub[j].liftField || sub[j].extLift || !nextFx->pointwise)
              break;
            nodes.push_back(nextFx);
            ++j;
          }
          const bool atStart = (i == 0);
          const bool atEnd = (j == sub.size());
          if (atStart || atEnd || nodes.size() >= 2) {
            if (atStart) srgbFolded = true;
            if (atEnd) linearFolded = true;
            plan.push_back({PlanStep::Fused, std::move(nodes), nullptr,
                            atStart && !useFlat, atEnd, atStart && useFlat, 0,
                            false, false, 1.f, 1.f, nullptr, 0.f, 1.f, false});
          } else {
            for (size_t k = i; k < j; ++k)
              plan.push_back({PlanStep::Plugin, {}, sub[k].plugin, false, false,
                              false, sub[k].stepIdx, false, false, sub[k].weight,
                              sub[k].tailOpacity, sub[k].liftField, sub[k].liftU,
                              sub[k].liftDir, sub[k].extLift});
          }
          i = j;
          continue;
        }
        plan.push_back({PlanStep::Plugin, {}, sub[i].plugin, false, false, false,
                        sub[i].stepIdx, sub[i].compActive, sub[i].autoSelf,
                        sub[i].weight, sub[i].tailOpacity, sub[i].liftField,
                        sub[i].liftU, sub[i].liftDir, sub[i].extLift});
        ++i;
      }
      if (!srgbFolded && !headIsOpaqueGenerator)
        plan.insert(plan.begin(),
                    {useFlat ? PlanStep::FlatBlit : PlanStep::ToSrgb});
      if (!linearFolded) plan.push_back({PlanStep::ToLinear});
    }

    const bool usesDirectDawn = std::any_of(
        sub.begin(), sub.end(),
        [](const ActiveStep& a) { return a.plugin->caps().wantsBottomLeft; });
    if (!sourceReady && !useFlat && !headIsOpaqueGenerator) {
      renderLayer(st.target);
    }
    PooledLayerSlot* scratchSlot =
        plan.size() > 1 ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                        : nullptr;
    Texture* cur =
        headIsOpaqueGenerator ? nullptr : (useFlat ? owner->flatTex : st.shot);
    const size_t total = plan.size();
    if (!finalTex || !finalRt || (total > 1 && !scratchSlot)) {
      if (scratchSlot) screen_pool_release_layer(s, scratchSlot);
      return false;
    }
    Texture* layerDepth = (!useFlat && !headIsOpaqueGenerator && st.shotSlot &&
                           st.shotSlot->withDepth)
                              ? screen_pool_depth(s, w, h)
                              : s.behindDepth;
    for (size_t k = 0; k < total; ++k) {
      const bool toOut = ((total - k) % 2) == 1;
      RenderTarget* destRt = toOut ? finalRt : scratchSlot->colorTarget;
      Texture* destTex = toOut ? finalTex : scratchSlot->tex;
      SharedImage* curSh = screen_pool_find_shared(s, cur);
      SharedImage* destSh =
          toOut ? finalSh
                : (scratchSlot ? scratchSlot->shared.get() : nullptr);
      const bool nextWantsBL =
          (k + 1 < total) && plan[k + 1].kind == PlanStep::Plugin &&
          plan[k + 1].plugin && plan[k + 1].plugin->caps().wantsBottomLeft;
      const PlanStep& step = plan[k];
      switch (step.kind) {
        case PlanStep::ToSrgb:
          if (usesDirectDawn && curSh && destSh) {
            screen_tone_shared(s, *curSh, *destSh, true,
                               nextWantsBL ? SharedImageOrigin::BottomLeft
                                           : SharedImageOrigin::TopLeft);
          } else {
            screen_tone(s, cur, destRt, w, h, true);
          }
          break;
        case PlanStep::FlatBlit:
          screen_blit_flat(s, cur, destRt, w, h, owner->flatRect,
                           owner->flatWash, /*toLinear=*/false);
          if (usesDirectDawn) filament_sync_submit(s);
          break;
        case PlanStep::ToLinear:
          if (usesDirectDawn && curSh && destSh) {
            screen_tone_shared(s, *curSh, *destSh, false,
                               SharedImageOrigin::TopLeft);
          } else {
            screen_tone(s, cur, destRt, w, h, false);
          }
          break;
        case PlanStep::Fused: {
          const size_t n = step.fusedNodes.size();
          if (!screen_draw_fused(
                  s, st, step.fusedNodes.data(), n, step.foldSrgb,
                  step.foldLinear, cur, destRt, numbers, w, h, false,
                  step.foldFlat ? owner->flatRect : nullptr,
                  step.foldFlat ? owner->flatWash : nullptr)) {
            PooledLayerSlot* tmp =
                screen_pool_acquire_layer(s, w, h, false, wantHdr);
            Texture* fCur = cur;
            const size_t subTotal =
                n + ((step.foldSrgb || step.foldFlat) ? 1 : 0) +
                (step.foldLinear ? 1 : 0);
            size_t subIdx = 0;
            const auto subDest = [&]() -> std::pair<RenderTarget*, Texture*> {
              const bool landOnDest = ((subTotal - subIdx) % 2) == 1;
              ++subIdx;
              if (landOnDest && fCur != destTex) return {destRt, destTex};
              if (tmp && fCur != tmp->tex) return {tmp->colorTarget, tmp->tex};
              if (scratchSlot && fCur != scratchSlot->tex)
                return {scratchSlot->colorTarget, scratchSlot->tex};
              return {finalRt, finalTex};
            };
            if (step.foldFlat) {
              auto [rt, tx] = subDest();
              screen_blit_flat(s, fCur, rt, w, h, owner->flatRect,
                               owner->flatWash, /*toLinear=*/false);
              fCur = tx;
            } else if (step.foldSrgb) {
              auto [rt, tx] = subDest();
              screen_tone(s, fCur, rt, w, h, true);
              fCur = tx;
            }
            for (ScreenFx* node : step.fusedNodes) {
              auto [rt, tx] = subDest();
              node->othersNow.clear();
              screen_draw(s, st, *node, fCur, rt, numbers, w, h);
              fCur = tx;
            }
            if (step.foldLinear) {
              auto [rt, tx] = subDest();
              screen_tone(s, fCur, rt, w, h, false);
              fCur = tx;
            }
            if (tmp) screen_pool_release_layer(s, tmp);
          }
          break;
        }
        case PlanStep::Plugin: {
          PooledLayerSlot* compSlot =
              step.compActive
                  ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                  : nullptr;
          RenderTarget* stepDest = compSlot ? compSlot->colorTarget : destRt;
          SharedImage* inSh = screen_pool_find_shared(s, cur);
          SharedImage* outSh =
              compSlot ? compSlot->shared.get()
                       : (toOut ? finalSh
                                : (scratchSlot ? scratchSlot->shared.get()
                                               : nullptr));
          // Apply per-step physical strength scaling (zero-ghost serial cascade /
          // sandwich homotopy) and force uniform refill when two slots share one
          // compiled ScreenFx instance at different weights (e.g. A(1-u)|B|A(u)).
          ScreenFx* gpuFx = step.plugin->gpuFx();
          const float prevScale = gpuFx ? gpuFx->strengthScale : 1.f;
          WGPUTexture prevLift = gpuFx ? gpuFx->liftFieldWgpu : nullptr;
          const float prevLiftU = gpuFx ? gpuFx->liftU : 0.f;
          const float prevLiftDir = gpuFx ? gpuFx->liftDir : 1.f;
          PooledTarget* extLiftTarget = nullptr;
          PooledLayerSlot* extLiftMeshSlot = nullptr;
          if (gpuFx && step.liftField && gpuFx->strengthField >= 0) {
            gpuFx->liftFieldWgpu = step.liftField;
            gpuFx->liftU = step.liftU;
            gpuFx->liftDir = step.liftDir;
          } else if (gpuFx && step.extLift && gpuFx->strengthField >= 0) {
            const StepComposite* ec = step_comp(step.stepIdx);
            WGPUTexture extLiftW = nullptr;
            if (ec) {
              if (!ec->maskFieldName.empty()) {
                if (ec->maskFieldName == "depth") {
                  extLiftTarget = screen_pool_acquire_target(s, w, h, true);
                  if (extLiftTarget && extLiftTarget->wgpu &&
                      screen_unpack_depth_to_wgpu(s, layerDepth,
                                                  extLiftTarget->wgpu))
                    extLiftW = extLiftTarget->wgpu;
                } else {
                  extLiftW =
                      screen_read_deposited_field_wgpu(s, ec->maskFieldName);
                }
              } else if (ec->externalMask) {
                extLiftTarget = screen_pool_acquire_target(s, w, h, true);
                if (extLiftTarget && extLiftTarget->wgpu &&
                    screen_project_mask_to_wgpu(s, ec->externalMask,
                                                extLiftTarget->wgpu,
                                                ec->maskHomography)) {
                  extLiftW = extLiftTarget->wgpu;
                }
              } else if (ec->externalMaskMesh && v) {
                extLiftMeshSlot =
                    screen_pool_acquire_layer(s, w, h, false, false);
                if (extLiftMeshSlot &&
                    screen_render_mesh_mask(s, ec->externalMaskMesh,
                                            ec->externalMaskPlace,
                                            &v->getCamera(),
                                            extLiftMeshSlot->colorTarget, w,
                                            h)) {
                  extLiftW = stage_wgpu_of(s, extLiftMeshSlot->tex);
                }
              }
              if (extLiftW) {
                gpuFx->liftFieldWgpu = extLiftW;
                gpuFx->liftU = ec->opacity * step.weight;
                gpuFx->liftDir = ec->maskInvert ? -2.f : 2.f;
              }
            }
          } else if (gpuFx && step.weight < 0.9999f &&
                     gpuFx->strengthField >= 0) {
            gpuFx->strengthScale = step.weight;
            gpuFx->paramBufFrame = 0;
          }
          step.plugin->process(FxProcessContext{
              s, st, cur, layerDepth, stepDest, w, h, numbers, textures,
              owner ? owner->workerMesh : nullptr,
              owner ? owner->workerMeshModel : math::mat4{}, false, inSh,
              outSh});
          if (extLiftTarget) screen_pool_release_target(s, extLiftTarget);
          if (extLiftMeshSlot) screen_pool_release_layer(s, extLiftMeshSlot);
          if (gpuFx) {
            gpuFx->liftFieldWgpu = prevLift;
            gpuFx->liftU = prevLiftU;
            gpuFx->liftDir = prevLiftDir;
            if (step.weight < 0.9999f && gpuFx->strengthField >= 0 &&
                !step.liftField && !step.extLift) {
              gpuFx->strengthScale = prevScale;
              gpuFx->paramBufFrame = 0;
            }
          }
          if (compSlot) {
            static const StepComposite kDefaultComp;
            const StepComposite* c = step_comp(step.stepIdx);
            StepComposite comp = c ? *c : kDefaultComp;
            if (step.extLift) {
              comp.maskAuto = false;
              comp.maskMode = StepComposite::MaskNone;
              comp.opacity = 1.f;
            }
            if (step.tailOpacity < 0.9999f) comp.opacity *= step.tailOpacity;
            PooledLayerSlot* maskSlot = nullptr;
            Texture* maskTex = comp.externalMask;
            if (!maskTex && !comp.maskFieldName.empty() &&
                comp.resolvedMask(step.autoSelf) ==
                    StepComposite::MaskExternal) {
              if (comp.maskFieldName == "depth") {
                maskSlot = screen_pool_acquire_layer(s, w, h, false, true);
                if (maskSlot &&
                    screen_unpack_depth_to_wgpu(
                        s, layerDepth, stage_wgpu_of(s, maskSlot->tex))) {
                  maskTex = maskSlot->tex;
                }
              } else {
                maskTex =
                    screen_read_deposited_field_tex(s, comp.maskFieldName);
              }
            }
            if (!maskTex && comp.externalMaskMesh &&
                comp.resolvedMask(step.autoSelf) ==
                    StepComposite::MaskExternal &&
                v) {
              maskSlot = screen_pool_acquire_layer(s, w, h, false, false);
              if (maskSlot &&
                  screen_render_mesh_mask(s, comp.externalMaskMesh,
                                          comp.externalMaskPlace,
                                          &v->getCamera(),
                                          maskSlot->colorTarget, w, h)) {
                maskTex = maskSlot->tex;
              }
            }
            screen_composite(s, cur, compSlot->tex, maskTex, destRt, w, h, comp,
                             step.autoSelf);
            if (maskSlot) screen_pool_release_layer(s, maskSlot);
            screen_pool_release_layer(s, compSlot);
          }
          break;
        }
      }
      cur = destTex;
    }
    if (scratchSlot) screen_pool_release_layer(s, scratchSlot);
    return true;
  };

  PooledLayerSlot* temporalInSlot =
      st.temporalMode > 0 ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                          : nullptr;
  RenderTarget* const chainFinalRt =
      temporalInSlot ? temporalInSlot->colorTarget : st.betweenTarget[0];
  Texture* const chainFinalTex =
      temporalInSlot ? temporalInSlot->tex : st.between[0];
  SharedImage* const chainFinalSh =
      temporalInSlot ? temporalInSlot->shared.get()
                     : (st.outSlot ? st.outSlot->shared.get() : nullptr);

  bool ok = false;
  if (doDual) {
    std::vector<ActiveStep> chainA, chainB;
    for (const ActiveStep& a : active) {
      if (a.stepIdx < st.dualSplit)
        chainA.push_back(a);
      else
        chainB.push_back(a);
    }
    // Render the layer source once so both chains read the identical input.
    if (!useFlat) renderLayer(st.target);
    PooledLayerSlot* slotA = screen_pool_acquire_layer(s, w, h, false, wantHdr);
    PooledLayerSlot* slotB = screen_pool_acquire_layer(s, w, h, false, wantHdr);
    if (slotA && slotB && chainFinalRt) {
      if (st.dualCollapseMode == 5) {
        // Host-Compiler Spatial Lifting: render A and B as spatial fields, then
        // cascade A_lifted(driven by B) -> B_lifted(driven by A) via Tint AST.
        const bool okA = run_subchain(chainA, /*sourceReady=*/true,
                                      slotA->colorTarget, slotA->tex,
                                      slotA->shared.get());
        const bool okB = run_subchain(chainB, /*sourceReady=*/true,
                                      slotB->colorTarget, slotB->tex,
                                      slotB->shared.get());
        if (okA && okB) {
          WGPUTexture fieldA = stage_wgpu_of(s, slotA->tex);
          WGPUTexture fieldB = stage_wgpu_of(s, slotB->tex);
          std::vector<ActiveStep> lifted;
          lifted.reserve(chainA.size() + chainB.size());
          for (ActiveStep step : chainA) {
            ScreenFx* fx = step.plugin ? step.plugin->gpuFx() : nullptr;
            if (fx && fx->strengthField >= 0 && fieldB) {
              step.liftField = fieldB;
              step.liftU = st.dualU;
              step.liftDir = -1.f;
              if (fx->bypassField < 0 && fx->strengthNeutral > 1.01f &&
                  st.dualU > 0.90f) {
                step.tailOpacity = (1.f - st.dualU) / 0.10f;
                step.compActive = true;
              }
            } else {
              step.weight = 1.f - st.dualU;
              step.tailOpacity = 1.f - st.dualU;
              step.compActive = true;
            }
            lifted.push_back(step);
          }
          for (ActiveStep step : chainB) {
            ScreenFx* fx = step.plugin ? step.plugin->gpuFx() : nullptr;
            if (fx && fx->strengthField >= 0 && fieldA) {
              step.liftField = fieldA;
              step.liftU = st.dualU;
              step.liftDir = 1.f;
              if (fx->bypassField < 0 && fx->strengthNeutral > 1.01f &&
                  st.dualU < 0.10f) {
                step.tailOpacity = st.dualU / 0.10f;
                step.compActive = true;
              }
            } else {
              step.weight = st.dualU;
              step.tailOpacity = st.dualU;
              step.compActive = true;
            }
            lifted.push_back(step);
          }
          ok = run_subchain(lifted, /*sourceReady=*/true, chainFinalRt,
                            chainFinalTex, chainFinalSh);
        }
      } else if (st.dualCollapseMode == 6) {
        // Host-Pipeline Non-Commutative Causal Inversion: evaluate both
        // A(1-u)->B(u) and B(u)->A(1-u) and split on their commutator via Ising.
        const auto apply_weight = [](ActiveStep step, float wVal) {
          step.weight = wVal;
          ScreenFx* fx = step.plugin ? step.plugin->gpuFx() : nullptr;
          if (!fx || fx->strengthField < 0) {
            step.tailOpacity = wVal;
            step.compActive = true;
          } else if (fx->bypassField < 0 && fx->strengthNeutral > 0.f &&
                     wVal < 0.12f) {
            step.tailOpacity = wVal / 0.12f;
            step.compActive = true;
          }
          return step;
        };
        std::vector<ActiveStep> chainAB, chainBA;
        chainAB.reserve(chainA.size() + chainB.size());
        chainBA.reserve(chainA.size() + chainB.size());
        for (const ActiveStep& a : chainA)
          chainAB.push_back(apply_weight(a, 1.f - st.dualU));
        for (const ActiveStep& b : chainB)
          chainAB.push_back(apply_weight(b, st.dualU));
        for (const ActiveStep& b : chainB)
          chainBA.push_back(apply_weight(b, st.dualU));
        for (const ActiveStep& a : chainA)
          chainBA.push_back(apply_weight(a, 1.f - st.dualU));
        const bool okAB = run_subchain(chainAB, /*sourceReady=*/true,
                                       slotA->colorTarget, slotA->tex,
                                       slotA->shared.get());
        const bool okBA = run_subchain(chainBA, /*sourceReady=*/true,
                                       slotB->colorTarget, slotB->tex,
                                       slotB->shared.get());
        if (okAB && okBA) {
          StepComposite blend;
          blend.maskAuto = false;
          blend.maskMode = StepComposite::MaskNone;
          blend.opacity = 0.5f;
          blend.collapseMode = 2;
          screen_composite(s, slotA->tex, slotB->tex, nullptr, chainFinalRt, w,
                           h, blend, /*autoSelf=*/false);
          ok = true;
        }
      } else {
        const bool okA = run_subchain(chainA, /*sourceReady=*/true,
                                      slotA->colorTarget, slotA->tex,
                                      slotA->shared.get());
        const bool okB = run_subchain(chainB, /*sourceReady=*/true,
                                      slotB->colorTarget, slotB->tex,
                                      slotB->shared.get());
        if (okA && okB) {
          StepComposite blend;
          blend.maskAuto = false;
          blend.maskMode = StepComposite::MaskNone;
          blend.opacity = st.dualU;
          blend.collapseMode = st.dualCollapseMode;
          screen_composite(s, slotA->tex, slotB->tex, nullptr, chainFinalRt, w,
                           h, blend, /*autoSelf=*/false);
          ok = true;
        }
      }
    }
    if (slotA) screen_pool_release_layer(s, slotA);
    if (slotB) screen_pool_release_layer(s, slotB);
  } else {
    ok = run_subchain(active, /*sourceReady=*/false, chainFinalRt,
                      chainFinalTex, chainFinalSh);
  }

  if (temporalInSlot) {
    if (ok && st.betweenTarget[0]) {
      ok = screen_apply_temporal(s, st, temporalInSlot->tex,
                                 st.betweenTarget[0], w, h,
                                 v ? &v->getCamera() : nullptr);
    }
    screen_pool_release_layer(s, temporalInSlot);
  }

  st.backdropSrgb = nullptr;
  if (backdropSlot) screen_pool_release_layer(s, backdropSlot);
  if (!ok) return;
  st.seen = st.between[0];
  if (!st.depositField.empty() && st.seen)
    screen_deposit_field(s, st.depositField, st.seen, st.depositMode,
                         st.depositSemantics, w, h);
  if (canCache) {
    owner->cacheValid = true;
    owner->cacheLastKey = fullKey;
    owner->cacheW = w;
    owner->cacheH = h;
  }
}

namespace {
// Creates the view a layer is drawn alone in. It follows the offscreen view of
// samples/rendertarget.cpp: a scene of its own, a camera that follows the
// stage's, and post-processing off, since the stage's own view applies it once
// over everything.
View* thing_fx_view(Stage& s, ThingFx& e) {
  View* v = s.engine->createView();
  v->setScene(s.engine->createScene());
  v->getScene()->setIndirectLight(s.scene->getIndirectLight());
  e.eye = utils::EntityManager::get().create();
  e.camera = s.engine->createCamera(e.eye);
  v->setCamera(e.camera);
  v->setViewport(s.view->getViewport());
  v->setPostProcessingEnabled(false);
  // Both layer groups of the stage are visible, as in the stage's own view.
  v->setVisibleLayers(0x03, 0x03);
  v->setBlendMode(View::BlendMode::TRANSLUCENT);
  return v;
}
}  // namespace

void thing_fx_into(Stage& s, ThingFx& e, Scene* into) {
  Scene* const to = into ? into : s.scene;
  // Renderables created since then in the stage's scene are moved too.
  const auto moveMesh = [&](const Mesh* m) {
    if (!m) return;
    for (size_t idx : stage_renderables_for(s, m)) {
      const Stage::Renderable& built = s.renderables[idx];
      if (!to->hasEntity(built.thing)) {
        (e.in ? e.in : s.scene)->remove(built.thing);
        s.scene->remove(built.thing);
        to->addEntity(built.thing);
      }
    }
  };
  moveMesh(e.sheet);
  moveMesh(e.solid);
  e.in = to == s.scene ? nullptr : to;
}

ThingFx& thing_fx_built(Stage& s, ThingFx& e, const std::string& lay,
                        bool world, bool shell) {
  if (e.view && e.lay == lay && e.world == world && e.shell == shell) return e;
  if (!e.view) e.view = thing_fx_view(s, e);
  thing_fx_into(s, e, s.scene);
  // A different way of lying needs the sheet made again.
  if (e.sheet) take_off(s, e.sheet), delete e.sheet;
  e.lay = lay, e.world = world, e.shell = shell;
  e.sheet = new Mesh;
  for (float2 c : {float2{-1, -1}, float2{1, -1}, float2{1, 1}, float2{-1, 1}})
    e.sheet->pos.push_back({c.x, c.y, 0.f}), e.sheet->nrm.push_back({0, 0, 1}),
        e.sheet->uv.push_back(c * 0.5f + 0.5f);
  e.sheet->idx = {0, 1, 2, 0, 2, 3};
  e.look = add(s, e.sheet,
               shell ? "effected_solid.filamat"
                     : (std::string(world ? "effected_world" : "effected") +
                        (lay.empty() ? "" : "_" + lay) + ".filamat")
                           .c_str(),
               {mat4f{}}, 1, world);
  // Only the material is wanted here, so the sheet itself is scaled to nothing.
  if (shell)
    move(s, e.sheet,
         [](int, const mat4f&) { return mat4f::scaling(float3{0.f}); });
  // Give it an image from the start, as the image.mat sample does. Filament
  // prepares every material instance before any view renders, and the layer's
  // own view is drawn first.
  e.look->setParameter("image", white_point(s), TextureSampler());
  // The place covers the whole stage until the layer is aimed.
  if (!world && !shell) e.look->setParameter("place", math::mat4f{});
  return e;
}

void thing_fx_off(Stage& s, ThingFx& e) {
  thing_fx_into(s, e, s.scene);
  screen_stack_off(s, e.st);
  if (e.sheet) take_off(s, e.sheet), delete e.sheet;
  if (e.solid) take_off(s, e.solid), delete e.solid;
  release_wgpu_texture(s.dawn.get(), e.coverWgpu);
  points_fx_free(e.points);
  if (e.grading) {
    if (e.view) e.view->setColorGrading(nullptr);
    s.engine->destroy(e.grading);
    e.grading = nullptr;
  }
  if (e.view) s.engine->destroy(e.view->getScene()), s.engine->destroy(e.view);
  if (e.camera)
    s.engine->destroyCameraComponent(e.eye),
        utils::EntityManager::get().destroy(e.eye);
  e = ThingFx{};
  stage_set_tone_keep(s, s.toneKeep, /*force=*/true);
}

namespace {

void stage_render_depth_prepass(Stage& s, ScreenStack& st) {
  if (!st.needsDepth() || !st.depth) return;
  const uint32_t w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (st.depthView &&
      (!st.depthColor || st.depthColor->getWidth() != w ||
       st.depthColor->getHeight() != h)) {
    s.engine->destroy(st.depthView), st.depthView = nullptr;
    if (st.depthTarget)
      s.engine->destroy(st.depthTarget), st.depthTarget = nullptr;
    if (st.depthColor)
      s.engine->destroy(st.depthColor), st.depthColor = nullptr;
  }
  if (!st.depthView) {
    st.depthColor = Texture::Builder()
                        .width(w)
                        .height(h)
                        .levels(1)
                        .usage(Texture::Usage::COLOR_ATTACHMENT)
                        .format(Texture::InternalFormat::RGBA8)
                        .build(*s.engine);
    st.depthTarget =
        RenderTarget::Builder()
            .texture(RenderTarget::AttachmentPoint::COLOR, st.depthColor)
            .texture(RenderTarget::AttachmentPoint::DEPTH, st.depth)
            .build(*s.engine);
    st.depthView = s.engine->createView();
    st.depthView->setScene(s.scene);
    st.depthView->setPostProcessingEnabled(false);
    st.depthView->setShadowingEnabled(false);
    st.depthView->setVisibleLayers(0xFF, 0xFF);
    st.depthView->setRenderTarget(st.depthTarget);
  }
  st.depthView->setCamera(&s.view->getCamera());
  st.depthView->setViewport(s.view->getViewport());
  s.renderer->render(st.depthView);
}

bool stage_ensure_shot_slot(Stage& s, ScreenStack& st, uint32_t w, uint32_t h,
                            bool wantHdr) {
  if (!st.shotSlot || st.shotSlot->w != w || st.shotSlot->h != h ||
      st.shotSlot->hdr != wantHdr) {
    if (st.shotSlot) {
      screen_pool_release_layer(s, st.shotSlot);
      st.shotSlot = nullptr;
      st.shot = nullptr;
      st.target = nullptr;
    }
    st.shotSlot = screen_pool_acquire_layer(s, w, h, true, wantHdr);
  }
  if (!st.shotSlot) return false;
  st.shot = st.shotSlot->tex;
  st.depth = screen_pool_depth(s, w, h);
  st.target = st.shotSlot->depthTarget ? st.shotSlot->depthTarget
                                       : st.shotSlot->colorTarget;
  s.view->setRenderTarget(st.target);
  s.drawTarget = st.shot;
  return true;
}

}  // namespace

void stage_effects(Stage& s, ScreenStack& st, const std::string& files,
                   ScreenNumbers numbers, ScreenTextures textures) {
  const uint32_t initW = (uint32_t)s.w, initH = (uint32_t)s.h;
  if (st.files == files) {
    if (!st.rack.empty())
      stage_ensure_shot_slot(s, st, initW, initH, !st.hasExternalSteps());
    return;
  }
  s.over = nullptr;
  s.vizOver = nullptr;
  s.drawTarget = nullptr;
  s.view->setRenderTarget(nullptr);
  thing_effects(s, st, files);
  if (st.rack.empty()) return;
  if (!stage_ensure_shot_slot(s, st, initW, initH, !st.hasExternalSteps()))
    return;
  // Optional Filament depth pre-pass runs inside Filament's frame ONLY when
  // a stage effect actually requires depth.
  if (st.needsDepth()) {
    s.over = [&s, &st] { stage_render_depth_prepass(s, st); };
  }
  // Viz Compositor phase: executes outside Filament's beginFrame/endFrame after
  // zero-stall CPU submit sync, passing SharedImages directly via SharedFence.
  s.vizOver = [&s, &st, numbers, textures] {
    screen_frame_begin(s);
    for (const auto& plugin : st.rack)
      if (plugin) plugin->refresh(s);
    if (st.needsDepth() && !s.over)
      s.over = [&s, &st] { stage_render_depth_prepass(s, st); };
    else if (!st.needsDepth() && s.over)
      s.over = nullptr;
    const uint32_t w = (uint32_t)s.w, h = (uint32_t)s.h;
    const bool wantHdr = !st.hasExternalSteps();
    if (!st.outSlot || st.outSlot->w != w || st.outSlot->h != h ||
        st.outSlot->hdr != wantHdr) {
      if (st.outSlot) screen_pool_release_layer(s, st.outSlot);
      st.outSlot = screen_pool_acquire_layer(s, w, h, false, wantHdr);
      st.between[0] = st.outSlot ? st.outSlot->tex : nullptr;
      st.betweenTarget[0] = st.outSlot ? st.outSlot->colorTarget : nullptr;
    }
    PooledLayerSlot* scratch =
        st.rack.size() > 1 ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                           : nullptr;
    struct StageRun {
      size_t from = 0, to = 0;
      std::vector<ScreenFx*> fusedNodes;
    };
    std::vector<StageRun> runs;
    runs.reserve(st.rack.size());
    for (size_t i = 0; i < st.rack.size();) {
      FxPlugin* p = st.rack[i].get();
      if (!p) {
        ++i;
        continue;
      }
      if (ScreenFx* fx = p->gpuFx(); fx && fx->pointwise && fx->sampler == 0) {
        std::vector<ScreenFx*> nodes;
        size_t j = i;
        while (j < st.rack.size()) {
          FxPlugin* pj = st.rack[j].get();
          ScreenFx* nextFx = pj ? pj->gpuFx() : nullptr;
          if (!nextFx || !nextFx->pointwise || nextFx->sampler != 0) break;
          nodes.push_back(nextFx);
          ++j;
        }
        if (nodes.size() >= 2) {
          runs.push_back({i, j, std::move(nodes)});
          i = j;
          continue;
        }
      }
      runs.push_back({i, i + 1, {}});
      ++i;
    }

    Texture* cur = st.shot;
    SharedImage* curShared =
        st.shotSlot ? st.shotSlot->shared.get() : nullptr;
    const auto nextSlot = [&]() -> PooledLayerSlot* {
      if (st.outSlot && cur != st.outSlot->tex) return st.outSlot;
      if (scratch && cur != scratch->tex) return scratch;
      return st.outSlot;
    };
    const auto ensureTopLeft = [&]() {
      if (curShared && curShared->origin() == SharedImageOrigin::BottomLeft) {
        if (PooledLayerSlot* flipSlot = nextSlot();
            flipSlot && flipSlot->shared &&
            screen_copy_shared(s, *curShared, *flipSlot->shared,
                               SharedImageOrigin::TopLeft)) {
          cur = flipSlot->tex;
          curShared = flipSlot->shared.get();
        }
      }
    };

    for (size_t r = 0; r < runs.size(); ++r) {
      const StageRun& run = runs[r];
      const bool lastRun = (r + 1 == runs.size());
      if (run.fusedNodes.size() >= 2) {
        ensureTopLeft();
        const bool directToOut = lastRun && !s.rollingUp && s.out &&
                                 s.outShared && !s.vizLastly;
        PooledLayerSlot* dstSlot = directToOut ? nullptr : nextSlot();
        RenderTarget* destRt =
            directToOut ? s.out : (dstSlot ? dstSlot->colorTarget : nullptr);
        SharedImage* destShared =
            directToOut ? s.outShared
                        : (dstSlot ? dstSlot->shared.get() : nullptr);
        if (destRt &&
            screen_draw_fused(s, st, run.fusedNodes.data(),
                              run.fusedNodes.size(), false, false, cur, destRt,
                              numbers, w, h)) {
          if (destShared) {
            destShared->set_origin(SharedImageOrigin::TopLeft);
            destShared->set_cleared(true);
          }
          cur = directToOut ? nullptr : (dstSlot ? dstSlot->tex : nullptr);
          curShared = destShared;
          continue;
        }
      }
      for (size_t idx = run.from; idx < run.to; ++idx) {
        FxPlugin* plugin = st.rack[idx].get();
        if (!plugin) continue;
        const FxCaps caps = plugin->caps();
        if (!caps.wantsBottomLeft) ensureTopLeft();
        const bool lastStep = lastRun && (idx + 1 == run.to);
        const bool directToOut = lastStep && !s.rollingUp && s.out &&
                                 s.outShared && !s.vizLastly &&
                                 !caps.wantsBottomLeft;
        PooledLayerSlot* dstSlot = directToOut ? nullptr : nextSlot();
        RenderTarget* destRt =
            directToOut ? s.out : (dstSlot ? dstSlot->colorTarget : nullptr);
        SharedImage* destShared =
            directToOut ? s.outShared
                        : (dstSlot ? dstSlot->shared.get() : nullptr);
        if (!destRt && !destShared) continue;
        plugin->process(FxProcessContext{
            s, st, cur, st.depth, destRt, w, h, numbers, textures, nullptr,
            math::mat4{}, true, curShared, destShared});
        if (caps.gpuShader && destShared) {
          destShared->set_origin(SharedImageOrigin::TopLeft);
          destShared->set_cleared(true);
        }
        cur = directToOut ? nullptr : (dstSlot ? dstSlot->tex : nullptr);
        curShared = destShared;
      }
    }
    if (curShared && s.outShared && !s.rollingUp && !s.vizLastly &&
        curShared != s.outShared) {
      screen_copy_shared(s, *curShared, *s.outShared,
                         SharedImageOrigin::TopLeft);
      s.vizOut = s.outShared;
    } else {
      s.vizOut = curShared;
    }
    if (scratch) screen_pool_release_layer(s, scratch);
  };
}

}  // namespace motolii
