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
import tgpu from 'typegpu';
import * as d from 'typegpu/data';
import * as std from 'typegpu/std';

const Params = d.struct({
  time: d.f32,
  resolution: d.vec2f,
  speed: d.f32,
}).$name('Params');

const palette = tgpu.fn([d.f32], d.vec3f)`(t: f32) -> vec3f {
  return 0.5 + 0.5 * cos(vec3f(0.0, 2.0, 4.0) + t);
}`.$name('palette');

const main = tgpu.computeFn({
  in: { gid: d.builtin.globalInvocationId },
  workgroupSize: [8, 8, 1],
})`{
  let dims = textureDimensions(outputTex);
  if (in.gid.x >= dims.x || in.gid.y >= dims.y) { return; }
  let c = palette(knobs.time * knobs.speed);
  textureStore(outputTex, vec2i(in.gid.xy), vec4f(c, 1.0));
}`.$name('main').$uses({ palette });

// Sanity-check that real typegpu/std is also importable.
if (typeof std.sin !== 'function') throw new Error('missing std.sin');

export default tgpu.resolve({
  externals: { Params },
  template: `
@group(0) @binding(0) var outputTex: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(1) var<uniform> knobs: Params;
`,
}) + '\n\n' + tgpu.resolve([main]);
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
