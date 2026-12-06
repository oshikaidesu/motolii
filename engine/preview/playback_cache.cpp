#include "preview/playback_cache.h"

#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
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
namespace backend = filament::backend;

namespace {

// Rebuilds runs from state and signals that the set of cached frames changed.
// Call it whenever a frame is cached, dropped, or all frames are discarded.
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
// Returns a hash of everything that affects how the stage looks: its size, all
// keyframes, the modification time and size of every file the document uses,
// and every easing expression.
uint64_t stage_cache_key(Doc& d, int w, int h) {
  // FNV-1a with a 0xff byte between pieces (so "ab|c" and "a|bc" do not
  // collide), as cached frames are named in canvas.h.
  uint64_t hash = kFnv1aOffset;
  const auto add = [&](const std::string& s) {
    hash = fnv1a64(s, hash);
    hash = fnv1a64_mix(hash, 0xff);
  };
  add(std::to_string(w) + "x" + std::to_string(h));
  doc_rows(
      d,
      sqlite3_mprintf("select layer, name, at, value, coalesce(easing, '') "
                      "from keyframe order by layer, name, at"),
      [&](sqlite3_stmt* row) {
        for (int i = 0; i < 5; ++i)
          add(sqlite3_column_text(row, i)
                  ? (const char*)sqlite3_column_text(row, i)
                  : "");
        const char* name = (const char*)sqlite3_column_text(row, 1);
        // Files the document uses, in their current state: an image's file, and
        // the files of effects and scripts.
        if (sqlite3_column_text(row, 3) &&
            (!strcmp(name, "file") || !strcmp(name, "fx") ||
             !strcmp(name, "script")))
          for (const std::string& one :
               !strcmp(name, "file")
                   ? std::vector<std::string>{(const char*)sqlite3_column_text(
                         row, 3)}
                   : script_files((const char*)sqlite3_column_text(row, 3))) {
            const std::string path =
                !strcmp(name, "file") ? one : fx_entry_path(one);
            std::error_code ec;
            const auto mtime = std::filesystem::last_write_time(path, ec);
            const auto fsize = std::filesystem::file_size(path, ec);
            if (!ec) {
              add(std::to_string((long long)mtime.time_since_epoch().count()) +
                  "." + std::to_string(fsize));
            }
          }
      });
  doc_rows(
      d,
      sqlite3_mprintf(
          "select name, coalesce(expression, '') from easing order by name"),
      [&](sqlite3_stmt* row) {
        add((const char*)sqlite3_column_text(row, 0));
        add((const char*)sqlite3_column_text(row, 1));
      });
  return hash;
}

// Returns the path of the cache file for a frame of the current document.
std::filesystem::path stage_cache_file(const StageCache& k, int frameIndex) {
  char name[64];
  std::snprintf(name, sizeof name, "stage_%016llx_%05d.zst",
                (unsigned long long)k.key, frameIndex);
  return cache_dir() / name;
}

// Returns true when the scene consists solely of plain video/audio playback
// without shaders, layer effects, backdrop reads, or heavy compositing.
// Avoids rewinding live video decoders to frame 0 after 5s idle.
bool is_plain_media_scene(const Doc& d, const Stage& s) {
  if (s.over || s.vizOver || s.behindRead || s.backdropRead) return false;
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

}  // namespace

void stage_cache_fresh(StageCache& k, Doc& d, Stage& s, long revision,
                       int rate) {
  if (k.revision == revision && k.seen == files_changed() && k.w == s.w &&
      k.h == s.h)
    return;
  k.revision = revision, k.seen = files_changed(), k.w = s.w, k.h = s.h;
  // Drain and discard any in-flight read-ahead from the previous key/size so
  // stage_cache_show never uploads a stale or mismatched-size buffer.
  if (k.next.valid()) delete k.next.get();
  k.ahead = -1;
  k.ahead_key = 0;
  k.ahead_w = 0;
  k.ahead_h = 0;
  // Empty projects render effortlessly; skip SQLite hashing and disk cache
  // scan so fresh timelines do not scan disk or show stale cache dots.
  if (d.on_stage.shown.empty() && !s.over) {
    k.state.clear();
    k.needed = false;
    k.heavy_streak = 0;
    if (k.target) stage_destroy_rt(s, k.target), stage_destroy_texture(s, k.into);
    if (k.shown) wgpuTextureRelease(k.shown), k.shown = nullptr;
    stage_cache_tell(k);
    return;
  }
  k.key = stage_cache_key(d, s.w, s.h);
  if (k.live_key) k.live_key->store(k.key, std::memory_order_release);
  std::erase(k.keys, k.key);
  k.keys.push_back(k.key);
  // Delete the frames of the document as it was three changes ago, on a
  // separate thread, skipping deletion if Undo/Redo reactivated that key.
  if (k.keys.size() > 3) {
    const uint64_t evicted = k.keys.front();
    k.keys.pop_front();
    if (evicted != k.key) {
      char gone[32];
      std::snprintf(gone, sizeof gone, "stage_%016llx_",
                    (unsigned long long)evicted);
      std::thread([dir = cache_dir(), prefix = std::string(gone), evicted,
                   live = k.live_key] {
        if (live && live->load(std::memory_order_acquire) == evicted) return;
        std::error_code e;
        for (const auto& f : std::filesystem::directory_iterator(dir, e)) {
          if (live && live->load(std::memory_order_acquire) == evicted) return;
          if (f.path().filename().generic_string().rfind(prefix, 0) == 0)
            std::filesystem::remove(f.path(), e);
        }
      }).detach();
    }
  }
  k.state.assign((size_t)std::max(1.0, std::ceil(doc_seconds(d) * rate)) + 1,
                 0);
  k.needed = false;
  k.heavy_streak = 0;
  // Reset each pointer as it is destroyed. `shown` is created during playback
  // rather than with the target, so a stale pointer would be destroyed twice,
  // and a stale `target` would be drawn into after it was destroyed.
  if (k.target) stage_destroy_rt(s, k.target), stage_destroy_texture(s, k.into);
  if (k.shown) wgpuTextureRelease(k.shown), k.shown = nullptr;
  // Scan existing cache files for this key in one directory pass instead of
  // issuing thousands of per-frame stat() syscalls on long compositions.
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
  // The frames in view are the camera's, which are not drawn from the editing
  // viewpoint. Empty or plain single-video/audio scenes need no disk cache.
  if (d.working_camera.asked || (d.on_stage.shown.empty() && !s.over) ||
      is_plain_media_scene(d, s))
    return false;
  double from = 0.0, to = 0.0;
  doc_work(d, &from, &to);
  int at = -1;
  for (int i = (int)std::floor(from * rate);
       i < (int)std::ceil(to * rate) && i < (int)k.state.size(); ++i) {
    if (k.state[i]) continue;
    at = i;
    break;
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
  // The time the app shows. A new layer starts here, as with AbsentMotion's
  // addAudio and addText, whose startTime is frameStart(frame).
  const double playhead = s.now;
  // Render composition-resolution cache frames with desk preview disabled so
  // editor pan/zoom culling, desk scale, and desk backdrop sizing never leak
  // into cached .zst frames.
  const uint32_t wasDeskW = s.desk.w;
  struct DeskCacheGuard {
    Stage& s;
    uint32_t w;
    ~DeskCacheGuard() { s.desk.w = w; }
  } deskGuard{s, wasDeskW};
  s.desk.w = 0;
  {
    const DocExact exact(d);
    time_is(s, (double)at / rate);
  }
  k.dirty_scene = true;
  // The render thread's share of the time, measured as it is during playback.
  const double moment = std::chrono::duration<double, std::milli>(
                            std::chrono::steady_clock::now() - t0)
                            .count();
  RenderTarget* wasOut = s.out;
  SharedImage* wasOutShared = s.outShared;
  Texture* const wasInto = s.drawTarget;
  const bool hasOver = (s.over != nullptr || s.vizOver != nullptr);
  s.out = k.target;
  s.outShared = nullptr;
  if (!hasOver) {
    s.drawTarget = k.into;
    s.view->setRenderTarget(k.target);
  }
  auto* pixels = new std::vector<uint8_t>((size_t)s.w * s.h * 4);
  if (!begins(s)) {
    if (!hasOver) s.view->setRenderTarget(nullptr);
    s.out = wasOut, s.outShared = wasOutShared, s.drawTarget = wasInto;
    s.now = playhead;
    delete pixels;
    return false;
  }
  textures_of(s);
  if (!s.vizOver) {
    s.renderer->readPixels(
        k.target, 0, 0, (uint32_t)s.w, (uint32_t)s.h,
        backend::PixelBufferDescriptor(pixels->data(), pixels->size(),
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
            tex, (uint32_t)s.w, (uint32_t)s.h, pixels->data(),
            s.vizOut->origin() == SharedImageOrigin::BottomLeft);
      }
    }
  } else {
    // The render thread is idle, so it may wait for this one frame.
    s.engine->flushAndWait();
  }
  // The GPU's share of the time, from Filament's frame info for its last
  // frames. During playback the two shares run side by side, so either one can
  // make the frame late.
  double gpu = 0.0;
  for (const auto& f : s.renderer->getFrameInfoHistory(2))
    if (f.gpuFrameComplete > 0 && f.backendBeginFrame > 0)
      gpu = std::max(gpu,
                     (double)(f.gpuFrameComplete - f.backendBeginFrame) / 1e6);
  const double took = std::max(moment, gpu);
  if (std::getenv("MOTOLII_KEEP_LOG"))
    std::fprintf(stderr, "CACHED %d moment %.1f gpu %.1f ms\n", at, moment,
                 gpu);
  if (!hasOver) {
    s.view->setRenderTarget(nullptr);
  }
  // The layers stay at the cached frame's time. The next frame shown sets its
  // own time first, so videos step forward instead of seeking back.
  s.out = wasOut, s.outShared = wasOutShared, s.drawTarget = wasInto;
  // The stage's time goes back to the playhead. Leaving it at the cached
  // frame's time made a song placed with the playhead at 0 start at 4.6 s.
  s.now = playhead;
  // GPU timing here includes readPixels readback, so require 1.5x budget on GPU
  // to avoid false positives on light scenes; require 2 consecutive heavy frames
  // when no screen shader is active so a single cold video seek does not cache
  // thousands of frames of an otherwise fast-playing video.
  const bool heavy = moment > budget_ms || gpu > budget_ms * 1.5;
  if (heavy) {
    ++k.heavy_streak;
    if (hasOver || k.heavy_streak >= 2) k.needed = true;
  } else {
    k.heavy_streak = 0;
  }
  if (k.needed) {
    ++cache_unwritten;
    cache_write(stage_cache_file(k, at), std::move(*pixels));
    k.state[at] = 2;
    stage_cache_tell(k);
  } else
    k.state[at] = 1;
  delete pixels;
  return true;
}

bool stage_cache_show(StageCache& k, Stage& s, Live* l, double now, int rate) {
  const int at = (int)std::lround(now * rate);
  if (at < 0 || at >= (int)k.state.size() || k.state[at] != 2) return false;
  const size_t size = (size_t)s.w * s.h * 4;
  const auto read = [size](std::filesystem::path file) {
    auto* p = new std::vector<uint8_t>();
    if (!cache_read(file, *p, size)) delete p, p = nullptr;
    return p;
  };
  std::vector<uint8_t>* pixels = nullptr;
  // Never block the render thread on disk I/O: consume a completed read-ahead
  // (or allow a brief 2ms wait when already reading this exact frame), else
  // prime async read-ahead and fall back to live rendering.
  if (k.next.valid()) {
    const auto wait = k.ahead == at ? std::chrono::milliseconds(2)
                                    : std::chrono::milliseconds(0);
    if (k.next.wait_for(wait) == std::future_status::ready) {
      std::vector<uint8_t>* got = k.next.get();
      if (k.ahead == at && k.ahead_key == k.key && k.ahead_w == s.w &&
          k.ahead_h == s.h && got && got->size() == size)
        pixels = got;
      else
        delete got;
      k.ahead = -1;
    } else {
      // Leave the in-flight std::async future untouched so assigning to k.next
      // never blocks on its destructor.
      return false;
    }
  }
  if (!k.next.valid() && at + 1 < (int)k.state.size() && k.state[at + 1] == 2) {
    k.ahead = at + 1;
    k.ahead_key = k.key;
    k.ahead_w = s.w;
    k.ahead_h = s.h;
    k.next = std::async(std::launch::async, read, stage_cache_file(k, at + 1));
  }
  if (!pixels) return false;
  if (!k.shown && s.dawn) {
    k.shown = s.dawn->create_texture(
        (uint32_t)s.w, (uint32_t)s.h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "stage_cache_shown");
  }
  if (!k.shown || !s.dawn_queue()) {
    delete pixels;
    return false;
  }
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = k.shown;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = (uint32_t)s.w * 4u;
  layout.rowsPerImage = (uint32_t)s.h;
  const WGPUExtent3D ext{(uint32_t)s.w, (uint32_t)s.h, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, pixels->data(), pixels->size(),
                        &layout, &ext);
  delete pixels;
  live_show(s, l, k.shown);
  return true;
}

}  // namespace motolii
