// Pure Google Dawn WebGPU @compute: Razor-Sharp Solid Block-Swap, Hard Pixel-Sort & Jolt Fracture!
// Zero blur, zero muddy averaging, 100% opaque crisp pixels: maintains a 16-frame crisp GPU VRAM history buffer,
// teleports hard rectangular blocks across space & time, runs crisp luminance-threshold directional pixel-sorting,
// and blasts hard framed fracture cutouts wherever live Jolt Physics bodies (`NEEDS_SCENE`) slam through!
// --track@chaos:Block Teleport Chaos,0.0,1.0,0.68,0.02
// --track@sort:Pixel-Sort Stretch,0.0,1.0,0.65,0.02
// --track@rate:Glitch Cadence Hz,1.0,24.0,9.0,0.5
export const TITLE = 'Dawn @compute Solid Block-Swap & Hard Pixel-Sort';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const RW = 960;
const RH = 540;
const SLICES = 16;
const SLICE_PIXELS = RW * RH;
const MAX_JOLT = 8;

const REC_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  chaos: f32,
  sortAmt: f32,
  rateHz: f32,
  bass: f32,
  writeSlice: u32,
  filledSlices: u32,
  joltCount: u32,
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read_write> ringBuf: array<u32>;

const RW: u32 = 960u;
const RH: u32 = 540u;

@compute @workgroup_size(16, 16)
fn cs_record(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= RW || gid.y >= RH) { return; }
  let uv = (vec2f(f32(gid.x), f32(gid.y)) + vec2f(0.5)) / vec2f(f32(RW), f32(RH));
  let c = clamp(textureSampleLevel(inputTex, samp, uv, 0.0), vec4f(0.0), vec4f(1.0));
  ringBuf[u.writeSlice * (RW * RH) + gid.y * RW + gid.x] = pack4x8unorm(c);
}
`;

const DISP_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  chaos: f32,
  sortAmt: f32,
  rateHz: f32,
  bass: f32,
  writeSlice: u32,
  filledSlices: u32,
  joltCount: u32,
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read> ringBuf: array<u32>;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

const RW: u32 = 960u;
const RH: u32 = 540u;
const SLICES: u32 = 16u;

fn hash21(p: vec2f) -> f32 {
  var q = fract(p * vec2f(127.1, 311.7));
  q += dot(q, q + 34.5);
  return fract(q.x * q.y);
}

fn luma(c: vec3f) -> f32 {
  return dot(c, vec3f(0.2126, 0.7152, 0.0722));
}

fn readCrisp(uv: vec2f, lagFrames: u32) -> vec3f {
  let cUv = fract(uv + vec2f(1.0));
  if (lagFrames == 0u) {
    return clamp(textureSampleLevel(inputTex, samp, clamp(cUv, vec2f(0.0005), vec2f(0.9995)), 0.0).rgb, vec3f(0.0), vec3f(1.0));
  }
  let maxLag = max(1u, min(SLICES - 1u, u.filledSlices));
  let lag = min(lagFrames, maxLag - 1u);
  let sliceIdx = (u.writeSlice + SLICES - lag) % SLICES;
  let px = clamp(u32(cUv.x * f32(RW)), 0u, RW - 1u);
  let py = clamp(u32(cUv.y * f32(RH)), 0u, RH - 1u);
  return unpack4x8unorm(ringBuf[sliceIdx * (RW * RH) + py * RW + px]).rgb;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let stepT = floor(u.time * u.rateHz);
  let maxLag = max(1u, min(SLICES - 1u, u.filledSlices));

  // Keep clean live pixel as baseline (100% crisp!)
  var sampleUv = uv;
  var sampleLag = 0u;
  var invertFlag = false;
  var borderAccent = -1; // -1 none, 0 black, 1 yellow, 2 red, 3 cyan

  // 1) Large horizontal tear strips (sharp solid shifts + time jump!)
  let stripId = floor(uv.y * 18.0);
  let stripRnd = hash21(vec2f(stripId, stepT * 0.71));
  if (stripRnd > (1.0 - u.chaos * 0.34)) {
    let shiftX = (hash21(vec2f(stripId, stepT * 1.93)) - 0.5) * 0.32 * (0.6 + u.bass);
    sampleUv.x += shiftX;
    sampleLag = u32(floor(hash21(vec2f(stripId + 9.0, stepT)) * f32(maxLag)));
    let localY = fract(uv.y * 18.0);
    if (localY < 0.035 || localY > 0.965) { borderAccent = 0; }
  }

  // 2) Crisp 2D rectangular block teleports (multi-scale 12x7 & 24x14 solid cutouts!)
  let b1 = floor(uv * vec2f(12.0, 7.0));
  let b1Loc = fract(uv * vec2f(12.0, 7.0));
  let r1 = hash21(b1 + vec2f(stepT * 0.37, stepT * 0.19));
  if (r1 > (1.0 - u.chaos * 0.30)) {
    let off = vec2f(hash21(b1 + vec2f(13.1, stepT)) - 0.5, hash21(b1 + vec2f(stepT, 29.7)) - 0.5) * 0.55;
    sampleUv = uv + off;
    sampleLag = u32(floor(fract(r1 * 23.7) * f32(maxLag)));
    if (fract(r1 * 41.3) > 0.78) { invertFlag = true; }
    if (b1Loc.x < 0.025 || b1Loc.x > 0.975 || b1Loc.y < 0.03 || b1Loc.y > 0.97) {
      borderAccent = select(1, 2, invertFlag);
    }
  }

  let b2 = floor(uv * vec2f(24.0, 14.0));
  let b2Loc = fract(uv * vec2f(24.0, 14.0));
  let r2 = hash21(b2 + vec2f(stepT * 0.83, 5.2));
  if (r2 > (1.0 - u.chaos * 0.22)) {
    let off2 = vec2f(hash21(b2 + vec2f(3.3, stepT)) - 0.5, hash21(b2 + vec2f(stepT, 17.7)) - 0.5) * 0.42;
    sampleUv = uv + off2;
    sampleLag = u32(floor(fract(r2 * 17.1) * f32(maxLag)));
    if (b2Loc.x < 0.04 || b2Loc.x > 0.96 || b2Loc.y < 0.05 || b2Loc.y > 0.95) {
      borderAccent = 0;
    }
  }

  // 3) Live Jolt Physics Hard Fracture Cutout Boxes (crisp framed displaced real video!)
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosRad[j];
    let halfBox = vec2f(0.115, 0.145);
    let d = abs(uv - jb.xy);
    if (d.x < halfBox.x && d.y < halfBox.y) {
      let edgeX = halfBox.x - d.x;
      let edgeY = halfBox.y - d.y;
      // Zoomed-in crisp teleported real-video shard inside each Jolt impactor!
      let jOff = vec2f(sin(f32(j) * 2.1 + u.time), cos(f32(j) * 1.7 - u.time)) * 0.18;
      sampleUv = jb.xy + (uv - jb.xy) * 0.55 + jOff;
      sampleLag = (j * 3u + 4u) % maxLag;
      invertFlag = (j % 2u) == 1u;
      if (edgeX < 0.0045 || edgeY < 0.0075) {
        borderAccent = select(3, 2, invertFlag);
      } else if (edgeX < 0.0085 || edgeY < 0.013) {
        borderAccent = 0;
      }
    }
  }

  var col = readCrisp(sampleUv, sampleLag);

  // 4) Hard-Edge GPU Directional Pixel-Sort (zero blur: finds crisp peak-luma pixel along scan span!)
  if (u.sortAmt > 0.05 && borderAccent < 0) {
    let colBand = floor(uv.x * 160.0);
    let sortGate = hash21(vec2f(colBand, floor(u.time * 4.0)));
    let l0 = luma(col);
    if (sortGate > (1.0 - u.sortAmt * 0.42) && l0 > 0.48 && l0 < 0.92) {
      var bestCol = col;
      var bestL = l0;
      // Vertical razor-sharp pixel-sort comb (samples 12 crisp discrete offsets along the column)
      for (var k = 1; k <= 12; k++) {
        let probeUv = vec2f(sampleUv.x, sampleUv.y - f32(k) * (0.011 * u.sortAmt));
        let pc = readCrisp(probeUv, sampleLag);
        let pl = luma(pc);
        if (pl > bestL) {
          bestL = pl;
          bestCol = pc;
        }
      }
      col = bestCol;
    }
  }

  if (invertFlag) {
    col = vec3f(1.0) - col;
  }

  if (borderAccent == 0) {
    col = vec3f(0.02, 0.02, 0.03);
  } else if (borderAccent == 1) {
    col = vec3f(0.98, 0.92, 0.12);
  } else if (borderAccent == 2) {
    col = vec3f(1.0, 0.14, 0.30);
  } else if (borderAccent == 3) {
    col = vec3f(0.04, 0.96, 0.88);
  }

  return vec4f(clamp(col, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let ringBuf = null;
let dummyInTex = null;
let samp = null;
let compBgl = null;
let pRec = null;
let dispBgl = null;
let pDisp = null;
let writeSlice = 0;
let filledSlices = 0;
let initialized = false;

function initGpu(device) {
  if (ready) return;
  uBuf = device.createBuffer({ size: 160, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  ringBuf = device.createBuffer({
    size: SLICE_PIXELS * SLICES * 4, // ~33 MB crisp 960x540x16 VRAM ring buffer
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 255]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'nearest', minFilter: 'nearest' });

  const compMod = device.createShaderModule({ code: REC_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'non-filtering' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  pRec = device.createComputePipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [compBgl] }),
    compute: { module: compMod, entryPoint: 'cs_record' },
  });

  const dispMod = device.createShaderModule({ code: DISP_WGSL });
  dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'non-filtering' } },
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
  if (resetNow) {
    writeSlice = 0;
    filledSlices = 0;
  } else {
    writeSlice = (writeSlice + 1) % SLICES;
  }
  filledSlices = Math.min(SLICES, filledSlices + 1);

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
    joltPacked[jCount * 4 + 0] = Math.max(0.08, Math.min(0.92, 0.5 + (b.x || 0) / (2 * halfW)));
    joltPacked[jCount * 4 + 1] = Math.max(0.10, Math.min(0.90, 0.5 - (b.y || 0) / (2 * halfH)));
    joltPacked[jCount * 4 + 2] = 0.12;
    joltPacked[jCount * 4 + 3] = b.impact || 0;
    jCount++;
  }

  const p = params || {};
  const raw = new ArrayBuffer(160);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = Number(p.chaos ?? 0.68);
  f32[2] = Number(p.sort ?? 0.65);
  f32[3] = Number(p.rate ?? 9.0);
  f32[4] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  u32[5] = writeSlice;
  u32[6] = filledSlices;
  u32[7] = jCount;
  f32.set(joltPacked, 8);
  device.queue.writeBuffer(uBuf, 0, raw);

  const inView = (inputTexture || dummyInTex).createView();
  const bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: ringBuf } },
    ],
  });
  const bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: ringBuf } },
    ],
  });

  const enc = device.createCommandEncoder();
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pRec);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(RW / 16), Math.ceil(RH / 16));
    cp.end();
  }
  {
    const outTex = canvas.getContext('webgpu').getCurrentTexture();
    const rp = enc.beginRenderPass({
      colorAttachments: [{
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0.01, g: 0.01, b: 0.015, a: 1 },
      }],
    });
    rp.setPipeline(pDisp);
    rp.setBindGroup(0, bgDisp);
    rp.draw(3);
    rp.end();
  }
  device.queue.submit([enc.finish()]);
}
