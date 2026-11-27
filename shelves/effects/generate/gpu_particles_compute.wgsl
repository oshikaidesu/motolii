// GPU Compute Particles: Persistent GPU storage buffer particle field rendered via WebGPU compute
// --label:Generate
// --about:Persistent 16,384-particle GPU compute simulation (zero CPU readback)
// --tag:compute generator time
// --compute:16384
// --track@speed:Swirl Speed,0,4,1.2,0.01
// --track@glow:Glow Radius,0.2,3,1.1,0.05
// --track@hueShift:Hue Shift,0,6.28,0.4,0.01

struct Params {
  time: f32,
  aspect: f32,
  resolution: vec2f,
  speed: f32,
  glow: f32,
  hueShift: f32,
  _pad: f32,
};

@group(0) @binding(0) var outputTex: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(1) var<uniform> knobs: Params;
@group(0) @binding(2) var<storage, read_write> state: array<vec4f>;

fn hash11(p: u32) -> f32 {
  var x = p * 747796405u + 2891336453u;
  x = ((x >> ((x >> 28u) + 4u)) ^ x) * 277803737u;
  return f32((x >> 22u) ^ x) / 4294967295.0;
}

@compute @workgroup_size(64)
fn step(@builtin(global_invocation_id) gid: vec3u) {
  let idx = gid.x;
  let n = arrayLength(&state);
  if (idx >= n) { return; }
  var p = state[idx];
  // Initialize particle ring on first frame (all zeros).
  if (p.w <= 0.0001) {
    let a = hash11(idx * 3u + 1u) * 6.2831853;
    let r = 0.12 + 0.34 * sqrt(hash11(idx * 3u + 2u));
    let sp = 0.4 + 0.9 * hash11(idx * 3u + 3u);
    p = vec4f(cos(a) * r, sin(a) * r, a, sp);
  }
  let ang = p.z + 0.018 * knobs.speed * p.w;
  let r = length(p.xy);
  let wave = 0.025 * sin(ang * 3.0 + knobs.time * 2.0 * knobs.speed);
  let nr = clamp(r + wave * 0.08, 0.08, 0.48);
  state[idx] = vec4f(cos(ang) * nr, sin(ang) * nr, ang, p.w);
}

@compute @workgroup_size(8, 8)
fn main(@builtin(global_invocation_id) gid: vec3u) {
  let dims = textureDimensions(outputTex);
  if (gid.x >= dims.x || gid.y >= dims.y) { return; }
  let uv = (vec2f(gid.xy) + 0.5) / vec2f(dims);
  let p = vec2f((uv.x - 0.5) * max(knobs.aspect, 0.5), uv.y - 0.5);

  // Sample 96 representative persistent particles from GPU storage buffer.
  var col = vec3f(0.02, 0.03, 0.07);
  let radius = 0.018 * knobs.glow;
  let stride = max(1u, arrayLength(&state) / 96u);
  for (var i = 0u; i < 96u; i = i + 1u) {
    let st = state[i * stride];
    let d = length(p - st.xy);
    let falloff = exp(-d * d / (radius * radius * 0.45));
    let phase = st.z + knobs.hueShift + knobs.time * 0.5;
    let tint = 0.55 + 0.45 * cos(vec3f(0.0, 2.094, 4.188) + phase);
    col = col + tint * falloff * 0.35;
  }
  let mapped = vec3f(1.0) - exp(-col * 1.4);
  textureStore(outputTex, vec2i(gid.xy), vec4f(mapped, 1.0));
}
