#include "community/after_effects_plugin/ae_plugin_fx.h"

#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <sstream>
#include <unordered_map>

#include "base/pixel_alpha.h"
#include "base/runtime_errors.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_layers.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;

namespace {

struct AeDawnTex {
  WGPUTexture read_wgpu = nullptr;
  WGPUTexture out_wgpu = nullptr;
};

std::mutex g_ae_dawn_mu;
std::unordered_map<const AePluginRun*, AeDawnTex> g_ae_dawn_tex;

AeDawnTex& ae_dawn_state(const AePluginRun& r) {
  std::lock_guard<std::mutex> lk(g_ae_dawn_mu);
  return g_ae_dawn_tex[&r];
}

constexpr int kRenderTimeoutMs = 5000;

int ae_render_timeout_ms(bool exporting) {
  if (const char* env = std::getenv("MOTOLII_AE_TIMEOUT_MS"); env && *env) {
    char* end = nullptr;
    const long v = std::strtol(env, &end, 10);
    if (end != env && v >= 0) return v == 0 ? 3600000 : (int)v;
  }
  return exporting ? 60000 : kRenderTimeoutMs;
}

// Must match TAG_* in engine/community/after_effects_plugin/src/main.rs.
enum class ParamTag : uint8_t {
  Float = 0,
  Fixed = 1,
  Slider = 2,
  Angle = 3,
  Check = 4,
  Popup = 5,
  Point = 6,
  Point3D = 7,
  Color = 8,
  Layer = 9,
};

bool ensure_worker(AePluginRun& r) {
  if (r.proc.alive()) return true;
  const std::string exe = ae_plugin_worker();
  WorkerLaunchPolicy pol = ae_worker_policy(exe, r.file);
  pol.allow_gpu = r.info.gpu;
  if (!r.proc.start({exe, "--serve", r.file}, &pol)) {
    r.trouble = "motolii_ae_worker failed to start";
    return false;
  }
  // Wait for the worker's 4-byte readiness banner ("AEW3").
  uint8_t magic[4] = {};
  if (!r.proc.read_all(magic, 4, kRenderTimeoutMs) ||
      std::memcmp(magic, "AEW3", 4) != 0) {
    r.trouble = "worker failed to load plugin";
    r.proc.stop(0);
    return false;
  }
  return true;
}

template <typename T>
void push_le(std::vector<uint8_t>& buf, T val) {
  const size_t at = buf.size();
  buf.resize(at + sizeof(T));
  std::memcpy(buf.data() + at, &val, sizeof(T));
}

void push_tag(std::vector<uint8_t>& buf, ParamTag tag) {
  push_le<uint8_t>(buf, static_cast<uint8_t>(tag));
}

bool use_float_pipeline(const AePluginRun& r, Texture* from) {
  if (!r.info.d32) return false;
  if (const char* env = std::getenv("MOTOLII_AE_DEPTH"); env && *env) {
    if (std::strcmp(env, "8") == 0) return false;
    if (std::strcmp(env, "32") == 0) return true;
  }
  if (!from) return false;
  const auto fmt = from->getFormat();
  return fmt == Texture::InternalFormat::RGBA16F ||
         fmt == Texture::InternalFormat::RGBA32F;
}

bool read_texture_straight(Stage& s, AePluginRun& r, Texture* src, uint32_t w,
                           uint32_t h, bool f32, std::vector<uint8_t>& out) {
  if (!src || !s.dawn || !w || !h) return false;
  WGPUTexture srcW = stage_wgpu_of(s, src);
  DawnPass* copy = screen_shared_copy(s);
  if (!srcW || !copy) return false;
  AeDawnTex& dt = ae_dawn_state(r);
  if (!dt.read_wgpu || r.read_w != w || r.read_h != h || r.read_f32 != f32) {
    if (dt.read_wgpu) {
      wgpuTextureRelease(dt.read_wgpu), dt.read_wgpu = nullptr;
      s.dawn->bump_texture_gen();
    }
    dt.read_wgpu = s.dawn->create_texture(
        w, h,
        f32 ? WGPUTextureFormat_RGBA32Float : WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc,
        "ae_read");
    if (!dt.read_wgpu) return false;
    r.read_w = w, r.read_h = h, r.read_f32 = f32;
  }
  copy->draw(*s.dawn, &srcW, 1, dt.read_wgpu);
  const size_t bpp = f32 ? 16u : 4u;
  out.assign((size_t)w * h * bpp, 0);
  const bool ok =
      f32 ? s.dawn->readback_rgba32f(dt.read_wgpu, w, h,
                                     reinterpret_cast<float*>(out.data()))
          : s.dawn->readback_rgba8(dt.read_wgpu, w, h, out.data());
  if (!ok) return false;
  if (f32)
    unpremultiply_rgba32f(out.data(), out.size());
  else
    unpremultiply_rgba8(out.data(), out.size());
  return true;
}

// Hot-reloads the isolated worker when a plugin developer rebuilds the binary.
void maybe_hot_reload(AePluginRun& r) {
  if (r.seen == files_changed()) return;
  r.seen = files_changed();
  const long long now_stamp = ae_plugin_stamp(r.file);
  if (now_stamp >= 0 && now_stamp != r.stamp) {
    r.stamp = now_stamp;
    r.proc.stop();
    r.info = ae_plugin_probe(r.file);
    r.stuck.reset();
    r.use_half_preview = false;
    r.reported = false;
  }
}

// Exports (s.desk.w == 0) always render at 100% full resolution.
bool should_use_half_preview(const Stage& s, const AePluginRun& r, uint32_t w,
                             uint32_t h) {
  const bool can_half = w >= 640 && h >= 360;
  bool half = false;
  if (s.desk.w > 0 && can_half) {
    if (s.aePreviewMode == 2)
      half = true;
    else if (s.aePreviewMode == 0)
      half = r.use_half_preview;
  }
  if (const char* env = std::getenv("MOTOLII_AE_HALF")) {
    if (env[0] == '1')
      half = can_half;
    else if (env[0] == '0')
      half = false;
  }
  return half;
}

// Cheap signature computed before any GPU readback so stuck plugins skip fast.
std::string build_param_signature(const AePluginRun& r,
                                  const ScreenNumbers& numbers,
                                  const ScreenTextures& textures, uint32_t rw,
                                  uint32_t rh, uint32_t ds_den, double now) {
  const std::string key = r.numbers_key();
  std::ostringstream sig;
  sig << rw << "x" << rh << "/" << ds_den << "@" << now;
  for (const AePluginParam& p : r.info.params) {
    if (p.kind == "float" || p.kind == "fixed" || p.kind == "slider" ||
        p.kind == "angle") {
      const double v = numbers ? numbers(key, p.name, p.usual) : p.usual;
      sig << "|" << p.index << "=" << v;
    } else if (p.kind == "check") {
      const double v = numbers ? numbers(key, p.name, p.usual) : p.usual;
      sig << "|" << p.index << "=" << (v != 0.0 ? 1 : 0);
    } else if (p.kind == "popup") {
      const double defVal =
          p.choices.empty() ? p.usual : std::max(0.0, p.usual - 1.0);
      const double v = numbers ? numbers(key, p.name, defVal) : defVal;
      const long long rawIdx =
          p.choices.empty() ? std::llround(v) : (std::llround(v) + 1);
      const long long iv = std::clamp(
          rawIdx, (long long)1,
          (long long)std::max(1.0, p.choices.empty() ? p.high
                                                     : (double)p.choices.size()));
      sig << "|" << p.index << "=" << iv;
    } else if (p.kind == "point") {
      const double x = numbers ? numbers(key, p.name + "_x", p.x) : p.x;
      const double y = numbers ? numbers(key, p.name + "_y", p.y) : p.y;
      sig << "|" << p.index << "=" << x << "," << y;
    } else if (p.kind == "point3d") {
      const double x = numbers ? numbers(key, p.name + "_x", p.x) : p.x;
      const double y = numbers ? numbers(key, p.name + "_y", p.y) : p.y;
      const double z = numbers ? numbers(key, p.name + "_z", p.z) : p.z;
      sig << "|" << p.index << "=" << x << "," << y << "," << z;
    } else if (p.kind == "color") {
      int c[3];
      for (int i = 0; i < 3; ++i) {
        const double v = numbers ? numbers(key, p.name + "_" + "rgb"[i],
                                           (double)p.rgba[i])
                                 : (double)p.rgba[i];
        c[i] = std::clamp((int)std::lround(v), 0, 255);
      }
      sig << "|" << p.index << "=" << c[0] << "," << c[1] << "," << c[2];
    } else if (p.kind == "layer") {
      Texture* other = textures ? textures(r.file, p.name) : nullptr;
      sig << "|" << p.index << "=" << (const void*)other;
    }
  }
  return sig.str();
}

uint32_t serialize_params(Stage& s, AePluginRun& r,
                          const ScreenNumbers& numbers,
                          const ScreenTextures& textures, uint32_t w,
                          uint32_t h, uint32_t rw, uint32_t rh, bool f32,
                          std::vector<uint8_t>& out) {
  const std::string key = r.numbers_key();
  uint32_t sent = 0;
  for (const AePluginParam& p : r.info.params) {
    if (p.kind == "float" || p.kind == "fixed" || p.kind == "slider" ||
        p.kind == "angle") {
      const double v = numbers ? numbers(key, p.name, p.usual) : p.usual;
      push_le<uint32_t>(out, p.index);
      if (p.kind == "float") {
        push_tag(out, ParamTag::Float);
        push_le<double>(out, v);
      } else if (p.kind == "fixed") {
        push_tag(out, ParamTag::Fixed);
        push_le<double>(out, v);
      } else if (p.kind == "slider") {
        push_tag(out, ParamTag::Slider);
        push_le<int32_t>(out, (int32_t)std::llround(v));
      } else {
        push_tag(out, ParamTag::Angle);
        push_le<double>(out, v);
      }
      ++sent;
    } else if (p.kind == "check") {
      const double v = numbers ? numbers(key, p.name, p.usual) : p.usual;
      push_le<uint32_t>(out, p.index);
      push_tag(out, ParamTag::Check);
      push_le<uint8_t>(out, v != 0.0 ? 1 : 0);
      ++sent;
    } else if (p.kind == "popup") {
      const double defVal =
          p.choices.empty() ? p.usual : std::max(0.0, p.usual - 1.0);
      const double v = numbers ? numbers(key, p.name, defVal) : defVal;
      const long long rawIdx =
          p.choices.empty() ? std::llround(v) : (std::llround(v) + 1);
      const int32_t iv = (int32_t)std::clamp(
          rawIdx, (long long)1,
          (long long)std::max(1.0, p.choices.empty() ? p.high
                                                     : (double)p.choices.size()));
      push_le<uint32_t>(out, p.index);
      push_tag(out, ParamTag::Popup);
      push_le<int32_t>(out, iv);
      ++sent;
    } else if (p.kind == "point") {
      const double x = numbers ? numbers(key, p.name + "_x", p.x) : p.x;
      const double y = numbers ? numbers(key, p.name + "_y", p.y) : p.y;
      // AE SDK PF_Param_POINT is in full-resolution layer coordinates; plugins
      // apply in_data->downsample_x/y themselves.
      push_le<uint32_t>(out, p.index);
      push_tag(out, ParamTag::Point);
      push_le<double>(out, x * w);
      push_le<double>(out, y * h);
      ++sent;
    } else if (p.kind == "point3d") {
      const double x = numbers ? numbers(key, p.name + "_x", p.x) : p.x;
      const double y = numbers ? numbers(key, p.name + "_y", p.y) : p.y;
      const double z = numbers ? numbers(key, p.name + "_z", p.z) : p.z;
      push_le<uint32_t>(out, p.index);
      push_tag(out, ParamTag::Point3D);
      push_le<double>(out, x * w);
      push_le<double>(out, y * h);
      push_le<double>(out, z);
      ++sent;
    } else if (p.kind == "color") {
      uint8_t c[4] = {p.rgba[0], p.rgba[1], p.rgba[2], p.rgba[3]};
      for (int i = 0; i < 3; ++i) {
        const double v = numbers ? numbers(key, p.name + "_" + "rgb"[i], c[i])
                                 : (double)c[i];
        c[i] = (uint8_t)std::clamp((int)std::lround(v), 0, 255);
      }
      push_le<uint32_t>(out, p.index);
      push_tag(out, ParamTag::Color);
      for (int i = 0; i < 4; ++i) push_le<uint8_t>(out, c[i]);
      ++sent;
    } else if (p.kind == "layer") {
      Texture* other = textures ? textures(r.file, p.name) : nullptr;
      push_le<uint32_t>(out, p.index);
      push_tag(out, ParamTag::Layer);
      std::vector<uint8_t> lp;
      if (other && read_texture_straight(s, r, other, rw, rh, f32, lp)) {
        push_le<uint32_t>(out, rw);
        push_le<uint32_t>(out, rh);
        out.insert(out.end(), lp.begin(), lp.end());
      } else {
        push_le<uint32_t>(out, 0);
        push_le<uint32_t>(out, 0);
      }
      ++sent;
    }
  }
  return sent;
}

void upload_and_draw(Stage& s, AePluginRun& r, RenderTarget* to, uint32_t w,
                     uint32_t h, uint32_t ow, uint32_t oh, bool f32,
                     std::vector<uint8_t>& out_pixels) {
  if (!s.dawn) return;
  if (f32)
    premultiply_rgba32f(out_pixels.data(), out_pixels.size());
  else
    premultiply_rgba8(out_pixels.data(), out_pixels.size());
  AeDawnTex& dt = ae_dawn_state(r);
  if (!r.out_tex || !dt.out_wgpu || r.out_w != ow || r.out_h != oh ||
      r.out_f32 != f32) {
    if (r.out_tex) {
      stage_destroy_texture(s, r.out_tex);
      if (s.engine && !s.inFilamentFrame) filament_sync_submit(s);
    }
    if (dt.out_wgpu) {
      wgpuTextureRelease(dt.out_wgpu), dt.out_wgpu = nullptr;
      s.dawn->bump_texture_gen();
    }
    dt.out_wgpu = s.dawn->create_texture(
        ow, oh,
        f32 ? WGPUTextureFormat_RGBA32Float : WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst, "ae_out");
    if (!dt.out_wgpu) return;
    r.out_tex = stage_import_texture(
        s, dt.out_wgpu,
        f32 ? Texture::InternalFormat::RGBA32F : Texture::InternalFormat::RGBA8,
        Texture::Usage::SAMPLEABLE);
    r.out_w = ow, r.out_h = oh, r.out_f32 = f32;
  }
  const uint32_t bpp = f32 ? 16u : 4u;
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = dt.out_wgpu;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = ow * bpp;
  layout.rowsPerImage = oh;
  const WGPUExtent3D ext{ow, oh, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, out_pixels.data(),
                        out_pixels.size(), &layout, &ext);
  if (ow < w || oh < h)
    screen_upscale(s, r.out_tex, to, w, h);
  else
    screen_place(s, r.out_tex, to, w, h, nullptr);
}

}  // namespace

AePluginRun::~AePluginRun() {
  proc.stop();
  AeDawnTex dt{};
  {
    std::lock_guard<std::mutex> lk(g_ae_dawn_mu);
    if (auto it = g_ae_dawn_tex.find(this); it != g_ae_dawn_tex.end()) {
      dt = it->second;
      g_ae_dawn_tex.erase(it);
    }
  }
  if (stage && stage->engine) {
    if (read_rt) stage_destroy_rt(*stage, read_rt);
    if (read_tex) stage_destroy_texture(*stage, read_tex);
    if (out_tex) {
      stage_destroy_texture(*stage, out_tex);
      if (!stage->inFilamentFrame) filament_sync_submit(*stage);
    }
  }
  bool released = false;
  if (dt.read_wgpu) wgpuTextureRelease(dt.read_wgpu), released = true;
  if (dt.out_wgpu) wgpuTextureRelease(dt.out_wgpu), released = true;
  if (released && stage && stage->dawn) stage->dawn->bump_texture_gen();
}

std::shared_ptr<AePluginRun> ae_plugin_open(Stage& s,
                                            const std::string& entry) {
  auto r = std::make_shared<AePluginRun>();
  r->stage = &s;
  r->instance_id = fx_entry_id(entry);
  r->file = fx_entry_path(entry);
  r->stamp = ae_plugin_stamp(r->file);
  r->seen = files_changed();
  r->info = ae_plugin_probe(r->file);
  if (!r->info.ok) r->trouble = "plugin probe failed: " + r->file;
  return r;
}

void ae_plugin_draw_step(Stage& s, AePluginRun& r, Texture* from,
                         RenderTarget* to, const ScreenNumbers& numbers,
                         const ScreenTextures& textures, uint32_t w,
                         uint32_t h) {
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  maybe_hot_reload(r);
  if (!r.info.ok || !from || !w || !h)
    return screen_place(s, from, to, w, h, nullptr);

  const bool half = should_use_half_preview(s, r, w, h);
  const uint32_t ds_den = half ? 2u : 1u;
  const uint32_t rw = half ? std::max(1u, w / 2) : w;
  const uint32_t rh = half ? std::max(1u, h / 2) : h;

  const bool exporting = s.desk.w == 0;
  const std::string cur_sig =
      build_param_signature(r, numbers, textures, rw, rh, ds_den, s.now);
  if (!exporting && r.stuck && *r.stuck == cur_sig)
    return screen_place(s, from, to, w, h, nullptr);

  const auto fail = [&](const std::string& why) {
    r.trouble = why;
    if (!exporting) r.stuck = cur_sig;
    r.proc.stop();
    if (!r.reported) {
      report_runtime_error("ae_plugin", "AE plugin " + r.file + ": " + why);
      r.reported = true;
    }
    screen_place(s, from, to, w, h, nullptr);
  };

  if (!ensure_worker(r)) return fail(r.trouble);

  const auto t_start = std::chrono::steady_clock::now();
  const bool f32 = use_float_pipeline(r, from);
  std::vector<uint8_t> param_bytes;
  const uint32_t sent_params =
      serialize_params(s, r, numbers, textures, w, h, rw, rh, f32, param_bytes);

  std::vector<uint8_t> in_pixels;
  if (!read_texture_straight(s, r, from, rw, rh, f32, in_pixels))
    return screen_place(s, from, to, w, h, nullptr);

  std::vector<uint8_t> req;
  req.reserve(33 + param_bytes.size() + in_pixels.size());
  push_le<uint32_t>(req, rw);
  push_le<uint32_t>(req, rh);
  push_le<uint32_t>(req, ds_den);
  push_le<uint8_t>(req, f32 ? 1u : 0u);
  push_le<double>(req, s.now);
  push_le<double>(req, screen_rate(s));
  push_le<uint32_t>(req, sent_params);
  req.insert(req.end(), param_bytes.begin(), param_bytes.end());
  req.insert(req.end(), in_pixels.begin(), in_pixels.end());

  const int timeoutMs = ae_render_timeout_ms(exporting);
  if (!r.proc.write_all(req.data(), req.size(), timeoutMs))
    return fail("write to worker timed out");

  uint8_t status_b[4] = {};
  if (!r.proc.read_all(status_b, 4, timeoutMs))
    return fail("render timed out or worker crashed");

  uint32_t status = 0;
  std::memcpy(&status, status_b, 4);
  if (status != 0) {
    uint8_t len_b[4] = {};
    uint32_t err_len = 0;
    std::string msg = "render failed";
    if (r.proc.read_all(len_b, 4, 500)) {
      std::memcpy(&err_len, len_b, 4);
      if (err_len > 0 && err_len < 4096) {
        msg.resize(err_len);
        if (!r.proc.read_all((uint8_t*)msg.data(), err_len, 500))
          msg = "render failed";
      }
    }
    return fail(msg);
  }

  uint8_t dim_b[8] = {};
  if (!r.proc.read_all(dim_b, 8, timeoutMs))
    return fail("reading output dimensions failed");
  uint32_t ow = 0, oh = 0;
  std::memcpy(&ow, dim_b, 4);
  std::memcpy(&oh, dim_b + 4, 4);
  if (!ow || !oh || ow > 16384 || oh > 16384)
    return fail("invalid output dimensions");

  const size_t bpp = f32 ? 16u : 4u;
  constexpr size_t kMaxOutputBytes = 256u * 1024u * 1024u;
  const size_t total_bytes = (size_t)ow * oh * bpp;
  if (total_bytes > kMaxOutputBytes)
    return fail("output frame exceeds size limit");
  std::vector<uint8_t> out_pixels(total_bytes, 0);
  if (!r.proc.read_all(out_pixels.data(), out_pixels.size(), timeoutMs))
    return fail("reading output pixels failed");
  upload_and_draw(s, r, to, w, h, ow, oh, f32, out_pixels);

  if (!half && s.desk.w > 0 && s.aePreviewMode == 0 && !r.use_half_preview) {
    const double elapsed_ms =
        std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now() - t_start)
            .count();
    if (elapsed_ms > 16.0) {
      if (++r.slow_preview_frames >= 3) r.use_half_preview = true;
    } else {
      r.slow_preview_frames = 0;
    }
  }
  r.stuck.reset();
}

}  // namespace motolii
