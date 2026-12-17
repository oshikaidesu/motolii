// Unit tests for pointwise WGSL shader analysis, zero-alpha preservation,
// dead-time detection, and pre-resolved uniform field classification.
#include <gtest/gtest.h>

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <string>

#include "community/isf/isf.h"
#include "community/isf/wgsl_frontend.h"
#include "shelf/shelf_folders.h"
#include "shelf/wgsl_attributes.h"
#include "stage/effects/screen_fx.h"
#include "stage/effects/screen_pool.h"

namespace motolii {
namespace {

std::string effect_path(const std::string& rel) {
  for (const auto& dir : doc_folders("effects")) {
    const auto full = dir / rel;
    if (std::filesystem::exists(full)) return full.generic_string();
  }
  return "";
}

ScreenFx analyze_effect(const std::string& rel) {
  ScreenFx fx;
  fx.file = effect_path(rel);
  EXPECT_FALSE(fx.file.empty()) << "missing shelf effect: " << rel;
  std::string code;
  EXPECT_TRUE(screen_read(fx, code)) << fx.trouble;
  screen_analyze_pointwise(fx, code);
  return fx;
}

TEST(ScreenFuse, ClassifiesPointwiseZeroAlphaColorShaders) {
  for (const char* rel : {
           "color/am_brightnesscontrast.wgsl",
           "color/am_exposure.wgsl",
           "color/am_huesaturation.wgsl",
           "color/am_colorbalance.wgsl",
           "color/am_temperature.wgsl",
           "color/am_levels.wgsl",
       }) {
    const ScreenFx fx = analyze_effect(rel);
    EXPECT_TRUE(fx.pointwise) << rel;
    EXPECT_TRUE(fx.pointwiseSksl) << rel;
    EXPECT_TRUE(fx.preservesZeroAlpha) << rel;
    EXPECT_FALSE(fx.usesTime) << rel;
  }
}

TEST(ScreenFuse, RejectsAlphaInvertingAndMultiSampleShaders) {
  const ScreenFx inv = analyze_effect("color/am_invert.wgsl");
  EXPECT_TRUE(inv.pointwise);
  EXPECT_FALSE(inv.preservesZeroAlpha);

  const ScreenFx blur = analyze_effect("blur/am_directionalblur.wgsl");
  EXPECT_FALSE(blur.pointwise);
  EXPECT_FALSE(blur.preservesZeroAlpha);
  EXPECT_EQ(blur.spillKind, ScreenFx::SpillKind::ParamPx);
  EXPECT_GE(blur.spillField, 0);

  const ScreenFx denoise = analyze_effect("blur/am_denoise.wgsl");
  EXPECT_FALSE(denoise.pointwise);
  EXPECT_TRUE(denoise.preservesZeroAlpha);
  EXPECT_EQ(denoise.spillKind, ScreenFx::SpillKind::Zero);

  const ScreenFx tile = analyze_effect("move/am_tile.wgsl");
  EXPECT_EQ(tile.spillKind, ScreenFx::SpillKind::Unbounded);
}

TEST(ScreenFuse, DetectsTimeDependentVsStaticShaders) {
  const ScreenFx grain = analyze_effect("generate/am_filmgrain.wgsl");
  EXPECT_TRUE(grain.pointwise);
  EXPECT_TRUE(grain.usesTime);

  const ScreenFx bc = analyze_effect("color/am_brightnesscontrast.wgsl");
  EXPECT_TRUE(bc.pointwise);
  EXPECT_FALSE(bc.usesTime);

  // Native ANGLE ISF shaders validate directly without WGSL translation.
  const std::string glowPath = effect_path("blur/Glow (Sashimono).fs");
  EXPECT_EQ(isf_file(glowPath), glowPath) << isf_trouble(glowPath);
  const std::string gblurPath = effect_path("blur/Multi Pass Gaussian Blur.fs");
  EXPECT_EQ(isf_file(gblurPath), gblurPath) << isf_trouble(gblurPath);
  EXPECT_NE(isf_tags(gblurPath).find("multipass"), std::string::npos);
}

TEST(ScreenFuse, AuthorDirectivesAndModernShelfShadersWork) {
  const std::string kawasePath = effect_path("blur/Dual Kawase Blur.fs");
  EXPECT_EQ(isf_file(kawasePath), kawasePath) << isf_trouble(kawasePath);
  EXPECT_NE(isf_tags(kawasePath).find("multipass"), std::string::npos);

  const std::string bloomPath = effect_path("blur/Physical Bloom.fs");
  EXPECT_EQ(isf_file(bloomPath), bloomPath) << isf_trouble(bloomPath);
  EXPECT_NE(isf_tags(bloomPath).find("multipass"), std::string::npos);

  const ScreenFx al = analyze_effect("stylize/AudioLink Pulse.wgsl");
  EXPECT_EQ(al.spillKind, ScreenFx::SpillKind::Zero);
  EXPECT_GE(al.bypassField, 0);
  ASSERT_EQ(al.sounds.size(), 1u);
  EXPECT_TRUE(al.sounds[0].audioLink);

  // Single-line `// --feedback[:N]` WGSL directive builds a persistent RGBA16F
  // ping-pong target, disables pointwise fusion, and wraps both input & prev
  // texture reads through `frameRect` so padded layers stay aligned.
  {
    ScreenFx fb;
    fb.file = effect_path("stylize/Feedback Echo.wgsl");
    ASSERT_FALSE(fb.file.empty());
    std::string fbCode;
    ASSERT_TRUE(screen_read(fb, fbCode)) << fb.trouble;
    screen_analyze_pointwise(fb, fbCode);
    ASSERT_EQ(fb.targets.size(), 1u);
    EXPECT_EQ(fb.targets[0].name, "prev");
    EXPECT_TRUE(fb.targets[0].persistent);
    EXPECT_TRUE(fb.targets[0].fine);
    ASSERT_EQ(fb.passes.size(), 1u);
    EXPECT_EQ(fb.passes[0], 0);
    EXPECT_EQ(fb.feedbackWindow, 60);
    EXPECT_FALSE(fb.pointwise);
    EXPECT_GE(fb.bypassField, 0);
    EXPECT_NE(fbCode.find("frame_level(image,"), std::string::npos);
    EXPECT_NE(fbCode.find("frame_level(prev,"), std::string::npos);
  }

  // Stateful ping-pong @compute vertex deformers reflect spec-aligned vec2/vec4
  // uniforms (audio, grid, center) cleanly via Tint.
  for (const char* rel : {
           "geometry/cloth_wind_points.wgsl",
           "geometry/water_ripple_points.wgsl",
       }) {
    const std::string path = effect_path(rel);
    ASSERT_FALSE(path.empty()) << rel;
    std::ifstream in(path);
    const std::string raw((std::istreambuf_iterator<char>(in)),
                          std::istreambuf_iterator<char>());
    const std::string stripped = wgsl_strip_ui_attributes(raw);
    std::vector<ScreenUniformField> fields;
    uint32_t bytes = 0;
    ASSERT_TRUE(screen_reflect_uniform(stripped, fields, bytes)) << rel;
    EXPECT_GT(bytes, 0u) << rel;
    bool hasAudio = false, hasGrid = false;
    for (const auto& f : fields) {
      if (f.name == "audio") {
        hasAudio = true;
        EXPECT_EQ(f.count, 4u) << rel;
        EXPECT_EQ(f.offset % 16u, 0u) << rel;
      } else if (f.name == "grid") {
        hasGrid = true;
        EXPECT_EQ(f.count, 2u) << rel;
        EXPECT_EQ(f.offset % 8u, 0u) << rel;
      }
    }
    EXPECT_TRUE(hasAudio) << rel;
    EXPECT_TRUE(hasGrid) << rel;
  }

  // Plain user-written WGSL (rewritten by screen_framed) fuses automatically
  // and detects zero-alpha preservation without any special directives.
  {
    ScreenFx custom;
    custom.textureCount = 1;
    const std::string framedUserWgsl =
        "struct Knobs { frameRect: vec4f, gain: f32, };\n"
        "@group(0) @binding(0) var image: texture_2d<f32>;\n"
        "@group(0) @binding(1) var near: sampler;\n"
        "@group(0) @binding(2) var<uniform> k: Knobs;\n"
        "fn frame_level(t: texture_2d<f32>, s: sampler, c: vec2f, l: f32) -> "
        "vec4f { return textureSampleLevel(t, s, c * k.frameRect.zw + "
        "k.frameRect.xy, l); }\n"
        "fn frame_sample(t: texture_2d<f32>, s: sampler, c: vec2f) -> vec4f { "
        "return textureSample(t, s, c * k.frameRect.zw + k.frameRect.xy); }\n"
        "@fragment fn main(@builtin(position) frag_on: vec4f, @location(0) "
        "uv_on: vec2f) -> @location(0) vec4f {\n"
        "  let uv = (uv_on - k.frameRect.xy) / k.frameRect.zw;\n"
        "  let c = frame_sample(image, near, uv);\n"
        "  if (c.a <= 0.0) { return vec4f(0.0); }\n"
        "  return vec4f(clamp(c.rgb * k.gain, vec3f(0.0), vec3f(1.0)) * c.a, "
        "c.a);\n"
        "}\n";
    screen_analyze_pointwise(custom, framedUserWgsl);
    EXPECT_TRUE(custom.pointwise);
    EXPECT_FALSE(custom.pointwiseSksl);
    EXPECT_TRUE(custom.preservesZeroAlpha);
    EXPECT_EQ(custom.spillKind, ScreenFx::SpillKind::Zero);
  }
}

TEST(ScreenFuse, NativeIsfMetadataAndTagsClassifyGeneratorsAndTransitions) {
  EXPECT_NE(isf_tags(effect_path("generate/Noise.fs")).find("generator"),
            std::string::npos);
  EXPECT_NE(isf_tags(effect_path("color/Linear Gradient.fs")).find("generator"),
            std::string::npos);
  EXPECT_NE(isf_tags(effect_path("color/Checkerboard.fs")).find("generator"),
            std::string::npos);
  EXPECT_NE(isf_tags(effect_path("transition/CrossZoom.fs")).find("transition"),
            std::string::npos);
  EXPECT_EQ(isf_tags(effect_path("color/Exposure Adjust.fs")).find("generator"),
            std::string::npos);
  EXPECT_FALSE(analyze_effect("blur/am_directionalblur.wgsl").fillsAlpha);
}

TEST(ScreenFuse, StepCompositeDefaultsToInactiveUnlessAutoSelfOrEdited) {
  StepComposite c;
  EXPECT_FALSE(c.active(/*autoSelf=*/false));
  EXPECT_TRUE(c.active(/*autoSelf=*/true));
  EXPECT_EQ(c.resolvedMask(/*autoSelf=*/true), StepComposite::MaskSelf);
  EXPECT_EQ(c.resolvedMask(/*autoSelf=*/false), StepComposite::MaskNone);

  c.maskAuto = false;
  c.maskMode = StepComposite::MaskNone;
  EXPECT_FALSE(c.active(/*autoSelf=*/true));

  c.outputMode = StepComposite::OutputLumaMask;
  EXPECT_TRUE(c.active(/*autoSelf=*/false));
}

TEST(ScreenFuse, TintFusedNodeOutputParsesCleanly) {
  ScreenFx a = analyze_effect("color/am_brightnesscontrast.wgsl");
  ScreenFx b = analyze_effect("color/am_exposure.wgsl");
  std::string codeA, codeB;
  ASSERT_TRUE(screen_read(a, codeA));
  ASSERT_TRUE(screen_read(b, codeB));
  std::string bodyA, structA, bodyB, structB;
  ASSERT_TRUE(wgsl_emit_fused_node(codeA, 0, a.pointwiseSksl, a.sampleExpr,
                                   a.uniformVar, a.uniformStruct, a.bytes,
                                   bodyA, structA));
  ASSERT_TRUE(wgsl_emit_fused_node(codeB, 1, b.pointwiseSksl, b.sampleExpr,
                                   b.uniformVar, b.uniformStruct, b.bytes,
                                   bodyB, structB));
  const std::string fused =
      "@group(0) @binding(0) var _m_tex: texture_2d<f32>;\n"
      "@group(0) @binding(1) var _m_samp: sampler;\n"
      "var<private> _m_in: vec4<f32>;\n" +
      bodyA + "\n" + bodyB + "\nstruct _M_U {\n  @align(16) _n0: " + structA +
      ",\n  @align(16) _n1: " + structB +
      ",\n};\n@group(0) @binding(2) var<uniform> _m_u: _M_U;\n"
      "@fragment fn main(@builtin(position) _frag: vec4<f32>, @location(0) "
      "_uv: vec2<f32>) -> @location(0) vec4<f32> {\n"
      "  var _c = textureSampleLevel(_m_tex, _m_samp, _uv, 0.0);\n"
      "  _m_in = _c; _c = _n0_run(_frag, _uv);\n"
      "  _m_in = _c; _c = _n1_run(_frag, _uv);\n"
      "  return _c;\n}\n";
  WgslAnalysis fusedAnalysis;
  EXPECT_TRUE(wgsl_analyze_shader(fused, false, false, false, 0, {},
                                  fusedAnalysis))
      << "Tint rejected fused WGSL:\n"
      << fused;
  EXPECT_EQ(fusedAnalysis.sampleCalls, 1);
}

TEST(ScreenFuse, RawGlslFragFshShadertoyFilesValidateNativelyOnAngle) {
  EXPECT_TRUE(isf_is("a.fs"));
  EXPECT_TRUE(isf_is("a.glsl"));
  EXPECT_TRUE(isf_is("a.frag"));
  EXPECT_TRUE(isf_is("a.fsh"));
  EXPECT_TRUE(isf_is("A~2.GLSL"));
  EXPECT_FALSE(isf_is("a.wgsl"));

  const auto tmp = std::filesystem::temp_directory_path();
  const auto glslPath = tmp / "motolii_raw_shadertoy_test.glsl";
  const auto fragPath = tmp / "motolii_raw_shadertoy_ascii.frag";
  {
    std::ofstream(glslPath)
        << "void mainImage(out vec4 O, vec2 F) {\n"
        << "  vec2 uv = F / iResolution.xy;\n"
        << "  O = vec4(0.5 + 0.5 * cos(iTime + uv.xyx + vec3(0, 2, 4)), 1.0);\n"
        << "}\n";
    std::ofstream(fragPath)
        << "void mainImage(out vec4 fragColor, in vec2 fragCoord) {\n"
        << "  vec3 c = texture(iChannel0, fragCoord / iResolution.xy).rgb;\n"
        << "  int mask = 11512810;\n"
        << "  float bit = float((mask >> 3) & 1);\n"
        << "  fragColor = vec4(c * bit, 1.0);\n"
        << "}\n";
  }
  // Native Google ANGLE validation returns the original file path directly
  // without translating to WGSL or writing a disk cache.
  EXPECT_EQ(isf_file(glslPath.generic_string()), glslPath.generic_string())
      << isf_trouble(glslPath.generic_string());
  EXPECT_EQ(isf_file(fragPath.generic_string()), fragPath.generic_string())
      << isf_trouble(fragPath.generic_string());

  std::filesystem::remove(glslPath);
  std::filesystem::remove(fragPath);
}

}  // namespace
}  // namespace motolii
