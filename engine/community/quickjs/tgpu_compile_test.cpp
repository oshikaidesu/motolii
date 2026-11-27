#include <gtest/gtest.h>

#include <filesystem>
#include <fstream>

#include "community/quickjs/tgpu_compile.h"

namespace motolii {
namespace {

TEST(TypeGpuCompile, CompilesStructFnAndComputeToWgsl) {
  const auto path =
      std::filesystem::temp_directory_path() / "motolii_test_wave.tgpu.js";
  {
    std::ofstream out(path);
    out << R"(// Test Wave: TypeGPU test
// --track@speed:Speed,0,5,1,0.01
// --compute
import tgpu, { d } from 'typegpu';

const Params = d.struct({
  time: d.f32,
  resolution: d.vec2f,
  speed: d.f32,
});

const palette = tgpu.fn([d.f32], d.vec3f)`(t: f32) -> vec3f {
  return 0.5 + 0.5 * cos(vec3f(0.0, 2.0, 4.0) + t);
}`;

const main = tgpu.computeFn({ workgroupSize: [8, 8, 1] })`
  let dims = textureDimensions(outputTex);
  if (gid.x >= dims.x || gid.y >= dims.y) { return; }
  let c = palette(knobs.time * knobs.speed);
  textureStore(outputTex, vec2i(gid.xy), vec4f(c, 1.0));
`;

export default tgpu.resolve({
  externals: { Params, palette, main },
  template: `
@group(0) @binding(0) var outputTex: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(1) var<uniform> knobs: Params;
`,
});
)";
  }
  EXPECT_TRUE(tgpu_is(path.generic_string()));
  std::string why;
  const std::string wgsl = tgpu_compile_wgsl(path.generic_string(), why);
  std::filesystem::remove(path);
  ASSERT_TRUE(why.empty()) << why;
  EXPECT_NE(wgsl.find("// --track@speed:Speed,0,5,1,0.01"), std::string::npos);
  EXPECT_NE(wgsl.find("struct Params"), std::string::npos);
  EXPECT_NE(wgsl.find("fn palette(t: f32) -> vec3f"), std::string::npos);
  EXPECT_NE(wgsl.find("@compute @workgroup_size(8, 8, 1)"), std::string::npos);
  EXPECT_NE(wgsl.find("textureStore(outputTex"), std::string::npos);
}

}  // namespace
}  // namespace motolii
