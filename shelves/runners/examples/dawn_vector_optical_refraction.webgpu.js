// Pure Google Dawn WebGPU @compute: Vector Optical Prism, Bevel Refraction & Rive-Beyond Feathering!
// Takes ANY live Skia Graphite vector layer / kinetic typography (`NEEDS_INPUT`) and transforms its crisp
// paths in real time on Dawn GPU into a physical dispersive glass sculpture with:
//   1. Multi-radius GPU compute heightfield + silky Rive-style Vector Feathering halo + causal echo trail
//   2. True 3-wavelength Snell chromatic dispersion (R/G/B refractive offsets) distorting a live optical backdrop
//   3. Crisp specular liquid-glass bevel rim lighting, directional drop shadow, & live Jolt ripple coupling!
// --track@feather:Feather Radius,0.2,3.0,1.25,0.05
// --track@refract:Prism Refract,0.0,3.0,1.45,0.05
// --track@disp:Chromatic Disp,0.0,3.0,1.35,0.05
// --track@echo:Optical Echo,0.0,0.95,0.72,0.02
export const TITLE = 'Dawn @compute Vector Optical Prism & Feathering';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const FW = 960;
const FH = 540;
const FCELLS = FW * FH;
const MAX_JOLT = 8;

const FIELD_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  feather: f32,
  refract: f32,
  disp: f32,
  echoDecay: f32,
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
@group(0) @binding(3) var<storage, read> fieldIn: array<vec4f>;
@group(0) @binding(4) var<storage, read_write> fieldOut: array<vec4f>;

const FW: i32 = 960;
const FH: i32 = 540;
const PI: f32 = 3.14159265359;

// Multi-ring radial blur + vector thickness extraction on Dawn GPU compute!
@compute @workgroup_size(16, 16)
fn cs_vector_field(@builtin(global_invocation_id) gid: vec3u) {
  let x = i32(gid.x);
  let y = i32(gid.y);
  if (x >= FW || y >= FH) { return; }

  let idx = u32(y * FW + x);
  let uv = (vec2f(f32(x), f32(y)) + vec2f(0.5)) / vec2f(f32(FW), f32(FH));
  let texel = vec2f(1.0 / f32(FW), 1.0 / f32(FH));

  var coreA = 0.0;
  var bevelH = 0.0;
  var featherHalo = 0.0;
  var tintSum = vec3f(0.0);

  if (u.hasInput > 0u) {
    let c0 = textureSampleLevel(inputTex, samp, uv, 0.0);
    coreA = c0.a;
    tintSum += c0.rgb * c0.a * 2.0;

    // Ring 1 (tight glass bevel): 8 taps
    let r1 = (2.8 + u.feather * 1.8) * texel;
    var s1 = c0.a * 2.0;
    for (var i = 0; i < 8; i++) {
      let a = f32(i) * (PI * 0.25);
      let sp = textureSampleLevel(inputTex, samp, uv + vec2f(cos(a), sin(a)) * r1, 0.0);
      s1 += sp.a;
      tintSum += sp.rgb * sp.a * 0.5;
    }
    bevelH = s1 / 10.0;

    // Ring 2 & 3 (silky Rive-style Vector Feathering halo): 16 taps across wide radius
    let r2 = (7.5 + u.feather * 6.0 + u.bass * 4.0) * texel;
    let r3 = (16.0 + u.feather * 13.0 + u.bass * 7.5) * texel;
    var s2 = 0.0;
    for (var i = 0; i < 8; i++) {
      let a = f32(i) * (PI * 0.25) + 0.2;
      let sp2 = textureSampleLevel(inputTex, samp, uv + vec2f(cos(a), sin(a)) * r2, 0.0);
      let sp3 = textureSampleLevel(inputTex, samp, uv + vec2f(cos(a + 0.39), sin(a + 0.39)) * r3, 0.0);
      s2 += sp2.a * 0.65 + sp3.a * 0.35;
      tintSum += sp2.rgb * sp2.a * 0.35 + sp3.rgb * sp3.a * 0.2;
    }
    featherHalo = s2 / 8.0;
  }

  // Causal feedback optical echo trail (with subtle outward diffusion from previous frame)
  var prevEcho = 0.0;
  if (u.reset < 0.5) {
    let xL = max(0, x - 1);
    let xR = min(FW - 1, x + 1);
    let yD = max(0, y - 1);
    let yU = min(FH - 1, y + 1);
    let pC = fieldIn[idx].z;
    let pAvg = (fieldIn[u32(y * FW + xL)].z + fieldIn[u32(y * FW + xR)].z
              + fieldIn[u32(yD * FW + x)].z + fieldIn[u32(yU * FW + x)].z) * 0.25;
    prevEcho = mix(pC, pAvg, 0.35) * u.echoDecay;
  }

  let echoVal = max(prevEcho, bevelH * 0.88);
  // Pack vector color luminance/hue hint in .w
  let tintMax = max(0.001, max(tintSum.r, max(tintSum.g, tintSum.b)));
  let warmth = clamp((tintSum.r - tintSum.b) / tintMax * 0.5 + 0.5, 0.0, 1.0);

  fieldOut[idx] = vec4f(coreA, bevelH, echoVal, clamp(featherHalo * 1.45, 0.0, 1.5));
}
`;

const DISPLAY_OPTICAL_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  feather: f32,
  refract: f32,
  disp: f32,
  echoDecay: f32,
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
@group(0) @binding(3) var<storage, read> fieldBuf: array<vec4f>;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

const FW: i32 = 960;
const FH: i32 = 540;
const PI: f32 = 3.14159265359;

fn sampleField(uv: vec2f) -> vec4f {
  let gx = clamp(uv.x * f32(FW) - 0.5, 0.0, f32(FW - 2));
  let gy = clamp(uv.y * f32(FH) - 0.5, 0.0, f32(FH - 2));
  let x0 = i32(floor(gx));
  let y0 = i32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let i00 = u32(y0 * FW + x0);
  let i10 = i00 + 1u;
  let i01 = i00 + u32(FW);
  let i11 = i01 + 1u;
  return mix(mix(fieldBuf[i00], fieldBuf[i10], fx), mix(fieldBuf[i01], fieldBuf[i11], fx), fy);
}

// High-contrast graphic optical studio backdrop (Swiss kinetic bars + iridescent spectrum horizon)
// Designed so chromatic vector refraction bends crisp stripes and radiates prism rainbows!
fn evalOpticalBackdrop(uv: vec2f, t: f32) -> vec3f {
  let p = (uv - vec2f(0.5)) * vec2f(16.0 / 9.0, 1.0);
  let r = length(p);

  // Deep obsidian-navy optical table base
  var bg = mix(vec3f(0.035, 0.045, 0.075), vec3f(0.010, 0.013, 0.022), clamp(r * 1.05, 0.0, 1.0));

  // Luminous diagonal architectural light ribbons (refract vividly through thick vector glass!)
  let wave = sin((p.x * 5.2 + p.y * 3.1) - t * 1.4);
  let ribbon1 = smoothstep(0.76, 0.98, abs(sin((p.x * 6.5 - p.y * 2.2) + t * 0.8 + wave * 0.35)));
  let ribbon2 = smoothstep(0.86, 0.99, abs(sin((p.y * 9.0 + p.x * 1.4) - t * 1.1)));
  bg += vec3f(0.10, 0.58, 0.98) * ribbon1 * 0.36;
  bg += vec3f(1.00, 0.32, 0.18) * ribbon2 * 0.32;

  // Precision Swiss calibration hairline grid
  let gx = smoothstep(0.988, 1.0, abs(sin(uv.x * 62.8318)));
  let gy = smoothstep(0.988, 1.0, abs(sin(uv.y * 35.3429)));
  bg += vec3f(0.14, 0.22, 0.34) * max(gx, gy) * 0.65;

  // Live Jolt optical pulse rings on the backdrop
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosRad[j];
    let d = length((uv - jb.xy) * vec2f(16.0 / 9.0, 1.0));
    let ring = exp(-abs(d - (0.14 + 0.04 * sin(t * 5.0 + f32(j)))) * 38.0);
    bg += vec3f(0.35, 0.92, 1.0) * ring * 0.45;
  }
  return bg;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let eps = vec2f(2.0 / f32(FW), 2.0 / f32(FH));
  let fC = sampleField(uv);
  let fL = sampleField(uv - vec2f(eps.x, 0.0));
  let fR = sampleField(uv + vec2f(eps.x, 0.0));
  let fD = sampleField(uv - vec2f(0.0, eps.y));
  let fU = sampleField(uv + vec2f(0.0, eps.y));

  // Combine tight bevel height (.y) + wide smooth feather height (.w) + echo (.z) into 3D glass lens normal!
  let hC = fC.y * 0.68 + fC.w * 0.22 + fC.z * 0.16;
  let hL = fL.y * 0.68 + fL.w * 0.22 + fL.z * 0.16;
  let hR = fR.y * 0.68 + fR.w * 0.22 + fR.z * 0.16;
  let hD = fD.y * 0.68 + fD.w * 0.22 + fD.z * 0.16;
  let hU = fU.y * 0.68 + fU.w * 0.22 + fU.z * 0.16;

  let grad = vec2f(hR - hL, hU - hD);
  let n = normalize(vec3f(-grad.x * 5.8, grad.y * 5.8, 0.38));
  let ndv = clamp(n.z, 0.0, 1.0);
  let fres = pow(1.0 - ndv, 2.8);

  // Chromatic Prism Snell Refraction offsets for R (650nm), G (532nm), B (450nm)!
  let refAmp = (0.022 + 0.012 * u.bass) * u.refract * (0.25 + 0.85 * clamp(fC.y + fC.w * 0.5, 0.0, 1.2));
  let dispScale = 0.26 * u.disp;
  let uvR = clamp(uv + n.xy * refAmp * (1.0 - dispScale), vec2f(0.001), vec2f(0.999));
  let uvG = clamp(uv + n.xy * refAmp, vec2f(0.001), vec2f(0.999));
  let uvB = clamp(uv + n.xy * refAmp * (1.0 + dispScale), vec2f(0.001), vec2f(0.999));

  let refrCol = vec3f(
    evalOpticalBackdrop(uvR, u.time).r,
    evalOpticalBackdrop(uvG, u.time).g,
    evalOpticalBackdrop(uvB, u.time).b
  );

  // Soft directional drop shadow cast by the elevated glass vector paths onto the studio table!
  let shField = sampleField(uv - vec2f(0.010, 0.014));
  let shadow = 1.0 - clamp(shField.y * 0.62 + shField.w * 0.25, 0.0, 0.65);

  // Sample crisp native 1080p Skia Graphite vector color directly (with subtle chromatic split on edges!)
  let rawC = textureSampleLevel(inputTex, samp, uv, 0.0);
  let rawR = textureSampleLevel(inputTex, samp, clamp(uv + n.xy * 0.004 * u.disp, vec2f(0.0), vec2f(1.0)), 0.0);
  let rawB = textureSampleLevel(inputTex, samp, clamp(uv - n.xy * 0.004 * u.disp, vec2f(0.0), vec2f(1.0)), 0.0);
  let prismEdgeCol = vec3f(rawR.r, rawC.g, rawB.b);

  // Studio specular highlights on beveled vector edges
  let l1 = normalize(vec3f(0.55, 0.82, 0.62));
  let l2 = normalize(vec3f(-0.76, -0.30, 0.58));
  let v = vec3f(0.0, 0.0, 1.0);
  let spec1 = pow(max(dot(n, normalize(l1 + v)), 0.0), 76.0);
  let spec2 = pow(max(dot(n, normalize(l2 + v)), 0.0), 32.0);

  // Rive-style Vector Feathering luminous halo + causal optical echo spectrum!
  let echoHalo = clamp(fC.z - fC.y * 0.6, 0.0, 1.0);
  let echoCol = mix(vec3f(0.08, 0.78, 1.0), vec3f(1.0, 0.28, 0.55), 0.5 + 0.5 * sin(uv.x * 5.0 + u.time * 2.0));
  let featherCol = mix(vec3f(0.18, 0.88, 1.0), vec3f(1.0, 0.72, 0.30), clamp(fC.w * 0.7, 0.0, 1.0));

  let glassMask = smoothstep(0.08, 0.55, fC.y);
  var rgb = refrCol * mix(shadow, 1.0, glassMask);

  // Layer 1: Causal optical echo trail
  rgb += echoCol * echoHalo * 0.55;
  // Layer 2: Silky multi-radius Vector Feathering glow around every curve & letter!
  rgb += featherCol * pow(clamp(fC.w, 0.0, 1.2), 1.35) * (0.48 + 0.28 * u.bass);
  // Layer 3: Thick refractive glass body + chromatic dispersion rim + razor-sharp Skia core!
  rgb = mix(rgb, refrCol * 1.48 + prismEdgeCol * 0.42, glassMask * 0.78);
  rgb += vec3f(1.0, 0.98, 0.94) * spec1 * (1.35 * glassMask + 0.45 * fC.w);
  rgb += vec3f(0.32, 0.86, 1.0) * spec2 * (0.65 * glassMask);
  rgb += mix(vec3f(0.25, 0.92, 1.0), vec3f(1.0, 0.42, 0.75), clamp(n.x * 0.5 + 0.5, 0.0, 1.0)) * fres * glassMask * 0.85;

  // Razor-sharp inner vector ink highlight so typography & hairlines remain ultra-legible!
  rgb += prismEdgeCol * rawC.a * 0.52;

  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let fieldA = null;
let fieldB = null;
let dummyInTex = null;
let samp = null;
let compBgl = null;
let pField = null;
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
  fieldA = mkStore(FCELLS * 16);
  fieldB = mkStore(FCELLS * 16);

  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 0]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: FIELD_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  pField = device.createComputePipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [compBgl] }),
    compute: { module: compMod, entryPoint: 'cs_vector_field' },
  });

  const dispMod = device.createShaderModule({ code: DISPLAY_OPTICAL_WGSL });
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
  f32[1] = Number(p.feather ?? 1.25);
  f32[2] = Number(p.refract ?? 1.45);
  f32[3] = Number(p.disp ?? 1.35);
  f32[4] = Number(p.echo ?? 0.72);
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
  const fIn = ping === 0 ? fieldA : fieldB;
  const fOut = ping === 0 ? fieldB : fieldA;
  ping = 1 - ping;

  const bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: fIn } },
      { binding: 4, resource: { buffer: fOut } },
    ],
  });
  const bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: fOut } },
    ],
  });

  const enc = device.createCommandEncoder();
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pField);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(FW / 16), Math.ceil(FH / 16));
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
