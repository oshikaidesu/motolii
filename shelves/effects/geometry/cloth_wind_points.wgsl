// Cloth Wind: stateful GPU spring-cloth vertex deformer with neighbor coupling and audio gusts
// --stateful
// --label:3d
// --about:Turns any image, video, text, or 3D mesh into wind-blown cloth using neighbor-coupled GPU springs and live audio gusts.
struct Knobs {
  @auto time: f32,
  @auto dt: f32,
  @auto vertexCount: f32,
  @auto reset: f32,
  @auto audio: vec4f,
  @auto grid: vec2f,
  @label("Wind")
  @range(0, 1.5, 0.01, 0.35) wind: f32,
  @label("Turbulence")
  @range(0, 6, 0.05, 1.8) turbulence: f32,
  @label("Stiffness")
  @range(2, 80, 1, 24.0) stiffness: f32,
  @label("Damping")
  @range(0.5, 15, 0.1, 3.2) damping: f32,
  @label("Pin Top")
  @toggle(1) pinTop: f32,
  @label("Audio Gust")
  @range(0, 2, 0.01, 0.4) audioGust: f32,
};

@group(0) @binding(0) var<uniform> knobs: Knobs;
@group(0) @binding(2) var<storage, read_write> shape_points: array<f32>;
@group(0) @binding(4) var<storage, read_write> shape_uvs: array<f32>;
@group(0) @binding(6) var<storage, read_write> points: array<f32>;
@group(0) @binding(8) var<storage, read_write> shape_normals: array<f32>;
@group(0) @binding(10) var<storage, read_write> normals: array<f32>;
@group(0) @binding(12) var<storage, read_write> shape_tangents: array<f32>;
@group(0) @binding(14) var<storage, read_write> state: array<vec4f>;
@group(0) @binding(16) var<storage, read_write> prev_state: array<vec4f>;

@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3u) {
  let i = id.x;
  if (3u * i + 2u >= arrayLength(&points) || 3u * i + 2u >= arrayLength(&shape_points) ||
      i >= arrayLength(&state) || i >= arrayLength(&prev_state)) {
    return;
  }
  let p = vec3f(shape_points[3u * i], shape_points[3u * i + 1u], shape_points[3u * i + 2u]);
  let nRaw = vec3f(shape_normals[3u * i], shape_normals[3u * i + 1u], shape_normals[3u * i + 2u]);
  let n = select(vec3f(0.0, 0.0, 1.0), normalize(nRaw), length(nRaw) > 1e-5);
  let uv = vec2f(shape_uvs[2u * i], shape_uvs[2u * i + 1u]);

  let cols = u32(max(knobs.grid.x, 0.0));
  let rows = u32(max(knobs.grid.y, 0.0));
  let isGrid = cols >= 2u && rows >= 2u && cols * rows <= arrayLength(&prev_state);

  // Zero wind + zero audio gust returns exact undeformed geometry (0 -> epsilon continuous).
  let gust = knobs.wind + knobs.audio.x * knobs.audioGust;
  var st = select(prev_state[i], vec4f(0.0), knobs.reset > 0.5);
  let pinMask = select(1.0, smoothstep(0.0, 0.16, 1.0 - uv.y), knobs.pinTop > 0.5);

  var lap = 0.0;
  var dX = 0.0;
  var dY = 0.0;
  if (isGrid) {
    let col = i % cols;
    let row = i / cols;
    let lIdx = select(i, i - 1u, col > 0u);
    let rIdx = select(i, i + 1u, col + 1u < cols);
    let uIdx = select(i, i - cols, row > 0u);
    let dIdx = select(i, i + cols, row + 1u < rows);
    let hL = select(prev_state[lIdx].x, 0.0, knobs.reset > 0.5);
    let hR = select(prev_state[rIdx].x, 0.0, knobs.reset > 0.5);
    let hU = select(prev_state[uIdx].x, 0.0, knobs.reset > 0.5);
    let hD = select(prev_state[dIdx].x, 0.0, knobs.reset > 0.5);
    lap = (hL + hR + hU + hD) * 0.25 - st.x;
    dX = (hR - hL) * f32(cols) * 0.5;
    dY = (hU - hD) * f32(rows) * 0.5;
  }

  let phase = knobs.time * (2.6 + knobs.turbulence) - uv.x * 5.2 - uv.y * 3.1;
  let ripple = (sin(phase) * 0.65 + cos(phase * 1.7 + uv.y * 4.5) * 0.35);
  let drive = gust * ripple * pinMask;
  if (knobs.dt > 0.0) {
    let dt = min(knobs.dt, 0.033);
    let accel = lap * knobs.stiffness * 6.0 - st.x * knobs.stiffness * 0.35
                + drive * 8.0 - st.y * knobs.damping;
    st.y = clamp(st.y + accel * dt, -6.0, 6.0);
    st.x = clamp((st.x + st.y * dt) * pinMask, -1.5, 1.5);
  }
  state[i] = st;

  let disp = st.x * 0.22;
  let outP = p + n * disp + vec3f(0.0, -abs(disp) * 0.12 * pinMask, 0.0);
  let outN = select(n, normalize(n + vec3f(-dX * 0.22, -dY * 0.22, 0.0)), isGrid);

  points[3u * i] = outP.x;
  points[3u * i + 1u] = outP.y;
  points[3u * i + 2u] = outP.z;
  normals[3u * i] = outN.x;
  normals[3u * i + 1u] = outN.y;
  normals[3u * i + 2u] = outN.z;
}
