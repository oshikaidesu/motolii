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

// Returns vec4f(value, dval/dx, dval/dy, dval/dz) from a single 8-corner hash evaluation.
fn noise3_grad(p: vec3f) -> vec4f {
  let i = floor(p);
  let f = fract(p);
  let u = f * f * (3.0 - 2.0 * f);
  let du = 6.0 * f * (1.0 - f);
  let n000 = hash3(i + vec3f(0.0, 0.0, 0.0));
  let n100 = hash3(i + vec3f(1.0, 0.0, 0.0));
  let n010 = hash3(i + vec3f(0.0, 1.0, 0.0));
  let n110 = hash3(i + vec3f(1.0, 1.0, 0.0));
  let n001 = hash3(i + vec3f(0.0, 0.0, 1.0));
  let n101 = hash3(i + vec3f(1.0, 0.0, 1.0));
  let n011 = hash3(i + vec3f(0.0, 1.0, 1.0));
  let n111 = hash3(i + vec3f(1.0, 1.0, 1.0));
  let k0 = n000;
  let k1 = n100 - n000;
  let k2 = n010 - n000;
  let k3 = n001 - n000;
  let k4 = n000 - n100 - n010 + n110;
  let k5 = n000 - n010 - n001 + n011;
  let k6 = n000 - n100 - n001 + n101;
  let k7 = -n000 + n100 + n010 - n110 + n001 - n101 - n011 + n111;
  let raw = k0 + k1 * u.x + k2 * u.y + k3 * u.z +
            k4 * u.x * u.y + k5 * u.y * u.z + k6 * u.z * u.x +
            k7 * u.x * u.y * u.z;
  let grad = 2.0 * du * vec3f(
    k1 + k4 * u.y + k6 * u.z + k7 * u.y * u.z,
    k2 + k5 * u.z + k4 * u.x + k7 * u.z * u.x,
    k3 + k6 * u.x + k5 * u.y + k7 * u.x * u.y
  );
  return vec4f(raw * 2.0 - 1.0, grad);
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

  let t = knobs.time * knobs.speed;
  let sq = sin(t * 3.0) * knobs.squash;
  let sqScale = vec3f(1.0 - sq * 0.5, 1.0 + sq, 1.0 - sq * 0.5);
  let cofSq = vec3f(sqScale.y * sqScale.z, sqScale.z * sqScale.x, sqScale.x * sqScale.y);
  let off1 = vec3f(t * 0.6, t * 0.4, -t * 0.5);
  let off2 = vec3f(-t * 0.9, t * 1.1, t * 0.7) + 7.0;
  let off3 = vec3f(t * 1.4, -t * 1.2, t * 0.8) + 13.0;

  let np = p * knobs.scale;
  let g1 = noise3_grad(np + off1);
  let g2 = noise3_grad(np * 2.3 + off2);
  let g3 = noise3_grad(np * 4.7 + off3);
  let breatheAng = t * 2.4 + p.y * 3.0;
  let breathe = sin(breatheAng) * 0.18;
  let disp = (g1.x * 0.55 + g2.x * 0.25 + g3.x * 0.12 + breathe) * knobs.wobble;
  let p0 = (p + n * disp) * sqScale;

  let gNoise = (g1.yzw * 0.55 + g2.yzw * (0.25 * 2.3) + g3.yzw * (0.12 * 4.7)) * knobs.scale;
  let gDisp = (gNoise + vec3f(0.0, cos(breatheAng) * 0.54, 0.0)) * knobs.wobble;
  // Cofactor of diag(sqScale) * (I + n * gDisp^T) applied to n matches cross(dU, dV).
  let c0 = n - (gDisp - n * dot(gDisp, n));
  let c = c0 * cofSq;
  let newN = select(n, normalize(c), length(c) > 1e-7);

  points[3u * i] = p0.x;
  points[3u * i + 1u] = p0.y;
  points[3u * i + 2u] = p0.z;
  normals[3u * i] = newN.x;
  normals[3u * i + 1u] = newN.y;
  normals[3u * i + 2u] = newN.z;
}
