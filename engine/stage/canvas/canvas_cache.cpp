#include "stage/canvas/canvas_cache.h"
#include "stage/canvas/canvas_vector.h"

#include <filament/TextureSampler.h>
#include <zstd.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <thread>

#include "base/cache_folder.h"
#include "base/hash.h"
#include "stage/canvas/canvas_renderables.h"
#include "stage/canvas/canvas_sketch.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::Texture;
using filament::TextureSampler;
using filament::math::float3;

std::atomic<int> cache_unwritten{0};
std::atomic<long> films_cached{0}, films_disk{0}, films_rendered{0};

namespace {

// Returns the disk cache file for frame `at`, or an empty path if the frames of
// `d` are not cached on disk.
std::filesystem::path cache_file(const Canvas2D* d, int at) {
  if (d->keyBase.empty() || !d->target) return {};
  std::string all = d->keyBase;
  const auto add = [&](float v) { all += "|" + std::to_string(v); };
  add((float)wgpuTextureGetWidth(d->target)),
      add((float)wgpuTextureGetHeight(d->target));
  for (float v : {d->fromFrame, d->toFrame}) add(v);
  for (uint32_t id : d->deep) add((float)id);
  all += "|" + d->slots;
  const uint64_t hash = fnv1a64(all);
  char name[64];
  std::snprintf(name, sizeof name, "%016llx_%05d.zst", (unsigned long long)hash,
                at);
  return cache_dir() / name;
}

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
// A pending readback of a cached frame's texture: the buffer, the size, the row
// length in bytes and the file to write to.
struct CacheReadBack {
  WGPUBuffer buffer;
  uint32_t w, h, row;
  std::filesystem::path file;
};
// Records a copy of `texture` into a CPU-readable buffer on `encoder`, to be
// written to `file`. Call cache_map after the encoder is submitted. Counts the
// frame in cache_unwritten.
CacheReadBack* cache_read_back(WGPUDevice device, WGPUCommandEncoder encoder,
                               WGPUTexture texture,
                               std::filesystem::path file) {
  // WebGPU requires rows of a texture copy to be aligned to 256 bytes.
  const uint32_t w = wgpuTextureGetWidth(texture),
                 h = wgpuTextureGetHeight(texture),
                 row = (4 * w + 255) / 256 * 256;
  WGPUBufferDescriptor like{};
  like.size = (uint64_t)row * h;
  like.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
  const WGPUBuffer buffer = wgpuDeviceCreateBuffer(device, &like);
  WGPUTexelCopyTextureInfo from{};
  from.texture = texture;
  WGPUTexelCopyBufferInfo to{};
  to.buffer = buffer;
  to.layout.bytesPerRow = row, to.layout.rowsPerImage = h;
  const WGPUExtent3D size{w, h, 1};
  wgpuCommandEncoderCopyTextureToBuffer(encoder, &from, &to, &size);
  ++cache_unwritten;
  return new CacheReadBack{buffer, w, h, row, std::move(file)};
}

// Maps the buffer once the encoder that fills it has been submitted. When the
// GPU finishes, removes the row padding and queues the pixels to be written.
// Frees `job`.
void cache_map(CacheReadBack* job) {
  WGPUBufferMapCallbackInfo done{};
  done.mode = WGPUCallbackMode_AllowSpontaneous;
  done.callback = [](WGPUMapAsyncStatus status, WGPUStringView, void* one,
                     void*) {
    auto* job = (CacheReadBack*)one;
    if (status == WGPUMapAsyncStatus_Success) {
      const auto* at = (const uint8_t*)wgpuBufferGetConstMappedRange(
          job->buffer, 0, (size_t)job->row * job->h);
      std::vector<uint8_t> pixels((size_t)4 * job->w * job->h);
      if (at)
        for (uint32_t y = 0; y < job->h; ++y)
          std::memcpy(pixels.data() + (size_t)4 * job->w * y,
                      at + (size_t)job->row * y, (size_t)4 * job->w);
      wgpuBufferUnmap(job->buffer);
      if (at)
        cache_write(std::move(job->file), std::move(pixels));
      else
        --cache_unwritten;
    } else {
      --cache_unwritten;
    }
    wgpuBufferRelease(job->buffer);
    delete job;
  };
  done.userdata1 = job;
  wgpuBufferMapAsync(job->buffer, WGPUMapMode_Read, 0,
                     (size_t)job->row * job->h, done);
}

// Total bytes of GPU memory used by the cached frames of all animations.
std::atomic<size_t> cache_bytes{0};
// Upper limit for cache_bytes: 2 GB.
constexpr size_t cache_most = size_t(2) << 30;
// Size in bytes of one cached frame of `d`, four bytes a pixel.
size_t cache_one(const Canvas2D* d) {
  return d->target ? 4 * (size_t)wgpuTextureGetWidth(d->target) *
                         wgpuTextureGetHeight(d->target)
                   : 0;
}

// Takes the cached frames that the driver thread made since the last call and
// makes them Filament textures. Main thread.
void cache_take(Stage& s, Canvas2D* d) {
  std::lock_guard<std::mutex> hold(d->keepingLock);
  for (auto& [frame, built] : d->keeping) {
    const uint8_t levels = (uint8_t)wgpuTextureGetMipLevelCount(built);
    d->cached[frame] = Texture::Builder()
                           .width(wgpuTextureGetWidth(built))
                           .height(wgpuTextureGetHeight(built))
                           .levels(levels)
                           .sampler(Texture::Sampler::SAMPLER_2D)
                           .format(Texture::InternalFormat::RGBA8)
                           .usage(Texture::Usage::SAMPLEABLE |
                                  Texture::Usage::GEN_MIPMAPPABLE)
                           .import((intptr_t)built)
                           .build(*s.engine);
    stage_register_wgpu(s, d->cached[frame], built);
    if (levels > 1) d->cached[frame]->generateMipmaps(*s.engine);
    d->cachedTextures.push_back(built);
  }
  d->keeping.clear();
}

// Uploads a frame read from disk. Driver thread. The frame goes into the
// texture the canvas draws into if `shown`, meaning it is what is displayed
// now, and into a texture of its own if `keep`, which caches it. `age` is the
// keepAge when the work was requested. If it has changed since, the copy is
// released instead of cached.
void cache_put(Stage& s, Canvas2D* d, int at,
               const std::vector<uint8_t>& pixels, bool shown, bool keep,
               int age) {
  const uint32_t w = wgpuTextureGetWidth(d->target),
                 h = wgpuTextureGetHeight(d->target);
  const WGPUDevice device = s.dawn_device();
  if (!device) return;
  WGPUTextureDescriptor like{};
  like.size = {w, h, 1};
  like.format = wgpuTextureGetFormat(d->target);
  like.usage = WGPUTextureUsage_RenderAttachment |
               WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst |
               WGPUTextureUsage_CopySrc;
  like.dimension = WGPUTextureDimension_2D;
  like.mipLevelCount = canvas_mip_levels(w, h);
  like.sampleCount = 1;
  const WGPUTexture copy =
      keep ? wgpuDeviceCreateTexture(device, &like) : nullptr;
  WGPUTexelCopyBufferLayout rows{};
  rows.bytesPerRow = 4 * w, rows.rowsPerImage = h;
  WGPUQueue queue = wgpuDeviceGetQueue(device);
  for (WGPUTexture t : {shown ? d->target : nullptr, copy}) {
    if (!t) continue;
    WGPUTexelCopyTextureInfo to{};
    to.texture = t;
    wgpuQueueWriteTexture(queue, &to, pixels.data(), pixels.size(), &rows,
                          &like.size);
  }
  wgpuQueueRelease(queue);
  if (shown) d->targetAt = at;
  if (!copy) return;
  std::lock_guard<std::mutex> hold(d->keepingLock);
  if (age == d->keepAge)
    d->keeping.push_back({at, copy});
  else
    wgpuTextureRelease(copy);
}

// Has ThorVG draw frame `at` into the texture the canvas draws into. Driver
// thread. If `keep`, also copies the frame on the GPU to a texture of its own
// that caches it. If `file` does not exist yet, also writes the frame to disk.
// If `paints` is not null, draws the sketch from them instead of the animation.
// `age` is as in cache_put.
void cache_draw(Stage& s, Canvas2D* d, int at, bool keep, bool hasLook,
                const std::filesystem::path& file, int age,
                const std::vector<double>* paints = nullptr) {
  if (paints)
    sketch_draw(s, d, *paints), d->targetAt = at;
  else if (d->redraw)
    d->redraw(at), d->canvas->update(), d->canvas->draw(true),
        d->stale = true, d->canvas->sync(), d->targetAt = at;
  else if (d->film &&
           (d->film->frame(d->fromFrame + (float)at) == tvg::Result::Success ||
            d->targetAt != at)) {
    // The 3D layers have sheets of their own and are not drawn flat here.
    for (uint32_t id : d->deep)
      if (const tvg::Paint* one = d->film->picture()->paint(id))
        const_cast<tvg::Paint*>(one)->visible(false);
    d->canvas->update();
    d->canvas->draw(true), d->stale = true;
    d->canvas->sync();
    d->targetAt = at;
  }
  std::error_code e;
  const bool toDisk =
      hasLook && !file.empty() && !std::filesystem::exists(file, e);
  if (!keep && !toDisk) return;
  const WGPUDevice device = s.dawn_device();
  if (!device) return;
  WGPUCommandEncoder encoder = wgpuDeviceCreateCommandEncoder(device, nullptr);
  WGPUTexture copy = nullptr;
  if (keep) {
    const uint32_t w = wgpuTextureGetWidth(d->target),
                   h = wgpuTextureGetHeight(d->target);
    WGPUTextureDescriptor like{};
    like.size = {w, h, 1};
    like.format = wgpuTextureGetFormat(d->target);
    like.usage = WGPUTextureUsage_RenderAttachment |
                 WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst |
                 WGPUTextureUsage_CopySrc;
    like.dimension = WGPUTextureDimension_2D;
    like.mipLevelCount = canvas_mip_levels(w, h);
    like.sampleCount = 1;
    copy = wgpuDeviceCreateTexture(device, &like);
    WGPUTexelCopyTextureInfo from{}, to{};
    from.texture = d->target, to.texture = copy;
    wgpuCommandEncoderCopyTextureToTexture(encoder, &from, &to, &like.size);
  }
  CacheReadBack* back =
      toDisk ? cache_read_back(device, encoder, copy ? copy : d->target, file)
             : nullptr;
  WGPUCommandBuffer commands = wgpuCommandEncoderFinish(encoder, nullptr);
  WGPUQueue queue = wgpuDeviceGetQueue(device);
  wgpuQueueSubmit(queue, 1, &commands);
  wgpuQueueRelease(queue);
  wgpuCommandBufferRelease(commands);
  wgpuCommandEncoderRelease(encoder);
  if (back) cache_map(back);
  if (!copy) return;
  std::lock_guard<std::mutex> hold(d->keepingLock);
  if (age == d->keepAge) d->keeping.push_back({at, copy});
  // What the layer draws changed while this frame was drawn.
  else
    wgpuTextureRelease(copy);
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

void cache_drop(Stage& s, Canvas2D* d) {
  {
    std::lock_guard<std::mutex> hold(d->keepingLock);
    for (auto& [at, built] : d->keeping)
      d->cached[at] = nullptr, wgpuTextureRelease(built);
    d->keeping.clear();
  }
  const size_t one = d->target ? 4 * (size_t)wgpuTextureGetWidth(d->target) *
                                     wgpuTextureGetHeight(d->target)
                               : 0;
  for (auto& [at, texture] : d->cached) {
    if (texture) {
      stage_unregister_wgpu(s, texture);
      s.engine->destroy(texture);
    }
    cache_bytes = cache_bytes > one ? cache_bytes - one : 0;
  }
  d->cached.clear();
  d->ahead.clear();
  // Wait for Filament's driver thread to finish destroying wrappers, then
  // release the underlying Dawn textures directly (0 ms GPU wait).
  if (!d->cachedTextures.empty()) {
    filament_sync_submit(s);
    for (WGPUTexture t : d->cachedTextures) wgpuTextureRelease(t);
    d->cachedTextures.clear();
  }
  d->shownAt = -1;
  ++d->keepAge;
  if (d->look) d->look->setParameter("picture", d->texture, canvas_sampler());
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
    ++films_rendered;
    return;
  }
  const TextureSampler smooth = canvas_sampler();
  cache_take(s, d);
  // Cached on the GPU: show it.
  if (const auto k = d->cached.find(at); k != d->cached.end() && k->second) {
    if (d->look) d->look->setParameter("picture", k->second, smooth);
    ++films_cached;
    return;
  }
  // 2D sketches rendered natively via Skia Graphite on Dawn draw directly into
  // d->target in sub-millisecond GPU time; skip per-frame texture copies, GPU
  // readbacks, and disk caching (keeping them only for Lottie/film layers).
  const bool direct_sketch = d->sketch != nullptr && s.dawn != nullptr;
  if (d->look) {
    d->look->setParameter(
        "picture", d->texture,
        direct_sketch
            ? TextureSampler(TextureSampler::MinFilter::LINEAR,
                             TextureSampler::MagFilter::LINEAR)
            : smooth);
  }
  const bool keep = !d->sketchLive && !direct_sketch && d->look &&
                    d->cached.find(at) == d->cached.end() &&
                    cache_bytes < cache_most;
  // Reserves the entry so the frame is cached only once. It is filled when the
  // driver thread is done.
  if (keep) d->cached[at] = nullptr, cache_bytes += cache_one(d);
  const std::filesystem::path file =
      (d->sketchLive || direct_sketch) ? std::filesystem::path{}
                                       : cache_file(d, at);
  auto pixels = std::make_shared<std::vector<uint8_t>>();
  // Cached on disk: upload it directly on DawnHost instead of drawing it.
  if (!d->sketchLive && !direct_sketch && d->look &&
      cache_read(file, *pixels, cache_one(d))) {
    ++films_disk;
    cache_put(s, d, at, *pixels, true, keep, d->keepAge.load());
    canvas_refresh_mips(s, d);
  } else {
    std::vector<double> paints;
    if (d->sketch) paints = d->sketch(at, d->sketchAt), d->sketchAt = at;
    ++films_rendered;
    cache_draw(s, d, at, keep, d->look != nullptr, file, d->keepAge.load(),
               d->sketch ? &paints : nullptr);
    if (!direct_sketch) canvas_refresh_mips(s, d);
  }
}

int frames_ahead(Stage& s, Canvas2D* d, int many) {
  if (!d->look || !d->film || d->vector || d->frames <= 1.f || d->shownAt < 0 ||
      !d->target)
    return 0;
  cache_take(s, d);
  const auto now = d->cached.find(d->shownAt);
  // The frame shown does not yet come from the cache, so the texture the canvas
  // draws into is in use.
  if (now == d->cached.end() || !now->second) return 0;
  d->look->setParameter("picture", now->second, canvas_sampler());
  const int frames = (int)d->frames;
  int begun = 0;
  std::error_code e;
  for (int i = 1; i < frames && begun < many; ++i) {
    const int at = (d->shownAt + i) % frames;
    if (d->cached.count(at) || d->ahead.count(at)) continue;
    const std::filesystem::path file = cache_file(d, at);
    const bool keep = cache_bytes + cache_one(d) <= cache_most;
    const bool onDisk = !file.empty() && std::filesystem::exists(file, e);
    // There is no room on the GPU and the frame is on disk already, so there is
    // nothing to do.
    if (!keep && (onDisk || file.empty())) continue;
    if (keep) d->cached[at] = nullptr, cache_bytes += cache_one(d);
    // Only onto disk. Not asked again while it is written.
    else
      d->ahead.insert(at);
    auto pixels = std::make_shared<std::vector<uint8_t>>();
    if (onDisk && cache_read(file, *pixels, cache_one(d)))
      cache_put(s, d, at, *pixels, false, true, d->keepAge.load());
    else
      cache_draw(s, d, at, keep, true, file, d->keepAge.load());
    ++begun;
  }
  return begun;
}

}  // namespace motolii
