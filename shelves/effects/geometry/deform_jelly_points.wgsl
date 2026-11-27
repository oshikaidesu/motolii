// Jelly Wobble: squishy 3-octave 3D noise + breathing + squash deformer (inspired by prinzipiell/tsl Silicon Jelly).
// --label:3d
// --about:Organic jelly wobble, breathing, and squishy 3D noise displacement.
struct Knobs {
  @auto time: f32,
  @label("Wobble")
  @range(0, 1, 0.01, 0.22) wobble: f32,
  @label("Scale")
  @range(0.3, 8, 0.05, 2.2) scale: f32,
  @label("Speed")
  @range(0, 5, 0.05, 1.2) speed: f32,
  @label("Squash")
  @range(0, 0.5, 0.01, 0.08) squash: f32,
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
  return mix(nxy0, nxy1, u.z) * 2.0 - 1.0;
}

fn deform_pos(p: vec3f, n: vec3f) -> vec3f {
  let t = knobs.time * knobs.speed;
  let np = p * knobs.scale;
  let n1 = noise3(np + vec3f(t * 0.6, t * 0.4, -t * 0.5)) * 0.55;
  let n2 = noise3(np * 2.3 + vec3f(-t * 0.9, t * 1.1, t * 0.7) + 7.0) * 0.25;
  let n3 = noise3(np * 4.7 + vec3f(t * 1.4, -t * 1.2, t * 0.8) + 13.0) * 0.12;
  let breathe = sin(t * 2.4 + p.y * 3.0) * 0.18;
  let disp = (n1 + n2 + n3 + breathe) * knobs.wobble;
  var out = p + n * disp;
  let sq = sin(t * 3.0) * knobs.squash;
  out.y = out.y * (1.0 + sq);
  out.x = out.x * (1.0 - sq * 0.5);
  out.z = out.z * (1.0 - sq * 0.5);
  return out;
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
