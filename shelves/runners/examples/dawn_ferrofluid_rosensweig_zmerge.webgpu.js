// Pure Google Dawn WebGPU 3D Ferrofluid (Rosensweig Instability) with Shared 3D Z-Buffer Merge!
// Real-time 3D colloidal magnetite sculpture driven by live Jolt Physics neodymium magnets (`NEEDS_SCENE`)
// and audio bass transients, with physically inspired thin-film oil-slick iridescence and studio softboxes.
// Reads Filament's live packed Z-buffer zero-copy over IOSurface (`NEEDS_DEPTH`) and outputs exact linear
// eye-space depth (`OUTPUTS_DEPTH`) so ferrofluid spikes physically weave through Filament 3D PBR glass & chrome!
// --track@spikes:Spike Height,0.05,0.45,0.24,0.01
// --track@freq:Magnetic Freq,4.0,16.0,9.5,0.2
// --track@irid:Thin-Film Irid,0.0,2.0,1.25,0.05
// --track@seam:Induction Glow,0.0,3.0,1.85,0.05
// --track@xray:Z-Buffer X-Ray,0.0,1.1,1.1,0.01
export const TITLE = 'Dawn WebGPU 3D Ferrofluid (Rosensweig) + Shared Z-Buffer';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = true;
export const OUTPUTS_DEPTH = true;
export const NEEDS_CAMERA = true;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = false;

const MAX_MAGNETS = 6;

const VS_WGSL = /* wgsl */ `
struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}
`;

const FS_WGSL = /* wgsl */ `
struct Uniforms {
  camPos: vec4f,      // xyz = world eye, w = time
  camRight: vec4f,    // xyz = world right, w = invP00
  camUp: vec4f,       // xyz = world up, w = invP11
  camFwd: vec4f,      // xyz = world forward, w = near
  params: vec4f,      // x = spikeHeight, y = spikeFreq, z = iridGain, w = seamGlow
  extra: vec4f,       // x = xrayWipe, y = bass, z = magnetCount, w = aspect
  magnets: array<vec4f, 6>, // xyz = world magnet pos, w = strength
};

@group(0) @binding(0) var sceneDepthPack: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var<uniform> u: Uniforms;

struct FSOut {
  @location(0) color: vec4f,
  @location(1) depth: f32,
};

const PI: f32 = 3.14159265359;

fn rot2(p: vec2f, a: f32) -> vec2f {
  let c = cos(a);
  let s = sin(a);
  return vec2f(p.x * c - p.y * s, p.x * s + p.y * c);
}

fn smin(a: f32, b: f32, k: f32) -> f32 {
  let h = clamp(0.5 + 0.5 * (b - a) / max(k, 0.0001), 0.0, 1.0);
  return mix(b, a, h) - k * h * (1.0 - h);
}

// Compute local magnetic field magnitude & nearest-pole pull from Jolt neodymium magnets + central dipole
fn magneticField(p: vec3f) -> vec2f {
  let t = u.camPos.w;
  var field = 0.42;
  var dipolePull = 0.0;
  let mCount = i32(u.extra.z);
  for (var i = 0; i < 6; i++) {
    if (i >= mCount) { break; }
    let m = u.magnets[i];
    let d = length(p - m.xyz);
    let influence = m.w / (0.18 + d * d * 1.45);
    field += influence;
    dipolePull = max(dipolePull, influence);
  }
  // Audio bass pulse amplifies magnetic flux across the entire ferrofluid surface
  field += u.extra.y * 0.65 * (0.65 + 0.35 * sin(t * 9.0 + length(p) * 4.0));
  return vec2f(field, dipolePull);
}

// Hexagonal Rosensweig instability spike lattice on spherical / curved liquid-metal shells
// Uses 6 icosahedral wave vectors for isotropic, razor-sharp hexagonal magnetic cones!
fn rosensweigSpikes(dir: vec3f, p: vec3f, freq: f32, t: f32) -> f32 {
  let n0 = vec3f(0.0, 0.525731, 0.850651);
  let n1 = vec3f(0.0, -0.525731, 0.850651);
  let n2 = vec3f(0.850651, 0.0, 0.525731);
  let n3 = vec3f(-0.850651, 0.0, 0.525731);
  let n4 = vec3f(0.525731, 0.850651, 0.0);
  let n5 = vec3f(-0.525731, 0.850651, 0.0);

  // Subtle magnetic advection swirl so spikes crawl and split organically like real ferrofluid
  var q = dir * freq + p * 1.15;
  let sw1 = rot2(q.xz, t * 0.45 + p.y * 0.6);
  q.x = sw1.x;
  q.z = sw1.y;
  let sw2 = rot2(q.yz, -t * 0.32);
  q.y = sw2.x;
  q.z = sw2.y;

  let w0 = cos(dot(q, n0));
  let w1 = cos(dot(q, n1));
  let w2 = cos(dot(q, n2));
  let w3 = cos(dot(q, n3));
  let w4 = cos(dot(q, n4));
  let w5 = cos(dot(q, n5));

  // Normalize superposition to [0..1] and sharpen with high power to form iconic pointed Rosensweig cones!
  let lattice = (w0 + w1 + w2 + w3 + w4 + w5) / 6.0;
  let sharp = pow(clamp(lattice * 0.62 + 0.48, 0.0, 1.0), 4.2);

  // Secondary harmonic micro-peaks around strong poles
  let q2 = q * 1.95 + vec3f(t * 0.9, -t * 0.7, t * 0.5);
  let micro = pow(clamp((cos(dot(q2, n0)) + cos(dot(q2, n2)) + cos(dot(q2, n4))) / 3.0 * 0.5 + 0.5, 0.0, 1.0), 4.8);
  return sharp * 0.92 + micro * 0.28;
}

// Returns vec2f(signedDistance, spikeIntensityForShading)
fn mapFerro(p: vec3f) -> vec2f {
  let t = u.camPos.w;
  let r = length(p);
  let dir = p / max(r, 0.0001);

  // Base liquid-metal ferrofluid volume: sculpted compact core + twisted magnetic ribbon
  var q = p;
  let rq = rot2(q.xz, t * 0.36);
  q.x = rq.x;
  q.z = rq.y;
  let rq2 = rot2(q.xy, sin(t * 0.55) * 0.35);
  q.x = rq2.x;
  q.y = rq2.y;

  let core = length(q) - (0.62 + 0.04 * sin(t * 2.4 + q.y * 3.0));
  let torusP = vec2f(length(q.xz) - 0.84, q.y * 1.25);
  let ringLobe = length(torusP) - (0.14 + 0.025 * cos(atan2(q.z, q.x) * 3.0 - t * 2.0));
  var dBase = smin(core, ringLobe, 0.28);

  // Smooth magnetic metaball bridges pulling fluid droplets toward live Jolt neodymium magnets!
  let mCount = i32(u.extra.z);
  for (var i = 0; i < 6; i++) {
    if (i >= mCount) { break; }
    let m = u.magnets[i];
    // Fluid droplet pulled partway toward the orbiting Jolt magnet
    let pullPos = mix(vec3f(0.0), m.xyz, 0.62);
    let dropR = 0.20 + 0.045 * u.extra.y;
    let dDrop = length(p - pullPos) - dropR;
    dBase = smin(dBase, dDrop, 0.36);
  }

  // Evaluate Rosensweig magnetic spikes with high protrusion for iconic spiny crown silhouette
  let mf = magneticField(p);
  let fluxMask = smoothstep(0.40, 1.55, mf.x);
  let spikeRaw = rosensweigSpikes(dir, p, u.params.y, t);
  let spikeH = spikeRaw * u.params.x * (0.55 + 1.15 * fluxMask);

  // Displace outward along surface normal approximation (reduced Lipschitz factor handled in marcher)
  let dFinal = dBase - spikeH;
  return vec2f(dFinal, clamp(spikeRaw * (0.65 + 0.85 * fluxMask), 0.0, 1.5));
}

fn calcNormal(p: vec3f) -> vec3f {
  let e = 0.0022;
  let k1 = vec3f(1.0, -1.0, -1.0);
  let k2 = vec3f(-1.0, -1.0, 1.0);
  let k3 = vec3f(-1.0, 1.0, -1.0);
  let k4 = vec3f(1.0, 1.0, 1.0);
  return normalize(
    k1 * mapFerro(p + k1 * e).x +
    k2 * mapFerro(p + k2 * e).x +
    k3 * mapFerro(p + k3 * e).x +
    k4 * mapFerro(p + k4 * e).x
  );
}

fn calcAO(p: vec3f, n: vec3f) -> f32 {
  var occ = 0.0;
  var sca = 1.0;
  for (var i = 1; i <= 4; i++) {
    let h = 0.025 + 0.065 * f32(i);
    let d = mapFerro(p + n * h).x;
    occ += (h - d) * sca;
    sca *= 0.62;
  }
  return clamp(1.0 - 2.8 * occ, 0.06, 1.0);
}

// Physically inspired Thin-Film Interference (Oleic acid surfactant film on magnetite ferrofluid)
// Evaluates optical path difference 2 * n_film * d * cos(theta) across RGB wavelengths!
fn thinFilmIridescence(cosTheta: f32, filmThicknessNm: f32) -> vec3f {
  let nFilm = 1.46;
  let sinT2 = max(0.0, 1.0 - cosTheta * cosTheta) / (nFilm * nFilm);
  let cosT = sqrt(max(0.0, 1.0 - sinT2));
  let opd = 2.0 * nFilm * filmThicknessNm * cosT;
  // R=650nm, G=532nm, B=460nm phase shift with pi half-wave shift at magnetite boundary
  let phase = (2.0 * PI * opd) / vec3f(650.0, 532.0, 460.0) + vec3f(PI);
  return 0.5 + 0.5 * cos(phase);
}

// Analytical studio softbox environment reflection (liquid-mercury specular look)
fn evalStudioEnv(refl: vec3f, t: f32) -> vec3f {
  // Deep gallery charcoal floor & cool zenith gradient
  var env = mix(vec3f(0.015, 0.018, 0.028), vec3f(0.07, 0.09, 0.14), clamp(refl.y * 0.5 + 0.5, 0.0, 1.0));

  // Overhead strip softbox #1 (crisp warm-white architectural key)
  let s1 = smoothstep(0.68, 0.94, dot(refl, normalize(vec3f(0.35, 0.88, 0.32))));
  env += vec3f(2.4, 2.25, 2.05) * s1;

  // Cyan-ice vertical side strip #2 (gives iconic liquid chrome edge highlights)
  let s2 = smoothstep(0.76, 0.96, dot(refl, normalize(vec3f(-0.85, 0.25, 0.45))));
  env += vec3f(0.45, 1.65, 2.35) * s2;

  // Warm amber/vermilion rim strip #3 rotating subtly
  let rimDir = normalize(vec3f(cos(t * 0.55) * 0.85, -0.18, sin(t * 0.55) * 0.85));
  let s3 = smoothstep(0.80, 0.97, dot(refl, rimDir));
  env += vec3f(2.2, 0.72, 0.28) * s3;

  // Subtle horizon studio grid reflection for liquid surface readability
  let horiz = exp(-abs(refl.y) * 10.0) * (0.5 + 0.5 * sin(atan2(refl.z, refl.x) * 12.0));
  env += vec3f(0.16, 0.22, 0.32) * horiz;
  return env;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> FSOut {
  let ndc = vec2f(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
  let ro = u.camPos.xyz;
  let rd = normalize(
    u.camRight.xyz * (ndc.x * u.camRight.w) +
    u.camUp.xyz * (ndc.y * u.camUp.w) +
    u.camFwd.xyz
  );

  // Sample Filament's live packed scene depth buffer (zero-copy IOSurface!)
  let dPack = textureSampleLevel(sceneDepthPack, samp, uv, 0.0);
  let hasFil = dPack.a > 0.5;
  let filZ = select(99.0, dPack.r * 10.0, hasFil);

  let wipeX = u.extra.x;
  let inXray = uv.x > wipeX;
  let onWipeLine = abs(uv.x - wipeX) < 0.0022;
  if (onWipeLine && wipeX < 1.02) {
    return FSOut(vec4f(0.75, 0.96, 1.0, 1.0), 0.001);
  }

  // Analytical bounding-sphere early reject (R = 2.08 encloses core + spikes + Jolt droplets)
  let cosFwd = max(0.001, dot(rd, u.camFwd.xyz));
  let bSphere = dot(ro, rd);
  let cSphere = dot(ro, ro) - (2.08 * 2.08);
  let disc = bSphere * bSphere - cSphere;

  var t = 0.05;
  var hit = false;
  var spikePeak = 0.0;
  if (disc >= 0.0) {
    let sDisc = sqrt(disc);
    t = max(0.05, -bSphere - sDisc);
    var tMax = min(14.0, -bSphere + sDisc);
    if (!inXray && hasFil) {
      tMax = min(tMax, (filZ + 0.08) / cosFwd);
    }
    if (t < tMax) {
      for (var i = 0; i < 84; i++) {
        let h = mapFerro(ro + rd * t);
        if (h.x < 0.0014) {
          hit = true;
          spikePeak = h.y;
          break;
        }
        // Conservative step factor (0.58) guarantees razor-sharp spike tips with zero over-stepping!
        t += max(0.0025, h.x * 0.58);
        if (t > tMax) { break; }
      }
    }
  }

  let sdfZ = select(99.0, t * cosFwd, hit);

  // RIGHT SIDE OF WIPE: Live Shared Z-Buffer & Magnetic Flux X-Ray Visualizer!
  if (inXray) {
    let minZ = min(filZ, sdfZ);
    if (minZ > 50.0) {
      let gx = smoothstep(0.975, 1.0, abs(sin(uv.x * 84.0)));
      let gy = smoothstep(0.975, 1.0, abs(sin(uv.y * 47.0)));
      let bg = vec3f(0.025, 0.032, 0.055) + vec3f(0.06, 0.11, 0.19) * max(gx, gy);
      return FSOut(vec4f(bg, 0.96), 0.001);
    }
    let band = smoothstep(0.84, 0.96, abs(sin(minZ * 20.0)));
    let depthShade = clamp(1.18 - minZ * 0.16, 0.18, 1.0);
    let ferroWins = sdfZ < filZ;
    // Filament PBR = Cobalt Sapphire, Dawn Ferrofluid = Iridescent Gold/Magenta
    let ownerCol = select(vec3f(0.08, 0.48, 1.0), vec3f(0.98, 0.34, 0.68), ferroWins);
    var xCol = ownerCol * (0.35 + 0.65 * depthShade) + vec3f(0.24, 0.30, 0.36) * band;
    if (hasFil && hit) {
      let inter = exp(-abs(sdfZ - filZ) * 30.0);
      xCol = mix(xCol, vec3f(0.85, 1.0, 1.0), clamp(inter * 1.5, 0.0, 1.0));
    }
    return FSOut(vec4f(clamp(xCol, vec3f(0.0), vec3f(1.0)), 1.0), 0.001);
  }

  if (!hit) {
    return FSOut(vec4f(0.0), 0.0);
  }

  let pos = ro + rd * t;
  let n = calcNormal(pos);
  let ao = calcAO(pos, n);
  let viewDir = -rd;
  let ndv = clamp(dot(n, viewDir), 0.0, 1.0);
  let refl = reflect(rd, n);

  // Obsidian-black colloidal magnetite base with crisp clearcoat Fresnel + studio softbox reflection
  let f0 = 0.085;
  let fres = f0 + (1.0 - f0) * pow(1.0 - ndv, 4.2);
  let envRefl = evalStudioEnv(refl, u.camPos.w);

  // Thin-film surfactant iridescence varies with spike height & view angle
  let thickness = 310.0 + spikePeak * 340.0 + sin(pos.x * 5.0 + pos.y * 4.0 + u.camPos.w * 1.6) * 65.0;
  let iridCol = thinFilmIridescence(ndv, thickness);

  // Sharp specular highlights on wet magnetic spike ridges
  let l1 = normalize(vec3f(0.55, 0.82, 0.45));
  let l2 = normalize(vec3f(-0.78, 0.35, 0.52));
  let spec1 = pow(max(dot(n, normalize(l1 + viewDir)), 0.0), 110.0);
  let spec2 = pow(max(dot(n, normalize(l2 + viewDir)), 0.0), 72.0);

  let baseBlack = vec3f(0.012, 0.014, 0.022) * ao;
  let wetCoat = envRefl * (0.28 + 0.88 * fres) * mix(0.24, 1.0, ao);
  let iridRim = iridCol * fres * u.params.z * (0.45 + 0.75 * spikePeak) * mix(0.35, 1.0, ao);
  let spikeTipGlow = mix(vec3f(0.18, 0.72, 1.0), vec3f(1.0, 0.42, 0.78), clamp(spikePeak * 0.9, 0.0, 1.0))
                   * pow(clamp(spikePeak, 0.0, 1.0), 2.8) * (0.14 + 0.35 * u.extra.y);

  var rgb = baseBlack
          + wetCoat
          + iridRim
          + vec3f(1.0, 0.96, 0.92) * spec1 * 1.45
          + vec3f(0.45, 0.88, 1.0) * spec2 * 0.85
          + spikeTipGlow;

  // CROSS-ENGINE Z-BUFFER INTERSECTION:
  // Contact shadow + glowing magnetic induction plasma seam right along the 3D intersection curve with Filament!
  if (hasFil) {
    let dz = abs(sdfZ - filZ);
    let contactShadow = smoothstep(0.0, 0.14, dz);
    rgb *= mix(0.32, 1.0, contactShadow);
    let seam = exp(-dz * 36.0) * u.params.w;
    let seamCol = mix(vec3f(0.18, 0.92, 1.0), vec3f(1.0, 0.72, 0.25), 0.5 + 0.5 * sin(pos.y * 12.0 + u.camPos.w * 6.0));
    rgb += seamCol * seam * 1.45;
  }

  // ACES filmic tone map for velvet blacks and crisp chrome highlights
  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return FSOut(vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0), sdfZ);
}
`;

let pipeline = null;
let bgl = null;
let sampler = null;
let dummyDepthTex = null;
let uBuf = null;
let depthOutTex = null;
let depthW = 0;
let depthH = 0;

function ensureResources(device, w, h) {
  if (!pipeline) {
    const vsMod = device.createShaderModule({ code: VS_WGSL });
    const fsMod = device.createShaderModule({ code: FS_WGSL });
    bgl = device.createBindGroupLayout({
      entries: [
        { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
        { binding: 1, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
        { binding: 2, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      ],
    });
    pipeline = device.createRenderPipeline({
      layout: device.createPipelineLayout({ bindGroupLayouts: [bgl] }),
      vertex: { module: vsMod, entryPoint: 'vs_main' },
      fragment: {
        module: fsMod,
        entryPoint: 'fs_main',
        targets: [
          { format: 'bgra8unorm' },
          { format: 'r32float' },
        ],
      },
    });
    sampler = device.createSampler({
      magFilter: 'linear',
      minFilter: 'linear',
      addressModeU: 'clamp-to-edge',
      addressModeV: 'clamp-to-edge',
    });
    dummyDepthTex = device.createTexture({
      size: [1, 1, 1],
      format: 'bgra8unorm',
      usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    device.queue.writeTexture({ texture: dummyDepthTex }, new Uint8Array([0, 0, 255, 0]), { bytesPerRow: 4 }, [1, 1, 1]);
    uBuf = device.createBuffer({
      size: (6 + MAX_MAGNETS) * 16,
      usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
    });
  }
  if (!depthOutTex || depthW !== w || depthH !== h) {
    if (depthOutTex) depthOutTex.destroy();
    depthOutTex = device.createTexture({
      size: [w, h, 1],
      format: 'r32float',
      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
    });
    depthW = w;
    depthH = h;
  }
}

export function render(ctx) {
  const { device, canvas, width, height, time, params, camera, depthTexture, writeDepth, scene, audio } = ctx;
  const w = width || 1920;
  const h = height || 1080;
  ensureResources(device, w, h);

  let camPos = [0, 0, 4.5];
  let camRight = [1, 0, 0];
  let camUp = [0, 1, 0];
  let camFwd = [0, 0, -1];
  let invP00 = (w / Math.max(1, h)) * Math.tan((30 * Math.PI) / 360);
  let invP11 = Math.tan((30 * Math.PI) / 360);
  let near = 0.05;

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
    if (Math.abs(pr[0]) > 1e-5) invP00 = 1.0 / Math.abs(pr[0]);
    if (Math.abs(pr[5]) > 1e-5) invP11 = 1.0 / Math.abs(pr[5]);
    if (Number.isFinite(camera.near) && camera.near > 0) near = camera.near;
  }

  const t = time || 0;
  const magnets = new Float32Array(MAX_MAGNETS * 4);
  const bodies = (scene && Array.isArray(scene.bodies)) ? scene.bodies : [];
  let mCount = 0;
  for (let i = 0; i < bodies.length && mCount < MAX_MAGNETS; i++) {
    const b = bodies[i];
    if (!b || b.mass <= 0) continue;
    const mx = Number.isFinite(b.x) ? b.x : 0;
    const my = Number.isFinite(b.y) ? b.y : 0;
    // Map 2D Jolt magnet orbital phase onto a true 3D helical shell around the ferrofluid
    const mz = (Number.isFinite(b.z) && Math.abs(b.z) > 1e-4)
      ? b.z
      : Math.sin(t * 1.85 + mCount * 1.57) * 0.92;
    magnets[mCount * 4 + 0] = mx * 0.78;
    magnets[mCount * 4 + 1] = my * 0.78;
    magnets[mCount * 4 + 2] = mz;
    magnets[mCount * 4 + 3] = 1.15 + (b.impact || 0) * 0.8;
    mCount++;
  }
  if (mCount === 0) {
    // Fallback orbiting virtual neodymium poles when no Jolt bodies are in the scene
    for (let i = 0; i < 3; i++) {
      const a = t * (1.2 + i * 0.3) + (i * Math.PI * 2) / 3;
      magnets[i * 4 + 0] = Math.cos(a) * 1.18;
      magnets[i * 4 + 1] = Math.sin(a * 1.4) * 0.65;
      magnets[i * 4 + 2] = Math.sin(a) * 0.95;
      magnets[i * 4 + 3] = 1.1;
    }
    mCount = 3;
  }

  const p = params || {};
  const bass = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  const uData = new Float32Array((6 + MAX_MAGNETS) * 4);
  uData.set([
    camPos[0], camPos[1], camPos[2], t,
    camRight[0], camRight[1], camRight[2], invP00,
    camUp[0], camUp[1], camUp[2], invP11,
    camFwd[0], camFwd[1], camFwd[2], near,
    Number(p.spikes ?? 0.24), Number(p.freq ?? 9.5), Number(p.irid ?? 1.25), Number(p.seam ?? 1.85),
    Number(p.xray ?? 1.1), bass, mCount, w / Math.max(1, h),
  ], 0);
  uData.set(magnets, 24);
  device.queue.writeBuffer(uBuf, 0, uData);

  const bg = device.createBindGroup({
    layout: bgl,
    entries: [
      { binding: 0, resource: (depthTexture || dummyDepthTex).createView() },
      { binding: 1, resource: sampler },
      { binding: 2, resource: { buffer: uBuf } },
    ],
  });

  const outTex = canvas.getContext('webgpu').getCurrentTexture();
  const enc = device.createCommandEncoder();
  const pass = enc.beginRenderPass({
    colorAttachments: [
      {
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0, g: 0, b: 0, a: 0 },
      },
      {
        view: depthOutTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0, g: 0, b: 0, a: 0 },
      },
    ],
  });
  pass.setPipeline(pipeline);
  pass.setBindGroup(0, bg);
  pass.draw(3);
  pass.end();
  device.queue.submit([enc.finish()]);
  writeDepth(depthOutTex);
}
