// Verifies regex-free site_adapter format detection, Three.js import rewriting,
// and Shadertoy/Bonzomatic/twigl/GLSL Sandbox ISF wrapping.
#include "community/sites/site_adapter.h"
#include "community/sites/adapter_shadertoy.h"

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

TEST(SiteAdapter, WrapsBonzomaticTwiglAndSandboxWithoutRegex) {
  const std::string bonzo =
      "#version 410 core\n"
      "uniform float fGlobalTime;\n"
      "uniform sampler2D texPreviousFrame;\n"
      "uniform sampler1D texFFT;\n"
      "layout(location=0) out vec4 frag_out;\n"
      "void main(void){ frag_out = texture(texPreviousFrame, vec2(0.5)) + "
      "texture(texFFT, 0.2); }\n";
  const std::string bonzoIsf = adapter_isf(bonzo);
  EXPECT_NE(bonzoIsf.find("\"PERSISTENT\":true"), std::string::npos);
  EXPECT_NE(bonzoIsf.find("texture(isf_img_adapter_last,"), std::string::npos);
  EXPECT_NE(bonzoIsf.find("adapter_none("), std::string::npos);
  EXPECT_NE(bonzoIsf.find("vec4 frag_out;"), std::string::npos);

  const std::string sandbox =
      "uniform float u_time;\n"
      "uniform vec2 u_resolution;\n"
      "uniform sampler2D backbuffer;\n"
      "void main(void){ gl_FragColor = texture2D(backbuffer, vec2(0.5)); }\n";
  const std::string sandboxIsf = adapter_isf(sandbox);
  EXPECT_NE(sandboxIsf.find("\"PERSISTENT\":true"), std::string::npos);
  EXPECT_NE(sandboxIsf.find("texture(isf_img_adapter_last,"), std::string::npos);
  EXPECT_EQ(sandboxIsf.find("uniform float u_time"), std::string::npos);
}

TEST(SiteAdapter, ShadertoyMultiTabRenamesCollisionsWithoutCorruptingSwizzles) {
  std::vector<AdapterTab> tabs = {
      {"Buffer A",
       "bufA",
       "float r = 0.5;\nvoid mainImage(out vec4 o, in vec2 u){ o = vec4(r); o.r = r; }",
       {-1, -1, -1, -1}},
      {"Image",
       "",
       "float r = 1.0;\nvoid mainImage(out vec4 o, in vec2 u){ o = vec4(r); o.r = r; }",
       {1, -1, -1, -1}},
  };
  const std::string isf = adapter_tabs_isf("", tabs, false, "test", "");
  EXPECT_EQ(isf.find("#define r r_0"), std::string::npos);
  EXPECT_EQ(isf.find("o.r_0"), std::string::npos);
  EXPECT_EQ(isf.find("o.r_1"), std::string::npos);
  EXPECT_NE(isf.find("float r_0 = 0.5;"), std::string::npos);
  EXPECT_NE(isf.find("o.r = r_0;"), std::string::npos);
  EXPECT_NE(isf.find("float r_1 = 1.0;"), std::string::npos);
  EXPECT_NE(isf.find("o.r = r_1;"), std::string::npos);
  EXPECT_NE(isf.find("void adapter_tab_0("), std::string::npos);
  EXPECT_NE(isf.find("void adapter_tab_1("), std::string::npos);
}

TEST(SiteAdapter, ZeroInitializesUninitializedGlslForLoopDeclarations) {
  const std::string twigl =
      "vec3 v=vec3(1,3,7),p;\n"
      "float n,e,g,k=t*.2;\n"
      "for(float i;i++<1e2;o.rgb+=.1){\n"
      "  p=vec3((FC.xy-r*.5)/r.y*g,g);\n"
      "  for(float j;j++<9.;){\n"
      "    p+=p-v;\n"
      "  }\n"
      "  for(float a,b=1.,c;a<3.;a++){\n"
      "    g+=a+b+c;\n"
      "  }\n"
      "  for(vec2 q=vec2(1,2),w;q.x<2.;q.x++){}\n"
      "  for(n=1.;n++<4.;){}\n"
      "}\n";
  const std::string isf = adapter_isf(twigl);
  EXPECT_NE(isf.find("for(float i=float(0);i++<1e2;"), std::string::npos);
  EXPECT_NE(isf.find("for(float j=float(0);j++<9.;)"), std::string::npos);
  EXPECT_NE(isf.find("for(float a=float(0),b=1.,c=float(0);a<3.;"),
            std::string::npos);
  EXPECT_NE(isf.find("for(vec2 q=vec2(1,2),w=vec2(0);q.x<2.;"),
            std::string::npos);
  EXPECT_NE(isf.find("for(n=1.;n++<4.;)"), std::string::npos);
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
