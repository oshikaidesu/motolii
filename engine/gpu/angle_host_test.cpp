// Verifies genuine Google ANGLE (Metal GLES 2.0/3.0) zero-copy IOSurface
// bridge straight into Google Dawn (DawnHost + DawnPass) with zero GLSL->WGSL
// translation.
#include "gpu/angle_host.h"

#include <gtest/gtest.h>
#include <webgpu/webgpu.h>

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

namespace motolii {
namespace {

#if defined(__APPLE__)
TEST(AngleHost, NativeWebGl1GlslZeroCopyIntoDawnPass) {
  std::string err;
  auto dawn = DawnHost::create(&err);
  ASSERT_NE(dawn, nullptr) << err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;

  constexpr uint32_t W = 32;
  constexpr uint32_t H = 32;
  auto shared = angle->create_shared_surface(*dawn, W, H, &err);
  ASSERT_NE(shared, nullptr) << err;
  EXPECT_NE(shared->dawn_texture(), nullptr);

  // Raw WebGL1 / Shadertoy GLSL ES 1.00 — zero AST/SPIR-V/Tint translation,
  // including uninitialized loop variable semantics handled natively by ANGLE.
  const char* glsl_es100 = R"(
precision highp float;
uniform vec3 iResolution;
uniform float iTime;
uniform float uGain;

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
  vec2 uv = fragCoord / iResolution.xy;
  float sum = 0.0;
  for (float i; i < 4.0; i += 1.0) {
    sum += 0.25;
  }
  fragColor = vec4(uv.x * sum * uGain, 0.5, 0.0, 1.0);
}

void main() {
  mainImage(gl_FragColor, gl_FragCoord.xy);
}
)";
  auto prog = angle->compile_fragment(glsl_es100, &err);
  ASSERT_NE(prog, nullptr) << err;

  // Verify standard OpenGL reflection without glslang AST parsing.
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

  ASSERT_TRUE(angle->draw(*prog, *shared, {u_res, u_gain}));

  // Now read the exact same IOSurface zero-copy in a pure Dawn WGSL pass that
  // adds blue = 0.75 on top of ANGLE's rendered pixels.
  const char* wgsl_post = R"(
@group(0) @binding(0) var src_tex: texture_2d<f32>;
@group(0) @binding(1) var src_smp: sampler;
@fragment fn main(@builtin(position) pos: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let c = textureSampleLevel(src_tex, src_smp, uv, 0.0);
  return vec4f(c.r, c.g, 0.75, 1.0);
}
)";
  auto dawn_pass = DawnPass::create(*dawn, "angle_to_dawn_post", wgsl_post,
                                    WGPUTextureFormat_RGBA8Unorm, 1, 0,
                                    DawnBlend::Replace, &err);
  ASSERT_NE(dawn_pass, nullptr) << err;

  WGPUTexture final_tex = dawn->create_texture(
      W, H, WGPUTextureFormat_RGBA8Unorm,
      WGPUTextureUsage_RenderAttachment | WGPUTextureUsage_CopySrc);
  ASSERT_NE(final_tex, nullptr);

  ASSERT_TRUE(shared->begin_dawn_read());
  WGPUTexture inputs[1] = {shared->dawn_texture()};
  ASSERT_TRUE(dawn_pass->draw(*dawn, inputs, 1, final_tex));
  dawn->wait_idle();
  shared->end_dawn_read();

  std::vector<uint8_t> rgba(W * H * 4, 0);
  ASSERT_TRUE(dawn->readback_rgba8(final_tex, W, H, rgba.data()));

  // Right side (uv.x ~ 0.95): R ~ 240, G ~ 128 (from ANGLE), B ~ 191 (from Dawn).
  const uint8_t* right_px = &rgba[(H / 2 * W + (W - 2)) * 4];
  EXPECT_GT(right_px[0], 220);
  EXPECT_NEAR(right_px[1], 128, 6);
  EXPECT_NEAR(right_px[2], 191, 6);
  EXPECT_EQ(right_px[3], 255);

  // Left side (uv.x ~ 0.05): R < 30, G ~ 128, B ~ 191.
  const uint8_t* left_px = &rgba[(H / 2 * W + 1) * 4];
  EXPECT_LT(left_px[0], 30);
  EXPECT_NEAR(left_px[1], 128, 6);
  EXPECT_NEAR(left_px[2], 191, 6);

  wgpuTextureRelease(final_tex);
}

TEST(AngleHost, NativeWebGl2GlslEs300RunsUnmodified) {
  std::string err;
  auto dawn = DawnHost::create(&err);
  ASSERT_NE(dawn, nullptr) << err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;

  auto shared = angle->create_shared_surface(*dawn, 16, 16, &err);
  ASSERT_NE(shared, nullptr) << err;

  const char* glsl_es300 = R"(#version 300 es
precision highp float;
in vec2 v_uv;
out vec4 fragColor;
void main() {
  fragColor = vec4(0.2, 0.8, 0.4, 1.0);
}
)";
  auto prog = angle->compile_fragment(glsl_es300, &err);
  ASSERT_NE(prog, nullptr) << err;
  ASSERT_TRUE(angle->draw(*prog, *shared));

  ASSERT_TRUE(shared->begin_dawn_read());
  std::vector<uint8_t> rgba(16 * 16 * 4, 0);
  ASSERT_TRUE(dawn->readback_rgba8(shared->dawn_texture(), 16, 16, rgba.data()));
  shared->end_dawn_read();

  const uint8_t* px = &rgba[(8 * 16 + 8) * 4];
  EXPECT_NEAR(px[0], 51, 4);
  EXPECT_NEAR(px[1], 204, 4);
  EXPECT_NEAR(px[2], 102, 4);
  EXPECT_EQ(px[3], 255);
}

TEST(AngleHost, CompilesRealShelfIsfCorpusWithoutTranslation) {
  std::string err;
  auto angle = AngleHost::create(&err);
  ASSERT_NE(angle, nullptr) << err;

  // Locate shelves/effects relative to repo root.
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
  std::vector<std::string> sample_errors;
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
    const std::string raw_fs = ss.str();
    AnglePreparedGlsl prep;
    std::string perr;
    if (!angle_prepare_glsl(raw_fs, prep, &perr, /*prefer_es300=*/true, raw_vs)) {
      ++failed;
      if (sample_errors.size() < 25)
        sample_errors.push_back(entry.path().filename().string() + " [prep]: " +
                                perr);
      continue;
    }
    const char* vs_cstr =
        prep.vertex_source.empty() ? nullptr : prep.vertex_source.c_str();
    auto prog = angle->compile_program(vs_cstr, prep.source.c_str(), &perr);
    if (!prog && prep.is_es300) {
      AnglePreparedGlsl prep100;
      if (angle_prepare_glsl(raw_fs, prep100, nullptr, /*prefer_es300=*/false,
                             raw_vs)) {
        std::string err100;
        const char* vs100 = prep100.vertex_source.empty()
                                ? nullptr
                                : prep100.vertex_source.c_str();
        prog = angle->compile_program(vs100, prep100.source.c_str(), &err100);
        // Keep the ES 3.00 error when ES 1.00 also fails, since ES 3.00 is primary.
      }
    }
    if (!prog) {
      ++failed;
      if (sample_errors.size() < 25) {
        std::string first_line = perr.substr(0, perr.find('\n'));
        sample_errors.push_back(entry.path().filename().string() + ": " +
                                first_line);
      }
    } else {
      ++passed;
    }
  }
  std::printf("[ANGLE ISF Corpus] passed=%d / total=%d (failed=%d, with_vs=%d)\n",
              passed, total, failed, with_vs);
  for (const auto& e : sample_errors) std::printf("  FAIL: %s\n", e.c_str());
  EXPECT_GE(passed, 405);
}
#endif

}  // namespace
}  // namespace motolii
