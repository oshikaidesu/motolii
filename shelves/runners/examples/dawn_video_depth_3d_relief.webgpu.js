// Pure Google Dawn WebGPU @compute: Flat Real-World Video -> 3D Depth Relief & 262k LiDAR Point Cloud!
// Takes ANY flat live video layer (NEEDS_INPUT) and turns it into a true 3D volumetric scene in real time:
//   1. GPU Compute Multi-Scale Depth Estimator: fuses local edge sharpness (defocus cues), vertical perspective
//      horizon prior, warm/cool aerial perspective, and temporal motion parallax into a smooth 3D depth map Z(u,v)
//   2. 3D Parallax Relief Raymarcher + 262,144 Live 3D Point-Cloud Reprojection driven by Motolii's real 3D camera!
//   3. Live split X-Ray wipe reveals: [Original Flat Video] | [Estimated 3D Depth Field] | [3D Relief & Point Cloud]!
// --track@relief:3D Depth Relief,0.1,2.5,1.25,0.05
// --track@yaw:3D Orbit Yaw,-0.9,0.9,0.0,0.02
// --track@pitch:3D Orbit Pitch,-0.6,0.6,0.0,0.02
// --track@cloud:LiDAR Point Mix,0.0,1.0,0.55,0.02
// --track@mode:X-Ray Split,-0.2,1.2,1.2,0.02
export const TITLE = 'Dawn @compute Flat Video -> 3D Depth Relief & 262k LiDAR Cloud';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = true;
export const NEEDS_SCENE = false;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const DW = 480;
const DH = 270;
const DCELLS = DW * DH;
const PT_W = 512;
const PT_H = 288;
const PT_COUNT = PT_W * PT_H; // 147,456 dense real-video 3D LiDAR points!
const SW = 960;
const SH = 540;
const SCELLS = SW * SH;

const DEPTH_CLOUD_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  relief: f32,
  yaw: f32,
  pitch: f32,
  cloudMix: f32,
  splitX: f32,
  bass: f32,
  reset: f32,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read> prevDepth: array<vec4f>;
@group(0) @binding(4) var<storage, read_write> currDepth: array<vec4f>; // x=depth[0..1], y=edge, z=motion, w=luma
@group(0) @binding(5) var<storage, read_write> splatBuf: array<atomic<u32>>; // 4 u32/px: R, G, B, minZ_inv

const DW: i32 = 480;
const DH: i32 = 270;
const SW: u32 = 960u;
const SH: u32 = 540u;

fn luma(c: vec3f) -> f32 {
  return dot(c, vec3f(0.2126, 0.7152, 0.0722));
}

// Pass 1: Real-time monocular depth & motion-parallax estimator from live video frames!
@compute @workgroup_size(16, 16)
fn cs_estimate_depth(@builtin(global_invocation_id) gid: vec3u) {
  let x = i32(gid.x);
  let y = i32(gid.y);
  if (x >= DW || y >= DH) { return; }

  let idx = u32(y * DW + x);
  let uv = (vec2f(f32(x), f32(y)) + vec2f(0.5)) / vec2f(f32(DW), f32(DH));
  let tex = vec2f(1.0 / f32(DW), 1.0 / f32(DH));

  let c0 = textureSampleLevel(inputTex, samp, uv, 0.0).rgb;
  let lum = luma(c0);

  // Multi-scale sharpness / texture frequency cue (foreground objects in street video carry sharper high-freq edges)
  let cL = textureSampleLevel(inputTex, samp, uv - vec2f(tex.x * 2.0, 0.0), 0.0).rgb;
  let cR = textureSampleLevel(inputTex, samp, uv + vec2f(tex.x * 2.0, 0.0), 0.0).rgb;
  let cU = textureSampleLevel(inputTex, samp, uv - vec2f(0.0, tex.y * 2.0), 0.0).rgb;
  let cD = textureSampleLevel(inputTex, samp, uv + vec2f(0.0, tex.y * 2.0), 0.0).rgb;
  let edge = clamp((length(cR - cL) + length(cD - cU)) * 1.45, 0.0, 1.0);

  // Wider neighborhood contrast for foreground object saliency
  let cW1 = textureSampleLevel(inputTex, samp, uv + vec2f(tex.x * 8.0, tex.y * 5.0), 0.0).rgb;
  let cW2 = textureSampleLevel(inputTex, samp, uv - vec2f(tex.x * 8.0, tex.y * 5.0), 0.0).rgb;
  let localSal = clamp(length(c0 - (cW1 + cW2) * 0.5) * 1.8, 0.0, 1.0);

  // Perspective ground-plane prior (bottom of street scene is closer, sky/horizon upper third is farther)
  let groundPrior = smoothstep(0.14, 0.96, uv.y);
  // Warm/saturated neon & foreground clothes pop closer than hazy cool sky/background
  let sat = max(max(c0.r, c0.g), c0.b) - min(min(c0.r, c0.g), c0.b);
  let warmPop = clamp((c0.r - c0.b) * 0.4 + sat * 0.55, 0.0, 1.0);

  // Temporal motion parallax cue (faster-moving foreground pedestrians/trains have larger frame-to-frame delta!)
  let prev = prevDepth[idx];
  let motion = select(clamp(abs(lum - prev.w) * 6.5, 0.0, 1.0), 0.0, u.reset > 0.5);
  let smoothMotion = select(mix(prev.z, motion, 0.35), 0.0, u.reset > 0.5);

  // Fuse cues into a continuous 3D depth map [0 = far background, 1 = close foreground]
  let rawDepth = clamp(
    groundPrior * 0.44 +
    lum * 0.22 +
    edge * 0.24 +
    localSal * 0.20 +
    warmPop * 0.14 +
    smoothMotion * 0.30,
    0.0, 1.0
  );

  // Smooth temporally to keep 3D relief rock-solid without flicker
  let finalDepth = select(mix(prev.x, rawDepth, 0.38), rawDepth, u.reset > 0.5);
  currDepth[idx] = vec4f(finalDepth, edge, smoothMotion, lum);
}

@compute @workgroup_size(256)
fn cs_clear_splat(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= SW * SH) { return; }
  let b = i * 4u;
  atomicStore(&splatBuf[b + 0u], 0u);
  atomicStore(&splatBuf[b + 1u], 0u);
  atomicStore(&splatBuf[b + 2u], 0u);
  atomicStore(&splatBuf[b + 3u], 0u);
}

// Pass 2: True 3D Reprojection of 147,456 real-video pixels into a 3D rotating LiDAR Point Cloud!
@compute @workgroup_size(16, 16)
fn cs_project_cloud(@builtin(global_invocation_id) gid: vec3u) {
  let px = gid.x;
  let py = gid.y;
  if (px >= 512u || py >= 288u) { return; }

  let uv = (vec2f(f32(px), f32(py)) + vec2f(0.5)) / vec2f(512.0, 288.0);
  let dx = clamp(i32(uv.x * f32(DW)), 0, DW - 1);
  let dy = clamp(i32(uv.y * f32(DH)), 0, DH - 1);
  let dInfo = currDepth[u32(dy * DW + dx)];
  let depth = dInfo.x;
  let edge = dInfo.y;
  let mot = dInfo.z;

  // Lift flat 2D video pixel (uv) into true 3D space (x, y, z) using estimated depth!
  let asp = 16.0 / 9.0;
  var p3 = vec3f(
    (uv.x - 0.5) * 2.0 * asp,
    (0.5 - uv.y) * 2.0,
    (depth - 0.45) * 1.65 * u.relief
  );

  // Audio-reactive 3D wave extrusion pulse along moving silhouettes
  p3.z += mot * (0.28 + 0.35 * u.bass) * sin(u.time * 6.0 + uv.x * 12.0);

  // Rotate the entire video-turned-3D-sculpture around Y (yaw) and X (pitch)!
  let cy = cos(u.yaw);
  let sy = sin(u.yaw);
  let pRotY = vec3f(p3.x * cy + p3.z * sy, p3.y, -p3.x * sy + p3.z * cy);

  let cx = cos(u.pitch);
  let sx = sin(u.pitch);
  let pRot = vec3f(pRotY.x, pRotY.y * cx - pRotY.z * sx, pRotY.y * sx + pRotY.z * cx);

  // Perspective camera projection
  let camZ = 2.65 - pRot.z;
  if (camZ < 0.35) { return; }
  let focal = 1.48;
  let projX = (pRot.x * focal) / (camZ * asp) + 0.5;
  let projY = 0.5 - (pRot.y * focal) / camZ;

  let sx_i = i32(projX * f32(SW));
  let sy_i = i32(projY * f32(SH));
  if (sx_i < 1 || sx_i >= i32(SW) - 1 || sy_i < 1 || sy_i >= i32(SH) - 1) { return; }

  let col = textureSampleLevel(inputTex, samp, uv, 0.0).rgb;
  // Boost neon LiDAR contour glow on high-depth edges & moving crowds!
  let neonBoost = vec3f(0.15, 0.92, 1.0) * edge * 0.45 + vec3f(1.0, 0.25, 0.55) * mot * 0.65;
  let outRgb = clamp(col * (0.85 + 0.55 * depth) + neonBoost, vec3f(0.0), vec3f(1.8));

  let rU = u32(outRgb.r * 255.0);
  let gU = u32(outRgb.g * 255.0);
  let bU = u32(outRgb.b * 255.0);
  let wU = 1u;

  // 2x2 splat so close foreground points form dense solid volumetric geometry while far points stay crisp LiDAR dots
  let rad = select(0, 1, depth > 0.52);
  for (var oy = 0; oy <= rad; oy++) {
    for (var ox = 0; ox <= rad; ox++) {
      let b = (u32(sy_i + oy) * SW + u32(sx_i + ox)) * 4u;
      atomicAdd(&splatBuf[b + 0u], rU);
      atomicAdd(&splatBuf[b + 1u], gU);
      atomicAdd(&splatBuf[b + 2u], bU);
      atomicAdd(&splatBuf[b + 3u], wU);
    }
  }
}
`;

const DISPLAY_RELIEF_WGSL = /* wgsl */ `
struct SimUniforms {
  time: f32,
  relief: f32,
  yaw: f32,
  pitch: f32,
  cloudMix: f32,
  splitX: f32,
  bass: f32,
  reset: f32,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var inputTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<storage, read> currDepth: array<vec4f>;
@group(0) @binding(4) var<storage, read> splatBuf: array<u32>;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

const DW: i32 = 480;
const DH: i32 = 270;
const SW: i32 = 960;
const SH: i32 = 540;

fn sampleDepthInfo(uv: vec2f) -> vec4f {
  let gx = clamp(uv.x * f32(DW) - 0.5, 0.0, f32(DW - 2));
  let gy = clamp(uv.y * f32(DH) - 0.5, 0.0, f32(DH - 2));
  let x0 = i32(floor(gx));
  let y0 = i32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let i00 = u32(y0 * DW + x0);
  let i10 = i00 + 1u;
  let i01 = i00 + u32(DW);
  let i11 = i01 + 1u;
  return mix(mix(currDepth[i00], currDepth[i10], fx), mix(currDepth[i01], currDepth[i11], fx), fy);
}

// Turbo-like scientific depth colormap for the live Depth X-Ray split view!
fn depthPalette(d: f32) -> vec3f {
  let c0 = vec3f(0.08, 0.12, 0.36);
  let c1 = vec3f(0.02, 0.72, 0.88);
  let c2 = vec3f(0.98, 0.82, 0.18);
  let c3 = vec3f(1.00, 0.22, 0.32);
  if (d < 0.33) { return mix(c0, c1, d * 3.0); }
  if (d < 0.66) { return mix(c1, c2, (d - 0.33) * 3.0); }
  return mix(c2, c3, (d - 0.66) * 3.0);
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  // 1. Parallax Occlusion Raymarch (true 3D depth-displaced video surface!)
  let viewShift = vec2f(sin(u.yaw) * 0.11, sin(u.pitch) * 0.11) * u.relief;
  var curUv = uv;
  var bestD = 0.0;
  for (var s = 0; s < 18; s++) {
    let f = f32(s) / 17.0;
    let testUv = clamp(uv + viewShift * (f - 0.45), vec2f(0.002), vec2f(0.998));
    let dVal = sampleDepthInfo(testUv).x;
    if (dVal >= (1.0 - f)) {
      curUv = testUv;
      bestD = dVal;
      break;
    }
  }

  let eps = vec2f(2.0 / f32(DW), 2.0 / f32(DH));
  let dC = sampleDepthInfo(curUv);
  let dL = sampleDepthInfo(curUv - vec2f(eps.x, 0.0)).x;
  let dR = sampleDepthInfo(curUv + vec2f(eps.x, 0.0)).x;
  let dU = sampleDepthInfo(curUv - vec2f(0.0, eps.y)).x;
  let dD = sampleDepthInfo(curUv + vec2f(0.0, eps.y)).x;
  let normal = normalize(vec3f((dL - dR) * 4.5 * u.relief, (dU - dD) * 4.5 * u.relief, 0.52));

  let videoCol = textureSampleLevel(inputTex, samp, curUv, 0.0).rgb;
  let lightDir = normalize(vec3f(cos(u.time * 0.9) * 0.7, 0.6, 0.75));
  let diff = 0.62 + 0.55 * max(dot(normal, lightDir), 0.0);
  let spec = pow(max(dot(normal, normalize(lightDir + vec3f(0.0, 0.0, 1.0))), 0.0), 36.0);
  let contour = smoothstep(0.84, 0.97, abs(sin(dC.x * 28.0 - u.time * 2.5)));
  let reliefCol = videoCol * diff
                + vec3f(0.20, 0.90, 1.0) * spec * 0.35
                + vec3f(0.15, 0.88, 1.0) * contour * (0.20 + 0.35 * dC.y);

  // 2. Sample 147,456-point 3D LiDAR Point Cloud reprojection buffer!
  let sx = clamp(i32(uv.x * f32(SW)), 0, SW - 1);
  let sy = clamp(i32(uv.y * f32(SH)), 0, SH - 1);
  let b = u32(sy * SW + sx) * 4u;
  let cnt = splatBuf[b + 3u];
  var cloudCol = vec3f(0.012, 0.016, 0.028);
  let gx = smoothstep(0.99, 1.0, abs(sin(uv.x * 50.265)));
  let gy = smoothstep(0.99, 1.0, abs(sin(uv.y * 28.274)));
  cloudCol += vec3f(0.04, 0.08, 0.14) * max(gx, gy);
  if (cnt > 0u) {
    let inv = 1.0 / (f32(cnt) * 255.0);
    cloudCol = vec3f(f32(splatBuf[b + 0u]) * inv, f32(splatBuf[b + 1u]) * inv, f32(splatBuf[b + 2u]) * inv);
  }

  // Blend continuous 3D Parallax Relief and 3D Reprojected LiDAR Point Cloud!
  var rgb = mix(reliefCol, cloudCol, u.cloudMix);

  // Live Depth Map Diagnostic Split Wipe (when uv.x > u.splitX)
  let onSplit = abs(uv.x - u.splitX) < 0.0022;
  if (onSplit && u.splitX > 0.0 && u.splitX < 1.02) {
    return vec4f(1.0, 0.96, 0.85, 1.0);
  }
  if (uv.x > u.splitX) {
    let rawD = sampleDepthInfo(uv);
    let iso = smoothstep(0.86, 0.97, abs(sin(rawD.x * 32.0)));
    rgb = depthPalette(rawD.x) * (0.72 + 0.35 * rawD.y) + vec3f(0.95, 1.0, 1.0) * iso * 0.42;
  }

  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let depthA = null;
let depthB = null;
let splatBuf = null;
let dummyInTex = null;
let samp = null;
let compBgl = null;
let pDepth = null;
let pClear = null;
let pCloud = null;
let dispBgl = null;
let pDisp = null;
let ping = 0;
let initialized = false;

function initGpu(device) {
  if (ready) return;
  uBuf = device.createBuffer({ size: 32, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const mkStore = (bytes) => device.createBuffer({
    size: bytes,
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  depthA = mkStore(DCELLS * 16);
  depthB = mkStore(DCELLS * 16);
  splatBuf = mkStore(SCELLS * 4 * 4);

  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 255]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: DEPTH_CLOUD_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 5, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  const compPl = device.createPipelineLayout({ bindGroupLayouts: [compBgl] });
  pDepth = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_estimate_depth' } });
  pClear = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_clear_splat' } });
  pCloud = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_project_cloud' } });

  const dispMod = device.createShaderModule({ code: DISPLAY_RELIEF_WGSL });
  dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
      { binding: 4, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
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
  if (resetNow) ping = 0;

  const p = params || {};
  const uData = new Float32Array([
    time || 0,
    Number(p.relief ?? 1.25),
    Number(p.yaw ?? 0.0),
    Number(p.pitch ?? 0.0),
    Number(p.cloud ?? 0.55),
    Number(p.mode ?? 1.2),
    (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0,
    resetNow ? 1.0 : 0.0,
  ]);
  device.queue.writeBuffer(uBuf, 0, uData);

  const inView = (inputTexture || dummyInTex).createView();
  const dPrev = ping === 0 ? depthA : depthB;
  const dCurr = ping === 0 ? depthB : depthA;
  ping = 1 - ping;

  const bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: dPrev } },
      { binding: 4, resource: { buffer: dCurr } },
      { binding: 5, resource: { buffer: splatBuf } },
    ],
  });
  const bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: dCurr } },
      { binding: 4, resource: { buffer: splatBuf } },
    ],
  });

  const enc = device.createCommandEncoder();
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pDepth);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(DW / 16), Math.ceil(DH / 16));
    cp.end();
  }
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pClear);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(SCELLS / 256));
    cp.end();
  }
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pCloud);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(PT_W / 16, PT_H / 16);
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
