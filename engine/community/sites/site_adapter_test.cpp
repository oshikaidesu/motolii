// Verifies regex-free site_adapter format detection, Three.js import rewriting,
// native Shadertoy passthrough, and Bonzomatic/twigl/GLSL Sandbox ISF 2.0 wrap.
#include "community/sites/site_adapter.h"

#include <gtest/gtest.h>

#include <string>

namespace motolii {
namespace {

TEST(SiteAdapter, DetectsFormsAndRewritesThreeImportsWithoutRegex) {
  EXPECT_EQ(adapter_form("void mainImage(out vec4 o, in vec2 u){}"),
            "shadertoy");
  EXPECT_EQ(
      adapter_form(
          "uniform float time; void main(){ gl_FragColor = vec4(1.0); }"),
      "sandbox");
  EXPECT_EQ(adapter_form("uniform vec2 r; void main(){ o = vec4(FC.xy/r,0,1); }"),
            "twigl");
  EXPECT_EQ(adapter_form("uniform float fGlobalTime; void main(){}"),
            "bonzomatic");
  EXPECT_EQ(adapter_form("wiggle(3, 50)"), "after_effects");
  EXPECT_EQ(adapter_form("osc(10).out()"), "hydra");
  EXPECT_EQ(adapter_form(
                "function setup(){ createCanvas(480,480); }\n"
                "function draw(){ // THREE.Mesh note\n"
                "  text('THREE.JS TSL', 10, 10); }\n"),
            "");
  EXPECT_EQ(adapter_form("const s = new THREE.Scene();"), "three");

  const std::string three =
      "import * as THREE from 'three';\n"
      "import { Scene, Mesh as M } from 'three';\n"
      "import { OrbitControls } from 'three/addons/controls/OrbitControls.js';\n"
      "const s = new Scene();\n";
  const std::string js = adapter_js(three, "three");
  EXPECT_NE(js.find("var THREE=globalThis.THREE;"), std::string::npos);
  EXPECT_NE(js.find("var { Scene, Mesh:M }=THREE;"), std::string::npos);
  EXPECT_NE(js.find("var { OrbitControls }=__any_names;"), std::string::npos);
}

TEST(SiteAdapter, PassesAllGlslFormatsUnmodifiedZeroTranslation) {
  const std::string shadertoy =
      "void mainImage(out vec4 o, in vec2 u){ o = vec4(u/iResolution.xy,0,1); }\n";
  EXPECT_EQ(adapter_isf(shadertoy), shadertoy);

  const std::string bonzo =
      "#version 410 core\n"
      "uniform float fGlobalTime;\n"
      "void main(void){ }\n";
  EXPECT_EQ(adapter_isf(bonzo), bonzo);

  const std::string sandbox =
      "uniform float u_time;\n"
      "uniform vec2 u_resolution;\n"
      "void main(void){ gl_FragColor = vec4(1.0); }\n";
  EXPECT_EQ(adapter_isf(sandbox), sandbox);
}

TEST(SiteAdapter, DetectsNativeWebGpuOverStaticTsl) {
  const std::string three_webgpu =
      "import * as THREE from 'three/webgpu';\n"
      "import { uv, color } from 'three/tsl';\n"
      "const mat = new THREE.MeshBasicNodeMaterial();\n"
      "mat.colorNode = color(1, 0, 0);\n";
  EXPECT_EQ(adapter_form(three_webgpu), "webgpu");

  const std::string raw_webgpu =
      "export function render({ device }) {\n"
      "  const mod = device.createShaderModule({ code: '' });\n"
      "  return mod;\n"
      "}\n";
  EXPECT_EQ(adapter_form(raw_webgpu), "webgpu");

  const std::string tsl_snippet =
      "import { sin, time } from 'three/tsl';\n"
      "material.colorNode = sin(time);\n";
  EXPECT_EQ(adapter_form(tsl_snippet), "tsl");
}

}  // namespace
}  // namespace motolii
