// Verifies regex-free site_adapter format detection and Three.js import rewriting.
#include "community/sites/adapter_net.h"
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

  const std::string raw_wgsl_gen =
      "// helper function comment should not fool detection\n"
      "@fragment fn fragMain(@location(0) uv: vec2f) -> @location(0) vec4f {\n"
      "  return vec4f(uv.x, uv.y, 0.5, 1.0);\n"
      "}\n";
  EXPECT_EQ(adapter_form(raw_wgsl_gen), "wgsl");
  EXPECT_EQ(adapter_name("wgsl"), "WGSL");

  const std::string raw_wgsl_compute =
      "@compute @workgroup_size(8, 8) fn main() {}\n";
  EXPECT_EQ(adapter_form(raw_wgsl_compute), "wgsl");
}

TEST(SiteAdapter, DetectsBlenderPythonUrlsAndBlendPaths) {
  EXPECT_EQ(adapter_form("import bpy\nbpy.ops.mesh.primitive_cube_add()\n"),
            "blender");
  EXPECT_EQ(adapter_form("def render(ctx):\n  return None\n"), "python");
  EXPECT_EQ(
      adapter_code_url(
          "https://github.com/user/repo/blob/main/fx/neon_car.tsl.js"),
      "https://raw.githubusercontent.com/user/repo/main/fx/neon_car.tsl.js");
  EXPECT_EQ(adapter_code_url("https://example.com/assets/hero.blend"),
            "https://example.com/assets/hero.blend");
  EXPECT_EQ(adapter_code_url("https://example.com/page.html"), "");
}

}  // namespace
}  // namespace motolii
