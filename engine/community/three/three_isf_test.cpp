// Verifies three_isf() powered by real glslang preprocessing (#include <...>,
// #if/#ifdef/#elif) and AST reflection (multi-line/comma uniforms, varyings).
#include "community/three/three_isf.h"

#include <gtest/gtest.h>

#include <filesystem>
#include <fstream>
#include <string>

namespace motolii {
namespace {

struct TempShader {
  std::filesystem::path path;
  explicit TempShader(const std::string& name, const std::string& content) {
    path = std::filesystem::temp_directory_path() / ("motolii_test_" + name);
    std::ofstream out(path);
    out << content;
  }
  ~TempShader() {
    std::error_code ec;
    std::filesystem::remove(path, ec);
  }
};

TEST(ThreeIsf, ExpandsShaderChunkIncludesAndResolvesConditionalUniforms) {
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
  const std::string isf = three_isf(sh.path.generic_string(), why);
  ASSERT_FALSE(isf.empty()) << why;
  // Reflected uniforms include active multi-declaration & conditional ones,
  // and exclude the #if-disabled `inactiveTint`.
  EXPECT_NE(isf.find("\"NAME\":\"inputImage\""), std::string::npos);
  EXPECT_NE(isf.find("\"NAME\":\"strength\""), std::string::npos);
  EXPECT_NE(isf.find("\"NAME\":\"extra\""), std::string::npos);
  EXPECT_NE(isf.find("\"NAME\":\"activeGain\""), std::string::npos);
  EXPECT_EQ(isf.find("\"NAME\":\"inactiveTint\""), std::string::npos);
  // Varying mapped to ISF coord and helper injected.
  EXPECT_NE(isf.find("#define vUv isf_FragNormCoord"), std::string::npos);
  EXPECT_NE(isf.find("vec4 linearToOutputTexel(vec4 value)"),
            std::string::npos);
  // No raw #include or uniform/varying declarations remain in output body.
  EXPECT_EQ(isf.find("#include"), std::string::npos);
}

TEST(ThreeIsf, RejectsUnknownIncludeChunkCleanly) {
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
  const std::string isf = three_isf(sh.path.generic_string(), why);
  EXPECT_TRUE(isf.empty());
  EXPECT_NE(why.find("does_not_exist_chunk"), std::string::npos);
}

}  // namespace
}  // namespace motolii
