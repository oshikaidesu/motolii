// Verifies three_build_filament_material() through ANGLE reflection and real
// Filament matc compilation for ShaderMaterial and RawShaderMaterial shaders.
#include "community/three/three_material.h"

#include <gtest/gtest.h>

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>

#include "shelf/shelf_folders.h"

namespace motolii {
namespace {

std::filesystem::path matc_path() {
#ifdef _WIN32
  return doc_engine("third_party/filament_src/out/wgpu_install/bin") /
         "matc.exe";
#else
  return doc_engine("third_party/filament_src/out/wgpu_install/bin") / "matc";
#endif
}

// Returns -1 when this checkout does not have matc built yet; otherwise the
// compiler's own exit code.
int compile_with_matc(const std::string& materialText, const char* label) {
  const auto matc = matc_path();
  if (!std::filesystem::exists(matc)) return -1;
  const auto matPath = doc_engine("out") /
                       (std::string("test_three_material_") + label + ".mat");
  const auto binPath =
      doc_engine("out") /
      (std::string("test_three_material_") + label + ".filamat");
  {
    std::ofstream out(matPath);
    out << materialText;
  }
  if (std::getenv("MOTOLII_THREE_TEST_OUTPUT")) {
    const auto dir = doc_engine("out") / "three_material_probe";
    std::filesystem::create_directories(dir);
    std::ofstream(dir / (std::string(label) + ".mat")) << materialText;
  }
  std::string cmd = "\"" + matc.string() +
                    "\" -a webgpu -a metal -p desktop -o \"" +
                    binPath.string() + "\" \"" + matPath.string() + "\"";
#ifdef _WIN32
  // cmd.exe strips the first and last quote of a fully quoted command; call
  // keeps them paired.
  cmd = "call " + cmd;
#endif
  const int rc = std::system(cmd.c_str());
  std::filesystem::remove(matPath);
  std::filesystem::remove(binPath);
  return rc;
}

void expect_matc(const std::string& materialText, const char* label) {
  const int rc = compile_with_matc(materialText, label);
  if (rc >= 0) {
    EXPECT_EQ(rc, 0) << "matc failed on generated material:\n" << materialText;
  }
}

std::string build_or_fail(const ThreeMaterialSpec& spec) {
  std::string mat, why;
  EXPECT_TRUE(three_build_filament_material(spec, mat, why)) << why;
  return mat;
}

TEST(ThreeMaterial, ShaderMaterialEs100CompilesWithMatc) {
  ThreeMaterialSpec spec;
  spec.name = "Wave";
  spec.uniformsJson = R"({"time":0,"uColor":{"r":1,"g":0.25,"b":0.1}})";
  spec.vertSrc = R"(
    varying vec2 vUv;
    void main() {
      vUv = uv;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    }
  )";
  spec.fragSrc = R"(
    #include <common>
    uniform float time;
    uniform vec3 uColor;
    varying vec2 vUv;
    void main() {
      float pulse = 0.5 + 0.5 * sin(time + vUv.x * PI);
      gl_FragColor = vec4(uColor * pulse, 1.0);
    }
  )";

  const std::string mat = build_or_fail(spec);
  ASSERT_FALSE(mat.empty());
  EXPECT_NE(mat.find("{ type : float, name : time }"), std::string::npos);
  EXPECT_EQ(mat.find("// --track@time:"), std::string::npos);
  EXPECT_NE(mat.find("// --track@uColor_x:uColor r,0,1,1,0.001"),
            std::string::npos);
  EXPECT_NE(mat.find("#define _uposition t3_position"), std::string::npos);
  EXPECT_NE(mat.find("#define _umodelViewMatrix"), std::string::npos);
  EXPECT_NE(mat.find("variables : [ vUv ]"), std::string::npos);
  expect_matc(mat, "es100");
}

TEST(ThreeMaterial, VertexDisplacementTransparentDoubleSideCompilesWithMatc) {
  ThreeMaterialSpec spec;
  spec.name = "Displace";
  spec.transparent = true;
  spec.side = 2;
  spec.uniformsJson = R"({"time":0,"amount":0.4})";
  spec.vertSrc = R"(
    uniform float time;
    uniform float amount;
    varying vec3 vNormal;
    varying vec2 vUv;
    void main() {
      vUv = uv;
      vNormal = normalMatrix * normal;
      vec3 displaced = position + normal * sin(time + position.x * 4.0) * amount;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(displaced, 1.0);
    }
  )";
  spec.fragSrc = R"(
    varying vec3 vNormal;
    varying vec2 vUv;
    void main() {
      float light = 0.5 + 0.5 * abs(normalize(vNormal).z);
      gl_FragColor = vec4(vec3(vUv.x, vUv.y, light), 0.65);
    }
  )";

  const std::string mat = build_or_fail(spec);
  ASSERT_FALSE(mat.empty());
  EXPECT_NE(mat.find("blending : transparent"), std::string::npos);
  EXPECT_NE(mat.find("culling : none"), std::string::npos);
  EXPECT_NE(mat.find("// --track@amount:amount,0,1.6,0.4,0.001"),
            std::string::npos);
  EXPECT_NE(mat.find("getWorldFromClipMatrix() * t3_position_clip"),
            std::string::npos);
  expect_matc(mat, "displace");
}

TEST(ThreeMaterial, RawShaderMaterialCompilesWithMatc) {
  ThreeMaterialSpec spec;
  spec.name = "Raw";
  spec.isRaw = true;
  spec.uniformsJson = R"({"gain":0.8})";
  spec.vertSrc = R"(
    precision highp float;
    attribute vec3 position;
    attribute vec2 uv;
    uniform mat4 modelViewMatrix;
    uniform mat4 projectionMatrix;
    varying vec2 vUv;
    void main() {
      vUv = uv;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    }
  )";
  spec.fragSrc = R"(
    precision highp float;
    uniform float gain;
    varying vec2 vUv;
    void main() {
      gl_FragColor = vec4(vUv * gain, 0.0, 1.0);
    }
  )";

  const std::string mat = build_or_fail(spec);
  ASSERT_FALSE(mat.empty());
  EXPECT_NE(mat.find("// --track@gain:gain,0,3.2,0.8,0.001"),
            std::string::npos);
  EXPECT_NE(mat.find("#define _uposition t3_position"), std::string::npos);
  expect_matc(mat, "raw");
}

TEST(ThreeMaterial, Essl300ConditionalUniformAndCustomOutputCompileWithMatc) {
  ThreeMaterialSpec spec;
  spec.name = "Essl300";
  spec.definesJson = R"({"USE_ALT":0})";
  spec.uniformsJson = R"({"gain":0.2})";
  spec.vertSrc = R"(#version 300 es
    out vec2 vUv;
    void main() {
      vUv = uv;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
    }
  )";
  spec.fragSrc = R"(#version 300 es
    in vec2 vUv;
    uniform float gain;
    #if USE_ALT
    uniform float hidden;
    #endif
    out vec4 fragColor;
    void main() {
      fragColor = vec4(vUv, fract(gain), 1.0);
    }
  )";

  const std::string mat = build_or_fail(spec);
  ASSERT_FALSE(mat.empty());
  EXPECT_EQ(mat.find("hidden"), std::string::npos);
  EXPECT_NE(mat.find("#define _ufragColor t3_out"), std::string::npos);
  EXPECT_NE(mat.find("// --track@gain:gain,0,1,0.2,0.001"), std::string::npos);
  expect_matc(mat, "essl300");
}

TEST(ThreeMaterial, RejectsUnknownIncludeChunkCleanly) {
  ThreeMaterialSpec spec;
  spec.vertSrc = "void main() { gl_Position = vec4(position, 1.0); }";
  spec.fragSrc =
      "#include <missing>\nvoid main() { gl_FragColor = vec4(1.0); }";
  std::string mat, why;
  EXPECT_FALSE(three_build_filament_material(spec, mat, why));
  EXPECT_TRUE(mat.empty());
  EXPECT_NE(why.find("missing"), std::string::npos);
}

TEST(ThreeMaterial, RejectsTextureUniformsUntilHostCanBindThem) {
  ThreeMaterialSpec spec;
  spec.vertSrc =
      "void main() { gl_Position = projectionMatrix * modelViewMatrix * "
      "vec4(position, 1.0); }";
  spec.fragSrc = R"(
    uniform sampler2D map;
    varying vec2 vUv;
    void main() { gl_FragColor = texture2D(map, vUv); }
  )";
  std::string mat, why;
  EXPECT_FALSE(three_build_filament_material(spec, mat, why));
  EXPECT_TRUE(mat.empty());
  EXPECT_NE(why.find("texture uniforms"), std::string::npos);
  EXPECT_NE(why.find("map"), std::string::npos);
}

}  // namespace
}  // namespace motolii
