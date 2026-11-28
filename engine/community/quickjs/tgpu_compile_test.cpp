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
});

const palette = tgpu.fn([d.f32], d.vec3f)`(t: f32) -> vec3f {
  return 0.5 + 0.5 * cos(vec3f(0.0, 2.0, 4.0) + t);
}`;

const main = tgpu.computeFn({
  in: { gid: d.builtin.globalInvocationId },
  workgroupSize: [8, 8, 1],
})`{
  let dims = textureDimensions(outputTex);
  if (in.gid.x >= dims.x || in.gid.y >= dims.y) { return; }
  let c = palette(knobs.time * knobs.speed);
  textureStore(outputTex, vec2i(in.gid.xy), vec4f(c, 1.0));
}`.$uses({ palette });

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

TEST(TypeGpuCompile, TranspilesPureJsUseGpuFunctionsToWgsl) {
  const auto path =
      std::filesystem::temp_directory_path() / "motolii_test_use_gpu.tgpu.js";
  {
    std::ofstream out(path);
    out << R"(// Pure JS TypeGPU 'use gpu' test
// --track@strength:Strength,0,1,0.5,0.01
// --compute
import tgpu from 'typegpu';
import * as d from 'typegpu/data';
import * as std from 'typegpu/std';

const Params = d.struct({
  time: d.f32,
  strength: d.f32,
});

const layout = tgpu.bindGroupLayout({
  outputTex: { storageTexture: d.textureStorage2d('rgba8unorm', 'write-only') },
  inputTex: { texture: d.texture2d(d.f32) },
  inputSamp: { sampler: 'filtering' },
  knobs: { uniform: Params },
});

const tint = tgpu.fn([d.vec3f, d.f32], d.vec3f)((rgb, amt) => {
  'use gpu';
  return std.mix(rgb, std.sub(d.vec3f(1.0), rgb), amt);
});

const main = tgpu.computeFn({
  in: { gid: d.builtin.globalInvocationId },
  workgroupSize: [8, 8, 1],
})((input) => {
  'use gpu';
  const dims = std.textureDimensions(layout.$.outputTex);
  if (input.gid.x >= dims.x || input.gid.y >= dims.y) {
    return;
  }
  const uv = std.div(std.add(d.vec2f(input.gid.xy), d.vec2f(0.5)), d.vec2f(dims));
  const src = std.textureSampleLevel(layout.$.inputTex, layout.$.inputSamp, uv, 0);
  const col = tint(src.xyz, layout.$.knobs.strength);
  std.textureStore(layout.$.outputTex, d.vec2i(input.gid.xy), d.vec4f(col, src.w));
});

export default tgpu.resolve([main]);
)";
  }
  std::string why;
  const std::string wgsl = tgpu_compile_wgsl(path.generic_string(), why);
  std::filesystem::remove(path);
  ASSERT_TRUE(why.empty()) << why;
  EXPECT_NE(wgsl.find("struct Params"), std::string::npos);
  EXPECT_NE(wgsl.find("fn tint("), std::string::npos);
  EXPECT_NE(wgsl.find("@compute @workgroup_size(8, 8, 1) fn main("),
            std::string::npos);
  EXPECT_NE(wgsl.find("textureSampleLevel(inputTex, inputSamp"),
            std::string::npos);
  EXPECT_NE(wgsl.find("textureStore(outputTex"), std::string::npos);
}

}  // namespace
}  // namespace motolii
