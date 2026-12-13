// Runs .vision and .onnx image-to-mask/texture steps inside a layer's effect chain.
#include "community/vision/vision_fx.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <vector>

#include "base/hash.h"
#include "base/pixel_alpha.h"
#include "base/runtime_errors.h"
#include "community/isf/isf.h"
#include "shelf/shelf_folders.h"
#include "stage/effects/screen_pool.h"

namespace motolii {

namespace {

std::string vision_path(const std::string& entry) {
  return fx_source(fx_entry_path(entry));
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

}  // namespace

VisionFxRun::~VisionFxRun() {
  const DawnHost* dawn = stage ? stage->dawn.get() : nullptr;
  release_wgpu_texture(dawn, read_wgpu);
  release_wgpu_texture(dawn, out_wgpu);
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

void vision_fx_draw_step(Stage& s, VisionFxRun& r, filament::Texture* from,
                         filament::RenderTarget* to,
                         const ScreenNumbers& numbers, uint32_t w, uint32_t h,
                         SharedImage* inputShared, SharedImage* outputShared) {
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
  if (!s.dawn || !w || !h) return;
  WGPUTexture fromWgpu = inputShared ? inputShared->begin_dawn(true) : nullptr;
  if (!fromWgpu) fromWgpu = stage_wgpu_of(s, from);
  WGPUTexture toWgpu = outputShared ? outputShared->begin_dawn(false) : nullptr;
  if (!toWgpu) toWgpu = stage_wgpu_of(s, to);
  if (!fromWgpu || !toWgpu) return;
  auto blit = [&](WGPUTexture src) {
    if (DawnPass* copy = screen_shared_copy(s)) {
      copy->draw(*s.dawn, &src, 1, toWgpu);
      if (outputShared) {
        outputShared->set_origin(SharedImageOrigin::TopLeft);
        outputShared->set_cleared(true);
      }
    }
  };
  if (!r.valid) return blit(fromWgpu);
  if (!r.read_wgpu || r.read_w != w || r.read_h != h) {
    s.dawn->release_texture(r.read_wgpu);
    r.read_wgpu = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_TextureBinding |
            WGPUTextureUsage_CopySrc,
        "vision_read");
    r.read_w = w, r.read_h = h;
  }
  if (DawnPass* copy = screen_shared_copy(s))
    copy->draw(*s.dawn, &fromWgpu, 1, r.read_wgpu);
  std::vector<uint8_t> inPixels((size_t)w * h * 4, 0);
  s.dawn->readback_rgba8(r.read_wgpu, w, h, inPixels.data());
  unpremultiply_rgba8(inPixels.data(), inPixels.size());

  const std::string key = r.numbers_key();
  const float threshold =
      (float)(numbers ? numbers(key, "threshold", 0.35) : 0.35);
  const float feather = (float)(numbers ? numbers(key, "feather", 2.0) : 2.0);
  const bool invert = (numbers ? numbers(key, "invert", 0.0) : 0.0) > 0.5;
  const double defOutput = (r.spec.outputKind == "rgb") ? 2.0 : 0.0;
  const int outputMode =
      (int)std::lround(numbers ? numbers(key, "output", defOutput) : defOutput);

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
        report_runtime_error("vision", "vision " + r.file + ": " + why);
        return blit(fromWgpu);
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
      premultiply_rgba8(r.cachedOut.data(), r.cachedOut.size());
      r.lastHash = hKey;
    }
  }

  const bool needTex = !r.out_wgpu || r.out_w != w || r.out_h != h;
  if (needTex) {
    s.dawn->release_texture(r.out_wgpu);
    r.out_wgpu = s.dawn->create_texture(
        w, h, WGPUTextureFormat_RGBA8Unorm,
        WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        "vision_out");
    r.out_w = w, r.out_h = h;
  }
  if (recomputed || needTex) {
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = r.out_wgpu;
    WGPUTexelCopyBufferLayout layout{};
    layout.bytesPerRow = w * 4u;
    layout.rowsPerImage = h;
    const WGPUExtent3D ext{w, h, 1};
    wgpuQueueWriteTexture(s.dawn_queue(), &dst, r.cachedOut.data(),
                          r.cachedOut.size(), &layout, &ext);
  }
  blit(r.out_wgpu);
}

}  // namespace motolii
