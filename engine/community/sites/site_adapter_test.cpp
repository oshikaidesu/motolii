// Verifies regex-free site_adapter format detection, Three.js import rewriting,
// and Shadertoy/Bonzomatic/twigl/GLSL Sandbox ISF wrapping.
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

}  // namespace
}  // namespace motolii
