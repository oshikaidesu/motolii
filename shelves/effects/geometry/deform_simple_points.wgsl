// Simple Deform: Blender-style Bend, Twist, Taper, and Stretch 3D modifier stack in one GPU compute pass.
// --label:3d
// --about:Blender-style Bend, Twist, Taper, and Stretch 3D mesh deformer.
struct Knobs {
  @auto time: f32,
  @label("Bend")
  @range(-360, 360, 1, 60) bend: f32,
  @label("Twist")
  @range(-720, 720, 1, 0) twist: f32,
  @label("Taper")
  @range(-1, 1, 0.01, 0) taper: f32,
  @label("Stretch")
  @range(-1, 1, 0.01, 0) stretch: f32,
  @group("Advanced")
  @label("Axis (0:X 1:Y 2:Z)")
  @range(0, 2, 1, 1) axis: f32,
};
@group(0) @binding(0) var<uniform> knobs: Knobs;
@group(0) @binding(2) var<storage, read_write> shape_points: array<f32>;
@group(0) @binding(4) var<storage, read_write> shape_uvs: array<f32>;
@group(0) @binding(6) var<storage, read_write> points: array<f32>;
@group(0) @binding(8) var<storage, read_write> shape_normals: array<f32>;
@group(0) @binding(10) var<storage, read_write> normals: array<f32>;
@group(0) @binding(12) var<storage, read_write> shape_tangents: array<f32>;

fn to_local(p: vec3f, ax: i32) -> vec3f {
  if (ax == 0) { return vec3f(p.y, p.x, p.z); }
  if (ax == 2) { return vec3f(p.x, p.z, -p.y); }
  return p;
}

fn from_local(p: vec3f, ax: i32) -> vec3f {
  if (ax == 0) { return vec3f(p.y, p.x, p.z); }
  if (ax == 2) { return vec3f(p.x, -p.z, p.y); }
  return p;
}

fn deform_pos(pIn: vec3f) -> vec3f {
  let ax = i32(clamp(round(knobs.axis), 0.0, 2.0));
  var p = to_local(pIn, ax);

  // 1. Stretch (volume-preserving squash & stretch along axis)
  if (abs(knobs.stretch) > 1e-4) {
    let f = knobs.stretch;
    let radial = 1.0 - f * 0.45 * (1.0 - min(p.y * p.y, 1.0));
    p = vec3f(p.x * radial, p.y * (1.0 + f * 0.65), p.z * radial);
  }

  // 2. Taper (linear cross-section scale along axis)
  if (abs(knobs.taper) > 1e-4) {
    let sc = max(0.05, 1.0 + p.y * knobs.taper);
    p = vec3f(p.x * sc, p.y, p.z * sc);
  }

  // 3. Twist (axial rotation proportional to coordinate along axis)
  if (abs(knobs.twist) > 1e-3) {
    let ang = radians(knobs.twist) * p.y;
    let c = cos(ang);
    let s = sin(ang);
    p = vec3f(c * p.x - s * p.z, p.y, s * p.x + c * p.z);
  }

  // 4. Bend (exact circular arc bend along Y into Z)
  if (abs(knobs.bend) > 1e-3) {
    let k = radians(knobs.bend);
    let r = 1.0 / k;
    let theta = p.y * k;
    let zOff = r - p.z;
    p = vec3f(p.x, sin(theta) * zOff, r - cos(theta) * zOff);
  }

  return from_local(p, ax);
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

  let eps = 0.008;
  let p0 = deform_pos(p);
  let pU = deform_pos(p + t * eps);
  let pV = deform_pos(p + b * eps);
  let c = cross(pU - p0, pV - p0);
  let newN = select(n, normalize(c), length(c) > 1e-7);

  points[3u * i] = p0.x;
  points[3u * i + 1u] = p0.y;
  points[3u * i + 2u] = p0.z;
  normals[3u * i] = newN.x;
  normals[3u * i + 1u] = newN.y;
  normals[3u * i + 2u] = newN.z;
}
