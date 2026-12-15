// Per-layer and stage-wide effect stack execution over Dawn SharedImages.
#include "stage/layer_effects/layer_fx.h"

#include <algorithm>

#include "base/hash.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/effects/angle_plugin.h"
#include "stage/effects/fx_runtime.h"
#include "stage/effects/screen_pool.h"
#include "stage/layer_effects/fx_kind.h"
#include "stage/render/render_draw.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::RenderTarget;
using filament::Scene;
using filament::Texture;
using filament::View;
using filament::math::float2;
using filament::math::float3;
using filament::math::mat4f;
namespace math = filament::math;

namespace {

template <typename... Ts>
void mix_vals(uint64_t& h, const Ts&... vs) {
  (fnv1a64_mix(h, &vs, sizeof(vs)), ...);
}

struct FxSurface {
  WGPUTexture wgpu = nullptr;
  SharedImage* shared = nullptr;
};

FxSurface surface_of(PooledLayerSlot* slot) {
  return slot ? FxSurface{slot->wgpu(), slot->shared.get()} : FxSurface{};
}
FxSurface surface_of(Stage& s, Texture* tex, RenderTarget* rt = nullptr,
                     SharedImage* sh = nullptr) {
  return {sh ? sh->dawn_texture()
             : (tex ? stage_wgpu_of(s, tex) : stage_wgpu_of(s, rt)),
          sh};
}
WGPUTexture read_wgpu(const FxSurface& surf) {
  return surf.shared ? surf.shared->begin_dawn(true) : surf.wgpu;
}
WGPUTexture write_wgpu(const FxSurface& surf) {
  return surf.shared ? surf.shared->begin_dawn(false) : surf.wgpu;
}
void release_bound_slot(Stage& s, PooledLayerSlot*& slot, Texture*& tex,
                        RenderTarget*& rt) {
  if (slot) screen_pool_release_layer(s, slot);
  slot = nullptr, tex = nullptr, rt = nullptr;
}

bool is_pointwise_tight(const ScreenStack& st) {
  return !st.rack.empty() && !st.hasExternalSteps() && !st.readsBehind &&
         !st.wide &&
         std::all_of(st.fx.begin(), st.fx.end(), [](const ScreenFx* f) {
           return f && f->pointwise &&
                  (f->preservesZeroAlpha || f->preservesAlpha);
         });
}

void mix_step_composite(uint64_t& h, const StepComposite& c) {
  WGPUTexture maskCanvasW =
      c.externalMaskCanvas ? c.externalMaskCanvas->target : nullptr;
  WGPUTexture maskStackW =
      c.externalMaskStack ? thing_fx_seen_wgpu(*c.externalMaskStack) : nullptr;
  mix_vals(h, c.maskMode, c.maskAuto, c.maskInvert, c.outputMode,
           c.outputInvert, c.bgColor, c.bgOpacity, c.blendMode, c.opacity,
           c.maskEdgeMode, c.externalMaskWgpu, maskCanvasW, maskStackW);
}

void mark_top_left(SharedImage* sh) {
  if (sh) sh->set_origin(SharedImageOrigin::TopLeft), sh->set_cleared(true);
}

class GpuShaderPlugin final : public FxPlugin {
 public:
  GpuShaderPlugin(std::string entry, std::string id, ScreenFx* fx)
      : key_(std::move(entry)), id_(std::move(id)), fx_(fx) {}
  std::string key() const override { return key_; }
  std::string instanceId() const override { return id_; }
  ScreenFx* gpuFx() const override { return fx_; }
  FxCaps caps() const override {
    FxCaps c;
    c.gpuShader = c.cacheable = true;
    if (fx_) {
      c.needsDepth = fx_->depthMask != 0;
      for (const std::string& nm : fx_->others) {
        if (nm == "backdrop") c.readsBehind = c.readsBackdropDirect = true;
        else if (nm == "endImage") c.readsBehind = c.hasEndImage = true;
      }
    }
    return c;
  }
  void refresh(Stage& s) override { if (fx_) screen_fresh(s, *fx_); }
  void process(const FxProcessContext& ctx) override {
    if (!fx_) return;
    WGPUTexture fromW =
        ctx.inputShared ? ctx.inputShared->begin_dawn(true) : ctx.inputWgpu;
    WGPUTexture toW =
        ctx.outputShared ? ctx.outputShared->begin_dawn(false) : ctx.outputWgpu;
    fx_->othersWgpu.resize(fx_->others.size(), nullptr);
    for (size_t i = 0; i < fx_->others.size(); ++i) {
      const std::string& nm = fx_->others[i];
      if ((i < fx_->images.size() && !fx_->images[i].empty()) ||
          (i < fx_->sounds.size() && fx_->sounds[i].is)) {
        fx_->othersWgpu[i] = nullptr;
      } else if (nm == "sdf" && !ctx.isStage) {
        fx_->othersWgpu[i] =
            edge_compute_wgpu(ctx.stage, fromW, ctx.width, ctx.height, 64);
      } else if (nm == "depth" && ctx.isStage) {
        fx_->othersWgpu[i] = ctx.depthWgpu;
      } else {
        fx_->othersWgpu[i] =
            ctx.textures ? ctx.textures(fx_->numbers_key(), nm) : nullptr;
      }
    }
    screen_draw_wgpu(ctx.stage, ctx.stack, *fx_, fromW, toW, ctx.numbers,
                     ctx.width, ctx.height);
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
      c.readsBehind = run_->reads_behind, c.readsBackdropDirect = run_->reads_backdrop;
      c.hasEndImage = run_->has_end_image, c.opaqueGenerator = !run_->has_image_inputs;
      c.cacheable = !run_->has_image_inputs && !run_->has_persistent && !run_->has_audio;
      c.wantsBottomLeft = true;
    }
    return c;
  }
  void refresh(Stage& s) override { if (run_) angle_plugin_refresh(s, *run_); }
  void mixCacheKey(Stage& s, const ScreenNumbers& numbers,
                   uint64_t& hash) const override {
    if (!run_) return;
    mix_vals(hash, s.now, run_->fs_stamp);
    const std::string nkey = run_->numbers_key();
    for (const auto& inp : run_->prep.inputs) {
      if (inp.type == "image" || inp.type == "audio" || inp.type == "audioFFT")
        continue;
      if (inp.type == "point2D" || inp.type == "color") {
        const char* comp = (inp.type == "point2D") ? "xy" : "rgba";
        for (int i = 0; comp[i]; ++i)
          mix_vals(hash, numbers ? numbers(nkey, inp.name + "." + comp[i],
                                           inp.def_val[i])
                                 : inp.def_val[i]);
      } else {
        mix_vals(hash, numbers ? numbers(nkey, inp.name, inp.def_val[0])
                               : inp.def_val[0]);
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

// Offscreen single-layer view with post-process off (stage view applies it once).
View* thing_fx_view(Stage& s, ThingFx& e) {
  View* v = stage_view_create(s);
  Scene* sc = stage_scene_create(s);
  stage_view_set_scene(v, sc);
  stage_scene_set_ibl(sc, stage_scene_get_ibl(s.scene));
  e.eye = stage_entity_create(), e.camera = stage_camera_create(s, e.eye);
  stage_view_set_camera(v, e.camera);
  stage_copy_view_viewport(v, s.view);
  stage_view_set_post_process(v, false);
  stage_view_set_layers(v, 0x03, 0x03);
  stage_set_view_translucent(v, true);
  return v;
}

void stage_render_depth_prepass(Stage& s, ScreenStack& st) {
  if (!st.needsDepth() || !st.depth) return;
  const uint32_t w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (st.depthView && (!st.depthColor || stage_tex_width(st.depthColor) != w ||
                       stage_tex_height(st.depthColor) != h)) {
    stage_view_destroy(s, st.depthView), st.depthView = nullptr;
    stage_destroy_rt(s, st.depthTarget), stage_destroy_texture(s, st.depthColor);
  }
  if (!st.depthView) {
    st.depthColor = stage_tex_create_2d(
        s, w, h, 1, StageTexFormat::Rgba8, (uint32_t)StageTexUsage::ColorAttachment);
    st.depthTarget = stage_make_rt(s, st.depthColor, st.depth);
    st.depthView = stage_view_create(s);
    stage_view_set_scene(st.depthView, s.scene);
    stage_view_set_post_process(st.depthView, false);
    stage_view_set_shadowing(st.depthView, false);
    stage_view_set_layers(st.depthView, 0xFF, 0xFF);
    stage_view_set_rt(st.depthView, st.depthTarget);
  }
  stage_view_set_camera(st.depthView, stage_view_get_camera(s.view));
  stage_copy_view_viewport(st.depthView, s.view);
  stage_renderer_render(s, st.depthView);
}

bool stage_ensure_shot_slot(Stage& s, ScreenStack& st, uint32_t w, uint32_t h,
                            bool wantHdr) {
  if (!st.shotSlot || st.shotSlot->w != w || st.shotSlot->h != h ||
      st.shotSlot->hdr != wantHdr) {
    release_bound_slot(s, st.shotSlot, st.shot, st.target);
    st.shotSlot = screen_pool_acquire_layer(s, w, h, true, wantHdr);
  }
  if (!st.shotSlot) return false;
  if (st.shotSlot->shared)
    st.shotSlot->shared->set_origin(SharedImageOrigin::TopLeft);
  st.shot = st.shotSlot->tex;
  st.depth = screen_pool_depth(s, w, h);
  st.target = st.shotSlot->depthTarget ? st.shotSlot->depthTarget
                                       : st.shotSlot->colorTarget;
  stage_view_set_rt(s.view, st.target);
  s.drawTarget = st.shot;
  return true;
}

}  // namespace

void thing_effects(Stage& s, ScreenStack& st, const std::string& files) {
  if (st.files == files) return;
  st.files = files;
  const auto prevRack = std::move(st.rack);
  st.fx.clear(), st.rack.clear(), st.stepIds.clear(), st.stepComposites.clear();
  st.readsBehind = st.readsBackdropDirect = st.hasEndImage = st.wide = false;

  const auto find_prev = [&](const std::string& k) -> std::shared_ptr<FxPlugin> {
    for (const auto& p : prevRack)
      if (p && p->key() == k) return p;
    return nullptr;
  };
  const std::vector<std::string> entries = script_files(files);
  for (const std::string& entry : entries) {
    const FxKind kind = fx_kind(entry);
    if (kind == FxKind::None) continue;
    const std::string id = fx_entry_id(entry), path = fx_entry_path(entry);
    std::shared_ptr<FxPlugin> slot;
    if (const FxRuntimeProvider* rt = find_fx_runtime(kind)) {
      slot = find_prev(rt->reuseKey(entry, path));
      if (!slot) slot = rt->createPlugin(s, entry, id, path, prevRack, st.rack);
    } else if (kind == FxKind::Isf) {
      if (s.ensure_angle()) {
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
    st.readsBehind |= c.readsBehind, st.readsBackdropDirect |= c.readsBackdropDirect;
    st.hasEndImage |= c.hasEndImage, st.wide |= c.wide;
    st.rack.push_back(std::move(slot)), st.stepIds.push_back(id);
  }
  for (const FxRuntimeProvider* rt : all_fx_runtimes())
    if (rt) rt->finalizeRack(entries, st.rack);
  st.allPointwiseTight = is_pointwise_tight(st);
}

void thing_fx_textures(Stage& s, ScreenStack& st, View* v, bool needShot) {
  const StageViewport vp = stage_view_viewport(v);
  const uint32_t w = (uint32_t)std::max(1, vp.x + (int)vp.width),
                 h = (uint32_t)std::max(1, vp.y + (int)vp.height);
  const bool needOut = !st.rack.empty(), wantShot = needShot || !needOut;
  const bool wantHdr = !st.hasExternalSteps();
  const auto slotOk = [&](const PooledLayerSlot* sl) {
    return sl && sl->hdr == wantHdr && sl->w == w && sl->h == h;
  };
  const bool shotOk = !wantShot || (st.shot && slotOk(st.shotSlot));
  const bool outOk = !needOut || (slotOk(st.outSlot) && (!needShot || st.between[0]));
  if (shotOk && outOk) return;
  if (!shotOk) {
    release_bound_slot(s, st.shotSlot, st.shot, st.target);
    if (wantShot && (st.shotSlot = screen_pool_acquire_layer(s, w, h, true, wantHdr)))
      st.shot = st.shotSlot->tex, st.target = st.shotSlot->depthTarget;
  }
  if (!outOk) {
    st.seen = nullptr, st.seenWgpu = nullptr;
    release_bound_slot(s, st.outSlot, st.between[0], st.betweenTarget[0]);
    if (needOut &&
        (st.outSlot = needShot ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                               : screen_pool_acquire_wgpu_slot(s, w, h, wantHdr)))
      st.between[0] = st.outSlot->tex, st.betweenTarget[0] = st.outSlot->colorTarget;
  }
}

namespace {

struct ActiveStep {
  FxPlugin* plugin = nullptr;
  size_t stepIdx = 0;
  bool compActive = false, autoSelf = false;
  float weight = 1.f, tailOpacity = 1.f;
};

struct PlanStep {
  enum Kind { ToSrgb, FlatBlit, Fused, Plugin, ToLinear } kind;
  std::vector<ScreenFx*> fusedNodes;
  FxPlugin* plugin = nullptr;
  bool foldSrgb = false, foldLinear = false, foldFlat = false;
  size_t stepIdx = 0;
  bool compActive = false, autoSelf = false;
  float weight = 1.f, tailOpacity = 1.f;
};

const StepComposite* step_comp_of(const ScreenStack& st, size_t stepIdx) {
  return stepIdx < st.stepComposites.size() ? &st.stepComposites[stepIdx]
                                            : nullptr;
}

bool step_auto_self_of(const ScreenStack& st, size_t stepIdx,
                       const FxPlugin& plugin) {
  if (st.isAdjustmentLayer) return false;
  if (const StepComposite* comp = step_comp_of(st, stepIdx);
      comp && comp->bgOpacity > 1e-4f)
    return true;
  return plugin.gpuFx() && plugin.gpuFx()->fillsAlpha;
}

bool is_step0_opaque_generator(const ScreenStack& st) {
  if (st.rack.empty() || !st.rack[0] || !st.rack[0]->caps().opaqueGenerator)
    return false;
  const StepComposite* comp = step_comp_of(st, 0);
  if (comp && comp->opacity <= 1e-4f) return false;
  const bool autoSelf = step_auto_self_of(st, 0, *st.rack[0]);
  return !(comp ? comp->active(autoSelf) : autoSelf);
}

void render_layer_offscreen(Stage& s, View* v, RenderTarget* target) {
  if (s.continuousRasterize && v) {
    if (Scene* sc = stage_view_get_scene(v); sc && stage_view_get_camera(v))
      stage_render_continuous_vectors(s, sc, *stage_view_get_camera(v), v);
  }
  RenderTarget* const was = stage_view_get_rt(v);
  stage_view_set_rt(v, target);
  stage_renderer_render_offscreen_clear(s, v);
  stage_view_set_rt(v, was);
}

uint64_t compute_thing_fx_cache_key(Stage& s, ScreenStack& st,
                                    const ThingFx& owner,
                                    const ScreenNumbers& numbers, uint32_t w,
                                    uint32_t h) {
  uint64_t fullKey = owner.cacheBaseKey;
  mix_vals(fullKey, w, h);
  for (const auto& plugin : st.rack)
    if (plugin) plugin->mixCacheKey(s, numbers, fullKey);
  for (ScreenFx* fx : st.fx) {
    mix_vals(fullKey, fx->stamp.time_since_epoch().count(), fx->gpuPass,
             fx->fillsAlpha);
    if (fx->bytes == 0) continue;
    const double* srcFrame = fx->source ? st.own : st.frame;
    std::copy(srcFrame, srcFrame + 4, fx->frame);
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
      for (size_t fi = 0, n = fx->bytes / 4; fi < n; ++fi) {
        const bool skip = fi < 64
                              ? ((fx->timeSkipBits >> fi) & 1ull) != 0
                              : (fi < fx->timeSkipMask.size() &&
                                 fx->timeSkipMask[fi] != 0);
        if (!skip) mix_vals(fullKey, fx->paramBuf[fi]);
      }
    }
  }
  mix_vals(fullKey, st.isAdjustmentLayer, st.dualActive, st.dualSplit,
           st.dualU);
  for (float sw : st.stepWeights) mix_vals(fullKey, sw);
  for (const StepComposite& c : st.stepComposites)
    mix_step_composite(fullKey, c);
  return fullKey;
}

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

std::vector<ActiveStep> collect_active_fx_steps(const Stage& s,
                                                const ScreenStack& st,
                                                const ScreenNumbers& numbers,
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
    const StepComposite* comp = step_comp_of(st, si);
    if (comp && comp->opacity <= 1e-4f) continue;
    const bool autoSelf = step_auto_self_of(st, si, *plugin);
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
  WGPUTexture curW = read_wgpu(cur);
  WGPUTexture destW = write_wgpu(dest);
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
  const FxSurface stepDest = compSlot ? surface_of(compSlot) : dest;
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
  const StepComposite* c = step_comp_of(st, step.stepIdx);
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
  screen_composite_wgpu(s, read_wgpu(cur), read_wgpu(stepDest), maskW,
                        write_wgpu(dest), comp, step.autoSelf);
  screen_pool_release_layer(s, maskSlot);
  screen_pool_release_layer(s, compSlot);
}

struct SubchainEnv {
  Stage& s;
  ScreenStack& st;
  View* v;
  const ThingFx* owner;
  const ScreenNumbers& numbers;
  const ScreenTextures& textures;
  uint32_t w, h;
  bool useFlat, useFlatTex, wantHdr;
  PooledLayerSlot* flatShotSlot;
};

void blit_passthrough(const SubchainEnv& env, bool sourceReady,
                      WGPUTexture dstW) {
  if (env.flatShotSlot) {
    screen_tone_wgpu(env.s, env.flatShotSlot->wgpu(), dstW, false);
  } else if (env.useFlatTex) {
    screen_blit_flat_wgpu(env.s, env.owner->flatWgpu, dstW,
                          env.owner->flatRect, env.owner->flatWash, true);
  } else {
    if (!sourceReady) render_layer_offscreen(env.s, env.v, env.st.target);
    WGPUTexture shotW = env.st.shotSlot ? env.st.shotSlot->wgpu()
                                        : stage_wgpu_of(env.s, env.st.shot);
    screen_place_wgpu(env.s, shotW, dstW, env.h);
  }
}

bool run_fx_subchain(const SubchainEnv& env, const std::vector<ActiveStep>& sub,
                     bool sourceReady, const FxSurface& finalSurf) {
  if (sub.empty()) {
    blit_passthrough(env, sourceReady, finalSurf.wgpu);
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
    render_layer_offscreen(env.s, env.v, env.st.target);
  PooledLayerSlot* scratchSlot =
      plan.size() > 1
          ? screen_pool_acquire_wgpu_slot(env.s, env.w, env.h, env.wantHdr)
          : nullptr;
  const FxSurface scratchSurf = surface_of(scratchSlot);
  FxSurface cur =
      headIsOpaqueGenerator
          ? FxSurface{}
          : (env.flatShotSlot
                 ? surface_of(env.flatShotSlot)
                 : (env.useFlatTex
                        ? FxSurface{env.owner->flatWgpu, nullptr}
                        : (env.st.shotSlot
                               ? surface_of(env.st.shotSlot)
                               : surface_of(env.s, env.st.shot))));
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
          screen_tone_wgpu(env.s, read_wgpu(cur), write_wgpu(dest), toSrgb);
        }
        break;
      }
      case PlanStep::FlatBlit:
        screen_blit_flat_wgpu(env.s, read_wgpu(cur), write_wgpu(dest),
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

PooledLayerSlot* prepare_backdrop_slot(Stage& s, ScreenStack& st,
                                       const std::vector<ActiveStep>& active,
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

bool run_dual_fx_chains(const SubchainEnv& env,
                        const std::vector<ActiveStep>& active,
                        const FxSurface& chainFinal) {
  std::vector<ActiveStep> chainA, chainB;
  for (const ActiveStep& a : active)
    (a.stepIdx < env.st.dualSplit ? chainA : chainB).push_back(a);
  if (!env.useFlat) render_layer_offscreen(env.s, env.v, env.st.target);
  PooledLayerSlot* slotA =
      screen_pool_acquire_wgpu_slot(env.s, env.w, env.h, env.wantHdr);
  PooledLayerSlot* slotB =
      screen_pool_acquire_wgpu_slot(env.s, env.w, env.h, env.wantHdr);
  bool ok = false;
  if (slotA && slotB && chainFinal.wgpu) {
    const FxSurface surfA = surface_of(slotA);
    const FxSurface surfB = surface_of(slotB);
    if (run_fx_subchain(env, chainA, true, surfA) &&
        run_fx_subchain(env, chainB, true, surfB)) {
      StepComposite blend;
      blend.maskAuto = false;
      blend.maskMode = StepComposite::MaskNone;
      blend.opacity = env.st.dualU;
      screen_composite_wgpu(env.s, read_wgpu(surfA), read_wgpu(surfB), nullptr,
                            write_wgpu(chainFinal), blend, false);
      ok = true;
    }
  }
  screen_pool_release_layer(env.s, slotA);
  screen_pool_release_layer(env.s, slotB);
  return ok;
}

}  // namespace

void thing_effects_draw(Stage& s, ScreenStack& st, View* v,
                        const ScreenNumbers& numbers,
                        const ScreenTextures& textures, ThingFx* owner) {
  if (owner && owner->culled) return;
  screen_frame_begin(s);
  const bool hasFlatDraw = owner && owner->flatBypass &&
                           (bool)owner->flatDawnDraw && !st.rack.empty();
  const bool useFlatTex = owner && owner->flatBypass && owner->flatWgpu &&
                          !hasFlatDraw && !st.rack.empty();
  bool useFlat = hasFlatDraw || useFlatTex;
  thing_fx_textures(s, st, v, !useFlat);
  const StageViewport vp = stage_view_viewport(v);
  const uint32_t w = (uint32_t)std::max(1, vp.x + (int)vp.width);
  const uint32_t h = (uint32_t)std::max(1, vp.y + (int)vp.height);
  if (st.rack.empty()) {
    render_layer_offscreen(s, v, st.target);
    st.seen = st.shot;
    st.seenWgpu = st.shotSlot ? st.shotSlot->wgpu() : nullptr;
    if (owner) owner->cacheValid = false;
    return;
  }
  for (const auto& plugin : st.rack)
    if (plugin) plugin->refresh(s);
  st.allPointwiseTight = is_pointwise_tight(st);

  uint64_t fullKey = 0;
  WGPUTexture outWgpu = st.outSlot ? st.outSlot->wgpu() : nullptr;
  const bool canCache =
      owner && owner->cacheEligible && st.allExternalCacheable() &&
      (!owner->cacheNeedsGeneratorHead || is_step0_opaque_generator(st)) &&
      outWgpu && st.outSlot->w == w && st.outSlot->h == h;
  const auto storeCache = [&]() {
    if (!canCache) return;
    owner->cacheValid = true;
    owner->cacheLastKey = fullKey;
    owner->cacheW = w;
    owner->cacheH = h;
  };
  if (canCache) {
    fullKey = compute_thing_fx_cache_key(s, st, *owner, numbers, w, h);
    if (owner->cacheValid && st.seenWgpu == outWgpu && owner->cacheW == w &&
        owner->cacheH == h && owner->cacheLastKey == fullKey)
      return;
  } else if (owner) {
    owner->cacheValid = false;
  }

  const bool doDual =
      st.dualActive && st.dualU > 1e-4f && st.dualU < 1.f - 1e-4f &&
      st.dualSplit <= st.rack.size();
  std::vector<ActiveStep> active =
      collect_active_fx_steps(s, st, numbers, doDual);
  const bool wantHdr = !st.hasExternalSteps();
  const bool skipFlatSource = !doDual && !active.empty() &&
                              !active[0].compActive &&
                              active[0].plugin->caps().opaqueGenerator;
  PooledLayerSlot* flatShotSlot = nullptr;
  if (hasFlatDraw && !skipFlatSource) {
    flatShotSlot = screen_pool_acquire_wgpu_slot(s, w, h, wantHdr);
    if (flatShotSlot && owner->flatDawnDraw(flatShotSlot->wgpu(), w, h)) {
      mark_top_left(flatShotSlot->shared.get());
    } else {
      if (flatShotSlot) {
        screen_pool_release_layer(s, flatShotSlot);
        flatShotSlot = nullptr;
      }
      thing_fx_textures(s, st, v, true);
      outWgpu = st.outSlot ? st.outSlot->wgpu() : nullptr;
      useFlat = false;
    }
  }
  const FxSurface chainFinal =
      st.outSlot ? surface_of(st.outSlot)
                 : surface_of(s, st.between[0], st.betweenTarget[0]);
  const SubchainEnv env{s, st, v, owner, numbers, textures, w, h,
                        useFlat, useFlatTex, wantHdr, flatShotSlot};
  if (active.empty()) {
    blit_passthrough(env, false, chainFinal.wgpu);
    if (flatShotSlot) screen_pool_release_layer(s, flatShotSlot);
    st.seen = st.between[0];
    st.seenWgpu = outWgpu;
    storeCache();
    return;
  }

  PooledLayerSlot* backdropSlot =
      prepare_backdrop_slot(s, st, active, w, h, wantHdr);
  const bool ok = doDual ? run_dual_fx_chains(env, active, chainFinal)
                         : run_fx_subchain(env, active, false, chainFinal);

  screen_pool_release_layer(s, flatShotSlot);
  st.backdropSrgbWgpu = nullptr;
  screen_pool_release_layer(s, backdropSlot);
  if (!ok) return;
  st.seen = st.between[0];
  st.seenWgpu = outWgpu;
  storeCache();
}

void thing_fx_into(Stage& s, ThingFx& e, Scene* into) {
  Scene* const to = into ? into : s.scene;
  const auto moveMesh = [&](const Mesh* m) {
    if (!m) return;
    for (size_t idx : stage_renderables_for(s, m)) {
      const auto& thing = s.renderables[idx].thing;
      if (!stage_scene_has(to, thing)) {
        stage_scene_remove(e.in ? e.in : s.scene, thing);
        stage_scene_remove(s.scene, thing);
        stage_scene_add(to, thing);
      }
    }
  };
  moveMesh(e.sheet), moveMesh(e.solid);
  e.in = to == s.scene ? nullptr : to;
}

ThingFx& thing_fx_built(Stage& s, ThingFx& e, const std::string& lay,
                        bool world, bool shell) {
  if (e.view && e.lay == lay && e.world == world && e.shell == shell) return e;
  if (!e.view) e.view = thing_fx_view(s, e);
  thing_fx_into(s, e, s.scene);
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
  if (shell)
    move(s, e.sheet,
         [](int, const mat4f&) { return mat4f::scaling(float3{0.f}); });
  // Filament requires a bound texture before the first view prepares materials.
  stage_bind_texture(e.look, "image", white_point(s));
  if (!world && !shell) stage_param_mat4(e.look, "place", math::mat4f{});
  return e;
}

void thing_fx_off(Stage& s, ThingFx& e) {
  s.beforeFilament.erase(&e);
  thing_fx_into(s, e, s.scene);
  screen_stack_off(s, e.st);
  if (e.sheet) take_off(s, e.sheet), delete e.sheet;
  if (e.solid) take_off(s, e.solid), delete e.solid;
  release_wgpu_texture(s.dawn.get(), e.coverWgpu);
  points_fx_free(e.points);
  if (e.grading) {
    if (e.view) stage_view_set_grading(e.view, nullptr);
    stage_destroy_grading(s, e.grading);
  }
  if (e.view)
    stage_scene_destroy(s, stage_view_get_scene(e.view)),
        stage_view_destroy(s, e.view);
  if (e.camera) stage_camera_destroy(s, e.eye), stage_entity_destroy_id(e.eye);
  e = ThingFx{};
  stage_set_tone_keep(s, s.toneKeep, /*force=*/true);
}

void stage_effects(Stage& s, ScreenStack& st, const std::string& files,
                   ScreenNumbers numbers, ScreenTextures textures) {
  const uint32_t initW = (uint32_t)s.w, initH = (uint32_t)s.h;
  if (st.files == files) {
    if (!st.rack.empty())
      stage_ensure_shot_slot(s, st, initW, initH, !st.hasExternalSteps());
    return;
  }
  s.over = nullptr, s.vizOver = nullptr, s.drawTarget = nullptr;
  stage_view_set_rt(s.view, nullptr);
  thing_effects(s, st, files);
  if (st.rack.empty() ||
      !stage_ensure_shot_slot(s, st, initW, initH, !st.hasExternalSteps()))
    return;
  if (st.needsDepth()) s.over = [&s, &st] { stage_render_depth_prepass(s, st); };
  s.vizOver = [&s, &st, numbers, textures] {
    screen_frame_begin(s);
    for (const auto& plugin : st.rack)
      if (plugin) plugin->refresh(s);
    if (st.needsDepth() && !s.over)
      s.over = [&s, &st] { stage_render_depth_prepass(s, st); };
    else if (!st.needsDepth())
      s.over = nullptr;
    const uint32_t vw = (uint32_t)s.w, vh = (uint32_t)s.h;
    const bool wantHdr = !st.hasExternalSteps();
    const auto is_fused = [](const std::shared_ptr<FxPlugin>& p) {
      ScreenFx* nf = p ? p->gpuFx() : nullptr;
      return nf && nf->pointwise && nf->sampler == 0;
    };
    bool anySpatial = false, allGpu = true;
    for (const auto& p : st.rack) {
      if (!p) continue;
      const FxCaps c = p->caps();
      allGpu &= (c.gpuShader || c.wantsBottomLeft);
      anySpatial |= !is_fused(p);
    }
    FxSurface cur = st.shotSlot ? surface_of(st.shotSlot) : surface_of(s, st.shot);
    uint32_t w = vw, h = vh;
    if (cur.shared && anySpatial && allGpu && !st.needsDepth() && st.compH > vh && vh > 0) {
      const double sc =
          std::min((double)st.compH / vh, 4096.0 / std::max<double>(1.0, std::max(vw, vh)));
      w = (uint32_t)std::max(1L, std::lround(vw * sc));
      h = (uint32_t)std::max(1L, std::lround(vh * sc));
    }
    bool scaled = (w != vw || h != vh);
    const auto acquire = [&](uint32_t aw, uint32_t ah) {
      return screen_pool_acquire_wgpu_slot(s, aw, ah, wantHdr);
    };
    if (!st.outSlot || st.outSlot->w != vw || st.outSlot->h != vh ||
        st.outSlot->hdr != wantHdr) {
      release_bound_slot(s, st.outSlot, st.between[0], st.betweenTarget[0]);
      if ((st.outSlot = acquire(vw, vh)))
        st.between[0] = st.outSlot->tex, st.betweenTarget[0] = st.outSlot->colorTarget;
    }
    PooledLayerSlot* hiA = scaled ? acquire(w, h) : nullptr;
    if (scaled && !hiA) w = vw, h = vh, scaled = false;
    PooledLayerSlot* scratch = (scaled || st.rack.size() > 1) ? acquire(w, h) : nullptr;
    struct StageRun { size_t from = 0, to = 0; std::vector<ScreenFx*> fusedNodes; };
    std::vector<StageRun> runs;
    runs.reserve(st.rack.size());
    for (size_t i = 0; i < st.rack.size();) {
      if (!st.rack[i]) { ++i; continue; }
      std::vector<ScreenFx*> nodes;
      size_t j = i;
      for (; j < st.rack.size() && is_fused(st.rack[j]); ++j)
        nodes.push_back(st.rack[j]->gpuFx());
      if (nodes.size() >= 2) runs.push_back({i, j, std::move(nodes)}), i = j;
      else runs.push_back({i, i + 1, {}}), ++i;
    }
    const auto copyTo = [&](SharedImage* dst, SharedImageOrigin origin) {
      return cur.shared && dst && screen_copy_shared(s, *cur.shared, *dst, origin);
    };
    if (scaled && hiA) {
      const bool firstBL = !runs.empty() && runs[0].fusedNodes.empty() &&
                           st.rack[runs[0].from] &&
                           st.rack[runs[0].from]->caps().wantsBottomLeft;
      const auto orig =
          firstBL ? SharedImageOrigin::BottomLeft : SharedImageOrigin::TopLeft;
      if (copyTo(hiA->shared.get(), orig)) cur = surface_of(hiA);
      else w = vw, h = vh, scaled = false;
    }
    PooledLayerSlot* const slotA = scaled ? hiA : st.outSlot;
    const auto nextSlot = [&]() -> PooledLayerSlot* {
      if (slotA && cur.wgpu != slotA->wgpu()) return slotA;
      return (scratch && cur.wgpu != scratch->wgpu()) ? scratch : slotA;
    };
    const auto ensureTopLeft = [&]() {
      if (!cur.shared || cur.shared->origin() != SharedImageOrigin::BottomLeft) return;
      if (PooledLayerSlot* flipSlot = nextSlot();
          flipSlot && copyTo(flipSlot->shared.get(), SharedImageOrigin::TopLeft))
        cur = surface_of(flipSlot);
    };
    const auto pickDest = [&](bool direct) -> FxSurface {
      if (!direct) return surface_of(nextSlot());
      WGPUTexture outW = s.outShared->begin_dawn(false);
      return {outW ? outW : stage_wgpu_of(s, s.out), s.outShared};
    };
    const bool canDirectOut = !s.rollingUp && s.outShared && !s.vizLastly && !scaled;
    for (size_t r = 0; r < runs.size(); ++r) {
      const StageRun& run = runs[r];
      const bool lastRun = (r + 1 == runs.size());
      if (run.fusedNodes.size() >= 2) {
        ensureTopLeft();
        const FxSurface dst = pickDest(lastRun && canDirectOut);
        if (dst.wgpu && screen_draw_fused_wgpu(
                            s, st, run.fusedNodes.data(), run.fusedNodes.size(),
                            false, false, read_wgpu(cur), write_wgpu(dst),
                            numbers, w, h)) {
          mark_top_left(dst.shared), cur = dst;
          continue;
        }
      }
      for (size_t idx = run.from; idx < run.to; ++idx) {
        FxPlugin* plugin = st.rack[idx].get();
        if (!plugin) continue;
        const FxCaps caps = plugin->caps();
        if (!caps.wantsBottomLeft) ensureTopLeft();
        const FxSurface dst = pickDest(
            lastRun && (idx + 1 == run.to) && canDirectOut && !caps.wantsBottomLeft);
        if (!dst.wgpu && !dst.shared) continue;
        plugin->process({s, st, cur.wgpu, stage_wgpu_of(s, st.depth), dst.wgpu, w, h,
                         numbers, textures, nullptr, math::mat4{}, true, cur.shared,
                         dst.shared});
        if (caps.gpuShader) mark_top_left(dst.shared);
        cur = dst;
      }
    }
    const bool onTemp = (hiA && cur.shared == hiA->shared.get()) ||
                        (scratch && cur.shared == scratch->shared.get());
    if (s.outShared && !s.rollingUp && !s.vizLastly &&
        cur.shared != s.outShared && copyTo(s.outShared, SharedImageOrigin::TopLeft))
      s.vizOut = s.outShared;
    else if (onTemp && st.outSlot &&
             copyTo(st.outSlot->shared.get(), SharedImageOrigin::TopLeft))
      s.vizOut = st.outSlot->shared.get();
    else
      s.vizOut = onTemp ? nullptr : cur.shared;
    screen_pool_release_layer(s, hiA);
    screen_pool_release_layer(s, scratch);
  };
}

void thing_fx_points(Stage& s, ThingFx& e) {
  mesh_points_deform(s, e.solid, e.pointsSteps, e.points);
}

}  // namespace motolii
