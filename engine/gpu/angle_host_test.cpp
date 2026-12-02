// Verifies Chromium-style SharedImage + SharedFence (MTLSharedEvent) zero-copy,
// zero-CPU-stall interop between Google ANGLE (Metal GLES 2/3) and Google Dawn
// (DawnHost + DawnPass) with automatic origin handling and zero GLSL->WGSL
// translation.
#include "gpu/angle_host.h"

#include <gtest/gtest.h>
#include <webgpu/webgpu.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>

#include "gpu/angle_prelude.h"
#include "gpu/dawn_host.h"
#include "gpu/dawn_pass.h"
#include "gpu/shared_image.h"

namespace motolii {
namespace {

#if defined(__APPLE__)
TEST(AngleHost, NativeWebGl1GlslZeroCopyIntoDawnPass) {
  std::string err;
  auto dawn = DawnHost::create(&err);
  ASSERT_NE(dawn, nullptr) << err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;
  EXPECT_TRUE(angle->has_shared_event_sync());

  constexpr uint32_t W = 32;
  constexpr uint32_t H = 32;
  auto angle_img =
      SharedImage::create(*dawn, W, H, SharedImageFormat::BGRA8, &err);
  ASSERT_NE(angle_img, nullptr) << err;
  EXPECT_NE(angle_img->external_id(), 0u);
  auto final_img =
      SharedImage::create(*dawn, W, H, SharedImageFormat::BGRA8, &err);
  ASSERT_NE(final_img, nullptr) << err;

  // Raw WebGL1 / Shadertoy GLSL ES 1.00 — zero AST/SPIR-V/Tint translation.
  // R = uv.x (0 left -> 1 right), G = uv.y (0 bottom -> 1 top in OpenGL).
  const char* glsl_es100 = R"(
precision highp float;
uniform vec3 iResolution;
uniform float uGain;

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
  vec2 uv = fragCoord / iResolution.xy;
  float sum = 0.0;
  for (float i; i < 4.0; i += 1.0) {
    sum += 0.25;
  }
  fragColor = vec4(uv.x * sum * uGain, uv.y, 0.0, 1.0);
}

void main() {
  mainImage(gl_FragColor, gl_FragCoord.xy);
}
)";
  auto prog = angle->compile_fragment(glsl_es100, &err);
  ASSERT_NE(prog, nullptr) << err;

  bool saw_res = false, saw_gain = false;
  for (const auto& u : prog->uniforms()) {
    if (u.name == "iResolution") saw_res = true;
    if (u.name == "uGain") saw_gain = true;
  }
  EXPECT_TRUE(saw_res);
  EXPECT_TRUE(saw_gain);

  AngleUniformValue u_res;
  u_res.name = "iResolution";
  u_res.count = 3;
  u_res.f[0] = (float)W;
  u_res.f[1] = (float)H;
  u_res.f[2] = 1.0f;

  AngleUniformValue u_gain;
  u_gain.name = "uGain";
  u_gain.count = 1;
  u_gain.f[0] = 1.0f;

  // ANGLE draws into SharedImage and signals MTLSharedEvent (zero CPU stall).
  ASSERT_TRUE(angle->draw(*prog, *angle_img, {u_res, u_gain}));
  EXPECT_EQ(angle_img->origin(), SharedImageOrigin::BottomLeft);
  EXPECT_TRUE(angle_img->last_sync_used_shared_fence());

  // DawnPass::draw_shared imports MTLSharedEvent GPU-side and adapts
  // BottomLeft -> TopLeft in the vertex shader (zero flip-copy pass).
  const char* wgsl_post = R"(
@group(0) @binding(0) var src_tex: texture_2d<f32>;
@group(0) @binding(1) var src_smp: sampler;
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let c = textureSampleLevel(src_tex, src_smp, uv, 0.0);
  return vec4f(c.r, c.g, 0.75, 1.0);
}
)";
  auto dawn_pass = DawnPass::create(*dawn, "angle_to_dawn_post", wgsl_post,
                                    final_img->wgpu_format(), 1, 0,
                                    DawnBlend::Replace, &err);
  ASSERT_NE(dawn_pass, nullptr) << err;

  SharedImage* inputs[1] = {angle_img.get()};
  ASSERT_TRUE(dawn_pass->draw_shared(*dawn, inputs, 1, *final_img));
  EXPECT_EQ(final_img->origin(), SharedImageOrigin::TopLeft);
  EXPECT_TRUE(angle_img->last_sync_used_shared_fence());

  // readback_rgba8 returns R,G,B,A regardless of BGRA/RGBA backing format.
  std::vector<uint8_t> rgba(W * H * 4, 0);
  WGPUTexture t = final_img->begin_dawn(true);
  ASSERT_NE(t, nullptr);
  ASSERT_TRUE(dawn->readback_rgba8(t, W, H, rgba.data()));
  final_img->end_dawn();

  // Top-right pixel (Dawn row=1, col=W-2): R ~ 243, G (top) ~ 243, B ~ 191.
  const uint8_t* top_right = &rgba[(1 * W + (W - 2)) * 4];
  EXPECT_GT(top_right[0], 220);       // R (uv.x ~ 1 at right)
  EXPECT_GT(top_right[1], 220);       // G (OpenGL uv.y ~ 1 at top)
  EXPECT_NEAR(top_right[2], 191, 6);  // B (from Dawn)
  EXPECT_EQ(top_right[3], 255);       // A

  // Bottom-left pixel (Dawn row=H-2, col=1): R < 30, G (bottom) < 30, B ~ 191.
  const uint8_t* bot_left = &rgba[((H - 2) * W + 1) * 4];
  EXPECT_LT(bot_left[0], 30);        // R (uv.x ~ 0 at left)
  EXPECT_LT(bot_left[1], 30);        // G (OpenGL uv.y ~ 0 at bottom)
  EXPECT_NEAR(bot_left[2], 191, 6);  // B (from Dawn)
}

TEST(AngleHost, ZeroStallDawnToAngleToDawnWithSharedFence) {
  std::string err;
  auto dawn = DawnHost::create(&err);
  ASSERT_NE(dawn, nullptr) << err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;

  constexpr uint32_t W = 16, H = 16;
  auto img_a = SharedImage::create(*dawn, W, H, SharedImageFormat::BGRA8, &err);
  auto img_b = SharedImage::create(*dawn, W, H, SharedImageFormat::BGRA8, &err);
  auto img_c = SharedImage::create(*dawn, W, H, SharedImageFormat::BGRA8, &err);
  ASSERT_NE(img_a, nullptr) << err;
  ASSERT_NE(img_b, nullptr) << err;
  ASSERT_NE(img_c, nullptr) << err;

  // Stage 1: Dawn writes solid (R=0.25, G=0.5, B=0.0, A=1.0) into img_a.
  const char* wgsl_gen = R"(
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  return vec4f(0.25, 0.5, 0.0, 1.0);
}
)";
  auto gen_pass = DawnPass::create(*dawn, "dawn_gen", wgsl_gen,
                                   img_a->wgpu_format(), 0, 0,
                                   DawnBlend::Replace, &err);
  ASSERT_NE(gen_pass, nullptr) << err;
  ASSERT_TRUE(gen_pass->draw_shared(*dawn, nullptr, 0, *img_a));

  // Stage 2: ANGLE waits GPU-side on Dawn's MTLSharedEvent, doubles R, writes img_b.
  const char* glsl_filter = R"(#version 300 es
precision highp float;
in vec2 v_uv;
uniform sampler2D src;
out vec4 fragColor;
void main() {
  vec4 c = texture(src, v_uv);
  fragColor = vec4(c.r * 2.0, c.g, 0.75, 1.0);
}
)";
  auto gl_prog = angle->compile_fragment(glsl_filter, &err);
  ASSERT_NE(gl_prog, nullptr) << err;
  ASSERT_TRUE(angle->draw(*gl_prog, *img_b, {}, {{"src", img_a.get()}}));
  EXPECT_TRUE(img_a->last_sync_used_shared_fence());
  EXPECT_TRUE(img_b->last_sync_used_shared_fence());

  // Stage 3: Dawn waits GPU-side on ANGLE's MTLSharedEvent and copies img_b -> img_c.
  const char* wgsl_copy = R"(
@group(0) @binding(0) var src_tex: texture_2d<f32>;
@group(0) @binding(1) var src_smp: sampler;
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  return textureSampleLevel(src_tex, src_smp, uv, 0.0);
}
)";
  auto copy_pass = DawnPass::create(*dawn, "dawn_copy", wgsl_copy,
                                    img_c->wgpu_format(), 1, 0,
                                    DawnBlend::Replace, &err);
  ASSERT_NE(copy_pass, nullptr) << err;
  SharedImage* in_b[1] = {img_b.get()};
  ASSERT_TRUE(copy_pass->draw_shared(*dawn, in_b, 1, *img_c));
  EXPECT_TRUE(img_b->last_sync_used_shared_fence());

  std::vector<uint8_t> rgba(W * H * 4, 0);
  WGPUTexture t = img_c->begin_dawn(true);
  ASSERT_TRUE(dawn->readback_rgba8(t, W, H, rgba.data()));
  img_c->end_dawn();

  const uint8_t* px = &rgba[(8 * W + 8) * 4];
  EXPECT_NEAR(px[0], 128, 6);  // R = 0.25 * 2 = 0.50
  EXPECT_NEAR(px[1], 128, 6);  // G = 0.50
  EXPECT_NEAR(px[2], 191, 6);  // B = 0.75
  EXPECT_EQ(px[3], 255);
}

TEST(AngleHost, HdrRgba16fSharedImageAndPoolWorkZeroCopy) {
  std::string err;
  auto dawn = DawnHost::create(&err);
  ASSERT_NE(dawn, nullptr) << err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;

  SharedImagePool pool;
  SharedImage* hdr = pool.acquire(*dawn, 16, 16, SharedImageFormat::RGBA16F, 1);
  ASSERT_NE(hdr, nullptr);
  EXPECT_EQ(hdr->wgpu_format(), WGPUTextureFormat_RGBA16Float);
  SharedImage* out = pool.acquire(*dawn, 16, 16, SharedImageFormat::BGRA8, 1);
  ASSERT_NE(out, nullptr);

  // Write HDR value > 1.0 (R=2.0) in ANGLE, then divide by 4 in Dawn -> R=0.5.
  const char* glsl_hdr = R"(#version 300 es
precision highp float;
out vec4 fragColor;
void main() {
  fragColor = vec4(2.0, 0.4, 0.8, 1.0);
}
)";
  auto prog = angle->compile_fragment(glsl_hdr, &err);
  ASSERT_NE(prog, nullptr) << err;
  ASSERT_TRUE(angle->draw(*prog, *hdr));
  EXPECT_TRUE(hdr->last_sync_used_shared_fence());

  const char* wgsl_tonemap = R"(
@group(0) @binding(0) var src_tex: texture_2d<f32>;
@group(0) @binding(1) var src_smp: sampler;
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let c = textureSampleLevel(src_tex, src_smp, uv, 0.0);
  return vec4f(c.r * 0.25, c.g, c.b, 1.0);
}
)";
  auto pass = DawnPass::create(*dawn, "hdr_scale", wgsl_tonemap,
                               out->wgpu_format(), 1, 0, DawnBlend::Replace,
                               &err);
  ASSERT_NE(pass, nullptr) << err;
  SharedImage* ins[1] = {hdr};
  ASSERT_TRUE(pass->draw_shared(*dawn, ins, 1, *out));

  std::vector<uint8_t> rgba(16 * 16 * 4, 0);
  WGPUTexture t = out->begin_dawn(true);
  ASSERT_TRUE(dawn->readback_rgba8(t, 16, 16, rgba.data()));
  out->end_dawn();
  const uint8_t* px = &rgba[(8 * 16 + 8) * 4];
  // Proves R=2.0 survived unclamped across ANGLE -> IOSurface -> Dawn!
  EXPECT_NEAR(px[0], 128, 6);  // 2.0 * 0.25 = 0.50
  EXPECT_NEAR(px[1], 102, 6);  // 0.40
  EXPECT_NEAR(px[2], 204, 6);  // 0.80

  // Verify pool reuse and eviction.
  pool.release(hdr, 1);
  SharedImage* hdr2 = pool.acquire(*dawn, 16, 16, SharedImageFormat::RGBA16F, 2);
  EXPECT_EQ(hdr2, hdr);
  pool.release(hdr2, 2);
  pool.release(out, 2);
  EXPECT_EQ(pool.size(), 2u);
  pool.evict_unused(300, 180);
  EXPECT_EQ(pool.size(), 0u);
}

TEST(AngleHost, Bench1080pZeroStallAngleToDawn) {
  std::string err;
  auto dawn = DawnHost::create(&err);
  ASSERT_NE(dawn, nullptr) << err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;

  constexpr uint32_t W = 1920, H = 1080;
  auto gl_img = SharedImage::create(*dawn, W, H, SharedImageFormat::BGRA8, &err);
  auto out_img =
      SharedImage::create(*dawn, W, H, SharedImageFormat::BGRA8, &err);
  ASSERT_NE(gl_img, nullptr) << err;
  ASSERT_NE(out_img, nullptr) << err;

  const char* glsl = R"(#version 300 es
precision highp float;
in vec2 v_uv;
uniform float uTime;
out vec4 fragColor;
void main() {
  fragColor = vec4(v_uv.x, v_uv.y, fract(uTime), 1.0);
}
)";
  auto prog = angle->compile_fragment(glsl, &err);
  ASSERT_NE(prog, nullptr) << err;

  const char* wgsl = R"(
@group(0) @binding(0) var src_tex: texture_2d<f32>;
@group(0) @binding(1) var src_smp: sampler;
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  return textureSampleLevel(src_tex, src_smp, uv, 0.0);
}
)";
  auto pass = DawnPass::create(*dawn, "bench_blit", wgsl, out_img->wgpu_format(),
                               1, 0, DawnBlend::Replace, &err);
  ASSERT_NE(pass, nullptr) << err;

  AngleUniformValue ut;
  ut.name = "uTime";
  ut.count = 1;
  SharedImage* ins[1] = {gl_img.get()};

  // Warmup
  ut.f[0] = 0.0f;
  ASSERT_TRUE(angle->draw(*prog, *gl_img, {ut}));
  ASSERT_TRUE(pass->draw_shared(*dawn, ins, 1, *out_img));
  dawn->wait_idle();

  constexpr int kFrames = 30;
  const auto t0 = std::chrono::steady_clock::now();
  for (int i = 0; i < kFrames; ++i) {
    ut.f[0] = (float)i * 0.016f;
    ASSERT_TRUE(angle->draw(*prog, *gl_img, {ut}));
    ASSERT_TRUE(pass->draw_shared(*dawn, ins, 1, *out_img));
  }
  dawn->wait_idle();
  const auto t1 = std::chrono::steady_clock::now();
  const double ms =
      std::chrono::duration<double, std::milli>(t1 - t0).count() / kFrames;
  std::printf("[SharedImage 1080p ANGLE->MTLSharedEvent->Dawn] %.3f ms/frame (%.0f FPS)\n",
              ms, 1000.0 / ms);
  EXPECT_LT(ms, 16.0);
}

TEST(AngleHost, CompilesRealShelfIsfCorpusPureStandard) {
  std::string err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;

  std::filesystem::path effects_dir =
      std::filesystem::current_path() / "shelves" / "effects";
  if (!std::filesystem::exists(effects_dir)) {
    effects_dir =
        std::filesystem::current_path().parent_path() / "shelves" / "effects";
  }
  if (!std::filesystem::exists(effects_dir)) {
    effects_dir = "/Users/member_ottoto/motolii/shelves/effects";
  }
  ASSERT_TRUE(std::filesystem::exists(effects_dir));

  int total = 0, passed = 0, failed = 0, with_vs = 0;
  for (const auto& entry :
       std::filesystem::recursive_directory_iterator(effects_dir)) {
    if (!entry.is_regular_file() || entry.path().extension() != ".fs") continue;
    std::string raw_vs;
    auto vs_path = std::filesystem::path(entry.path()).replace_extension(".vs");
    if (std::filesystem::exists(vs_path)) {
      std::ifstream vin(vs_path);
      std::ostringstream vss;
      vss << vin.rdbuf();
      raw_vs = vss.str();
      ++with_vs;
    }
    ++total;
    std::ifstream in(entry.path());
    std::ostringstream ss;
    ss << in.rdbuf();
    AnglePreparedGlsl prep;
    std::string perr;
    if (!angle_prepare_glsl(ss.str(), prep, &perr, raw_vs)) {
      ++failed;
      continue;
    }
    const char* vs_cstr =
        prep.vertex_source.empty() ? nullptr : prep.vertex_source.c_str();
    auto prog = angle->compile_program(vs_cstr, prep.source.c_str(), &perr);
    if (!prog) {
      ++failed;
      std::string first_line = perr.substr(0, perr.find('\n'));
      std::printf("  FAIL: %s: %s\n", entry.path().string().c_str(),
                  first_line.c_str());
    } else {
      ++passed;
    }
  }
  std::printf(
      "[Pure Standard ISF Corpus (0 hacks, 0 retries)] passed=%d / total=%d (failed=%d, with_vs=%d)\n",
      passed, total, failed, with_vs);
  EXPECT_EQ(failed, 0);
  EXPECT_EQ(passed, total);
}
#endif

}  // namespace
}  // namespace motolii
