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

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3u) {
  let i = id.x;
  if (3u * i + 2u >= arrayLength(&points) || 3u * i + 2u >= arrayLength(&shape_points) ||
      3u * i + 2u >= arrayLength(&shape_normals) || 4u * i + 3u >= arrayLength(&shape_tangents)) {
    return;
  }
  let pIn = vec3f(shape_points[3u * i], shape_points[3u * i + 1u], shape_points[3u * i + 2u]);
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

  let ax = i32(clamp(round(knobs.axis), 0.0, 2.0));
  let doStretch = abs(knobs.stretch) > 1e-4;
  let doTaper = abs(knobs.taper) > 1e-4;
  let doTwist = abs(knobs.twist) > 1e-3;
  let doBend = abs(knobs.bend) > 1e-3;
  let twistRad = radians(knobs.twist);
  let bendK = radians(knobs.bend);
  let bendR = select(0.0, 1.0 / bendK, doBend);

  var p = to_local(pIn, ax);
  var dU = to_local(t, ax);
  var dV = to_local(b, ax);

  // 1. Stretch (volume-preserving squash & stretch along axis)
  if (doStretch) {
    let f = knobs.stretch;
    let y2 = p.y * p.y;
    let radial = 1.0 - f * 0.45 * (1.0 - min(y2, 1.0));
    let dRadDy = select(0.0, f * 0.9 * p.y, y2 < 1.0);
    let yScale = 1.0 + f * 0.65;
    dU = vec3f(dU.x * radial + p.x * dRadDy * dU.y, dU.y * yScale, dU.z * radial + p.z * dRadDy * dU.y);
    dV = vec3f(dV.x * radial + p.x * dRadDy * dV.y, dV.y * yScale, dV.z * radial + p.z * dRadDy * dV.y);
    p = vec3f(p.x * radial, p.y * yScale, p.z * radial);
  }

  // 2. Taper (linear cross-section scale along axis)
  if (doTaper) {
    let rawSc = 1.0 + p.y * knobs.taper;
    let sc = max(0.05, rawSc);
    let dScDy = select(0.0, knobs.taper, rawSc > 0.05);
    dU = vec3f(dU.x * sc + p.x * dScDy * dU.y, dU.y, dU.z * sc + p.z * dScDy * dU.y);
    dV = vec3f(dV.x * sc + p.x * dScDy * dV.y, dV.y, dV.z * sc + p.z * dScDy * dV.y);
    p = vec3f(p.x * sc, p.y, p.z * sc);
  }

  // 3. Twist (axial rotation proportional to coordinate along axis)
  if (doTwist) {
    let ang = twistRad * p.y;
    let c = cos(ang);
    let s = sin(ang);
    let px = c * p.x - s * p.z;
    let pz = s * p.x + c * p.z;
    dU = vec3f(c * dU.x - s * dU.z - pz * twistRad * dU.y, dU.y, s * dU.x + c * dU.z + px * twistRad * dU.y);
    dV = vec3f(c * dV.x - s * dV.z - pz * twistRad * dV.y, dV.y, s * dV.x + c * dV.z + px * twistRad * dV.y);
    p = vec3f(px, p.y, pz);
  }

  // 4. Bend (exact circular arc bend along Y into Z)
  if (doBend) {
    let theta = p.y * bendK;
    let cs = cos(theta);
    let sn = sin(theta);
    let zOff = bendR - p.z;
    let kz = bendK * zOff;
    dU = vec3f(dU.x, cs * kz * dU.y - sn * dU.z, sn * kz * dU.y + cs * dU.z);
    dV = vec3f(dV.x, cs * kz * dV.y - sn * dV.z, sn * kz * dV.y + cs * dV.z);
    p = vec3f(p.x, sn * zOff, bendR - cs * zOff);
  }

  let p0 = from_local(p, ax);
  let c = cross(from_local(dU, ax), from_local(dV, ax));
  let newN = select(n, normalize(c), length(c) > 1e-7);

  points[3u * i] = p0.x;
  points[3u * i + 1u] = p0.y;
  points[3u * i + 2u] = p0.z;
  normals[3u * i] = newN.x;
  normals[3u * i + 1u] = newN.y;
  normals[3u * i + 2u] = newN.z;
}
