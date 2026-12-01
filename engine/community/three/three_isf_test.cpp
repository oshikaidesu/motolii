// Verifies the direct three.js -> ANGLE -> WGSL lane: chunk expansion,
// conditional preprocessing, reflection names, parameter comments, and ESSL 300.
#include "community/three/three_isf.h"

#include <gtest/gtest.h>

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>

namespace motolii {
namespace {

struct TempShader {
  std::filesystem::path path;
  TempShader(const std::string& name, const std::string& content) {
    path = std::filesystem::temp_directory_path() / ("motolii_test_" + name);
    std::ofstream out(path);
    out << content;
  }
  ~TempShader() {
    std::error_code ec;
    std::filesystem::remove(path, ec);
  }
};

std::string convert(const TempShader& sh, const std::string& output,
                    std::string* why = nullptr) {
  std::string trouble;
  const std::string wgsl = three_wgsl(sh.path.generic_string(), trouble);
  if (why) *why = trouble;
  if (!wgsl.empty() && std::getenv("MOTOLII_THREE_TEST_OUTPUT")) {
    const std::filesystem::path dir =
        std::filesystem::path("out") / "three_angle_probe" / "wgsl";
    std::filesystem::create_directories(dir);
    std::ofstream(dir / output) << wgsl;
  }
  return wgsl;
}

TEST(ThreeWgsl, IncludesConditionalsMultiDeclarationsAndHelpers) {
  TempShader sh("chunk_cond.js", R"(
export const TestShader = {
  defines: { USE_TINT: 0, GAIN_LEVEL: 2 },
  uniforms: {
    tDiffuse: { value: null },
    strength: { value: 0.5 },
    inactiveTint: { value: 0.9 },
    activeGain: { value: 1.25 }
  },
  fragmentShader: `
    #include <common>
    uniform sampler2D tDiffuse;
    uniform highp float strength, extra;
    #if defined(USE_TINT) && USE_TINT == 1
    uniform float inactiveTint;
    #endif
    #if GAIN_LEVEL > 1
    uniform float activeGain;
    #endif
    varying vec2 vUv;
    void main() {
      vec4 c = texture2D(tDiffuse, vUv);
      float g = saturate(strength + extra) * activeGain;
      gl_FragColor = linearToOutputTexel(vec4(c.rgb * g, c.a));
    }
  `
};
)");
  std::string why;
  const std::string wgsl = convert(sh, "chunk_cond.wgsl", &why);
  ASSERT_FALSE(wgsl.empty());
  EXPECT_NE(wgsl.find("// --track@strength:strength,0,2,0.5,0.001"),
            std::string::npos);
  EXPECT_NE(wgsl.find("// --track@extra:extra,0,1,0,0.001"),
            std::string::npos);
  EXPECT_NE(wgsl.find("// --track@activeGain:activeGain,0,5,1.25,0.001"),
            std::string::npos);
  EXPECT_EQ(wgsl.find("inactiveTint"), std::string::npos);
  EXPECT_NE(wgsl.find("linearToOutputTexel"), std::string::npos);
  EXPECT_NE(wgsl.find("textureSample"), std::string::npos);
  EXPECT_EQ(wgsl.find("#include"), std::string::npos);
}

TEST(ThreeWgsl, RejectsUnknownIncludeChunkCleanly) {
  TempShader sh("bad_inc.js", R"(
export const BadShader = {
  uniforms: { tDiffuse: { value: null } },
  fragmentShader: `
    #include <does_not_exist_chunk>
    uniform sampler2D tDiffuse;
    varying vec2 vUv;
    void main() { gl_FragColor = texture2D(tDiffuse, vUv); }
  `
};
)");
  std::string why;
  const std::string wgsl = convert(sh, "bad_inc.wgsl", &why);
  EXPECT_TRUE(wgsl.empty());
  EXPECT_NE(why.find("does_not_exist_chunk"), std::string::npos);
}

TEST(ThreeWgsl, ReflectsScalarVectorBoolIntAndPictureUniforms) {
  TempShader sh("all_types.js", R"(
import { Vector2, Vector3, Vector4, Color } from 'three';
export const TypeShader = {
  uniforms: {
    tDiffuse: { value: null },
    overlay: { value: null },
    amount: { value: 0.75 },
    steps: { value: 4 },
    enabled: { value: true },
    offset: { value: new Vector2(0.25, 0.5) },
    tintColor: { value: new Color(0xff0000) },
    rectangle: { value: new Vector4(0.1, 0.2, 0.3, 0.4) },
    time: { value: 0 },
    width: { value: 1920 },
    height: { value: 1080 },
    frame: { value: 0 }
  },
  fragmentShader: `
    uniform sampler2D tDiffuse;
    uniform sampler2D overlay;
    uniform float amount;
    uniform int steps;
    uniform bool enabled;
    uniform vec2 offset;
    uniform vec3 tintColor;
    uniform vec4 rectangle;
    uniform float time;
    uniform float width;
    uniform float height;
    uniform int frame;
    varying vec2 vUv;
    void main() {
      vec4 a = texture2D(tDiffuse, vUv + offset);
      vec4 b = texture2D(overlay, vUv);
      float on = enabled ? 1.0 : 0.0;
      float n = float(steps + frame) + time + width + height;
      gl_FragColor = mix(a, b, amount) * vec4(tintColor * on, 1.0) + rectangle * n * 0.000001;
    }
  `
};
)");
  std::string why;
  const std::string wgsl = convert(sh, "all_types.wgsl", &why);
  ASSERT_FALSE(wgsl.empty());
  EXPECT_NE(wgsl.find("// --picture@overlay:overlay"), std::string::npos);
  EXPECT_NE(wgsl.find("// --track@amount:amount,0,3,0.75,0.001"),
            std::string::npos);
  EXPECT_NE(wgsl.find("// --track@steps:steps,0,16,4,1"), std::string::npos);
  EXPECT_NE(wgsl.find("// --check@enabled:enabled,1"), std::string::npos);
  EXPECT_NE(wgsl.find("// --track@offset_x:offset x,0,1,0.25,0.001"),
            std::string::npos);
  EXPECT_NE(wgsl.find("// --track@offset_y:offset y,0,2,0.5,0.001"),
            std::string::npos);
  EXPECT_NE(wgsl.find("// --track@tintColor_x:tintColor r,0,1,1,0.001"),
            std::string::npos);
  EXPECT_NE(wgsl.find("// --track@rectangle_w:rectangle w,0,1.6,0.4,0.001"),
            std::string::npos);
  EXPECT_EQ(wgsl.find("// --track@time:"), std::string::npos);
  EXPECT_EQ(wgsl.find("// --track@width:"), std::string::npos);
  EXPECT_EQ(wgsl.find("// --track@height:"), std::string::npos);
  EXPECT_EQ(wgsl.find("// --track@frame:"), std::string::npos);
  EXPECT_NE(wgsl.find("amount"), std::string::npos);
  EXPECT_NE(wgsl.find("tintColor"), std::string::npos);
}

TEST(ThreeWgsl, CompilesEssl300ShaderWithVersionFirst) {
  TempShader sh("essl300.js", R"(
export const EsslShader = {
  uniforms: {
    tDiffuse: { value: null },
    boost: { value: 0.2 }
  },
  fragmentShader: `#version 300 es
uniform sampler2D tDiffuse;
uniform float boost;
in vec2 vUv;
out vec4 fragColor;
void main() {
  fragColor = texture(tDiffuse, vUv) + vec4(vec3(boost), 0.0);
}
`
};
)");
  std::string why;
  const std::string wgsl = convert(sh, "essl300.wgsl", &why);
  ASSERT_FALSE(wgsl.empty());
  EXPECT_NE(wgsl.find("// --track@boost:boost,0,1,0.2,0.001"),
            std::string::npos);
  EXPECT_NE(wgsl.find("textureSample"), std::string::npos);
  EXPECT_NE(wgsl.find("vUv"), std::string::npos);
  EXPECT_NE(wgsl.find("@fragment"), std::string::npos);
}

TEST(ThreeWgsl, RejectsDriverUniformsFromFragCoord) {
  TempShader sh("fragcoord.js", R"(
export const FragCoordShader = {
  uniforms: { tDiffuse: { value: null } },
  fragmentShader: `
    uniform sampler2D tDiffuse;
    void main() {
      vec2 uv = gl_FragCoord.xy / vec2(1920.0, 1080.0);
      gl_FragColor = texture2D(tDiffuse, uv);
    }
  `
};
)");
  std::string why;
  const std::string wgsl = convert(sh, "fragcoord.wgsl", &why);
  EXPECT_TRUE(wgsl.empty());
  EXPECT_NE(why.find("driver uniforms"), std::string::npos);
}

TEST(ThreeWgsl, RejectsShadersThatReadNoImage) {
  TempShader sh("no_image.js", R"(
export const NoImage = {
  uniforms: { amount: { value: 1 } },
  fragmentShader: `
    uniform float amount;
    void main() { gl_FragColor = vec4(vec3(amount), 1.0); }
  `
};
)");
  std::string why;
  const std::string wgsl = convert(sh, "no_image.wgsl", &why);
  EXPECT_TRUE(wgsl.empty());
  EXPECT_NE(why.find("reads no image"), std::string::npos);
}

}  // namespace
}  // namespace motolii
