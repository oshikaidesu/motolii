// What an effect's passes read and write: the pictures and sounds it takes as
// inputs, the uniform struct of its parameters, and the textures of its
// targets.

#include <backend/DriverEnums.h>
#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Texture.h>
#include <filament/View.h>
#include <math/half.h>
#include <thorvg.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"
#include "stage/render/render_stage.h"

namespace motolii {

using filament::Engine;
using filament::RenderTarget;
using filament::Texture;
namespace backend = filament::backend;
namespace math = filament::math;

namespace {
// Loads a picture file with ThorVG, draws it once at its own size, and returns
// it as a Filament texture. Returns nullptr when the file cannot be read or is
// larger than 4096 in either direction.
WGPUTexture screen_image(Stage& s, const std::string& file) {
  if (!s.dawn) return nullptr;
  float w = 0, h = 0;
  static std::once_flag tvgOnce;
  std::call_once(tvgOnce, [] { tvg::Initializer::init(0); });
  tvg::Picture* p = tvg::Picture::gen();
  if (p->load(file.c_str()) != tvg::Result::Success ||
      p->size(&w, &h) != tvg::Result::Success || w < 1 || h < 1)
    return tvg::Paint::rel(p), nullptr;
  constexpr float kMaxDim = 8192.f;
  if (w > kMaxDim || h > kMaxDim) {
    const float k = kMaxDim / std::max(w, h);
    w = std::max(1.f, std::floor(w * k));
    h = std::max(1.f, std::floor(h * k));
    p->size(w, h);
  }
  const uint32_t iw = (uint32_t)w, ih = (uint32_t)h;
  std::vector<uint32_t> pixels((size_t)iw * ih, 0);
  tvg::SwCanvas* canvas = tvg::SwCanvas::gen();
  bool added = false;
  const bool drew =
      canvas->target(pixels.data(), iw, iw, ih, tvg::ColorSpace::ABGR8888) ==
          tvg::Result::Success &&
      (added = (canvas->add(p) == tvg::Result::Success)) &&
      canvas->draw(true) == tvg::Result::Success &&
      canvas->sync() == tvg::Result::Success;
  if (!added) tvg::Paint::rel(p);
  delete canvas;
  if (!drew) return nullptr;
  WGPUTexture t = s.dawn->create_texture(
      iw, ih, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
      "screen_image");
  if (!t) return nullptr;
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = t;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = iw * 4u;
  layout.rowsPerImage = ih;
  const WGPUExtent3D ext{iw, ih, 1};
  wgpuQueueWriteTexture(s.dawn_queue(), &dst, pixels.data(), pixels.size() * 4,
                        &layout, &ext);
  return t;
}

}  // namespace

void screen_sounds(Stage& s, ScreenStack& st, ScreenFx& fx) {
  if (fx.liveParam) {
    const std::vector<float> bands =
        st.sounds ? st.sounds(fx.file, "", true, 4) : std::vector<float>{};
    for (int i = 0; i < 4; ++i)
      fx.liveFft[i] = (size_t)i < bands.size() ? bands[(size_t)i] : 0.f;
  }
  fx.othersNow.resize(fx.others.size(), nullptr);
  fx.othersWgpu.assign(fx.others.size(), nullptr);
  fx.imagesBuilt.resize(fx.others.size(), nullptr);
  for (size_t k = 0; k < fx.images.size(); ++k) {
    if (fx.images[k].empty()) continue;
    if (!fx.imagesBuilt[k] &&
        !(fx.imagesBuilt[k] = screen_image(s, fx.images[k]))) {
      fx.trouble = "its image " + fx.images[k] + " is not read",
      fx.images[k].clear();
      continue;
    }
    fx.othersWgpu[k] = fx.imagesBuilt[k];
  }
  for (size_t k = 0; k < fx.sounds.size(); ++k) {
    ScreenFx::Sound& one = fx.sounds[k];
    if (!one.is) continue;
    if (one.audioLink) {
      fx.othersWgpu[k] = screen_pool_audiolink(s, [&](bool fft, int wide) {
        return st.sounds ? st.sounds(fx.file, fx.others[k], fft, wide)
                         : std::vector<float>();
      });
      continue;
    }
    const std::string key =
        fx.others[k] + "|" + (one.fft ? "f|" : "w|") + std::to_string(one.wide);
    fx.othersWgpu[k] = screen_pool_sound(s, key, one.fft, one.wide, [&] {
      return st.sounds ? st.sounds(fx.file, fx.others[k], one.fft, one.wide)
                       : std::vector<float>();
    });
  }
}

void screen_fill_parameters(Stage& s, ScreenFx& fx,
                            const ScreenNumbers& numbers, float* out, int pass,
                            double pw, double ph) {
  if (!fx.bytes || !out) return;
  std::memset(out, 0, fx.bytes);
  const double w = (pw > 0 ? pw : s.w) * (fx.hasFrameRect ? fx.pass[2] : 1.0),
               h = (ph > 0 ? ph : s.h) * (fx.hasFrameRect ? fx.pass[3] : 1.0);
  const std::string key = fx.numbers_key();
  for (const ScreenFx::Field& f : fx.fields) {
    float v[4] = {0, 0, 0, 0};
    using K = ScreenFx::FieldKind;
    switch (f.kind) {
      case K::Time:
        v[0] = (float)s.now;
        break;
      case K::ClipTime:
        v[0] = (float)numbers(key, "clip_time", 0);
        break;
      case K::FrameRect:
        for (int i = 0; i < 4; ++i) v[i] = (float)fx.frame[i];
        break;
      case K::PassRect:
        for (int i = 0; i < 4; ++i) v[i] = (float)fx.pass[i];
        break;
      case K::IsfOther: {
        const bool own = f.otherIdx >= 0 &&
                         (size_t)f.otherIdx < fx.othersOwn.size() &&
                         fx.othersOwn[(size_t)f.otherIdx];
        for (int i = 0; i < 4; ++i)
          v[i] = own ? (float)fx.frame[i] : i < 2 ? 0.f : 1.f;
        break;
      }
      case K::Aspect:
        v[0] = (float)(w / h);
        break;
      case K::Resolution:
        v[0] = (float)w, v[1] = (float)h;
        break;
      case K::Screen:
        v[2] = (float)w, v[3] = (float)h;
        break;
      case K::Duration:
        v[0] = (float)numbers(key, "clip_length", 0);
        break;
      case K::Layer:
        v[0] = (float)std::max(1.0, numbers(key, "layerRect_z", w));
        v[1] = (float)std::max(1.0, numbers(key, "layerRect_w", h));
        break;
      case K::Width:
        v[0] = (float)w;
        break;
      case K::Height:
        v[0] = (float)h;
        break;
      case K::Frame:
        v[0] = (float)std::lround(s.now * screen_rate(s));
        break;
      case K::IsfRate:
        v[0] = (float)screen_rate(s);
        break;
      case K::PassIndex:
        v[0] = (float)pass;
        break;
      case K::HistoryHead:
        v[0] = (float)std::max(0, fx.head);
        break;
      case K::HistoryCount:
        v[0] = (float)fx.historyFrames;
        break;
      case K::CameraNear:
        v[0] = s.camera ? (float)s.camera->getNear() : 0.1f;
        break;
      case K::CameraFar:
        v[0] = s.camera ? (float)s.camera->getCullingFar() : 100.f;
        break;
      case K::CameraFov:
        v[0] = s.camera
                   ? (float)s.camera->getFieldOfViewInDegrees(
                         filament::Camera::Fov::VERTICAL)
                   : 45.f;
        break;
      case K::CameraPos:
        if (s.camera) {
          const math::double3 p = s.camera->getPosition();
          v[0] = (float)p.x, v[1] = (float)p.y, v[2] = (float)p.z;
        }
        break;
      case K::CameraForward:
        if (s.camera) {
          const math::double3 d = s.camera->getForwardVector();
          v[0] = (float)d.x, v[1] = (float)d.y, v[2] = (float)d.z;
        }
        break;
      case K::Param:
        if (fx.paramValsFrame == s.frameCount && f.useCachedVal) {
          for (uint32_t i = 0; i < f.floats && i < 4; ++i) v[i] = f.paramVal[i];
        } else {
          const LiveParamInput liveIn{s.now, fx.liveFft, 4};
          for (uint32_t i = 0; i < f.floats && i < 4; ++i) {
            double fallback = f.usual[i];
            if (fx.liveParam) fx.liveParam(f.paramNames[i], liveIn, fallback);
            v[i] = (float)numbers(key, f.paramNames[i], fallback);
          }
        }
        break;
    }
    const uint32_t maxFloats = fx.bytes / 4;
    for (uint32_t i = 0; i < f.floats && i < 4; ++i) {
      const uint32_t dst = f.at / 4 + i;
      if (dst >= maxFloats) break;
      if (f.whole) {
        const int32_t iv = (int32_t)std::lround(v[i]);
        std::memcpy(&out[dst], &iv, 4);
      } else {
        out[dst] = v[i];
      }
    }
  }
}

int screen_parameters(Stage& s, ScreenFx& fx, const ScreenNumbers& numbers,
                      int pass, double pw, double ph) {
  if (!fx.bytes) return 0;
  const uint32_t rw = (uint32_t)(pw > 0 ? pw : s.w),
                 rh = (uint32_t)(ph > 0 ? ph : s.h);
  if (fx.paramBufFrame != s.frameCount || fx.paramBufW != rw ||
      fx.paramBufH != rh || fx.paramBufPass != pass ||
      fx.paramBuf.size() != fx.bytes / 4) {
    fx.paramBuf.resize(fx.bytes / 4);
    screen_fill_parameters(s, fx, numbers, fx.paramBuf.data(), pass, pw, ph);
    fx.paramBufFrame = s.frameCount;
    fx.paramBufW = rw;
    fx.paramBufH = rh;
    fx.paramBufPass = pass;
  }
  return pass;
}

void screen_targets(Stage& s, ScreenFx& fx, bool drop, uint32_t pw,
                    uint32_t ph) {
  const double W = pw ? pw : s.w, H = ph ? ph : s.h;
  for (ScreenFx::Target& t : fx.targets) {
    const uint32_t w =
        t.points[0] ? (uint32_t)t.points[0]
                    : (uint32_t)std::max(1L, std::lround(W * t.share[0]));
    const uint32_t h =
        t.points[1] ? (uint32_t)t.points[1]
                    : (uint32_t)std::max(1L, std::lround(H * t.share[1]));
    if (!t.persistent) {
      t.w = w, t.h = h;
      if (drop) {
        for (int k = 0; k < 2; ++k)
          if (t.wgpu[k]) wgpuTextureRelease(t.wgpu[k]), t.wgpu[k] = nullptr;
      }
      continue;
    }
    for (int k = 0; k < 2; ++k) {
      if (drop || (t.wgpu[k] && (t.w != w || t.h != h))) {
        if (t.wgpu[k]) wgpuTextureRelease(t.wgpu[k]), t.wgpu[k] = nullptr;
        if (drop) continue;
      }
      if (t.wgpu[k] || !s.dawn) continue;
      t.w = w, t.h = h;
      t.wgpu[k] = s.dawn->create_texture(
          t.w, t.h,
          t.fine ? WGPUTextureFormat_RGBA16Float : WGPUTextureFormat_RGBA8Unorm,
          WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding,
          "screen_target");
    }
  }
}

}  // namespace motolii
