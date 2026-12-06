// Where the effect image of a layer or a solid is laid: the plane it is drawn
// on, its face and its stand in the scene, and the cover that keeps what is
// behind it.
#include <filament/TextureSampler.h>
#include <filament/Viewport.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <unordered_map>

#include "base/hash.h"
#include "stage/effects/fx_runtime.h"
#include "stage/effects/screen_pool.h"
#include "stage/layer_effects/layer_fx.h"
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

double thing_fx_ppp(const Stage& s) {
  return s.desk.w ? s.desk.scale
                  : (double)s.view->getViewport().width / std::max(1, s.w);
}

void thing_fx_work(const Stage& s, double* work) {
  if (!s.desk.w) {
    work[0] = 0, work[1] = 0, work[2] = s.w, work[3] = s.h;
    return;
  }
  work[0] = -s.desk.x / s.desk.scale, work[1] = -s.desk.y / s.desk.scale,
  work[2] = (s.desk.w - s.desk.x) / s.desk.scale,
  work[3] = (s.desk.h - s.desk.y) / s.desk.scale;
}

void thing_fx_aim(Stage& s, ThingFx& e, const double* said) {
  const double ppp = thing_fx_ppp(s);
  double box[4] = {said[0], said[1], said[2], said[3]};
  // A solid reads its image point for point, so snap the box to the stage's
  // pixels.
  if (e.shell)
    box[0] = std::floor(box[0] * ppp) / ppp,
    box[1] = std::floor(box[1] * ppp) / ppp,
    box[2] = std::ceil(box[2] * ppp) / ppp,
    box[3] = std::ceil(box[3] * ppp) / ppp;
  std::copy(box, box + 4, e.box), std::copy(box, box + 4, e.st.box);
  // The box in the stage's clip space, y up.
  const double x0 = 2 * box[0] / s.w - 1, x1 = 2 * box[2] / s.w - 1,
               y0 = 1 - 2 * box[3] / s.h, y1 = 1 - 2 * box[1] / s.h;
  math::mat4 crop;
  crop[0][0] = 2 / (x1 - x0), crop[1][1] = 2 / (y1 - y0),
  crop[3][0] = -(x0 + x1) / (x1 - x0), crop[3][1] = -(y0 + y1) / (y1 - y0);
  const Camera& c = *s.camera;
  e.camera->setCustomProjection(crop * c.getProjectionMatrix(),
                                crop * c.getCullingProjectionMatrix(),
                                c.getNear(), c.getCullingFar());
  e.camera->setModelMatrix(c.getModelMatrix());
  e.camera->setExposure(c.getAperture(), c.getShutterSpeed(),
                        c.getSensitivity());
  e.view->setViewport(
      {0, 0, (uint32_t)std::max(1L, std::lround((box[2] - box[0]) * ppp)),
       (uint32_t)std::max(1L, std::lround((box[3] - box[1]) * ppp))});
  math::mat4f place;
  place[0][0] = (float)((x1 - x0) / 2), place[1][1] = (float)((y1 - y0) / 2),
  place[3][0] = (float)((x0 + x1) / 2), place[3][1] = (float)((y0 + y1) / 2);
  if (e.shell)
    e.look->setParameter("box",
                         float4{(float)(box[0] / s.w), (float)(box[1] / s.h),
                                (float)((box[2] - box[0]) / s.w),
                                (float)((box[3] - box[1]) / s.h)});
  else
    e.look->setParameter("place", place);
}

void thing_fx_face(Stage& s, ThingFx& e, const math::mat4& place, float2 half,
                   double room, double dense, const double* sides) {
  math::double3 x = place[0].xyz, y = place[1].xyz;
  const double sx = length(x), sy = length(y), wide = half.x * sx + room,
               high = half.y * sy + room;
  const double l = sides ? sides[0] : wide, r = sides ? sides[1] : wide,
               b = sides ? sides[2] : high, t = sides ? sides[3] : high,
               far = 4.0 * std::max({l, r, b, t}) + 1.0;
  if (wide < 1e-9 || high < 1e-9) return;
  x /= sx, y = normalize(y - dot(y, x) * x);
  const math::double3 z = cross(x, y);
  e.square = math::mat4(math::double4{x, 0}, math::double4{y, 0},
                        math::double4{z, 0}, place[3]);
  e.camera->setModelMatrix(
      e.square * math::mat4::translation(math::double3{0, 0, 0.5 * far}));
  e.camera->setProjection(Camera::Projection::ORTHO, -l, r, -b, t, 0.0, far);
  const Camera& c = *s.camera;
  e.camera->setExposure(c.getAperture(), c.getShutterSpeed(),
                        c.getSensitivity());
  const double k = dense > 0.0 ? dense : 2048.0 / std::max(l + r, b + t);
  e.view->setViewport({0, 0, (uint32_t)std::max(1L, std::lround(k * (l + r))),
                       (uint32_t)std::max(1L, std::lround(k * (b + t)))});
}

void thing_fx_stand(Stage& s, ThingFx& e, const math::mat4& place, float2 half,
                    double seen) {
  // `usual` is the number of stage points per world unit at the stage's own
  // camera distance; see document/evaluate/evaluate.h.
  const double ppp = thing_fx_ppp(s),
               usual = s.h / (12.0 * std::tan(15.0 * M_PI / 180.0));
  // Pure SkSL bounded chains never read frameRect/RENDERSIZE, so `room` can
  // match the quantized spill radius (8px for zero-alpha-preserving chains)
  // instead of the 128px ISF bake margin.
  double roomPx = 128.0;
  if (e.st.boundPadPx >= 0.0) {
    if (e.st.boundPadPx <= 0.0) {
      roomPx = e.st.hasEndImage ? 0.0 : 8.0;
    } else if (!e.st.anyHasFrameRect) {
      roomPx = std::ceil((e.st.boundPadPx + 8.0) / 64.0) * 64.0;
    }
  } else if (e.st.allPointwiseTight) {
    roomPx = 8.0;
  }
  const double room = roomPx / usual, sx = length(place[0].xyz),
               sy = length(place[1].xyz), wide = half.x * sx + room,
               high = half.y * sy + room;
  const double c[4] = {std::max(wide, e.sides[0]), std::max(wide, e.sides[1]),
                       std::max(high, e.sides[2]), std::max(high, e.sides[3])},
               across = c[0] + c[1], tall = c[2] + c[3];
  std::copy(c, c + 4, e.ortho);
  // At most 4096 pixels.
  const double point =
      std::min(std::max(usual, seen), 4096.0 / (ppp * std::max(across, tall)));
  thing_fx_face(s, e, place, half, room, point * ppp, c);
  e.box[0] = e.box[1] = 0, e.box[2] = across * point, e.box[3] = tall * point;
  std::copy(e.box, e.box + 4, e.st.box);
  e.st.frame[0] = (c[0] - wide) / across, e.st.frame[1] = (c[3] - high) / tall,
  e.st.frame[2] = 2 * wide / across, e.st.frame[3] = 2 * high / tall;
  e.st.own[0] = (c[0] - wide + room) / across,
  e.st.own[1] = (c[3] - high + room) / tall,
  e.st.own[2] = 2 * (wide - room) / across,
  e.st.own[3] = 2 * (high - room) / tall;
  e.own[0] = c[0] * point, e.own[1] = c[3] * point,
  e.own[2] = 2 * half.x * sx * point, e.own[3] = 2 * half.y * sy * point,
  e.own[4] = point;
  const mat4f sheet =
      mat4f(e.square *
            math::mat4::translation(
                math::double3{(c[1] - c[0]) / 2, (c[3] - c[2]) / 2, 0.0}) *
            math::mat4::scaling(math::double3{across / 2, tall / 2, 1.0}));
  move(s, e.sheet, [&](int, const mat4f&) { return sheet; });
}

namespace {

long long solid_file_mtime(const std::string& path) {
  struct CachedStat {
    long long mtime = 0;
    std::chrono::steady_clock::time_point lastStat{};
  };
  static std::mutex lock;
  static std::unordered_map<std::string, CachedStat> cache;
  const auto now = std::chrono::steady_clock::now();
  std::lock_guard<std::mutex> hold(lock);
  auto it = cache.find(path);
  if (it != cache.end() &&
      (now - it->second.lastStat) < std::chrono::milliseconds(250)) {
    return it->second.mtime;
  }
  std::error_code ec;
  const auto st = std::filesystem::last_write_time(path, ec);
  const long long mtime = ec ? 0ll : (long long)st.time_since_epoch().count();
  cache[path] = CachedStat{mtime, now};
  return mtime;
}

inline void solid_hash_mix(uint64_t& h1, uint64_t& h2, const void* data,
                           size_t n) {
  fnv1a64_mix(h1, data, n);
  const auto* p = static_cast<const uint8_t*>(data);
  for (size_t i = 0; i < n; ++i)
    h2 = (h2 ^ (uint64_t)(p[i] + 0x9eu)) * 14029467366897019727ull;
}

std::array<char, 16> solid_cache_key(const ThingFx& e, long long mtime,
                                     int coverTimes) {
  uint64_t h1 = 14695981039346656037ull;
  uint64_t h2 = 0x9e3779b97f4a7c15ull;
  const auto mixStr = [&](const std::string& s) {
    const size_t len = s.size();
    solid_hash_mix(h1, h2, &len, sizeof(len));
    if (len) solid_hash_mix(h1, h2, s.data(), len);
  };
  mixStr(e.solidFile);
  solid_hash_mix(h1, h2, &mtime, sizeof(mtime));
  solid_hash_mix(h1, h2, &e.size.x, sizeof(e.size.x));
  solid_hash_mix(h1, h2, &e.size.y, sizeof(e.size.y));
  solid_hash_mix(h1, h2, &coverTimes, sizeof(coverTimes));
  solid_hash_mix(h1, h2, &e.contoursKey, sizeof(e.contoursKey));
  for (const auto& [n, v] : e.parameters) {
    if (n == "roughness" || n == "metallic") continue;
    mixStr(n);
    solid_hash_mix(h1, h2, &v, sizeof(v));
  }
  const uint8_t sep = 0xff;
  solid_hash_mix(h1, h2, &sep, 1);
  for (const auto& [n, w] : e.words) {
    mixStr(n);
    mixStr(w);
  }
  std::array<char, 16> out{};
  std::memcpy(out.data(), &h1, 8);
  std::memcpy(out.data() + 8, &h2, 8);
  return out;
}

}  // namespace

void thing_fx_solid(Stage& s, ThingFx& e, bool inFrame) {
  const long long mtime = solid_file_mtime(e.solidFile);
  int coverTimes = 0;
  {
    std::lock_guard<std::mutex> hold(e.cover->mtx);
    coverTimes = e.cover->times;
  }
  std::array<char, 16> key = solid_cache_key(e, mtime, coverTimes);
  const auto lit = e.parameters.find("lit");
  const bool flat = lit != e.parameters.end() && lit->second == 0;
  const char* const look =
      flat ? "solid_image_flat.filamat" : "solid_image.filamat";
  const bool anew = !e.solid || e.solidAs != look;
  const auto sync_surface = [&] {
    if (!flat && e.solidLook) {
      const auto r = e.parameters.find("roughness");
      const auto m = e.parameters.find("metallic");
      e.solidLook->setParameter("roughness",
                                r != e.parameters.end() ? (float)r->second : 0.5f);
      e.solidLook->setParameter("metallic",
                                m != e.parameters.end() ? (float)m->second : 0.f);
    }
  };
  const bool cacheHit = e.solidSaid.size() == key.size() &&
                        std::memcmp(e.solidSaid.data(), key.data(), key.size()) == 0;
  if (cacheHit || (anew && inFrame)) {
    sync_surface();
    return;
  }
  // Copy the alpha coverage grid only on a cache miss.
  int coverW = 0, coverH = 0;
  std::vector<uint8_t> coverAlpha;
  {
    std::lock_guard<std::mutex> hold(e.cover->mtx);
    if (e.cover->times != coverTimes) {
      coverTimes = e.cover->times;
      key = solid_cache_key(e, mtime, coverTimes);
    }
    coverW = e.cover->w;
    coverH = e.cover->h;
    coverAlpha = e.cover->a;
  }
  SolidMesh built;
  std::string why;
  const FxRuntimeProvider* solidProvider = find_fx_runtime(FxKind::Solid);
  if (!solidProvider ||
      !solidProvider->buildSolid(
          e.solidFile, e.parameters, e.words, e.size.x, e.size.y, coverAlpha,
          coverW, coverH, built, why,
          e.contours.empty() ? nullptr : &e.contours)) {
    if (!solidProvider) why = "solid runtime provider not registered";
    std::fprintf(stderr, "the solid %s is not built: %s\n", e.solidFile.c_str(),
                 why.substr(0, 600).c_str());
  }
  // Nothing is built yet, for example Raster Extrude before its image is read.
  // Use a single point so that the material is ready.
  if (built.idx.empty() || built.pos.size() != built.nrm.size() ||
      built.uv.size() * 3 != built.pos.size() * 2)
    built = SolidMesh{{0, 0, 0, 0, 0, 0, 0, 0, 0},
                      {0, 0, 1, 0, 0, 1, 0, 0, 1},
                      {0, 0, 0, 0, 0, 0},
                      {0, 1, 2}};
  e.solidSaid.assign(key.data(), key.size());
  if (anew && e.solid) take_off(s, e.solid), delete e.solid, e.solid = nullptr;
  Mesh* m = e.solid ? e.solid : new Mesh;
  // A buffer object for each attribute, so that a points file can move it.
  m->objects = true;
  m->pos.resize(built.pos.size() / 3), m->nrm.resize(built.pos.size() / 3),
      m->uv.resize(built.uv.size() / 2);
  std::memcpy(m->pos.data(), built.pos.data(),
              built.pos.size() * sizeof(float)),
      std::memcpy(m->nrm.data(), built.nrm.data(),
                  built.nrm.size() * sizeof(float));
  std::memcpy(m->uv.data(), built.uv.data(), built.uv.size() * sizeof(float));
  m->idx = std::move(built.idx);
  e.solidRepeat = built.repeat;
  if (!anew) {
    reshape(s, m, {(uint32_t)m->idx.size()});
    sync_surface();
    return;
  }
  e.solid = m, e.solidAs = look;
  e.solidLook = add(s, m, look, {mat4f{}}, 1, true);
  if (!e.solidLook) return;
  // Give it an image from the start, as the sheet does.
  e.solidLook->setParameter("image", white_point(s), TextureSampler());
  sync_surface();
}

void thing_fx_cover(Stage& s, ThingFx& e, int cells) {
  Texture* const fromTex =
      e.st.rack.empty() ? e.st.shot : e.st.between[0];
  const Viewport vp = e.view->getViewport();
  if (!fromTex || !vp.width || !vp.height) return;
  const double every =
      (double)std::max(vp.width, vp.height) / std::max(2, cells);
  const int cw = std::max(2, (int)(vp.width / every)),
            ch = std::max(2, (int)(vp.height / every));
  // Skip readback when the offscreen image did not change this frame.
  if (e.coverReady && e.cacheValid && e.coverW == (uint32_t)cw &&
      e.coverH == (uint32_t)ch && e.coverLastKey == e.cacheLastKey)
    return;
  // Downsample on the GPU to cw x ch (~100 KB) instead of reading back up to
  // 16 MB of full-resolution pixels every frame.
  if (!s.dawn) return;
  WGPUTexture fromW = stage_wgpu_of(s, fromTex);
  DawnPass* copy = screen_shared_copy(s);
  if (!fromW || !copy) return;
  if (!e.coverWgpu || e.coverW != (uint32_t)cw || e.coverH != (uint32_t)ch) {
    if (e.coverWgpu) wgpuTextureRelease(e.coverWgpu), e.coverWgpu = nullptr;
    e.coverWgpu = s.dawn->create_texture(
        (uint32_t)cw, (uint32_t)ch, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc,
        "layer_cover");
    e.coverW = (uint32_t)cw, e.coverH = (uint32_t)ch;
  }
  copy->draw(*s.dawn, &fromW, 1, e.coverWgpu);
  e.coverReady = true;
  e.coverLastKey = e.cacheLastKey;

  const uint32_t bpr = ((uint32_t)cw * 4u + 255u) & ~255u;
  const uint64_t total = (uint64_t)bpr * (uint32_t)ch;
  WGPUBufferDescriptor bd{};
  bd.size = total;
  bd.usage = WGPUBufferUsage_CopyDst | WGPUBufferUsage_MapRead;
  WGPUBuffer staging = wgpuDeviceCreateBuffer(s.dawn_device(), &bd);
  if (!staging) return;
  WGPUCommandEncoder enc =
      wgpuDeviceCreateCommandEncoder(s.dawn_device(), nullptr);
  WGPUTexelCopyTextureInfo src{};
  src.texture = e.coverWgpu;
  WGPUTexelCopyBufferInfo dst{};
  dst.buffer = staging;
  dst.layout.bytesPerRow = bpr;
  dst.layout.rowsPerImage = (uint32_t)ch;
  const WGPUExtent3D ext{(uint32_t)cw, (uint32_t)ch, 1};
  wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &ext);
  WGPUCommandBuffer cmd = wgpuCommandEncoderFinish(enc, nullptr);
  wgpuQueueSubmit(s.dawn_queue(), 1, &cmd);
  wgpuCommandBufferRelease(cmd);
  wgpuCommandEncoderRelease(enc);

  struct CoverCtx {
    WGPUBuffer buf;
    std::shared_ptr<ThingFx::Cover> cover;
    int cw, ch;
    uint32_t bpr;
  };
  auto* ctx = new CoverCtx{staging, e.cover, cw, ch, bpr};
  WGPUBufferMapCallbackInfo cb{};
  cb.mode = WGPUCallbackMode_AllowSpontaneous;
  cb.userdata1 = ctx;
  cb.callback = [](WGPUMapAsyncStatus st, WGPUStringView, void* u1, void*) {
    auto* c = static_cast<CoverCtx*>(u1);
    if (st == WGPUMapAsyncStatus_Success) {
      const uint64_t sz = (uint64_t)c->bpr * (uint32_t)c->ch;
      if (const auto* ptr = static_cast<const uint8_t*>(
              wgpuBufferGetConstMappedRange(c->buf, 0, sz))) {
        std::vector<uint8_t> a((size_t)c->cw * c->ch);
        for (int y = 0; y < c->ch; ++y)
          for (int x = 0; x < c->cw; ++x)
            a[(size_t)y * c->cw + x] = ptr[(size_t)y * c->bpr + (size_t)x * 4 + 3];
        {
          std::lock_guard<std::mutex> hold(c->cover->mtx);
          if (a != c->cover->a || c->cw != c->cover->w)
            c->cover->a = std::move(a), c->cover->w = c->cw,
            c->cover->h = c->ch, c->cover->times++;
        }
      }
      wgpuBufferUnmap(c->buf);
    }
    wgpuBufferRelease(c->buf);
    delete c;
  };
  wgpuBufferMapAsync(staging, WGPUMapMode_Read, 0, total, cb);
}

}  // namespace motolii
