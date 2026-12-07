// Light Wrap: wraps blurred live backdrop light around the foreground alpha rim in linear light.
// --label:Key
// --about:Bleeds background light smoothly into keyed foreground edges.
// --linear
// --picture@backdrop:Backdrop
diagnostic(off, derivative_uniformity);
struct Knobs {
  @auto resolution: vec2<f32>,
  @auto frameRect: vec4<f32>,
  @range(0, 2, 0.01, 0.85)    intensity: f32,
  @range(1, 64, 1, 18)        radius: f32,
  @range(0, 1, 0.01, 0.15)    threshold: f32,
  @range(0, 1, 0.01, 0.0)     desaturate: f32,
};
@group(0) @binding(0) var srcTex: texture_2d<f32>;
@group(0) @binding(1) var srcSamp: sampler;
@group(0) @binding(2) var backTex: texture_2d<f32>;
@group(0) @binding(3) var backSamp: sampler;
@group(0) @binding(4) var<uniform> u: Knobs;

@fragment fn main(@builtin(position) frag: vec4<f32>,
                  @location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
  let fg = textureSampleLevel(srcTex, srcSamp, uv, 0.0);
  if (fg.a <= 1e-4) { return fg; }
  let texel = 1.0 / max(u.resolution, vec2<f32>(1.0));
  let rad = max(1.0, u.radius);
  var bgSum = vec3<f32>(0.0);
  var outsideSum = 0.0;
  var weightSum = 0.0;
  // 16-tap concentric golden-angle kernel for smooth wrap falloff without banding.
  for (var i = 0; i < 16; i = i + 1) {
    let fi = f32(i) + 0.5;
    let r = sqrt(fi / 16.0) * rad;
    let ang = fi * 2.3999632;
    let off = vec2<f32>(cos(ang), sin(ang)) * r * texel;
    let q = clamp(uv + off, vec2<f32>(0.0), vec2<f32>(1.0));
    let w = 1.0 - (r / (rad + 1.0)) * 0.65;
    let aNbr = clamp(textureSampleLevel(srcTex, srcSamp, q, 0.0).a, 0.0, 1.0);
    let bg = max(textureSampleLevel(backTex, backSamp, q, 0.0).rgb, vec3<f32>(0.0));
    outsideSum = outsideSum + (1.0 - aNbr) * w;
    bgSum = bgSum + bg * (1.0 - aNbr) * w;
    weightSum = weightSum + w;
  }
  let edgeFactor = clamp(outsideSum / max(weightSum, 1e-4), 0.0, 1.0);
  var bgCol = bgSum / max(outsideSum, 1e-4);
  let lum = dot(bgCol, vec3<f32>(0.2126, 0.7152, 0.0722));
  bgCol = mix(bgCol, vec3<f32>(lum), clamp(u.desaturate, 0.0, 1.0));
  let bright = max(bgCol - vec3<f32>(u.threshold), vec3<f32>(0.0));
  let wrap = bright * edgeFactor * u.intensity * fg.a;
  return vec4<f32>(fg.rgb + wrap, fg.a);
}
