// Water Ripple: 2D GPU wave equation vertex deformer with interactive drop point & audio beats
// --stateful
// --label:3d
// --about:Propagates real 2D water ripples across any image, video, text, or mesh from a drop point and live audio beats.
struct Knobs {
  @auto time: f32,
  @auto dt: f32,
  @auto vertexCount: f32,
  @auto reset: f32,
  @auto audio: vec4f,
  @auto beat: f32,
  @auto grid: vec2f,
  @label("Strength")
  @range(0, 1, 0.01, 0.28) strength: f32,
  @label("Wave Speed")
  @range(0.1, 1.0, 0.01, 0.45) speed: f32,
  @label("Damping")
  @range(0.85, 0.998, 0.002, 0.975) damping: f32,
  @label("Pulse Rate")
  @range(0, 6, 0.05, 1.5) pulseRate: f32,
  @label("Drop Center")
  @point(0.5, 0.5) center: vec2f,
  @label("Audio Drop")
  @range(0, 2, 0.01, 0.8) audioDrop: f32,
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

  // state.x = current height, state.y = previous height.
  var st = select(prev_state[i], vec4f(0.0), knobs.reset > 0.5);
  let d = length(uv - knobs.center);
  let dropMask = exp(-d * d * 260.0);
  let periodic = select(0.0, pow(max(0.0, sin(knobs.time * knobs.pulseRate * 6.2831853)), 8.0), knobs.pulseRate > 0.0);
  let impulse = (periodic + (knobs.beat + knobs.audio.x * 0.5) * knobs.audioDrop) * dropMask;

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
    if (knobs.dt > 0.0) {
      let c2 = knobs.speed * knobs.speed * 0.45;
      let lap = (hL + hR + hU + hD) - 4.0 * st.x;
      let nextH = clamp(((2.0 * st.x - st.y) + c2 * lap) * knobs.damping + impulse * 0.35, -2.0, 2.0);
      st = vec4f(nextH, st.x, 0.0, 0.0);
    }
    dX = (hR - hL) * f32(cols) * 0.5;
    dY = (hU - hD) * f32(rows) * 0.5;
  } else if (knobs.dt > 0.0) {
    let w = sin(length(p.xy) * 14.0 - knobs.time * 6.0) * exp(-length(p.xy) * 1.5);
    st.x = mix(st.x, w + impulse, 0.25);
  }
  state[i] = st;

  let disp = st.x * knobs.strength * 0.25;
  let outP = p + n * disp;
  let outN = select(n, normalize(n + vec3f(-dX * knobs.strength * 0.25, -dY * knobs.strength * 0.25, 0.0)), isGrid);

  points[3u * i] = outP.x;
  points[3u * i + 1u] = outP.y;
  points[3u * i + 2u] = outP.z;
  normals[3u * i] = outN.x;
  normals[3u * i + 1u] = outN.y;
  normals[3u * i + 2u] = outN.z;
}
