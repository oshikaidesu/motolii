// SDF Neon: uses the layer's GPU Jump-Flood Signed Distance Field
// --sdf
// --alpha
// --pad:48
// --track@rings:Contour Rings,1,12,4.0,0.1
// --track@width:Line Width,0.5,16,3.5,0.1
// --track@speed:Pulse Speed,0,8,2.5,0.1
// --track@glow:Glow Strength,0,3,1.6,0.05

struct Params {
  time: f32,
  rings: f32,
  width: f32,
  speed: f32,
  glow: f32,
};

@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var sdfTex: texture_2d<f32>;
@group(0) @binding(3) var sdfSamp: sampler;
@group(0) @binding(4) var<uniform> p: Params;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let base = textureSampleLevel(source, samp, uv, 0.0);
  // Signed distance in pixels (>0 inside, <0 outside, 0 on outline).
  let dist = textureSampleLevel(sdfTex, sdfSamp, uv, 0.0).r;

  // Crisp edge rim + soft outer halo fading cleanly to 0 before the pad border.
  let edge = exp(-abs(dist) / max(p.width, 0.5)) * smoothstep(-36.0, -4.0, dist);
  let halo = exp(-max(-dist, 0.0) / 10.0) * smoothstep(-36.0, -2.0, dist) * 0.55;
  let wave = 0.5 + 0.5 * sin(dist * 0.25 * p.rings - p.time * p.speed);
  let contour = pow(wave, 6.0) * smoothstep(0.0, 2.0, dist);

  let cyan = vec3f(0.1, 0.95, 1.0);
  let magenta = vec3f(1.0, 0.2, 0.75);
  let neon = (cyan * (edge + halo) + magenta * contour) * p.glow;
  let rgb = base.rgb * 0.35 + neon;
  let alpha = clamp(max(base.a, max(edge, halo)), 0.0, 1.0);
  return vec4f(rgb * alpha, alpha);
}
