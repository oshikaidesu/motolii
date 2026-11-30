// Verifies regex-free adapter_p5_shader() powered by real glslang AST
// reflection for both GLSL ES 100 and GLSL ES 300 p5.js shaders.
#include "community/p5js/adapter_p5_shader.h"

#include <gtest/gtest.h>

#include <string>
#include <vector>

namespace motolii {
namespace {

TEST(AdapterP5Shader, ReflectsEs100AndRewritesSamplerWithoutRegex) {
  const std::string payload = R"({
    "width": 640,
    "height": 360,
    "density": 1,
    "kind": "rect",
    "vert": "attribute vec3 aPosition; attribute vec2 aTexCoord; varying vec2 vUv; void main() { vUv = aTexCoord; gl_Position = vec4(aPosition, 1.0); }",
    "frag": "precision highp float; uniform sampler2D tex0; uniform float amount, gain; varying vec2 vUv; void main() { vec4 c = texture2D(tex0, vUv); gl_FragColor = vec4(c.rgb * amount * gain, c.a); }",
    "told": { "amount": [0.5, 0.5], "gain": [1.0, 2.0] }
  })";
  std::string fs, vs, why;
  std::vector<HydraParameter> moving;
  ASSERT_TRUE(adapter_p5_shader(payload, fs, vs, moving, why)) << why;
  EXPECT_NE(fs.find("\"NAME\":\"inputImage\""), std::string::npos);
  EXPECT_NE(fs.find("\"NAME\":\"door_amount\""), std::string::npos);
  EXPECT_NE(fs.find("\"NAME\":\"door_gain\""), std::string::npos);
  EXPECT_NE(fs.find("adapter_read( vUv)"), std::string::npos);
  EXPECT_NE(vs.find("adapter_told();"), std::string::npos);
  EXPECT_EQ(moving.size(), 1u);
  EXPECT_EQ(moving[0].name, "door_gain");
}

TEST(AdapterP5Shader, ReflectsEs300OutColorAndConditionalUniforms) {
  const std::string payload = R"({
    "width": 640,
    "height": 360,
    "density": 1,
    "kind": "plane",
    "vert": "#version 300 es\nin vec3 aPosition;\nin vec2 aTexCoord;\nout vec2 vUv;\nvoid main() { vUv = aTexCoord; gl_Position = vec4(aPosition, 1.0); }",
    "frag": "#version 300 es\nprecision highp float;\n#define ENABLE_BOOST 0\nin vec2 vUv;\nuniform vec3 tint;\n#if ENABLE_BOOST\nuniform float unusedBoost;\n#endif\nout vec4 fragColor;\nvoid main() { fragColor = vec4(tint * vUv.x, 1.0); }",
    "told": { "tint": [[0.2, 0.5, 0.8], [0.2, 0.5, 0.8]] }
  })";
  std::string fs, vs, why;
  std::vector<HydraParameter> moving;
  ASSERT_TRUE(adapter_p5_shader(payload, fs, vs, moving, why)) << why;
  EXPECT_NE(vs.find("#define fragColor gl_FragColor"), std::string::npos);
  EXPECT_NE(fs.find("\"NAME\":\"door_tint\",\"LABEL\":\"tint\",\"TYPE\":\"color\""),
            std::string::npos);
  EXPECT_EQ(fs.find("unusedBoost"), std::string::npos);
}

}  // namespace
}  // namespace motolii
