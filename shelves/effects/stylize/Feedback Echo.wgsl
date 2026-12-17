// Feedback Echo: 1-pass WGSL frame feedback trail with zoom, spin, and drift.
// --label:Stylize
// --about:Trails the previous frame behind the live layer using Motolii's single-line // --feedback buffer.
// --feedback:60
// --spill
// --bypass:decay

struct Knobs {
  @auto aspect: f32,
  @range(0, 0.98, 0.01, 0.84)    decay: f32,
  @range(0.9, 1.1, 0.001, 1.012) zoom: f32,
  @range(-15, 15, 0.1, 0)        spin: f32,
  @range(-0.05, 0.05, 0.001, 0)  shiftX: f32,
  @range(-0.05, 0.05, 0.001, 0)  shiftY: f32,
};

@group(0) @binding(0) var image: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;
@group(0) @binding(2) var prev: texture_2d<f32>;
@group(0) @binding(3) var prevNear: sampler;
@group(0) @binding(4) var<uniform> k: Knobs;

@fragment fn main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let cur = textureSampleLevel(image, near, uv, 0.0);
  if (k.decay <= 0.0) { return cur; }

  let aspect = max(k.aspect, 0.001);
  let rad = k.spin * 0.0174532925;
  let ca = cos(rad);
  let sa = sin(rad);
  var p = (uv - vec2f(0.5)) / max(k.zoom, 0.1);
  p.x *= aspect;
  p = vec2f(p.x * ca - p.y * sa, p.x * sa + p.y * ca);
  p.x /= aspect;
  let prevUv = p + vec2f(0.5) - vec2f(k.shiftX, k.shiftY);

  let trail = textureSampleLevel(prev, prevNear, prevUv, 0.0) * k.decay;
  return cur + trail * (1.0 - cur.a);
}
