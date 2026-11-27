// Inflate: pushes 3D mesh vertices outward like a balloon with spherical bulge, pinch, and breathing pulse (normal-preserving).
// --label:3d
// --about:Inflates any 3D mesh or plane along its normals like a balloon.
struct Knobs {
  @auto time: f32,
  @label("Inflate")
  @range(-0.5, 1.5, 0.01, 0.22) amount: f32,
  @label("Bulge")
  @range(-1, 2, 0.01, 0.25) bulge: f32,
  @label("Pulse")
  @range(0, 0.5, 0.01, 0.0) pulse: f32,
  @label("Speed")
  @range(0, 6, 0.05, 1.5) speed: f32,
  @group("Advanced")
  @label("Pinch")
  @range(-1, 1, 0.01, 0.0) pinch: f32,
};
@group(0) @binding(0) var<uniform> knobs: Knobs;
@group(0) @binding(2) var<storage, read_write> shape_points: array<f32>;
@group(0) @binding(4) var<storage, read_write> shape_uvs: array<f32>;
@group(0) @binding(6) var<storage, read_write> points: array<f32>;
@group(0) @binding(8) var<storage, read_write> shape_normals: array<f32>;
@group(0) @binding(10) var<storage, read_write> normals: array<f32>;
@group(0) @binding(12) var<storage, read_write> shape_tangents: array<f32>;

fn deform_pos(p: vec3f, n: vec3f) -> vec3f {
  let breathe = sin(knobs.time * knobs.speed * 6.2831853 * 0.5) * knobs.pulse;
  let r = length(p);
  let radial = select(n, p / r, r > 1e-4);
  // Smooth balloon dome: center puffs strongly, edges tighten gently with pinch.
  let dome = 1.0 / (1.0 + r * r * 1.4);
  let belt = exp(-p.y * p.y * 6.0) * knobs.pinch;
  let outN = knobs.amount + breathe;
  let outR = knobs.bulge * dome - belt;
  return p + n * outN + radial * outR;
}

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

  let rawT = vec3f(shape_tangents[4u * i], shape_tangents[4u * i + 1u], shape_tangents[4u * i + 2u]);
  var t = rawT - n * dot(rawT, n);
  if (length(t) < 1e-4) {
    let refAxis = select(vec3f(1.0, 0.0, 0.0), vec3f(0.0, 1.0, 0.0), abs(n.x) > 0.9);
    t = cross(refAxis, n);
  }
  t = normalize(t);
  let b = normalize(cross(n, t));

  let eps = 0.01;
  let p0 = deform_pos(p, n);
  let pU = deform_pos(p + t * eps, n);
  let pV = deform_pos(p + b * eps, n);
  let c = cross(pU - p0, pV - p0);
  let newN = select(n, normalize(c), length(c) > 1e-7);

  points[3u * i] = p0.x;
  points[3u * i + 1u] = p0.y;
  points[3u * i + 2u] = p0.z;
  normals[3u * i] = newN.x;
  normals[3u * i + 1u] = newN.y;
  normals[3u * i + 2u] = newN.z;
}
