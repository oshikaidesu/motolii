// Runs .vision and .onnx image-to-mask/texture steps inside a layer's effect chain.
#include "community/vision/vision_fx.h"

#include <backend/PixelBufferDescriptor.h>
#include <filament/Engine.h>
#include <filament/RenderTarget.h>
#include <filament/Renderer.h>
#include <filament/Texture.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <vector>

#include "base/hash.h"
#include "gpu/screen_interop.h"
#include "shelf/shelf_folders.h"

namespace motolii {

using filament::RenderTarget;
using filament::Texture;
namespace backend = filament::backend;

namespace {

std::string vision_path(const std::string& entry) {
  std::string p = fx_entry_path(entry);
  const size_t tilde = p.rfind('~'), slash = p.rfind('/');
  if (tilde != std::string::npos && (slash == std::string::npos || tilde > slash)) {
    const size_t dot = p.find('.', tilde);
    if (dot != std::string::npos) p.erase(tilde, dot - tilde);
  }
  return p;
}

}  // namespace

bool vision_fx_is(const std::string& file) {
  const std::string ext =
      std::filesystem::path(vision_path(file)).extension().generic_string();
  return ext == ".vision" || ext == ".onnx";
}

std::string vision_fx_title(const std::string& file) {
  const std::string path = vision_path(file);
  VisionSpec spec;
  if (vision_spec_load(path, spec) && !spec.name.empty()) return spec.name;
  return std::filesystem::path(path).stem().generic_string();
}

std::vector<ScriptParameter> vision_fx_parameters(const std::string& file) {
  std::vector<ScriptParameter> p;
  auto add = [&](const char* kind, const char* name, const char* label,
                 double low, double high, double usual, const char* words = "") {
    ScriptParameter k;
    k.kind = kind, k.name = name, k.label = label;
    k.low = low, k.high = high, k.usual = usual, k.words = words;
    p.push_back(std::move(k));
  };
  VisionSpec spec;
  const bool isRgb =
      vision_spec_load(vision_path(file), spec) && spec.outputKind == "rgb";
  add("track", "threshold", "Threshold", 0.0, 1.0, 0.35);
  add("track", "feather", "Feather", 0.0, 32.0, 2.0);
  add("check", "invert", "Invert", 0.0, 1.0, 0.0);
  add("select", "output", "Output", 0.0, 2.0, isRgb ? 2.0 : 0.0,
      "cutout mask raw");
  return p;
}

namespace {

long long file_stamp(const std::string& path) {
  std::error_code ec;
  const auto st = std::filesystem::last_write_time(path, ec);
  return ec ? -1ll : (long long)st.time_since_epoch().count();
}

void unpremultiply(std::vector<uint8_t>& px) {
  for (size_t i = 0; i + 3 < px.size(); i += 4) {
    const uint8_t a = px[i + 3];
    if (a == 0)
      px[i] = px[i + 1] = px[i + 2] = 0;
    else if (a < 255) {
      px[i + 0] = (uint8_t)std::min(255, ((int)px[i + 0] * 255 + a / 2) / a);
      px[i + 1] = (uint8_t)std::min(255, ((int)px[i + 1] * 255 + a / 2) / a);
      px[i + 2] = (uint8_t)std::min(255, ((int)px[i + 2] * 255 + a / 2) / a);
    }
  }
}

void premultiply(std::vector<uint8_t>& px) {
  for (size_t i = 0; i + 3 < px.size(); i += 4) {
    const uint8_t a = px[i + 3];
    if (a == 0)
      px[i] = px[i + 1] = px[i + 2] = 0;
    else if (a < 255) {
      px[i + 0] = (uint8_t)(((int)px[i + 0] * a + 127) / 255);
      px[i + 1] = (uint8_t)(((int)px[i + 1] * a + 127) / 255);
      px[i + 2] = (uint8_t)(((int)px[i + 2] * a + 127) / 255);
    }
  }
}

}  // namespace

VisionFxRun::~VisionFxRun() {
  if (stage && stage->engine) {
    const bool hadTex = read_tex != nullptr || out_tex != nullptr;
    if (hadTex) interop::invalidate_textures(stage->engine);
    if (read_rt) stage->engine->destroy(read_rt);
    if (read_tex) stage->engine->destroy(read_tex);
    if (out_tex) stage->engine->destroy(out_tex);
  }
}

std::shared_ptr<VisionFxRun> vision_fx_open(Stage& s,
                                            const std::string& entry) {
  auto r = std::make_shared<VisionFxRun>();
  r->stage = &s;
  r->instance_id = fx_entry_id(entry);
  r->file = fx_entry_path(entry);
  r->stamp = file_stamp(vision_path(r->file));
  r->seen = files_changed();
  r->valid = vision_spec_load(vision_path(r->file), r->spec);
  return r;
}

void vision_fx_draw_step(Stage& s, VisionFxRun& r, Texture* from,
                         RenderTarget* to, const ScreenNumbers& numbers,
                         uint32_t w, uint32_t h) {
  if (!w) w = (uint32_t)s.w, h = (uint32_t)s.h;
  if (r.seen != files_changed()) {
    r.seen = files_changed();
    const long long st = file_stamp(vision_path(r.file));
    if (st != r.stamp) {
      r.stamp = st;
      r.valid = vision_spec_load(vision_path(r.file), r.spec);
      r.lastHash = 0;
    }
  }
  if (!from || !w || !h) return;
  if (!r.valid) return screen_place(s, from, to, w, h, nullptr);

  if (!r.read_tex || r.read_w != w || r.read_h != h) {
    if (r.read_tex) interop::invalidate_textures(s.engine);
    if (r.read_rt) s.engine->destroy(r.read_rt), r.read_rt = nullptr;
    if (r.read_tex) s.engine->destroy(r.read_tex), r.read_tex = nullptr;
    r.read_tex =
        Texture::Builder()
            .width(w)
            .height(h)
            .levels(1)
            .format(Texture::InternalFormat::RGBA8)
            .usage(Texture::Usage::COLOR_ATTACHMENT |
                   Texture::Usage::SAMPLEABLE | Texture::Usage::BLIT_SRC)
            .build(*s.engine);
    r.read_rt = RenderTarget::Builder()
                    .texture(RenderTarget::AttachmentPoint::COLOR, r.read_tex)
                    .build(*s.engine);
    r.read_w = w, r.read_h = h;
  }
  screen_place(s, from, r.read_rt, w, h, nullptr);
  std::vector<uint8_t> inPixels((size_t)w * h * 4, 0);
  s.renderer->readPixels(
      r.read_rt, 0, 0, w, h,
      backend::PixelBufferDescriptor::make(
          inPixels.data(), inPixels.size(), backend::PixelDataFormat::RGBA,
          backend::PixelDataType::UBYTE, [](void const*, size_t) {}));
  s.engine->flushAndWait();
  unpremultiply(inPixels);

  const std::string key = r.numbers_key();
  const float threshold =
      (float)(numbers ? numbers(key, "threshold", 0.35) : 0.35);
  const float feather = (float)(numbers ? numbers(key, "feather", 2.0) : 2.0);
  const bool invert = (numbers ? numbers(key, "invert", 0.0) : 0.0) > 0.5;
  const int outputMode =
      (int)std::lround(numbers ? numbers(key, "output", 0.0) : 0.0);

  uint64_t hKey = fnv1a64(inPixels.data(), inPixels.size());
  hKey = fnv1a64(&threshold, sizeof threshold, hKey);
  hKey = fnv1a64(&feather, sizeof feather, hKey);
  hKey = fnv1a64(&invert, sizeof invert, hKey);
  hKey = fnv1a64(&outputMode, sizeof outputMode, hKey);
  hKey = fnv1a64(&r.stamp, sizeof r.stamp, hKey);

  bool recomputed = false;
  if (hKey != r.lastHash || r.cachedOut.size() != inPixels.size()) {
    recomputed = true;
    // Crop to non-transparent content bounds so ThingFx padding margins never
    // confuse foreground/subject segmentation models.
    int x0 = (int)w, y0 = (int)h, x1 = -1, y1 = -1;
    for (int y = 0; y < (int)h; ++y) {
      for (int x = 0; x < (int)w; ++x) {
        if (inPixels[((size_t)y * w + x) * 4 + 3] > 0) {
          x0 = std::min(x0, x), y0 = std::min(y0, y);
          x1 = std::max(x1, x), y1 = std::max(y1, y);
        }
      }
    }
    if (x1 < x0 || y1 < y0) {
      r.cachedOut.assign(inPixels.size(), 0);
      r.lastHash = hKey;
    } else {
      const int cw = x1 - x0 + 1, ch = y1 - y0 + 1;
      const bool cropped = !(x0 == 0 && y0 == 0 && cw == (int)w && ch == (int)h);
      std::vector<uint8_t> subRgba;
      const uint8_t* feed = inPixels.data();
      if (cropped) {
        subRgba.resize((size_t)cw * ch * 4);
        for (int y = 0; y < ch; ++y)
          std::memcpy(subRgba.data() + (size_t)y * cw * 4,
                      inPixels.data() + ((size_t)(y0 + y) * w + x0) * 4,
                      (size_t)cw * 4);
        feed = subRgba.data();
      }
      std::vector<float> subMask;
      int channels = 1;
      std::string why;
      bool ok = false;
      if (r.spec.engine == "onnx")
        ok = vision_mask_onnx(r.spec, feed, cw, ch, subMask, channels, why);
      else
        ok = vision_mask_mac(r.spec.task, feed, cw, ch, subMask, why);
      if (!ok) {
        std::fprintf(stderr, "vision %s: %s\n", r.file.c_str(), why.c_str());
        return screen_place(s, from, to, w, h, nullptr);
      }
      std::vector<float> fullMask((size_t)w * h * channels, 0.f);
      if (!cropped) {
        fullMask = std::move(subMask);
      } else {
        for (int y = 0; y < ch; ++y)
          std::memcpy(fullMask.data() + ((size_t)(y0 + y) * w + x0) * channels,
                      subMask.data() + (size_t)y * cw * channels,
                      (size_t)cw * channels * sizeof(float));
      }
      vision_mask_compose(inPixels.data(), (int)w, (int)h, fullMask, channels,
                          threshold, feather, invert, outputMode, r.cachedOut);
      premultiply(r.cachedOut);
      r.lastHash = hKey;
    }
  }

  const bool needTex = !r.out_tex || r.out_w != w || r.out_h != h;
  if (needTex) {
    if (r.out_tex) {
      interop::invalidate_textures(s.engine);
      s.engine->destroy(r.out_tex), r.out_tex = nullptr;
    }
    r.out_tex =
        Texture::Builder()
            .width(w)
            .height(h)
            .levels(1)
            .format(Texture::InternalFormat::RGBA8)
            .usage(Texture::Usage::SAMPLEABLE | Texture::Usage::UPLOADABLE)
            .build(*s.engine);
    r.out_w = w, r.out_h = h;
  }
  if (recomputed || needTex) {
    auto* upload = new std::vector<uint8_t>(r.cachedOut);
    r.out_tex->setImage(
        *s.engine, 0,
        backend::PixelBufferDescriptor(
            upload->data(), upload->size(), backend::PixelDataFormat::RGBA,
            backend::PixelDataType::UBYTE,
            [](void*, size_t, void* user) {
              delete static_cast<std::vector<uint8_t>*>(user);
            },
            upload));
  }
  screen_place(s, r.out_tex, to, w, h, nullptr);
}

}  // namespace motolii
