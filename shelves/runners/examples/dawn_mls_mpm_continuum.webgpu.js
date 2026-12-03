// Pure Google Dawn WebGPU @compute: 131,072-Particle Multi-Material MLS-MPM Continuum Physics!
// True Moving Least Squares Material Point Method (Quadratic B-Spline P2G with fixed-point atomicAdd
// + APIC affine velocity C matrix + Grid momentum/Jolt coupling + G2P) running 3 substeps/frame at 60 FPS!
// Three distinct physical phases interact on the same Eulerian grid:
//   Phase 0 (Cyan):    Low-viscosity compressible liquid with high-energy splash
//   Phase 1 (Magenta): Viscoelastic jelly / polymer with shear stiffness & bounce
//   Phase 2 (Gold):    Heavy granular molten sand (1.85x mass) forming avalanches & dunes
// Driven by live Jolt Physics stirrers (NEEDS_SCENE), rotating gravity keyframes, and audio bass bursts!
// --track@gravAng:Gravity Angle,0,6.283,1.5708,0.05
// --track@gravMag:Gravity Power,0.0,2.5,1.15,0.05
// --track@stiff:Fluid Stiffness,0.3,2.5,1.0,0.05
// --track@swirl:Vortex Stir,0.0,3.0,0.65,0.05
export const TITLE = 'Dawn @compute 131k Multi-Material MLS-MPM Continuum';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const PARTICLE_COUNT = 131072; // 512 workgroups * 256 threads
const GW = 192;
const GH = 108;
const GCELLS = GW * GH;
const RW = 960;
const RH = 540;
const RCELLS = RW * RH;
const MAX_JOLT = 8;

const MLS_MPM_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  gravX: f32,
  gravY: f32,
  stiffness: f32,
  swirl: f32,
  bass: f32,
  reset: f32,
  joltCount: u32,
  joltPosVel: array<vec4f, 8>, // xy = grid coords, z = impact, w = radius
};

// Packed into 5 storage buffers (well within WebGPU's guaranteed 8 storage buffers/stage limit):
// gridBuf: 3 * atomic<i32> per cell -> [mass, vx, vy]
// splatBuf: 3 * atomic<u32> per pixel -> [cyan, magenta, gold]
@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var<storage, read_write> pPosVel: array<vec4f>;
@group(0) @binding(2) var<storage, read_write> pC: array<vec4f>;
@group(0) @binding(3) var<storage, read_write> pMeta: array<vec4f>;
@group(0) @binding(4) var<storage, read_write> gridBuf: array<atomic<i32>>;
@group(0) @binding(5) var<storage, read_write> splatBuf: array<atomic<u32>>;

const GW: i32 = 192;
const GH: i32 = 108;
const GW_F: f32 = 192.0;
const GH_F: f32 = 108.0;
const RW: u32 = 960u;
const RH: u32 = 540u;
const FIXED: f32 = 4096.0;
const DT: f32 = 0.22;

fn hash(n: u32) -> f32 {
  var x = n;
  x = (x ^ 61u) ^ (x >> 16u);
  x = x + (x << 3u);
  x = x ^ (x >> 4u);
  x = x * 0x27d4eb2du;
  x = x ^ (x >> 15u);
  return f32(x) / 4294967295.0;
}

@compute @workgroup_size(256)
fn cs_init(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 131072u) { return; }

  let r0 = hash(id * 1664525u + 1013904223u);
  let r1 = hash(id * 22695477u + 1u);
  let r2 = hash(id * 1103515245u + 12345u);

  var pos = vec2f(96.0, 54.0);
  var vel = vec2f(0.0);
  var phase = 0.0;
  if (id < 52428u) {
    // Phase 0: Electric Cyan Fluid — left jet dam surging right
    phase = 0.0;
    pos = vec2f(14.0 + r0 * 50.0, 14.0 + r1 * 76.0);
    vel = vec2f(1.55, -0.25);
  } else if (id < 96000u) {
    // Phase 1: Hyper-Magenta Viscoelastic Jelly — central elastic sphere
    phase = 1.0;
    let ang = r0 * 6.2831853;
    let rad = sqrt(r1) * 24.0;
    pos = vec2f(96.0 + cos(ang) * rad * 1.15, 44.0 + sin(ang) * rad * 0.92);
    vel = vec2f(0.0, 0.35);
  } else {
    // Phase 2: Molten Gold Granular Sand — right heavy block crashing left
    phase = 2.0;
    pos = vec2f(128.0 + r0 * 50.0, 16.0 + r1 * 72.0);
    vel = vec2f(-1.45, -0.15);
  }

  pPosVel[id] = vec4f(pos, vel);
  pC[id] = vec4f(0.0);
  pMeta[id] = vec4f(phase, 6.0, 0.0, r2);
}

@compute @workgroup_size(256)
fn cs_clear_grid(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= u32(GW * GH)) { return; }
  let b = i * 3u;
  atomicStore(&gridBuf[b + 0u], 0);
  atomicStore(&gridBuf[b + 1u], 0);
  atomicStore(&gridBuf[b + 2u], 0);
}

@compute @workgroup_size(256)
fn cs_clear_splat(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= RW * RH) { return; }
  let b = i * 3u;
  let rst = u.reset > 0.5;
  let a0 = atomicLoad(&splatBuf[b + 0u]);
  let a1 = atomicLoad(&splatBuf[b + 1u]);
  let a2 = atomicLoad(&splatBuf[b + 2u]);
  atomicStore(&splatBuf[b + 0u], select((a0 * 24u) / 100u, 0u, rst));
  atomicStore(&splatBuf[b + 1u], select((a1 * 24u) / 100u, 0u, rst));
  atomicStore(&splatBuf[b + 2u], select((a2 * 20u) / 100u, 0u, rst));
}

// MLS-MPM P2G: Quadratic B-Spline scatter of mass, APIC momentum, and per-phase stress tensor!
@compute @workgroup_size(256)
fn cs_p2g(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 131072u) { return; }

  let pv = pPosVel[id];
  let pos = pv.xy;
  let vel = pv.zw;
  let C = pC[id];
  let pInfo = pMeta[id];
  let phase = pInfo.x;
  let density = max(0.25, pInfo.y);

  let cellIdx = vec2i(floor(pos));
  let cellDiff = pos - (vec2f(cellIdx) + vec2f(0.5));

  let w0 = 0.5 * (0.5 - cellDiff) * (0.5 - cellDiff);
  let w1 = 0.75 - cellDiff * cellDiff;
  let w2 = 0.5 * (0.5 + cellDiff) * (0.5 + cellDiff);
  var wx = array<f32, 3>(w0.x, w1.x, w2.x);
  var wy = array<f32, 3>(w0.y, w1.y, w2.y);

  var pMass = 1.0;
  var restDensity = 6.2;
  var eosStiff = 1.65 * u.stiffness;
  var visc = 0.08;
  if (phase > 0.5 && phase < 1.5) {
    // Magenta viscoelastic jelly: high shear stiffness & springy cohesion
    pMass = 1.15;
    restDensity = 5.4;
    eosStiff = 2.15 * u.stiffness;
    visc = 0.36;
  } else if (phase >= 1.5) {
    // Gold heavy granular sand: heavy density & avalanche friction
    pMass = 1.85;
    restDensity = 8.4;
    eosStiff = 1.50 * u.stiffness;
    visc = 0.24;
  }

  let pressure = clamp(eosStiff * (pow(density / restDensity, 3.0) - 1.0), -0.35, 3.4);
  let trace = C.x + C.w;
  let s00 = -pressure + visc * (2.0 * C.x - trace);
  let s11 = -pressure + visc * (2.0 * C.w - trace);
  let s01 = visc * (C.y + C.z);

  let eqFactor = -4.0 * DT * 0.45;
  let a00 = pMass * C.x + eqFactor * s00;
  let a01 = pMass * C.y + eqFactor * s01;
  let a10 = pMass * C.z + eqFactor * s01;
  let a11 = pMass * C.w + eqFactor * s11;

  for (var gx = 0; gx < 3; gx++) {
    let ix = cellIdx.x + gx - 1;
    if (ix < 0 || ix >= GW) { continue; }
    for (var gy = 0; gy < 3; gy++) {
      let iy = cellIdx.y + gy - 1;
      if (iy < 0 || iy >= GH) { continue; }
      let weight = wx[gx] * wy[gy];
      let dpos = vec2f(f32(ix) + 0.5 - pos.x, f32(iy) + 0.5 - pos.y);
      let mContrib = weight * pMass;
      let qx = weight * (pMass * vel.x + a00 * dpos.x + a01 * dpos.y);
      let qy = weight * (pMass * vel.y + a10 * dpos.x + a11 * dpos.y);

      let b = u32(iy * GW + ix) * 3u;
      atomicAdd(&gridBuf[b + 0u], i32(round(mContrib * FIXED)));
      atomicAdd(&gridBuf[b + 1u], i32(round(qx * FIXED)));
      atomicAdd(&gridBuf[b + 2u], i32(round(qy * FIXED)));
    }
  }
}

// Grid Momentum Update: Rotating Gravity, Audio Vortex, Live Jolt Rigid-Body Stirrers, Chamber Walls
@compute @workgroup_size(16, 16)
fn cs_grid_update(@builtin(global_invocation_id) gid: vec3u) {
  let ix = i32(gid.x);
  let iy = i32(gid.y);
  if (ix >= GW || iy >= GH) { return; }
  let b = u32(iy * GW + ix) * 3u;
  let mRaw = atomicLoad(&gridBuf[b + 0u]);
  if (mRaw <= 0) { return; }

  let m = f32(mRaw) / FIXED;
  var vx = (f32(atomicLoad(&gridBuf[b + 1u])) / FIXED) / m;
  var vy = (f32(atomicLoad(&gridBuf[b + 2u])) / FIXED) / m;

  let gx = f32(ix) + 0.5;
  let gy = f32(iy) + 0.5;
  let toCenter = vec2f(gx - GW_F * 0.5, gy - GH_F * 0.5);
  let rCenter = max(2.0, length(toCenter));
  let tang = vec2f(-toCenter.y, toCenter.x) / rCenter;

  let swirlForce = u.swirl * (0.28 + 0.65 * u.bass) * exp(-rCenter * 0.011);
  let bassBlast = u.bass * 0.36 * exp(-rCenter * 0.022);
  vx += (u.gravX * 0.28 + tang.x * swirlForce + (toCenter.x / rCenter) * bassBlast) * DT;
  vy += (u.gravY * 0.28 + tang.y * swirlForce + (toCenter.y / rCenter) * bassBlast) * DT;

  // Live Jolt Physics Rigid-Body Stirrers & Colliders
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosVel[j];
    let d = vec2f(gx - jb.x, gy - jb.y);
    let dist = length(d);
    let rad = max(8.5, jb.w);
    if (dist < rad * 1.5) {
      let n = d / max(0.001, dist);
      let influence = smoothstep(rad * 1.5, rad * 0.55, dist);
      let jTang = vec2f(-n.y, n.x) * (select(1.0, -1.0, (j & 1u) == 1u));
      vx += (n.x * 1.85 + jTang.x * 1.65) * influence * DT;
      vy += (n.y * 1.85 + jTang.y * 1.65) * influence * DT;
    }
  }

  let spd = length(vec2f(vx, vy));
  if (spd > 3.8) {
    let s = 3.8 / spd;
    vx *= s;
    vy *= s;
  }

  let pad = 4;
  if (ix < pad && vx < 0.0) { vx = -vx * 0.38; }
  if (ix > GW - 1 - pad && vx > 0.0) { vx = -vx * 0.38; }
  if (iy < pad && vy < 0.0) { vy = -vy * 0.38; }
  if (iy > GH - 1 - pad && vy > 0.0) { vy = -vy * 0.38; }

  atomicStore(&gridBuf[b + 1u], i32(round(vx * FIXED)));
  atomicStore(&gridBuf[b + 2u], i32(round(vy * FIXED)));
}

// MLS-MPM G2P: Gather velocity + APIC affine matrix C + local density back to particles!
@compute @workgroup_size(256)
fn cs_g2p(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 131072u) { return; }

  let pv = pPosVel[id];
  var pos = pv.xy;
  let pInfo = pMeta[id];

  let cellIdx = vec2i(floor(pos));
  let cellDiff = pos - (vec2f(cellIdx) + vec2f(0.5));
  let w0 = 0.5 * (0.5 - cellDiff) * (0.5 - cellDiff);
  let w1 = 0.75 - cellDiff * cellDiff;
  let w2 = 0.5 * (0.5 + cellDiff) * (0.5 + cellDiff);
  var wx = array<f32, 3>(w0.x, w1.x, w2.x);
  var wy = array<f32, 3>(w0.y, w1.y, w2.y);

  var newVel = vec2f(0.0);
  var c00 = 0.0;
  var c01 = 0.0;
  var c10 = 0.0;
  var c11 = 0.0;
  var dens = 0.0;

  for (var gx = 0; gx < 3; gx++) {
    let ix = clamp(cellIdx.x + gx - 1, 0, GW - 1);
    for (var gy = 0; gy < 3; gy++) {
      let iy = clamp(cellIdx.y + gy - 1, 0, GH - 1);
      let weight = wx[gx] * wy[gy];
      let b = u32(iy * GW + ix) * 3u;
      let gm = f32(atomicLoad(&gridBuf[b + 0u])) / FIXED;
      let gv = vec2f(
        f32(atomicLoad(&gridBuf[b + 1u])) / FIXED,
        f32(atomicLoad(&gridBuf[b + 2u])) / FIXED
      );
      dens += weight * gm;
      newVel += weight * gv;
      let dpos = vec2f(f32(ix) + 0.5 - pos.x, f32(iy) + 0.5 - pos.y);
      let k = 4.0 * weight;
      c00 += k * gv.x * dpos.x;
      c01 += k * gv.x * dpos.y;
      c10 += k * gv.y * dpos.x;
      c11 += k * gv.y * dpos.y;
    }
  }

  let damp = select(select(0.9985, 0.9955, pInfo.x > 0.5), 0.9925, pInfo.x > 1.5);
  newVel *= damp;
  pos += newVel * DT;

  pos.x = clamp(pos.x, 4.1, GW_F - 4.1);
  pos.y = clamp(pos.y, 4.1, GH_F - 4.1);

  pPosVel[id] = vec4f(pos, newVel);
  pC[id] = vec4f(c00, c01, c10, c11);
  pMeta[id] = vec4f(pInfo.x, dens, length(newVel), pInfo.w);
}

// High-Resolution 960x540 Screen-Space Multi-Phase Density Splat!
@compute @workgroup_size(256)
fn cs_splat(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 131072u) { return; }

  let pv = pPosVel[id];
  let pInfo = pMeta[id];
  let uv = vec2f(pv.x / GW_F, pv.y / GH_F);
  let cx = i32(uv.x * f32(RW));
  let cy = i32(uv.y * f32(RH));

  let energy = u32(clamp(32.0 + pInfo.z * 32.0, 28.0, 140.0));
  let ch = select(select(0u, 1u, pInfo.x > 0.5), 2u, pInfo.x > 1.5);

  for (var dy = -1; dy <= 1; dy++) {
    let py = cy + dy;
    if (py < 0 || py >= i32(RH)) { continue; }
    for (var dx = -1; dx <= 1; dx++) {
      let px = cx + dx;
      if (px < 0 || px >= i32(RW)) { continue; }
      let w = select(select(1u, 2u, (dx == 0 || dy == 0)), 4u, (dx == 0 && dy == 0));
      let addVal = (energy * w) / 4u;
      let idx = (u32(py) * RW + u32(px)) * 3u + ch;
      atomicAdd(&splatBuf[idx], addVal);
    }
  }
}
`;

const DISPLAY_MPM_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  gravX: f32,
  gravY: f32,
  stiffness: f32,
  swirl: f32,
  bass: f32,
  reset: f32,
  joltCount: u32,
  joltPosVel: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var<storage, read> splatBuf: array<u32>;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

const RW: i32 = 960;
const RH: i32 = 540;

fn readSplat(px: i32, py: i32) -> vec3f {
  let b = u32(py * RW + px) * 3u;
  return vec3f(f32(splatBuf[b + 0u]), f32(splatBuf[b + 1u]), f32(splatBuf[b + 2u]));
}

fn sampleField(p: vec2f) -> vec3f {
  let gx = clamp(p.x * f32(RW) - 0.5, 0.0, f32(RW - 2));
  let gy = clamp(p.y * f32(RH) - 0.5, 0.0, f32(RH - 2));
  let x0 = i32(floor(gx));
  let y0 = i32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);

  let c00 = readSplat(x0, y0);
  let c10 = readSplat(x0 + 1, y0);
  let c01 = readSplat(x0, y0 + 1);
  let c11 = readSplat(x0 + 1, y0 + 1);

  return mix(mix(c00, c10, fx), mix(c01, c11, fx), fy) * 0.0032;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let eps = vec2f(2.0 / f32(RW), 2.0 / f32(RH));
  let fC = sampleField(uv);
  let fL = sampleField(uv - vec2f(eps.x, 0.0));
  let fR = sampleField(uv + vec2f(eps.x, 0.0));
  let fD = sampleField(uv - vec2f(0.0, eps.y));
  let fU = sampleField(uv + vec2f(0.0, eps.y));

  let hC = log(1.0 + (fC.x + fC.y + fC.z) * 1.55);
  let hL = log(1.0 + (fL.x + fL.y + fL.z) * 1.55);
  let hR = log(1.0 + (fR.x + fR.y + fR.z) * 1.55);
  let hD = log(1.0 + (fD.x + fD.y + fD.z) * 1.55);
  let hU = log(1.0 + (fU.x + fU.y + fU.z) * 1.55);

  let grad = vec2f(hR - hL, hU - hD);
  let n = normalize(vec3f(-grad.x * 3.1, grad.y * 3.1, 0.42));

  let total = fC.x + fC.y + fC.z + 0.0001;
  let wCyan = fC.x / total;
  let wMag  = fC.y / total;
  let wGold = fC.z / total;

  let colCyan = vec3f(0.04, 0.86, 1.00);
  let colMag  = vec3f(1.00, 0.16, 0.58);
  let colGold = vec3f(1.00, 0.74, 0.16);
  var baseCol = colCyan * wCyan + colMag * wMag + colGold * wGold;

  // Luminous shear seam where distinct continuum phases collide!
  let mixEnergy = (wCyan * wMag + wMag * wGold + wGold * wCyan) * 4.8;
  baseCol = mix(baseCol, vec3f(1.0, 0.98, 0.94), clamp(mixEnergy * 0.48, 0.0, 0.58));

  let l1 = normalize(vec3f(0.52, 0.78, 0.65));
  let l2 = normalize(vec3f(-0.70, -0.35, 0.60));
  let v = vec3f(0.0, 0.0, 1.0);
  let diff = 0.30 + 0.70 * max(dot(n, l1), 0.0) + 0.25 * max(dot(n, l2), 0.0);
  let spec1 = pow(max(dot(n, normalize(l1 + v)), 0.0), 64.0);
  let spec2 = pow(max(dot(n, normalize(l2 + v)), 0.0), 32.0);
  let fres = pow(1.0 - clamp(n.z, 0.0, 1.0), 2.5);

  let dCen = length((uv - vec2f(0.5)) * vec2f(1.777, 1.0));
  var bg = mix(vec3f(0.024, 0.030, 0.048), vec3f(0.008, 0.011, 0.019), clamp(dCen * 1.1, 0.0, 1.0));
  let gx = smoothstep(0.992, 1.0, abs(sin(uv.x * 50.265)));
  let gy = smoothstep(0.992, 1.0, abs(sin(uv.y * 28.274)));
  bg += vec3f(0.035, 0.055, 0.088) * max(gx, gy);

  // Subtle glowing rings around live Jolt Physics stirrer colliders!
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosVel[j];
    let juv = vec2f(jb.x / 192.0, jb.y / 108.0);
    let d = length((uv - juv) * vec2f(192.0, 108.0));
    let ring = exp(-abs(d - jb.w * 0.82) * 1.3);
    let core = smoothstep(jb.w * 0.70, jb.w * 0.44, d);
    bg += vec3f(0.55, 0.88, 1.0) * ring * 0.52 + vec3f(0.14, 0.24, 0.36) * core * 0.42;
  }

  let fluidMask = smoothstep(0.05, 0.38, hC);
  let thickness = clamp(hC * 0.72, 0.0, 1.45);
  let fluidCol = baseCol * diff * (0.55 + 0.58 * thickness)
               + vec3f(1.0, 0.98, 0.95) * spec1 * (1.05 + 0.55 * wCyan)
               + mix(colCyan, vec3f(1.0, 0.88, 0.72), wGold) * spec2 * 0.48
               + mix(baseCol, vec3f(0.95, 0.98, 1.0), 0.55) * fres * 0.70;

  var rgb = mix(bg, fluidCol, fluidMask);
  rgb += baseCol * clamp(hC * 0.24, 0.0, 0.28) * (1.0 - fluidMask * 0.5);

  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let pPosVelBuf = null;
let pCBuf = null;
let pMetaBuf = null;
let gridBuf = null;
let splatBuf = null;

let pInit = null;
let pClearGrid = null;
let pClearSplat = null;
let pP2G = null;
let pGridUpd = null;
let pG2P = null;
let pSplat = null;
let bgComp = null;

let pDisp = null;
let bgDisp = null;
let initialized = false;

function initGpu(device) {
  if (ready) return;
  uBuf = device.createBuffer({ size: 160, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const mkStore = (bytes) => device.createBuffer({
    size: bytes,
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });

  pPosVelBuf = mkStore(PARTICLE_COUNT * 16);
  pCBuf = mkStore(PARTICLE_COUNT * 16);
  pMetaBuf = mkStore(PARTICLE_COUNT * 16);
  gridBuf = mkStore(GCELLS * 3 * 4);
  splatBuf = mkStore(RCELLS * 3 * 4);

  const compMod = device.createShaderModule({ code: MLS_MPM_WGSL });
  const compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 5, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  const compPl = device.createPipelineLayout({ bindGroupLayouts: [compBgl] });
  pInit = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_init' } });
  pClearGrid = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_clear_grid' } });
  pClearSplat = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_clear_splat' } });
  pP2G = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_p2g' } });
  pGridUpd = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_grid_update' } });
  pG2P = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_g2p' } });
  pSplat = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_splat' } });

  bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: pPosVelBuf } },
      { binding: 2, resource: { buffer: pCBuf } },
      { binding: 3, resource: { buffer: pMetaBuf } },
      { binding: 4, resource: { buffer: gridBuf } },
      { binding: 5, resource: { buffer: splatBuf } },
    ],
  });

  const dispMod = device.createShaderModule({ code: DISPLAY_MPM_WGSL });
  const dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
    ],
  });
  pDisp = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [dispBgl] }),
    vertex: { module: dispMod, entryPoint: 'vs_main' },
    fragment: { module: dispMod, entryPoint: 'fs_main', targets: [{ format: 'bgra8unorm' }] },
  });
  bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: splatBuf } },
    ],
  });
  ready = true;
}

export function render(ctx) {
  const { device, canvas, width, height, time, frame, params, scene, audio, feedbackReset } = ctx;
  initGpu(device);

  const resetNow = !initialized || Boolean(feedbackReset) || frame === 0;
  initialized = true;

  const w = width || 1920;
  const h = height || 1080;
  const halfH = 1.61;
  const halfW = halfH * (w / Math.max(1, h));
  const bodies = (scene && Array.isArray(scene.bodies)) ? scene.bodies : [];
  const joltPacked = new Float32Array(MAX_JOLT * 4);
  let jCount = 0;
  for (let i = 0; i < bodies.length && jCount < MAX_JOLT; i++) {
    const b = bodies[i];
    if (!b || b.mass <= 0) continue;
    const uCoord = Math.max(0.05, Math.min(0.95, 0.5 + (b.x || 0) / (2 * halfW)));
    const vCoord = Math.max(0.06, Math.min(0.94, 0.5 - (b.y || 0) / (2 * halfH)));
    const radGrid = Math.max(8.5, Math.min(20.0, (Math.max(b.hx || 0.22, b.hy || 0.22) * 1.15 / (2 * halfH)) * GH));
    joltPacked[jCount * 4 + 0] = uCoord * GW;
    joltPacked[jCount * 4 + 1] = vCoord * GH;
    joltPacked[jCount * 4 + 2] = b.impact || 0;
    joltPacked[jCount * 4 + 3] = radGrid;
    jCount++;
  }

  const p = params || {};
  const gravAng = Number(p.gravAng ?? Math.PI * 0.5);
  const gravMag = Number(p.gravMag ?? 1.15);
  const raw = new ArrayBuffer(160);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = Math.cos(gravAng) * gravMag;
  f32[2] = Math.sin(gravAng) * gravMag;
  f32[3] = Number(p.stiff ?? 1.0);
  f32[4] = Number(p.swirl ?? 0.65);
  f32[5] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  f32[6] = resetNow ? 1.0 : 0.0;
  u32[7] = jCount;
  f32.set(joltPacked, 8);
  device.queue.writeBuffer(uBuf, 0, raw);

  const enc = device.createCommandEncoder();
  if (resetNow) {
    const cp = enc.beginComputePass();
    cp.setPipeline(pInit);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(PARTICLE_COUNT / 256);
    cp.end();
  }

  // 3 MLS-MPM physics substeps per 60fps frame = 180Hz continuum solver!
  for (let sub = 0; sub < 3; sub++) {
    {
      const cp = enc.beginComputePass();
      cp.setPipeline(pClearGrid);
      cp.setBindGroup(0, bgComp);
      cp.dispatchWorkgroups(Math.ceil(GCELLS / 256));
      cp.end();
    }
    {
      const cp = enc.beginComputePass();
      cp.setPipeline(pP2G);
      cp.setBindGroup(0, bgComp);
      cp.dispatchWorkgroups(PARTICLE_COUNT / 256);
      cp.end();
    }
    {
      const cp = enc.beginComputePass();
      cp.setPipeline(pGridUpd);
      cp.setBindGroup(0, bgComp);
      cp.dispatchWorkgroups(Math.ceil(GW / 16), Math.ceil(GH / 16));
      cp.end();
    }
    {
      const cp = enc.beginComputePass();
      cp.setPipeline(pG2P);
      cp.setBindGroup(0, bgComp);
      cp.dispatchWorkgroups(PARTICLE_COUNT / 256);
      cp.end();
    }
  }

  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pClearSplat);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(RCELLS / 256));
    cp.end();
  }
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pSplat);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(PARTICLE_COUNT / 256);
    cp.end();
  }

  {
    const outTex = canvas.getContext('webgpu').getCurrentTexture();
    const rp = enc.beginRenderPass({
      colorAttachments: [{
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0.01, g: 0.012, b: 0.02, a: 1 },
      }],
    });
    rp.setPipeline(pDisp);
    rp.setBindGroup(0, bgDisp);
    rp.draw(3);
    rp.end();
  }
  device.queue.submit([enc.finish()]);
}
