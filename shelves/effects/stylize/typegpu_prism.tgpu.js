// TypeGPU Prism: Pure JavaScript ('use gpu') compute image filter
// --label:Stylize
// --about:TypeGPU ('use gpu') zero-copy compute filter with radial chromatic prism split
// --tag:typegpu compute filter prism chromatic
// --compute
// --track@spread:Prism Spread,0,0.08,0.025,0.001
// --track@twist:Radial Twist,-3.14,3.14,0.35,0.01

import tgpu from 'typegpu';
import * as d from 'typegpu/data';
import * as std from 'typegpu/std';

const Params = d.struct({
  time: d.f32,
  spread: d.f32,
  twist: d.f32,
  _pad: d.f32,
});

const layout = tgpu.bindGroupLayout({
  outputTex: { storageTexture: d.textureStorage2d('rgba8unorm', 'write-only') },
  inputTex: { texture: d.texture2d(d.f32) },
  inputSamp: { sampler: 'filtering' },
  knobs: { uniform: Params },
});

const rotate2d = tgpu.fn([d.vec2f, d.f32], d.vec2f)((v, angle) => {
  'use gpu';
  const c = std.cos(angle);
  const s = std.sin(angle);
  return d.vec2f(v.x * c - v.y * s, v.x * s + v.y * c);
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
  const delta = std.sub(uv, d.vec2f(0.5));
  const dist = std.length(delta);
  const dir = rotate2d(delta, layout.$.knobs.twist * dist);
  const shift = std.mul(dir, layout.$.knobs.spread * (1.0 + dist * 2.0));

  const rSample = std.textureSampleLevel(layout.$.inputTex, layout.$.inputSamp, std.add(uv, shift), 0);
  const gSample = std.textureSampleLevel(layout.$.inputTex, layout.$.inputSamp, uv, 0);
  const bSample = std.textureSampleLevel(layout.$.inputTex, layout.$.inputSamp, std.sub(uv, shift), 0);

  const outAlpha = std.max(rSample.w, std.max(gSample.w, bSample.w));
  std.textureStore(
    layout.$.outputTex,
    d.vec2i(input.gid.xy),
    d.vec4f(rSample.x, gSample.y, bSample.z, outAlpha),
  );
});

export default tgpu.resolve([main]);
