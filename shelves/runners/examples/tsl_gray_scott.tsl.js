// TSL Gray-Scott Reaction-Diffusion: real GPU PDE simulation driven by any live
// Motolii input layer (Swiss typography, p5.js, CSS Grid, video) via NEEDS_FEEDBACK.
// Feeds moving input silhouettes as chemical B catalyst so coral/Turing patterns
// bloom organically out of crisp geometry, ready to chain into ShaderLab Lumen Print!
// --track@feed:Feed Rate,0.015,0.075,0.037,0.001
// --track@kill:Kill Rate,0.045,0.072,0.060,0.001
// --track@steps:Substeps,1,12,8,1
// --track@mix_src:Source Lock,0,1,0.0,0.01
import * as THREE from 'three/webgpu';
import {
  clamp,
  float,
  max,
  mix,
  smoothstep,
  texture,
  uniform,
  uv,
  vec2,
  vec3,
  vec4,
} from 'three/tsl';

export const TITLE = 'TSL Gray-Scott Reaction-Diffusion';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;
let rtA = null;
let rtB = null;
let ping = 0;
let initialized = false;

const uFeed = uniform(0.037);
const uKill = uniform(0.060);
const uMixSrc = uniform(0.0);
const uInject = uniform(0.35);
const uReset = uniform(0.0);
const uTexel = uniform(new THREE.Vector2(1 / 256, 1 / 256));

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

  const q = uv();
  const pUv = vec2(q.x, float(1.0).sub(q.y));
  const dx = vec2(uTexel.x, 0.0);
  const dy = vec2(0.0, uTexel.y);

  // Classic 9-point isotropic Laplacian for Gray-Scott reaction-diffusion PDE
  const c = texture(stateTex, q);
  const n = texture(stateTex, clamp(q.add(dy), vec2(0.002), vec2(0.998)));
  const s = texture(stateTex, clamp(q.sub(dy), vec2(0.002), vec2(0.998)));
  const e = texture(stateTex, clamp(q.add(dx), vec2(0.002), vec2(0.998)));
  const w = texture(stateTex, clamp(q.sub(dx), vec2(0.002), vec2(0.998)));
  const ne = texture(stateTex, clamp(q.add(dx).add(dy), vec2(0.002), vec2(0.998)));
  const nw = texture(stateTex, clamp(q.sub(dx).add(dy), vec2(0.002), vec2(0.998)));
  const se = texture(stateTex, clamp(q.add(dx).sub(dy), vec2(0.002), vec2(0.998)));
  const sw = texture(stateTex, clamp(q.sub(dx).sub(dy), vec2(0.002), vec2(0.998)));

  const lap = n.add(s).add(e).add(w).mul(0.20)
    .add(ne.add(nw).add(se).add(sw).mul(0.05))
    .sub(c);

  // Source layer darkness/ink mask (works on Swiss white-paper posters with black/vermilion ink!)
  const src = texture(inTex, pUv);
  const srcLuma = src.r.mul(0.3).add(src.g.mul(0.59)).add(src.b.mul(0.11));
  const inkMask = clamp(float(1.0).sub(srcLuma), 0.0, 1.0);

  // Reset state: A=1, B=seed on ink silhouette
  const a0 = mix(c.r, float(1.0), uReset);
  const b0 = mix(c.g, inkMask.mul(0.85), uReset);

  // Diffusion rates Da = 1.0, Db = 0.5, dt = 1.0
  const abb = a0.mul(b0).mul(b0);
  // Subtle spatial modulation of feed/kill from input ink so Turing coral hugs the typography
  const fLocal = uFeed.add(inkMask.mul(0.012));
  const kLocal = uKill.sub(inkMask.mul(0.003));
  let aNext = a0.add(lap.r.mul(1.0).sub(abb).add(fLocal.mul(float(1.0).sub(a0))));
  let bNext = b0.add(lap.g.mul(0.5).add(abb).sub(kLocal.add(fLocal).mul(b0)));

  // Gentle live catalyst injection from the input poster's dark ink strokes
  bNext = max(bNext, inkMask.mul(uInject));

  aNext = clamp(aNext, 0.0, 1.0);
  bNext = clamp(bNext, 0.0, 1.0);
  mat.colorNode = vec4(aNext, bNext, 0.0, 1.0);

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

  const q = uv();
  const pUv = vec2(q.x, float(1.0).sub(q.y));
  const st = texture(stateTex, q);
  const src = texture(inTex, pUv);

  // Crisp Swiss botanical/Turing high-contrast paper-and-ink render of chemical B
  const turing = smoothstep(0.14, 0.34, st.g);
  const rim = smoothstep(0.10, 0.20, st.g).sub(smoothstep(0.24, 0.36, st.g));

  const paper = vec3(0.955, 0.94, 0.905);
  const ink = vec3(0.055, 0.052, 0.068);
  const accent = vec3(0.84, 0.24, 0.14);
  const rdCol = mix(paper, ink, turing).add(accent.mul(clamp(rim, 0.0, 1.0).mul(0.28)));

  // Blend smoothly back toward crisp Swiss poster typography when mix_src animates 0->1
  const outCol = mix(rdCol, src.rgb, uMixSrc);
  mat.colorNode = clamp(outCol, vec3(0.0), vec3(1.0));

  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  sc.add(quad);
  return sc;
}

function ensureTargets(w, h) {
  const sw = Math.max(128, Math.min(360, Math.round(w * 0.6)));
  const sh = Math.max(128, Math.min(450, Math.round(h * 0.6)));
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
  renderer.outputColorSpace = THREE.LinearSRGBColorSpace;
  renderer.toneMapping = THREE.NoToneMapping;
  renderer.setPixelRatio(1);
  renderer.setSize(ctx.width || 512, ctx.height || 512, false);
  await renderer.init();
  cam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
}

export async function render(ctx) {
  const w = ctx.width || 512;
  const h = ctx.height || 512;
  if (w !== lastW || h !== lastH) {
    lastW = w;
    lastH = h;
    renderer.setSize(w, h, false);
  }
  ensureTargets(w, h);

  if (!ctx.inputTexture) {
    renderer.setRenderTarget(null);
    renderer.clear(true, false, false);
    return;
  }

  const p = ctx.params || {};
  uFeed.value = Number(p.feed ?? 0.037);
  uKill.value = Number(p.kill ?? 0.060);
  uMixSrc.value = Number(p.mix_src ?? 0.0);
  const steps = Math.max(1, Math.min(16, Math.round(Number(p.steps ?? 8))));

  const needReset = !initialized || Boolean(ctx.feedbackReset);
  initialized = true;

  for (let s = 0; s < steps; s++) {
    const srcRt = ping === 0 ? rtA : rtB;
    const dstRt = ping === 0 ? rtB : rtA;
    uReset.value = (needReset && s === 0) ? 1.0 : 0.0;
    // Inject live source silhouette only on step 0 of each frame so PDE stays crisp
    uInject.value = (s === 0) ? 0.30 : 0.0;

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
