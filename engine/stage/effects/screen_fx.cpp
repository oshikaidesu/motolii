// Effect pass execution, per-layer/stage stacks, and hot-reload sync.

#include "stage/effects/screen_fx.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>

#include "shelf/fx_entry.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_compute.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_stage.h"

namespace motolii {

namespace {

DawnDrawOptions make_draw_opts(bool blendOver) {
  DawnDrawOptions opts{};
  opts.blend_override =
      (int)(blendOver ? DawnBlend::AlphaOver : DawnBlend::Replace);
  opts.clear_target = !blendOver;
  return opts;
}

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
  const std::string file = fx.file, id = fx.instance_id;
  drop_fx_resources(s, fx);
  fx = sh.proto;
  fx.file = file, fx.instance_id = id;
  fx.cachedNumbersKey = id.empty() ? file : id + ":" + file;
  fx.shared = &sh;
  fx.gpuPass = sh.pass.get();
  fx.computeProg = sh.computeProg;
  fx.stamp = sh.stamp, fx.seen = sh.seen;
  // Precompute document parameter keys ("js_<stem>_<param>") once per reload.
  std::string stem = std::filesystem::path(file).stem().generic_string();
  for (char& c : stem)
    if (!std::isalnum((unsigned char)c) && c != '_') c = '_';
  const std::string pfx = (id.empty() ? "" : id + ":") + "js_" + stem + "_";
  for (ScreenFx::Field& f : fx.fields) {
    f.useCachedVal = false;
    if (f.kind == ScreenFx::FieldKind::Param)
      for (uint32_t i = 0; i < f.floats && i < 4; ++i)
        f.docParamKeys[i] = pfx + f.paramNames[i];
  }
}

bool draw_inputs_ready(const Stage& s, const ScreenFx& fx, WGPUTexture fromW,
                       WGPUTexture toW) {
  return fx.gpuPass && s.dawn && toW && (fx.textureCount == 0 || fromW);
}

void draw_screen_pass(Stage& s, const ScreenFx& fx,
                      const std::vector<WGPUTexture>& read, WGPUTexture dst,
                      bool blendOver) {
  DawnDrawOptions opts = make_draw_opts(blendOver);
  opts.sampler_mode = fx.sampler;
  opts.uniform_data = fx.paramBuf.empty() ? nullptr : fx.paramBuf.data();
  opts.uniform_bytes = fx.bytes;
  fx.gpuPass->draw_ex(*s.dawn, read.empty() ? nullptr : read.data(),
                      (int)read.size(), dst, opts);
}

}  // namespace

void screen_place_wgpu(Stage& s, WGPUTexture fromW, WGPUTexture toW, uint32_t h,
                       const int* at) {
  if (!s.dawn || !fromW || !toW) return;
  if (at)
    screen_place_texture(s, fromW, toW, (float)at[0],
                         (float)((int)h - at[1] - at[3]), (float)at[2],
                         (float)at[3], /*clearDst=*/true, /*flipY=*/false);
  else if (DawnPass* copy = screen_shared_copy(s))
    copy->draw(*s.dawn, &fromW, 1, toW);
}

void screen_tone_wgpu(Stage& s, WGPUTexture fromW, WGPUTexture toW,
                      bool toSrgb) {
  if (!s.dawn || !fromW || !toW) return;
  if (DawnPass* pass = screen_shared_tone(s, toSrgb))
    pass->draw(*s.dawn, &fromW, 1, toW);
}

WGPUTexture screen_clear_wgpu(Stage& s, ScreenStack& st) {
  if (!st.clearWgpu && s.dawn) {
    st.clearWgpu = s.dawn->create_texture(
        1, 1, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "screen_clear");
    if (st.clearWgpu) {
      const uint32_t zero = 0;
      WGPUTexelCopyTextureInfo dst{};
      dst.texture = st.clearWgpu;
      WGPUTexelCopyBufferLayout layout{};
      layout.bytesPerRow = 4, layout.rowsPerImage = 1;
      const WGPUExtent3D ext{1, 1, 1};
      wgpuQueueWriteTexture(s.dawn_queue(), &dst, &zero, 4, &layout, &ext);
    }
  }
  return st.clearWgpu;
}

void screen_draw_wgpu(Stage& s, ScreenStack& st, ScreenFx& fx, WGPUTexture fromW,
                      WGPUTexture toW, const ScreenNumbers& numbers, uint32_t w,
                      uint32_t h, bool over) {
  screen_frame_begin(s);
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (fx.isCompute)
    return screen_compute_wgpu(s, st, fx, fromW, toW, numbers, w, h, over);
  if (!draw_inputs_ready(s, fx, fromW, toW)) return;

  const bool useOwn =
      fx.source ||
      std::find(fx.others.begin(), fx.others.end(), "endImage") !=
          fx.others.end();
  const double* frameSrc = useOwn ? st.own : st.frame;
  std::copy(frameSrc, frameSrc + 4, fx.frame);
  const auto passing = [&](int t) {
    for (int i = 0; i < 2; ++i) {
      const bool set = t >= 0 && fx.targets[(size_t)t].points[i];
      fx.pass[i] = set ? 0.0 : fx.frame[i];
      fx.pass[2 + i] = set ? 1.0 : fx.frame[2 + i];
    }
  };
  std::vector<WGPUTexture> prevPers(fx.targets.size(), nullptr);
  for (size_t i = 0; i < fx.targets.size(); ++i)
    if (fx.targets[i].persistent) prevPers[i] = fx.targets[i].wgpu[0];
  screen_targets(s, fx, false, w, h);
  const bool sameTime =
      fx.lastNow > -1e8 && std::fabs(s.now - fx.lastNow) < 1e-6;
  const bool seekReset =
      fx.lastNow > -1e8 && s.now < fx.lastNow - 1e-4;
  fx.lastNow = s.now;
  if (fx.historyFrames && fromW) {
    const uint32_t hw = (uint32_t)std::max(2L, std::lround(w * fx.historyShare)),
                   hh = (uint32_t)std::max(2L, std::lround(h * fx.historyShare));
    bool resetHist = seekReset;
    if (fx.history && (fx.hw != hw || fx.hh != hh)) {
      s.dawn->release_texture(fx.history);
      resetHist = true;
    }
    if (!fx.history) {
      fx.hw = hw, fx.hh = hh;
      fx.history = s.dawn->create_texture(
          hw, hh, WGPUTextureFormat_RGBA8Unorm,
          WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
          "screen_history", (uint32_t)fx.historyFrames);
      resetHist = true;
    }
    if (resetHist) {
      fx.head = 0;
    } else if (!sameTime || fx.head < 0) {
      fx.head = (fx.head + 1) % fx.historyFrames;
    }
    if (DawnPass* copy = screen_shared_copy(s)) {
      DawnDrawOptions ho{};
      if (resetHist) {
        for (int f = 0; f < fx.historyFrames; ++f) {
          ho.target_layer = (uint32_t)f;
          copy->draw_ex(*s.dawn, &fromW, 1, fx.history, ho);
        }
      } else {
        ho.target_layer = (uint32_t)fx.head;
        copy->draw_ex(*s.dawn, &fromW, 1, fx.history, ho);
      }
    }
  }
  // Keep persistent feedback targets stable across same-timestamp redraws.
  if (seekReset) {
    if (DawnPass* copy = screen_shared_copy(s)) {
      WGPUTexture clr = screen_clear_wgpu(s, st);
      if (clr) {
        for (ScreenFx::Target& tgt : fx.targets) {
          if (!tgt.persistent) continue;
          for (int k = 0; k < 2; ++k)
            if (tgt.wgpu[k]) copy->draw_ex(*s.dawn, &clr, 1, tgt.wgpu[k], make_draw_opts(false));
        }
      }
    }
  } else if (sameTime) {
    for (size_t i = 0; i < fx.targets.size(); ++i) {
      ScreenFx::Target& tgt = fx.targets[i];
      if (tgt.persistent && prevPers[i] && prevPers[i] == tgt.wgpu[0])
        tgt.front = 1 - tgt.front;
    }
  }
  screen_sounds(s, st, fx);
  std::vector<PooledTarget*> pooled(fx.targets.size(), nullptr);
  std::vector<WGPUTexture> read((size_t)fx.textureCount, fromW);
  const auto gather = [&] {
    if (read.empty()) return;
    const size_t own = read.size() - fx.others.size();
    size_t target = 0;
    for (size_t k = 1; k < own; ++k) {
      if ((fx.layered >> k) & 1u) {
        read[k] = fx.history;
      } else {
        if (target < fx.targets.size()) {
          const ScreenFx::Target& tgt = fx.targets[target];
          read[k] = tgt.persistent ? tgt.wgpu[tgt.front]
                                   : (pooled[target] ? pooled[target]->wgpu
                                                     : fromW);
        } else {
          read[k] = fromW;
        }
        ++target;
      }
    }
    for (size_t k = own; k < read.size(); ++k) {
      const size_t oi = k - own;
      if (fx.others[oi] == "backdrop") {
        WGPUTexture bw = fx.linearSpace ? st.backdropWgpu : nullptr;
        if (!bw) bw = st.backdropSrgbWgpu;
        if (!bw) bw = s.behindWgpu;
        if (bw) {
          read[k] = bw;
          continue;
        }
      }
      if (oi < fx.othersWgpu.size() && fx.othersWgpu[oi]) {
        read[k] = fx.othersWgpu[oi];
        continue;
      }
      WGPUTexture wtex = fromW;
      if (fx.others[oi] == "endImage")
        wtex = st.backdropSrgbWgpu ? st.backdropSrgbWgpu
                                   : screen_clear_wgpu(s, st);
      read[k] = wtex ? wtex : fromW;
    }
  };
  const auto drawPass = [&](WGPUTexture dst, bool blendOver) {
    draw_screen_pass(s, fx, read, dst, blendOver);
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
  if (lastTargetIdx >= 0 && !directFinal &&
      (size_t)lastTargetIdx < fx.targets.size()) {
    const size_t idx = (size_t)lastTargetIdx;
    const ScreenFx::Target& last = fx.targets[idx];
    WGPUTexture src = last.persistent
                          ? last.wgpu[last.front]
                          : (pooled[idx] ? pooled[idx]->wgpu : nullptr);
    if (DawnPass* copy = screen_shared_copy(s); copy && src)
      copy->draw_ex(*s.dawn, &src, 1, toW, make_draw_opts(over));
  }
  for (PooledTarget*& pt : pooled)
    if (pt) screen_pool_release_target(s, pt), pt = nullptr;
}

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
  return std::any_of(st.fx.begin(), st.fx.end(), [](const ScreenFx* fx) {
    return fx->seen != files_changed() && screen_stamp(fx->file) != fx->stamp;
  });
}

ScreenFx* screen_built(Stage& s, ScreenStack& st, const std::string& entry) {
  // Share compiled GPU program via StageFxCache; keep per-instance state separate.
  ScreenFx*& built = st.built[entry];
  if (built) return built;
  built = new ScreenFx;
  built->file = fx_entry_path(entry);
  built->instance_id = fx_entry_id(entry);
  sync_from_shared(s, *built, screen_shared(s, built->file));
  return built;
}

void screen_stack_off(Stage& s, ScreenStack& st) {
  for (auto& [key, fx] : st.built)
    if (fx) drop_fx_resources(s, *fx), delete fx;
  st.built.clear(), st.fx.clear(), st.rack.clear();
  if (st.depthView)
    stage_view_destroy(s, st.depthView), st.depthView = nullptr;
  stage_destroy_rt(s, st.depthTarget);
  stage_destroy_texture(s, st.depthColor);
  if (st.shotSlot) {
    screen_pool_release_layer(s, st.shotSlot);
    st.shotSlot = nullptr, st.shot = nullptr;
    st.target = nullptr, st.depth = nullptr;
  } else {
    stage_destroy_rt(s, st.target);
    stage_destroy_texture(s, st.shot);
    stage_destroy_texture(s, st.depth);
  }
  release_wgpu_texture(s.dawn.get(), st.clearWgpu);
  if (st.outSlot) {
    screen_pool_release_layer(s, st.outSlot);
    st.outSlot = nullptr, st.between[0] = nullptr, st.betweenTarget[0] = nullptr;
  }
  for (int k = 0; k < 2; ++k) {
    stage_destroy_rt(s, st.betweenTarget[k]);
    stage_destroy_texture(s, st.between[k]);
  }
  st.backdropWgpu = nullptr, st.backdropSrgbWgpu = nullptr;
  st.seen = nullptr, st.seenWgpu = nullptr;
  st.files.clear();
}

bool draw_inputs_ready(const Stage& s, const ScreenFx& fx, WGPUTexture fromW,
                       WGPUTexture toW) {
  return fx.gpuPass && s.dawn && toW && (fx.textureCount == 0 || fromW);
}

void draw_screen_pass(Stage& s, const ScreenFx& fx,
                      const std::vector<WGPUTexture>& read, WGPUTexture dst,
                      bool blendOver) {
  DawnDrawOptions opts = make_draw_opts(blendOver);
  opts.sampler_mode = fx.sampler;
  opts.uniform_data = fx.paramBuf.empty() ? nullptr : fx.paramBuf.data();
  opts.uniform_bytes = fx.bytes;
  fx.gpuPass->draw_ex(*s.dawn, read.empty() ? nullptr : read.data(),
                      (int)read.size(), dst, opts);
}

}  // namespace motolii
