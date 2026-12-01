// Probe for the ESSL shapes three.js, p5.js and Shadertoy shaders commonly use.
#include "community/glsl/angle_translate.h"

#include <filesystem>
#include <fstream>

#include "angle_gl.h"
#include "gtest/gtest.h"
#include "src/tint/lang/wgsl/reader/reader.h"

namespace motolii {
namespace {

const AngleVariable* find_uniform(const AngleTranslation& tr, const char* name) {
  for (const AngleVariable& var : tr.reflection.uniforms) {
    if (var.name == name) return &var;
  }
  return nullptr;
}

void expect_valid_wgsl(const AngleTranslation& tr, const char* file) {
  tint::Source::File source(file, tr.wgsl);
  tint::Program program = tint::wgsl::reader::Parse(&source);
  ASSERT_TRUE(program.IsValid()) << program.Diagnostics().Str() << "\n" << tr.wgsl;
}

void write_wgsl(const char* name, const AngleTranslation& tr) {
  std::filesystem::create_directories("out/angle_probe");
  std::ofstream(std::filesystem::path("out/angle_probe") / name) << tr.wgsl;
}

AngleTranslation translate_or_fail(const std::string& source, AngleStage stage, AngleSpec spec) {
  AngleTranslation tr;
  std::string why;
  EXPECT_TRUE(angle_translate(source, stage, spec, tr, why)) << why;
  return tr;
}

TEST(AngleTranslate, ThreeShaderMaterial) {
  const char* vertex = R"(#version 300 es
#define varying out
precision highp float;
uniform mat4 modelViewMatrix;
uniform mat4 projectionMatrix;
in vec3 position;
in vec2 uv;
varying vec2 vUv;
void main() {
  vUv = uv;
  gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0);
}
)";
  const char* fragment = R"(#version 300 es
#define varying in
#define texture2D texture
precision highp float;
uniform sampler2D map;
varying vec2 vUv;
out highp vec4 pc_fragColor;
#define gl_FragColor pc_fragColor
void main() {
  gl_FragColor = texture2D(map, vUv);
}
)";
  AngleTranslation vert = translate_or_fail(vertex, AngleStage::Vertex, AngleSpec::WebGL2);
  AngleTranslation frag = translate_or_fail(fragment, AngleStage::Fragment, AngleSpec::WebGL2);
  expect_valid_wgsl(vert, "three.vert.wgsl");
  expect_valid_wgsl(frag, "three.frag.wgsl");
  write_wgsl("three_vertex.wgsl", vert);
  write_wgsl("three_fragment.wgsl", frag);

  const AngleVariable* mv = find_uniform(vert, "modelViewMatrix");
  ASSERT_NE(mv, nullptr);
  EXPECT_EQ(mv->type, (uint32_t)GL_FLOAT_MAT4);
  EXPECT_EQ(mv->binding, vert.reflection.defaultUniformsBinding);
  const AngleVariable* map = find_uniform(frag, "map");
  ASSERT_NE(map, nullptr);
  EXPECT_EQ(map->type, (uint32_t)GL_SAMPLER_2D);
  EXPECT_TRUE(map->opaque);
  EXPECT_EQ(map->binding, 0);
}

TEST(AngleTranslate, P5ShaderEssl100) {
  const char* vertex = R"(
attribute vec3 aPosition;
attribute vec2 aTexCoord;
uniform mat4 uModelViewMatrix;
varying vec2 vTexCoord;
void main() {
  vTexCoord = aTexCoord;
  gl_Position = uModelViewMatrix * vec4(aPosition, 1.0);
}
)";
  const char* fragment = R"(
precision mediump float;
struct Light {
  vec3 color;
  float intensity;
};
uniform sampler2D uSampler;
uniform float uArr[4];
uniform Light uLight;
varying vec2 vTexCoord;
void main() {
  gl_FragColor = texture2D(uSampler, vTexCoord) * uArr[2] * vec4(uLight.color * uLight.intensity, 1.0);
}
)";
  AngleTranslation vert = translate_or_fail(vertex, AngleStage::Vertex, AngleSpec::WebGL1);
  AngleTranslation frag = translate_or_fail(fragment, AngleStage::Fragment, AngleSpec::WebGL1);
  expect_valid_wgsl(vert, "p5.vert.wgsl");
  expect_valid_wgsl(frag, "p5.frag.wgsl");
  write_wgsl("p5_vertex.wgsl", vert);
  write_wgsl("p5_fragment.wgsl", frag);

  const AngleVariable* arr = find_uniform(frag, "uArr");
  ASSERT_NE(arr, nullptr);
  EXPECT_EQ(arr->type, (uint32_t)GL_FLOAT);
  ASSERT_FALSE(arr->arraySizes.empty());
  EXPECT_EQ(arr->arraySizes.back(), 4u);
  const AngleVariable* light = find_uniform(frag, "uLight");
  ASSERT_NE(light, nullptr);
  ASSERT_EQ(light->fields.size(), 2u);
  EXPECT_EQ(light->fields[0].name, "color");
  EXPECT_EQ(light->binding, frag.reflection.defaultUniformsBinding);
}

TEST(AngleTranslate, ShadertoyDerivativeLoop) {
  const char* fragment = R"(
precision highp float;
uniform vec3 iResolution;
uniform float iTime;
uniform sampler2D iChannel0;
void mainImage(out vec4 c, in vec2 f) {
  vec2 uv = f / iResolution.xy;
  float acc = 0.0;
  for (int i = 0; i < 4; ++i) {
    acc += texture2D(iChannel0, uv + vec2(float(i) * 0.01, iTime * 0.01)).x;
  }
  c = vec4(vec3(acc + dFdx(uv.x)), 1.0);
}
void main() {
  mainImage(gl_FragColor, gl_FragCoord.xy);
}
)";
  AngleTranslation frag = translate_or_fail(fragment, AngleStage::Fragment, AngleSpec::WebGL1);
  expect_valid_wgsl(frag, "shadertoy.wgsl");
  write_wgsl("shadertoy_fragment.wgsl", frag);

  const AngleVariable* resolution = find_uniform(frag, "iResolution");
  ASSERT_NE(resolution, nullptr);
  EXPECT_EQ(resolution->type, (uint32_t)GL_FLOAT_VEC3);
  EXPECT_EQ(resolution->binding, frag.reflection.defaultUniformsBinding);
  const AngleVariable* channel = find_uniform(frag, "iChannel0");
  ASSERT_NE(channel, nullptr);
  EXPECT_EQ(channel->type, (uint32_t)GL_SAMPLER_2D);
  EXPECT_TRUE(channel->opaque);
  EXPECT_EQ(channel->binding, 0);
}

}  // namespace
}  // namespace motolii
