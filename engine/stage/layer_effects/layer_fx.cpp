// Per-layer effect stack execution over Dawn SharedImages.
#include "stage/layer_effects/layer_fx.h"
#include "stage/layer_effects/layer_fx_internal.h"

#include <algorithm>
#include <cmath>

#include "base/hash.h"
#include "stage/canvas/canvas_cache.h"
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
  fnv1a64_mix_vals(h, c.maskMode, c.maskAuto, c.maskInvert, c.outputMode,
           c.outputInvert, c.bgColor, c.bgOpacity, c.blendMode, c.opacity,
           c.maskEdgeMode, c.externalMaskWgpu, maskCanvasW, maskStackW);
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
      const bool persistent =
          fx_->historyFrames > 0 ||
          std::any_of(fx_->targets.begin(), fx_->targets.end(),
                      [](const ScreenFx::Target& t) { return t.persistent; });
      if (persistent) {
        c.needsFeedback = true;
        c.cacheable = false;
        c.feedbackWindow =
            fx_->feedbackWindow > 0 ? fx_->feedbackWindow : fx_->historyFrames;
      }
      for (const std::string& nm : fx_->others) {
        if (nm == "backdrop") c.readsBehind = c.readsBackdropDirect = true;
        else if (nm == "endImage") c.readsBehind = c.hasEndImage = true;
      }
    }
    return c;
  }
  bool hasCachedFrame(const Stage& s, int frame) const override {
    return lastFeedbackFrame(s) == frame;
  }
  int lastFeedbackFrame(const Stage& s) const override {
    if (!fx_ || fx_->lastNow < -1e8) return -1;
    const double fps = screen_rate(s);
    return fps > 0.0 ? (int)std::llround(std::max(0.0, fx_->lastNow) * fps)
                     : -1;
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
      c.fillsAlpha = !run_->has_image_inputs;
      c.cacheable = !run_->has_image_inputs && !run_->has_persistent && !run_->has_audio;
      c.wantsBottomLeft = true;
    }
    return c;
  }
  void refresh(Stage& s) override { if (run_) angle_plugin_refresh(s, *run_); }
  void mixCacheKey(Stage& s, const ScreenNumbers& numbers,
                   uint64_t& hash) const override {
    if (!run_) return;
    fnv1a64_mix_vals(hash, s.now, run_->fs_stamp);
    const std::string nkey = run_->numbers_key();
    for (const auto& inp : run_->prep.inputs) {
      if (inp.type == "image" || inp.type == "audio" || inp.type == "audioFFT")
        continue;
      if (inp.type == "point2D" || inp.type == "color") {
        const char* comp = (inp.type == "point2D") ? "xy" : "rgba";
        for (int i = 0; comp[i]; ++i)
          fnv1a64_mix_vals(hash, numbers ? numbers(nkey, inp.name + "." + comp[i],
                                           inp.def_val[i])
                                 : inp.def_val[i]);
      } else {
        fnv1a64_mix_vals(hash, numbers ? numbers(nkey, inp.name, inp.def_val[0])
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
    fx_release_bound_slot(s, st.shotSlot, st.shot, st.target);
    if (wantShot && (st.shotSlot = screen_pool_acquire_layer(s, w, h, true, wantHdr)))
      st.shot = st.shotSlot->tex, st.target = st.shotSlot->depthTarget;
  }
  if (!outOk) {
    st.seen = nullptr, st.seenWgpu = nullptr;
    fx_release_bound_slot(s, st.outSlot, st.between[0], st.betweenTarget[0]);
    if (needOut &&
        (st.outSlot = needShot ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                               : screen_pool_acquire_wgpu_slot(s, w, h, wantHdr)))
      st.between[0] = st.outSlot->tex, st.betweenTarget[0] = st.outSlot->colorTarget;
  }
}

namespace {

uint64_t compute_thing_fx_cache_key(Stage& s, ScreenStack& st,
                                    const ThingFx& owner,
                                    const ScreenNumbers& numbers, uint32_t w,
                                    uint32_t h) {
  uint64_t fullKey = owner.cacheBaseKey;
  fnv1a64_mix_vals(fullKey, w, h);
  for (const auto& plugin : st.rack)
    if (plugin) plugin->mixCacheKey(s, numbers, fullKey);
  for (ScreenFx* fx : st.fx) {
    fnv1a64_mix_vals(fullKey, fx->stamp.time_since_epoch().count(), fx->gpuPass,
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
        if (!skip) fnv1a64_mix_vals(fullKey, fx->paramBuf[fi]);
      }
    }
  }
  fnv1a64_mix_vals(fullKey, st.isAdjustmentLayer, st.dualActive, st.dualSplit,
           st.dualU);
  for (float sw : st.stepWeights) fnv1a64_mix_vals(fullKey, sw);
  for (const StepComposite& c : st.stepComposites)
    mix_step_composite(fullKey, c);
  return fullKey;
}

bool try_thing_fx_cache_hit(Stage& s, ScreenStack& st, ThingFx* owner,
                            const ScreenNumbers& numbers, uint32_t w,
                            uint32_t h, WGPUTexture outWgpu, bool& canCache,
                            uint64_t& fullKey) {
  canCache = owner && owner->cacheEligible && st.allExternalCacheable() &&
             (!owner->cacheNeedsGeneratorHead ||
              layer_fx_is_step0_opaque_generator(st)) &&
             outWgpu && st.outSlot->w == w && st.outSlot->h == h;
  if (!canCache) {
    if (owner) owner->cacheValid = false;
    return false;
  }
  fullKey = compute_thing_fx_cache_key(s, st, *owner, numbers, w, h);
  return owner->cacheValid && st.seenWgpu == outWgpu && owner->cacheW == w &&
         owner->cacheH == h && owner->cacheLastKey == fullKey;
}

PooledLayerSlot* acquire_flat_dawn_shot(Stage& s, ScreenStack& st, View* v,
                                        ThingFx* owner, uint32_t w, uint32_t h,
                                        bool wantHdr, bool& useFlat,
                                        WGPUTexture& outWgpu) {
  PooledLayerSlot* slot = screen_pool_acquire_wgpu_slot(s, w, h, wantHdr);
  if (slot && owner->flatDawnDraw(slot->wgpu(), w, h)) {
    fx_mark_top_left(slot->shared.get());
    return slot;
  }
  if (slot) screen_pool_release_layer(s, slot);
  thing_fx_textures(s, st, v, true);
  outWgpu = st.outSlot ? st.outSlot->wgpu() : nullptr;
  useFlat = false;
  return nullptr;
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
    layer_fx_render_offscreen(s, v, st.target);
    st.seen = st.shot;
    st.seenWgpu = st.shotSlot ? st.shotSlot->wgpu() : nullptr;
    if (owner) owner->cacheValid = false;
    return;
  }
  for (const auto& plugin : st.rack)
    if (plugin) plugin->refresh(s);
  st.allPointwiseTight = is_pointwise_tight(st);

  uint64_t fullKey = 0;
  bool canCache = false;
  WGPUTexture outWgpu = st.outSlot ? st.outSlot->wgpu() : nullptr;
  if (try_thing_fx_cache_hit(s, st, owner, numbers, w, h, outWgpu, canCache,
                             fullKey))
    return;
  const auto storeCache = [&]() {
    if (!canCache) return;
    owner->cacheValid = true;
    owner->cacheLastKey = fullKey;
    owner->cacheW = w;
    owner->cacheH = h;
  };

  const bool doDual =
      st.dualActive && st.dualU > 1e-4f && st.dualU < 1.f - 1e-4f &&
      st.dualSplit <= st.rack.size();
  std::vector<ActiveStep> active =
      layer_fx_collect_active_steps(s, st, numbers, doDual);
  const bool wantHdr = !st.hasExternalSteps();
  const bool skipFlatSource = !doDual && !active.empty() &&
                              !active[0].compActive &&
                              active[0].plugin->caps().opaqueGenerator;
  PooledLayerSlot* flatShotSlot =
      (hasFlatDraw && !skipFlatSource)
          ? acquire_flat_dawn_shot(s, st, v, owner, w, h, wantHdr, useFlat,
                                   outWgpu)
          : nullptr;
  const FxSurface chainFinal =
      st.outSlot ? fx_surface_of(st.outSlot)
                 : fx_surface_of(s, st.between[0], st.betweenTarget[0]);
  const SubchainEnv env{s, st, v, owner, numbers, textures, w, h,
                        useFlat, useFlatTex, wantHdr, flatShotSlot};
  if (active.empty()) {
    layer_fx_blit_passthrough(env, false, chainFinal.wgpu);
    if (flatShotSlot) screen_pool_release_layer(s, flatShotSlot);
    st.seen = st.between[0];
    st.seenWgpu = outWgpu;
    storeCache();
    return;
  }

  PooledLayerSlot* backdropSlot =
      layer_fx_prepare_backdrop_slot(s, st, active, w, h, wantHdr);
  const bool ok = doDual ? layer_fx_run_dual_chains(env, active, chainFinal)
                         : layer_fx_run_subchain(env, active, false, chainFinal);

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

void thing_fx_points(Stage& s, ThingFx& e) {
  mesh_points_deform(s, e.solid, e.pointsSteps, e.points);
}

}  // namespace motolii
