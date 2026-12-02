// Verifies DawnHost ownership, child Filament attachment on the same Dawn
// device, pure Dawn fullscreen passes, and 3D Color+Depth intersection.
#include "gpu/dawn_host.h"

#include <filament/Engine.h>
#include <filament/Texture.h>
#include <gtest/gtest.h>
#include <webgpu/webgpu.h>

#include <include/core/SkCanvas.h>
#include <include/core/SkFont.h>
#include <include/core/SkPaint.h>
#include <include/core/SkPath.h>
#include <include/core/SkPathBuilder.h>
#include <include/effects/SkGradient.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

#include "gpu/dawn_pass.h"
#include "gpu/shared_image.h"
#include "gpu/skia_graphite.h"

namespace motolii {
namespace {

TEST(DawnHost, CreatesDeviceAndValidatesWgsl) {
  std::string err;
  auto host = DawnHost::create(&err);
  ASSERT_NE(host, nullptr) << err;
  EXPECT_NE(host->instance(), nullptr);
  EXPECT_NE(host->adapter(), nullptr);
  EXPECT_NE(host->device(), nullptr);
  EXPECT_NE(host->queue(), nullptr);

  const char* good = R"(
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  return vec4f(uv, 0.0, 1.0);
}
)";
  EXPECT_TRUE(host->validate_wgsl(good, &err)) << err;

  std::string bad_err;
  EXPECT_FALSE(host->validate_wgsl("@fragment fn main() -> @location(0) vec4f { return nope; }",
                                   &bad_err));
  EXPECT_FALSE(bad_err.empty());
}

TEST(DawnHost, FilamentAttachesAsChildOnSameDevice) {
  std::string err;
  auto host = DawnHost::create(&err);
  ASSERT_NE(host, nullptr) << err;

  filament::Engine* engine = filament::Engine::Builder()
                                 .backend(filament::Engine::Backend::WEBGPU)
                                 .platform(host->filament_platform())
                                 .build();
  ASSERT_NE(engine, nullptr);

  // Import a texture created on Motolii's DawnHost directly into Filament to
  // prove Filament attached to the exact same WGPUDevice.
  WGPUTexture wtex = host->create_texture(
      4, 4, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
      "attach_probe");
  ASSERT_NE(wtex, nullptr);
  filament::Texture* ftex = filament::Texture::Builder()
                                .width(4)
                                .height(4)
                                .levels(1)
                                .format(filament::Texture::InternalFormat::RGBA8)
                                .usage(filament::Texture::Usage::SAMPLEABLE)
                                .import((intptr_t)wtex)
                                .build(*engine);
  ASSERT_NE(ftex, nullptr);
  engine->flushAndWait();
  engine->destroy(ftex);
  engine->flushAndWait();
  wgpuTextureRelease(wtex);
  filament::Engine::destroy(&engine);
  host->wait_idle();
}

TEST(DawnHost, PureDawnPassAnd3DDepthIntersection) {
  std::string err;
  auto host = DawnHost::create(&err);
  ASSERT_NE(host, nullptr) << err;

  constexpr uint32_t W = 16;
  constexpr uint32_t H = 16;
  const WGPUTextureUsage color_usage = WGPUTextureUsage_RenderAttachment |
                                       WGPUTextureUsage_TextureBinding |
                                       WGPUTextureUsage_CopySrc |
                                       WGPUTextureUsage_CopyDst;
  const WGPUTextureUsage depth_usage = WGPUTextureUsage_RenderAttachment |
                                       WGPUTextureUsage_TextureBinding |
                                       WGPUTextureUsage_CopyDst;

  // Render a solid red base layer using pure DawnPass (no Filament).
  const char* solid_wgsl = R"(
struct Solid { color: vec4f };
@group(0) @binding(0) var<uniform> u: Solid;
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  return u.color;
}
)";
  auto solid_pass = DawnPass::create(*host, "solid", solid_wgsl,
                                     WGPUTextureFormat_RGBA8Unorm, 0, 16,
                                     DawnBlend::Replace, &err);
  ASSERT_NE(solid_pass, nullptr) << err;

  WGPUTexture base_color =
      host->create_texture(W, H, WGPUTextureFormat_RGBA8Unorm, color_usage);
  WGPUTexture over_color =
      host->create_texture(W, H, WGPUTextureFormat_RGBA8Unorm, color_usage);
  WGPUTexture out_color =
      host->create_texture(W, H, WGPUTextureFormat_RGBA8Unorm, color_usage);
  WGPUTexture base_depth =
      host->create_texture(W, H, WGPUTextureFormat_R32Float, depth_usage);
  WGPUTexture over_depth =
      host->create_texture(W, H, WGPUTextureFormat_R32Float, depth_usage);
  WGPUTexture out_depth =
      host->create_texture(W, H, WGPUTextureFormat_R32Float, depth_usage);

  const float red[4] = {1.f, 0.f, 0.f, 1.f};
  const float blue[4] = {0.f, 0.f, 1.f, 1.f};
  ASSERT_TRUE(solid_pass->draw(*host, nullptr, 0, base_color, red, sizeof(red)));
  ASSERT_TRUE(
      solid_pass->draw(*host, nullptr, 0, over_color, blue, sizeof(blue)));

  // Upload crossing depth planes:
  //   base_depth = 0.5 everywhere
  //   over_depth = 0.2 on left half (closer), 0.8 on right half (farther)
  std::vector<float> bd(W * H, 0.5f);
  std::vector<float> od(W * H, 0.8f);
  for (uint32_t y = 0; y < H; ++y) {
    for (uint32_t x = 0; x < W / 2; ++x) od[y * W + x] = 0.2f;
  }
  auto upload_r32f = [&](WGPUTexture tex, const std::vector<float>& data) {
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = tex;
    WGPUTexelCopyBufferLayout layout{};
    layout.bytesPerRow = W * sizeof(float);
    layout.rowsPerImage = H;
    const WGPUExtent3D ext{W, H, 1};
    wgpuQueueWriteTexture(host->queue(), &dst, data.data(),
                          data.size() * sizeof(float), &layout, &ext);
  };
  upload_r32f(base_depth, bd);
  upload_r32f(over_depth, od);

  auto comp = DawnDepthCompositor::create(
      *host, WGPUTextureFormat_RGBA8Unorm, WGPUTextureFormat_R32Float, &err);
  ASSERT_NE(comp, nullptr) << err;

  const DawnSurface s_base{base_color, base_depth, W, H,
                           WGPUTextureFormat_RGBA8Unorm};
  const DawnSurface s_over{over_color, over_depth, W, H,
                           WGPUTextureFormat_RGBA8Unorm};
  const DawnSurface s_out{out_color, out_depth, W, H,
                          WGPUTextureFormat_RGBA8Unorm};
  ASSERT_TRUE(comp->composite(*host, s_base, s_over, s_out, /*reverse_z=*/false));

  std::vector<uint8_t> rgba(W * H * 4, 0);
  ASSERT_TRUE(host->readback_rgba8(out_color, W, H, rgba.data()));

  // Left half: over (blue, z=0.2) is in front of base (red, z=0.5).
  const uint8_t* left_px = &rgba[(H / 2 * W + 2) * 4];
  EXPECT_LT(left_px[0], 5);
  EXPECT_GT(left_px[2], 250);
  EXPECT_GT(left_px[3], 250);

  // Right half: base (red, z=0.5) is in front of over (blue, z=0.8).
  const uint8_t* right_px = &rgba[(H / 2 * W + (W - 2)) * 4];
  EXPECT_GT(right_px[0], 250);
  EXPECT_LT(right_px[2], 5);
  EXPECT_GT(right_px[3], 250);

  wgpuTextureRelease(out_depth);
  wgpuTextureRelease(over_depth);
  wgpuTextureRelease(base_depth);
  wgpuTextureRelease(out_color);
  wgpuTextureRelease(over_color);
  wgpuTextureRelease(base_color);
}

TEST(DawnHost, SkiaGraphiteOnDawnZeroCopy1080p) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);
  auto skia = SkiaGraphiteHost::create(*host);
  ASSERT_NE(skia, nullptr);

  auto img = SharedImage::create(*host, 1920, 1080, SharedImageFormat::BGRA8);
  ASSERT_NE(img, nullptr);

  auto draw_frame = [&](int frame) {
    return skia->draw(*img, [&](SkCanvas& c) {
      c.clear(SkColorSetARGB(255, 16, 20, 32));
      SkPaint grad;
      const SkPoint pts[2] = {{0.f, 0.f}, {1920.f, 0.f}};
      const SkColor4f cols[2] = {
          SkColor4f::FromColor(SkColorSetARGB(255, 240, 40, 80)),
          SkColor4f::FromColor(SkColorSetARGB(255, 30, 140, 250)),
      };
      grad.setShader(SkShaders::LinearGradient(
          pts, SkGradient(SkGradient::Colors(cols, SkTileMode::kClamp), {})));
      c.drawRect(SkRect::MakeXYWH(0.f, 0.f, 1920.f, 540.f), grad);

      SkPaint ring;
      ring.setAntiAlias(true);
      ring.setStyle(SkPaint::kStroke_Style);
      ring.setStrokeWidth(18.f);
      ring.setColor(SkColorSetARGB(255, 255, 220, 60));
      c.drawCircle(960.f, 540.f, 220.f + (float)(frame % 30), ring);

      if (auto tf = skia->typeface("")) {
        SkFont font(tf, 64.f);
        SkPaint tp;
        tp.setAntiAlias(true);
        tp.setColor(SK_ColorWHITE);
        c.drawString("SKIA GRAPHITE ON DAWN", 520.f, 900.f, font, tp);
      }
    });
  };

  ASSERT_TRUE(draw_frame(0));
  std::vector<uint8_t> rgba(1920u * 1080u * 4u, 0);
  ASSERT_TRUE(host->readback_rgba8(img->dawn_texture(), 1920, 1080, rgba.data()));

  // Top-left must be crimson-red from the linear gradient.
  const size_t tl = (100u * 1920u + 40u) * 4u;
  EXPECT_GT(rgba[tl + 0], 210);
  EXPECT_LT(rgba[tl + 2], 100);
  // Top-right must be bright blue from the linear gradient.
  const size_t tr = (100u * 1920u + 1880u) * 4u;
  EXPECT_LT(rgba[tr + 0], 80);
  EXPECT_GT(rgba[tr + 2], 210);
  // Bottom-left must be dark slate background.
  const size_t bl = (980u * 1920u + 40u) * 4u;
  EXPECT_LT(rgba[bl + 0], 40);
  EXPECT_LT(rgba[bl + 1], 40);

  // Measure steady-state 1080p Skia Graphite GPU frame time (60 frames).
  constexpr int kFrames = 60;
  const auto t0 = std::chrono::steady_clock::now();
  for (int i = 1; i <= kFrames; ++i) ASSERT_TRUE(draw_frame(i));
  host->wait_idle();
  const double ms =
      std::chrono::duration<double, std::milli>(
          std::chrono::steady_clock::now() - t0)
          .count() /
      kFrames;
  std::fprintf(stderr,
               "[Skia Graphite on Dawn 1080p SharedImage] %.3f ms/frame (%.0f FPS)\n",
               ms, 1000.0 / ms);
  EXPECT_LT(ms, 8.0);
}

}  // namespace
}  // namespace motolii
