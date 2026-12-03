// TSL Gray-Scott Reaction-Diffusion PDE driven bidirectionally by:
//   1. NEEDS_INPUT  -> Live Skia Graphite Typography / p5.js silhouette acts as chemical B catalyst!
//   2. NEEDS_SCENE  -> Live Jolt Physics rigid bodies locally morph the (f, k) Turing phase diagram
//                      and inject collision-impact catalyst pulses!
//   3. 3D Sobel normal-mapped iridescent porcelain & liquid-mercury shader (AE CC Plastic / Mr. Mercury origin).
// --track@feed:Base Feed,0.015,0.075,0.036,0.001
// --track@kill:Base Kill,0.045,0.072,0.060,0.001
// --track@steps:PDE Substeps,1,14,10,1
// --track@spec:Mercury Specular,0,2.5,1.45,0.05
import * as THREE from 'three/webgpu';
import {
  clamp,
  cos,
  dot,
  float,
  length,
  max,
  mix,
  normalize,
  pow,
  sin,
  smoothstep,
  texture,
  uniform,
  uv,
  vec2,
  vec3,
  vec4,
} from 'three/tsl';

export const TITLE = 'TSL Gray-Scott PDE + Jolt Phase Morph (Iridescent Mercury)';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;
export const NEEDS_SCENE = true;

const MAX_BODIES = 10;

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;
let rtA = null;
let rtB = null;
let ping = 0;
let initialized = false;

const uFeed = uniform(0.036);
const uKill = uniform(0.060);
const uSpec = uniform(1.45);
const uInject = uniform(0.32);
const uReset = uniform(0.0);
const uTime = uniform(0.0);
const uAspect = uniform(16 / 9);
const uTexel = uniform(new THREE.Vector2(1 / 480, 1 / 270));

// Jolt rigid bodies packed in UV space (u, v, radUv, impact)
const uBodyUv = Array.from({ length: MAX_BODIES }, () => uniform(new THREE.Vector4(-10, -10, 0, 0)));
const uBodyCol = Array.from({ length: MAX_BODIES }, () => uniform(new THREE.Vector3(0.05, 0.9, 1.0)));

const stepScenes = new Map();
const outScenes = new Map();
let seq = 0;
const ids = new WeakMap();
function tid(obj) {
  if (!obj) return 0;
  let id = ids.get(obj);
  if (!id) {
    id = ++seq;
    ids.set(obj, id);
  }
  return id;
}

function buildStepScene(stateTex, inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  // Unified top-left texture-space UV so RT ping-pong & ExternalTexture never Y-flip!
  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const dx = vec2(uTexel.x, 0.0);
  const dy = vec2(0.0, uTexel.y);

  // Classic 9-point isotropic Laplacian for Gray-Scott PDE
  const c = texture(stateTex, pUv);
  const n = texture(stateTex, clamp(pUv.add(dy), vec2(0.002), vec2(0.998)));
  const s = texture(stateTex, clamp(pUv.sub(dy), vec2(0.002), vec2(0.998)));
  const e = texture(stateTex, clamp(pUv.add(dx), vec2(0.002), vec2(0.998)));
  const w = texture(stateTex, clamp(pUv.sub(dx), vec2(0.002), vec2(0.998)));
  const ne = texture(stateTex, clamp(pUv.add(dx).add(dy), vec2(0.002), vec2(0.998)));
  const nw = texture(stateTex, clamp(pUv.sub(dx).add(dy), vec2(0.002), vec2(0.998)));
  const se = texture(stateTex, clamp(pUv.add(dx).sub(dy), vec2(0.002), vec2(0.998)));
  const sw = texture(stateTex, clamp(pUv.sub(dx).sub(dy), vec2(0.002), vec2(0.998)));

  const lap = n.add(s).add(e).add(w).mul(0.20)
    .add(ne.add(nw).add(se).add(sw).mul(0.05))
    .sub(c);

  // Live input layer mask (supports bright typography/shapes over dark OR alpha-cutout layers)
  const src = texture(inTex, pUv);
  const srcMask = max(src.r, max(src.g, src.b)).mul(src.a);

  // Live Jolt rigid bodies warp the local Gray-Scott (feed, kill) phase diagram & seed B!
  let bodySeed = float(0.0);
  let fBoost = float(0.0);
  let kShift = float(0.0);
  for (let i = 0; i < MAX_BODIES; i++) {
    const buv = uBodyUv[i];
    const diff = vec2(pUv.x.sub(buv.x).mul(uAspect), pUv.y.sub(buv.y));
    const d = length(diff);
    const rad = max(buv.z, float(0.0001));
    const active = smoothstep(0.002, 0.006, buv.z);
    // Core catalyst seeding along each Jolt rigid body's live trajectory
    const core = smoothstep(rad.mul(1.25), rad.mul(0.35), d).mul(active);
    // Wide phase-diagram halo: shifts Turing pattern from coral -> mitosis -> soliton ripples!
    const halo = smoothstep(rad.mul(4.0), rad.mul(0.5), d).mul(active);
    const imp = clamp(buv.w, 0.0, 3.0);
    bodySeed = max(bodySeed, core.mul(float(0.65).add(imp.mul(0.22))));
    fBoost = fBoost.add(halo.mul(float(0.014).add(imp.mul(0.006))));
    kShift = kShift.add(halo.mul(0.0035));
  }

  const seedMask = clamp(max(srcMask, bodySeed), 0.0, 1.0);

  const a0 = mix(c.r, float(1.0), uReset);
  const b0 = mix(c.g, seedMask.mul(0.82), uReset);

  const fLocal = clamp(uFeed.add(fBoost).add(srcMask.mul(0.010)), 0.015, 0.078);
  const kLocal = clamp(uKill.sub(kShift).sub(srcMask.mul(0.002)), 0.044, 0.070);

  const abb = a0.mul(b0).mul(b0);
  let aNext = a0.add(lap.r.mul(1.0).sub(abb).add(fLocal.mul(float(1.0).sub(a0))));
  let bNext = b0.add(lap.g.mul(0.5).add(abb).sub(kLocal.add(fLocal).mul(b0)));

  bNext = max(bNext, seedMask.mul(uInject));
  aNext = clamp(aNext, 0.0, 1.0);
  bNext = clamp(bNext, 0.0, 1.0);

  mat.colorNode = vec4(aNext, bNext, seedMask, 1.0);
  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  sc.add(quad);
  return sc;
}

function buildOutScene(stateTex, inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const dx = vec2(uTexel.x.mul(1.4), 0.0);
  const dy = vec2(0.0, uTexel.y.mul(1.4));

  const st = texture(stateTex, pUv);
  const hR = texture(stateTex, clamp(pUv.add(dx), vec2(0.002), vec2(0.998))).g;
  const hL = texture(stateTex, clamp(pUv.sub(dx), vec2(0.002), vec2(0.998))).g;
  const hU = texture(stateTex, clamp(pUv.sub(dy), vec2(0.002), vec2(0.998))).g;
  const hD = texture(stateTex, clamp(pUv.add(dy), vec2(0.002), vec2(0.998))).g;

  // 3D Sobel surface normal from the live Gray-Scott chemical B concentration heightfield
  const N = normalize(vec3(hL.sub(hR).mul(5.5), hD.sub(hU).mul(5.5), float(0.45)));
  const V = vec3(0.0, 0.0, 1.0);

  // Key + rim moving studio lights for liquid-mercury / porcelain relief
  const L1 = normalize(vec3(cos(uTime.mul(0.8)).mul(0.75), sin(uTime.mul(0.6)).mul(0.65).add(0.35), 0.82));
  const L2 = normalize(vec3(-0.7, -0.5, 0.55));
  const H1 = normalize(L1.add(V));
  const H2 = normalize(L2.add(V));

  const diff1 = max(dot(N, L1), float(0.0));
  const spec1 = pow(max(dot(N, H1), float(0.0)), float(42.0)).mul(uSpec);
  const spec2 = pow(max(dot(N, H2), float(0.0)), float(24.0)).mul(uSpec.mul(0.55));
  const fresnel = pow(clamp(float(1.0).sub(max(dot(N, V), float(0.0))), 0.0, 1.0), float(3.0));

  // Iridescent thin-film interference tint from normal + Jolt body color field!
  let bodyTint = vec3(0.06, 0.78, 0.98);
  let bodyWeight = float(0.18);
  for (let i = 0; i < MAX_BODIES; i++) {
    const buv = uBodyUv[i];
    const diff = vec2(pUv.x.sub(buv.x).mul(uAspect), pUv.y.sub(buv.y));
    const d = length(diff);
    const active = smoothstep(0.002, 0.006, buv.z);
    const w = smoothstep(0.48, 0.02, d).mul(active);
    bodyTint = bodyTint.add(uBodyCol[i].mul(w));
    bodyWeight = bodyWeight.add(w);
  }
  const localAccent = bodyTint.div(bodyWeight);

  const b = st.g;
  const ridge = smoothstep(0.10, 0.34, b);
  const rimBand = clamp(smoothstep(0.07, 0.19, b).sub(smoothstep(0.24, 0.38, b)), 0.0, 1.0);

  const deepObsidian = vec3(0.015, 0.022, 0.045);
  const pearlBase = mix(vec3(0.08, 0.14, 0.28), localAccent.mul(0.85), ridge);
  const iridPhase = b.mul(8.5).add(fresnel.mul(3.2)).add(uTime.mul(0.9));
  const irid = vec3(
    sin(iridPhase).mul(0.5).add(0.5),
    sin(iridPhase.add(2.094)).mul(0.5).add(0.5),
    sin(iridPhase.add(4.188)).mul(0.5).add(0.5),
  );

  let col = mix(deepObsidian, pearlBase.mul(float(0.32).add(diff1.mul(0.75))), smoothstep(0.04, 0.22, b));
  // Glowing turquoise/magenta Turing edge contour + liquid mercury specular highlights
  col = col.add(localAccent.mul(rimBand).mul(0.62));
  col = col.add(irid.mul(fresnel).mul(ridge).mul(0.55));
  col = col.add(vec3(1.0, 0.96, 0.92).mul(spec1).mul(ridge));
  col = col.add(localAccent.mul(spec2).mul(ridge));

  // Crisp subtle glint from the live input typography/source silhouette
  const src = texture(inTex, pUv);
  const srcLin = pow(max(src.rgb, vec3(0.0001)), vec3(2.2));
  const srcMask = max(src.r, max(src.g, src.b)).mul(src.a);
  col = mix(col, srcLin.mul(1.15).add(vec3(0.15)), smoothstep(0.4, 0.95, srcMask).mul(0.35));

  // Soft ACES-like filmic compression (output-only, NEVER inside feedback!)
  const mapped = col.div(col.add(vec3(0.82))).mul(1.18);
  mat.colorNode = clamp(mapped, vec3(0.0), vec3(1.0));

  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  sc.add(quad);
  return sc;
}

function ensureTargets(w, h) {
  const sw = Math.max(256, Math.min(512, Math.round(w * 0.30)));
  const sh = Math.max(144, Math.min(320, Math.round(h * 0.30)));
  if (rtA && rtA.width === sw && rtA.height === sh) return;
  if (rtA) rtA.dispose();
  if (rtB) rtB.dispose();
  const opts = {
    type: THREE.HalfFloatType,
    minFilter: THREE.LinearFilter,
    magFilter: THREE.LinearFilter,
    depthBuffer: false,
    stencilBuffer: false,
  };
  rtA = new THREE.RenderTarget(sw, sh, opts);
  rtB = new THREE.RenderTarget(sw, sh, opts);
  uTexel.value.set(1 / sw, 1 / sh);
  stepScenes.clear();
  outScenes.clear();
  initialized = false;
}

export async function setup(ctx) {
  renderer = new THREE.WebGPURenderer({
    canvas: ctx.canvas,
    antialias: false,
    alpha: false,
  });
  renderer.setPixelRatio(1);
  renderer.setSize(ctx.width || 1280, ctx.height || 720, false);
  await renderer.init();
  cam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
}

export async function render(ctx) {
  const w = ctx.width || 1280;
  const h = ctx.height || 720;
  if (w !== lastW || h !== lastH) {
    lastW = w;
    lastH = h;
    uAspect.value = w / Math.max(1, h);
    renderer.setSize(w, h, false);
  }
  ensureTargets(w, h);

  if (!ctx.inputTexture) {
    renderer.setRenderTarget(null);
    renderer.clear(true, false, false);
    return;
  }

  const p = ctx.params || {};
  uFeed.value = Number(p.feed ?? 0.036);
  uKill.value = Number(p.kill ?? 0.060);
  uSpec.value = Number(p.spec ?? 1.45);
  uTime.value = ctx.time || 0;
  const steps = Math.max(1, Math.min(16, Math.round(Number(p.steps ?? 10))));

  // Convert live Jolt rigid bodies from stage units (halfH=1.61) to top-left UV [0..1]
  const halfH = 1.61;
  const halfW = halfH * (w / Math.max(1, h));
  const rawBodies = (ctx.scene && Array.isArray(ctx.scene.bodies)) ? ctx.scene.bodies : [];
  const catalysts = rawBodies.filter((b) =>
    b && (b.name === 'CatalystOrbs' || (b.physics && b.halfX > 0.02 && b.halfX < 0.7))
  );
  const palette = [
    [0.02, 0.92, 1.0],
    [1.0, 0.16, 0.56],
    [1.0, 0.76, 0.06],
    [0.14, 1.0, 0.58],
    [0.72, 0.30, 1.0],
  ];
  for (let i = 0; i < MAX_BODIES; i++) {
    if (i < catalysts.length) {
      const b = catalysts[i];
      const u = 0.5 + (b.x || 0) / (2 * halfW);
      const v = 0.5 - (b.y || 0) / (2 * halfH);
      const radUv = Math.max(0.025, Math.min(0.12, Math.max(b.halfX || 0.12, b.halfY || 0.12) / (2 * halfH)));
      uBodyUv[i].value.set(u, v, radUv, b.impact || 0);
      const rgb = (b.r + b.g + b.b > 0.05) ? [b.r, b.g, b.b] : palette[i % palette.length];
      uBodyCol[i].value.set(rgb[0], rgb[1], rgb[2]);
    } else {
      uBodyUv[i].value.set(-10, -10, 0, 0);
    }
  }

  const needReset = !initialized || Boolean(ctx.feedbackReset);
  initialized = true;

  for (let s = 0; s < steps; s++) {
    const srcRt = ping === 0 ? rtA : rtB;
    const dstRt = ping === 0 ? rtB : rtA;
    uReset.value = (needReset && s === 0) ? 1.0 : 0.0;
    uInject.value = (s === 0) ? 0.34 : 0.0;

    const sk = tid(srcRt.texture) + ':' + tid(ctx.inputTexture);
    let sc = stepScenes.get(sk);
    if (!sc) {
      if (stepScenes.size >= 8) stepScenes.clear();
      sc = buildStepScene(srcRt.texture, ctx.inputTexture);
      stepScenes.set(sk, sc);
    }
    renderer.setRenderTarget(dstRt);
    renderer.render(sc, cam);
    ping = 1 - ping;
  }

  const curRt = ping === 0 ? rtA : rtB;
  const ok = tid(curRt.texture) + ':' + tid(ctx.inputTexture);
  let osc = outScenes.get(ok);
  if (!osc) {
    if (outScenes.size >= 8) outScenes.clear();
    osc = buildOutScene(curRt.texture, ctx.inputTexture);
    outScenes.set(ok, osc);
  }
  renderer.setRenderTarget(null);
  renderer.render(osc, cam);
}
