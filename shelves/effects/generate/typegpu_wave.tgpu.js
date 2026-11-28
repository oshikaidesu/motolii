// TypeGPU Wave: Pure JavaScript ('use gpu') TypeGPU compute shader
// --label:Generate
// --about:TypeGPU ('use gpu' + d.struct + tgpu.bindGroupLayout + std) compute generator
// --tag:typegpu compute generator time
// --compute
// --track@speed:Wave Speed,0,5,1.4,0.01
// --track@bands:Frequency,1,16,6,0.1
// --track@chroma:Color Shift,0,6.28,0.8,0.01

import tgpu from 'typegpu';
import * as d from 'typegpu/data';
import * as std from 'typegpu/std';

const Params = d.struct({
  time: d.f32,
  aspect: d.f32,
  resolution: d.vec2f,
  speed: d.f32,
  bands: d.f32,
  chroma: d.f32,
  _pad: d.f32,
});

const layout = tgpu.bindGroupLayout({
  outputTex: { storageTexture: d.textureStorage2d('rgba8unorm', 'write-only') },
  knobs: { uniform: Params },
});

const iridPalette = tgpu.fn([d.f32], d.vec3f)((x) => {
  'use gpu';
  return std.add(
    d.vec3f(0.52),
    std.mul(0.48, std.cos(std.add(d.vec3f(0.0, 2.094, 4.188), x))),
  );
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
  const p = d.vec2f((uv.x - 0.5) * std.max(layout.$.knobs.aspect, 0.5), uv.y - 0.5);
  const r = std.length(p);
  const a = std.atan2(p.y, p.x);
  const t = layout.$.knobs.time * layout.$.knobs.speed;
  const ripple = std.sin(r * layout.$.knobs.bands * 3.14159 - t * 3.0 + std.sin(a * 4.0 + t));
  const ribbon = std.smoothstep(-0.2, 0.85, ripple);
  const tint = iridPalette(r * 5.0 - t + layout.$.knobs.chroma + a);
  const glow = std.exp(-r * 2.2) * 0.45;
  const col = std.add(std.mul(tint, 0.25 + 0.75 * ribbon), d.vec3f(glow));
  std.textureStore(
    layout.$.outputTex,
    d.vec2i(input.gid.xy),
    d.vec4f(std.clamp(col, d.vec3f(0.0), d.vec3f(1.0)), 1.0),
  );
});

export default tgpu.resolve([main]);
