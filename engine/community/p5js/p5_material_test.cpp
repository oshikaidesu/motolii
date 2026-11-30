// Verifies regex-free p5_build_filament_material() with glslang AST reflection
// and real Filament matc compilation for GLSL ES 100 and ES 300 shaders.
#include "community/p5js/p5_material.h"

#include <gtest/gtest.h>

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>

#include "base/file_read.h"
#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

TEST(P5Material, ReflectsEs100StructAndCompilesWithMatc) {
  const std::string vert = R"(
    attribute vec3 aPosition;
    attribute vec2 aTexCoord;
    uniform mat4 uModelViewMatrix;
    uniform mat4 uProjectionMatrix;
    uniform float uScale;
    varying vec2 vUv;
    void main() {
      vUv = aTexCoord;
      gl_Position = uProjectionMatrix * uModelViewMatrix * vec4(aPosition * uScale, 1.0);
    }
  )";
  const std::string frag = R"(
    precision highp float;
    uniform sampler2D uTex;
    uniform vec3 uTint;
    varying vec2 vUv;
    struct Shade { vec3 rgb; };
    Shade compute(vec2 uv) {
      vec4 t = texture2D(uTex, uv);
      Shade s;
      s.rgb = t.rgb * uTint;
      return s;
    }
    void main() {
      Shade r = compute(vUv);
      gl_FragColor = vec4(r.rgb, 1.0);
    }
  )";
  const std::string toneKeep = read_text(doc_engine("materials/tone_keep.glsl"));
  ASSERT_FALSE(toneKeep.empty());

  P5MaterialBuild built;
  std::string why;
  ASSERT_TRUE(p5_build_filament_material(vert, frag, toneKeep, built, why))
      << why;

  ASSERT_EQ(built.uniforms.size(), 3u);
  EXPECT_EQ(built.uniforms[0].name, "uScale");
  EXPECT_EQ(built.uniforms[0].type, "float");
  EXPECT_EQ(built.uniforms[1].name, "uTex");
  EXPECT_EQ(built.uniforms[1].type, "sampler2D");
  EXPECT_EQ(built.uniforms[2].name, "uTint");
  EXPECT_EQ(built.uniforms[2].type, "vec3");

  EXPECT_NE(built.materialText.find("struct s_Shade"), std::string::npos);
  EXPECT_NE(built.materialText.find("s_Shade s_compute"), std::string::npos);
  EXPECT_NE(built.materialText.find("texture(uTex, uv)"), std::string::npos);
  EXPECT_NE(built.materialText.find("variables : [ vUv ]"), std::string::npos);

  const auto matc =
      doc_engine("third_party/filament_src/out/wgpu_install/bin") / "matc";
  if (std::filesystem::exists(matc)) {
    const auto matPath = doc_engine("out/test_p5_material_es100.mat");
    const auto binPath = doc_engine("out/test_p5_material_es100.filamat");
    {
      std::ofstream out(matPath);
      out << built.materialText;
    }
    const std::string cmd = "\"" + matc.string() +
                            "\" -a webgpu -a metal -p desktop -o \"" +
                            binPath.string() + "\" \"" + matPath.string() +
                            "\"";
    const int rc = std::system(cmd.c_str());
    std::filesystem::remove(matPath);
    std::filesystem::remove(binPath);
    EXPECT_EQ(rc, 0) << "matc failed on generated material:\n"
                     << built.materialText;
  }
}

TEST(P5Material, ReflectsEs300ConditionalUniformsAndCustomOutput) {
  const std::string vert = R"(
    #version 300 es
    in vec3 aPosition;
    in vec2 aTexCoord;
    out vec2 vUv;
    void main() {
      vUv = aTexCoord;
      gl_Position = vec4(aPosition, 1.0);
    }
  )";
  const std::string frag = R"(
    #version 300 es
    precision highp float;
    #define USE_EXTRA 0
    in vec2 vUv;
    uniform float uTime;
    #if USE_EXTRA
    uniform float uHidden;
    #endif
    out vec4 outColor;
    void main() {
      outColor = vec4(vUv, fract(uTime), 1.0);
    }
  )";
  const std::string toneKeep = read_text(doc_engine("materials/tone_keep.glsl"));
  P5MaterialBuild built;
  std::string why;
  ASSERT_TRUE(p5_build_filament_material(vert, frag, toneKeep, built, why))
      << why;

  ASSERT_EQ(built.uniforms.size(), 1u);
  EXPECT_EQ(built.uniforms[0].name, "uTime");
  EXPECT_EQ(built.materialText.find("uHidden"), std::string::npos);
  EXPECT_NE(built.materialText.find("s_out = vec4"), std::string::npos);

  const auto matc =
      doc_engine("third_party/filament_src/out/wgpu_install/bin") / "matc";
  if (std::filesystem::exists(matc)) {
    const auto matPath = doc_engine("out/test_p5_material_es300.mat");
    const auto binPath = doc_engine("out/test_p5_material_es300.filamat");
    {
      std::ofstream out(matPath);
      out << built.materialText;
    }
    const std::string cmd = "\"" + matc.string() +
                            "\" -a webgpu -a metal -p desktop -o \"" +
                            binPath.string() + "\" \"" + matPath.string() +
                            "\"";
    const int rc = std::system(cmd.c_str());
    std::filesystem::remove(matPath);
    std::filesystem::remove(binPath);
    EXPECT_EQ(rc, 0) << "matc failed on generated ES 300 material:\n"
                     << built.materialText;
  }
}

}  // namespace
}  // namespace motolii
