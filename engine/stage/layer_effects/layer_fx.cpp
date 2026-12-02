#include "stage/layer_effects/layer_fx.h"
#include <algorithm>

#include <filament/TextureSampler.h>
#include <filament/Viewport.h>
#include <utils/EntityManager.h>

#include "community/after_effects_plugin/ae_plugin.h"
#include "community/after_effects_plugin/ae_plugin_fx.h"
#include "community/aviutl/aviutl_run.h"
#include "community/three/solid_three.h"
#include "community/vision/vision_fx.h"
#include "community/worker/worker_fx.h"
#include "gpu/gpu_interop.h"
#include "stage/canvas/canvas_edge.h"
#include "stage/effects/screen_pool.h"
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

void thing_effects(Stage& s, ScreenStack& st, const std::string& files) {
  if (st.files == files) return;
  st.files = files;
  st.fx.clear();
  st.steps.clear();
  st.stepIds.clear();
  st.stepComposites.clear();
  st.readsBehind = false, st.readsBackdropDirect = false,
  st.hasEndImage = false, st.wide = false;
  std::vector<std::shared_ptr<AviutlRun>> scripts;
  std::vector<std::shared_ptr<AePluginRun>> plugins;
  std::vector<std::shared_ptr<VisionFxRun>> visions;
  std::vector<std::shared_ptr<WorkerFxRun>> workers;
  for (const std::string& entry : script_files(files)) {
    if (entry == "none") continue;
    // Each entry may carry a per-instance ID prefix ("a1b2c3:blur.wgsl"); the
    // bare path is what the file-type gates and filesystem look-ups need, while
    // screen_built keyes its cache on the whole entry to keep instances apart.
    const std::string id = fx_entry_id(entry);
    const std::string path = fx_entry_path(entry);
    // External expression/effect worker (.py, Deno WebGPU, vork, etc.).
    if (worker_fx_is(path)) {
      const auto found = std::find_if(
          st.workers.begin(), st.workers.end(),
          [&](const auto& r) { return r->numbers_key() == entry; });
      workers.push_back(found != st.workers.end() ? *found
                                                  : worker_fx_open(s, entry));
      st.steps.push_back('w');
      st.stepIds.push_back(id);
      if (worker_fx_describe(path).outputs_depth) {
        st.readsBehind = true;
        st.readsBackdropDirect = true;
        st.wide = true;
      }
      continue;
    }
    // Vision / ONNX recognition mask or image-to-texture step (.vision / .onnx).
    if (vision_fx_is(path)) {
      const auto found = std::find_if(
          st.visionFx.begin(), st.visionFx.end(),
          [&](const auto& r) { return r->numbers_key() == entry; });
      visions.push_back(found != st.visionFx.end() ? *found
                                                   : vision_fx_open(s, entry));
      st.steps.push_back('v');
      st.stepIds.push_back(id);
      continue;
    }
    // A native After Effects plugin (.plugin / .aex), run in an isolated
    // worker.
    if (ae_plugin_is(path)) {
      const auto found = std::find_if(
          st.aePlugins.begin(), st.aePlugins.end(),
          [&](const auto& r) { return r->numbers_key() == entry; });
      plugins.push_back(found != st.aePlugins.end() ? *found
                                                    : ae_plugin_open(s, entry));
      st.steps.push_back('p');
      st.stepIds.push_back(id);
      continue;
    }
    // An AviUtl2 script. It runs each frame on the layer's image.
    if (aviutl_is(path)) {
      const auto found =
          std::find_if(st.aviutl.begin(), st.aviutl.end(),
                       [&](const auto& r) { return r->file == path; });
      // All scripts of a layer share one Lua state. AviUtl2 runs an object's
      // effects one after another in one Lua, so a global set by one script is
      // read by the next. For example the CrEasy background blur reads the ox
      // that CrEasy set.
      const auto first = !scripts.empty()     ? scripts.front()
                         : !st.aviutl.empty() ? st.aviutl.front()
                                              : nullptr;
      scripts.push_back(found != st.aviutl.end()
                            ? *found
                            : aviutl_open(s, path,
                                          first ? first->ownedLua
                                                : std::shared_ptr<lua_State>{})),
          st.steps.push_back('a');
      st.stepIds.push_back(id);
      // A script that reads its frame needs what is behind the layer: the stage
      // drawn without this layer's own sheet.
      st.readsBehind |= scripts.back()->behind;
      st.readsBackdropDirect |= scripts.back()->behind;
      // A script that draws works on the whole stage, as AviUtl2 draws an
      // object on its screen.
      st.wide |= scripts.back()->wide;
      continue;
    }
    // A splat effect. The point cloud applies it; see render/point_cloud.h.
    if (std::filesystem::path(path).extension() == ".mjs") continue;
    // .am is AbsentMotion's own motion that moves the layer; see
    // absent_motion.h. .json is Filament's settings for the stage; see
    // viewer_settings.h. .mat is a custom 3D Filament material on solids.
    if (const std::string ext =
            std::filesystem::path(path).extension().generic_string();
        ext == ".am" || ext == ".json" || ext == ".mat")
      continue;
    // A solid's shape. The layer's image is laid on the solid, not run through
    // an effect; see thing_fx_solid.
    if (solid_is(path)) continue;
    // A file that moves the solid's points; see thing_fx_points.
    if (points_is(path)) continue;
    ScreenFx* built = screen_built(s, st, entry);
    const bool ok = built->interop || (built->isCompute && built->computeProg);
    if (ok) {
      st.fx.push_back(built);
      st.steps.push_back(0);
      st.stepIds.push_back(id);
    }
    // Backdrop shaders and transitions (defaulting unassigned `endImage` to the
    // live backdrop) need what lies behind this layer.
    if (ok) {
      for (const std::string& nm : built->others) {
        if (nm == "backdrop") {
          st.readsBehind = true;
          st.readsBackdropDirect = true;
        } else if (nm == "endImage") {
          st.readsBehind = true;
          st.hasEndImage = true;
        }
      }
    }
  }
  // Returns the effect's name: for an @ file the part after '#', otherwise the
  // file stem. Entries may carry an instance-ID prefix, so strip it first.
  const auto nameOf = [](const std::string& entry) {
    const std::string path = fx_entry_path(entry);
    const size_t hash = path.rfind('#');
    return hash != std::string::npos
               ? aviutl_unword(path.substr(hash + 1))
               : std::filesystem::path(path).stem().generic_string();
  };
  // The effect names in order. A script can ask for its neighbours with
  // obj.getoption("script_name").
  std::vector<std::string> names;
  for (const std::string& entry : script_files(files))
    if (entry != "none") names.push_back(nameOf(entry));
  for (const auto& r : scripts)
    r->chain = names,
    r->at = (int)(std::find(names.begin(), names.end(), nameOf(r->file)) -
                  names.begin());
  st.aviutl = scripts;
  st.aePlugins = plugins;
  st.visionFx = visions;
  st.workers = workers;
  st.allPointwiseTight =
      !st.steps.empty() && st.aviutl.empty() && st.aePlugins.empty() &&
      st.visionFx.empty() && st.workers.empty() && !st.readsBehind &&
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
  const bool needOut = !st.steps.empty();
  const bool wantShot = needShot || !needOut;
  // Use 16-bit Float HDR textures for pure GPU effect stacks; keep BGRA8 for
  // CPU plugin steps (AviUtl2, AE Plugins, Vision/ONNX, external workers) that
  // read 4B/px back.
  const bool wantHdr = st.aviutl.empty() && st.aePlugins.empty() &&
                       st.visionFx.empty() && st.workers.empty();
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

namespace {
inline void fnv_mix(uint64_t& h, const void* data, size_t n) {
  const auto* p = static_cast<const uint8_t*>(data);
  for (size_t i = 0; i < n; ++i) h = (h ^ p[i]) * 1099511628211ull;
}
}  // namespace

void thing_effects_draw(Stage& s, ScreenStack& st, View* v,
                        const ScreenNumbers& numbers,
                        const ScreenTextures& textures, ThingFx* owner) {
  if (owner && owner->culled) return;
  screen_frame_begin(s);
  const bool useFlat =
      owner && owner->flatBypass && owner->flatTex && !st.steps.empty();
  thing_fx_textures(s, st, v, !useFlat);
  const Viewport vp = v->getViewport();
  const uint32_t w = (uint32_t)std::max(1, vp.left + (int)vp.width),
                 h = (uint32_t)std::max(1, vp.bottom + (int)vp.height);
  const auto renderLayer = [&](RenderTarget* target) {
    RenderTarget* const was = v->getRenderTarget();
    const Renderer::ClearOptions clearWas = s.renderer->getClearOptions();
    Renderer::ClearOptions clear = clearWas;
    clear.clearColor = {0, 0, 0, 0}, clear.clear = true, clear.discard = true;
    s.renderer->setClearOptions(clear);
    v->setRenderTarget(target);
    s.renderer->render(v);
    v->setRenderTarget(was);
    s.renderer->setClearOptions(clearWas);
  };

  if (st.steps.empty()) {
    renderLayer(st.target);
    st.seen = st.shot;
    if (owner) owner->cacheValid = false;
    return;
  }

  // Refresh compiled GPU steps and sync empirical transparent-input alpha probes.
  for (ScreenFx* fx : st.fx) {
    if (!fx) continue;
    screen_fresh(s, *fx);
    screen_probe_fills_alpha(s, *fx);
  }
  st.allPointwiseTight =
      st.aviutl.empty() && st.aePlugins.empty() && st.visionFx.empty() &&
      st.workers.empty() && !st.readsBehind && !st.wide &&
      std::all_of(st.fx.begin(), st.fx.end(), [](const ScreenFx* f) {
        return f && f->pointwise &&
               (f->preservesZeroAlpha || f->preservesAlpha);
      });

  // Skip re-rendering static unchanged layers whose cached output in
  // `st.between[0]` still matches every transform, material, camera, and
  // evaluated effect parameter (including generator workers when time & params
  // are unchanged).
  const auto step_comp = [&](size_t stepIdx) -> const StepComposite* {
    return stepIdx < st.stepComposites.size() ? &st.stepComposites[stepIdx]
                                              : nullptr;
  };
  const auto step_auto_self = [&](size_t stepIdx, char kind,
                                  size_t subIdx) -> bool {
    if (st.isAdjustmentLayer) return false;
    if (const StepComposite* comp = step_comp(stepIdx);
        comp && comp->bgOpacity > 1e-4f)
      return true;
    return kind == 0 && subIdx < st.fx.size() && st.fx[subIdx] &&
           st.fx[subIdx]->fillsAlpha;
  };
  const bool step0OpaqueWorker = [&]() {
    if (st.steps.empty() || st.steps[0] != 'w' || st.workers.empty() ||
        !st.workers[0] || st.workers[0]->desc.needs_input)
      return false;
    const StepComposite* comp = step_comp(0);
    if (comp && comp->opacity <= 1e-4f) return false;
    const bool autoSelf = step_auto_self(0, 'w', 0);
    return !(comp ? comp->active(autoSelf) : autoSelf);
  }();
  uint64_t fullKey = 0;
  const bool workersCacheable = std::all_of(
      st.workers.begin(), st.workers.end(),
      [](const std::shared_ptr<WorkerFxRun>& wr) {
        return wr && !wr->desc.outputs_depth && !wr->desc.needs_input;
      });
  const bool canCache =
      owner && owner->cacheEligible && workersCacheable &&
      (!owner->cacheNeedsGeneratorHead || step0OpaqueWorker) &&
      st.visionFx.empty() && st.aviutl.empty() && st.aePlugins.empty() &&
      st.between[0] && st.between[0]->getWidth() == w &&
      st.between[0]->getHeight() == h;
  if (canCache) {
    fullKey = owner->cacheBaseKey;
    fnv_mix(fullKey, &w, sizeof(w));
    fnv_mix(fullKey, &h, sizeof(h));
    if (!st.workers.empty()) {
      fnv_mix(fullKey, &s.now, sizeof(s.now));
      if (s.camera) {
        const math::mat4 camModel = s.camera->getModelMatrix();
        const math::mat4 camProj = s.camera->getProjectionMatrix();
        fnv_mix(fullKey, &camModel, sizeof(camModel));
        fnv_mix(fullKey, &camProj, sizeof(camProj));
      }
      for (const auto& wr : st.workers) {
        if (!wr) continue;
        fnv_mix(fullKey, &wr->stamp, sizeof(wr->stamp));
        fnv_mix(fullKey, &wr->reload_gen, sizeof(wr->reload_gen));
        const std::string wkey = wr->numbers_key();
        for (const auto& p : wr->desc.params) {
          const double v = numbers ? numbers(wkey, p.name, p.usual) : p.usual;
          fnv_mix(fullKey, &v, sizeof(v));
        }
      }
    }
    for (ScreenFx* fx : st.fx) {
      const auto stampTicks = fx->stamp.time_since_epoch().count();
      fnv_mix(fullKey, &stampTicks, sizeof(stampTicks));
      fnv_mix(fullKey, &fx->interop, sizeof(fx->interop));
      fnv_mix(fullKey, &fx->fillsAlpha, sizeof(fx->fillsAlpha));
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
        // Skip unused `time`/`frame`/`clip_time` uniform slots while hashing
        // without mutating `paramBuf`, so `screen_draw_fused`/`screen_draw`
        // reuse the already-filled buffer directly on cache misses.
        if (fx->usesTime) {
          fnv_mix(fullKey, fx->paramBuf.data(), fx->bytes);
        } else {
          const size_t nFloats = fx->bytes / 4;
          for (size_t fi = 0; fi < nFloats; ++fi) {
            bool skip = false;
            for (const ScreenFx::Field& f : fx->fields) {
              if ((f.kind == ScreenFx::FieldKind::Time ||
                   f.kind == ScreenFx::FieldKind::ClipTime ||
                   f.kind == ScreenFx::FieldKind::Frame) &&
                  fi >= f.at / 4 && fi < f.at / 4 + f.floats) {
                skip = true;
                break;
              }
            }
            if (!skip) fnv_mix(fullKey, &fx->paramBuf[fi], sizeof(float));
          }
        }
      }
    }
    fnv_mix(fullKey, &st.isAdjustmentLayer, sizeof(st.isAdjustmentLayer));
    for (const StepComposite& c : st.stepComposites) {
      fnv_mix(fullKey, &c.maskMode, sizeof(c.maskMode));
      fnv_mix(fullKey, &c.maskAuto, sizeof(c.maskAuto));
      fnv_mix(fullKey, &c.maskInvert, sizeof(c.maskInvert));
      fnv_mix(fullKey, &c.outputMode, sizeof(c.outputMode));
      fnv_mix(fullKey, &c.outputInvert, sizeof(c.outputInvert));
      fnv_mix(fullKey, c.bgColor, sizeof(c.bgColor));
      fnv_mix(fullKey, &c.bgOpacity, sizeof(c.bgOpacity));
      fnv_mix(fullKey, &c.blendMode, sizeof(c.blendMode));
      fnv_mix(fullKey, &c.opacity, sizeof(c.opacity));
      fnv_mix(fullKey, &c.externalMask, sizeof(c.externalMask));
    }
    if (owner->cacheValid && st.seen == st.between[0] && owner->cacheW == w &&
        owner->cacheH == h && owner->cacheLastKey == fullKey) {
      return;
    }
  } else if (owner) {
    owner->cacheValid = false;
  }

  // Build an ordered list of logical passes, skipping GPU steps whose
  // zero-strength bypass condition (`--bypass:<param>`) holds this frame:
  // - Contiguous pointwise GPU steps are fused into a single WGSL shader pass.
  // - If step 0 is pointwise, linear->sRGB is folded into that pass.
  // - If the final step is pointwise, sRGB->linear is folded into that pass.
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
    char kind = 0;
    size_t idx = 0;
    size_t stepIdx = 0;
    bool compActive = false;
    bool autoSelf = false;
  };
  std::vector<ActiveStep> active;
  active.reserve(st.steps.size());
  {
    size_t fi = 0, ai = 0, pi = 0, vi = 0, wi = 0;
    for (size_t si = 0; si < st.steps.size(); ++si) {
      const char stepKind = st.steps[si];
      const StepComposite* comp = step_comp(si);
      if (comp && comp->opacity <= 1e-4f) {
        if (stepKind == 0) ++fi;
        else if (stepKind == 'a') ++ai;
        else if (stepKind == 'p') ++pi;
        else if (stepKind == 'v') ++vi;
        else if (stepKind == 'w') ++wi;
        continue;
      }
      if (stepKind == 0) {
        if (fi < st.fx.size()) {
          const bool autoSelf = step_auto_self(si, 0, fi);
          const bool compActive =
              comp ? comp->active(autoSelf) : autoSelf;
          if (compActive || !is_bypassed(*st.fx[fi]))
            active.push_back({0, fi, si, compActive, autoSelf});
        }
        ++fi;
      } else if (stepKind == 'a') {
        const bool autoSelf = step_auto_self(si, 'a', ai);
        const bool compActive = comp ? comp->active(autoSelf) : autoSelf;
        active.push_back({'a', ai++, si, compActive, autoSelf});
      } else if (stepKind == 'p') {
        const bool autoSelf = step_auto_self(si, 'p', pi);
        const bool compActive = comp ? comp->active(autoSelf) : autoSelf;
        active.push_back({'p', pi++, si, compActive, autoSelf});
      } else if (stepKind == 'v') {
        const bool autoSelf = step_auto_self(si, 'v', vi);
        const bool compActive = comp ? comp->active(autoSelf) : autoSelf;
        active.push_back({'v', vi++, si, compActive, autoSelf});
      } else if (stepKind == 'w') {
        const bool autoSelf = step_auto_self(si, 'w', wi);
        const bool compActive = comp ? comp->active(autoSelf) : autoSelf;
        active.push_back({'w', wi++, si, compActive, autoSelf});
      }
    }
  }
  if (active.empty()) {
    if (useFlat) {
      screen_blit_flat(s, owner->flatTex, st.betweenTarget[0], w, h,
                       owner->flatRect, owner->flatWash, /*toLinear=*/true);
    } else {
      renderLayer(st.target);
      screen_place(s, st.shot, st.betweenTarget[0], w, h, nullptr);
    }
    st.seen = st.between[0];
    if (canCache) {
      owner->cacheValid = true;
      owner->cacheLastKey = fullKey;
      owner->cacheW = w;
      owner->cacheH = h;
    }
    return;
  }

  struct PlanStep {
    enum Kind {
      ToSrgb,
      FlatBlit,
      Fused,
      Gpu,
      Aviutl,
      AePlugin,
      Vision,
      Worker,
      ToLinear
    } kind;
    std::vector<ScreenFx*> fusedNodes;
    size_t fxIdx = 0;
    bool foldSrgb = false, foldLinear = false, foldFlat = false;
    size_t subIdx = 0;
    size_t stepIdx = 0;
    bool compActive = false;
    bool autoSelf = false;
  };
  std::vector<PlanStep> plan;
  bool srgbFolded = false, linearFolded = false;
  for (size_t i = 0; i < active.size();) {
    if (active[i].kind == 0 && !active[i].compActive &&
        st.fx[active[i].idx]->pointwise) {
      std::vector<ScreenFx*> nodes;
      size_t j = i;
      while (j < active.size() && active[j].kind == 0 &&
             !active[j].compActive && st.fx[active[j].idx]->pointwise) {
        nodes.push_back(st.fx[active[j].idx]);
        ++j;
      }
      const bool atStart = (i == 0);
      const bool atEnd = (j == active.size());
      if (atStart || atEnd || nodes.size() >= 2) {
        if (atStart) srgbFolded = true;
        if (atEnd) linearFolded = true;
        PlanStep ps{PlanStep::Fused, std::move(nodes),   0, atStart && !useFlat,
                    atEnd,           atStart && useFlat, 0};
        plan.push_back(std::move(ps));
      } else {
        for (size_t k = i; k < j; ++k)
          plan.push_back({PlanStep::Gpu, {}, active[k].idx, false, false, false,
                          0, active[k].stepIdx, false, false});
      }
      i = j;
      continue;
    }
    if (active[i].kind == 0)
      plan.push_back({PlanStep::Gpu, {}, active[i].idx, false, false, false, 0,
                      active[i].stepIdx, active[i].compActive,
                      active[i].autoSelf});
    else if (active[i].kind == 'a')
      plan.push_back({PlanStep::Aviutl, {}, 0, false, false, false,
                      active[i].idx, active[i].stepIdx, active[i].compActive,
                      active[i].autoSelf});
    else if (active[i].kind == 'p')
      plan.push_back({PlanStep::AePlugin, {}, 0, false, false, false,
                      active[i].idx, active[i].stepIdx, active[i].compActive,
                      active[i].autoSelf});
    else if (active[i].kind == 'v')
      plan.push_back({PlanStep::Vision, {}, 0, false, false, false,
                      active[i].idx, active[i].stepIdx, active[i].compActive,
                      active[i].autoSelf});
    else if (active[i].kind == 'w')
      plan.push_back({PlanStep::Worker, {}, 0, false, false, false,
                      active[i].idx, active[i].stepIdx, active[i].compActive,
                      active[i].autoSelf});
    ++i;
  }
  const bool headIsOpaqueGenerator =
      !active.empty() && active[0].kind == 'w' && !active[0].compActive &&
      active[0].idx < st.workers.size() && st.workers[active[0].idx] &&
      !st.workers[active[0].idx]->desc.needs_input;
  if (!srgbFolded && !headIsOpaqueGenerator)
    plan.insert(plan.begin(),
                {useFlat ? PlanStep::FlatBlit : PlanStep::ToSrgb});
  if (!linearFolded) plan.push_back({PlanStep::ToLinear});

  if (!useFlat && !headIsOpaqueGenerator) renderLayer(st.target);
  const bool wantHdr = st.aviutl.empty() && st.aePlugins.empty() &&
                       st.visionFx.empty() && st.workers.empty();
  PooledLayerSlot* scratchSlot =
      plan.size() > 1 ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                      : nullptr;
  // Convert the linear backdrop behind this layer into sRGB once per frame
  // whenever an active transition may read it as its default `endImage`.
  PooledLayerSlot* backdropSlot = nullptr;
  st.backdropSrgb = nullptr;
  if (st.backdropTex) {
    const bool needsEndBackdrop = std::any_of(
        active.begin(), active.end(), [&](const ActiveStep& a) {
          if (a.kind != 0 || a.idx >= st.fx.size()) return false;
          const ScreenFx* fx = st.fx[a.idx];
          return fx && std::find(fx->others.begin(), fx->others.end(),
                                 "endImage") != fx->others.end();
        });
    if (needsEndBackdrop) {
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

  Texture* cur =
      headIsOpaqueGenerator ? nullptr : (useFlat ? owner->flatTex : st.shot);
  // Choose the first output target by parity so the final pass always lands
  // directly in `st.between[0]` (the layer's single owned output texture).
  const size_t total = plan.size();
  if (!st.between[0] || !st.betweenTarget[0] || (total > 1 && !scratchSlot)) {
    st.backdropSrgb = nullptr;
    if (backdropSlot) screen_pool_release_layer(s, backdropSlot);
    if (scratchSlot) screen_pool_release_layer(s, scratchSlot);
    return;
  }
  for (size_t k = 0; k < total; ++k) {
    const bool toOut = ((total - k) % 2) == 1;
    RenderTarget* destRt =
        toOut ? st.betweenTarget[0] : scratchSlot->colorTarget;
    Texture* destTex = toOut ? st.between[0] : scratchSlot->tex;
    const PlanStep& step = plan[k];
    switch (step.kind) {
      case PlanStep::ToSrgb:
        screen_tone(s, cur, destRt, w, h, true);
        break;
      case PlanStep::FlatBlit:
        screen_blit_flat(s, cur, destRt, w, h, owner->flatRect, owner->flatWash,
                         /*toLinear=*/false);
        break;
      case PlanStep::ToLinear:
        screen_tone(s, cur, destRt, w, h, false);
        break;
      case PlanStep::Fused: {
        const size_t n = step.fusedNodes.size();
        if (!screen_draw_fused(s, st, step.fusedNodes.data(), n, step.foldSrgb,
                               step.foldLinear, cur, destRt, numbers, w, h,
                               false, step.foldFlat ? owner->flatRect : nullptr,
                               step.foldFlat ? owner->flatWash : nullptr)) {
          // Rare fallback if Dawn rejects the fused shader: run nodes cleanly
          // through ping-pong scratch and land in `destRt` without ever binding
          // `fCur` as both source texture and render target.
          PooledLayerSlot* tmp =
              screen_pool_acquire_layer(s, w, h, false, wantHdr);
          Texture* fCur = cur;
          const size_t subTotal = n +
                                  ((step.foldSrgb || step.foldFlat) ? 1 : 0) +
                                  (step.foldLinear ? 1 : 0);
          size_t subIdx = 0;
          const auto subDest = [&]() -> std::pair<RenderTarget*, Texture*> {
            const bool landOnDest = ((subTotal - subIdx) % 2) == 1;
            ++subIdx;
            if (landOnDest && fCur != destTex) return {destRt, destTex};
            if (tmp && fCur != tmp->tex) return {tmp->colorTarget, tmp->tex};
            if (scratchSlot && fCur != scratchSlot->tex)
              return {scratchSlot->colorTarget, scratchSlot->tex};
            return {st.betweenTarget[0], st.between[0]};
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
      case PlanStep::Gpu:
      case PlanStep::Aviutl:
      case PlanStep::AePlugin:
      case PlanStep::Vision:
      case PlanStep::Worker: {
        PooledLayerSlot* compSlot =
            step.compActive
                ? screen_pool_acquire_layer(s, w, h, false, wantHdr)
                : nullptr;
        RenderTarget* stepDest = compSlot ? compSlot->colorTarget : destRt;
        if (step.kind == PlanStep::Gpu) {
          ScreenFx& one = *st.fx[step.fxIdx];
          one.othersNow.clear();
          for (const std::string& nm : one.others) {
            if (nm == "sdf")
              one.othersNow.push_back(edge_compute(s, cur, w, h, 64));
            else
              one.othersNow.push_back(
                  textures ? textures(one.numbers_key(), nm) : nullptr);
          }
          screen_draw(s, st, one, cur, stepDest, numbers, w, h);
        } else if (step.kind == PlanStep::Aviutl) {
          auto& run = st.aviutl[step.subIdx];
          std::copy(st.box, st.box + 4, run->box);
          std::copy(st.thingSeen, st.thingSeen + 4, run->seen);
          run->ground = st.ground;
          run->sounds = &st.sounds;
          aviutl_draw_step(s, *run, cur, stepDest, numbers, w, h);
        } else if (step.kind == PlanStep::AePlugin) {
          ae_plugin_draw_step(s, *st.aePlugins[step.subIdx], cur, stepDest,
                              numbers, textures, w, h);
        } else if (step.kind == PlanStep::Vision) {
          vision_fx_draw_step(s, *st.visionFx[step.subIdx], cur, stepDest,
                              numbers, w, h);
        } else {
          auto& wr = *st.workers[step.subIdx];
          Texture* depthIn = nullptr;
          if (wr.desc.needs_depth) {
            if (!useFlat && !headIsOpaqueGenerator && st.shotSlot &&
                st.shotSlot->withDepth) {
              depthIn = screen_pool_depth(s, w, h);
            } else {
              depthIn = s.behindDepth;
            }
          }
          WorkerMeshInput meshIn;
          const WorkerMeshInput* meshPtr = nullptr;
          if (wr.desc.needs_mesh && owner && owner->workerMesh &&
              !owner->workerMesh->pos.empty()) {
            const Mesh& m = *owner->workerMesh;
            meshIn.pos = &m.pos;
            meshIn.nrm = &m.nrm;
            meshIn.uv = &m.uv;
            meshIn.idx = &m.idx;
            for (int c = 0; c < 4; ++c)
              for (int r = 0; r < 4; ++r)
                meshIn.model[c * 4 + r] = (float)owner->workerMeshModel[c][r];
            uint64_t mh = 14695981039346656037ull;
            const size_t np = m.pos.size(), ni = m.idx.size();
            fnv_mix(mh, &np, sizeof(np));
            fnv_mix(mh, &ni, sizeof(ni));
            fnv_mix(mh, &m.pos.front(), sizeof(float3));
            fnv_mix(mh, &m.pos[np / 2], sizeof(float3));
            fnv_mix(mh, &m.pos.back(), sizeof(float3));
            if (ni > 0) fnv_mix(mh, &m.idx.back(), sizeof(uint32_t));
            meshIn.version = mh ? mh : 1ull;
            meshPtr = &meshIn;
          }
          worker_fx_draw_step(s, wr, cur, stepDest, numbers, w, h, depthIn,
                              meshPtr);
        }
        if (compSlot) {
          static const StepComposite kDefaultComp;
          const StepComposite* c = step_comp(step.stepIdx);
          const StepComposite& comp = c ? *c : kDefaultComp;
          PooledLayerSlot* maskSlot = nullptr;
          Texture* maskTex = comp.externalMask;
          if (!maskTex && comp.externalMaskMesh &&
              comp.resolvedMask(step.autoSelf) ==
                  StepComposite::MaskExternal &&
              v) {
            maskSlot = screen_pool_acquire_layer(s, w, h, false, false);
            if (maskSlot &&
                screen_render_mesh_mask(s, comp.externalMaskMesh,
                                        comp.externalMaskPlace, &v->getCamera(),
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

  st.backdropSrgb = nullptr;
  if (backdropSlot) screen_pool_release_layer(s, backdropSlot);
  if (scratchSlot) screen_pool_release_layer(s, scratchSlot);
  st.seen = st.between[0];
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
  for (const Stage::Renderable& built : s.renderables)
    if ((built.of == e.sheet || (e.solid && built.of == e.solid)) &&
        !to->hasEntity(built.thing))
      (e.in ? e.in : s.scene)->remove(built.thing),
          s.scene->remove(built.thing), to->addEntity(built.thing);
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
  if (s.engine && (e.st.device[0] || e.st.device[1] || e.st.device[2])) {
    interop::on_driver(
        s.engine, [built = std::vector<void*>(e.st.device, e.st.device + 3)] {
          for (void* t : built)
            if (t) wgpuTextureRelease((WGPUTexture)t);
        });
    e.st.device[0] = e.st.device[1] = e.st.device[2] = nullptr;
  }
  screen_stack_off(s, e.st);
  if (e.sheet) take_off(s, e.sheet), delete e.sheet;
  if (e.solid) take_off(s, e.solid), delete e.solid;
  if (e.coverTarget) s.engine->destroy(e.coverTarget), e.coverTarget = nullptr;
  if (e.coverTex) {
    interop::invalidate_textures(s.engine);
    s.engine->destroy(e.coverTex), e.coverTex = nullptr;
  }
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

void stage_effects(Stage& s, ScreenStack& st, const std::string& files,
                   ScreenNumbers numbers, ScreenTextures textures) {
  bool hasExternal = false;
  for (const std::string& entry : script_files(files)) {
    if (entry == "none") continue;
    const std::string path = fx_entry_path(entry);
    if (worker_fx_is(path) || aviutl_is(path) || vision_fx_is(path) ||
        ae_plugin_is(path)) {
      hasExternal = true;
      break;
    }
  }
  if (!hasExternal) {
    screen_effects(s, st, files, std::move(numbers), std::move(textures));
    return;
  }
  if (st.files == files) return;
  s.over = nullptr;
  s.drawTarget = nullptr;
  s.view->setRenderTarget(nullptr);
  thing_effects(s, st, files);
  if (st.steps.empty()) return;
  if (!st.shot) {
    st.shot = screen_texture(s);
    st.depth = Texture::Builder()
                   .width((uint32_t)s.w)
                   .height((uint32_t)s.h)
                   .levels(1)
                   .usage(Texture::Usage::DEPTH_ATTACHMENT |
                          Texture::Usage::SAMPLEABLE)
                   .format(Texture::InternalFormat::DEPTH32F)
                   .build(*s.engine);
    st.target = RenderTarget::Builder()
                    .texture(RenderTarget::AttachmentPoint::COLOR, st.shot)
                    .texture(RenderTarget::AttachmentPoint::DEPTH, st.depth)
                    .build(*s.engine);
  }
  for (int k = 0; k < 2; ++k)
    if (!st.between[k])
      st.between[k] = screen_texture(s),
      st.betweenTarget[k] =
          RenderTarget::Builder()
              .texture(RenderTarget::AttachmentPoint::COLOR, st.between[k])
              .build(*s.engine);
  s.view->setRenderTarget(st.target);
  s.drawTarget = st.shot;
  s.over = [&s, &st, numbers, textures] {
    screen_frame_begin(s);
    for (ScreenFx* fx : st.fx) screen_fresh(s, *fx);
    const uint32_t w = (uint32_t)s.w, h = (uint32_t)s.h;
    const bool needsDepth =
        std::any_of(st.fx.begin(), st.fx.end(),
                    [](const ScreenFx* fx) { return fx && fx->depthMask != 0; }) ||
        std::any_of(st.workers.begin(), st.workers.end(),
                    [](const std::shared_ptr<WorkerFxRun>& wr) {
                      return wr && wr->desc.needs_depth;
                    });
    if (needsDepth && st.depth) {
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
    Texture* cur = st.shot;
    size_t iFx = 0, iAv = 0, iAe = 0, iVi = 0, iWk = 0;
    for (size_t idx = 0; idx < st.steps.size(); ++idx) {
      const char kind = st.steps[idx];
      const bool last = idx + 1 == st.steps.size();
      const int slot = cur == st.between[0] ? 1 : 0;
      if (kind == 0) {
        ScreenFx& one = *st.fx[iFx++];
        one.othersNow.clear();
        for (const std::string& nm : one.others) {
          if (nm == "depth")
            one.othersNow.push_back(st.depth);
          else
            one.othersNow.push_back(
                textures ? textures(one.numbers_key(), nm) : nullptr);
        }
        screen_draw(s, st, one, cur, last ? s.out : st.betweenTarget[slot],
                    numbers, w, h);
        cur = last ? nullptr : st.between[slot];
        continue;
      }
      RenderTarget* destRt = last ? s.out : st.betweenTarget[slot];
      Texture* destTex = last ? nullptr : st.between[slot];
      if (kind == 'w') {
        auto& wr = *st.workers[iWk++];
        worker_fx_draw_step(s, wr, cur, destRt, numbers, w, h,
                            wr.desc.needs_depth ? st.depth : nullptr, nullptr);
      } else if (kind == 'a') {
        auto& run = *st.aviutl[iAv++];
        run.ground = st.ground;
        run.sounds = &st.sounds;
        aviutl_draw_step(s, run, cur, destRt, numbers, w, h);
      } else if (kind == 'v') {
        vision_fx_draw_step(s, *st.visionFx[iVi++], cur, destRt, numbers, w, h);
      } else if (kind == 'p') {
        ae_plugin_draw_step(s, *st.aePlugins[iAe++], cur, destRt, numbers,
                            textures, w, h);
      }
      cur = destTex;
    }
  };
}

}  // namespace motolii
