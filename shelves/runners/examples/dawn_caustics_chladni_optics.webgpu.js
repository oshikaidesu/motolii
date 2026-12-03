// Pure Google Dawn WebGPU @compute: 262,144 Spectral Photon Caustics x 262,144 Audio-Reactive Chladni Sand!
// Two genuine GPU physical simulations fused in one 1080p60 zero-copy Dawn compute pipeline:
//   1. 262,144 Spectral Photons (@compute): Snell's Law chromatic refraction (R=1.315, G=1.350, B=1.392 IOR)
//      through an undulating liquid-glass optical lens coupled to Jolt Physics ripples -> atomicAdd RGB caustics!
//   2. 262,144 Resonant Chladni Metallic Sand Grains (@compute): Driven by Kagi audio + morphing standing-wave
//      eigenmodes (m, n): cos(m*pi*x)*cos(n*pi*y) - cos(n*pi*x)*cos(m*pi*y) = 0 -> sharp sacred nodal crystals!
// --track@modeM:Chladni Mode M,1,9,3,0.1
// --track@modeN:Chladni Mode N,2,10,7,0.1
// --track@caust:Photon Caustics Gain,0.2,2.5,1.25,0.05
// --track@sand:Chladni Sand Gain,0.2,2.5,1.35,0.05
export const TITLE = 'Dawn @compute 262k Spectral Caustics x 262k Chladni Resonant Sand';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const PHOTON_COUNT = 262144; // 1024 workgroups * 256 threads
const SAND_COUNT = 262144;   // 1024 workgroups * 256 threads
const AW = 960;
const AH = 540;
const ACELLS = AW * AH;
const MAX_JOLT = 8;

const OPTICS_CHLADNI_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  modeM: f32,
  modeN: f32,
  caustGain: f32,
  sandGain: f32,
  bass: f32,
  reset: f32,
  joltCount: u32,
  joltPosRad: array<vec4f, 8>, // xy = UV [0..1], z = radius, w = impact
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var<storage, read_write> sandPos: array<vec4f>; // xy = uv [0..1], z = energy, w = seed
@group(0) @binding(2) var<storage, read_write> caustR: array<atomic<u32>>;
@group(0) @binding(3) var<storage, read_write> caustG: array<atomic<u32>>;
@group(0) @binding(4) var<storage, read_write> caustB: array<atomic<u32>>;
@group(0) @binding(5) var<storage, read_write> sandBuf: array<atomic<u32>>;

const AW: u32 = 960u;
const AH: u32 = 540u;
const PI: f32 = 3.14159265359;
const ASP: f32 = 16.0 / 9.0;

fn hash(n: u32) -> f32 {
  var x = n;
  x = (x ^ 61u) ^ (x >> 16u);
  x = x + (x << 3u);
  x = x ^ (x >> 4u);
  x = x * 0x27d4eb2du;
  x = x ^ (x >> 15u);
  return f32(x) / 4294967295.0;
}

// Analytical undulating optical lens heightfield coupled to live Jolt Physics bodies!
fn lensHeight(uv: vec2f) -> f32 {
  let t = u.time;
  let p = (uv - vec2f(0.5)) * vec2f(ASP, 1.0);
  // Multi-harmonic optical glass wave surface
  var h = 0.042 * sin(p.x * 7.5 + t * 2.1) * cos(p.y * 6.5 - t * 1.7)
        + 0.026 * cos(length(p) * 14.0 - t * 3.2)
        + 0.018 * sin((p.x - p.y) * 11.0 + t * 2.5);
  // Live Jolt Physics wave emitters create moving optical focusing lenses!
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosRad[j];
    let d = vec2f((uv.x - jb.x) * ASP, uv.y - jb.y);
    let r = length(d);
    h += 0.075 * exp(-r * r * 38.0) * (1.0 + 0.35 * sin(r * 42.0 - t * 9.0));
  }
  return h;
}

// 2D Chladni Plate Standing-Wave Amplitude W(x, y) in [-2..2]
fn chladniWave(uv: vec2f) -> f32 {
  let x = (uv.x - 0.5) * 1.85;
  let y = (uv.y - 0.5) * 1.08;
  let m = u.modeM;
  let n = u.modeN;
  return cos(m * PI * x) * cos(n * PI * y) - cos(n * PI * x) * cos(m * PI * y);
}

@compute @workgroup_size(256)
fn cs_clear_buffers(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= AW * AH) { return; }
  // Fast temporal decay on RGB caustics & crisp decay on metallic sand buffer
  let r = atomicLoad(&caustR[i]);
  let g = atomicLoad(&caustG[i]);
  let b = atomicLoad(&caustB[i]);
  let s = atomicLoad(&sandBuf[i]);
  let rst = u.reset > 0.5;
  atomicStore(&caustR[i], select((r * 42u) / 100u, 0u, rst));
  atomicStore(&caustG[i], select((g * 42u) / 100u, 0u, rst));
  atomicStore(&caustB[i], select((b * 42u) / 100u, 0u, rst));
  atomicStore(&sandBuf[i], select((s * 55u) / 100u, 0u, rst));
}

// 1. Trace 262,144 Spectral Photons through Liquid-Glass Lens via Snell's Law -> Dispersive RGB Caustics!
@compute @workgroup_size(256)
fn cs_trace_photons(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 262144u) { return; }

  // Stratified quasi-random photon grid across the optical aperture (512 x 512!)
  let gx = id & 511u;
  let gy = id >> 9u;
  let jx = hash(id * 1664525u + u32(u.time * 240.0) + 17u);
  let jy = hash(id * 22695477u + u32(u.time * 360.0) + 53u);
  let uv = vec2f((f32(gx) + jx) / 512.0, (f32(gy) + jy) / 512.0);

  // Finite-difference optical surface normal
  let eps = 0.0022;
  let hL = lensHeight(uv - vec2f(eps, 0.0));
  let hR = lensHeight(uv + vec2f(eps, 0.0));
  let hT = lensHeight(uv - vec2f(0.0, eps));
  let hB = lensHeight(uv + vec2f(0.0, eps));
  let grad = vec2f((hR - hL) / (2.0 * eps), (hB - hT) / (2.0 * eps));
  let N = normalize(vec3f(-grad.x, -grad.y, 1.0));

  // Incident collimated overhead studio light ray I = (0, 0, -1)
  let I = vec3f(0.0, 0.0, -1.0);
  let slabDist = 0.24;

  // Spectral Snell refraction for R (650nm), G (532nm), B (450nm) wavelengths!
  let rR = refract(I, N, 1.0 / 1.312);
  let rG = refract(I, N, 1.0 / 1.352);
  let rB = refract(I, N, 1.0 / 1.396);

  let hitR = uv + vec2f(rR.x / ASP, rR.y) * (slabDist / max(0.25, -rR.z));
  let hitG = uv + vec2f(rG.x / ASP, rG.y) * (slabDist / max(0.25, -rG.z));
  let hitB = uv + vec2f(rB.x / ASP, rB.y) * (slabDist / max(0.25, -rB.z));

  if (hitR.x > 0.002 && hitR.x < 0.998 && hitR.y > 0.002 && hitR.y < 0.998) {
    let idxR = u32(hitR.y * f32(AH)) * AW + u32(hitR.x * f32(AW));
    atomicAdd(&caustR[idxR], 8u);
  }
  if (hitG.x > 0.002 && hitG.x < 0.998 && hitG.y > 0.002 && hitG.y < 0.998) {
    let idxG = u32(hitG.y * f32(AH)) * AW + u32(hitG.x * f32(AW));
    atomicAdd(&caustG[idxG], 8u);
  }
  if (hitB.x > 0.002 && hitB.x < 0.998 && hitB.y > 0.002 && hitB.y < 0.998) {
    let idxB = u32(hitB.y * f32(AH)) * AW + u32(hitB.x * f32(AW));
    atomicAdd(&caustB[idxB], 8u);
  }
}

// 2. Step 262,144 Metallic Chladni Resonant Sand Particles toward Standing-Wave Nodal Lines!
@compute @workgroup_size(256)
fn cs_step_chladni(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 262144u) { return; }

  var p = sandPos[id];
  if (u.reset > 0.5 || p.x <= 0.002 || p.x >= 0.998 || p.y <= 0.002 || p.y >= 0.998) {
    let h1 = hash(id * 1664525u + 31u);
    let h2 = hash(id * 22695477u + 97u);
    let h3 = hash(id * 747796405u + 137u);
    p = vec4f(0.04 + h1 * 0.92, 0.08 + h2 * 0.84, 0.0, h3);
  }

  let wVal = chladniWave(p.xy);
  let amp = abs(wVal);

  // Stochastic acoustic vibration kicks grains off high-amplitude anti-nodes (|W| > 0)
  // while nodal lines (|W| ~ 0) remain tranquil traps where crystalline sand settles!
  let rnd1 = hash(id * 1103515245u + u32(u.time * 1200.0) + 11u) - 0.5;
  let rnd2 = hash(id * 214013u + u32(u.time * 1700.0) + 29u) - 0.5;

  // Gradient descent gently pulls particles down |W|^2 while acoustic jitter bounces them
  let eps = 0.0025;
  let dWx = abs(chladniWave(p.xy + vec2f(eps, 0.0))) - abs(chladniWave(p.xy - vec2f(eps, 0.0)));
  let dWy = abs(chladniWave(p.xy + vec2f(0.0, eps))) - abs(chladniWave(p.xy - vec2f(0.0, eps)));
  let pull = -vec2f(dWx, dWy) * (0.28 + u.bass * 0.16);
  let kick = vec2f(rnd1 / ASP, rnd2) * (amp * (0.042 + u.bass * 0.036) + 0.0008);

  p.x = clamp(p.x + pull.x + kick.x, 0.015, 0.985);
  p.y = clamp(p.y + pull.y + kick.y, 0.035, 0.965);
  p.z = amp;
  sandPos[id] = p;

  let ax = u32(clamp(p.x * f32(AW), 0.0, f32(AW - 1u)));
  let ay = u32(clamp(p.y * f32(AH), 0.0, f32(AH - 1u)));
  let settle = u32(clamp(16.0 - amp * 9.0, 4.0, 18.0));
  atomicAdd(&sandBuf[ay * AW + ax], settle);
}
`;

const DISPLAY_OPTICS_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  modeM: f32,
  modeN: f32,
  caustGain: f32,
  sandGain: f32,
  bass: f32,
  reset: f32,
  joltCount: u32,
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var<storage, read> caustR: array<u32>;
@group(0) @binding(2) var<storage, read> caustG: array<u32>;
@group(0) @binding(3) var<storage, read> caustB: array<u32>;
@group(0) @binding(4) var<storage, read> sandBuf: array<u32>;

const AW: u32 = 960u;
const AH: u32 = 540u;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

fn sampleCross(bufIdx: u32, ax: i32, ay: i32) -> f32 {
  let c = u32(ay) * AW + u32(ax);
  let l = u32(ay) * AW + u32(ax - 1);
  let r = u32(ay) * AW + u32(ax + 1);
  let t = u32(ay - 1) * AW + u32(ax);
  let b = u32(ay + 1) * AW + u32(ax);
  if (bufIdx == 0u) {
    return f32(caustR[c]) * 0.52 + f32(caustR[l] + caustR[r] + caustR[t] + caustR[b]) * 0.12;
  } else if (bufIdx == 1u) {
    return f32(caustG[c]) * 0.52 + f32(caustG[l] + caustG[r] + caustG[t] + caustG[b]) * 0.12;
  } else if (bufIdx == 2u) {
    return f32(caustB[c]) * 0.52 + f32(caustB[l] + caustB[r] + caustB[t] + caustB[b]) * 0.12;
  }
  return f32(sandBuf[c]) * 0.65 + f32(sandBuf[l] + sandBuf[r] + sandBuf[t] + sandBuf[b]) * 0.0875;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let ax = i32(clamp(uv.x * f32(AW), 1.0, f32(AW - 2u)));
  let ay = i32(clamp(uv.y * f32(AH), 1.0, f32(AH - 2u)));

  // 1. Dispersive Spectral Photon Caustics (real Snell-law RGB chromatic focusing!)
  let cr = log2(1.0 + sampleCross(0u, ax, ay) * 0.042) * 0.44 * u.caustGain;
  let cg = log2(1.0 + sampleCross(1u, ax, ay) * 0.042) * 0.44 * u.caustGain;
  let cb = log2(1.0 + sampleCross(2u, ax, ay) * 0.042) * 0.44 * u.caustGain;
  // Boost spectral saturation so prismatic cyan/gold/magenta caustic filaments pop!
  let caustRaw = vec3f(cr, cg, cb);
  let cLum = dot(caustRaw, vec3f(0.299, 0.587, 0.114));
  let caustCol = mix(vec3f(cLum), caustRaw, 1.48);

  // 2. Metallic Silver-Gold Chladni Resonant Sand Crystals!
  let sDens = log2(1.0 + sampleCross(3u, ax, ay) * 0.048) * 0.55 * u.sandGain;
  // Sand grains catch the local chromatic caustics light!
  let sandTint = mix(vec3f(0.95, 0.90, 0.78), vec3f(1.0, 0.84, 0.56) + caustCol * 0.75, 0.55);

  // Deep matte obsidian optical laboratory table with subtle radial calibration vignette
  let dCen = length(uv - vec2f(0.5));
  let bg = mix(vec3f(0.022, 0.026, 0.042), vec3f(0.008, 0.010, 0.018), clamp(dCen * 1.45, 0.0, 1.0));

  var rgb = bg + max(caustCol, vec3f(0.0)) * 0.92 + sandTint * clamp(sDens, 0.0, 1.65);

  // Subtle optical bench calibration reticle
  let gx = smoothstep(0.994, 1.0, abs(sin(uv.x * 37.699)));
  let gy = smoothstep(0.994, 1.0, abs(sin(uv.y * 21.205)));
  rgb += vec3f(0.04, 0.06, 0.10) * max(gx, gy);

  // ACES filmic tone map
  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let sandPosBuf = null;
let caustRBuf = null;
let caustGBuf = null;
let caustBBuf = null;
let sandAccumBuf = null;

let pClear = null;
let pPhotons = null;
let pChladni = null;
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
  sandPosBuf = mkStore(SAND_COUNT * 16);
  caustRBuf = mkStore(ACELLS * 4);
  caustGBuf = mkStore(ACELLS * 4);
  caustBBuf = mkStore(ACELLS * 4);
  sandAccumBuf = mkStore(ACELLS * 4);

  const compMod = device.createShaderModule({ code: OPTICS_CHLADNI_WGSL });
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
  pClear = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_clear_buffers' } });
  pPhotons = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_trace_photons' } });
  pChladni = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_step_chladni' } });
  bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: sandPosBuf } },
      { binding: 2, resource: { buffer: caustRBuf } },
      { binding: 3, resource: { buffer: caustGBuf } },
      { binding: 4, resource: { buffer: caustBBuf } },
      { binding: 5, resource: { buffer: sandAccumBuf } },
    ],
  });

  const dispMod = device.createShaderModule({ code: DISPLAY_OPTICS_WGSL });
  const dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
      { binding: 3, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
      { binding: 4, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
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
      { binding: 1, resource: { buffer: caustRBuf } },
      { binding: 2, resource: { buffer: caustGBuf } },
      { binding: 3, resource: { buffer: caustBBuf } },
      { binding: 4, resource: { buffer: sandAccumBuf } },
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
    joltPacked[jCount * 4 + 0] = Math.max(0.06, Math.min(0.94, 0.5 + (b.x || 0) / (2 * halfW)));
    joltPacked[jCount * 4 + 1] = Math.max(0.08, Math.min(0.92, 0.5 - (b.y || 0) / (2 * halfH)));
    joltPacked[jCount * 4 + 2] = Math.max(0.05, Math.min(0.14, (Math.max(b.hx || 0.18, b.hy || 0.18) * 0.9) / (2 * halfH)));
    joltPacked[jCount * 4 + 3] = b.impact || 0;
    jCount++;
  }

  const p = params || {};
  const raw = new ArrayBuffer(160);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = Number(p.modeM ?? 3.0);
  f32[2] = Number(p.modeN ?? 7.0);
  f32[3] = Number(p.caust ?? 1.25);
  f32[4] = Number(p.sand ?? 1.35);
  f32[5] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  f32[6] = resetNow ? 1.0 : 0.0;
  u32[7] = jCount;
  f32.set(joltPacked, 8);
  device.queue.writeBuffer(uBuf, 0, raw);

  const enc = device.createCommandEncoder();
  // 1. Decay HDR caustics & sand buffers
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pClear);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(ACELLS / 256));
    cp.end();
  }
  // 2. Trace 262,144 Spectral Photons (Snell R/G/B refraction -> atomicAdd!)
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pPhotons);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(PHOTON_COUNT / 256);
    cp.end();
  }
  // 3. Step 262,144 Audio-Reactive Chladni Resonant Sand Particles!
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pChladni);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(SAND_COUNT / 256);
    cp.end();
  }
  // 4. Composite Spectral Caustics + Chladni Crystals to Dawn IOSurface!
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
