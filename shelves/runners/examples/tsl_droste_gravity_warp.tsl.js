// TSL Escher-Droste Gravity Wormhole + Dali Melting Pixel Drips (NEEDS_INPUT + NEEDS_SCENE + NEEDS_FEEDBACK)
// Every live Jolt Physics rigid body rips open a logarithmic complex Escher-Droste spiral portal
// that twists nearby reality into infinite recursive mini-copies while causal GPU feedback melts
// high-luminance pixels downward like Salvador Dali oil paint / pixel-sorting waterfalls!
// --track@swirl:Wormhole Twist,0,6,2.85,0.05
// --track@melt:Dali Melt Drip,0,1,0.72,0.02
// --track@droste:Droste Zoom,0,2.5,1.15,0.05
// --track@chroma:Acid Chroma,0,0.05,0.014,0.001
import * as THREE from 'three/webgpu';
import {
  Fn,
  atan,
  clamp,
  cos,
  dot,
  exp,
  float,
  fract,
  length,
  log,
  max,
  mix,
  sin,
  smoothstep,
  texture,
  uniform,
  uv,
  vec2,
  vec3,
} from 'three/tsl';

export const TITLE = 'TSL Escher-Droste Wormhole + Dali Pixel Melt';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_SCENE = true;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;

const MAX_WELLS = 6;

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;
let rtA = null;
let rtB = null;
let ping = 0;
let initialized = false;

const uTime = uniform(0.0);
const uAspect = uniform(16 / 9);
const uSwirl = uniform(2.85);
const uMelt = uniform(0.72);
const uDroste = uniform(1.15);
const uChroma = uniform(0.014);
const uReset = uniform(0.0);
const uWellCount = uniform(0);

// Up to 6 Jolt gravitational wormholes: (uvX, uvY, radius, strength)
const uWells = Array.from({ length: MAX_WELLS }, () => uniform(new THREE.Vector4(0.5, 0.5, 0.0, 0.0)));

let simScenes = new WeakMap();
let outSceneA = null;
let outSceneB = null;

function ensureTargets(w, h) {
  if (rtA && lastW === w && lastH === h) return;
  if (rtA) rtA.dispose();
  if (rtB) rtB.dispose();
  if (renderer) renderer.setSize(w, h, false);
  const opts = {
    type: THREE.HalfFloatType,
    minFilter: THREE.LinearFilter,
    magFilter: THREE.LinearFilter,
    depthBuffer: false,
    stencilBuffer: false,
  };
  rtA = new THREE.RenderTarget(w, h, opts);
  rtB = new THREE.RenderTarget(w, h, opts);
  simScenes = new WeakMap();
  outSceneA = buildOutScene(rtA.texture);
  outSceneB = buildOutScene(rtB.texture);
  lastW = w;
  lastH = h;
  ping = 0;
  initialized = false;
}

function buildOutScene(rtTex) {
  const sc = new THREE.Scene();
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;
  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const col = texture(rtTex, pUv).rgb;
  mat.colorNode = clamp(col, vec3(0.0), vec3(1.0));
  const q = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  q.frustumCulled = false;
  sc.add(q);
  return sc;
}

function buildSimScene(inGpu, prevTex) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;

  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  const evalSim = Fn(() => {
    // Unified top-left WebGPU texture coordinates for BOTH inputTex and ping-pong RenderTargets
    const pUv = vec2(uv().x, float(1.0).sub(uv().y)).toVar();
    const warped = pUv.toVar();
    const totalPull = float(0.0).toVar();

    // 1. Accumulate Escher-Droste logarithmic spiral warp from every Jolt physics body!
    for (let i = 0; i < MAX_WELLS; i++) {
      const w = uWells[i];
      const center = vec2(w.x, w.y);
      const rad = max(float(0.001), w.z);
      const str = w.w;

      const d = warped.sub(center);
      const dAsp = vec2(d.x.mul(uAspect), d.y);
      const r = max(float(0.002), length(dAsp));
      const inf = float(1.0).sub(smoothstep(rad.mul(0.15), rad.mul(2.15), r)).mul(str);

      const theta = atan(dAsp.y, dAsp.x);
      const logR = log(r.div(rad));
      const spiralLogR = fract(logR.mul(0.55).add(uTime.mul(0.45))).mul(uDroste).sub(uDroste.mul(0.5));
      const twistedAng = theta.add(inf.mul(uSwirl)).add(logR.mul(inf.mul(1.35)));
      const newR = mix(r, exp(spiralLogR).mul(rad.mul(1.1)), clamp(inf.mul(0.75), 0.0, 0.85));
      const drosteOffset = vec2(cos(twistedAng).mul(newR).div(uAspect), sin(twistedAng).mul(newR));
      warped.assign(mix(warped, center.add(drosteOffset), clamp(inf, 0.0, 0.92)));
      totalPull.assign(max(totalPull, inf));
    }

    const sampleUv = clamp(warped, vec2(0.002), vec2(0.998)).toVar();
    const chromaOff = vec2(uChroma.mul(totalPull.add(0.12)), uChroma.mul(totalPull.mul(0.6))).toVar();

    const sR = texture(inTex, clamp(sampleUv.add(chromaOff), vec2(0.001), vec2(0.999))).toVar();
    const sG = texture(inTex, sampleUv).toVar();
    const sB = texture(inTex, clamp(sampleUv.sub(chromaOff), vec2(0.001), vec2(0.999))).toVar();
    const srcCol = vec3(sR.r, sG.g, sB.b).toVar();

    // 2. Dali Melting Pixel-Sort Gravity Drip from previous causal GPU frame!
    // In top-left UV space, sampling smaller Y (above) makes pixels ooze DOWNWARD!
    const prevHere = texture(prevTex, pUv).toVar();
    const lumaHere = dot(prevHere.rgb, vec3(0.299, 0.587, 0.114));
    const waveX = sin(pUv.x.mul(36.0).add(uTime.mul(4.5))).mul(0.0018);
    const dripDy = float(0.0035).add(lumaHere.mul(0.011)).add(totalPull.mul(0.016));
    const dripUv = clamp(vec2(pUv.x.add(waveX), pUv.y.sub(dripDy)), vec2(0.001), vec2(0.999));
    const prevDrip = texture(prevTex, dripUv).toVar();
    const meltTrail = vec3(prevDrip.r.mul(0.985), prevDrip.g.mul(0.972), prevDrip.b.mul(0.992));

    const meltMask = clamp(uMelt.mul(float(0.38).add(totalPull.mul(0.55))), 0.0, 0.88);
    const blended = mix(srcCol, mix(srcCol, meltTrail, meltMask), float(1.0).sub(uReset));

    const rim = smoothstep(0.32, 0.62, totalPull).mul(float(1.0).sub(smoothstep(0.62, 0.92, totalPull)));
    const haloCol = vec3(
      sin(uTime.mul(5.0)).mul(0.5).add(0.5),
      cos(uTime.mul(3.7)).mul(0.5).add(0.5),
      float(1.0),
    );
    return clamp(blended.add(haloCol.mul(rim.mul(0.55))), vec3(0.0), vec3(1.0));
  });

  mat.colorNode = evalSim();
  const q = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  q.frustumCulled = false;
  sc.add(q);
  return sc;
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
  ensureTargets(w, h);
  if (!ctx.inputTexture) return;

  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uAspect.value = w / Math.max(1, h);
  uSwirl.value = Number(p.swirl ?? 2.85);
  uMelt.value = Number(p.melt ?? 0.72);
  uDroste.value = Number(p.droste ?? 1.15);
  uChroma.value = Number(p.chroma ?? 0.014);

  const resetNow = !initialized || Boolean(ctx.feedbackReset) || ctx.frame === 0;
  uReset.value = resetNow ? 1.0 : 0.0;
  initialized = true;

  // Map Jolt Physics scene bodies to wormhole centers in bottom-left UV space!
  const bodies = (ctx.scene && Array.isArray(ctx.scene.bodies)) ? ctx.scene.bodies : [];
  let count = 0;
  for (let i = 0; i < bodies.length && count < MAX_WELLS; i++) {
    const b = bodies[i];
    if (!b || b.mass <= 0) continue;
    // Map Jolt Physics scene bodies to wormhole centers in unified top-left UV space!
    const uvx = clampVal(b.x / 3.22 + 0.5, 0.02, 0.98);
    const uvy = clampVal(0.5 - b.y / 1.81125, 0.02, 0.98);
    const spd = Math.hypot(b.vx || 0, b.vy || 0);
    const imp = Math.min(1.5, (b.impact || 0) * 0.12);
    const rad = Math.max(0.11, Math.min(0.26, (b.hx || 0.18) * 0.75 + imp * 0.05));
    const str = Math.min(1.35, 0.78 + spd * 0.12 + imp * 0.35);
    uWells[count].value.set(uvx, uvy, rad, str);
    count++;
  }
  for (let i = count; i < MAX_WELLS; i++) {
    uWells[i].value.set(0.5, 0.5, 0.001, 0.0);
  }
  uWellCount.value = count;

  const srcRt = ping === 0 ? rtA : rtB;
  const dstRt = ping === 0 ? rtB : rtA;
  let pair = simScenes.get(ctx.inputTexture);
  if (!pair) {
    pair = {
      a: buildSimScene(ctx.inputTexture, rtA.texture),
      b: buildSimScene(ctx.inputTexture, rtB.texture),
    };
    simScenes.set(ctx.inputTexture, pair);
  }
  const simScene = ping === 0 ? pair.a : pair.b;
  renderer.setRenderTarget(dstRt);
  renderer.render(simScene, cam);

  renderer.setRenderTarget(null);
  renderer.render(ping === 0 ? outSceneB : outSceneA, cam);
  ping = 1 - ping;
}

function clampVal(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v));
}
