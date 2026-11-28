// TypeGPU Wave: Live hot-reload TypeGPU shader compiled to WebGPU compute WGSL
// --label:Generate
// --about:TypeGPU (d.struct + tgpu.fn + tgpu.computeFn + tgpu.resolve) compute shader
// --tag:typegpu compute generator time
// --compute
// --track@speed:Wave Speed,0,5,1.4,0.01
// --track@bands:Frequency,1,16,6,0.1
// --track@chroma:Color Shift,0,6.28,0.8,0.01

import tgpu from 'typegpu';
import * as d from 'typegpu/data';

const Params = d.struct({
  time: d.f32,
  aspect: d.f32,
  resolution: d.vec2f,
  speed: d.f32,
  bands: d.f32,
  chroma: d.f32,
  _pad: d.f32,
}).$name('Params');

const iridPalette = tgpu.fn([d.f32], d.vec3f)`(x: f32) -> vec3f {
  return 0.52 + 0.48 * cos(vec3f(0.0, 2.094, 4.188) + x);
}`.$name('iridPalette');

const main = tgpu.computeFn({
  in: { gid: d.builtin.globalInvocationId },
  workgroupSize: [8, 8, 1],
})`{
  let dims = textureDimensions(outputTex);
  if (in.gid.x >= dims.x || in.gid.y >= dims.y) { return; }
  let uv = (vec2f(in.gid.xy) + 0.5) / vec2f(dims);
  let p = vec2f((uv.x - 0.5) * max(knobs.aspect, 0.5), uv.y - 0.5);
  let r = length(p);
  let a = atan2(p.y, p.x);
  let t = knobs.time * knobs.speed;
  let ripple = sin(r * knobs.bands * 3.14159 - t * 3.0 + sin(a * 4.0 + t));
  let ribbon = smoothstep(-0.2, 0.85, ripple);
  let tint = iridPalette(r * 5.0 - t + knobs.chroma + a);
  let glow = exp(-r * 2.2) * 0.45;
  let col = tint * (0.25 + 0.75 * ribbon) + vec3f(glow);
  textureStore(outputTex, vec2i(in.gid.xy), vec4f(clamp(col, vec3f(0.0), vec3f(1.0)), 1.0));
}`.$name('main').$uses({ iridPalette });

export default tgpu.resolve({
  externals: { Params },
  template: `
@group(0) @binding(0) var outputTex: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(1) var<uniform> knobs: Params;
`,
}) + '\n\n' + tgpu.resolve([main]);
