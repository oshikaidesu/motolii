// Manga Speedlines: radial comic focus lines with elliptical cutout and anime-stepped flicker.
// --label:Generate
// --tag:manga comic pv anime
// --about:Generates radial manga/anime focus speedlines with customizable density, thickness, inner cutout ellipse, stepped flicker FPS, line color, and optional transparent overlay over the source layer.
diagnostic(off, derivative_uniformity);

struct FSIn {
  @builtin(position) fragCoord: vec4<f32>,
};
struct FSOut {
  @location(0) fragColor: vec4<f32>,
};

struct Knobs {
  @auto resolution: vec2<f32>,
  @auto time: f32,
  @label("Center X")
  @range(0, 1, 0.005, 0.5) centerX: f32,
  @label("Center Y")
  @range(0, 1, 0.005, 0.5) centerY: f32,
  @label("Inner Radius")
  @range(0, 1.2, 0.01, 0.38) innerRadius: f32,
  @label("Cutout Aspect")
  @range(0.3, 2.5, 0.01, 1.0) aspect: f32,
  @label("Density")
  @range(12, 240, 1, 90) density: f32,
  @label("Thickness")
  @range(0.02, 0.95, 0.01, 0.34) thickness: f32,
  @label("Spike Variance")
  @range(0, 0.6, 0.01, 0.24) variance: f32,
  @label("Jitter FPS")
  @range(0, 60, 1, 12) jitterFps: f32,
  @label("Seed")
  @range(0, 999, 1, 7) seed: f32,
  @label("Line Color")
  @color(0.05, 0.05, 0.05) lineColor: vec3<f32>,
  @label("Overlay Source")
  @range(0, 1, 1, 1) overlaySource: f32,
  @label("Opacity")
  @range(0, 1, 0.01, 1) opacity: f32,
};

@group(0) @binding(0) var image_Texture: texture_2d<f32>;
@group(0) @binding(1) var image_Sampler: sampler;
@group(0) @binding(2) var<uniform> knobs: Knobs;

fn hash11(p_in: f32) -> f32 {
  var p = fract(p_in * 0.1031);
  p *= p + 33.33;
  p *= p + p;
  return fract(p);
}

@fragment fn main(in: FSIn) -> FSOut {
  var out: FSOut;
  let res = max(knobs.resolution, vec2<f32>(1.0));
  let uv = in.fragCoord.xy / res;
  let src = textureSample(image_Texture, image_Sampler, uv);

  let aspectRatio = res.x / res.y;
  let center = vec2<f32>(knobs.centerX, knobs.centerY);
  let delta = (uv - center) * vec2<f32>(aspectRatio, 1.0);
  let ellip = vec2<f32>(delta.x / max(knobs.aspect, 0.1), delta.y);
  let dist = length(ellip);
  let angle = atan2(delta.y, delta.x);
  let normAng = (angle + 3.14159265) / 6.2831853;

  let stepFrame = select(0.0, floor(knobs.time * knobs.jitterFps), knobs.jitterFps > 0.5);
  let density = max(knobs.density, 4.0);
  let sector = floor(normAng * density);
  let local = fract(normAng * density) - 0.5;

  let h1 = hash11(sector + stepFrame * 13.37 + knobs.seed * 7.13);
  let h2 = hash11(sector * 3.17 + stepFrame * 29.11 + knobs.seed * 19.7);
  let h3 = hash11(sector * 7.91 + stepFrame * 5.73 + knobs.seed * 41.3);

  let startR = max(0.01, knobs.innerRadius + (h1 - 0.5) * 2.0 * knobs.variance);
  let radialT = clamp((dist - startR) / max(0.05, 1.15 - startR), 0.0, 1.0);
  let halfW = knobs.thickness * 0.45 * (0.35 + 0.65 * h2) * radialT;
  let jitterShift = (h3 - 0.5) * 0.35;

  let aa = max(0.004, 1.2 / (max(dist, 0.08) * density * min(res.x, res.y) * 0.25));
  let spike = (1.0 - smoothstep(max(0.0, halfW - aa), halfW + aa, abs(local - jitterShift))) *
              smoothstep(startR, startR + 0.035, dist);
  let lineAlpha = clamp(spike * knobs.opacity, 0.0, 1.0);
  let linePremul = vec4<f32>(knobs.lineColor * lineAlpha, lineAlpha);

  if (knobs.overlaySource > 0.5) {
    out.fragColor = linePremul + src * (1.0 - lineAlpha);
  } else {
    out.fragColor = linePremul;
  }
  return out;
}
