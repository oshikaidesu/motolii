// Spring Wave: stateful GPU compute vertex deformer with persistent velocity/displacement buffer
// --stateful
// --label:3d
// --about:Persistent spring-damper physics wave across any 3D mesh on GPU.
struct Knobs {
  @auto time: f32,
  @auto dt: f32,
  @auto vertexCount: f32,
  @auto reset: f32,
  @label("Stiffness")
  @range(2, 120, 1, 35.0) stiffness: f32,
  @label("Damping")
  @range(0.1, 15, 0.1, 3.5) damping: f32,
  @label("Drive")
  @range(0, 0.4, 0.005, 0.09) drive: f32,
};
@group(0) @binding(0) var<uniform> knobs: Knobs;
@group(0) @binding(2) var<storage, read_write> shape_points: array<f32>;
@group(0) @binding(4) var<storage, read_write> shape_uvs: array<f32>;
@group(0) @binding(6) var<storage, read_write> points: array<f32>;
@group(0) @binding(8) var<storage, read_write> shape_normals: array<f32>;
@group(0) @binding(10) var<storage, read_write> normals: array<f32>;
@group(0) @binding(12) var<storage, read_write> shape_tangents: array<f32>;
@group(0) @binding(14) var<storage, read_write> state: array<vec4f>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3u) {
  let i = id.x;
  if (3u * i + 2u >= arrayLength(&points) || 3u * i + 2u >= arrayLength(&shape_points) ||
      i >= arrayLength(&state)) {
    return;
  }
  let p = vec3f(shape_points[3u * i], shape_points[3u * i + 1u], shape_points[3u * i + 2u]);
  let nRaw = vec3f(shape_normals[3u * i], shape_normals[3u * i + 1u], shape_normals[3u * i + 2u]);
  let n = select(vec3f(0.0, 0.0, 1.0), normalize(nRaw), length(nRaw) > 1e-5);

  var st = state[i]; // x = displacement along normal, y = velocity
  if (knobs.reset > 0.5) {
    st = vec4f(0.0);
  }
  let goal = sin(p.y * 8.0 - knobs.time * 5.0) * knobs.drive;
  let force = (goal - st.x) * knobs.stiffness - st.y * knobs.damping;
  st.y += force * knobs.dt;
  st.x += st.y * knobs.dt;
  state[i] = st;

  let outP = p + n * st.x;
  points[3u * i] = outP.x;
  points[3u * i + 1u] = outP.y;
  points[3u * i + 2u] = outP.z;
  normals[3u * i] = n.x;
  normals[3u * i + 1u] = n.y;
  normals[3u * i + 2u] = n.z;
}
