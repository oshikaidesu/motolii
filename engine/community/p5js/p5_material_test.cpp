// Verifies p5_build_filament_material() through ANGLE reflection and real
// Filament matc compilation for GLSL ES 100 and ES 300 shaders.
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

std::filesystem::path matc_path() {
#ifdef _WIN32
  return doc_engine("third_party/filament_src/out/wgpu_install/bin") / "matc.exe";
#else
  return doc_engine("third_party/filament_src/out/wgpu_install/bin") / "matc";
#endif
}

// Returns -1 when this checkout does not have matc built yet; otherwise the
// compiler's own exit code.
int compile_with_matc(const P5MaterialBuild& built, const char* label) {
  const auto matc = matc_path();
  if (!std::filesystem::exists(matc)) return -1;
  const auto matPath =
      doc_engine("out") / (std::string("test_p5_material_") + label + ".mat");
  const auto binPath =
      doc_engine("out") / (std::string("test_p5_material_") + label + ".filamat");
  {
    std::ofstream out(matPath);
    out << built.materialText;
  }
  std::string cmd = "\"" + matc.string() +
                    "\" -a webgpu -a metal -p desktop -o \"" +
                    binPath.string() + "\" \"" + matPath.string() + "\"";
#ifdef _WIN32
  // cmd.exe strips the first and last quote of a fully quoted command; call keeps them paired.
  cmd = "call " + cmd;
#endif
  const int rc = std::system(cmd.c_str());
  std::filesystem::remove(matPath);
  std::filesystem::remove(binPath);
  return rc;
}

std::string tone_keep() {
  const std::string glsl = read_text(doc_engine("materials/tone_keep.glsl"));
  EXPECT_FALSE(glsl.empty());
  return glsl;
}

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

  P5MaterialBuild built;
  std::string why;
  ASSERT_TRUE(p5_build_filament_material(vert, frag, tone_keep(), built, why))
      << why;

  ASSERT_EQ(built.uniforms.size(), 3u);
  EXPECT_EQ(built.uniforms[0].name, "uScale");
  EXPECT_EQ(built.uniforms[0].type, "float");
  EXPECT_EQ(built.uniforms[1].name, "uTex");
  EXPECT_EQ(built.uniforms[1].type, "sampler2D");
  EXPECT_EQ(built.uniforms[2].name, "uTint");
  EXPECT_EQ(built.uniforms[2].type, "vec3");

  EXPECT_NE(built.materialText.find("struct _uShade"), std::string::npos);
  EXPECT_NE(built.materialText.find("_ucompute"), std::string::npos);
  EXPECT_NE(built.materialText.find("texture(_uuTex"), std::string::npos);
  EXPECT_NE(built.materialText.find("#define _uuTex materialParams_uTex"),
            std::string::npos);
  EXPECT_NE(built.materialText.find("#define webgl_FragColor p5_out"),
            std::string::npos);
  EXPECT_NE(built.materialText.find("variables : [ vUv ]"), std::string::npos);

  const int rc = compile_with_matc(built, "es100");
  if (rc >= 0) {
    EXPECT_EQ(rc, 0) << "matc failed on generated material:\n"
                     << built.materialText;
  }
}

TEST(P5Material, ReflectsEs300ConditionalUniformsAndCustomOutput) {
  const std::string vert = R"(#version 300 es
    in vec3 aPosition;
    in vec2 aTexCoord;
    out vec2 vUv;
    void main() {
      vUv = aTexCoord;
      gl_Position = vec4(aPosition, 1.0);
    }
  )";
  const std::string frag = R"(#version 300 es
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

  P5MaterialBuild built;
  std::string why;
  ASSERT_TRUE(p5_build_filament_material(vert, frag, tone_keep(), built, why))
      << why;

  ASSERT_EQ(built.uniforms.size(), 1u);
  EXPECT_EQ(built.uniforms[0].name, "uTime");
  EXPECT_EQ(built.materialText.find("uHidden"), std::string::npos);
  EXPECT_NE(built.materialText.find("#define _uoutColor p5_out"),
            std::string::npos);

  const int rc = compile_with_matc(built, "es300");
  if (rc >= 0) {
    EXPECT_EQ(rc, 0) << "matc failed on generated ES 300 material:\n"
                     << built.materialText;
  }
}

TEST(P5Material, FragDataZeroAndArrayUniformCompileWithMatc) {
  const std::string vert =
      "attribute vec3 aPosition;\n"
      "void main() { gl_Position = vec4(aPosition, 1.0); }";
  const std::string fragData =
      "#extension GL_EXT_draw_buffers : enable\n"
      "precision highp float;\n"
      "void main() { gl_FragData[0] = vec4(0.2, 0.4, 0.6, 1.0); }";

  P5MaterialBuild built;
  std::string why;
  ASSERT_TRUE(
      p5_build_filament_material(vert, fragData, tone_keep(), built, why))
      << why;
  EXPECT_TRUE(built.uniforms.empty());
  EXPECT_NE(built.materialText.find("#define webgl_FragData p5_fragData"),
            std::string::npos);
  EXPECT_NE(built.materialText.find("p5_fragData[0]"), std::string::npos);
  const int fragDataRc = compile_with_matc(built, "fragdata");
  if (fragDataRc >= 0) {
    EXPECT_EQ(fragDataRc, 0) << "matc failed on gl_FragData material:\n"
                             << built.materialText;
  }

  const std::string arrayFrag =
      "precision highp float;\n"
      "uniform float uWeights[4];\n"
      "void main() { gl_FragColor = vec4(uWeights[0] + uWeights[3], 0.0, 0.0, 1.0); }";
  ASSERT_TRUE(
      p5_build_filament_material(vert, arrayFrag, tone_keep(), built, why))
      << why;
  ASSERT_EQ(built.uniforms.size(), 1u);
  EXPECT_EQ(built.uniforms[0].name, "uWeights");
  EXPECT_EQ(built.uniforms[0].type, "float");
  EXPECT_EQ(built.uniforms[0].count, 4);
  EXPECT_EQ(built.uniforms[0].size, 1);
  EXPECT_NE(built.materialText.find("{ type : float[4], name : uWeights }"),
            std::string::npos);
  const int arrayRc = compile_with_matc(built, "array");
  if (arrayRc >= 0) {
    EXPECT_EQ(arrayRc, 0) << "matc failed on array uniform material:\n"
                          << built.materialText;
  }
}

TEST(P5Material, AngleMangledNamesDoNotCollideWithFilament) {
  const std::string vert =
      "attribute vec3 aPosition;\n"
      "void main() { gl_Position = vec4(aPosition, 1.0); }";
  const std::string frag = R"(
    precision highp float;
    uniform float uInput;
    float PI(float x) { return 3.14159 * x; }
    float saturate(float x) { return clamp(x, 0.0, 1.0); }
    void main() {
      gl_FragColor = vec4(vec3(saturate(PI(uInput) / 4.0)), 1.0);
    }
  )";

  P5MaterialBuild built;
  std::string why;
  ASSERT_TRUE(p5_build_filament_material(vert, frag, tone_keep(), built, why))
      << why;
  EXPECT_NE(built.materialText.find("_uPI"), std::string::npos);
  EXPECT_NE(built.materialText.find("_usaturate"), std::string::npos);
  const int rc = compile_with_matc(built, "collision");
  if (rc >= 0) {
    EXPECT_EQ(rc, 0) << "matc failed on colliding user names:\n"
                     << built.materialText;
  }
}

}  // namespace
}  // namespace motolii
