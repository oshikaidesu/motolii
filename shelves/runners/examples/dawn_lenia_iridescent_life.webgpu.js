// Pure Google Dawn WebGPU @compute: 3-Species Symbiotic Lenia Artificial Life x Soap-Film Thin-Film Iridescence!
// Continuous Cellular Automata (Bert Chan's Lenia) generalized to a 3-channel living ecosystem on a 320x180 grid
// with large smooth R=8 radial ring kernels so individual translucent cell-organisms, pulsing coral reefs,
// and fission waves swim & breathe cleanly over deep dark-field space without over-saturation!
// Coupled to live Skia Graphite structured-light geometry (NEEDS_INPUT), live Jolt bio-spores (NEEDS_SCENE),
// Kagi audio bass pulses, and Silver Bullet #5 causal feedback timeline (NEEDS_FEEDBACK).
// --track@mu:Growth Center,0.12,0.34,0.22,0.005
// --track@sigma:Growth Width,0.02,0.09,0.044,0.002
// --track@dt:Metabolism,0.04,0.24,0.12,0.01
// --track@film:Soap Film Gain,0.2,2.2,1.15,0.05
export const TITLE = 'Dawn @compute 3-Species Lenia Alife x Soap-Film Iridescence';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const LW = 320;
const LH = 180;
const LCELLS = LW * LH;
const MAX_JOLT = 8;

const LENIA_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  mu: f32,
  sigma: f32,
  dt: f32,
  filmGain: f32,
  bass: f32,
  reset: f32,
  joltCount: u32,
  hasInput: u32,
  pad0: u32,
  pad1: u32,
  pad2: u32,
  joltPosRad: array<vec4f, 8>, // xy = UV [0..1], z = radius, w = impact
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read> stateIn: array<vec4f>;
@group(0) @binding(4) var<storage, read_write> stateOut: array<vec4f>;

const LW: i32 = 320;
const LH: i32 = 180;
const PI: f32 = 3.14159265359;

fn growthBell(val: f32, mu: f32, sigma: f32) -> f32 {
  let d = (val - mu) / max(0.005, sigma);
  return 2.0 * exp(-0.5 * d * d) - 1.0;
}

@compute @workgroup_size(16, 16)
fn cs_step_lenia(@builtin(global_invocation_id) gid: vec3u) {
  let x = i32(gid.x);
  let y = i32(gid.y);
  if (x >= LW || y >= LH) { return; }

  let idx = u32(y * LW + x);
  let uv = (vec2f(f32(x), f32(y)) + vec2f(0.5)) / vec2f(f32(LW), f32(LH));

  var laserEnergy = 0.0;
  if (u.hasInput > 0u) {
    let inCol = textureSampleLevel(inputTex, samp, uv, 0.0);
    laserEnergy = max(max(inCol.r, inCol.g), inCol.b) * inCol.a;
  }

  // Initial inoculation: distinct organic Lenia rings & asymmetric orbium pods in dark space
  if (u.reset > 0.5) {
    let p = (uv - vec2f(0.5)) * vec2f(16.0 / 9.0, 1.0);
    var c0 = 0.0;
    var c1 = 0.0;
    var c2 = 0.0;

    // 7 distinct circular micro-organisms arranged in golden-angle constellation
    for (var k = 0; k < 7; k++) {
      let kf = f32(k);
      let ang = kf * 2.39996 + 0.3;
      let dist = 0.14 + kf * 0.055;
      let ctr = vec2f(cos(ang) * dist * 1.35, sin(ang) * dist * 0.92);
      let d = length(p - ctr);
      let ring = exp(-pow((d - 0.058) / 0.022, 2.0));
      let core = exp(-pow(d / 0.036, 2.0));
      if (k % 3 == 0) {
        c0 = max(c0, ring * 0.92 + core * 0.35);
      } else if (k % 3 == 1) {
        c1 = max(c1, ring * 0.90 + core * 0.30);
      } else {
        c2 = max(c2, ring * 0.88 + core * 0.38);
      }
    }
    stateOut[idx] = vec4f(clamp(c0, 0.0, 1.0), clamp(c1, 0.0, 1.0), clamp(c2, 0.0, 1.0), 0.0);
    return;
  }

  // Smooth large-scale R = 8 Lenia radial shell convolution (17x17 disc -> lush macroscopic organisms!)
  var acc0 = 0.0;
  var acc1 = 0.0;
  var acc2 = 0.0;
  var wSum0 = 0.0;
  var wSum1 = 0.0;
  var wSum2 = 0.0;

  let R = 8;
  let Rf = 8.0;
  for (var dy = -R; dy <= R; dy++) {
    let ny = (y + dy + LH) % LH;
    for (var dx = -R; dx <= R; dx++) {
      let d2 = f32(dx * dx + dy * dy);
      if (d2 > Rf * Rf + 0.25) { continue; }
      let dist = sqrt(d2) / Rf;
      let nx = (x + dx + LW) % LW;
      let s = stateIn[u32(ny * LW + nx)];

      // K0: Classic Orbium single smooth ring (r = 0.50)
      let k0 = exp(-pow((dist - 0.50) / 0.16, 2.0));
      // K1: Symbiont coral double-shell (r = 0.34 & r = 0.78)
      let k1 = exp(-pow((dist - 0.34) / 0.13, 2.0)) + 0.55 * exp(-pow((dist - 0.78) / 0.12, 2.0));
      // K2: Predator wave ring (r = 0.62)
      let k2 = exp(-pow((dist - 0.62) / 0.18, 2.0));

      acc0 += s.x * k0;
      wSum0 += k0;
      acc1 += s.y * k1;
      wSum1 += k1;
      acc2 += s.z * k2;
      wSum2 += k2;
    }
  }

  let u0 = acc0 / max(0.0001, wSum0);
  let u1 = acc1 / max(0.0001, wSum1);
  let u2 = acc2 / max(0.0001, wSum2);
  let cur = stateIn[idx];

  // Tight ecological carrying capacity prevents global white-out!
  // Species thrive on optimal neighborhood rings and self-regulate via mutual predation & crowding inhibition.
  let crowd = max(0.0, (u0 + u1 + u2) - 0.62);
  let bassShift = u.bass * 0.018;

  let g0 = growthBell(u0, u.mu + bassShift, u.sigma)
         + 0.22 * growthBell(u1, u.mu + 0.02, u.sigma * 1.15)
         - 0.55 * u2
         - 1.45 * crowd;

  let g1 = growthBell(u1, u.mu + 0.02 - bassShift * 0.5, u.sigma * 1.05)
         + 0.18 * growthBell(u0, u.mu, u.sigma * 1.15)
         - 0.48 * u0
         - 1.45 * crowd;

  let g2 = growthBell(u2, u.mu - 0.015 + bassShift * 0.7, u.sigma * 0.96)
         + 0.30 * growthBell(u0, u.mu + 0.06, u.sigma * 1.25)
         - 0.52 * u1
         - 1.35 * crowd;

  var n0 = cur.x + u.dt * g0;
  var n1 = cur.y + u.dt * g1;
  var n2 = cur.z + u.dt * g2;

  // Live Skia Graphite structured-light architectural lines gently seed bioluminescent coral only where sparse
  if (laserEnergy > 0.06) {
    let room = clamp(1.0 - (cur.x + cur.y + cur.z) * 0.85, 0.0, 1.0);
    n1 += laserEnergy * 0.16 * room;
    n0 += laserEnergy * 0.08 * room;
  }

  // Live Jolt Physics bio-spores carve rings and inject fresh gliding Orbium pods
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosRad[j];
    let d = vec2f((uv.x - jb.x) * (16.0 / 9.0), uv.y - jb.y);
    let r = length(d);
    let sporeRing = exp(-pow((r - jb.z * 0.72) / 0.022, 2.0));
    let sporeCore = exp(-pow(r / 0.030, 2.0));
    if ((j & 1u) == 0u) {
      n0 += sporeRing * 0.18;
      n2 = max(0.0, n2 - sporeCore * 0.25);
    } else {
      n2 += sporeRing * 0.18;
      n1 = max(0.0, n1 - sporeCore * 0.25);
    }
  }

  // Soft outer vignette damping so colonies stay beautifully framed inside the microscope dish
  let edgeDist = length((uv - vec2f(0.5)) * vec2f(1.05, 1.18));
  let dishDamp = smoothstep(0.56, 0.76, edgeDist);
  n0 -= dishDamp * 0.08;
  n1 -= dishDamp * 0.08;
  n2 -= dishDamp * 0.08;

  let delta = abs(n0 - cur.x) + abs(n1 - cur.y) + abs(n2 - cur.z);
  let act = mix(cur.w, clamp(delta * 5.0, 0.0, 1.0), 0.22);

  stateOut[idx] = vec4f(
    clamp(n0, 0.0, 1.0),
    clamp(n1, 0.0, 1.0),
    clamp(n2, 0.0, 1.0),
    act
  );
}
`;

const DISPLAY_LENIA_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  mu: f32,
  sigma: f32,
  dt: f32,
  filmGain: f32,
  bass: f32,
  reset: f32,
  joltCount: u32,
  hasInput: u32,
  pad0: u32,
  pad1: u32,
  pad2: u32,
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read> stateBuf: array<vec4f>;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

const LW: i32 = 320;
const LH: i32 = 180;
const PI: f32 = 3.14159265359;

fn sampleState(uv: vec2f) -> vec4f {
  let gx = clamp(uv.x * f32(LW) - 0.5, 0.0, f32(LW - 2));
  let gy = clamp(uv.y * f32(LH) - 0.5, 0.0, f32(LH - 2));
  let x0 = i32(floor(gx));
  let y0 = i32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);

  let i00 = u32(y0 * LW + x0);
  let i10 = i00 + 1u;
  let i01 = i00 + u32(LW);
  let i11 = i01 + 1u;

  let m0 = mix(stateBuf[i00], stateBuf[i10], fx);
  let m1 = mix(stateBuf[i01], stateBuf[i11], fx);
  return mix(m0, m1, fy);
}

// Physical Soap-Film Thin-Film Interference (n = 1.333 aqueous lipid membrane)
fn soapFilmSpectrum(cosTheta: f32, thicknessNm: f32) -> vec3f {
  let nFilm = 1.333;
  let sinT2 = max(0.0, 1.0 - cosTheta * cosTheta) / (nFilm * nFilm);
  let cosT = sqrt(max(0.0, 1.0 - sinT2));
  let opd = 2.0 * nFilm * thicknessNm * cosT;
  let phase = (2.0 * PI * opd) / vec3f(645.0, 532.0, 455.0) + vec3f(PI);
  return 0.5 + 0.5 * cos(phase);
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let eps = vec2f(1.35 / f32(LW), 1.35 / f32(LH));
  let sC = sampleState(uv);
  let sL = sampleState(uv - vec2f(eps.x, 0.0));
  let sR = sampleState(uv + vec2f(eps.x, 0.0));
  let sD = sampleState(uv - vec2f(0.0, eps.y));
  let sU = sampleState(uv + vec2f(0.0, eps.y));

  let hC = sC.x + sC.y + sC.z;
  let hL = sL.x + sL.y + sL.z;
  let hR = sR.x + sR.y + sR.z;
  let hD = sD.x + sD.y + sD.z;
  let hU = sU.x + sU.y + sU.z;

  let grad = vec2f(hR - hL, hU - hD);
  let n = normalize(vec3f(-grad.x * 4.2, grad.y * 4.2, 0.45));
  let ndv = clamp(n.z, 0.0, 1.0);
  let fres = pow(1.0 - ndv, 2.4);

  let thicknessNm = 240.0
    + sC.x * 260.0
    + sC.y * 220.0
    + sC.z * 290.0
    + sC.w * 95.0
    + sin(uv.x * 7.0 - uv.y * 5.0 + u.time * 1.2) * 35.0;
  let soapCol = soapFilmSpectrum(ndv, thicknessNm);

  // Jewel-toned translucent dark-field microscopy palette (never clips to flat white!)
  let total = hC + 0.0001;
  let w0 = sC.x / total;
  let w1 = sC.y / total;
  let w2 = sC.z / total;
  let speciesTint = vec3f(0.02, 0.78, 0.68) * w0
                  + vec3f(0.95, 0.62, 0.14) * w1
                  + vec3f(0.68, 0.16, 0.96) * w2;

  let l1 = normalize(vec3f(0.45, 0.78, 0.68));
  let l2 = normalize(vec3f(-0.72, -0.32, 0.62));
  let v = vec3f(0.0, 0.0, 1.0);
  let spec1 = pow(max(dot(n, normalize(l1 + v)), 0.0), 84.0);
  let spec2 = pow(max(dot(n, normalize(l2 + v)), 0.0), 38.0);

  // Deep velvety dark-field microscope slide with fine optical reticle
  let dCen = length((uv - vec2f(0.5)) * vec2f(1.777, 1.0));
  var bg = mix(vec3f(0.016, 0.021, 0.036), vec3f(0.005, 0.007, 0.014), clamp(dCen * 1.05, 0.0, 1.0));
  let gx = smoothstep(0.994, 1.0, abs(sin(uv.x * 43.982)));
  let gy = smoothstep(0.994, 1.0, abs(sin(uv.y * 24.740)));
  bg += vec3f(0.024, 0.044, 0.072) * max(gx, gy);

  // Translucent jelly-like dark-field rendering: interior is deep jewel glass, rim glows with soap-film iridescence!
  let lifeMask = smoothstep(0.04, 0.36, hC);
  let membraneEdge = clamp(length(grad) * 2.8, 0.0, 1.0);
  let interior = speciesTint * (0.20 + 0.55 * clamp(hC * 0.75, 0.0, 1.0)) * (0.35 + 0.65 * (1.0 - ndv * 0.45));
  let iridMembrane = soapCol * (0.14 + 0.78 * fres + 0.58 * membraneEdge) * u.filmGain;
  let cellCol = interior
              + iridMembrane
              + mix(vec3f(1.0), soapCol, 0.4) * spec1 * 1.15
              + soapCol * spec2 * 0.42
              + speciesTint * sC.w * 0.38;

  var rgb = mix(bg, cellCol, lifeMask);

  // Crisp overlay of live Skia Graphite structured-light laser architecture (NEEDS_INPUT)
  if (u.hasInput > 0u) {
    let inCol = textureSampleLevel(inputTex, samp, uv, 0.0);
    let inBlur = (
      textureSampleLevel(inputTex, samp, uv + vec2f(eps.x * 1.2, 0.0), 0.0) +
      textureSampleLevel(inputTex, samp, uv - vec2f(eps.x * 1.2, 0.0), 0.0) +
      textureSampleLevel(inputTex, samp, uv + vec2f(0.0, eps.y * 1.2), 0.0) +
      textureSampleLevel(inputTex, samp, uv - vec2f(0.0, eps.y * 1.2), 0.0)
    ) * 0.25;
    rgb += inBlur.rgb * inBlur.a * 0.32 + inCol.rgb * inCol.a * 0.72;
  }

  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let stateA = null;
let stateB = null;
let dummyInTex = null;
let samp = null;
let compBgl = null;
let pStep = null;
let dispBgl = null;
let pDisp = null;
let ping = 0;
let initialized = false;

function initGpu(device) {
  if (ready) return;
  uBuf = device.createBuffer({ size: 176, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const mkStore = (bytes) => device.createBuffer({
    size: bytes,
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  stateA = mkStore(LCELLS * 16);
  stateB = mkStore(LCELLS * 16);

  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 0]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: LENIA_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  pStep = device.createComputePipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [compBgl] }),
    compute: { module: compMod, entryPoint: 'cs_step_lenia' },
  });

  const dispMod = device.createShaderModule({ code: DISPLAY_LENIA_WGSL });
  dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
    ],
  });
  pDisp = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [dispBgl] }),
    vertex: { module: dispMod, entryPoint: 'vs_main' },
    fragment: { module: dispMod, entryPoint: 'fs_main', targets: [{ format: 'bgra8unorm' }] },
  });
  ready = true;
}

export function render(ctx) {
  const { device, canvas, width, height, time, frame, params, inputTexture, scene, audio, feedbackReset } = ctx;
  initGpu(device);

  const resetNow = !initialized || Boolean(feedbackReset) || frame === 0;
  initialized = true;
  if (resetNow) ping = 0;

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
    joltPacked[jCount * 4 + 2] = Math.max(0.04, Math.min(0.14, (Math.max(b.hx || 0.2, b.hy || 0.2) * 0.9) / (2 * halfH)));
    joltPacked[jCount * 4 + 3] = b.impact || 0;
    jCount++;
  }

  const p = params || {};
  const raw = new ArrayBuffer(176);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = Number(p.mu ?? 0.22);
  f32[2] = Number(p.sigma ?? 0.044);
  f32[3] = Number(p.dt ?? 0.12);
  f32[4] = Number(p.film ?? 1.15);
  f32[5] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  f32[6] = resetNow ? 1.0 : 0.0;
  u32[7] = jCount;
  u32[8] = inputTexture ? 1 : 0;
  u32[9] = 0;
  u32[10] = 0;
  u32[11] = 0;
  f32.set(joltPacked, 12);
  device.queue.writeBuffer(uBuf, 0, raw);

  const inView = (inputTexture || dummyInTex).createView();
  const enc = device.createCommandEncoder();

  // Run 2 continuous Lenia substeps per frame
  const steps = resetNow ? 1 : 2;
  let lastOut = stateB;
  for (let s = 0; s < steps; s++) {
    const sIn = ping === 0 ? stateA : stateB;
    const sOut = ping === 0 ? stateB : stateA;
    ping = 1 - ping;
    lastOut = sOut;

    const bgComp = device.createBindGroup({
      layout: compBgl,
      entries: [
        { binding: 0, resource: { buffer: uBuf } },
        { binding: 1, resource: inView },
        { binding: 2, resource: samp },
        { binding: 3, resource: { buffer: sIn } },
        { binding: 4, resource: { buffer: sOut } },
      ],
    });
    const cp = enc.beginComputePass();
    cp.setPipeline(pStep);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(LW / 16), Math.ceil(LH / 16));
    cp.end();
  }

  const bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: lastOut } },
    ],
  });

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
  device.queue.submit([enc.finish()]);
}
