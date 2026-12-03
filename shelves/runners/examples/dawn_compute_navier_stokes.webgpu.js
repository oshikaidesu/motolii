// Pure Dawn WebGPU @compute Eulerian Navier-Stokes Fluid Solver + 262,144 Compute Tracer Particles!
// Runs 100% natively on Google Dawn Metal Compute (zero Three.js, zero CPU readback):
//   - 256x144 Incompressible Navier-Stokes PDE (Semi-Lagrangian Advection -> Curl Vorticity Confinement
//     -> Divergence -> 20-Pass Jacobi Pressure-Poisson Projection -> Gradient Subtraction)
//   - Live Jolt Physics Rigid Bodies (`NEEDS_SCENE`) act as moving solid no-slip obstacles shedding
//     authentic Karman vortex streets!
//   - 262,144 GPU Storage-Buffer Particles (`1024 x 256` threads) advected by RK2 midpoint integration
//     and splatted via GPU `atomicAdd` into a 960x540 HDR density buffer!
// --track@inflow:Tunnel Velocity,0.2,3.5,1.45,0.05
// --track@vort:Vorticity Conf.,0,10,2.6,0.1
// --track@visc:Velocity Decay,0.96,0.9995,0.997,0.0005
// --track@mode:View (0=Hybrid 1=Curl 2=Particles),0,2,0,1
export const TITLE = 'Dawn @compute Navier-Stokes + 262k Particles';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const GW = 256;
const GH = 144;
const GCELLS = GW * GH;
const AW = 960;
const AH = 540;
const PARTICLE_COUNT = 262144; // 1024 workgroups * 256 threads
const MAX_OBS = 8;

const COMPUTE_WGSL = /* wgsl */ `
struct SimParams {
  time: f32,
  dt: f32,
  inflow: f32,
  vortConf: f32,
  decay: f32,
  reset: f32,
  obsCount: u32,
  viewMode: u32,
  obsPosRad: array<vec4f, 8>, // xy = grid UV [0..1], z = radius in UV-Y, w = active
  obsVelImp: array<vec4f, 8>, // xy = grid velocity, z = impact, w = pad
};

@group(0) @binding(0) var<uniform> u: SimParams;
@group(0) @binding(1) var<storage, read> velIn: array<vec2f>;
@group(0) @binding(2) var<storage, read_write> velOut: array<vec2f>;
@group(0) @binding(3) var<storage, read_write> divBuf: array<f32>;
@group(0) @binding(4) var<storage, read> pIn: array<f32>;
@group(0) @binding(5) var<storage, read_write> pOut: array<f32>;
@group(0) @binding(6) var<storage, read_write> curlBuf: array<f32>;
@group(0) @binding(7) var<storage, read_write> obsBuf: array<f32>;

const GW: u32 = 256u;
const GH: u32 = 144u;
const ASP: f32 = 16.0 / 9.0;

fn idx(x: i32, y: i32) -> u32 {
  let cx = clamp(x, 0, i32(GW) - 1);
  let cy = clamp(y, 0, i32(GH) - 1);
  return u32(cy) * GW + u32(cx);
}

fn sampleVel(p: vec2f) -> vec2f {
  let gx = clamp(p.x, 0.5, f32(GW) - 1.5);
  let gy = clamp(p.y, 0.5, f32(GH) - 1.5);
  let x0 = i32(floor(gx));
  let y0 = i32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let v00 = velIn[idx(x0, y0)];
  let v10 = velIn[idx(x0 + 1, y0)];
  let v01 = velIn[idx(x0, y0 + 1)];
  let v11 = velIn[idx(x0 + 1, y0 + 1)];
  return mix(mix(v00, v10, fx), mix(v01, v11, fx), fy);
}

// 1. Semi-Lagrangian Advection + Wind Tunnel Inflow + Live Jolt Physics Obstacles
@compute @workgroup_size(16, 16)
fn cs_advect(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= GW || gid.y >= GH) { return; }
  let id = gid.y * GW + gid.x;
  let uv = vec2f((f32(gid.x) + 0.5) / f32(GW), (f32(gid.y) + 0.5) / f32(GH));

  // Rasterize live Jolt rigid bodies into solid obstacle mask + surface velocity
  var isObs = 0.0;
  var obsVel = vec2f(0.0);
  for (var i = 0u; i < u.obsCount; i++) {
    let o = u.obsPosRad[i];
    if (o.w < 0.5) { continue; }
    let d = vec2f((uv.x - o.x) * ASP, uv.y - o.y);
    let r = length(d);
    if (r < o.z) {
      isObs = 1.0;
      obsVel = u.obsVelImp[i].xy;
      break;
    }
  }
  obsBuf[id] = isObs;

  if (u.reset > 0.5) {
    velOut[id] = select(vec2f(u.inflow * 13.5, 0.0), obsVel, isObs > 0.5);
    pOut[id] = 0.0;
    curlBuf[id] = 0.0;
    return;
  }

  if (isObs > 0.5) {
    velOut[id] = obsVel;
    return;
  }

  // Smooth laminar wind-tunnel left inflow jet (obstacles shed Karman vortices!)
  if (gid.x <= 2u) {
    let jet = u.inflow * 13.5;
    let vy = sin(uv.y * 6.28318 + u.time * 2.2) * 0.35;
    velOut[id] = vec2f(jet, vy);
    return;
  }
  if (gid.y == 0u || gid.y == GH - 1u) {
    let iy = select(i32(GH) - 2, 1, gid.y == 0u);
    velOut[id] = vec2f(velIn[idx(i32(gid.x), iy)].x, 0.0);
    return;
  }

  let vCur = velIn[id];
  let backPos = vec2f(f32(gid.x), f32(gid.y)) - vCur * u.dt;
  var vNew = sampleVel(backPos) * u.decay;
  // Subtle physical viscosity diffusion eliminates grid-scale Nyquist ringing
  let x = i32(gid.x);
  let y = i32(gid.y);
  let vAvg = 0.25 * (velIn[idx(x - 1, y)] + velIn[idx(x + 1, y)] + velIn[idx(x, y - 1)] + velIn[idx(x, y + 1)]);
  vNew = mix(vNew, vAvg, 0.045);

  // Near Jolt obstacle wake: couple rigid-body velocity smoothly into boundary layer
  for (var i = 0u; i < u.obsCount; i++) {
    let o = u.obsPosRad[i];
    if (o.w < 0.5) { continue; }
    let d = vec2f((uv.x - o.x) * ASP, uv.y - o.y);
    let r = length(d);
    if (r >= o.z && r < o.z * 2.0) {
      let falloff = 1.0 - (r - o.z) / max(o.z, 0.001);
      vNew += u.obsVelImp[i].xy * falloff * 0.22;
    }
  }
  velOut[id] = clamp(vNew, vec2f(-55.0), vec2f(55.0));
}

// 2. Compute Curl (Vorticity omega = dv/dx - du/dy)
@compute @workgroup_size(16, 16)
fn cs_curl(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= GW || gid.y >= GH) { return; }
  let x = i32(gid.x);
  let y = i32(gid.y);
  let id = gid.y * GW + gid.x;
  let vl = velIn[idx(x - 1, y)].y;
  let vr = velIn[idx(x + 1, y)].y;
  let vb = velIn[idx(x, y - 1)].x;
  let vt = velIn[idx(x, y + 1)].x;
  curlBuf[id] = 0.5 * ((vr - vl) - (vt - vb));
}

// 3. Apply Vorticity Confinement + Compute Divergence (div u)
@compute @workgroup_size(16, 16)
fn cs_vort_div(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= GW || gid.y >= GH) { return; }
  let x = i32(gid.x);
  let y = i32(gid.y);
  let id = gid.y * GW + gid.x;

  var v = velIn[id];
  if (obsBuf[id] < 0.5 && gid.x > 3u && gid.x < GW - 2u && gid.y > 1u && gid.y < GH - 2u) {
    let cL = abs(curlBuf[idx(x - 1, y)]);
    let cR = abs(curlBuf[idx(x + 1, y)]);
    let cB = abs(curlBuf[idx(x, y - 1)]);
    let cT = abs(curlBuf[idx(x, y + 1)]);
    let cC = curlBuf[id];
    var grad = vec2f(cR - cL, cT - cB);
    let len = length(grad) + 1e-5;
    grad /= len;
    let force = vec2f(grad.y, -grad.x) * cC * u.vortConf * u.dt;
    v = clamp(v + force, vec2f(-65.0), vec2f(65.0));
  }
  velOut[id] = v;
}

@compute @workgroup_size(16, 16)
fn cs_divergence(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= GW || gid.y >= GH) { return; }
  let x = i32(gid.x);
  let y = i32(gid.y);
  let id = gid.y * GW + gid.x;
  if (obsBuf[id] > 0.5) {
    divBuf[id] = 0.0;
    return;
  }
  let vL = velIn[idx(x - 1, y)].x;
  let vR = velIn[idx(x + 1, y)].x;
  let vB = velIn[idx(x, y - 1)].y;
  let vT = velIn[idx(x, y + 1)].y;
  divBuf[id] = 0.5 * ((vR - vL) + (vT - vB));
}

// 4. Jacobi Pressure-Poisson Solver: laplacian(p) = div(u)
@compute @workgroup_size(16, 16)
fn cs_jacobi(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= GW || gid.y >= GH) { return; }
  let x = i32(gid.x);
  let y = i32(gid.y);
  let id = gid.y * GW + gid.x;
  if (obsBuf[id] > 0.5 || gid.x >= GW - 2u) {
    pOut[id] = 0.0;
    return;
  }
  let pC = pIn[id];
  let pL = select(pIn[idx(x - 1, y)], pC, obsBuf[idx(x - 1, y)] > 0.5);
  let pR = select(pIn[idx(x + 1, y)], pC, obsBuf[idx(x + 1, y)] > 0.5);
  let pB = select(pIn[idx(x, y - 1)], pC, obsBuf[idx(x, y - 1)] > 0.5);
  let pT = select(pIn[idx(x, y + 1)], pC, obsBuf[idx(x, y + 1)] > 0.5);
  pOut[id] = (pL + pR + pB + pT - divBuf[id]) * 0.25;
}

// 5. Chorin Projection: u <- u - grad(p) -> exact divergence-free flow!
@compute @workgroup_size(16, 16)
fn cs_project(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= GW || gid.y >= GH) { return; }
  let x = i32(gid.x);
  let y = i32(gid.y);
  let id = gid.y * GW + gid.x;
  if (obsBuf[id] > 0.5 || gid.x <= 3u) {
    velOut[id] = velIn[id];
    return;
  }
  let pC = pIn[id];
  let pL = select(pIn[idx(x - 1, y)], pC, obsBuf[idx(x - 1, y)] > 0.5);
  let pR = select(pIn[idx(x + 1, y)], pC, obsBuf[idx(x + 1, y)] > 0.5);
  let pB = select(pIn[idx(x, y - 1)], pC, obsBuf[idx(x, y - 1)] > 0.5);
  let pT = select(pIn[idx(x, y + 1)], pC, obsBuf[idx(x, y + 1)] > 0.5);
  var v = velIn[id] - 0.5 * vec2f(pR - pL, pT - pB);
  if (gid.y == 0u || gid.y == GH - 1u) { v.y = 0.0; }
  velOut[id] = v;
}
`;

const PARTICLE_WGSL = /* wgsl */ `
struct SimParams {
  time: f32,
  dt: f32,
  inflow: f32,
  vortConf: f32,
  decay: f32,
  reset: f32,
  obsCount: u32,
  viewMode: u32,
  obsPosRad: array<vec4f, 8>,
  obsVelImp: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimParams;
@group(0) @binding(1) var<storage, read> velBuf: array<vec2f>;
@group(0) @binding(2) var<storage, read> curlBuf: array<f32>;
@group(0) @binding(3) var<storage, read_write> particles: array<vec4f>; // xy = uv [0..1], z = age, w = speed
@group(0) @binding(4) var<storage, read_write> accum: array<atomic<u32>>;

const GW: u32 = 256u;
const GH: u32 = 144u;
const AW: u32 = 960u;
const AH: u32 = 540u;
const ASP: f32 = 16.0 / 9.0;

fn hash1(n: u32) -> f32 {
  var x = n;
  x = (x ^ 61u) ^ (x >> 16u);
  x = x + (x << 3u);
  x = x ^ (x >> 4u);
  x = x * 0x27d4eb2du;
  x = x ^ (x >> 15u);
  return f32(x) / 4294967295.0;
}

fn sampleVelUv(uv: vec2f) -> vec2f {
  let gx = clamp(uv.x * f32(GW) - 0.5, 0.5, f32(GW) - 1.5);
  let gy = clamp(uv.y * f32(GH) - 0.5, 0.5, f32(GH) - 1.5);
  let x0 = u32(floor(gx));
  let y0 = u32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let v00 = velBuf[y0 * GW + x0];
  let v10 = velBuf[y0 * GW + x0 + 1u];
  let v01 = velBuf[(y0 + 1u) * GW + x0];
  let v11 = velBuf[(y0 + 1u) * GW + x0 + 1u];
  return mix(mix(v00, v10, fx), mix(v01, v11, fx), fy);
}

@compute @workgroup_size(256)
fn cs_clear_accum(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= AW * AH) { return; }
  // Fast temporal decay (persistence) on atomic splat buffer so particles draw silky streamlines!
  let prev = atomicLoad(&accum[i]);
  atomicStore(&accum[i], select((prev * 76u) / 100u, 0u, u.reset > 0.5));
}

@compute @workgroup_size(256)
fn cs_step_particles(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= 262144u) { return; }
  var p = particles[i];
  if (u.reset > 0.5 || p.x <= 0.0 || p.x >= 0.996 || p.y <= 0.004 || p.y >= 0.996 || p.z <= 0.0) {
    let h1 = hash1(i * 1664525u + u32(u.time * 600.0) + 17u);
    let h2 = hash1(i * 22695477u + u32(u.time * 1300.0) + 91u);
    let h3 = hash1(i * 747796405u + 31u);
    // Crisp 12-ribbon NASA wind-tunnel smoke rakes (even on frame 0 reset!)
    p.x = select(h1 * 0.025, h1 * 0.99, u.reset > 0.5);
    let rake = (floor(h2 * 12.0) + 0.5) / 12.0 + (h3 - 0.5) * 0.011;
    p.y = clamp(rake, 0.03, 0.97);
    p.z = select(1.4 + h3 * 2.2, 0.3 + h3 * 2.5, u.reset > 0.5);
    p.w = 0.0;
  }

  // RK2 midpoint advection through the incompressible Navier-Stokes velocity field
  let v1 = sampleVelUv(p.xy) / vec2f(f32(GW), f32(GH));
  let mid = clamp(p.xy + v1 * (u.dt * 0.5), vec2f(0.001), vec2f(0.999));
  let v2 = sampleVelUv(mid) / vec2f(f32(GW), f32(GH));
  p.x += v2.x * u.dt;
  p.y += v2.y * u.dt;
  p.z -= u.dt * 0.16;
  p.w = length(v2 * vec2f(f32(GW), f32(GH)));

  // Push particles cleanly outside moving Jolt rigid obstacles
  for (var k = 0u; k < u.obsCount; k++) {
    let o = u.obsPosRad[k];
    if (o.w < 0.5) { continue; }
    let d = vec2f((p.x - o.x) * ASP, p.y - o.y);
    let r = length(d);
    if (r < o.z * 1.04 && r > 1e-4) {
      let n = d / r;
      p.x = o.x + (n.x * o.z * 1.05) / ASP;
      p.y = o.y + n.y * o.z * 1.05;
    }
  }

  particles[i] = p;

  if (p.x > 0.002 && p.x < 0.996 && p.y > 0.004 && p.y < 0.996) {
    let ax = u32(clamp(p.x * f32(AW), 0.0, f32(AW - 1u)));
    let ay = u32(clamp(p.y * f32(AH), 0.0, f32(AH - 1u)));
    let energy = u32(clamp(3.0 + p.w * 0.35, 3.0, 22.0));
    atomicAdd(&accum[ay * AW + ax], energy);
  }
}
`;

const DISPLAY_WGSL = /* wgsl */ `
struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

struct SimParams {
  time: f32,
  dt: f32,
  inflow: f32,
  vortConf: f32,
  decay: f32,
  reset: f32,
  obsCount: u32,
  viewMode: u32,
  obsPosRad: array<vec4f, 8>,
  obsVelImp: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimParams;
@group(0) @binding(1) var<storage, read> curlBuf: array<f32>;
@group(0) @binding(2) var<storage, read> velBuf: array<vec2f>;
@group(0) @binding(3) var<storage, read> accum: array<u32>;

const GW: u32 = 256u;
const GH: u32 = 144u;
const AW: u32 = 960u;
const AH: u32 = 540u;
const ASP: f32 = 16.0 / 9.0;

fn sampleCurl(uv: vec2f) -> f32 {
  let gx = clamp(uv.x * f32(GW) - 0.5, 0.0, f32(GW) - 1.001);
  let gy = clamp(uv.y * f32(GH) - 0.5, 0.0, f32(GH) - 1.001);
  let x0 = u32(floor(gx));
  let y0 = u32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let c00 = curlBuf[y0 * GW + x0];
  let c10 = curlBuf[y0 * GW + x0 + 1u];
  let c01 = curlBuf[(y0 + 1u) * GW + x0];
  let c11 = curlBuf[(y0 + 1u) * GW + x0 + 1u];
  return mix(mix(c00, c10, fx), mix(c01, c11, fx), fy);
}

fn sampleVelMag(uv: vec2f) -> f32 {
  let gx = clamp(uv.x * f32(GW) - 0.5, 0.0, f32(GW) - 1.001);
  let gy = clamp(uv.y * f32(GH) - 0.5, 0.0, f32(GH) - 1.001);
  let x0 = u32(floor(gx));
  let y0 = u32(floor(gy));
  return length(velBuf[y0 * GW + x0]);
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let curl = sampleCurl(uv);
  let spd = sampleVelMag(uv);

  // Sample 960x540 atomic particle density with tiny 3x3 cross filter for silky glow
  let ax = i32(clamp(uv.x * f32(AW), 1.0, f32(AW - 2u)));
  let ay = i32(clamp(uv.y * f32(AH), 1.0, f32(AH - 2u)));
  let aC = f32(accum[u32(ay) * AW + u32(ax)]);
  let aN = f32(accum[u32(ay - 1) * AW + u32(ax)]) + f32(accum[u32(ay + 1) * AW + u32(ax)])
         + f32(accum[u32(ay) * AW + u32(ax - 1)]) + f32(accum[u32(ay) * AW + u32(ax + 1)]);
  let pDens = log2(1.0 + (aC * 0.55 + aN * 0.16) * 0.016) * 0.42;

  // Scientific Schlieren / Curl Vorticity Palette (Deep Obsidian Navy + Cobalt CCW + Vermilion CW!)
  let bg = vec3f(0.022, 0.028, 0.048);
  let posCurl = clamp(curl * 0.34, 0.0, 1.5);
  let negCurl = clamp(-curl * 0.34, 0.0, 1.5);
  let vortCol = vec3f(0.98, 0.22, 0.12) * pow(max(posCurl, 1e-4), 0.82)
              + vec3f(0.06, 0.50, 1.00) * pow(max(negCurl, 1e-4), 0.82)
              + vec3f(0.02, 0.06, 0.12) * clamp(spd * 0.02, 0.0, 1.0);

  // Crisp luminous particle streamlines tinted by local vorticity
  let pTint = mix(vec3f(0.88, 0.95, 1.0), mix(vec3f(0.30, 0.88, 1.0), vec3f(1.0, 0.65, 0.25), clamp(posCurl, 0.0, 1.0)), 0.55);
  var rgb = bg + vortCol * 0.95 + pTint * clamp(pDens, 0.0, 1.35);
  if (u.viewMode == 1u) {
    rgb = bg + vortCol * 1.25;
  } else if (u.viewMode == 2u) {
    rgb = bg + pTint * clamp(pDens * 1.35, 0.0, 1.6);
  }

  // Render crisp engineering cross-sections of the Jolt Physics solid no-slip obstacles!
  for (var i = 0u; i < u.obsCount; i++) {
    let o = u.obsPosRad[i];
    if (o.w < 0.5) { continue; }
    let d = vec2f((uv.x - o.x) * ASP, uv.y - o.y);
    let r = length(d);
    if (r < o.z) {
      let edge = smoothstep(o.z * 0.72, o.z, r);
      let coreCol = mix(vec3f(0.07, 0.09, 0.13), vec3f(0.96, 0.94, 0.88), edge * 0.85);
      // Subtle internal crosshair marking Jolt rigid body centroid
      let cross = select(0.0, 1.0, abs(d.x) < 0.0025 || abs(d.y) < 0.0025);
      rgb = mix(coreCol, vec3f(1.0, 0.26, 0.16), cross * 0.65);
    } else if (r < o.z + 0.006) {
      // Crisp luminous no-slip boundary layer ring!
      rgb = mix(rgb, vec3f(0.25, 0.95, 1.0), 0.85);
    }
  }

  // Subtle scientific grid hairlines
  let gx = smoothstep(0.992, 1.0, abs(sin(uv.x * 37.699)));
  let gy = smoothstep(0.992, 1.0, abs(sin(uv.y * 21.205)));
  rgb += vec3f(0.06, 0.09, 0.14) * max(gx, gy);

  rgb = rgb / (vec3f(1.0) + rgb * 0.18);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let velA = null, velB = null;
let pA = null, pB = null;
let divBuf = null, curlBuf = null, obsBuf = null;
let particleBuf = null, accumBuf = null;

let pAdvect = null, pCurl = null, pVort = null, pDiv = null, pJacobi = null, pProject = null;
let pClearAccum = null, pStepParticles = null;
let displayPipe = null;

let bgSimA = null, bgSimB = null;
let bgJacA = null, bgJacB = null;
let bgPartA = null, bgPartB = null;
let bgDispA = null, bgDispB = null;

let initialized = false;

function initGpu(device) {
  if (ready) return;
  const uBytes = 8 * 4 + 8 * 16 * 2; // 32 + 256 = 288 bytes
  uBuf = device.createBuffer({ size: uBytes, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });

  const mkStore = (bytes) => device.createBuffer({
    size: bytes,
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST | GPUBufferUsage.COPY_SRC,
  });

  velA = mkStore(GCELLS * 8);
  velB = mkStore(GCELLS * 8);
  divBuf = mkStore(GCELLS * 4);
  pA = mkStore(GCELLS * 4);
  pB = mkStore(GCELLS * 4);
  curlBuf = mkStore(GCELLS * 4);
  obsBuf = mkStore(GCELLS * 4);
  particleBuf = mkStore(PARTICLE_COUNT * 16);
  accumBuf = mkStore(AW * AH * 4);

  const simMod = device.createShaderModule({ code: COMPUTE_WGSL });
  const simBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 5, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 6, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 7, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  const simPl = device.createPipelineLayout({ bindGroupLayouts: [simBgl] });
  const mkComp = (entry) => device.createComputePipeline({ layout: simPl, compute: { module: simMod, entryPoint: entry } });
  pAdvect = mkComp('cs_advect');
  pCurl = mkComp('cs_curl');
  pVort = mkComp('cs_vort_div');
  pDiv = mkComp('cs_divergence');
  pJacobi = mkComp('cs_jacobi');
  pProject = mkComp('cs_project');

  const mkSimBg = (vIn, vOut, prIn, prOut) => device.createBindGroup({
    layout: simBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: vIn } },
      { binding: 2, resource: { buffer: vOut } },
      { binding: 3, resource: { buffer: divBuf } },
      { binding: 4, resource: { buffer: prIn } },
      { binding: 5, resource: { buffer: prOut } },
      { binding: 6, resource: { buffer: curlBuf } },
      { binding: 7, resource: { buffer: obsBuf } },
    ],
  });
  bgSimA = mkSimBg(velA, velB, pA, pB);
  bgSimB = mkSimBg(velB, velA, pA, pB);
  bgJacA = mkSimBg(velB, velA, pA, pB);
  bgJacB = mkSimBg(velB, velA, pB, pA);

  const partMod = device.createShaderModule({ code: PARTICLE_WGSL });
  const partBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  const partPl = device.createPipelineLayout({ bindGroupLayouts: [partBgl] });
  pClearAccum = device.createComputePipeline({ layout: partPl, compute: { module: partMod, entryPoint: 'cs_clear_accum' } });
  pStepParticles = device.createComputePipeline({ layout: partPl, compute: { module: partMod, entryPoint: 'cs_step_particles' } });
  bgPartA = device.createBindGroup({
    layout: partBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: velA } },
      { binding: 2, resource: { buffer: curlBuf } },
      { binding: 3, resource: { buffer: particleBuf } },
      { binding: 4, resource: { buffer: accumBuf } },
    ],
  });

  const dispMod = device.createShaderModule({ code: DISPLAY_WGSL });
  const dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
      { binding: 3, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
    ],
  });
  displayPipe = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [dispBgl] }),
    vertex: { module: dispMod, entryPoint: 'vs_main' },
    fragment: { module: dispMod, entryPoint: 'fs_main', targets: [{ format: 'bgra8unorm' }] },
  });
  bgDispA = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: curlBuf } },
      { binding: 2, resource: { buffer: velA } },
      { binding: 3, resource: { buffer: accumBuf } },
    ],
  });
  ready = true;
}

export function render(ctx) {
  const { device, canvas, time, frame, params, scene, feedbackReset } = ctx;
  initGpu(device);

  const p = params || {};
  const resetNow = !initialized || Boolean(feedbackReset) || frame === 0;
  initialized = true;

  // Pack Jolt Physics rigid bodies as moving solid no-slip fluid obstacles!
  const halfH = 1.61;
  const halfW = halfH * ((ctx.width || 1920) / Math.max(1, ctx.height || 1080));
  const bodies = (scene && Array.isArray(scene.bodies)) ? scene.bodies : [];
  const obsPosRad = new Float32Array(MAX_OBS * 4);
  const obsVelImp = new Float32Array(MAX_OBS * 4);
  let obsCount = 0;
  for (let i = 0; i < bodies.length && obsCount < MAX_OBS; i++) {
    const b = bodies[i];
    if (!b || b.mass <= 0) continue;
    const uvx = Math.max(0.08, Math.min(0.92, 0.5 + (b.x || 0) / (2 * halfW)));
    const uvy = Math.max(0.10, Math.min(0.90, 0.5 - (b.y || 0) / (2 * halfH)));
    const rad = Math.max(0.052, Math.min(0.115, (Math.max(b.hx || 0.20, b.hy || 0.20) * 1.05) / (2 * halfH)));
    obsPosRad[obsCount * 4 + 0] = uvx;
    obsPosRad[obsCount * 4 + 1] = uvy;
    obsPosRad[obsCount * 4 + 2] = rad;
    obsPosRad[obsCount * 4 + 3] = 1.0;
    obsVelImp[obsCount * 4 + 0] = (b.vx || 0) * 12.0;
    obsVelImp[obsCount * 4 + 1] = -(b.vy || 0) * 12.0;
    obsVelImp[obsCount * 4 + 2] = b.impact || 0;
    obsVelImp[obsCount * 4 + 3] = 0.0;
    obsCount++;
  }

  const raw = new ArrayBuffer(288);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = 0.085; // stable CFL compute timestep
  f32[2] = Number(p.inflow ?? 1.45);
  f32[3] = Number(p.vort ?? 2.6);
  f32[4] = Number(p.visc ?? 0.997);
  f32[5] = resetNow ? 1.0 : 0.0;
  u32[6] = obsCount;
  u32[7] = Math.max(0, Math.min(2, Math.round(Number(p.mode ?? 0))));
  f32.set(obsPosRad, 8);
  f32.set(obsVelImp, 40);
  device.queue.writeBuffer(uBuf, 0, raw);

  const enc = device.createCommandEncoder();
  const wgX = GW / 16;
  const wgY = GH / 16;

  // 1. Advect velA -> velB
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pAdvect);
    cp.setBindGroup(0, bgSimA);
    cp.dispatchWorkgroups(wgX, wgY);
    cp.end();
  }
  // 2. Curl of velB -> curlBuf
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pCurl);
    cp.setBindGroup(0, bgSimB);
    cp.dispatchWorkgroups(wgX, wgY);
    cp.end();
  }
  // 3. Vorticity Confinement: velB -> velA
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pVort);
    cp.setBindGroup(0, bgSimB);
    cp.dispatchWorkgroups(wgX, wgY);
    cp.end();
  }
  // 4. Divergence of velA -> divBuf
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pDiv);
    cp.setBindGroup(0, bgSimA);
    cp.dispatchWorkgroups(wgX, wgY);
    cp.end();
  }
  // 5. 28-Iteration Jacobi Pressure-Poisson Solver (pA <-> pB, ends in pA!)
  for (let it = 0; it < 14; it++) {
    const cp1 = enc.beginComputePass();
    cp1.setPipeline(pJacobi);
    cp1.setBindGroup(0, bgJacA); // pA -> pB
    cp1.dispatchWorkgroups(wgX, wgY);
    cp1.end();

    const cp2 = enc.beginComputePass();
    cp2.setPipeline(pJacobi);
    cp2.setBindGroup(0, bgJacB); // pB -> pA
    cp2.dispatchWorkgroups(wgX, wgY);
    cp2.end();
  }
  // 6. Chorin Projection: velA - grad(pA) -> velB, then swap by projecting velA -> velB -> velA?
  // Note: bgSimA reads velA, pA -> writes velB. Let's copy velB -> velA via buffer copy (zero shader!)
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pProject);
    cp.setBindGroup(0, bgSimA); // velA, pA -> velB
    cp.dispatchWorkgroups(wgX, wgY);
    cp.end();
  }
  enc.copyBufferToBuffer(velB, 0, velA, 0, GCELLS * 8);

  // 7. Recompute crisp curl on divergence-free velA for visualization
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pCurl);
    cp.setBindGroup(0, bgSimA);
    cp.dispatchWorkgroups(wgX, wgY);
    cp.end();
  }

  // 8. Decay 960x540 atomic splat buffer + Advect & Atomic-Splat 262,144 GPU Compute Particles!
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pClearAccum);
    cp.setBindGroup(0, bgPartA);
    cp.dispatchWorkgroups(Math.ceil((AW * AH) / 256));
    cp.end();
  }
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pStepParticles);
    cp.setBindGroup(0, bgPartA);
    cp.dispatchWorkgroups(PARTICLE_COUNT / 256);
    cp.end();
  }

  // 9. Composite directly to Dawn's zero-copy 1080p IOSurface!
  const outTex = canvas.getContext('webgpu').getCurrentTexture();
  const rp = enc.beginRenderPass({
    colorAttachments: [{
      view: outTex.createView(),
      loadOp: 'clear',
      storeOp: 'store',
      clearValue: { r: 0, g: 0, b: 0, a: 1 },
    }],
  });
  rp.setPipeline(displayPipe);
  rp.setBindGroup(0, bgDispA);
  rp.draw(3);
  rp.end();

  device.queue.submit([enc.finish()]);
}
