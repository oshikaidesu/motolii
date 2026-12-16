// Whole-stage effect stack execution (s.over depth prepass and s.vizOver chain).
#include "stage/layer_effects/layer_fx_internal.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace motolii {

namespace math = filament::math;

namespace {

struct StageRun {
  size_t from = 0;
  size_t to = 0;
  std::vector<ScreenFx*> fusedNodes;
};

bool is_stage_fused_plugin(const std::shared_ptr<FxPlugin>& p) {
  ScreenFx* nf = p ? p->gpuFx() : nullptr;
  return nf && nf->pointwise && nf->sampler == 0;
}

void stage_render_depth_prepass(Stage& s, ScreenStack& st) {
  if (!st.needsDepth() || !st.depth) return;
  const uint32_t w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (st.depthView &&
      (!st.depthColor || stage_tex_width(st.depthColor) != w ||
       stage_tex_height(st.depthColor) != h)) {
    stage_view_destroy(s, st.depthView);
    st.depthView = nullptr;
    stage_destroy_rt(s, st.depthTarget);
    stage_destroy_texture(s, st.depthColor);
  }
  if (!st.depthView) {
    st.depthColor = stage_tex_create_2d(
        s, w, h, 1, StageTexFormat::Rgba8,
        (uint32_t)StageTexUsage::ColorAttachment);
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
    fx_release_bound_slot(s, st.shotSlot, st.shot, st.target);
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

std::vector<StageRun> build_stage_runs(const ScreenStack& st, bool& anySpatial,
                                       bool& allGpu) {
  anySpatial = false;
  allGpu = true;
  std::vector<StageRun> runs;
  runs.reserve(st.rack.size());
  for (size_t i = 0; i < st.rack.size();) {
    const auto& p = st.rack[i];
    if (!p) {
      ++i;
      continue;
    }
    const FxCaps c = p->caps();
    allGpu &= (c.gpuShader || c.wantsBottomLeft);
    anySpatial |= !is_stage_fused_plugin(p);
    std::vector<ScreenFx*> nodes;
    size_t j = i;
    for (; j < st.rack.size() && is_stage_fused_plugin(st.rack[j]); ++j) {
      const FxCaps cj = st.rack[j]->caps();
      allGpu &= (cj.gpuShader || cj.wantsBottomLeft);
      nodes.push_back(st.rack[j]->gpuFx());
    }
    if (nodes.size() >= 2) {
      runs.push_back({i, j, std::move(nodes)});
      i = j;
    } else {
      runs.push_back({i, i + 1, {}});
      ++i;
    }
  }
  return runs;
}

bool stage_copy_surface(Stage& s, const FxSurface& cur, SharedImage* dst,
                        SharedImageOrigin origin) {
  return cur.shared && dst && screen_copy_shared(s, *cur.shared, *dst, origin);
}

FxSurface stage_exec_runs(Stage& s, ScreenStack& st,
                          const std::vector<StageRun>& runs, FxSurface cur,
                          PooledLayerSlot* slotA, PooledLayerSlot* scratch,
                          bool canDirectOut, uint32_t w, uint32_t h,
                          const ScreenNumbers& numbers,
                          const ScreenTextures& textures) {
  const auto nextSlot = [&]() -> PooledLayerSlot* {
    if (slotA && cur.wgpu != slotA->wgpu()) return slotA;
    return (scratch && cur.wgpu != scratch->wgpu()) ? scratch : slotA;
  };
  const auto ensureTopLeft = [&]() {
    if (!cur.shared || cur.shared->origin() != SharedImageOrigin::BottomLeft)
      return;
    if (PooledLayerSlot* flipSlot = nextSlot();
        flipSlot &&
        stage_copy_surface(s, cur, flipSlot->shared.get(),
                           SharedImageOrigin::TopLeft))
      cur = fx_surface_of(flipSlot);
  };
  const auto pickDest = [&](bool direct) -> FxSurface {
    if (!direct) return fx_surface_of(nextSlot());
    WGPUTexture outW = s.outShared->begin_dawn(false);
    return {outW ? outW : stage_wgpu_of(s, s.out), s.outShared};
  };
  for (size_t r = 0; r < runs.size(); ++r) {
    const StageRun& run = runs[r];
    const bool lastRun = (r + 1 == runs.size());
    if (run.fusedNodes.size() >= 2) {
      ensureTopLeft();
      const FxSurface dst = pickDest(lastRun && canDirectOut);
      if (dst.wgpu &&
          screen_draw_fused_wgpu(s, st, run.fusedNodes.data(),
                                 run.fusedNodes.size(), false, false,
                                 fx_read_wgpu(cur), fx_write_wgpu(dst),
                                 numbers, w, h)) {
        fx_mark_top_left(dst.shared);
        cur = dst;
        continue;
      }
    }
    for (size_t idx = run.from; idx < run.to; ++idx) {
      FxPlugin* plugin = st.rack[idx].get();
      if (!plugin) continue;
      const FxCaps caps = plugin->caps();
      if (!caps.wantsBottomLeft) ensureTopLeft();
      const FxSurface dst = pickDest(lastRun && (idx + 1 == run.to) &&
                                     canDirectOut && !caps.wantsBottomLeft);
      if (!dst.wgpu && !dst.shared) continue;
      plugin->process({s, st, cur.wgpu, stage_wgpu_of(s, st.depth), dst.wgpu,
                       w, h, numbers, textures, nullptr, math::mat4{}, true,
                       cur.shared, dst.shared});
      if (caps.gpuShader) fx_mark_top_left(dst.shared);
      cur = dst;
    }
  }
  return cur;
}

void stage_ensure_out_slot(Stage& s, ScreenStack& st, uint32_t vw, uint32_t vh,
                           bool wantHdr) {
  if (st.outSlot && st.outSlot->w == vw && st.outSlot->h == vh &&
      st.outSlot->hdr == wantHdr)
    return;
  fx_release_bound_slot(s, st.outSlot, st.between[0], st.betweenTarget[0]);
  if ((st.outSlot = screen_pool_acquire_wgpu_slot(s, vw, vh, wantHdr))) {
    st.between[0] = st.outSlot->tex;
    st.betweenTarget[0] = st.outSlot->colorTarget;
  }
}

void stage_publish_viz_out(Stage& s, ScreenStack& st, const FxSurface& cur,
                           PooledLayerSlot* hiA, PooledLayerSlot* scratch) {
  const bool onTemp = (hiA && cur.shared == hiA->shared.get()) ||
                      (scratch && cur.shared == scratch->shared.get());
  if (s.outShared && !s.rollingUp && !s.vizLastly && cur.shared != s.outShared &&
      stage_copy_surface(s, cur, s.outShared, SharedImageOrigin::TopLeft)) {
    s.vizOut = s.outShared;
  } else if (onTemp && st.outSlot &&
             stage_copy_surface(s, cur, st.outSlot->shared.get(),
                                SharedImageOrigin::TopLeft)) {
    s.vizOut = st.outSlot->shared.get();
  } else {
    s.vizOut = onTemp ? nullptr : cur.shared;
  }
}

void stage_run_effects_frame(Stage& s, ScreenStack& st,
                             const ScreenNumbers& numbers,
                             const ScreenTextures& textures) {
  screen_frame_begin(s);
  for (const auto& plugin : st.rack)
    if (plugin) plugin->refresh(s);
  if (st.needsDepth() && !s.over)
    s.over = [&s, &st] { stage_render_depth_prepass(s, st); };
  else if (!st.needsDepth())
    s.over = nullptr;

  const uint32_t vw = (uint32_t)s.w, vh = (uint32_t)s.h;
  const bool wantHdr = !st.hasExternalSteps();
  bool anySpatial = false, allGpu = true;
  const std::vector<StageRun> runs = build_stage_runs(st, anySpatial, allGpu);

  FxSurface cur =
      st.shotSlot ? fx_surface_of(st.shotSlot) : fx_surface_of(s, st.shot);
  uint32_t w = vw, h = vh;
  if (cur.shared && anySpatial && allGpu && !st.needsDepth() && st.compH > vh &&
      vh > 0) {
    const double sc = std::min(
        (double)st.compH / vh, 4096.0 / std::max<double>(1.0, std::max(vw, vh)));
    w = (uint32_t)std::max(1L, std::lround(vw * sc));
    h = (uint32_t)std::max(1L, std::lround(vh * sc));
  }
  bool scaled = (w != vw || h != vh);
  stage_ensure_out_slot(s, st, vw, vh, wantHdr);
  PooledLayerSlot* hiA =
      scaled ? screen_pool_acquire_wgpu_slot(s, w, h, wantHdr) : nullptr;
  if (scaled && !hiA) w = vw, h = vh, scaled = false;
  PooledLayerSlot* scratch =
      (scaled || st.rack.size() > 1)
          ? screen_pool_acquire_wgpu_slot(s, w, h, wantHdr)
          : nullptr;

  if (scaled && hiA) {
    const bool firstBL = !runs.empty() && runs[0].fusedNodes.empty() &&
                         st.rack[runs[0].from] &&
                         st.rack[runs[0].from]->caps().wantsBottomLeft;
    const auto orig =
        firstBL ? SharedImageOrigin::BottomLeft : SharedImageOrigin::TopLeft;
    if (stage_copy_surface(s, cur, hiA->shared.get(), orig))
      cur = fx_surface_of(hiA);
    else
      w = vw, h = vh, scaled = false;
  }

  PooledLayerSlot* const slotA = scaled ? hiA : st.outSlot;
  const bool canDirectOut =
      !s.rollingUp && s.outShared && !s.vizLastly && !scaled;
  cur = stage_exec_runs(s, st, runs, cur, slotA, scratch, canDirectOut, w, h,
                        numbers, textures);
  stage_publish_viz_out(s, st, cur, hiA, scratch);
  screen_pool_release_layer(s, hiA);
  screen_pool_release_layer(s, scratch);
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
  stage_view_set_rt(s.view, nullptr);
  thing_effects(s, st, files);
  if (st.rack.empty() ||
      !stage_ensure_shot_slot(s, st, initW, initH, !st.hasExternalSteps()))
    return;
  if (st.needsDepth())
    s.over = [&s, &st] { stage_render_depth_prepass(s, st); };
  s.vizOver = [&s, &st, numbers, textures] {
    stage_run_effects_frame(s, st, numbers, textures);
  };
}

}  // namespace motolii
