#include "preview/playback_cache.h"

#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/Options.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>
#include <filament/View.h>
#include <sqlite3.h>
#include <sys/stat.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <filesystem>
#include <future>
#include <mutex>
#include <string>
#include <string_view>
#include <system_error>
#include <thread>
#include <utility>
#include <vector>

#include "base/hash.h"
#include "community/quickjs/script.h"
#include "document/document.h"
#include "document/evaluate/value_at.h"
#include "document/marks.h"
#include "document/scripts/scripts.h"
#include "shelf/shelf_folders.h"
#include "stage/canvas/canvas_cache.h"
#include "stage/live.h"
#include "stage/render/render_layers.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;
using filament::View;
namespace backend = filament::backend;

namespace {

// Rebuilds runs from state and signals that the set of cached frames changed.
void stage_cache_tell(StageCache& k) {
  std::string runs;
  for (int i = 0; i < (int)k.state.size(); ++i) {
    if (k.state[i] != 2 || (i > 0 && k.state[i - 1] == 2)) continue;
    int j = i;
    while (j + 1 < (int)k.state.size() && k.state[j + 1] == 2) ++j;
    runs += (runs.empty() ? "" : " ") + std::to_string(i) + " " +
            std::to_string(j + 1);
  }
  {
    std::lock_guard<std::mutex> hold(k.runsLock);
    k.runs = std::move(runs);
  }
  k.told.fetch_add(1, std::memory_order_release);
}

// Layer-0 UI metadata that never changes rendered composition pixels.
bool is_non_visual_stage_meta(std::string_view name) {
  return name == "mark" || name == "guide_x" || name == "guide_y" ||
         name == "work_in" || name == "work_out" || name == "mark_colour";
}

// Hashes everything that affects rendered composition pixels: full logical
// size, visual keyframes/words from CoreDocument, external file mtimes/sizes,
// and easing expressions.
uint64_t stage_cache_key(Doc& d, int w, int h) {
  doc_core_refresh(d);
  uint64_t hash = kFnv1aOffset;
  const auto add = [&](std::string_view s) {
    hash = fnv1a64(s, hash);
    hash = fnv1a64_mix(hash, 0xff);
  };
  const auto add_num = [&](double v) {
    char buf[40];
    std::snprintf(buf, sizeof buf, "%.17g", v);
    add(buf);
  };
  add(std::to_string(w) + "x" + std::to_string(h));

  for (const auto& [lid, _] : d.core.layers()) {
    const core::Layer* l = doc_core_committed_layer(d, lid);
    if (!l) continue;
    const std::string lidStr = std::to_string(lid);
    for (const auto& [name, prop] : l->properties) {
      if (!prop.hasWord) continue;
      if (lid == 0 && is_non_visual_stage_meta(name)) continue;
      const std::string& val = prop.word;
      add("W");
      add(lidStr);
      add(name);
      add(val);
      if (name == "file" || name == "fx" || name == "script") {
        for (const std::string& one :
             name == "file" ? std::vector<std::string>{val}
                            : script_files(val)) {
          const std::string path =
              name == "file" ? one : fx_entry_path(one);
          std::error_code ec;
          const auto mtime = std::filesystem::last_write_time(path, ec);
          const auto fsize = std::filesystem::file_size(path, ec);
          if (!ec) {
            add(std::to_string((long long)mtime.time_since_epoch().count()) +
                "." + std::to_string(fsize));
          }
        }
      }
    }
    for (const auto& [name, prop] : l->properties) {
      if (!prop.hasNumeric) continue;
      if (lid == 0 && is_non_visual_stage_meta(name)) continue;
      add("K");
      add(lidStr);
      add(name);
      const size_t n = prop.key_count();
      for (size_t i = 0; i < n; ++i) {
        add_num(prop.key_time(i));
        add_num(prop.key_value(i));
        add(doc_core_easing_word(prop, i));
      }
    }
  }

  const auto& easings = d.core.easings();
  std::vector<const std::string*> enames;
  enames.reserve(easings.size());
  for (const auto& [name, _] : easings) enames.push_back(&name);
  std::sort(enames.begin(), enames.end(),
            [](const std::string* a, const std::string* b) { return *a < *b; });
  for (const std::string* np : enames) {
    add("E");
    add(*np);
    add(easings.find(*np)->second);
  }
  return hash;
}

std::filesystem::path stage_cache_file(const StageCache& k, int frameIndex) {
  char name[64];
  std::snprintf(name, sizeof name, "stage_%016llx_%05d.zst",
                (unsigned long long)k.key, frameIndex);
  return cache_dir() / name;
}

// Plain single-video/audio scenes without shaders, layer effects, vectors, or
// 3D play natively at 60fps; skip background disk caching to avoid rewinding
// live video decoders.
bool is_plain_media_scene(const Doc& d, const Stage& s) {
  if (s.vizOver || s.behindRead || s.backdropRead) return false;
  if (!d.effects.layerFx.empty() || !d.effects.reads.empty()) return false;
  if (!s.continuousVectors.empty()) return false;
  for (const auto& m : s.mattes)
    if (m.scene) return false;
  int videoCount = 0;
  for (const auto& [id, shown] : d.on_stage.shown) {
    if (shown.drawn || shown.solid || shown.shape || shown.sketch ||
        shown.grains || shown.splatFx || shown.pointsFx ||
        !shown.deep.empty() || shown.clipped) {
      return false;
    }
    if (shown.video) {
      ++videoCount;
      if (videoCount > 1) return false;
    }
  }
  return true;
}

void ram_clear(StageCache& k) {
  k.ram.clear();
  k.ramBytes = 0;
  k.shown_at = -1;
  k.shown_key = 0;
  k.shown_w = 0;
  k.shown_h = 0;
}

void ram_put(StageCache& k, int frame, std::vector<uint8_t> pixels) {
  const size_t bytes = pixels.size();
  if (bytes == 0 || bytes > StageCache::kRamLimit) return;
  if (auto it = k.ram.find(frame); it != k.ram.end()) {
    k.ramBytes -= it->second.pixels.size();
    k.ram.erase(it);
  }
  while (k.ramBytes + bytes > StageCache::kRamLimit && !k.ram.empty()) {
    auto oldest = k.ram.begin();
    for (auto it = k.ram.begin(); it != k.ram.end(); ++it) {
      if (it->second.useSeq < oldest->second.useSeq) oldest = it;
    }
    k.ramBytes -= oldest->second.pixels.size();
    k.ram.erase(oldest);
  }
  StageCache::RamEntry entry;
  entry.frame = frame;
  entry.key = k.key;
  entry.w = k.w;
  entry.h = k.h;
  entry.useSeq = ++k.ramUseSeq;
  entry.pixels = std::move(pixels);
  k.ramBytes += bytes;
  k.ram.emplace(frame, std::move(entry));
}

void drain_prefetch_all(StageCache& k) {
  for (auto& job : k.prefetch) {
    if (job.fut.valid()) delete job.fut.get();
  }
  k.prefetch.clear();
}

// Reaps any completed async SSD reads into `k.ram` without blocking.
void harvest_ready_prefetch(StageCache& k, size_t expectedBytes) {
  for (auto it = k.prefetch.begin(); it != k.prefetch.end();) {
    if (!it->fut.valid()) {
      it = k.prefetch.erase(it);
      continue;
    }
    if (it->fut.wait_for(std::chrono::milliseconds(0)) !=
        std::future_status::ready) {
      ++it;
      continue;
    }
    std::vector<uint8_t>* got = it->fut.get();
    if (got && it->key == k.key && it->w == k.w && it->h == k.h &&
        got->size() == expectedBytes) {
      ram_put(k, it->frame, std::move(*got));
    }
    delete got;
    it = k.prefetch.erase(it);
  }
}

void reopen_probed_frames(StageCache& k) {
  for (uint8_t& st : k.state) {
    if (st == 1) st = 0;
  }
}

void evict_worker_loop(StageCache* k) {
  for (;;) {
    StageCache::EvictJob job;
    {
      std::unique_lock<std::mutex> hold(k->evictLock);
      k->evictCv.wait(hold, [k] {
        return k->evictStop.load(std::memory_order_acquire) ||
               !k->evictQueue.empty();
      });
      if (k->evictStop.load(std::memory_order_acquire)) return;
      job = std::move(k->evictQueue.front());
      k->evictQueue.pop_front();
    }
    if (k->liveKey.load(std::memory_order_acquire) == job.evicted) continue;
    std::error_code e;
    for (const auto& f : std::filesystem::directory_iterator(job.dir, e)) {
      if (k->evictStop.load(std::memory_order_acquire) ||
          k->liveKey.load(std::memory_order_acquire) == job.evicted)
        break;
      if (f.path().filename().generic_string().rfind(job.prefix, 0) == 0)
        std::filesystem::remove(f.path(), e);
    }
  }
}

void enqueue_evict(StageCache& k, std::filesystem::path dir,
                   std::string prefix, uint64_t evicted) {
  std::lock_guard<std::mutex> hold(k.evictLock);
  if (k.evictStop.load(std::memory_order_acquire)) return;
  if (k.evictQueue.size() >= StageCache::kMaxEvictQueue)
    k.evictQueue.pop_front();
  k.evictQueue.push_back({std::move(dir), std::move(prefix), evicted});
  if (!k.evictWorker.joinable()) {
    k.evictWorker = std::thread(evict_worker_loop, &k);
  }
  k.evictCv.notify_one();
}

}  // namespace

void StageCache::stop() {
  for (auto& job : prefetch) {
    if (job.fut.valid()) delete job.fut.get();
  }
  prefetch.clear();
  {
    std::lock_guard<std::mutex> hold(evictLock);
    evictStop.store(true, std::memory_order_release);
    evictQueue.clear();
  }
  evictCv.notify_all();
  if (evictWorker.joinable()) evictWorker.join();
}

void stage_cache_mark_needed(StageCache& k) {
  if (k.needed) return;
  k.needed = true;
  k.light_probes = 0;
  reopen_probed_frames(k);
}

void stage_cache_fresh(StageCache& k, Doc& d, Stage& s, long revision,
                       int rate) {
  if (k.revision == revision && k.seen == files_changed() && k.w == s.w &&
      k.h == s.h)
    return;
  const bool sameSize = (k.w == s.w && k.h == s.h);
  k.revision = revision, k.seen = files_changed(), k.w = s.w, k.h = s.h;
  if (d.on_stage.shown.empty() && !s.vizOver) {
    drain_prefetch_all(k);
    ram_clear(k);
    k.state.clear();
    k.needed = false;
    k.heavy_streak = 0;
    k.light_probes = 0;
    if (k.target) stage_destroy_rt(s, k.target), stage_destroy_texture(s, k.into);
    release_wgpu_texture(s.dawn.get(), k.shown);
    stage_cache_tell(k);
    return;
  }
  const uint64_t nextKey = stage_cache_key(d, s.w, s.h);
  double wFrom = 0.0, wTo = 0.0;
  doc_work(d, &wFrom, &wTo);
  const size_t expectedFrames =
      (size_t)std::max(1.0, std::ceil(std::max(doc_seconds(d), wTo) * rate)) +
      1;
  // Non-visual edits (guides, markers, work area) leave nextKey unchanged,
  // preserving both RAM and SSD playback caches intact.
  if (sameSize && nextKey == k.key && k.state.size() == expectedFrames) return;
  drain_prefetch_all(k);
  ram_clear(k);
  k.key = nextKey;
  k.liveKey.store(k.key, std::memory_order_release);
  std::erase(k.keys, k.key);
  k.keys.push_back(k.key);
  // Delete the frames of the document as it was three changes ago on the owned
  // worker thread, skipping deletion if Undo/Redo reactivated that key.
  if (k.keys.size() > 3) {
    const uint64_t evicted = k.keys.front();
    k.keys.pop_front();
    if (evicted != k.key) {
      char gone[32];
      std::snprintf(gone, sizeof gone, "stage_%016llx_",
                    (unsigned long long)evicted);
      enqueue_evict(k, cache_dir(), std::string(gone), evicted);
    }
  }
  k.state.assign(expectedFrames, 0);
  k.needed = false;
  k.heavy_streak = 0;
  k.light_probes = 0;
  if (k.target) stage_destroy_rt(s, k.target), stage_destroy_texture(s, k.into);
  release_wgpu_texture(s.dawn.get(), k.shown);
  // Scan existing cache files for this key in one directory pass.
  char prefixBuf[32];
  std::snprintf(prefixBuf, sizeof prefixBuf, "stage_%016llx_",
                (unsigned long long)k.key);
  const std::string prefix(prefixBuf);
  std::error_code dirErr;
  for (const auto& entry :
       std::filesystem::directory_iterator(cache_dir(), dirErr)) {
    const std::string name = entry.path().filename().generic_string();
    if (name.rfind(prefix, 0) != 0 || name.size() < prefix.size() + 5) continue;
    if (name.compare(name.size() - 4, 4, ".zst") != 0) continue;
    const std::string idxStr =
        name.substr(prefix.size(), name.size() - prefix.size() - 4);
    char* end = nullptr;
    const long idx = std::strtol(idxStr.c_str(), &end, 10);
    if (end && *end == '\0' && idx >= 0 && idx < (long)k.state.size()) {
      k.state[(size_t)idx] = 2;
      k.needed = true;
    }
  }
  stage_cache_tell(k);
}

bool stage_cache_one(StageCache& k, Doc& d, Stage& s, int rate,
                     double budget_ms) {
  // Never hold d.lock across GPU draw/readPixels/flushAndWait; lock only around
  // document inspection and time_is().
  if (!k.needed && k.light_probes >= 2 && !s.vizOver) return false;
  double from = 0.0, to = 0.0;
  {
    std::lock_guard<std::recursive_timed_mutex> holding(d.lock);
    // Never pollute full-composition SSD cache with working camera, isolated
    // group focus, transparent preview, empty scenes, or plain single video.
    if (d.working_camera.asked || d.isolated_group > 0 || s.transparentStage ||
        (d.on_stage.shown.empty() && !s.vizOver) || is_plain_media_scene(d, s))
      return false;
    doc_work(d, &from, &to);
  }
  const int workStart = std::max(0, (int)std::floor(from * rate));
  const int workEnd = std::min((int)k.state.size(), (int)std::ceil(to * rate));
  if (workStart >= workEnd) return false;
  if (k.needed) reopen_probed_frames(k);
  // Pick the next uncached frame starting at the playhead and wrapping to work
  // start so the green cache bar grows continuously from where the user works.
  const int playFrame =
      std::clamp((int)std::lround(s.now * rate), workStart, workEnd - 1);
  int at = -1;
  for (int i = playFrame; i < workEnd; ++i) {
    if (k.state[(size_t)i] == 0) {
      at = i;
      break;
    }
  }
  if (at < 0) {
    for (int i = workStart; i < playFrame; ++i) {
      if (k.state[(size_t)i] == 0) {
        at = i;
        break;
      }
    }
  }
  if (at < 0) return false;
  if (!k.target) {
    k.into = Texture::Builder()
                 .width(s.w)
                 .height(s.h)
                 .levels(1)
                 .format(Texture::InternalFormat::RGBA8)
                 .usage(Texture::Usage::COLOR_ATTACHMENT |
                        Texture::Usage::SAMPLEABLE | Texture::Usage::BLIT_SRC)
                 .build(*s.engine);
    k.target = RenderTarget::Builder()
                   .texture(RenderTarget::AttachmentPoint::COLOR, k.into)
                   .build(*s.engine);
  }
  const auto t0 = std::chrono::steady_clock::now();
  const double playhead = s.now;
  // Render at full 100% composition resolution with desk preview and dynamic
  // downscaling disabled, and frame-exact video stepping (by_clock = false),
  // so cached .zst frames match export pixel-for-pixel.
  const uint32_t wasDeskW = s.desk.w;
  const bool wasByClock = s.by_clock;
  const View::DynamicResolutionOptions wasDynRes =
      s.view->getDynamicResolutionOptions();
  const View::BlendMode wasBlend = s.view->getBlendMode();
  struct CacheRenderGuard {
    Stage& s;
    uint32_t deskW;
    bool byClock;
    View::DynamicResolutionOptions dynRes;
    View::BlendMode blend;
    ~CacheRenderGuard() {
      s.desk.w = deskW;
      s.by_clock = byClock;
      s.view->setDynamicResolutionOptions(dynRes);
      s.view->setBlendMode(blend);
    }
  } renderGuard{s, wasDeskW, wasByClock, wasDynRes, wasBlend};
  s.desk.w = 0;
  s.by_clock = false;
  if (wasDynRes.enabled) {
    View::DynamicResolutionOptions full{};
    full.enabled = false;
    s.view->setDynamicResolutionOptions(full);
  }
  s.view->setBlendMode(View::BlendMode::OPAQUE);
  {
    std::lock_guard<std::recursive_timed_mutex> holding(d.lock);
    const DocExact exact(d);
    time_is(s, (double)at / rate);
  }
  k.dirty_scene = true;
  const double moment = std::chrono::duration<double, std::milli>(
                            std::chrono::steady_clock::now() - t0)
                            .count();
  RenderTarget* wasOut = s.out;
  SharedImage* wasOutShared = s.outShared;
  Texture* const wasInto = s.drawTarget;
  const bool hasOver = (s.vizOver != nullptr);
  s.out = k.target;
  s.outShared = nullptr;
  if (!hasOver) {
    s.drawTarget = k.into;
    s.view->setRenderTarget(k.target);
  }
  std::vector<uint8_t> pixels((size_t)s.w * s.h * 4);
  if (!begins(s)) {
    if (!hasOver) s.view->setRenderTarget(nullptr);
    s.out = wasOut, s.outShared = wasOutShared, s.drawTarget = wasInto;
    s.now = playhead;
    return false;
  }
  textures_of(s);
  if (!s.vizOver) {
    s.renderer->readPixels(
        k.target, 0, 0, (uint32_t)s.w, (uint32_t)s.h,
        backend::PixelBufferDescriptor(pixels.data(), pixels.size(),
                                       backend::PixelDataFormat::RGBA,
                                       backend::PixelDataType::UBYTE));
  }
  s.renderer->endFrame();
  s.inFilamentFrame = false;
  if (s.vizOver) {
    stage_run_viz(s);
    if (s.vizOut && s.dawn) {
      if (WGPUTexture tex = s.vizOut->begin_dawn(true)) {
        s.dawn->readback_rgba8(
            tex, (uint32_t)s.w, (uint32_t)s.h, pixels.data(),
            s.vizOut->origin() == SharedImageOrigin::BottomLeft);
      }
    }
  } else {
    s.engine->flushAndWait();
  }
  double gpu = 0.0;
  for (const auto& f : s.renderer->getFrameInfoHistory(2))
    if (f.gpuFrameComplete > 0 && f.backendBeginFrame > 0)
      gpu = std::max(gpu,
                     (double)(f.gpuFrameComplete - f.backendBeginFrame) / 1e6);
  if (std::getenv("MOTOLII_KEEP_LOG"))
    std::fprintf(stderr, "CACHED %d moment %.1f gpu %.1f ms\n", at, moment,
                 gpu);
  if (!hasOver) {
    s.view->setRenderTarget(nullptr);
  }
  s.out = wasOut, s.outShared = wasOutShared, s.drawTarget = wasInto;
  s.now = playhead;
  const bool heavy = moment > budget_ms || gpu > budget_ms * 1.35;
  if (heavy) {
    ++k.heavy_streak;
    if (hasOver || k.heavy_streak >= 2) {
      const bool becameNeeded = !k.needed;
      k.needed = true;
      // Backfill any earlier probed frames so the timeline bar has zero gaps.
      if (becameNeeded) reopen_probed_frames(k);
    }
  } else {
    k.heavy_streak = 0;
  }
  if (k.needed) {
    k.light_probes = 0;
    std::vector<uint8_t> forDisk = pixels;
    ram_put(k, at, std::move(pixels));
    ++cache_unwritten;
    cache_write(stage_cache_file(k, at), std::move(forDisk));
    k.state[(size_t)at] = 2;
    stage_cache_tell(k);
    return true;
  }
  k.state[(size_t)at] = 1;
  // Stop idle probing once two consecutive frames render within budget; live
  // playback still enables caching if a later section drops frames.
  return ++k.light_probes < 2;
}

bool stage_cache_show(StageCache& k, Stage& s, Live* l, double now, int rate,
                      int workStart, int workEnd, bool loop) {
  const int at = (int)std::lround(now * rate);
  if (at < 0 || at >= (int)k.state.size() || k.state[(size_t)at] != 2)
    return false;
  const size_t size = (size_t)s.w * s.h * 4;
  if (k.w != s.w || k.h != s.h) return false;

  harvest_ready_prefetch(k, size);

  const int end = (workEnd > workStart && workEnd <= (int)k.state.size())
                      ? workEnd
                      : (int)k.state.size();
  const int start = std::clamp(workStart, 0, std::max(0, end - 1));
  const auto schedule_prefetch = [&](int startFrom) {
    const auto read = [size](std::filesystem::path file) {
      auto* p = new std::vector<uint8_t>();
      if (!cache_read(file, *p, size)) delete p, p = nullptr;
      return p;
    };
    const int span = end - start;
    if (span <= 0) return;
    for (int step = 1;
         step <= (int)StageCache::kPrefetchDepth &&
         k.prefetch.size() < StageCache::kPrefetchDepth;
         ++step) {
      int cand = startFrom + step;
      if (cand >= end) {
        if (!loop) break;
        cand = start + ((cand - start) % span);
      }
      if (cand < 0 || cand >= (int)k.state.size() || k.state[(size_t)cand] != 2)
        continue;
      if (k.ram.count(cand)) continue;
      bool inFlight = false;
      for (const auto& j : k.prefetch) {
        if (j.frame == cand && j.key == k.key) {
          inFlight = true;
          break;
        }
      }
      if (inFlight) continue;
      k.prefetch.push_back(
          {cand, k.key, s.w, s.h,
           std::async(std::launch::async, read, stage_cache_file(k, cand))});
    }
  };

  // Tier 0: already uploaded into `k.shown` (repeats on 60/120Hz VSync for
  // 24/30fps compositions hit with zero upload and zero decompression).
  if (k.shown && k.shown_at == at && k.shown_key == k.key && k.shown_w == s.w &&
      k.shown_h == s.h) {
    schedule_prefetch(at);
    live_show(s, l, k.shown);
    return true;
  }

  // Tier 1: check RAM LRU cache; if missing, wait briefly (<=2ms) if an
  // in-flight prefetch for this exact frame is nearly done.
  auto ramIt = k.ram.find(at);
  if (ramIt == k.ram.end()) {
    for (auto it = k.prefetch.begin(); it != k.prefetch.end(); ++it) {
      if (it->frame == at && it->key == k.key && it->fut.valid()) {
        if (it->fut.wait_for(std::chrono::milliseconds(2)) ==
            std::future_status::ready) {
          std::vector<uint8_t>* got = it->fut.get();
          k.prefetch.erase(it);
          if (got && got->size() == size) {
            ram_put(k, at, std::move(*got));
            ramIt = k.ram.find(at);
          }
          delete got;
        }
        break;
      }
    }
  }

  // Prime lookahead for subsequent frames (and this frame on cold miss).
  if (ramIt == k.ram.end()) {
    const auto read = [size](std::filesystem::path file) {
      auto* p = new std::vector<uint8_t>();
      if (!cache_read(file, *p, size)) delete p, p = nullptr;
      return p;
    };
    bool already = false;
    for (const auto& j : k.prefetch)
      if (j.frame == at && j.key == k.key) already = true;
    if (!already && k.prefetch.size() < StageCache::kPrefetchDepth) {
      k.prefetch.push_back(
          {at, k.key, s.w, s.h,
           std::async(std::launch::async, read, stage_cache_file(k, at))});
    }
    schedule_prefetch(at);
    return false;
  }

  ramIt->second.useSeq = ++k.ramUseSeq;
  schedule_prefetch(at);

  if (!k.shown && s.dawn) {
    k.shown = s.dawn->create_texture(
        (uint32_t)s.w, (uint32_t)s.h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "stage_cache_shown");
  }
  if (!k.shown || !s.dawn_queue()) return false;
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = k.shown;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = (uint32_t)s.w * 4u;
  layout.rowsPerImage = (uint32_t)s.h;
  const WGPUExtent3D ext{(uint32_t)s.w, (uint32_t)s.h, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, ramIt->second.pixels.data(),
                        ramIt->second.pixels.size(), &layout, &ext);
  k.shown_at = at;
  k.shown_key = k.key;
  k.shown_w = s.w;
  k.shown_h = s.h;
  live_show(s, l, k.shown);
  return true;
}

bool stage_cache_read_frame(StageCache& k, int frameIndex,
                            std::vector<uint8_t>& outPixels) {
  if (frameIndex < 0 || frameIndex >= (int)k.state.size() ||
      k.state[(size_t)frameIndex] != 2 || k.w <= 0 || k.h <= 0)
    return false;
  const size_t size = (size_t)k.w * (size_t)k.h * 4u;
  if (auto it = k.ram.find(frameIndex);
      it != k.ram.end() && it->second.key == k.key && it->second.w == k.w &&
      it->second.h == k.h && it->second.pixels.size() == size) {
    it->second.useSeq = ++k.ramUseSeq;
    outPixels = it->second.pixels;
    return true;
  }
  if (!cache_read(stage_cache_file(k, frameIndex), outPixels, size)) {
    // Self-heal if the cached file was evicted or removed externally.
    k.state[(size_t)frameIndex] = 0;
    stage_cache_tell(k);
    return false;
  }
  return true;
}

void stage_cache_store_frame(StageCache& k, int frameIndex,
                             const std::vector<uint8_t>& pixels) {
  if (frameIndex < 0 || frameIndex >= (int)k.state.size() || k.w <= 0 ||
      k.h <= 0)
    return;
  const size_t size = (size_t)k.w * (size_t)k.h * 4u;
  if (pixels.size() != size) return;
  std::vector<uint8_t> forDisk = pixels;
  ram_put(k, frameIndex, pixels);
  ++cache_unwritten;
  cache_write(stage_cache_file(k, frameIndex), std::move(forDisk));
  k.state[(size_t)frameIndex] = 2;
  k.needed = true;
  stage_cache_tell(k);
}

}  // namespace motolii
