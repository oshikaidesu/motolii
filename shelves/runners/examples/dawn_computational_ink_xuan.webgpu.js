// Pure Google Dawn WebGPU @compute: Computational Xuan-Paper Ink PDE (計算水墨) + Kintsugi Gold + 65k Mountain Mist!
// Inspired by contemporary Chinese Computational Ink (计算水墨 / 参数化书法) & handmade mulberry Xuan paper physics:
//   - 640x360 Anisotropic Xuan-Paper Capillary Advection-Diffusion PDE (@compute):
//       * Procedural criss-crossing mulberry paper fiber permeability tensor
//       * Live calligraphy stroke injection from Skia Graphite (`NEEDS_INPUT`) + Jolt seal drops (`NEEDS_SCENE`)
//       * Authentic Sumi-e Five-Tone Ink ("墨分五色": scorched/dense/heavy/light/clear) + drying coffee-ring edge darkening
//       * Wet-to-Dry fixation locks pigment permanently into paper grain across causal timeline (`NEEDS_FEEDBACK`)
//       * Glowing Kintsugi gold mineral veins along wet/dry shear fronts + 65,536 drifting ink-mist particles (粒子山水)!
// --track@bleed:Capillary Bleed,0.1,2.0,1.05,0.05
// --track@dry:Evaporation Rate,0.002,0.06,0.014,0.002
// --track@gold:Kintsugi Gold Veins,0,2.0,1.15,0.05
// --track@mist:Mountain Mist Particles,0,2.0,1.1,0.05
export const TITLE = 'Dawn @compute Computational Xuan-Paper Ink PDE + Kintsugi Mist';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const GW = 640;
const GH = 360;
const GCELLS = GW * GH;
const PARTICLE_COUNT = 65536; // 256 workgroups * 256 threads
const AW = 960;
const AH = 540;
const MAX_JOLT = 8;

const INK_PDE_WGSL = /* wgsl */ `
struct InkParams {
  time: f32,
  bleed: f32,
  dryRate: f32,
  goldAmt: f32,
  mistAmt: f32,
  reset: f32,
  joltCount: u32,
  hasInput: u32,
  joltPosRad: array<vec4f, 8>, // xy = UV [0..1], z = radius, w = impact
};

@group(0) @binding(0) var<uniform> u: InkParams;
@group(0) @binding(1) var inTex: texture_2d<f32>;
@group(0) @binding(2) var inSamp: sampler;
// state: x = wetWater, y = wetPigment, z = dryPigment, w = kintsugiGold
@group(0) @binding(3) var<storage, read> stateIn: array<vec4f>;
@group(0) @binding(4) var<storage, read_write> stateOut: array<vec4f>;
@group(0) @binding(5) var<storage, read_write> particles: array<vec4f>; // xy = uv, z = life, w = goldFlag
@group(0) @binding(6) var<storage, read_write> mistAccum: array<atomic<u32>>;

const GW: u32 = 640u;
const GH: u32 = 360u;
const AW: u32 = 960u;
const AH: u32 = 540u;
const ASP: f32 = 16.0 / 9.0;

fn hash21(p: vec2f) -> f32 {
  let h = dot(p, vec2f(127.1, 311.7));
  return fract(sin(h) * 43758.5453123);
}

fn hash1(n: u32) -> f32 {
  var x = n;
  x = (x ^ 61u) ^ (x >> 16u);
  x = x + (x << 3u);
  x = x ^ (x >> 4u);
  x = x * 0x27d4eb2du;
  x = x ^ (x >> 15u);
  return f32(x) / 4294967295.0;
}

// Procedural anisotropic Xuan-paper mulberry fiber permeability (long criss-crossing cellulose strands!)
fn xuanFiber(uv: vec2f) -> vec2f {
  let p = uv * vec2f(160.0, 90.0);
  let f1 = sin(p.x * 1.7 + sin(p.y * 0.45) * 3.2) * 0.5 + 0.5;
  let f2 = sin(p.y * 2.1 + cos(p.x * 0.52) * 2.8) * 0.5 + 0.5;
  let f3 = sin((p.x + p.y) * 1.15 + sin((p.x - p.y) * 0.35) * 2.5) * 0.5 + 0.5;
  let grain = hash21(floor(p * 1.4));
  // permX, permY = directional capillary conductivity along paper fibers
  let permX = 0.55 + 0.75 * (f1 * 0.6 + f3 * 0.4) + 0.25 * grain;
  let permY = 0.55 + 0.75 * (f2 * 0.6 + f3 * 0.4) + 0.25 * (1.0 - grain);
  return vec2f(permX, permY);
}

fn idx(x: i32, y: i32) -> u32 {
  let cx = clamp(x, 0, i32(GW) - 1);
  let cy = clamp(y, 0, i32(GH) - 1);
  return u32(cy) * GW + u32(cx);
}

@compute @workgroup_size(16, 16)
fn cs_step_ink(@builtin(global_invocation_id) gid: vec3u) {
  if (gid.x >= GW || gid.y >= GH) { return; }
  let x = i32(gid.x);
  let y = i32(gid.y);
  let id = gid.y * GW + gid.x;
  let uv = vec2f((f32(gid.x) + 0.5) / f32(GW), (f32(gid.y) + 0.5) / f32(GH));

  if (u.reset > 0.5) {
    stateOut[id] = vec4f(0.0);
    return;
  }

  let cur = stateIn[id];
  var wetW = cur.x;
  var wetP = cur.y;
  var dryP = cur.z;
  var gold = cur.w;

  // 1. Sample live Skia Graphite Calligraphy Stroke (NEEDS_INPUT)!
  // Dark strokes inject wet Sumi ink; warm amber injects Kintsugi gold; pure red injects Cinnabar seal!
  if (u.hasInput > 0u) {
    let src = textureSampleLevel(inTex, inSamp, uv, 0.0);
    if (src.a > 0.08) {
      let isCinnabar = (src.r > 0.65) && (src.g < 0.35) && (src.b < 0.30);
      let isGoldAccent = (src.r > 0.65) && (src.g >= 0.38) && (src.b < 0.35);
      if (isCinnabar) {
        // Store cinnabar seal pigment as negative w channel so it stays razor-sharp vermilion!
        gold = -max(abs(gold), src.a * 1.15);
      } else if (isGoldAccent) {
        gold = max(gold, src.a * 1.15);
        wetW = max(wetW, src.a * 0.55);
      } else {
        let inkAmt = src.a * (1.0 - 0.55 * (src.r * 0.3 + src.g * 0.6 + src.b * 0.1));
        wetW = max(wetW, inkAmt * 1.38);
        wetP = max(wetP, inkAmt * 1.22);
      }
    }
  }

  // 2. Live Jolt Physics Ink-Drop & Seal Impulses (NEEDS_SCENE)!
  for (var j = 0u; j < u.joltCount; j++) {
    let jb = u.joltPosRad[j];
    let d = vec2f((uv.x - jb.x) * ASP, uv.y - jb.y);
    let r = length(d);
    if (r < jb.z) {
      let fall = smoothstep(jb.z, jb.z * 0.12, r);
      wetW = max(wetW, fall * 1.35);
      wetP = max(wetP, fall * 0.85);
    }
  }

  // 3. Lush Anisotropic Xuan-Paper Capillary Diffusion (water blooms wide, pigment blossoms in 5 tones!)
  let fib = xuanFiber(uv);
  let sL = stateIn[idx(x - 1, y)];
  let sR = stateIn[idx(x + 1, y)];
  let sT = stateIn[idx(x, y - 1)];
  let sB = stateIn[idx(x, y + 1)];
  let sTL = stateIn[idx(x - 1, y - 1)];
  let sTR = stateIn[idx(x + 1, y - 1)];
  let sBL = stateIn[idx(x - 1, y + 1)];
  let sBR = stateIn[idx(x + 1, y + 1)];

  // Weighted anisotropic stencil along mulberry cellulose fibers + subtle Shan-Shui downward mist pull
  let wx = fib.x * 0.34 * u.bleed;
  let wy = fib.y * 0.34 * u.bleed;
  let wd = 0.085 * u.bleed;

  let lapW = (sL.x + sR.x - 2.0 * wetW) * wx + (sT.x * 1.12 + sB.x * 0.88 - 2.0 * wetW) * wy
           + (sTL.x + sTR.x + sBL.x + sBR.x - 4.0 * wetW) * wd;
  // Carbon ink pigment blossoms slightly slower than pure water -> authentic Sumi-e watery halo!
  let lapP = (sL.y + sR.y - 2.0 * wetP) * (wx * 0.72) + (sT.y * 1.10 + sB.y * 0.90 - 2.0 * wetP) * (wy * 0.72)
           + (sTL.y + sTR.y + sBL.y + sBR.y - 4.0 * wetP) * (wd * 0.72);

  let gradW = vec2f(sR.x - sL.x, sB.x - sT.x);
  let edgeFront = length(gradW);

  // Coffee-ring capillary edge darkening along advancing wet boundary
  let ringBoost = smoothstep(0.05, 0.28, edgeFront) * smoothstep(0.02, 0.35, wetW) * 0.042;

  wetW = clamp(wetW + lapW * 0.62 - u.dryRate * (0.42 + 0.35 * (1.0 - fib.x * 0.5)), 0.0, 1.5);
  wetP = clamp(wetP + lapP * 0.58 + ringBoost * wetP, 0.0, 1.55);

  // 4. Wet-to-Dry Fixation: locks multi-tone carbon pigment permanently into Xuan paper grain!
  let deposit = min(wetP, u.dryRate * (0.78 + 0.95 * smoothstep(0.05, 0.25, edgeFront)));
  wetP = max(0.0, wetP - deposit * 0.65);
  dryP = clamp(dryP + deposit * 0.92, 0.0, 1.85);

  // 5. Delicate Hairline Kintsugi Gold Veins ONLY along rare high-tension fiber shear lines!
  if (gold >= 0.0) {
    let fiberCrack = smoothstep(2.12, 2.38, fib.x + fib.y);
    let shearGold = smoothstep(0.18, 0.45, edgeFront) * fiberCrack * u.goldAmt * 0.14;
    gold = clamp(gold * 0.996 + shearGold, 0.0, 1.25);
  }

  stateOut[id] = vec4f(wetW, wetP, dryP, gold);
}

@compute @workgroup_size(256)
fn cs_decay_mist(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= AW * AH) { return; }
  let prev = atomicLoad(&mistAccum[i]);
  atomicStore(&mistAccum[i], select((prev * 80u) / 100u, 0u, u.reset > 0.5));
}

// 65,536 Parametric Mountain-Mist & Gold-Leaf Particles lifted off the wet calligraphy strokes!
@compute @workgroup_size(256)
fn cs_step_mist(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= 65536u) { return; }
  var p = particles[i];

  if (u.reset > 0.5 || p.z <= 0.0 || p.x < 0.01 || p.x > 0.99 || p.y < 0.01 || p.y > 0.99) {
    let h1 = hash1(i * 1664525u + u32(u.time * 420.0) + 17u);
    let h2 = hash1(i * 22695477u + u32(u.time * 910.0) + 53u);
    let h3 = hash1(i * 747796405u + 97u);
    p.x = 0.08 + h1 * 0.84;
    p.y = 0.14 + h2 * 0.72;
    p.z = 0.5 + h3 * 1.4;
    p.w = select(0.0, 1.0, h3 > 0.72);
  }

  // Sample ink gradient to pull mist particles along wet-ink frontiers & curl into drifting Shan-Shui peaks!
  let gx = i32(clamp(p.x * f32(GW), 1.0, f32(GW - 2u)));
  let gy = i32(clamp(p.y * f32(GH), 1.0, f32(GH - 2u)));
  let sC = stateOut[idx(gx, gy)];
  let sL = stateOut[idx(gx - 1, gy)];
  let sR = stateOut[idx(gx + 1, gy)];
  let sT = stateOut[idx(gx, gy - 1)];
  let sB = stateOut[idx(gx, gy + 1)];

  let inkHere = sC.y + sC.z;
  let grad = vec2f((sR.y + sR.z) - (sL.y + sL.z), (sB.y + sB.z) - (sT.y + sT.z));
  // Curl-drift + gentle mountain updraft (Shan-Shui cloud lift!)
  let curl = vec2f(
    sin(p.y * 14.0 + u.time * 1.3 + p.x * 4.0) * 0.0022,
    -0.0014 + cos(p.x * 12.0 - u.time * 1.1) * 0.0018
  );
  // Tangential flow along ink contour edges
  let tang = vec2f(-grad.y, grad.x) * 0.014;
  p.x += curl.x + tang.x;
  p.y += curl.y + tang.y;
  p.z -= 0.016;
  particles[i] = p;

  // Splat visible mist / gold leaf near ink & mountain silhouettes!
  if ((inkHere > 0.08 || sC.w > 0.12) && u.mistAmt > 0.01) {
    let ax = u32(clamp(p.x * f32(AW), 0.0, f32(AW - 1u)));
    let ay = u32(clamp(p.y * f32(AH), 0.0, f32(AH - 1u)));
    let energy = u32(clamp((4.0 + inkHere * 12.0) * u.mistAmt, 2.0, 26.0));
    atomicAdd(&mistAccum[ay * AW + ax], energy);
  }
}
`;

const RENDER_PAPER_WGSL = /* wgsl */ `
struct InkParams {
  time: f32,
  bleed: f32,
  dryRate: f32,
  goldAmt: f32,
  mistAmt: f32,
  reset: f32,
  joltCount: u32,
  hasInput: u32,
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: InkParams;
@group(0) @binding(1) var<storage, read> stateBuf: array<vec4f>;
@group(0) @binding(2) var<storage, read> mistAccum: array<u32>;

const GW: u32 = 640u;
const GH: u32 = 360u;
const AW: u32 = 960u;
const AH: u32 = 540u;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

fn hash21(p: vec2f) -> f32 {
  return fract(sin(dot(p, vec2f(127.1, 311.7))) * 43758.5453123);
}

fn sampleState(uv: vec2f) -> vec4f {
  let gx = clamp(uv.x * f32(GW) - 0.5, 0.0, f32(GW) - 1.001);
  let gy = clamp(uv.y * f32(GH) - 0.5, 0.0, f32(GH) - 1.001);
  let x0 = u32(floor(gx));
  let y0 = u32(floor(gy));
  let fx = gx - f32(x0);
  let fy = gy - f32(y0);
  let s00 = stateBuf[y0 * GW + x0];
  let s10 = stateBuf[y0 * GW + x0 + 1u];
  let s01 = stateBuf[(y0 + 1u) * GW + x0];
  let s11 = stateBuf[(y0 + 1u) * GW + x0 + 1u];
  return mix(mix(s00, s10, fx), mix(s01, s11, fx), fy);
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let st = sampleState(uv);
  let wetW = st.x;
  let wetP = st.y;
  let dryP = st.z;
  let gold = st.w;

  // 1. Tactile Handmade Mulberry Xuan Paper (宣紙) Substrate with Directional Fiber Relief!
  let fp = uv * vec2f(220.0, 124.0);
  let f1 = sin(fp.x * 1.7 + sin(fp.y * 0.45) * 3.2) * 0.5 + 0.5;
  let f2 = sin(fp.y * 2.1 + cos(fp.x * 0.52) * 2.8) * 0.5 + 0.5;
  let micro = hash21(floor(uv * vec2f(1920.0, 1080.0)));
  let fiberMask = f1 * 0.45 + f2 * 0.40 + micro * 0.15;

  // Warm archival Xuan paper tone (subtle aged ivory with cool mineral vignette)
  let edgeDist = length((uv - vec2f(0.5)) * vec2f(1.0, 0.85));
  var paper = mix(vec3f(0.955, 0.932, 0.888), vec3f(0.895, 0.865, 0.812), clamp(edgeDist * 1.1, 0.0, 1.0));
  paper *= (0.945 + 0.075 * fiberMask);

  // Subtle wet-paper sheen where water has soaked ahead of pigment (清: clear water halo!)
  let waterHalo = clamp(wetW * 0.35, 0.0, 0.32);
  paper = mix(paper, paper * vec3f(0.91, 0.92, 0.95), waterHalo);

  // 2. Sumi-e Five-Tone Pigment Beer-Lambert Absorption (墨分五色: 清->淡->重->濃->焦)
  let totalInk = dryP * 0.95 + wetP * 0.88;
  // Subtle indigo-pine soot (松煙墨) undertone in mid-tones, deep obsidian-velvet in scorched (焦) tones!
  let absorb = 1.0 - exp(-totalInk * 2.65);
  let midTint = vec3f(0.11, 0.14, 0.19);  // cool pine-soot blue-black wash
  let deepInk = vec3f(0.025, 0.028, 0.036); // rich scorched sumi black
  let inkCol = mix(midTint, deepInk, smoothstep(0.35, 1.05, totalInk));
  // Paper fibers slightly resist ink in lighter washes (飛白 / dry-brush grain!)
  let fiberMod = mix(0.82 + 0.32 * fiberMask, 1.0, smoothstep(0.45, 1.15, totalInk));
  var rgb = mix(paper, inkCol, clamp(absorb * fiberMod, 0.0, 0.985));

  // Wet ink specular sheen catches gallery overhead light
  let sR = sampleState(uv + vec2f(1.5 / f32(GW), 0.0));
  let sB = sampleState(uv + vec2f(0.0, 1.5 / f32(GH)));
  let wetGrad = vec2f(sR.x - wetW, sB.x - wetW);
  let wetSpec = pow(clamp(dot(normalize(vec3f(-wetGrad * 18.0, 1.0)), normalize(vec3f(0.35, 0.55, 0.8))), 0.0, 1.0), 28.0);
  rgb += vec3f(0.14, 0.16, 0.19) * wetSpec * smoothstep(0.15, 0.65, wetW);

  // 3. Delicate Kintsugi Gold-Leaf Filigree (gold > 0) vs Crisp Cinnabar Scholar's Seal (gold < 0)!
  if (gold < -0.05) {
    let sealMask = smoothstep(0.08, 0.45, -gold);
    let cinnabar = vec3f(0.76, 0.16, 0.11) * (0.90 + 0.14 * fiberMask);
    rgb = mix(rgb, cinnabar, clamp(sealMask * 0.92, 0.0, 0.94));
  } else if (gold > 0.05) {
    let goldMask = smoothstep(0.24, 0.78, gold);
    let goldShimmer = 0.80 + 0.32 * sin(uv.x * 65.0 + uv.y * 45.0 + u.time * 2.5);
    let goldCol = vec3f(0.92, 0.72, 0.26) * goldShimmer;
    rgb = mix(rgb, goldCol, clamp(goldMask * 0.82, 0.0, 0.88));
  }

  // 4. 65,536 Parametric Shan-Shui Mountain Mist & Gold-Dust Particles!
  let ax = i32(clamp(uv.x * f32(AW), 1.0, f32(AW - 2u)));
  let ay = i32(clamp(uv.y * f32(AH), 1.0, f32(AH - 2u)));
  let m0 = f32(mistAccum[u32(ay) * AW + u32(ax)]);
  let mN = f32(mistAccum[u32(ay - 1) * AW + u32(ax)]) + f32(mistAccum[u32(ay + 1) * AW + u32(ax)])
         + f32(mistAccum[u32(ay) * AW + u32(ax - 1)]) + f32(mistAccum[u32(ay) * AW + u32(ax + 1)]);
  let mistDens = log2(1.0 + (m0 * 0.65 + mN * 0.16) * 0.045) * 0.32;
  // On dark sumi regions particles glint subtle warm mineral gold; on ivory paper they draw misty pine-slate veil!
  let mistCol = mix(vec3f(0.18, 0.34, 0.42), vec3f(0.94, 0.78, 0.36), smoothstep(0.30, 0.80, absorb));
  rgb = mix(rgb, mistCol, clamp(mistDens * 0.68, 0.0, 0.78));

  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let stateA = null;
let stateB = null;
let particleBuf = null;
let mistBuf = null;
let dummyInTex = null;
let samp = null;

let compBgl = null;
let pInk = null;
let pDecayMist = null;
let pStepMist = null;

let dispBgl = null;
let pDisp = null;
let bgDispA = null;
let bgDispB = null;

let ping = 0;
let initialized = false;

function initGpu(device) {
  if (ready) return;
  // 8 * 4 + 8 * 16 = 160 bytes
  uBuf = device.createBuffer({ size: 160, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const mkStore = (bytes) => device.createBuffer({
    size: bytes,
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  stateA = mkStore(GCELLS * 16);
  stateB = mkStore(GCELLS * 16);
  particleBuf = mkStore(PARTICLE_COUNT * 16);
  mistBuf = mkStore(AW * AH * 4);

  dummyInTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyInTex }, new Uint8Array([0, 0, 0, 0]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const compMod = device.createShaderModule({ code: INK_PDE_WGSL });
  compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, sampler: { type: 'filtering' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'read-only-storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 5, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 6, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  const compPl = device.createPipelineLayout({ bindGroupLayouts: [compBgl] });
  pInk = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_step_ink' } });
  pDecayMist = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_decay_mist' } });
  pStepMist = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_step_mist' } });

  const dispMod = device.createShaderModule({ code: RENDER_PAPER_WGSL });
  dispBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'read-only-storage' } },
    ],
  });
  pDisp = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [dispBgl] }),
    vertex: { module: dispMod, entryPoint: 'vs_main' },
    fragment: { module: dispMod, entryPoint: 'fs_main', targets: [{ format: 'bgra8unorm' }] },
  });
  bgDispA = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: stateA } },
      { binding: 2, resource: { buffer: mistBuf } },
    ],
  });
  bgDispB = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: stateB } },
      { binding: 2, resource: { buffer: mistBuf } },
    ],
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
    joltPacked[jCount * 4 + 2] = Math.max(0.025, Math.min(0.075, (Math.max(b.hx || 0.14, b.hy || 0.14) * 0.65) / (2 * halfH)));
    joltPacked[jCount * 4 + 3] = b.impact || 0;
    jCount++;
  }

  const p = params || {};
  const raw = new ArrayBuffer(160);
  const f32 = new Float32Array(raw);
  const u32 = new Uint32Array(raw);
  f32[0] = time || 0;
  f32[1] = Number(p.bleed ?? 1.05);
  f32[2] = Number(p.dry ?? 0.014);
  f32[3] = Number(p.gold ?? 1.15);
  f32[4] = Number(p.mist ?? 1.1);
  f32[5] = resetNow ? 1.0 : 0.0;
  u32[6] = jCount;
  u32[7] = inputTexture ? 1 : 0;
  f32.set(joltPacked, 8);
  device.queue.writeBuffer(uBuf, 0, raw);

  const inView = (inputTexture || dummyInTex).createView();
  const mkCompBg = (sIn, sOut) => device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: inView },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: sIn } },
      { binding: 4, resource: { buffer: sOut } },
      { binding: 5, resource: { buffer: particleBuf } },
      { binding: 6, resource: { buffer: mistBuf } },
    ],
  });

  const enc = device.createCommandEncoder();
  const wgX = GW / 16;
  const wgY = GH / 16;

  // 4 PDE substeps per frame for lush Song-Dynasty capillary ink blooming along Xuan fibers!
  const substeps = resetNow ? 1 : 4;
  let lastOutIdx = 0;
  for (let s = 0; s < substeps; s++) {
    const sIn = ping === 0 ? stateA : stateB;
    const sOut = ping === 0 ? stateB : stateA;
    lastOutIdx = ping === 0 ? 1 : 0;
    const bg = mkCompBg(sIn, sOut);
    const cp = enc.beginComputePass();
    cp.setPipeline(pInk);
    cp.setBindGroup(0, bg);
    cp.dispatchWorkgroups(wgX, wgY);
    cp.end();
    ping = 1 - ping;
  }

  // Step 65,536 Shan-Shui Mountain Mist & Gold-Dust particles
  const bgMist = mkCompBg(lastOutIdx === 0 ? stateB : stateA, lastOutIdx === 0 ? stateA : stateB);
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pDecayMist);
    cp.setBindGroup(0, bgMist);
    cp.dispatchWorkgroups(Math.ceil((AW * AH) / 256));
    cp.end();
  }
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pStepMist);
    cp.setBindGroup(0, bgMist);
    cp.dispatchWorkgroups(PARTICLE_COUNT / 256);
    cp.end();
  }

  // Render Xuan Paper + Five-Tone Ink + Kintsugi Gold + Mist directly to Dawn IOSurface!
  const outTex = canvas.getContext('webgpu').getCurrentTexture();
  const rp = enc.beginRenderPass({
    colorAttachments: [{
      view: outTex.createView(),
      loadOp: 'clear',
      storeOp: 'store',
      clearValue: { r: 0.95, g: 0.93, b: 0.89, a: 1 },
    }],
  });
  rp.setPipeline(pDisp);
  rp.setBindGroup(0, lastOutIdx === 0 ? bgDispA : bgDispB);
  rp.draw(3);
  rp.end();

  device.queue.submit([enc.finish()]);
}
