// Pure Google Dawn WebGPU: Viscoelastic Liquid Mercury Phase-Transition + 131,072 Emergent Boids Architecture!
// Actual Objects / Houdini Hyper-Material Bug + Emergence Architecture aesthetic (100% pure WGSL):
//   - 131,072 GPU @compute Boids (512 x 256 threads) self-assembling into towering Gothic-Brutalist
//     architectural arches & double-helix ribcages, shattering into swarm ribbons via atomicAdd splatting
//   - Hyper-real Viscoelastic Liquid Mercury / Iridescent Bismuth-Chrome SDF driven live by Jolt Physics
//     rigid bodies (`NEEDS_SCENE`) that stretches into thin membranes and crystallizes into sharp facets!
// --track@emerge:Emergence (0=Arch 1=Shatter 2=Helix),0,2,0,0.02
// --track@crystal:Mercury -> Crystal Facets,0,1,0,0.02
// --track@tension:Surface Tension Merge,0.08,0.65,0.34,0.02
// --track@irid:Bismuth Iridescence,0,1,0.52,0.02
export const TITLE = 'Dawn Liquid Mercury Phase-Transition + 131k Emergent Boids';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = true;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const BOID_COUNT = 131072; // 512 workgroups * 256 threads
const AW = 960;
const AH = 540;
const MAX_JOLT = 8;

const BOID_COMPUTE_WGSL = /* wgsl */ `
struct SimUniforms {
  camPosTime: vec4f,    // xyz = camPos, w = time
  camRightP00: vec4f,   // xyz = camRight, w = p00
  camUpP11: vec4f,      // xyz = camUp, w = p11
  camFwdReset: vec4f,   // xyz = camFwd, w = reset (>0.5)
  params: vec4f,        // x = emerge, y = crystal, z = tension, w = irid
  resMeta: vec4f,       // x = w, y = h, z = joltCount, w = dt
  joltPosRad: array<vec4f, 8>, // xyz = world pos, w = radius
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var<storage, read_write> boidPos: array<vec4f>; // xyz = pos, w = role/hue
@group(0) @binding(2) var<storage, read_write> boidVel: array<vec4f>; // xyz = vel, w = energy
@group(0) @binding(3) var<storage, read_write> accumC: array<atomic<u32>>; // cool cyan/silver channel
@group(0) @binding(4) var<storage, read_write> accumW: array<atomic<u32>>; // warm vermilion/gold channel

const AW: u32 = 960u;
const AH: u32 = 540u;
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

fn curlField(p: vec3f, t: f32) -> vec3f {
  let s = 1.15;
  return vec3f(
    sin(p.y * s + t * 1.4) - cos(p.z * s - t * 1.1),
    sin(p.z * s + t * 1.2) - cos(p.x * s + t * 1.5),
    sin(p.x * s - t * 1.3) - cos(p.y * s + t * 0.9)
  );
}

// Emergent Architectural Target A: Towering Gothic-Brutalist Ribcage Cathedral Arch!
fn targetArch(id: u32, h1: f32, h2: f32, h3: f32, t: f32) -> vec3f {
  let ribIdx = f32(id % 12u);
  let zSpan = (ribIdx / 11.0 - 0.5) * 3.2;
  let ang = (h1 - 0.5) * 3.14159 * 1.05;
  // Pointed gothic parabolic arch rib
  let archW = 1.65 + 0.14 * sin(ribIdx * 1.1 + t * 1.2);
  let archH = 1.52;
  let x = sin(ang) * archW;
  let y = cos(ang) * archH - 0.18 + 0.18 * (1.0 - abs(sin(ang)));
  let jitter = (vec3f(h2, h3, hash(id + 77u)) - 0.5) * 0.10;
  return vec3f(x, y, zSpan) + jitter;
}

// Emergent Architectural Target B: Monumental Double-Helix Lattice Dome!
fn targetHelix(id: u32, h1: f32, h2: f32, h3: f32, t: f32) -> vec3f {
  let strand = select(0.0, 3.14159265, (id & 1u) != 0u);
  let s = (h1 - 0.5) * 2.6;
  let theta = s * 3.2 + strand + t * 0.75;
  let rad = 1.32 + 0.28 * cos(s * 2.2) + (h2 - 0.5) * 0.14;
  // Cross-rungs connecting the two emergent strands
  let isRung = (id % 5u) == 0u;
  if (isRung) {
    let u0 = (h2 - 0.5) * 2.0;
    return vec3f(cos(theta) * rad * u0, s * 0.95, sin(theta) * rad * u0);
  }
  return vec3f(cos(theta) * rad, s * 0.95 + (h3 - 0.5) * 0.08, sin(theta) * rad);
}

@compute @workgroup_size(256)
fn cs_decay_accum(@builtin(global_invocation_id) gid: vec3u) {
  let i = gid.x;
  if (i >= AW * AH) { return; }
  let c = atomicLoad(&accumC[i]);
  let w = atomicLoad(&accumW[i]);
  atomicStore(&accumC[i], select((c * 68u) / 100u, 0u, u.camFwdReset.w > 0.5));
  atomicStore(&accumW[i], select((w * 68u) / 100u, 0u, u.camFwdReset.w > 0.5));
}

@compute @workgroup_size(256)
fn cs_step_boids(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 131072u) { return; }

  let t = u.camPosTime.w;
  let dt = u.resMeta.w;
  let emerge = u.params.x; // 0 = Arch, 1 = Shatter/Chaos, 2 = Double-Helix Dome

  let h1 = hash(id * 1664525u + 19u);
  let h2 = hash(id * 22695477u + 71u);
  let h3 = hash(id * 747796405u + 131u);

  var p = boidPos[id].xyz;
  var v = boidVel[id].xyz;
  var hue = h3;

  if (u.camFwdReset.w > 0.5) {
    p = targetArch(id, h1, h2, h3, 0.0) + (vec3f(h1, h2, h3) - 0.5) * 0.6;
    v = curlField(p, 0.0) * 0.45;
  }

  // Blend between Arch Formation (emerge=0), Shattered Turbulent Flock (emerge=1), and Helix Dome (emerge=2)
  let tArch = targetArch(id, h1, h2, h3, t);
  let tHelix = targetHelix(id, h1, h2, h3, t);
  let useHelix = smoothstep(1.0, 1.85, emerge);
  let goal = mix(tArch, tHelix, useHelix);
  let shatter = 1.0 - abs(clamp(emerge, 0.0, 2.0) - 1.0); // peaks at 1.0 when emerge == 1.0!

  // Emergent steering: architectural assembly spring vs chaotic boid curl swarming
  let toGoal = goal - p;
  let spring = mix(5.8, 0.35, shatter);
  let curlAmp = mix(0.65, 5.2, shatter);
  var acc = toGoal * spring + curlField(p * 0.85, t * 1.35) * curlAmp;

  // Live Jolt Physics Mercury Bodies repel & sling nearby emergent boids into shockwave wakes!
  let jCount = u32(u.resMeta.z);
  for (var j = 0u; j < jCount; j++) {
    let jb = u.joltPosRad[j];
    let diff = p - jb.xyz;
    let d = length(diff);
    let repR = jb.w * 1.95;
    if (d < repR && d > 1e-4) {
      let push = (1.0 - d / repR);
      let n = diff / d;
      // Radial shockwave + tangential vortex swirl around the liquid-mercury core
      acc += n * push * 24.0 + cross(n, vec3f(0.0, 1.0, 0.0)) * push * 14.0;
    }
  }

  v = (v + acc * dt) * mix(0.86, 0.95, shatter);
  let spd = length(v);
  if (spd > 6.5) { v = v * (6.5 / spd); }
  p += v * dt;

  boidPos[id] = vec4f(p, hue);
  boidVel[id] = vec4f(v, spd);

  // Project 3D boid through Filament's live 3D Orbit Camera and atomicAdd splat into 960x540 HDR buffer!
  let rel = p - u.camPosTime.xyz;
  let camX = dot(rel, u.camRightP00.xyz);
  let camY = dot(rel, u.camUpP11.xyz);
  let viewZ = dot(rel, u.camFwdReset.xyz);
  if (viewZ > 0.25 && viewZ < 14.0) {
    let ndcX = (camX * u.camRightP00.w) / viewZ;
    let ndcY = (camY * u.camUpP11.w) / viewZ;
    let ux = ndcX * 0.5 + 0.5;
    let uy = 0.5 - ndcY * 0.5;
    if (ux > 0.002 && ux < 0.998 && uy > 0.002 && uy < 0.998) {
      let ax = u32(ux * f32(AW));
      let ay = u32(uy * f32(AH));
      let idx = ay * AW + ax;
      let energy = u32(clamp(4.0 + spd * 4.5, 4.0, 32.0));
      let warmShare = u32(f32(energy) * smoothstep(0.45, 0.95, shatter * 0.65 + hue * 0.55));
      let coolShare = energy - warmShare;
      if (coolShare > 0u) { atomicAdd(&accumC[idx], coolShare); }
      if (warmShare > 0u) { atomicAdd(&accumW[idx], warmShare); }
    }
  }
}
`;

const COMPOSITE_MERCURY_WGSL = /* wgsl */ `
struct SimUniforms {
  camPosTime: vec4f,
  camRightP00: vec4f,
  camUpP11: vec4f,
  camFwdReset: vec4f,
  params: vec4f,        // x = emerge, y = crystal, z = tension, w = irid
  resMeta: vec4f,       // x = w, y = h, z = joltCount, w = dt
  joltPosRad: array<vec4f, 8>,
};

@group(0) @binding(0) var<uniform> u: SimUniforms;
@group(0) @binding(1) var<storage, read> accumC: array<u32>;
@group(0) @binding(2) var<storage, read> accumW: array<u32>;

const AW: u32 = 960u;
const AH: u32 = 540u;

struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

fn smin(a: f32, b: f32, k: f32) -> f32 {
  let h = clamp(0.5 + 0.5 * (b - a) / max(k, 0.001), 0.0, 1.0);
  return mix(b, a, h) - k * h * (1.0 - h);
}

fn sdOctahedron(pIn: vec3f, s: f32) -> f32 {
  let p = abs(pIn);
  return (p.x + p.y + p.z - s) * 0.57735027;
}

// Hyper-Real Viscoelastic Liquid Mercury -> Crystalline Obsidian Phase-Transition SDF!
// Driven LIVE by Jolt Physics rigid bodies (NEEDS_SCENE) + viscoelastic membrane ripples!
fn mapMercury(p: vec3f) -> f32 {
  let t = u.camPosTime.w;
  let crystal = clamp(u.params.y, 0.0, 1.0);
  let kMerge = max(0.06, u.params.z);

  // Central viscoelastic liquid-mercury heart that stretches & ripples under abnormal surface tension
  let ripple = 0.042 * sin(p.x * 9.0 + t * 3.8) * cos(p.y * 9.0 - t * 3.1) * sin(p.z * 8.0 + t * 2.7);
  let coreSphere = length(p) - (0.44 + ripple * (1.0 - crystal * 0.5));
  let coreCrystal = sdOctahedron(p, 0.64) - 0.02;
  var d = mix(coreSphere, coreCrystal, crystal);

  // Live Jolt Physics liquid-mercury droplets fusing & tearing thin viscoelastic tendons!
  let jCount = u32(u.resMeta.z);
  for (var i = 0u; i < jCount; i++) {
    let jb = u.joltPosRad[i];
    let q = p - jb.xyz;
    let sph = length(q) - jb.w;
    // Sharp crystalline phase transition when crystal -> 1.0 (droplets freeze into faceted shards mid-air!)
    let fac = sdOctahedron(q, jb.w * 1.48) - 0.015;
    let bodyD = mix(sph, fac, crystal);
    d = smin(d, bodyD, kMerge * (1.0 - crystal * 0.55));
  }
  return d;
}

fn calcNormal(p: vec3f) -> vec3f {
  let e = vec2f(0.002, -0.002);
  return normalize(
    e.xyy * mapMercury(p + e.xyy) +
    e.yyx * mapMercury(p + e.yyx) +
    e.yxy * mapMercury(p + e.yxy) +
    e.xxx * mapMercury(p + e.xxx)
  );
}

// High-Contrast Studio Softbox + Iridescent Bismuth Chrome Reflection Environment
fn sampleMercuryEnv(rd: vec3f, t: f32, fres: f32) -> vec3f {
  let up = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
  var env = mix(vec3f(0.025, 0.035, 0.065), vec3f(0.22, 0.28, 0.38), up);
  // Crisp overhead architectural softbox light-panels (classic Actual Objects / Houdini studio mercury look!)
  let panelA = smoothstep(0.82, 0.94, dot(rd, normalize(vec3f(0.45, 0.82, 0.35))));
  let panelB = smoothstep(0.86, 0.97, abs(sin(rd.x * 6.0 + t * 0.5))) * smoothstep(0.15, 0.75, rd.y);
  let rimCyan = smoothstep(0.75, 0.98, dot(rd, normalize(vec3f(-0.8, 0.2, 0.4))));
  let rimWarm = smoothstep(0.80, 0.98, dot(rd, normalize(vec3f(0.75, -0.25, -0.55))));

  env += vec3f(1.0, 0.99, 0.97) * (panelA * 2.1 + panelB * 1.15);
  env += vec3f(0.16, 0.88, 1.0) * rimCyan * 1.35;
  env += vec3f(1.0, 0.32, 0.14) * rimWarm * 1.15;

  // Thin-film bismuth oxide iridescence along grazing Fresnel angles!
  let phase = fres * 7.5 + rd.y * 2.5 + t * 0.8;
  let irid = vec3f(
    0.5 + 0.5 * cos(phase + 0.0),
    0.5 + 0.5 * cos(phase + 2.1),
    0.5 + 0.5 * cos(phase + 4.2)
  );
  env = mix(env, env * (0.45 + 1.15 * irid), clamp(u.params.w * (0.35 + 0.65 * fres), 0.0, 0.85));
  return env;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let t = u.camPosTime.w;
  let crystal = clamp(u.params.y, 0.0, 1.0);

  // 1. Sample 131,072 Emergent Boids HDR Atomic Splat Buffer (with subtle 3x3 cross glow)
  let ax = i32(clamp(uv.x * f32(AW), 1.0, f32(AW - 2u)));
  let ay = i32(clamp(uv.y * f32(AH), 1.0, f32(AH - 2u)));
  let c0 = f32(accumC[u32(ay) * AW + u32(ax)]);
  let cN = f32(accumC[u32(ay - 1) * AW + u32(ax)]) + f32(accumC[u32(ay + 1) * AW + u32(ax)])
         + f32(accumC[u32(ay) * AW + u32(ax - 1)]) + f32(accumC[u32(ay) * AW + u32(ax + 1)]);
  let w0 = f32(accumW[u32(ay) * AW + u32(ax)]);
  let wN = f32(accumW[u32(ay - 1) * AW + u32(ax)]) + f32(accumW[u32(ay + 1) * AW + u32(ax)])
         + f32(accumW[u32(ay) * AW + u32(ax - 1)]) + f32(accumW[u32(ay) * AW + u32(ax + 1)]);

  let coolDens = log2(1.0 + (c0 * 0.65 + cN * 0.16) * 0.032) * 0.52;
  let warmDens = log2(1.0 + (w0 * 0.65 + wN * 0.16) * 0.032) * 0.52;

  let dCen = length(uv - vec2f(0.5, 0.5));
  let bg = mix(vec3f(0.032, 0.044, 0.072), vec3f(0.010, 0.014, 0.026), clamp(dCen * 1.45, 0.0, 1.0));
  var rgb = bg
          + vec3f(0.32, 0.88, 1.0) * clamp(coolDens, 0.0, 1.5)
          + vec3f(1.0, 0.44, 0.18) * clamp(warmDens, 0.0, 1.5);

  // 2. Raymarch Central Viscoelastic Liquid Mercury / Crystalline Soft-Body with Bounding-Sphere Early Reject!
  let ndc = vec2f(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
  let ro = u.camPosTime.xyz;
  let rd = normalize(
    u.camFwdReset.xyz +
    u.camRightP00.xyz * (ndc.x / max(u.camRightP00.w, 0.1)) +
    u.camUpP11.xyz * (ndc.y / max(u.camUpP11.w, 0.1))
  );

  // Analytical bounding sphere (R = 2.05) skips empty pixels -> 60+ FPS!
  let bSph = dot(ro, rd);
  let cSph = dot(ro, ro) - (2.05 * 2.05);
  let disc = bSph * bSph - cSph;
  if (disc >= 0.0) {
    let sD = sqrt(disc);
    var dist = max(0.05, -bSph - sD);
    let tMax = min(12.0, -bSph + sD);
    var hit = false;
    for (var i = 0; i < 60; i++) {
      let d = mapMercury(ro + rd * dist);
      if (d < 0.0014) {
        hit = true;
        break;
      }
      dist += d * 0.88;
      if (dist > tMax) { break; }
    }

    if (hit) {
      let pos = ro + rd * dist;
      let n = calcNormal(pos);
      let viewDir = -rd;
      let refl = reflect(rd, n);
      let fres = pow(1.0 - max(dot(n, viewDir), 0.0), 3.0);

      // Liquid mercury mirror chrome + crystalline bismuth-obsidian reflection
      let env = sampleMercuryEnv(refl, t, fres);
      let l1 = normalize(vec3f(0.55, 0.85, 0.40));
      let spec = pow(max(dot(refl, l1), 0.0), 96.0);
      let mercuryCol = env * (0.82 + 0.45 * fres) + vec3f(1.0) * spec * 1.45;
      // Add subtle reflection of surrounding emergent swarm luminescence onto the mercury skin!
      let swarmGlow = (vec3f(0.22, 0.86, 1.0) * coolDens + vec3f(1.0, 0.42, 0.16) * warmDens) * 0.45;
      let crystalTint = mix(vec3f(1.0), vec3f(0.75, 0.82, 0.96), crystal * 0.55);
      // Crystalline facet rim flash during crystallization phase!
      let facetRim = pow(fres, 1.8) * crystal * vec3f(0.45, 0.95, 1.0) * 1.35;

      rgb = mercuryCol * crystalTint + swarmGlow + facetRim;
    }
  }

  // Filmic ACES studio tone mapping
  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let boidPosBuf = null;
let boidVelBuf = null;
let accumCBuf = null;
let accumWBuf = null;
let pDecay = null;
let pStep = null;
let bgComp = null;
let pDisp = null;
let bgDisp = null;
let initialized = false;

function initGpu(device) {
  if (ready) return;
  // 6 * 16 + 8 * 16 = 224 bytes
  uBuf = device.createBuffer({ size: 224, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const mkStore = (bytes) => device.createBuffer({
    size: bytes,
    usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST,
  });
  boidPosBuf = mkStore(BOID_COUNT * 16);
  boidVelBuf = mkStore(BOID_COUNT * 16);
  accumCBuf = mkStore(AW * AH * 4);
  accumWBuf = mkStore(AW * AH * 4);

  const compMod = device.createShaderModule({ code: BOID_COMPUTE_WGSL });
  const compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 2, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 3, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
      { binding: 4, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  const compPl = device.createPipelineLayout({ bindGroupLayouts: [compBgl] });
  pDecay = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_decay_accum' } });
  pStep = device.createComputePipeline({ layout: compPl, compute: { module: compMod, entryPoint: 'cs_step_boids' } });
  bgComp = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: boidPosBuf } },
      { binding: 2, resource: { buffer: boidVelBuf } },
      { binding: 3, resource: { buffer: accumCBuf } },
      { binding: 4, resource: { buffer: accumWBuf } },
    ],
  });

  const dispMod = device.createShaderModule({ code: COMPOSITE_MERCURY_WGSL });
  const dispBgl = device.createBindGroupLayout({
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
  bgDisp = device.createBindGroup({
    layout: dispBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: accumCBuf } },
      { binding: 2, resource: { buffer: accumWBuf } },
    ],
  });
  ready = true;
}

export function render(ctx) {
  const { device, canvas, width, height, time, frame, params, camera, scene, feedbackReset } = ctx;
  const w = width || 1920;
  const h = height || 1080;
  initGpu(device);

  const resetNow = !initialized || Boolean(feedbackReset) || frame === 0;
  initialized = true;

  let camPos = [0, 0.25, 4.4];
  let camRight = [1, 0, 0];
  let camUp = [0, 1, 0];
  let camFwd = [0, 0, -1];
  let p00 = (h / Math.max(1, w)) / Math.tan((36 * Math.PI) / 360);
  let p11 = 1.0 / Math.tan((36 * Math.PI) / 360);

  if (camera && Array.isArray(camera.view) && camera.view.length === 16 &&
      Array.isArray(camera.proj) && camera.proj.length === 16) {
    const v = camera.view;
    const pr = camera.proj;
    const rx = v[0], ry = v[4], rz = v[8];
    const ux = v[1], uy = v[5], uz = v[9];
    const bx = v[2], by = v[6], bz = v[10];
    const tx = v[12], ty = v[13], tz = v[14];
    camRight = [rx, ry, rz];
    camUp = [ux, uy, uz];
    camFwd = [-bx, -by, -bz];
    camPos = [
      -(rx * tx + ux * ty + bx * tz),
      -(ry * tx + uy * ty + by * tz),
      -(rz * tx + uz * ty + bz * tz),
    ];
    if (Math.abs(pr[0]) > 1e-5) p00 = Math.abs(pr[0]);
    if (Math.abs(pr[5]) > 1e-5) p11 = Math.abs(pr[5]);
  }

  const bodies = (scene && Array.isArray(scene.bodies)) ? scene.bodies : [];
  const joltPacked = new Float32Array(MAX_JOLT * 4);
  let jCount = 0;
  for (let i = 0; i < bodies.length && jCount < MAX_JOLT; i++) {
    const b = bodies[i];
    if (!b || b.mass <= 0) continue;
    joltPacked[jCount * 4 + 0] = (b.x || 0) * 0.72;
    joltPacked[jCount * 4 + 1] = (b.y || 0) * 0.72;
    joltPacked[jCount * 4 + 2] = (b.z || 0) * 0.72;
    joltPacked[jCount * 4 + 3] = Math.max(0.22, Math.min(0.42, (b.hx || 0.28) * 0.85));
    jCount++;
  }

  const p = params || {};
  const uData = new Float32Array(56);
  uData.set([
    camPos[0], camPos[1], camPos[2], time || 0,
    camRight[0], camRight[1], camRight[2], p00,
    camUp[0], camUp[1], camUp[2], p11,
    camFwd[0], camFwd[1], camFwd[2], resetNow ? 1.0 : 0.0,
    Number(p.emerge ?? 0.0), Number(p.crystal ?? 0.0), Number(p.tension ?? 0.34), Number(p.irid ?? 0.52),
    w, h, jCount, 0.022,
  ], 0);
  uData.set(joltPacked, 24);
  device.queue.writeBuffer(uBuf, 0, uData);

  const enc = device.createCommandEncoder();
  // 1. Decay HDR atomic splat buffer (separate compute pass guarantees clean Metal memory barrier!)
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pDecay);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(Math.ceil((AW * AH) / 256));
    cp.end();
  }
  // 2. Step & Atomic-Splat 131,072 GPU @compute Emergent Boids!
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(pStep);
    cp.setBindGroup(0, bgComp);
    cp.dispatchWorkgroups(BOID_COUNT / 256);
    cp.end();
  }
  // 3. Raymarch Viscoelastic Liquid Mercury + Composite with Emergent Boids to Zero-Copy IOSurface!
  {
    const outTex = canvas.getContext('webgpu').getCurrentTexture();
    const rp = enc.beginRenderPass({
      colorAttachments: [{
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0, g: 0, b: 0, a: 1 },
      }],
    });
    rp.setPipeline(pDisp);
    rp.setBindGroup(0, bgDisp);
    rp.draw(3);
    rp.end();
  }
  device.queue.submit([enc.finish()]);
}
