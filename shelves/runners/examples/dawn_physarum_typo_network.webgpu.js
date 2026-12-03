// Pure Google Dawn WebGPU @compute: 524,288 Physarum Polycephalum Slime-Mold Agents x Modular Typography!
// Cross-cultural fusion of Korean Nemoteul-deconstructed Hangul graphic architecture (Ahn Sang-soo / Everyday Practice)
// and biological emergent transport networks (Physarum polycephalum) on 100% pure Dawn Metal Compute:
//   - 524,288 GPU @compute Agents (2048 x 256 threads) performing 3-sensor chemo-taxis every frame
//   - Live Skia Graphite Typography (`NEEDS_INPUT`) + Jolt Physics nutrient attractors (`NEEDS_SCENE`) act as
//     living chemo-attractants so slime-mold arteries organically bridge floating letter components!
//   - 960x540 Pheromone Diffusion + Evaporation PDE + atomicAdd deposition -> 60+ FPS at 1080p!
// --track@sense:Sensor Angle (deg),12,68,32,1
// --track@step:Agent Speed,0.5,3.5,1.65,0.05
// --track@decay:Trail Decay,0.82,0.98,0.925,0.005
// --track@typo:Typography Attraction,0.2,3.5,1.85,0.05
export const TITLE = 'Dawn @compute 524k Physarum Slime-Mold x Modular Typography';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const AGENT_COUNT = 524288; // 2048 workgroups * 256 threads!
const TW = 960;
const TH = 540;
const TCELLS = TW * TH;
const MAX_JOLT = 8;

const PHYSARUM_WGSL = /* wgsl */ `
struct PhysParams {
  time: f32,
  senseAng: f32,
  speed: f32,
  decay: f32,
  typoWeight: f32,
  reset: f32,
  joltCount: u32,
  hasInput: u32,
  joltPosRad: array<vec4f, 8>, // xy = UV [0..1], z = radius, w = impact
};

@group(0) @binding(0) var<uniform> u: PhysParams;
@group(0) @binding(1) var inTex: texture_2d<f32>;
@group(0) @binding(2) var inSamp: sampler;
@group(0) @binding(3) var<storage, read_write> agents: array<vec4f>; // xy = pos [0..TW, 0..TH], z = angle, w = species
@group(0) @binding(4) var<storage, read> trailIn: array<f32>;
@group(0) @binding(5) var<storage, read_write> trailOut: array<f32>;
@group(0) @binding(6) var<storage, read_write> depositAtomic: array<atomic<u32>>;

const TW: u32 = 960u;
const TH: u32 = 540u;
const TAU: f32 = 6.28318530718;

fn hash(n: u32) -> f32 {
  var x = n;
  x = (x ^ 61u) ^ (x >> 16u);
  x = x + (x << 3u);
  x = x ^ (x >> 4u);
  x = x * 0x27d4eb2du;
  x = x ^ (x >> 15u);
  return f32(x) / 4294967295.0;
}

fn senseAt(px: f32, py: f32) -> f32 {
  let cx = clamp(i32(px), 0, i32(TW) - 1);
  let cy = clamp(i32(py), 0, i32(TH) - 1);
  let trail = trailIn[u32(cy) * TW + u32(cx)];
  var scent = trail;
  if (u.hasInput > 0u) {
    let uv = vec2f(f32(cx) / f32(TW), f32(cy) / f32(TH));
    let src = textureSampleLevel(inTex, inSamp, uv, 0.0);
    let lum = src.a * (0.299 * src.r + 0.587 * src.g + 0.114 * src.b);
    scent += lum * u.typoWeight * 2.4;
  }
  return scent;
}

@compute @workgroup_size(256)
fn cs_clear_deposit(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= TW * TH) { return; }
  atomicStore(&depositAtomic[i], 0u);
  if (u.reset > 0.5) {
    trailOut[i] = 0.0;
  }
}

// 1. Step 524,288 Physarum Polycephalum Slime-Mold Agents with 3-Sensor Chemo-Taxis!
@compute @workgroup_size(256)
fn cs_step_agents(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 524288u) { return; }

  var a = agents[id];
  if (u.reset > 0.5) {
    let h1 = hash(id * 1664525u + 17u);
    let h2 = hash(id * 22695477u + 59u);
    let h3 = hash(id * 747796405u + 101u);
    // Spawn in crisp modular architectural bands + radial ring so networks bloom immediately!
    let band = (id % 4u);
    if (band == 0u) {
      let ang = h1 * TAU;
      let rad = sqrt(h2) * 240.0;
      a.x = f32(TW) * 0.5 + cos(ang) * rad * 1.5;
      a.y = f32(TH) * 0.5 + sin(ang) * rad;
      a.z = ang + 3.14159265;
    } else {
      a.x = (0.08 + h1 * 0.84) * f32(TW);
      a.y = (0.14 + h2 * 0.72) * f32(TH);
      a.z = h3 * TAU;
    }
    a.w = select(0.0, 1.0, (id & 3u) == 0u);
  }

  let sDist = 9.5 + 3.0 * a.w;
  let sAng = u.senseAng;
  let turnSpd = 0.42 + 0.14 * a.w;

  let fL = senseAt(a.x + cos(a.z - sAng) * sDist, a.y + sin(a.z - sAng) * sDist);
  let fC = senseAt(a.x + cos(a.z) * sDist,        a.y + sin(a.z) * sDist);
  let fR = senseAt(a.x + cos(a.z + sAng) * sDist, a.y + sin(a.z + sAng) * sDist);

  let rnd = hash(id * 1103515245u + u32(u.time * 960.0) + 12345u);
  if (fC > fL && fC > fR) {
    a.z += (rnd - 0.5) * 0.06;
  } else if (fC < fL && fC < fR) {
    a.z += select(-turnSpd, turnSpd, rnd > 0.5);
  } else if (fL > fR) {
    a.z -= turnSpd * (0.75 + 0.4 * rnd);
  } else if (fR > fL) {
    a.z += turnSpd * (0.75 + 0.4 * rnd);
  }

  // Live Jolt Physics Nutrient Wells pull nearby slime-mold arteries into dynamic bridges!
  let uvPos = vec2f(a.x / f32(TW), a.y / f32(TH));
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosRad[j];
    let diff = vec2f((jb.x - uvPos.x) * (16.0 / 9.0), jb.y - uvPos.y);
    let d = length(diff);
    if (d < jb.z * 2.2 && d > 0.015) {
      let targetAng = atan2(diff.y, diff.x);
      let dAng = atan2(sin(targetAng - a.z), cos(targetAng - a.z));
      a.z += dAng * (1.0 - d / (jb.z * 2.2)) * 0.22;
    }
  }

  let spd = u.speed * (0.85 + 0.35 * a.w);
  a.x += cos(a.z) * spd;
  a.y += sin(a.z) * spd;

  // Soft reflective boundary
  if (a.x < 2.0) { a.x = 2.0; a.z = 3.14159265 - a.z; }
  if (a.x > f32(TW) - 3.0) { a.x = f32(TW) - 3.0; a.z = 3.14159265 - a.z; }
  if (a.y < 2.0) { a.y = 2.0; a.z = -a.z; }
  if (a.y > f32(TH) - 3.0) { a.y = f32(TH) - 3.0; a.z = -a.z; }

  agents[id] = a;

  let ix = u32(clamp(a.x, 0.0, f32(TW - 1u)));
  let iy = u32(clamp(a.y, 0.0, f32(TH - 1u)));
  atomicAdd(&depositAtomic[iy * TW + ix], 18u);
}

// 2. 960x540 Pheromone Diffusion + Evaporation Kernel
@compute @workgroup_size(16, 16)
fn cs_diffuse_trail(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= TW || gid.y >= TH) { return; }
  let x = i32(gid.x);
  let y = i32(gid.y);
  let id = gid.y * TW + gid.x;

  if (u.reset > 0.5) {
    trailOut[id] = 0.0;
    return;
  }

  // 3x3 isotropic box diffusion kernel
  var sum = 0.0;
  for (var dy = -1; dy <= 1; dy++) {
    let cy = clamp(y + dy, 0, i32(TH) - 1);
    for (var dx = -1; dx <= 1; dx++) {
      let cx = clamp(x + dx, 0, i32(TW) - 1);
      sum += trailIn[u32(cy) * TW + u32(cx)];
    }
  }
  let blurred = sum / 9.0;
  let dep = f32(atomicLoad(&depositAtomic[id])) * 0.011;

  // Inject subtle live typography chemo-anchor directly into trail field
  var typoBoost = 0.0;
  if (u.hasInput > 0u) {
    let uv = vec2f((f32(gid.x) + 0.5) / f32(TW), (f32(gid.y) + 0.5) / f32(TH));
    let src = textureSampleLevel(inTex, inSamp, uv, 0.0);
    typoBoost = src.a * 0.08 * (0.3 * src.r + 0.6 * src.g + 0.1 * src.b);
  }

  let nextVal = clamp(mix(trailIn[id], blurred, 0.62) * u.decay + dep + typoBoost, 0.0, 4.5);
  trailOut[id] = nextVal;
}
`;

const DISPLAY_PHYSARUM_WGSL = /* wgsl */ `
struct PhysParams {
  time: f32,
  senseAng: f32,
  speed: f32,
  decay: f32,
  typoWeight: f32,
  reset: f32,
  joltCount: u32,
  hasInput: u32,
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: PhysParams;
@group(0) @binding(1) var inTex: texture_2d<f32>;
@group(0) @binding(2) var inSamp: sampler;
@group(0) @binding(3) var<storage, read> trailBuf: array<f32>;

const TW: u32 = 960u;
const TH: u32 = 540u;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

fn sampleTrail(uv: vec2f) -> f32 {
  let gx = clamp(uv.x * f32(TW) - 0.5, 0.0, f32(TW) - 1.001);
  let gy = clamp(uv.y * f32(TH) - 0.5, 0.0, f32(TH) - 1.001);
  let x0 = u32(floor(gx));
  let y0 = u32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let t00 = trailBuf[y0 * TW + x0];
  let t10 = trailBuf[y0 * TW + x0 + 1u];
  let t01 = trailBuf[(y0 + 1u) * TW + x0];
  let t11 = trailBuf[(y0 + 1u) * TW + x0 + 1u];
  return mix(mix(t00, t10, fx), mix(t01, t11, fx), fy);
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let tr = sampleTrail(uv);
  let d = log2(1.0 + tr * 1.45) * 0.58;

  // Contemporary Seoul / Mutek Bioluminescent Palette:
  // Deep Midnight Obsidian -> Electric Viridian/Cyan Arteries -> Incandescent Warm Ivory-Vermilion Core!
  let bg = vec3f(0.018, 0.024, 0.038);
  let c1 = vec3f(0.02, 0.34, 0.52);
  let c2 = vec3f(0.08, 0.94, 0.78);
  let c3 = vec3f(1.00, 0.36, 0.16);
  let c4 = vec3f(0.98, 0.99, 1.00);

  var bio = mix(bg, c1, smoothstep(0.02, 0.25, d));
  bio = mix(bio, c2, smoothstep(0.22, 0.62, d));
  bio = mix(bio, c3, smoothstep(0.58, 0.92, d));
  bio = mix(bio, c4, smoothstep(0.88, 1.32, d));

  // Crisp Swiss-Korean editorial micro-grid hairlines
  let gx = smoothstep(0.993, 1.0, abs(sin(uv.x * 37.699)));
  let gy = smoothstep(0.993, 1.0, abs(sin(uv.y * 21.205)));
  bio += vec3f(0.05, 0.08, 0.12) * max(gx, gy);

  // Overlay razor-sharp Skia Graphite Korean Modular Typography edges (NEEDS_INPUT)
  // as clean architectural wire/glass structure embedded inside the living Physarum arteries!
  if (u.hasInput > 0u) {
    let src = textureSample(inTex, inSamp, uv);
    let edge = src.a;
    // Let slime mold weave over AND under the typography for true organic-editorial integration!
    let typoCol = mix(src.rgb, vec3f(1.0, 0.98, 0.94), 0.35);
    bio = mix(bio, typoCol * 0.92 + bio * 0.45, clamp(edge * 0.52, 0.0, 0.68));
  }

  // Filmic tone curve
  bio = (bio * (2.51 * bio + 0.03)) / (bio * (2.43 * bio + 0.59) + 0.14);
  return vec4f(clamp(bio, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let agentBuf = null;
let trailA = null;
let trailB = null;
let depositBuf = null;
let dummyInTex = null;
let samp = null;

let compBgl = null;
let pClearDep = null;
let pStepAgents = null;
let pDiffuse = null;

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
  agentBuf = mkStore(AGENT_COUNT * 16); // 8.38 MB GPU buffer for 524,288 agents!
  trailA = mkStore(TCELLS * 4);
  trailB = mkStore(TCELLS * 4);
  depositBuf = mkStore(TCELLS * 4);

  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 0]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: PHYSARUM_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 5, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 6, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  const compPl = device.createPipelineLayout({ bindGroupLayouts: [compBgl] });
  pClearDep = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_clear_deposit' } });
  pStepAgents = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_step_agents' } });
  pDiffuse = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_diffuse_trail' } });

  const dispMod = device.createShaderModule({ code: DISPLAY_PHYSARUM_WGSL });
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
  const { device, canvas, width, height, time, frame, params, inputTexture, scene, feedbackReset } = ctx;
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
    joltPacked[jCount * 4 + 2] = Math.max(0.05, Math.min(0.14, (Math.max(b.hx || 0.18, b.hy || 0.18) * 0.9) / (2 * halfH)));
    joltPacked[jCount * 4 + 3] = b.impact || 0;
    jCount++;
  }

  const p = params || {};
  const raw = new ArrayBuffer(160);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = (Number(p.sense ?? 32) * Math.PI) / 180.0;
  f32[2] = Number(p.step ?? 1.65);
  f32[3] = Number(p.decay ?? 0.925);
  f32[4] = Number(p.typo ?? 1.85);
  f32[5] = resetNow ? 1.0 : 0.0;
  u32[6] = jCount;
  u32[7] = inputTexture ? 1 : 0;
  f32.set(joltPacked, 8);
  device.queue.writeBuffer(uBuf, 0, raw);

  const inView = (inputTexture || dummyInTex).createView();
  const tIn = ping === 0 ? trailA : trailB;
  const tOut = ping === 0 ? trailB : trailA;
  ping = 1 - ping;

  const bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: agentBuf } },
      { binding: 4, resource: { buffer: tIn } },
      { binding: 5, resource: { buffer: tOut } },
      { binding: 6, resource: { buffer: depositBuf } },
    ],
  });

  const bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: tOut } },
    ],
  });

  const enc = device.createCommandEncoder();
  // 1. Clear atomic pheromone deposit buffer
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pClearDep);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil(TCELLS / 256));
    cp.end();
  }
  // 2. Step 524,288 Physarum agents with 3-sensor chemo-taxis + atomicAdd deposition!
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pStepAgents);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(AGENT_COUNT / 256);
    cp.end();
  }
  // 3. Diffuse & evaporate 960x540 trail map
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pDiffuse);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(TW / 16, TH / 16);
    cp.end();
  }
  // 4. Composite bioluminescent vascular network + live typography to Dawn IOSurface!
  {
    const outTex = canvas.getContext('webgpu').getCurrentTexture();
    const rp = enc.beginRenderPass({
      colorAttachments: [{
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0.018, g: 0.024, b: 0.038, a: 1 },
      }],
    });
    rp.setPipeline(pDisp);
    rp.setBindGroup(0, bgDisp);
    rp.draw(3);
    rp.end();
  }
  device.queue.submit([enc.finish()]);
}
