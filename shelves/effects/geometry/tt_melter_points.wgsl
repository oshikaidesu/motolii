// Melter: tsl-textures Melter by Pavel Boytchev (MIT, github.com/boytchev/tsl-textures) adapted for Motolii GPU 3D deformer stack with normal recalculation.
// --label:3d
// --about:Melts and drips a 3D mesh downward with noisy organic flow.
struct Knobs {
  @auto time: f32,
  @label("Melt")
  @range(0, 2, 0.01, 0.45) amount: f32,
  @label("Drip Scale")
  @range(0.5, 8, 0.05, 2.5) scale: f32,
  @label("Softness")
  @range(0.5, 8, 0.1, 2.5) softness: f32,
  @label("Flow Speed")
  @range(0, 4, 0.05, 0.5) speed: f32,
};
@group(0) @binding(0) var<uniform> knobs: Knobs;
@group(0) @binding(2) var<storage, read_write> shape_points: array<f32>;
@group(0) @binding(4) var<storage, read_write> shape_uvs: array<f32>;
@group(0) @binding(6) var<storage, read_write> points: array<f32>;
@group(0) @binding(8) var<storage, read_write> shape_normals: array<f32>;
@group(0) @binding(10) var<storage, read_write> normals: array<f32>;
@group(0) @binding(12) var<storage, read_write> shape_tangents: array<f32>;

fn hash3(p: vec3f) -> f32 {
  var q = fract(p * 0.1031);
  q = q + dot(q, q.yzx + 33.33);
  return fract((q.x + q.y) * q.z);
}

fn noise3(p: vec3f) -> f32 {
  let i = floor(p);
  let f = fract(p);
  let u = f * f * (3.0 - 2.0 * f);
  let n000 = hash3(i + vec3f(0.0, 0.0, 0.0));
  let n100 = hash3(i + vec3f(1.0, 0.0, 0.0));
  let n010 = hash3(i + vec3f(0.0, 1.0, 0.0));
  let n110 = hash3(i + vec3f(1.0, 1.0, 0.0));
  let n001 = hash3(i + vec3f(0.0, 0.0, 1.0));
  let n101 = hash3(i + vec3f(1.0, 0.0, 1.0));
  let n011 = hash3(i + vec3f(0.0, 1.0, 1.0));
  let n111 = hash3(i + vec3f(1.0, 1.0, 1.0));
  let nx00 = mix(n000, n100, u.x);
  let nx10 = mix(n010, n110, u.x);
  let nx01 = mix(n001, n101, u.x);
  let nx11 = mix(n011, n111, u.x);
  let nxy0 = mix(nx00, nx10, u.y);
  let nxy1 = mix(nx01, nx11, u.y);
  return mix(nxy0, nxy1, u.z);
}

fn deform_pos(p: vec3f, n: vec3f) -> vec3f {
  let flow = noise3(vec3f(p.x * knobs.scale, p.y * knobs.scale * 0.5 + knobs.time * knobs.speed, p.z * knobs.scale));
  // Bottom-facing and lower surfaces drip downward and spread into a puddle.
  let downWeight = pow(max(0.0, -n.y * 0.5 + 0.5), knobs.softness);
  let drop = knobs.amount * flow * downWeight;
  let puddle = max(0.0, -p.y) * knobs.amount * 0.35;
  return vec3f(p.x * (1.0 + puddle), p.y - drop, p.z * (1.0 + puddle));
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
