// GPU readback tests for pure DawnCompositor (2D, 2.5D perspective, crop, mattes, blends).
#include "gpu/dawn_compositor.h"

#include <gtest/gtest.h>
#include <webgpu/webgpu.h>

#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#include "base/runtime_errors.h"

namespace motolii {
namespace {

constexpr WGPUTextureUsage kTargetUsage = WGPUTextureUsage_RenderAttachment |
                                          WGPUTextureUsage_TextureBinding |
                                          WGPUTextureUsage_CopySrc |
                                          WGPUTextureUsage_CopyDst;

WGPUTexture upload_rgba8(const DawnHost& host, uint32_t w, uint32_t h,
                         const uint8_t* rgba) {
  WGPUTexture tex = host.create_texture(
      w, h, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst, "test_src");
  if (!tex) return nullptr;
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = tex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = w * 4u;
  layout.rowsPerImage = h;
  const WGPUExtent3D ext{w, h, 1};
  wgpuQueueWriteTexture(host.queue(), &dst, rgba, (size_t)w * h * 4u, &layout,
                        &ext);
  return tex;
}

void mul_mat4(const float a[16], const float b[16], float out[16]) {
  for (int c = 0; c < 4; ++c) {
    for (int r = 0; r < 4; ++r) {
      float sum = 0.f;
      for (int k = 0; k < 4; ++k) sum += a[k * 4 + r] * b[c * 4 + k];
      out[c * 4 + r] = sum;
    }
  }
}

void expect_rgba_near(const std::vector<uint8_t>& buf, uint32_t w, uint32_t x,
                      uint32_t y, uint8_t r, uint8_t g, uint8_t b, uint8_t a,
                      int tol = 2) {
  const uint8_t* p = &buf[((size_t)y * w + x) * 4u];
  EXPECT_NEAR(p[0], r, tol) << "R at (" << x << "," << y << ")";
  EXPECT_NEAR(p[1], g, tol) << "G at (" << x << "," << y << ")";
  EXPECT_NEAR(p[2], b, tol) << "B at (" << x << "," << y << ")";
  EXPECT_NEAR(p[3], a, tol) << "A at (" << x << "," << y << ")";
}

TEST(DawnCompositor, SolidTexturedPremulAndFourSideCrop) {
  std::string err;
  auto host = DawnHost::create(&err);
  ASSERT_NE(host, nullptr) << err;

  constexpr uint32_t W = 64, H = 64;
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_crop"));
  ASSERT_TRUE(target);

  // 2x2 premultiplied green texture (50% alpha: (0, 128, 0, 128)).
  const uint8_t green50[16] = {
      0, 128, 0, 128,  0, 128, 0, 128,
      0, 128, 0, 128,  0, 128, 0, 128,
  };
  OwnedTexture tex(host.get(), upload_rgba8(*host, 2, 2, green50));
  ASSERT_TRUE(tex);

  DawnLayerQuad layers[2]{};
  // Bottom: solid red cropped 25% on all four sides -> covers [16..48) x [16..48).
  layers[0].tint[0] = 1.f; layers[0].tint[1] = 0.f;
  layers[0].tint[2] = 0.f; layers[0].tint[3] = 1.f;
  layers[0].crop[0] = 0.25f; layers[0].crop[1] = 0.25f;
  layers[0].crop[2] = 0.25f; layers[0].crop[3] = 0.25f;
  // Top: textured 50% green cropped 25% on all four sides -> blends over red.
  layers[1].color = tex.get();
  layers[1].crop[0] = 0.25f; layers[1].crop[1] = 0.25f;
  layers[1].crop[2] = 0.25f; layers[1].crop[3] = 0.25f;

  DawnComposePass pass{};
  pass.target = target.get();
  pass.width = W;
  pass.height = H;
  pass.clear = true;
  pass.layers = layers;
  pass.layerCount = 2;

  DawnCompositor comp;
  ASSERT_TRUE(comp.compose(*host, pass));

  std::vector<uint8_t> rgba(W * H * 4u, 0);
  ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));

  // Outside the 25% crop on all 4 sides must remain transparent.
  expect_rgba_near(rgba, W, 8, 32, 0, 0, 0, 0);   // left border
  expect_rgba_near(rgba, W, 56, 32, 0, 0, 0, 0);  // right border
  expect_rgba_near(rgba, W, 32, 8, 0, 0, 0, 0);   // top border
  expect_rgba_near(rgba, W, 32, 56, 0, 0, 0, 0);  // bottom border
  // Interior: 50% premul green over opaque red -> (128, 128, 0, 255).
  expect_rgba_near(rgba, W, 32, 32, 128, 128, 0, 255);
}

TEST(DawnCompositor, Perspective25DTiltedQuadForeshortensAsymmetrically) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);

  constexpr uint32_t W = 128, H = 128;
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_25d"));
  ASSERT_TRUE(target);

  // Perspective projection (fov ~53 deg -> f = 2.0, aspect = 1.0, near = 0.1, far = 100).
  const float f = 2.0f, zn = 0.1f, zf = 100.f;
  const float proj[16] = {
      f,   0.f, 0.f,                      0.f,
      0.f, f,   0.f,                      0.f,
      0.f, 0.f, zf / (zn - zf),          -1.f,
      0.f, 0.f, (zf * zn) / (zn - zf),    0.f,
  };
  // Model: rotate +45 deg around Y (x > 0 moves closer to camera, x < 0 moves farther),
  // then translate to z = -3.0.
  const float a = 0.78539816f;
  const float c = std::cos(a), s = std::sin(a);
  const float model[16] = {
      c,   0.f, -s,  0.f,
      0.f, 1.f, 0.f, 0.f,
      s,   0.f,  c,  0.f,
      0.f, 0.f, -3.f, 1.f,
  };

  DawnLayerQuad quad{};
  mul_mat4(proj, model, quad.mvp);
  quad.halfSize[0] = 1.f;
  quad.halfSize[1] = 1.f;
  quad.tint[0] = 0.2f; quad.tint[1] = 0.7f;
  quad.tint[2] = 0.9f; quad.tint[3] = 1.f;

  DawnComposePass pass{};
  pass.target = target.get();
  pass.width = W;
  pass.height = H;
  pass.clear = true;
  pass.layers = &quad;
  pass.layerCount = 1;

  const uint64_t errs_before = runtime_error_count();
  DawnCompositor comp;
  ASSERT_TRUE(comp.compose(*host, pass));
  host->wait_idle();
  EXPECT_EQ(runtime_error_count(), errs_before);

  std::vector<uint8_t> rgba(W * H * 4u, 0);
  ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));

  // Measure vertical painted height on the left (x = 44) vs right (x = 84) columns.
  auto col_height = [&](uint32_t x) {
    int count = 0;
    for (uint32_t y = 0; y < H; ++y) {
      if (rgba[((size_t)y * W + x) * 4u + 3] > 200) ++count;
    }
    return count;
  };
  const int left_h = col_height(44);
  const int right_h = col_height(84);
  // With R_y(+45deg): x = -1 has z_cam = -3 - (-sin45) = -3 + 0.707 = -2.293 (CLOSER -> taller),
  // x = +1 has z_cam = -3 - sin45 = -3.707 (FARTHER -> shorter).
  EXPECT_GT(left_h, 60);
  EXPECT_GT(right_h, 30);
  EXPECT_GT(left_h, right_h + 15);
  // Center is painted; top-right corner outside trapezoid is transparent.
  expect_rgba_near(rgba, W, W / 2, H / 2, 51, 179, 230, 255);
  expect_rgba_near(rgba, W, W - 2, 2, 0, 0, 0, 0);
}

TEST(DawnCompositor, GroupMatteAndAllMatteModes) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);

  constexpr uint32_t W = 64, H = 64;
  OwnedTexture matte(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_matte"));
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_matte_out"));
  ASSERT_TRUE(matte && target);

  // Two overlapping shapes forming a group matte:
  // Shape 0: left half (x in [-1, 0]) -> opaque dark gray (luma = 0.25, alpha = 1.0).
  // Shape 1: center strip (x in [-0.25, 0.5]) -> opaque white (luma = 1.0, alpha = 1.0)
  //          overlapping shape 0 on [-0.25, 0].
  // Right quarter (x in [0.5, 1]) remains transparent (luma = 0.0, alpha = 0.0).
  DawnLayerQuad sources[2]{};
  sources[0].halfSize[0] = 0.5f; sources[0].halfSize[1] = 1.f;
  sources[0].mvp[12] = -0.5f;  // x in [-1.0, 0.0]
  sources[0].tint[0] = 0.25f; sources[0].tint[1] = 0.25f;
  sources[0].tint[2] = 0.25f; sources[0].tint[3] = 1.f;

  sources[1].halfSize[0] = 0.375f; sources[1].halfSize[1] = 1.f;
  sources[1].mvp[12] = 0.125f;  // x in [-0.25, 0.5]
  sources[1].tint[0] = 1.f; sources[1].tint[1] = 1.f;
  sources[1].tint[2] = 1.f; sources[1].tint[3] = 1.f;

  DawnCompositor comp;
  ASSERT_TRUE(comp.render_matte(*host, matte.get(), W, H, sources, 2));

  // Sample points: x=10 (dark gray, a=1, luma=0.25), x=36 (white, a=1, luma=1), x=56 (empty, a=0, luma=0).
  auto run_mode = [&](DawnMatteMode mode, std::vector<uint8_t>& out) {
    DawnLayerQuad red{};
    red.matte = matte.get();
    red.matteMode = mode;
    red.tint[0] = 1.f; red.tint[1] = 0.f; red.tint[2] = 0.f; red.tint[3] = 1.f;
    DawnComposePass pass{};
    pass.target = target.get();
    pass.width = W;
    pass.height = H;
    pass.clear = true;
    pass.layers = &red;
    pass.layerCount = 1;
    ASSERT_TRUE(comp.compose(*host, pass));
    out.assign(W * H * 4u, 0);
    ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, out.data()));
  };

  std::vector<uint8_t> rgba;
  run_mode(DawnMatteMode::Alpha, rgba);
  expect_rgba_near(rgba, W, 10, 32, 255, 0, 0, 255);
  expect_rgba_near(rgba, W, 36, 32, 255, 0, 0, 255);
  expect_rgba_near(rgba, W, 56, 32, 0, 0, 0, 0);

  run_mode(DawnMatteMode::AlphaInv, rgba);
  expect_rgba_near(rgba, W, 10, 32, 0, 0, 0, 0);
  expect_rgba_near(rgba, W, 36, 32, 0, 0, 0, 0);
  expect_rgba_near(rgba, W, 56, 32, 255, 0, 0, 255);

  run_mode(DawnMatteMode::Luma, rgba);
  expect_rgba_near(rgba, W, 10, 32, 64, 0, 0, 64);
  expect_rgba_near(rgba, W, 36, 32, 255, 0, 0, 255);
  expect_rgba_near(rgba, W, 56, 32, 0, 0, 0, 0);

  run_mode(DawnMatteMode::LumaInv, rgba);
  expect_rgba_near(rgba, W, 10, 32, 191, 0, 0, 191);
  expect_rgba_near(rgba, W, 36, 32, 0, 0, 0, 0);
  expect_rgba_near(rgba, W, 56, 32, 255, 0, 0, 255);
}

TEST(DawnCompositor, AdvancedBlendModesMatchExactRgba) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);

  constexpr uint32_t W = 32, H = 32;
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_blend"));
  ASSERT_TRUE(target);

  DawnCompositor comp;
  auto test_blend = [&](DawnBlendMode mode, const float d[4], const float s[4],
                        uint8_t er, uint8_t eg, uint8_t eb, uint8_t ea) {
    DawnLayerQuad layers[2]{};
    std::memcpy(layers[0].tint, d, sizeof(layers[0].tint));
    std::memcpy(layers[1].tint, s, sizeof(layers[1].tint));
    layers[1].blend = mode;

    DawnComposePass pass{};
    pass.target = target.get();
    pass.width = W;
    pass.height = H;
    pass.clear = true;
    pass.layers = layers;
    pass.layerCount = 2;
    ASSERT_TRUE(comp.compose(*host, pass));

    std::vector<uint8_t> rgba(W * H * 4u, 0);
    ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));
    expect_rgba_near(rgba, W, W / 2, H / 2, er, eg, eb, ea, 2);
  };

  const float dst[4] = {0.8f, 0.4f, 0.2f, 1.0f};
  const float src[4] = {0.5f, 0.5f, 0.75f, 1.0f};
  test_blend(DawnBlendMode::Multiply, dst, src, 102, 51, 38, 255);
  test_blend(DawnBlendMode::Screen, dst, src, 230, 179, 204, 255);
  test_blend(DawnBlendMode::Add, dst, src, 255, 230, 242, 255);
  test_blend(DawnBlendMode::Difference, dst, src, 77, 26, 140, 255);

  // Premultiplied Porter-Duff Multiply over semi-transparent backdrop:
  // D=(0.4,0.2,0.1,0.5), S=(0.25,0.5,0.0,0.5) -> out=(0.425,0.45,0.05,0.75).
  const float dst50[4] = {0.4f, 0.2f, 0.1f, 0.5f};
  const float src50[4] = {0.25f, 0.5f, 0.0f, 0.5f};
  test_blend(DawnBlendMode::Multiply, dst50, src50, 108, 115, 13, 191);
}

TEST(DawnCompositor, TransparentClearVsOpaqueBackgroundColor) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);

  constexpr uint32_t W = 32, H = 32;
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_clear"));
  ASSERT_TRUE(target);

  DawnLayerQuad center{};
  center.halfSize[0] = 0.5f;
  center.halfSize[1] = 0.5f;
  center.tint[0] = 0.5f; center.tint[1] = 0.f;
  center.tint[2] = 0.f; center.tint[3] = 0.5f;  // 50% premul red

  DawnCompositor comp;
  std::vector<uint8_t> rgba(W * H * 4u, 0);

  // Case 1: Transparent clear {0, 0, 0, 0}.
  DawnComposePass pass{};
  pass.target = target.get();
  pass.width = W;
  pass.height = H;
  pass.clear = true;
  pass.layers = &center;
  pass.layerCount = 1;
  ASSERT_TRUE(comp.compose(*host, pass));
  ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));
  expect_rgba_near(rgba, W, 2, 2, 0, 0, 0, 0);
  expect_rgba_near(rgba, W, 16, 16, 128, 0, 0, 128);

  // Case 2: Opaque background clear {0.2, 0.4, 0.6, 1.0}.
  pass.clearColor[0] = 0.2f; pass.clearColor[1] = 0.4f;
  pass.clearColor[2] = 0.6f; pass.clearColor[3] = 1.0f;
  ASSERT_TRUE(comp.compose(*host, pass));
  ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));
  expect_rgba_near(rgba, W, 2, 2, 51, 102, 153, 255);
  // Center: 0.5 red over (0.2, 0.4, 0.6, 1.0) -> (0.6, 0.2, 0.3, 1.0).
  expect_rgba_near(rgba, W, 16, 16, 153, 51, 77, 255);
}

TEST(DawnCompositor, Nv12VideoPlanesConvertToRgb) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);

  constexpr uint32_t W = 16, H = 16;
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_nv12"));
  ASSERT_TRUE(target);

  auto upload_plane = [&](uint32_t pw, uint32_t ph, WGPUTextureFormat fmt,
                          uint32_t bpp, const uint8_t* data, const char* lbl) {
    WGPUTexture tex = host->create_texture(
        pw, ph, fmt, WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst,
        lbl);
    if (!tex) return tex;
    WGPUTexelCopyTextureInfo dst{};
    dst.texture = tex;
    WGPUTexelCopyBufferLayout layout{};
    layout.bytesPerRow = pw * bpp;
    layout.rowsPerImage = ph;
    const WGPUExtent3D ext{pw, ph, 1};
    wgpuQueueWriteTexture(host->queue(), &dst, data, (size_t)pw * ph * bpp,
                          &layout, &ext);
    return tex;
  };

  // BT.709 limited-range NV12 quadrants: TL=Red, TR=Green, BL=Blue, BR=White.
  const uint8_t y_plane[16] = {
      63,  63,  173, 173,
      63,  63,  173, 173,
      32,  32,  235, 235,
      32,  32,  235, 235,
  };
  const uint8_t uv_plane[8] = {
      102, 240,  42,  26,
      240, 118, 128, 128,
  };
  OwnedTexture y_tex(
      host.get(),
      upload_plane(4, 4, WGPUTextureFormat_R8Unorm, 1, y_plane, "nv12_y"));
  OwnedTexture uv_tex(
      host.get(),
      upload_plane(2, 2, WGPUTextureFormat_RG8Unorm, 2, uv_plane, "nv12_uv"));
  ASSERT_TRUE(y_tex && uv_tex);

  // Column-major BT.709 limited-range YCbCr -> RGB matrix (matches video_layer.cpp).
  const float kr = 0.2126f, kb = 0.0722f, kg = 1.f - kr - kb;
  const float red = 2.f * (1.f - kr), blue = 2.f * (1.f - kb);
  const float gy = 255.f / 219.f, gc = 255.f / 224.f;
  const float by = -16.f / 219.f, bc = -128.f / 224.f;
  const float bb[3] = {0.f, -blue * kb / kg, blue};
  const float br[3] = {red, -red * kr / kg, 0.f};

  DawnLayerQuad quad{};
  quad.color = y_tex.get();
  quad.chroma = uv_tex.get();
  quad.nv12 = true;
  quad.linearFilter = false;
  const float rule[16] = {
      gy,        gy,        gy,        0.f,
      gc * bb[0], gc * bb[1], gc * bb[2], 0.f,
      gc * br[0], gc * br[1], gc * br[2], 0.f,
      by + bc * (bb[0] + br[0]),
      by + bc * (bb[1] + br[1]),
      by + bc * (bb[2] + br[2]),
      1.f,
  };
  std::memcpy(quad.filmRule, rule, sizeof(rule));

  DawnComposePass pass{};
  pass.target = target.get();
  pass.width = W;
  pass.height = H;
  pass.clear = true;
  pass.layers = &quad;
  pass.layerCount = 1;

  DawnCompositor comp;
  ASSERT_TRUE(comp.compose(*host, pass));

  std::vector<uint8_t> rgba(W * H * 4u, 0);
  ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));
  expect_rgba_near(rgba, W, 4, 4, 255, 0, 0, 255, 3);
  expect_rgba_near(rgba, W, 12, 4, 0, 255, 0, 255, 3);
  expect_rgba_near(rgba, W, 4, 12, 0, 0, 255, 255, 3);
  expect_rgba_near(rgba, W, 12, 12, 255, 255, 255, 255, 3);
}

TEST(DawnCompositor, ChromaKeyRemovesGreenScreenAndPreservesForeground) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);

  constexpr uint32_t W = 16, H = 16;
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_ckey"));
  ASSERT_TRUE(target);

  uint8_t src[4 * 4 * 4]{};
  for (uint32_t y = 0; y < 4; ++y) {
    for (uint32_t x = 0; x < 4; ++x) {
      uint8_t* p = &src[(y * 4u + x) * 4u];
      if (x < 2) {
        p[0] = 0; p[1] = 255; p[2] = 0; p[3] = 255;
      } else {
        p[0] = 255; p[1] = 0; p[2] = 0; p[3] = 255;
      }
    }
  }
  OwnedTexture tex(host.get(), upload_rgba8(*host, 4, 4, src));
  ASSERT_TRUE(tex);

  DawnLayerQuad quad{};
  quad.color = tex.get();
  quad.linearFilter = false;
  quad.chromaKey[0] = 0.f; quad.chromaKey[1] = 1.f;
  quad.chromaKey[2] = 0.f; quad.chromaKey[3] = 0.12f;
  quad.keySoft[0] = 0.3f; quad.keySoft[1] = 0.9f;

  DawnComposePass pass{};
  pass.target = target.get();
  pass.width = W;
  pass.height = H;
  pass.clear = true;
  pass.layers = &quad;
  pass.layerCount = 1;

  DawnCompositor comp;
  ASSERT_TRUE(comp.compose(*host, pass));

  std::vector<uint8_t> rgba(W * H * 4u, 0);
  ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));
  for (uint32_t y = 0; y < H; ++y) {
    const uint8_t* left = &rgba[((size_t)y * W + 4u) * 4u];
    EXPECT_LE(left[3], 2) << "left alpha at y=" << y;
    const uint8_t* right = &rgba[((size_t)y * W + 12u) * 4u];
    EXPECT_GE(right[0], 245) << "right R at y=" << y;
    EXPECT_LE(right[1], 10) << "right G at y=" << y;
    EXPECT_LE(right[2], 10) << "right B at y=" << y;
    EXPECT_GE(right[3], 250) << "right A at y=" << y;
  }
}

TEST(DawnCompositor, LinearInputConvertsPremulLinearToSrgb) {
  auto host = DawnHost::create();
  ASSERT_NE(host, nullptr);

  constexpr uint32_t W = 16, H = 16;
  OwnedTexture target(host.get(), host->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm, kTargetUsage, "comp_linear_in"));
  ASSERT_TRUE(target);

  // 4x4 RGBA16Float filled with linear (0.214, 0.214, 0.214, 1.0) -> ~sRGB 0.5 (128/255).
  constexpr uint16_t kHalf0214 = 0x32D9;  // 0.2139892578125
  constexpr uint16_t kHalf1000 = 0x3C00;  // 1.0
  uint16_t src[4 * 4 * 4];
  for (size_t i = 0; i < 16; ++i) {
    src[i * 4 + 0] = kHalf0214;
    src[i * 4 + 1] = kHalf0214;
    src[i * 4 + 2] = kHalf0214;
    src[i * 4 + 3] = kHalf1000;
  }
  WGPUTexture rawTex = host->create_texture(
      4, 4, WGPUTextureFormat_RGBA16Float,
      WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst, "lin_src");
  ASSERT_NE(rawTex, nullptr);
  WGPUTexelCopyTextureInfo dst{};
  dst.texture = rawTex;
  WGPUTexelCopyBufferLayout layout{};
  layout.bytesPerRow = 4u * 8u;
  layout.rowsPerImage = 4u;
  const WGPUExtent3D ext{4, 4, 1};
  wgpuQueueWriteTexture(host->queue(), &dst, src, sizeof(src), &layout, &ext);
  OwnedTexture tex(host.get(), rawTex);

  DawnLayerQuad quad{};
  quad.color = tex.get();
  quad.linearFilter = false;
  quad.linearInput = true;

  DawnComposePass pass{};
  pass.target = target.get();
  pass.width = W;
  pass.height = H;
  pass.clear = true;
  pass.layers = &quad;
  pass.layerCount = 1;

  DawnCompositor comp;
  ASSERT_TRUE(comp.compose(*host, pass));

  std::vector<uint8_t> rgba(W * H * 4u, 0);
  ASSERT_TRUE(host->readback_rgba8(target.get(), W, H, rgba.data()));
  const uint8_t* p = &rgba[((size_t)(H / 2) * W + (W / 2)) * 4u];
  EXPECT_GE(p[0], 124);
  EXPECT_LE(p[0], 132);
  EXPECT_GE(p[1], 124);
  EXPECT_LE(p[1], 132);
  EXPECT_GE(p[2], 124);
  EXPECT_LE(p[2], 132);
  EXPECT_GE(p[3], 253);
}

}  // namespace
}  // namespace motolii
