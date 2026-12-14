// Effect pass execution, per-layer/stage stacks, and hot-reload sync.

#include "stage/effects/screen_fx.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

#include "community/quickjs/script.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_compute.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Texture;

void screen_place_wgpu(Stage& s, WGPUTexture fromW, WGPUTexture toW, uint32_t h,
                       const int* at) {
  if (!s.dawn || !fromW || !toW) return;
  if (at) {
    screen_place_texture(s, fromW, toW, (float)at[0],
                         (float)((int)h - at[1] - at[3]), (float)at[2],
                         (float)at[3], /*clearDst=*/true, /*flipY=*/false);
  } else if (DawnPass* copy = screen_shared_copy(s)) {
    copy->draw(*s.dawn, &fromW, 1, toW);
  }
}

void screen_tone_wgpu(Stage& s, WGPUTexture fromW, WGPUTexture toW,
                      bool toSrgb) {
  if (!s.dawn || !fromW || !toW) return;
  if (DawnPass* pass = screen_shared_tone(s, toSrgb))
    pass->draw(*s.dawn, &fromW, 1, toW);
}

WGPUTexture screen_clear_wgpu(Stage& s, ScreenStack& st) {
  if (!st.clearWgpu && s.dawn) {
    const uint32_t zero = 0;
    st.clearWgpu = s.dawn->create_texture(
        1, 1, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "screen_clear");
    if (st.clearWgpu) {
      WGPUTexelCopyTextureInfo dst{};
      dst.texture = st.clearWgpu;
      WGPUTexelCopyBufferLayout layout{};
      layout.bytesPerRow = 4;
      layout.rowsPerImage = 1;
      const WGPUExtent3D ext{1, 1, 1};
      wgpuQueueWriteTexture(s.dawn_queue(), &dst, &zero, 4, &layout, &ext);
    }
  }
  return st.clearWgpu;
}

Texture* screen_clear_texture(Stage& s, ScreenStack& st) {
  if (!st.clear) {
    if (WGPUTexture w = screen_clear_wgpu(s, st))
      st.clear = stage_import_texture(s, w, Texture::InternalFormat::RGBA8,
                                      Texture::Usage::SAMPLEABLE);
  }
  return st.clear;
}

void screen_draw_wgpu(Stage& s, ScreenStack& st, ScreenFx& fx, WGPUTexture fromW,
                      WGPUTexture toW, const ScreenNumbers& numbers, uint32_t w,
                      uint32_t h, bool over) {
  screen_frame_begin(s);
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (fx.isCompute) {
    screen_compute_wgpu(s, st, fx, fromW, toW, numbers, w, h, over);
    return;
  }
  if (!fx.gpuPass || !s.dawn || !fromW || !toW) return;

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
    if (fx.history && (fx.hw != hw || fx.hh != hh))
      s.dawn->release_texture(fx.history);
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
    const auto backdropSrgbW = [&]() -> WGPUTexture {
      return st.backdropSrgbWgpu
                 ? st.backdropSrgbWgpu
                 : (st.backdropSrgb ? stage_wgpu_of(s, st.backdropSrgb)
                                    : nullptr);
    };
    for (size_t k = own; k < read.size(); ++k) {
      const size_t oi = k - own;
      if (fx.others[oi] == "backdrop") {
        if (fx.linearSpace && st.backdropTex) {
          if (WGPUTexture bw = stage_wgpu_of(s, st.backdropTex)) {
            read[k] = bw;
            continue;
          }
        }
        if (WGPUTexture bw = backdropSrgbW()) {
          read[k] = bw;
          continue;
        }
        if (s.behindWgpu) {
          read[k] = s.behindWgpu;
          continue;
        }
      }
      if (oi < fx.othersWgpu.size() && fx.othersWgpu[oi]) {
        read[k] = fx.othersWgpu[oi];
        continue;
      }
      const bool end = fx.others[oi] == "endImage";
      Texture* explicitTex =
          oi < fx.othersNow.size() ? fx.othersNow[oi] : nullptr;
      WGPUTexture bw = end && !explicitTex ? backdropSrgbW() : nullptr;
      WGPUTexture wtex =
          explicitTex ? stage_wgpu_of(s, explicitTex)
          : end       ? (bw ? bw : screen_clear_wgpu(s, st))
                      : fromW;
      read[k] = wtex ? wtex : fromW;
    }
  };
  const auto drawPass = [&](WGPUTexture dst, bool blendOver) {
    DawnDrawOptions opts{};
    opts.blend_override =
        (int)(blendOver ? DawnBlend::AlphaOver : DawnBlend::Replace);
    opts.clear_target = !blendOver;
    opts.sampler_mode = fx.sampler;
    opts.uniform_data = fx.paramBuf.empty() ? nullptr : fx.paramBuf.data();
    opts.uniform_bytes = fx.bytes;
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
      if (into.wgpu[back]) drawPass(into.wgpu[back], false);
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
    if (idx < fx.targets.size()) {
      const ScreenFx::Target& last = fx.targets[idx];
      WGPUTexture src = last.persistent
                            ? last.wgpu[last.front]
                            : (pooled[idx] ? pooled[idx]->wgpu : nullptr);
      if (DawnPass* copy = screen_shared_copy(s); copy && src) {
        DawnDrawOptions opts{};
        opts.blend_override =
            (int)(over ? DawnBlend::AlphaOver : DawnBlend::Replace);
        opts.clear_target = !over;
        copy->draw_ex(*s.dawn, &src, 1, toW, opts);
      }
    }
  }
  releaseAll();
}

namespace {
void drop_fx_resources(Stage& s, ScreenFx& fx) {
  fx.gpuPass = nullptr;
  screen_compute_drop_instance(s, fx.computeInst);
  fx.computeProg.reset();
  screen_targets(s, fx, true);
  release_wgpu_texture(s.dawn.get(), fx.history);
  for (WGPUTexture& t : fx.imagesBuilt) release_wgpu_texture(s.dawn.get(), t);
  fx.imagesBuilt.clear();
}

void sync_from_shared(Stage& s, ScreenFx& fx, SharedScreen& sh) {
  const std::string file = fx.file;
  const std::string id = fx.instance_id;
  drop_fx_resources(s, fx);
  fx = sh.proto;
  fx.file = file;
  fx.instance_id = id;
  fx.cachedNumbersKey = id.empty() ? file : id + ":" + file;
  fx.shared = &sh;
  fx.gpuPass = sh.pass.get();
  fx.computeProg = sh.computeProg;
  fx.stamp = sh.stamp;
  fx.seen = sh.seen;
  // Precompute document parameter keys ("js_<stem>_<param>") once per reload.
  std::string stem = std::filesystem::path(file).stem().generic_string();
  for (char& c : stem)
    if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') ||
          (c >= 'a' && c <= 'z') || c == '_'))
      c = '_';
  const std::string pfx = (id.empty() ? "" : id + ":") + "js_" + stem + "_";
  for (ScreenFx::Field& f : fx.fields) {
    f.useCachedVal = false;
    if (f.kind == ScreenFx::FieldKind::Param) {
      for (uint32_t i = 0; i < f.floats && i < 4; ++i)
        f.docParamKeys[i] = pfx + f.paramNames[i];
    }
  }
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

void screen_stack_off(Stage& s, ScreenStack& st) {
  for (auto& [key, fx] : st.built) {
    if (!fx) continue;
    drop_fx_resources(s, *fx);
    delete fx;
  }
  st.built.clear();
  st.fx.clear();
  st.rack.clear();
  if (st.depthView)
    stage_view_destroy(s, st.depthView), st.depthView = nullptr;
  stage_destroy_rt(s, st.depthTarget);
  stage_destroy_texture(s, st.depthColor);
  if (st.shotSlot) {
    screen_pool_release_layer(s, st.shotSlot);
    st.shotSlot = nullptr;
    st.shot = nullptr;
    st.target = nullptr;
    st.depth = nullptr;
  } else {
    stage_destroy_rt(s, st.target);
    stage_destroy_texture(s, st.shot);
    stage_destroy_texture(s, st.depth);
  }
  stage_destroy_texture(s, st.clear);
  release_wgpu_texture(s.dawn.get(), st.clearWgpu);
  if (st.outSlot) {
    screen_pool_release_layer(s, st.outSlot);
    st.outSlot = nullptr;
    st.between[0] = nullptr;
    st.betweenTarget[0] = nullptr;
  }
  for (int k = 0; k < 2; ++k) {
    stage_destroy_rt(s, st.betweenTarget[k]);
    stage_destroy_texture(s, st.between[k]);
  }
  st.backdropSrgb = nullptr;
  st.backdropSrgbWgpu = nullptr;
  st.seen = nullptr;
  st.files.clear();
}

}  // namespace motolii
