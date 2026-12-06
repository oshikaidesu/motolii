// Disk frame cache I/O (used by playback_cache.cpp) and Canvas2D frame dispatch.
#include "stage/canvas/canvas_cache.h"

#include <filament/TextureSampler.h>
#include <zstd.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <thread>

#include "base/cache_folder.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_sketch.h"
#include "stage/canvas/canvas_vector.h"

namespace motolii {

using filament::TextureSampler;

std::atomic<int> cache_unwritten{0};

namespace {

// Heap-allocated writer state so the detached background compressor thread
// never touches destroyed mutex/cv/deque objects during process shutdown.
struct CacheWriterState {
  std::mutex lock;
  std::condition_variable wake;
  std::deque<std::pair<std::filesystem::path, std::vector<uint8_t>>> queue;
};
CacheWriterState& cache_writer() {
  static auto* s = new CacheWriterState;
  return *s;
}

}  // namespace

const std::filesystem::path& cache_dir() {
  static const std::filesystem::path dir = [] {
    const std::filesystem::path p = cache_folder("frames");
    std::error_code e;
    std::filesystem::create_directories(p, e);
    std::thread([p] {
      std::vector<
          std::pair<std::filesystem::file_time_type, std::filesystem::path>>
          files;
      uintmax_t total = 0;
      std::error_code e;
      for (const auto& f : std::filesystem::directory_iterator(p, e))
        if (f.is_regular_file(e))
          files.push_back({f.last_write_time(e), f.path()}),
              total += f.file_size(e);
      std::sort(files.begin(), files.end());
      for (const auto& [when, f] : files) {
        if (total <= (uintmax_t(20) << 30)) break;
        total -= std::filesystem::file_size(f, e);
        std::filesystem::remove(f, e);
      }
    }).detach();
    return p;
  }();
  return dir;
}

void cache_write(std::filesystem::path file, std::vector<uint8_t> pixels) {
  static std::once_flag started;
  std::call_once(started, [] {
    CacheWriterState* w = &cache_writer();
    std::thread([w] {
      for (;;) {
        std::unique_lock<std::mutex> hold(w->lock);
        w->wake.wait(hold, [w] { return !w->queue.empty(); });
        auto job = std::move(w->queue.front());
        w->queue.pop_front();
        hold.unlock();
        std::vector<uint8_t> packed(ZSTD_compressBound(job.second.size()));
        const size_t n = ZSTD_compress(packed.data(), packed.size(),
                                       job.second.data(), job.second.size(), 1);
        if (ZSTD_isError(n)) {
          --cache_unwritten;
          continue;
        }
        std::filesystem::path part = job.first;
        part += ".part";
        if (FILE* f = std::fopen(part.generic_string().c_str(), "wb")) {
          const bool whole = std::fwrite(packed.data(), 1, n, f) == n;
          std::fclose(f);
          std::error_code e;
          if (whole)
            std::filesystem::rename(part, job.first, e);
          else
            std::filesystem::remove(part, e);
        }
        --cache_unwritten;
      }
    }).detach();
    // At exit, waits for the queued frames to be written, for at most ten
    // seconds.
    std::atexit([] {
      for (int i = 0; i < 1000 && cache_unwritten > 0; ++i)
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    });
  });
  CacheWriterState& w = cache_writer();
  {
    std::lock_guard<std::mutex> hold(w.lock);
    // Bound queued uncompressed frames so rapid 4K scrubbing cannot OOM.
    constexpr size_t kMaxQueuedFrames = 32;
    while (w.queue.size() >= kMaxQueuedFrames) {
      w.queue.pop_front();
      --cache_unwritten;
    }
    w.queue.push_back({std::move(file), std::move(pixels)});
  }
  w.wake.notify_one();
}

bool cache_read(const std::filesystem::path& file, std::vector<uint8_t>& pixels,
                size_t size) {
  FILE* f =
      file.empty() ? nullptr : std::fopen(file.generic_string().c_str(), "rb");
  if (!f) return false;
  std::fseek(f, 0, SEEK_END);
  std::vector<uint8_t> packed((size_t)std::max(0L, std::ftell(f)));
  std::fseek(f, 0, SEEK_SET);
  const bool whole =
      std::fread(packed.data(), 1, packed.size(), f) == packed.size();
  std::fclose(f);
  pixels.resize(size);
  const size_t n =
      whole ? ZSTD_decompress(pixels.data(), size, packed.data(), packed.size())
            : 0;
  return whole && !ZSTD_isError(n) && n == size;
}

void canvas_at(Stage& s, Canvas2D* d, float seconds) {
  const int at = (int)std::floor(
      std::min(seconds / d->seconds * d->frames, d->frames - 1.f) + 1e-3f);
  if (at == d->shownAt) return;
  d->shownAt = at;
  // Continuously rasterized vectors (CSS @keyframes SVG on Skia Graphite, or
  // Lottie on viewport-bounded ThorVG WgCanvas) advance state here and render
  // at live viewport resolution in `vector_rasterize_scene()`.
  if (d->vector) {
    if (d->redraw) {
      d->redraw(at);
    } else if (d->film) {
      d->film->frame(d->fromFrame + (float)at);
      for (uint32_t id : d->deep)
        if (const tvg::Paint* one = d->film->picture()->paint(id))
          const_cast<tvg::Paint*>(one)->visible(false);
      vector_mark_dirty(d);
    }
    d->targetAt = at;
    d->stale = true;
    return;
  }
  if (d->sketch) {
    const bool direct_sketch = s.dawn != nullptr;
    if (d->look) {
      d->look->setParameter(
          "picture", d->texture,
          direct_sketch
              ? TextureSampler(TextureSampler::MinFilter::LINEAR,
                               TextureSampler::MagFilter::LINEAR)
              : canvas_sampler());
    }
    const std::vector<double> paints = d->sketch(at, d->sketchAt);
    d->sketchAt = at;
    sketch_draw(s, d, paints);
    d->targetAt = at;
    if (!direct_sketch) canvas_refresh_mips(s, d);
    return;
  }
  if (d->redraw) {
    d->redraw(at);
    canvas_redraw_now(d);
    d->targetAt = at;
    canvas_refresh_mips(s, d);
  } else if (d->film &&
             (d->film->frame(d->fromFrame + (float)at) ==
                  tvg::Result::Success ||
              d->targetAt != at)) {
    // The 3D layers have sheets of their own and are not drawn flat here.
    for (uint32_t id : d->deep)
      if (const tvg::Paint* one = d->film->picture()->paint(id))
        const_cast<tvg::Paint*>(one)->visible(false);
    canvas_redraw_now(d);
    d->targetAt = at;
    canvas_refresh_mips(s, d);
  }
}

}  // namespace motolii
