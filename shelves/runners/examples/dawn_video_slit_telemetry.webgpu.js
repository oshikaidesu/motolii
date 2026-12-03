// Pure Google Dawn WebGPU @compute: 48-Frame GPU Temporal Slit-Scan & Spacetime Slicer!
// Stores a live 48-frame ring buffer of real-world video directly in Dawn GPU VRAM (`320x180x48` RGBA8 packed),
// then slices across time per pixel using curved spatial waves, radial time-tunnels, and audio-reactive glitch bands!
// --track@depth:Time Warp Depth,0.0,1.0,0.85,0.02
// --track@bands:Slit Frequency,1.0,24.0,7.0,0.5
// --track@chroma:Time RGB Split,0.0,1.0,0.45,0.02
export const TITLE = 'Dawn @compute 48-Frame GPU Spacetime Slit-Scan';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = false;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const RW = 480;
const RH = 270;
const SLICES = 48;
const SLICE_PIXELS = RW * RH;

const SLIT_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  warpDepth: f32,
  bands: f32,
  chromaSplit: f32,
  bass: f32,
  writeSlice: u32,
  filledSlices: u32,
  pad: u32,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read_write> ringBuf: array<u32>;

const RW: u32 = 480u;
const RH: u32 = 270u;
const SLICES: u32 = 48u;

@compute @workgroup_size(16, 16)
fn cs_record_slice(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= RW || gid.y >= RH) { return; }
  let uv = (vec2f(f32(gid.x), f32(gid.y)) + vec2f(0.5)) / vec2f(f32(RW), f32(RH));
  let c = clamp(textureSampleLevel(inputTex, samp, uv, 0.0), vec4f(0.0), vec4f(1.0));
  let packed = pack4x8unorm(c);
  let idx = u.writeSlice * (RW * RH) + gid.y * RW + gid.x;
  ringBuf[idx] = packed;
}
`;

const DISPLAY_SLIT_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  warpDepth: f32,
  bands: f32,
  chromaSplit: f32,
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

const RW: u32 = 480u;
const RH: u32 = 270u;
const SLICES: u32 = 48u;

fn readSlice(uv: vec2f, lagFrames: u32) -> vec3f {
  let maxLag = max(1u, min(SLICES - 1u, u.filledSlices));
  let clampedLag = min(lagFrames, maxLag - 1u);
  let sliceIdx = (u.writeSlice + SLICES - clampedLag) % SLICES;
  let px = clamp(u32(uv.x * f32(RW)), 0u, RW - 1u);
  let py = clamp(u32(uv.y * f32(RH)), 0u, RH - 1u);
  let p = unpack4x8unorm(ringBuf[sliceIdx * (RW * RH) + py * RW + px]);
  return p.rgb;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let p = (uv - vec2f(0.5)) * vec2f(16.0 / 9.0, 1.0);
  let r = length(p);

  // Spacetime displacement map: stepped horizontal scan slits + radial vortex time-well + audio pulse!
  let stepBand = floor(uv.y * u.bands) / max(1.0, u.bands);
  let waveDelay = 0.5 + 0.5 * sin(uv.x * 6.283 + stepBand * 9.0 - u.time * 2.2);
  let radialDelay = clamp(r * 0.85, 0.0, 1.0);
  let delayNorm = clamp(mix(waveDelay, radialDelay, 0.5 + 0.5 * sin(u.time * 0.9)) * u.warpDepth, 0.0, 0.98);

  let maxLag = f32(max(1u, min(SLICES - 1u, u.filledSlices)));
  let lagBase = delayNorm * maxLag;

  // Temporal chromatic aberration: R, G, and B come from DIFFERENT moments in time!
  let splitFrames = u.chromaSplit * 8.0 * (0.6 + 0.8 * u.bass);
  let colR = readSlice(uv, u32(clamp(lagBase - splitFrames, 0.0, maxLag - 1.0))).r;
  let colG = readSlice(uv, u32(clamp(lagBase, 0.0, maxLag - 1.0))).g;
  let colB = readSlice(uv, u32(clamp(lagBase + splitFrames, 0.0, maxLag - 1.0))).b;

  var rgb = vec3f(colR, colG, colB);

  // Subtle glowing temporal-seam scanlines where time jumps between slices
  let liveCol = textureSampleLevel(inputTex, samp, uv, 0.0).rgb;
  let timeDelta = length(rgb - liveCol);
  rgb += vec3f(0.12, 0.88, 1.0) * smoothstep(0.32, 0.85, timeDelta) * 0.28;

  // Crisp slit boundary hairlines
  let bandLine = smoothstep(0.97, 1.0, abs(sin(uv.y * u.bands * 3.14159)));
  rgb += vec3f(0.95, 0.35, 0.20) * bandLine * 0.25;

  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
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
    size: SLICE_PIXELS * SLICES * 4, // ~24.8 MB VRAM ring buffer
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 255]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: SLIT_WGSL });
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
    compute: { module: compMod, entryPoint: 'cs_record_slice' },
  });

  const dispMod = device.createShaderModule({ code: DISPLAY_SLIT_WGSL });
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
  f32[1] = Number(p.depth ?? 0.85);
  f32[2] = Number(p.bands ?? 7.0);
  f32[3] = Number(p.chroma ?? 0.45);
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
