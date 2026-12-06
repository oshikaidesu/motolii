// Drawing an effect: its passes run one over another, the stack of effects of a
// stage or layer, and the rebuild when the effect file is written over.

#include "stage/effects/screen_fx.h"

#include <backend/DriverEnums.h>
#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <filament/View.h>
#include <math/half.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <functional>
#include <map>
#include <string>
#include <system_error>
#include <vector>

#include "community/isf/isf.h"
#include "community/quickjs/script.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_compute.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Engine;
using filament::RenderTarget;
using filament::Texture;
namespace backend = filament::backend;
namespace math = filament::math;

void screen_place(Stage& s, Texture* from, RenderTarget* to, uint32_t,
                  uint32_t h, const int* at) {
  if (!s.dawn) return;
  WGPUTexture fromW = stage_wgpu_of(s, from);
  WGPUTexture toW = stage_wgpu_of(s, to);
  DawnPass* copy = screen_shared_copy(s);
  if (!copy || !fromW || !toW) return;
  if (at) {
    const int vp[4] = {at[0], (int)h - at[1] - at[3], at[2], at[3]};
    copy->draw(*s.dawn, &fromW, 1, toW, nullptr, 0, true, false, vp);
  } else {
    copy->draw(*s.dawn, &fromW, 1, toW);
  }
}

void screen_tone_wgpu(Stage& s, WGPUTexture fromW, WGPUTexture toW,
                      bool toSrgb) {
  if (!s.dawn || !fromW || !toW) return;
  std::unique_ptr<DawnPass>& one = s.place_tone[toSrgb ? 1 : 0];
  if (!one) {
    screen_cache(s);
    const std::string code =
        std::string(
            "@group(0) @binding(0) var source: texture_2d<f32>;\n@group(0) "
            "@binding(1) var near: sampler;\n") +
        (toSrgb
             ? "fn tone(c: vec3f) -> vec3f { return select(1.055 * pow(c, "
               "vec3f(1.0 / 2.4)) - 0.055, c * 12.92, c <= vec3f(0.0031308)); "
               "}\n"
             : "fn tone(c: vec3f) -> vec3f { return select(pow((c + 0.055) / "
               "1.055, vec3f(2.4)), c / 12.92, c <= vec3f(0.04045)); }\n") +
        "@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: "
        "vec2f) -> @location(0) vec4f {\n"
        "  let p = textureSampleLevel(source, near, uv, 0.0);\n  if (p.a <= "
        "0.0) { return vec4f(0.0); }\n"
        "  return vec4f(tone(clamp(p.rgb / p.a, vec3f(0.0), vec3f(1.0))) * "
        "p.a, p.a);\n}\n";
    one = DawnPass::create(*s.dawn, toSrgb ? "to sRGB" : "to linear",
                           code.c_str(), 1, 0);
  }
  if (one) one->draw(*s.dawn, &fromW, 1, toW);
}

void screen_tone(Stage& s, Texture* from, RenderTarget* to, uint32_t,
                 uint32_t, bool toSrgb) {
  screen_tone_wgpu(s, stage_wgpu_of(s, from), stage_wgpu_of(s, to), toSrgb);
}

Texture* screen_clear_texture(Stage& s, ScreenStack& st) {
  if (!st.clear && s.dawn) {
    const uint32_t zero = 0;
    st.clearWgpu = s.dawn->create_texture(
        1, 1, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "screen_clear");
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = st.clearWgpu;
    WGPUTexelCopyBufferLayout layout{};
    layout.bytesPerRow = 4;
    layout.rowsPerImage = 1;
    const WGPUExtent3D ext{1, 1, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst, &zero, 4, &layout, &ext);
    st.clear = stage_import_texture(s, st.clearWgpu, Texture::InternalFormat::RGBA8,
                                    Texture::Usage::SAMPLEABLE);
  }
  return st.clear;
}

void screen_draw_wgpu(Stage& s, ScreenStack& st, ScreenFx& fx, WGPUTexture fromW,
                      WGPUTexture toW, const ScreenNumbers& numbers, uint32_t w,
                      uint32_t h, bool over) {
  screen_frame_begin(s);
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (!fx.gpuPass || !s.dawn || !fromW || !toW) return;
  Texture* from = nullptr;

  const bool useOwn =
      fx.source ||
      std::find(fx.others.begin(), fx.others.end(), "endImage") !=
          fx.others.end();
  std::copy(useOwn ? st.own : st.frame, (useOwn ? st.own : st.frame) + 4,
            fx.frame);
  const auto passing = [&](int t) {
    for (int i = 0; i < 2; ++i) {
      const bool set = t >= 0 && fx.targets[(size_t)t].points[i];
      fx.pass[i] = set ? 0.0 : fx.frame[i],
      fx.pass[2 + i] = set ? 1.0 : fx.frame[2 + i];
    }
  };
  screen_targets(s, fx, false, w, h);
  if (fx.historyFrames) {
    const uint32_t hw =
                       (uint32_t)std::max(2L, std::lround(w * fx.historyShare)),
                   hh =
                       (uint32_t)std::max(2L, std::lround(h * fx.historyShare));
    if (fx.history && (fx.hw != hw || fx.hh != hh)) {
      wgpuTextureRelease(fx.history), fx.history = nullptr;
      s.dawn->bump_texture_gen();
    }
    if (!fx.history) {
      fx.hw = hw, fx.hh = hh;
      fx.history = s.dawn->create_texture(
          fx.hw, fx.hh, WGPUTextureFormat_RGBA8Unorm,
          WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
          "screen_history", (uint32_t)fx.historyFrames);
    }
    fx.head = (fx.head + 1) % fx.historyFrames;
    if (DawnPass* copy = screen_shared_copy(s)) {
      DawnDrawOptions ho{};
      ho.target_layer = (uint32_t)fx.head;
      copy->draw_ex(*s.dawn, &fromW, 1, fx.history, ho);
    }
  }
  screen_sounds(s, st, fx);
  std::vector<PooledTarget*> pooled(fx.targets.size(), nullptr);
  const auto releaseAll = [&] {
    for (PooledTarget*& pt : pooled) {
      if (pt) screen_pool_release_target(s, pt), pt = nullptr;
    }
  };
  std::vector<WGPUTexture> read((size_t)fx.textureCount, fromW);
  const auto gather = [&] {
    size_t target = 0;
    const size_t own = read.size() - fx.others.size();
    for (size_t k = 1; k < own; ++k) {
      if ((fx.layered >> k) & 1u) {
        read[k] = fx.history;
      } else if (target < fx.targets.size()) {
        const ScreenFx::Target& tgt = fx.targets[target];
        if (tgt.persistent)
          read[k] = tgt.wgpu[tgt.front];
        else
          read[k] = pooled[target] ? pooled[target]->wgpu : fromW;
        ++target;
      } else {
        read[k] = fromW;
        ++target;
      }
    }
    for (size_t k = own; k < read.size(); ++k) {
      const size_t oi = k - own;
      if (fx.others[oi] == "backdrop" && s.behindWgpu) {
        read[k] = s.behindWgpu;
        continue;
      }
      if (oi < fx.othersWgpu.size() && fx.othersWgpu[oi]) {
        read[k] = fx.othersWgpu[oi];
        fx.othersOwn.resize(fx.others.size()), fx.othersOwn[oi] = false;
        continue;
      }
      const bool end = fx.others[oi] == "endImage";
      Texture* explicitTex =
          oi < fx.othersNow.size() ? fx.othersNow[oi] : nullptr;
      Texture* resolved =
          explicitTex ? explicitTex
          : end       ? (st.backdropSrgb ? st.backdropSrgb
                                         : screen_clear_texture(s, st))
                      : from;
      WGPUTexture wtex = resolved ? stage_wgpu_of(s, resolved) : fromW;
      read[k] = wtex ? wtex : fromW;
      fx.othersOwn.resize(fx.others.size()),
          fx.othersOwn[oi] =
              read[k] == fromW || (st.backdropSrgb && resolved == st.backdropSrgb);
    }
  };
  const auto drawPass = [&](WGPUTexture dst, bool blendOver) {
    DawnDrawOptions opts{};
    opts.uniform_data = fx.paramBuf.empty() ? nullptr : fx.paramBuf.data();
    opts.uniform_bytes = fx.bytes;
    opts.blend_override =
        (int)(blendOver ? DawnBlend::AlphaOver : DawnBlend::Replace);
    opts.clear_target = !blendOver;
    opts.sampler_mode = fx.sampler;
    fx.gpuPass->draw_ex(*s.dawn, read.data(), (int)read.size(), dst, opts);
  };
  if (fx.passes.empty()) {
    gather();
    passing(-1);
    screen_parameters(s, fx, numbers, 0, w, h);
    drawPass(toW, over);
    return;
  }
  const int lastTargetIdx = fx.passes.back();
  const bool directFinal = lastTargetIdx >= 0 &&
                           !fx.targets[(size_t)lastTargetIdx].persistent &&
                           fx.targets[(size_t)lastTargetIdx].w == w &&
                           fx.targets[(size_t)lastTargetIdx].h == h;
  for (size_t p = 0; p < fx.passes.size(); ++p) {
    gather();
    const int t = fx.passes[p];
    const bool isDirectLast = directFinal && p + 1 == fx.passes.size();
    passing(t);
    screen_parameters(s, fx, numbers, (int)p,
                      t < 0 ? w : fx.targets[(size_t)t].w,
                      t < 0 ? h : fx.targets[(size_t)t].h);
    if (t < 0 || isDirectLast) {
      drawPass(toW, over);
      continue;
    }
    ScreenFx::Target& into = fx.targets[(size_t)t];
    if (into.persistent) {
      const int back = 1 - into.front;
      drawPass(into.wgpu[back], false);
      into.front = back;
    } else {
      PooledTarget* prev = pooled[(size_t)t];
      PooledTarget* next =
          screen_pool_acquire_target(s, into.w, into.h, into.fine);
      if (next) drawPass(next->wgpu, false);
      if (prev) screen_pool_release_target(s, prev);
      pooled[(size_t)t] = next;
    }
  }
  if (fx.passes.back() >= 0 && !directFinal) {
    const size_t idx = (size_t)fx.passes.back();
    const ScreenFx::Target& last = fx.targets[idx];
    WGPUTexture src =
        last.persistent ? last.wgpu[last.front] : pooled[idx]->wgpu;
    if (DawnPass* copy = screen_shared_copy(s); copy && src) {
      DawnDrawOptions opts{};
      opts.blend_override =
          (int)(over ? DawnBlend::AlphaOver : DawnBlend::Replace);
      opts.clear_target = !over;
      copy->draw_ex(*s.dawn, &src, 1, toW, opts);
    }
  }
  releaseAll();
}

void screen_draw(Stage& s, ScreenStack& st, ScreenFx& fx, Texture* from,
                 RenderTarget* to, const ScreenNumbers& numbers, uint32_t w,
                 uint32_t h, bool over) {
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (fx.isCompute) {
    screen_compute_draw(s, st, fx, from, to, numbers, w, h, over);
    return;
  }
  screen_draw_wgpu(s, st, fx, stage_wgpu_of(s, from), stage_wgpu_of(s, to),
                   numbers, w, h, over);
}

namespace {
void sync_from_shared(Stage& s, ScreenFx& fx, SharedScreen& sh) {
  fx.ownedPass.reset();
  screen_targets(s, fx, true);
  fx.parameters = sh.proto.parameters;
  fx.fields = sh.proto.fields;
  fx.bytes = sh.proto.bytes;
  fx.hasFrameRect = sh.proto.hasFrameRect;
  fx.pointwise = sh.proto.pointwise;
  fx.pointwiseSksl = sh.proto.pointwiseSksl;
  fx.preservesZeroAlpha = sh.proto.preservesZeroAlpha;
  fx.preservesAlpha = sh.proto.preservesAlpha;
  fx.fillsAlpha = sh.proto.fillsAlpha;
  fx.alphaProbeDone = false;
  if (sh.alphaProbe) {
    const int probed = sh.alphaProbe->load(std::memory_order_acquire);
    if (probed >= 0) {
      fx.fillsAlpha = (probed == 1);
      fx.alphaProbeDone = true;
    }
  }
  fx.usesTime = sh.proto.usesTime;
  fx.hasTimeFields = sh.proto.hasTimeFields;
  fx.timeSkipBits = sh.proto.timeSkipBits;
  fx.timeSkipMask = sh.proto.timeSkipMask;
  fx.cachedNumbersKey =
      fx.instance_id.empty() ? fx.file : fx.instance_id + ":" + fx.file;
  fx.spillKind = sh.proto.spillKind;
  fx.spillField = sh.proto.spillField;
  fx.spillScale = sh.proto.spillScale;
  fx.spillBase = sh.proto.spillBase;
  fx.spillCap = sh.proto.spillCap;
  fx.padSpec = sh.proto.padSpec;
  fx.bypassParam = sh.proto.bypassParam;
  fx.bypassField = sh.proto.bypassField;
  fx.bypassBelow = sh.proto.bypassBelow;
  // Precompute document parameter keys ("js_<stem>_<param>" with optional
  // instance prefix) once so per-frame evaluation never parses paths.
  std::string stem = std::filesystem::path(fx.file).stem().generic_string();
  for (char& c : stem)
    if (!(c >= '0' && c <= '9') && !(c >= 'A' && c <= 'Z') &&
        !(c >= 'a' && c <= 'z') && c != '_')
      c = '_';
  const std::string pfx =
      (fx.instance_id.empty() ? "" : fx.instance_id + ":") + "js_" + stem + "_";
  for (ScreenFx::Field& f : fx.fields) {
    f.useCachedVal = false;
    if (f.kind == ScreenFx::FieldKind::Param) {
      for (uint32_t i = 0; i < f.floats && i < 4; ++i)
        f.docParamKeys[i] = pfx + f.paramNames[i];
    }
  }
  fx.paramValsFrame = 0;
  fx.paramBufFrame = 0;
  fx.wgsl = sh.proto.wgsl;
  fx.uniformStruct = sh.proto.uniformStruct;
  fx.uniformVar = sh.proto.uniformVar;
  fx.sampleExpr = sh.proto.sampleExpr;
  fx.shared = &sh;
  fx.gpuPass = sh.pass.get();
  fx.sharedInterop = true;
  fx.isCompute = sh.proto.isCompute;
  fx.hasStepEntry = sh.proto.hasStepEntry;
  fx.computeStateCount = sh.proto.computeStateCount;
  fx.computeWgX = sh.proto.computeWgX;
  fx.computeWgY = sh.proto.computeWgY;
  fx.stepWgX = sh.proto.stepWgX;
  fx.computeProg = sh.computeProg;
  screen_compute_drop_instance(s, fx.computeInst);
  fx.trouble = sh.proto.trouble;
  fx.textureCount = sh.proto.textureCount;
  fx.targets = sh.proto.targets;
  fx.passes = sh.proto.passes;
  fx.layered = sh.proto.layered;
  fx.depthMask = sh.proto.depthMask;
  fx.historyFrames = sh.proto.historyFrames;
  fx.historyShare = sh.proto.historyShare;
  fx.others = sh.proto.others;
  fx.images = sh.proto.images;
  fx.sounds = sh.proto.sounds;
  fx.source = sh.proto.source;
  fx.spill = sh.proto.spill;
  fx.alpha = sh.proto.alpha;
  fx.sampler = sh.proto.sampler;
  fx.stamp = sh.stamp;
  fx.seen = sh.seen;
}
}  // namespace

void screen_fresh(Stage& s, ScreenFx& fx) {
  if (fx.seen == files_changed()) return;
  SharedScreen& sh = screen_shared(s, fx.file);
  fx.seen = sh.seen;
  if (sh.stamp == fx.stamp && fx.gpuPass == sh.pass.get() &&
      fx.computeProg == sh.computeProg)
    return;
  sync_from_shared(s, fx, sh);
}

bool screen_moved(const ScreenStack& st) {
  for (const ScreenFx* fx : st.fx)
    if (fx->seen != files_changed() && screen_stamp(fx->file) != fx->stamp)
      return true;
  return false;
}

ScreenFx* screen_built(Stage& s, ScreenStack& st, const std::string& entry) {
  // The entry may be "id:file" or just "file". Share the compiled GPU program
  // across all layers and stacked instances via StageFxCache, while keeping
  // per-instance state (persistent targets, history, instance_id) separate.
  const std::string id = fx_entry_id(entry);
  const std::string file = fx_entry_path(entry);
  ScreenFx*& built = st.built[entry];
  if (built) return built;
  built = new ScreenFx;
  built->file = file;
  built->instance_id = id;
  SharedScreen& sh = screen_shared(s, file);
  sync_from_shared(s, *built, sh);
  return built;
}

void screen_effects(Stage& s, ScreenStack& st, const std::string& files,
                    ScreenNumbers numbers, ScreenTextures textures) {
  if (st.files == files) return;
  st.files = files;
  // Release what was there: the stage draws to the screen again.
  s.over = nullptr;
  s.vizOver = nullptr;
  s.drawTarget = nullptr;
  s.view->setRenderTarget(nullptr);
  st.fx.clear();
  for (const std::string& file : script_files(files)) {
    // Filament's own settings files are laid on the view, not drawn; see
    // viewer_settings.h.
    if (file == "none" || std::filesystem::path(file).extension() == ".json")
      continue;
    ScreenFx* built = screen_built(s, st, file);
    if (built->gpuPass || (built->isCompute && built->computeProg))
      st.fx.push_back(built);
  }
  if (st.fx.empty()) return;
  const uint32_t w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (!st.shotSlot || st.shotSlot->w != w || st.shotSlot->h != h) {
    if (st.shotSlot) screen_pool_release_layer(s, st.shotSlot);
    st.shotSlot = screen_pool_acquire_layer(s, w, h, true, true);
  }
  if (!st.shotSlot) return;
  st.shot = st.shotSlot->tex;
  st.depth = screen_pool_depth(s, w, h);
  st.target = st.shotSlot->depthTarget ? st.shotSlot->depthTarget
                                       : st.shotSlot->colorTarget;
  for (int k = 0; k < 2 && st.fx.size() > 1; ++k) {
    if (!st.betweenSlot[k] || st.betweenSlot[k]->w != w ||
        st.betweenSlot[k]->h != h) {
      if (st.betweenSlot[k]) screen_pool_release_layer(s, st.betweenSlot[k]);
      st.betweenSlot[k] = screen_pool_acquire_layer(s, w, h, false, true);
    }
    if (st.betweenSlot[k]) {
      st.between[k] = st.betweenSlot[k]->tex;
      st.betweenTarget[k] = st.betweenSlot[k]->colorTarget;
    }
  }
  s.view->setRenderTarget(st.target);
  s.drawTarget = st.shot;
  // Optional Filament depth pre-pass runs inside Filament's frame.
  s.over = [&s, &st] {
    const bool needsDepth =
        std::any_of(st.fx.begin(), st.fx.end(),
                    [](const ScreenFx* fx) { return fx && fx->depthMask != 0; });
    if (!needsDepth || !st.depth) return;
    if (!st.depthView) {
      st.depthColor = Texture::Builder()
                          .width((uint32_t)s.w)
                          .height((uint32_t)s.h)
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
  };
  // Viz Compositor phase: executes WGSL stage chain outside beginFrame/endFrame.
  s.vizOver = [&s, &st, numbers, textures] {
    screen_frame_begin(s);
    for (ScreenFx* fx : st.fx) screen_fresh(s, *fx);
    const uint32_t sw = (uint32_t)s.w, sh = (uint32_t)s.h;
    if (!st.outSlot || st.outSlot->w != sw || st.outSlot->h != sh) {
      if (st.outSlot) screen_pool_release_layer(s, st.outSlot);
      st.outSlot = screen_pool_acquire_layer(s, sw, sh, false, false);
    }
    RenderTarget* finalRt = s.out ? s.out : (st.outSlot ? st.outSlot->colorTarget : nullptr);
    SharedImage* finalImg = s.outShared ? s.outShared : (st.outSlot ? st.outSlot->shared.get() : nullptr);
    if (!finalRt || !finalImg) return;
    std::vector<std::pair<size_t, size_t>> runs;
    for (size_t i = 0; i < st.fx.size();) {
      if (st.fx[i]->pointwise && st.fx[i]->sampler == 0) {
        size_t j = i + 1;
        while (j < st.fx.size() && st.fx[j]->pointwise &&
               st.fx[j]->sampler == 0)
          ++j;
        if (j - i >= 2) {
          runs.emplace_back(i, j);
          i = j;
          continue;
        }
      }
      runs.emplace_back(i, i + 1);
      ++i;
    }
    Texture* cur = st.shot;
    for (size_t r = 0; r < runs.size(); ++r) {
      const auto [fromIdx, toIdx] = runs[r];
      const bool last = r + 1 == runs.size();
      const int runSlot = cur == st.between[0] ? 1 : 0;
      RenderTarget* dest = last ? finalRt : st.betweenTarget[runSlot];
      Texture* destTex = last ? nullptr : st.between[runSlot];
      const size_t n = toIdx - fromIdx;
      if (n >= 2 &&
          screen_draw_fused(s, st, st.fx.data() + fromIdx, n, false, false, cur,
                            dest, numbers, sw, sh)) {
        cur = destTex;
        continue;
      }
      for (size_t k = fromIdx; k < toIdx; ++k) {
        const bool lastOfAll = last && k + 1 == toIdx;
        const int stepSlot = cur == st.between[0] ? 1 : 0;
        RenderTarget* stepTo = lastOfAll ? finalRt : st.betweenTarget[stepSlot];
        Texture* stepTex = lastOfAll ? nullptr : st.between[stepSlot];
        ScreenFx& one = *st.fx[k];
        one.othersNow.clear();
        for (const std::string& nm : one.others) {
          if (nm == "depth")
            one.othersNow.push_back(st.depth);
          else
            one.othersNow.push_back(textures ? textures(one.numbers_key(), nm)
                                             : nullptr);
        }
        screen_draw(s, st, one, cur, stepTo, numbers);
        cur = stepTex;
      }
    }
    finalImg->set_origin(SharedImageOrigin::TopLeft);
    finalImg->set_cleared(true);
    s.vizOut = finalImg;
  };
}

void screen_stack_off(Stage& s, ScreenStack& st) {
  if (!s.engine) return;
  for (auto& [key, fx] : st.built) {
    if (!fx) continue;
    fx->ownedPass.reset();
    fx->gpuPass = nullptr;
    screen_compute_drop_instance(s, fx->computeInst);
    fx->computeProg.reset();
    screen_targets(s, *fx, true);
    if (fx->history) {
      wgpuTextureRelease(fx->history), fx->history = nullptr;
      if (s.dawn) s.dawn->bump_texture_gen();
    }
    for (WGPUTexture t : fx->imagesBuilt) {
      if (t) {
        wgpuTextureRelease(t);
        if (s.dawn) s.dawn->bump_texture_gen();
      }
    }
    fx->imagesBuilt.clear();
    for (ScreenFx::Sound& snd : fx->sounds) snd.texture = nullptr;
    delete fx;
  }
  st.built.clear();
  st.fx.clear();
  st.rack.clear();
  if (st.depthView) s.engine->destroy(st.depthView), st.depthView = nullptr;
  if (st.depthTarget)
    s.engine->destroy(st.depthTarget), st.depthTarget = nullptr;
  if (st.depthColor) s.engine->destroy(st.depthColor), st.depthColor = nullptr;
  if (st.shotSlot) {
    screen_pool_release_layer(s, st.shotSlot);
    st.shotSlot = nullptr;
    st.shot = nullptr;
    st.target = nullptr;
    st.depth = nullptr;
  } else {
    stage_destroy_rt(s, st.target);
    stage_destroy_texture(s, st.shot);
    if (st.depth) s.engine->destroy(st.depth), st.depth = nullptr;
  }
  stage_destroy_texture(s, st.clear);
  if (st.clearWgpu) {
    wgpuTextureRelease(st.clearWgpu), st.clearWgpu = nullptr;
    if (s.dawn) s.dawn->bump_texture_gen();
  }
  if (st.outSlot) {
    screen_pool_release_layer(s, st.outSlot);
    st.outSlot = nullptr;
    st.between[0] = nullptr;
    st.betweenTarget[0] = nullptr;
  }
  for (int k = 0; k < 2; ++k) {
    if (st.betweenSlot[k]) {
      screen_pool_release_layer(s, st.betweenSlot[k]);
      st.betweenSlot[k] = nullptr;
      st.between[k] = nullptr;
      st.betweenTarget[k] = nullptr;
    } else {
      stage_destroy_rt(s, st.betweenTarget[k]);
      stage_destroy_texture(s, st.between[k]);
    }
  }
  st.seen = nullptr;
  st.files.clear();
}

}  // namespace motolii
