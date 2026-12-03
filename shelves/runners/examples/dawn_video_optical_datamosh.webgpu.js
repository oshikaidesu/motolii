// Pure Google Dawn WebGPU @compute: Real-Time GPU Optical-Flow Datamosh & Macroblock Melt!
// Estimates dense 2D optical flow (Lucas-Kanade + quantized 16x16 MPEG macroblock motion vectors) directly
// on Dawn GPU from live multi-video input (NEEDS_INPUT), then advects the persistent mosh frame buffer
// along corrupted motion vectors + Jolt Physics shockwaves + audio bass I-frame drops!
// --track@mosh:Mosh Persistence,0.0,0.99,0.90,0.01
// --track@flow:Motion Vector Gain,0.2,4.0,1.85,0.05
// --track@block:Macroblock Chaos,0.0,1.0,0.65,0.02
export const TITLE = 'Dawn @compute Real-Time Optical-Flow Datamosh';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const MW = 960;
const MH = 540;
const MCELLS = MW * MH;
const MAX_JOLT = 8;

const DATAMOSH_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  moshKeep: f32,
  flowGain: f32,
  blockChaos: f32,
  bass: f32,
  reset: f32,
  joltCount: u32,
  pad: u32,
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read> prevSrc: array<u32>;
@group(0) @binding(4) var<storage, read_write> currSrc: array<u32>;
@group(0) @binding(5) var<storage, read> moshIn: array<u32>;
@group(0) @binding(6) var<storage, read_write> moshOut: array<u32>;

const MW: i32 = 960;
const MH: i32 = 540;

fn luma(c: vec3f) -> f32 {
  return dot(c, vec3f(0.2126, 0.7152, 0.0722));
}

fn hash21(p: vec2f) -> f32 {
  var q = fract(p * vec2f(127.1, 311.7));
  q += dot(q, q + 34.5);
  return fract(q.x * q.y);
}

fn readMosh(px: i32, py: i32) -> vec3f {
  let x = clamp(px, 0, MW - 1);
  let y = clamp(py, 0, MH - 1);
  return unpack4x8unorm(moshIn[u32(y * MW + x)]).rgb;
}

fn readPrevSrc(px: i32, py: i32) -> vec3f {
  let x = clamp(px, 0, MW - 1);
  let y = clamp(py, 0, MH - 1);
  return unpack4x8unorm(prevSrc[u32(y * MW + x)]).rgb;
}

@compute @workgroup_size(16, 16)
fn cs_datamosh(@builtin(global_invocation_id) gid: vec3u) {
  let x = i32(gid.x);
  let y = i32(gid.y);
  if (x >= MW || y >= MH) { return; }
  let idx = u32(y * MW + x);
  let uv = (vec2f(f32(x), f32(y)) + vec2f(0.5)) / vec2f(f32(MW), f32(MH));

  let live = clamp(textureSampleLevel(inputTex, samp, uv, 0.0).rgb, vec3f(0.0), vec3f(1.0));
  currSrc[idx] = pack4x8unorm(vec4f(live, 1.0));

  if (u.reset > 0.5) {
    moshOut[idx] = pack4x8unorm(vec4f(live, 1.0));
    return;
  }

  // Quantize to 16x16 MPEG-style macroblocks for authentic P-frame motion-vector datamosh!
  let bx = (x / 16) * 16 + 8;
  let by = (y / 16) * 16 + 8;
  let bUv = vec2f(f32(bx) / f32(MW), f32(by) / f32(MH));
  let tex = vec2f(4.0 / f32(MW), 4.0 / f32(MH));

  // Fast Horn-Schunck / Lucas-Kanade gradient optical flow at macroblock center
  let c0 = textureSampleLevel(inputTex, samp, bUv, 0.0).rgb;
  let cL = textureSampleLevel(inputTex, samp, bUv - vec2f(tex.x, 0.0), 0.0).rgb;
  let cR = textureSampleLevel(inputTex, samp, bUv + vec2f(tex.x, 0.0), 0.0).rgb;
  let cU = textureSampleLevel(inputTex, samp, bUv - vec2f(0.0, tex.y), 0.0).rgb;
  let cD = textureSampleLevel(inputTex, samp, bUv + vec2f(0.0, tex.y), 0.0).rgb;
  let p0 = readPrevSrc(bx, by);

  let ix = luma(cR) - luma(cL);
  let iy = luma(cD) - luma(cU);
  let it = luma(c0) - luma(p0);
  let denom = ix * ix + iy * iy + 0.015;
  var mv = vec2f(-it * ix / denom, -it * iy / denom) * 9.5 * u.flowGain;

  // Add corrupted macroblock drift + audio bass horizontal smear!
  let bSeed = hash21(vec2f(f32(bx), f32(by)) + floor(u.time * 4.0) * 0.37);
  if (bSeed > (1.0 - u.blockChaos * 0.45)) {
    let dir = select(-1.0, 1.0, fract(bSeed * 19.3) > 0.5);
    mv += vec2f(dir * (6.0 + 18.0 * u.bass), (fract(bSeed * 7.1) - 0.5) * 10.0) * u.blockChaos;
  }

  // Live Jolt Physics impactors tear swirling vortex holes in the motion-vector field!
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosRad[j];
    let d = vec2f((uv.x - jb.x) * (16.0 / 9.0), uv.y - jb.y);
    let r = length(d);
    if (r < 0.24) {
      let fall = smoothstep(0.24, 0.02, r);
      let tang = vec2f(-d.y, d.x) / max(0.005, r);
      mv += (tang * 22.0 + (d / max(0.005, r)) * 12.0 * (0.4 + u.bass)) * fall;
    }
  }

  mv = clamp(mv, vec2f(-36.0), vec2f(36.0));

  // Advect previous mosh buffer along corrupted motion vector with slight RGB channel split!
  let sx = x - i32(round(mv.x));
  let sy = y - i32(round(mv.y));
  let advR = readMosh(sx + i32(round(mv.x * 0.16)), sy).r;
  let advG = readMosh(sx, sy).g;
  let advB = readMosh(sx - i32(round(mv.x * 0.16)), sy + i32(round(mv.y * 0.12))).b;
  let advected = vec3f(advR, advG, advB);

  // Preserve saturation/contrast during multi-frame feedback advection so liquid mosh stays vivid
  let advVivid = clamp((advected - vec3f(0.5)) * 1.02 + vec3f(0.5), vec3f(0.0), vec3f(1.0));

  // Selective I-frame injection on strong live motion edges so silhouettes stay readable amid liquid melt!
  let edgeMag = length(vec2f(ix, iy));
  let liveDiff = length(live - readPrevSrc(x, y));
  let refreshMask = clamp(smoothstep(0.12, 0.52, liveDiff + edgeMag * 0.75) * (1.0 - u.moshKeep * 0.62), 0.05, 0.92);
  var outRgb = mix(advVivid, live, refreshMask);

  // Subtle MPEG chroma-block tint on violent motion vectors
  let mvMag = length(mv);
  if (mvMag > 14.0 && bSeed > 0.78) {
    outRgb = mix(outRgb, vec3f(outRgb.b, outRgb.r * 1.15, outRgb.g), 0.28);
  }

  moshOut[idx] = pack4x8unorm(vec4f(clamp(outRgb, vec3f(0.0), vec3f(1.0)), 1.0));
}
`;

const DISPLAY_MOSH_WGSL = /* wgsl */ `
@group(0) @binding(0) var<storage, read> moshBuf: array<u32>;
struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}
const MW: i32 = 960;
const MH: i32 = 540;
@fragment fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let gx = clamp(uv.x * f32(MW) - 0.5, 0.0, f32(MW - 2));
  let gy = clamp(uv.y * f32(MH) - 0.5, 0.0, f32(MH - 2));
  let x0 = i32(floor(gx));
  let y0 = i32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let i00 = u32(y0 * MW + x0);
  let c00 = unpack4x8unorm(moshBuf[i00]).rgb;
  let c10 = unpack4x8unorm(moshBuf[i00 + 1u]).rgb;
  let c01 = unpack4x8unorm(moshBuf[i00 + u32(MW)]).rgb;
  let c11 = unpack4x8unorm(moshBuf[i00 + u32(MW) + 1u]).rgb;
  let rgb = mix(mix(c00, c10, fx), mix(c01, c11, fx), fy);
  return vec4f(rgb, 1.0);
}
`;

let ready = false;
let uBuf = null;
let srcA = null;
let srcB = null;
let moshA = null;
let moshB = null;
let dummyInTex = null;
let samp = null;
let compBgl = null;
let pMosh = null;
let dispBgl = null;
let pDisp = null;
let ping = 0;
let initialized = false;

function initGpu(device) {
  if (ready) return;
  uBuf = device.createBuffer({ size: 160, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const mkStore = (bytes) => device.createBuffer({
    size: bytes,
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  srcA = mkStore(MCELLS * 4);
  srcB = mkStore(MCELLS * 4);
  moshA = mkStore(MCELLS * 4);
  moshB = mkStore(MCELLS * 4);

  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 255]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: DATAMOSH_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 5, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 6, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  pMosh = device.createComputePipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [compBgl] }),
    compute: { module: compMod, entryPoint: 'cs_datamosh' },
  });

  const dispMod = device.createShaderModule({ code: DISPLAY_MOSH_WGSL });
  dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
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
    joltPacked[jCount * 4 + 0] = Math.max(0.05, Math.min(0.95, 0.5 + (b.x || 0) / (2 * halfW)));
    joltPacked[jCount * 4 + 1] = Math.max(0.06, Math.min(0.94, 0.5 - (b.y || 0) / (2 * halfH)));
    joltPacked[jCount * 4 + 2] = 0.12;
    joltPacked[jCount * 4 + 3] = b.impact || 0;
    jCount++;
  }

  const p = params || {};
  const raw = new ArrayBuffer(160);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = Number(p.mosh ?? 0.90);
  f32[2] = Number(p.flow ?? 1.85);
  f32[3] = Number(p.block ?? 0.65);
  f32[4] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  f32[5] = resetNow ? 1.0 : 0.0;
  u32[6] = jCount;
  u32[7] = 0;
  f32.set(joltPacked, 8);
  device.queue.writeBuffer(uBuf, 0, raw);

  const inView = (inputTexture || dummyInTex).createView();
  const sPrev = ping === 0 ? srcA : srcB;
  const sCurr = ping === 0 ? srcB : srcA;
  const mIn = ping === 0 ? moshA : moshB;
  const mOut = ping === 0 ? moshB : moshA;
  ping = 1 - ping;

  const bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: sPrev } },
      { binding: 4, resource: { buffer: sCurr } },
      { binding: 5, resource: { buffer: mIn } },
      { binding: 6, resource: { buffer: mOut } },
    ],
  });
  const bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: mOut } },
    ],
  });

  const enc = device.createCommandEncoder();
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pMosh);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(MW / 16), Math.ceil(MH / 16));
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
