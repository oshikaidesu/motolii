// Matte Merge: combines an external layer or shared `field:<name>` matte branch onto linear RGB.
// --label:Key
// --about:Applies a separate matte layer or shared Field bus to foreground alpha in linear RGBA16F.
// --linear
// --alpha
// --picture@matte:Matte
diagnostic(off, derivative_uniformity);
struct Knobs {
  @auto resolution: vec2<f32>,
  @auto frameRect: vec4<f32>,
  @range(0, 2, 1, 0)                 mode: f32,
  @toggle(0)                         invert: f32,
  @range(0, 1, 0.01, 1.0)            mixAmount: f32,
};
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var matteTex: texture_2d<f32>;
@group(0) @binding(3) var matteSamp: sampler;
@group(0) @binding(4) var<uniform> u: Knobs;

@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let fg = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  let mc = textureSampleLevel(matteTex, matteSamp, uv, 0.0);
  let lum = dot(max(mc.rgb, vec3<f32>(0.0)), vec3<f32>(0.2126, 0.7152, 0.0722));
  var m = clamp(select(mc.a, lum, max(mc.r, max(mc.g, mc.b)) > 1e-4), 0.0, 1.0);
  if (u.invert > 0.5) { m = 1.0 - m; }
  let fgA = clamp(fg.a, 0.0, 1.0);
  let fgRgb = select(vec3<f32>(0.0), fg.rgb / max(fgA, 1e-4), fgA > 1e-4);
  let mode = i32(u.mode + 0.5);
  var nextA = m;
  if (mode == 1) { nextA = fgA * m; }
  else if (mode == 2) { nextA = 1.0 - (1.0 - fgA) * (1.0 - m); }
  let outA = mix(fgA, clamp(nextA, 0.0, 1.0), clamp(u.mixAmount, 0.0, 1.0));
  return vec4<f32>(fgRgb * outA, outA);
}
