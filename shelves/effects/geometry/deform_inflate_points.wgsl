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

  let breathe = sin(knobs.time * knobs.speed * 3.14159265) * knobs.pulse;
  let outN = knobs.amount + breathe;
  let r = length(p);
  // Smooth balloon dome: center puffs strongly, edges tighten gently with pinch.
  let dome = 1.0 / (1.0 + r * r * 1.4);
  let belt = exp(-p.y * p.y * 6.0) * knobs.pinch;
  let outR = knobs.bulge * dome - belt;

  var p0: vec3f;
  var newN = n;
  if (r > 1e-4) {
    let invR = 1.0 / r;
    let radial = p * invR;
    p0 = p + n * outN + radial * outR;

    let rawT = vec3f(shape_tangents[4u * i], shape_tangents[4u * i + 1u], shape_tangents[4u * i + 2u]);
    var t = rawT - n * dot(rawT, n);
    if (length(t) < 1e-4) {
      let refAxis = select(vec3f(1.0, 0.0, 0.0), vec3f(0.0, 1.0, 0.0), abs(n.x) > 0.9);
      t = cross(refAxis, n);
    }
    t = normalize(t);
    let b = normalize(cross(n, t));

    let outR_r = outR * invR;
    let scaleV = 1.0 + outR_r;
    let kRad = -2.8 * knobs.bulge * r * dome * dome - outR_r;
    let kY = 12.0 * p.y * belt;
    let dU = t * scaleV + radial * (kRad * dot(radial, t) + kY * t.y);
    let dV = b * scaleV + radial * (kRad * dot(radial, b) + kY * b.y);
    let c = cross(dU, dV);
    newN = select(n, normalize(c), length(c) > 1e-7);
  } else {
    p0 = p + n * (outN + outR);
  }

  points[3u * i] = p0.x;
  points[3u * i + 1u] = p0.y;
  points[3u * i + 2u] = p0.z;
  normals[3u * i] = newN.x;
  normals[3u * i + 1u] = newN.y;
  normals[3u * i + 2u] = newN.z;
}
