// Depth Scanner: 3D depth-buffer silhouette outlines + animated Z scanner pulse
// --depth
// --track@scanZ:Scan Distance,0.5,25,6.0,0.05
// --track@band:Band Width,0.05,4,0.45,0.01
// --track@outline:Outline Strength,0,2,1.2,0.05
// --track@speed:Auto Speed,0,6,2.0,0.05

struct Params {
  time: f32,
  resolution: vec2f,
  cameraNear: f32,
  cameraFar: f32,
  scanZ: f32,
  band: f32,
  outline: f32,
  speed: f32,
};

@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var depthTex: texture_depth_2d;
@group(0) @binding(3) var depthSamp: sampler_comparison;
@group(0) @binding(4) var<uniform> p: Params;

fn linear_depth(uv: vec2f) -> f32 {
  let dims = vec2f(textureDimensions(depthTex));
  let xy = clamp(vec2i(uv * dims), vec2i(0), vec2i(dims) - vec2i(1));
  let raw = textureLoad(depthTex, xy, 0);
  // Filament uses reversed-Z infinite far plane (near / max(raw, 1e-6)).
  return p.cameraNear / max(raw, 1e-6);
}

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let base = textureSampleLevel(source, samp, uv, 0.0);
  let z = linear_depth(uv);
  let px = vec2f(1.0) / max(p.resolution, vec2f(1.0));
  let zx = linear_depth(uv + vec2f(px.x, 0.0));
  let zy = linear_depth(uv + vec2f(0.0, px.y));
  let edge = smoothstep(0.06, 0.35, (abs(z - zx) + abs(z - zy)) / max(z * 0.15, 0.05));

  let scanTarget = p.scanZ + sin(p.time * p.speed) * 2.5 * step(0.01, p.speed);
  let pulse = exp(-pow((z - scanTarget) / max(p.band, 0.02), 2.0)) * step(z, 100.0);

  let cyan = vec3f(0.15, 0.95, 1.0);
  let hot = vec3f(1.0, 0.25, 0.65);
  var rgb = base.rgb;
  rgb = mix(rgb, cyan, clamp(edge * p.outline * 0.85, 0.0, 1.0) * step(z, 100.0));
  rgb += hot * pulse * 0.85;
  return vec4f(rgb, base.a);
}
