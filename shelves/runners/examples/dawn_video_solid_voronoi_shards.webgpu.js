// Pure Google Dawn WebGPU @compute: Hard-Edge Voronoi Spacetime Fracture Shards!
// Zero blur, zero alpha haze: stores 48 live video frames in GPU VRAM, shatters the frame into razor-sharp
// animated Voronoi polygon shards, and maps each solid shard to a DIFFERENT moment in time, zoom, and hard cutout offset
// bordered by crisp 1.5px black + neon fracture edges!
// --track@cells:Shard Count,10.0,44.0,26.0,1.0
// --track@shatter:Shard Offset,0.0,1.0,0.68,0.02
// --track@edge:Crack Edge Width,0.2,2.5,1.15,0.05
export const TITLE = 'Dawn @compute Hard-Edge Voronoi Temporal Shards';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = false;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const RW = 640;
const RH = 360;
const SLICES = 48;
const SLICE_PIXELS = RW * RH;

const REC_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  cells: f32,
  shatter: f32,
  edgeWidth: f32,
  bass: f32,
  writeSlice: u32,
  filledSlices: u32,
  pad: u32,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read_write> ringBuf: array<u32>;

const RW: u32 = 640u;
const RH: u32 = 360u;

@compute @workgroup_size(16, 16)
fn cs_record(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= RW || gid.y >= RH) { return; }
  let uv = (vec2f(f32(gid.x), f32(gid.y)) + vec2f(0.5)) / vec2f(f32(RW), f32(RH));
  let c = clamp(textureSampleLevel(inputTex, samp, uv, 0.0), vec4f(0.0), vec4f(1.0));
  let idx = u.writeSlice * (RW * RH) + gid.y * RW + gid.x;
  ringBuf[idx] = pack4x8unorm(c);
}
`;

const DISP_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  cells: f32,
  shatter: f32,
  edgeWidth: f32,
  bass: f32,
  writeSlice: u32,
  filledSlices: u32,
  pad: u32,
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

const RW: u32 = 640u;
const RH: u32 = 360u;
const SLICES: u32 = 48u;

fn hash2(n: f32) -> vec2f {
  return fract(sin(vec2f(n * 127.1, n * 311.7)) * 43758.5453);
}

fn readSlice(uv: vec2f, lagFrames: u32) -> vec3f {
  if (lagFrames == 0u) {
    return clamp(textureSampleLevel(inputTex, samp, clamp(uv, vec2f(0.001), vec2f(0.999)), 0.0).rgb, vec3f(0.0), vec3f(1.0));
  }
  let maxLag = max(1u, min(SLICES - 1u, u.filledSlices));
  let clampedLag = min(lagFrames, maxLag - 1u);
  let sliceIdx = (u.writeSlice + SLICES - clampedLag) % SLICES;
  let px = clamp(u32(clamp(uv.x, 0.0, 0.999) * f32(RW)), 0u, RW - 1u);
  let py = clamp(u32(clamp(uv.y, 0.0, 0.999) * f32(RH)), 0u, RH - 1u);
  return unpack4x8unorm(ringBuf[sliceIdx * (RW * RH) + py * RW + px]).rgb;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let asp = vec2f(16.0 / 9.0, 1.0);
  let p = uv * asp;
  let nCells = clamp(i32(u.cells), 8, 44);
  let beatStep = floor(u.time * 3.0);

  var d1 = 1e9;
  var d2 = 1e9;
  var bestId = 0;
  var bestSite = vec2f(0.5);

  for (var i = 0; i < 44; i++) {
    if (i >= nCells) { break; }
    let h = hash2(f32(i) + 1.37);
    let h2 = hash2(f32(i) + 41.9);
    // Kinetic drifting Voronoi seeds that snap slightly on audio bass beats
    let orbit = vec2f(
      cos(u.time * (0.55 + h2.x * 1.1) + h.x * 6.283),
      sin(u.time * (0.48 + h2.y * 1.2) + h.y * 6.283)
    ) * (0.09 + 0.05 * u.bass);
    let site = clamp(h * 0.90 + vec2f(0.05) + orbit, vec2f(0.02), vec2f(0.98)) * asp;
    let d = length(p - site);
    if (d < d1) {
      d2 = d1;
      d1 = d;
      bestId = i;
      bestSite = site;
    } else if (d < d2) {
      d2 = d;
    }
  }

  let edgeDist = d2 - d1;
  let sh = hash2(f32(bestId) + beatStep * 0.13);
  let sh2 = hash2(f32(bestId) * 3.1 + 7.7);

  // Each Voronoi shard samples a DIFFERENT moment in time + hard zoom/offset!
  let maxLag = max(1u, min(SLICES - 1u, u.filledSlices));
  let lagF = u32(floor(fract(sh.x + f32(bestId) * 0.17) * f32(maxLag)));
  let zoom = mix(0.72, 1.48, sh2.x);
  let siteUv = bestSite / asp;
  let off = (sh - vec2f(0.5)) * 0.28 * u.shatter;
  var sampleUv = siteUv + (uv - siteUv) * zoom + off;
  sampleUv = fract(sampleUv + vec2f(1.0));

  var col = readSlice(sampleUv, lagF);

  // Hard graphic pop on select shards (crisp high-contrast inversion or acid-tint on 20% of shards, zero haze!)
  if (sh2.y > 0.84) {
    col = vec3f(1.0) - col;
  } else if (sh2.y > 0.68) {
    col = vec3f(col.r * 1.25, col.g * 0.92, col.b * 1.20);
  }

  // Razor-sharp solid fracture borders: black core bevel + neon accent hairline on high-lag seams
  let borderW = 0.0055 * u.edgeWidth;
  if (edgeDist < borderW) {
    let isHot = (bestId % 4) == 0;
    let crackCol = select(vec3f(0.02, 0.02, 0.03), vec3f(1.0, 0.18, 0.34), isHot && edgeDist < borderW * 0.45);
    col = crackCol;
  } else if (edgeDist < borderW * 1.45 && (bestId % 3) == 0) {
    col = vec3f(0.98, 0.92, 0.16);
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
  uBuf = device.createBuffer({ size: 32, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  ringBuf = device.createBuffer({
    size: SLICE_PIXELS * SLICES * 4, // ~44 MB VRAM full-clarity 640x360x48 ring buffer
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 255]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: REC_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'filtering' } },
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
  const { device, canvas, time, frame, params, inputTexture, audio, feedbackReset } = ctx;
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

  const p = params || {};
  const raw = new ArrayBuffer(32);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = Number(p.cells ?? 26.0);
  f32[2] = Number(p.shatter ?? 0.68);
  f32[3] = Number(p.edge ?? 1.15);
  f32[4] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  u32[5] = writeSlice;
  u32[6] = filledSlices;
  u32[7] = 0;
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
