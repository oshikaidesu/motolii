// 3D Ripple: traveling radial wave ripples across any 3D mesh surface with live normal perturbation (inspired by prinzipiell/tsl Volatile Nexus).
// --label:3d
// --about:Traveling 3D surface wave ripples with live normal recalculation.
struct Knobs {
  @auto time: f32,
  @label("Amplitude")
  @range(0, 0.5, 0.005, 0.08) amplitude: f32,
  @label("Frequency")
  @range(1, 30, 0.5, 10.0) frequency: f32,
  @label("Speed")
  @range(-10, 10, 0.1, 4.0) speed: f32,
  @label("Falloff")
  @range(0, 4, 0.05, 0.4) falloff: f32,
};
@group(0) @binding(0) var<uniform> knobs: Knobs;
@group(0) @binding(2) var<storage, read_write> shape_points: array<f32>;
@group(0) @binding(4) var<storage, read_write> shape_uvs: array<f32>;
@group(0) @binding(6) var<storage, read_write> points: array<f32>;
@group(0) @binding(8) var<storage, read_write> shape_normals: array<f32>;
@group(0) @binding(10) var<storage, read_write> normals: array<f32>;
@group(0) @binding(12) var<storage, read_write> shape_tangents: array<f32>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3u) {
  let i = id.x;
  if (3u * i + 2u >= arrayLength(&points) || 3u * i + 2u >= arrayLength(&shape_points) ||
      3u * i + 2u >= arrayLength(&shape_normals) || 4u * i + 3u >= arrayLength(&shape_tangents)) {
    return;
  }
  let p = vec3f(shape_points[3u * i], shape_points[3u * i + 1u], shape_points[3u * i + 2u]);
  let nRaw = vec3f(shape_normals[3u * i], shape_normals[3u * i + 1u], shape_normals[3u * i + 2u]);
  let n = select(vec3f(0.0, 0.0, 1.0), normalize(nRaw), length(nRaw) > 1e-5);

  let timePhase = knobs.time * knobs.speed;
  let d = length(p.xy);
  let phase = d * knobs.frequency - timePhase;
  let sn = sin(phase);
  let env = exp(-d * knobs.falloff) * knobs.amplitude;
  let p0 = p + n * (sn * env);

  var newN = n;
  if (d > 1e-5) {
    let dwdd = (cos(phase) * knobs.frequency - sn * knobs.falloff) * env;
    let g = vec3f(p.x / d * dwdd, p.y / d * dwdd, 0.0);
    // For F(p) = p + n * w(p) with fixed n, cross(J*t, J*b) == n - (g - dot(g, n)*n).
    let c = n - (g - n * dot(g, n));
    newN = select(n, normalize(c), length(c) > 1e-7);
  }

  points[3u * i] = p0.x;
  points[3u * i + 1u] = p0.y;
  points[3u * i + 2u] = p0.z;
  normals[3u * i] = newN.x;
  normals[3u * i + 1u] = newN.y;
  normals[3u * i + 2u] = newN.z;
}
