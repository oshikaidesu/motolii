// TSL Win95 Solitaire / Frozen-Dialog Cascade Causal Feedback (NEEDS_INPUT + NEEDS_FEEDBACK)
// Recreates the iconic 1995 Windows "dragging a frozen error dialog / Solitaire victory bounce"
// infinite stair-step trail on Dawn WebGPU: any non-desktop foreground pixel stamps permanently
// onto the causal GPU framebuffer, with optional retro scanline tear & subtle RGB phosphor drift!
// --track@hold:Trail Persistence,0.75,1.0,0.996,0.001
// --track@tear:VHS Glitch Tear,0,0.04,0.004,0.001
// --track@shift:Stamp RGB Split,0,0.015,0.0022,0.0002
// --track@key_tol:Teal Chroma Key,0,0.35,0.14,0.01
import * as THREE from 'three/webgpu';
import {
  abs,
  clamp,
  float,
  length,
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

export const TITLE = 'TSL Win95 Solitaire Error Cascade Feedback';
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

const uTime = uniform(0.0);
const uHold = uniform(0.996);
const uTear = uniform(0.004);
const uShift = uniform(0.0022);
const uKeyTol = uniform(0.14);
const uReset = uniform(0.0);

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
    minFilter: THREE.NearestFilter,
    magFilter: THREE.NearestFilter,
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
  mat.colorNode = clamp(texture(rtTex, pUv).rgb, vec3(0.0), vec3(1.0));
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

  // Unified top-left WebGPU UV for BOTH inputTex and ping-pong RenderTargets
  const pUv = vec2(uv().x, float(1.0).sub(uv().y));

  // Sample current frame (with subtle horizontal glitch tear only on rare scan bands)
  const bandNoise = sin(pUv.y.mul(42.0).add(uTime.mul(17.0)))
    .mul(sin(pUv.y.mul(11.0).sub(uTime.mul(23.0))));
  const tearGate = smoothstep(0.84, 0.98, abs(bandNoise));
  const dx = bandNoise.mul(tearGate).mul(uTear);

  const curUv = clamp(pUv.add(vec2(dx, 0.0)), vec2(0.001), vec2(0.999));
  const curSample = texture(inTex, curUv);
  const curRgb = curSample.rgb;

  // Classic Win95 Desktop Teal (#008080 = 0.0, 0.502, 0.502 in sRGB -> ~0.0, 0.216, 0.216 linear)
  // Treat BOTH transparent pixels (alpha < 0.5) AND classic Win95 teal desktop pixels as background,
  // so every moving dialog box / icon stamps a razor-sharp crisp cascade trail over the teal desktop!
  const tealLinear = vec3(0.0, 0.216, 0.216);
  const tealSrgb = vec3(0.0, 0.502, 0.502);
  const distTeal = max(
    float(0.0),
    minDist(length(curRgb.sub(tealLinear)), length(curRgb.sub(tealSrgb))),
  );
  const notTeal = smoothstep(uKeyTol.mul(0.7), uKeyTol.mul(1.3), distTeal);
  const isForeground = smoothstep(0.25, 0.75, curSample.a).mul(notTeal);

  // Sample previous causal framebuffer with micro RGB phosphor separation for retro CRT trail flavor
  const prevR = texture(prevTex, clamp(pUv.add(vec2(uShift, 0.0)), vec2(0.001), vec2(0.999))).r;
  const prevG = texture(prevTex, pUv).g;
  const prevB = texture(prevTex, clamp(pUv.sub(vec2(uShift, 0.0)), vec2(0.001), vec2(0.999))).b;
  const prevRgb = vec3(prevR, prevG, prevB);

  // Gently fade old trails toward the current desktop color ONLY by (1 - uHold) so fresh cascades pop
  const decayedPrev = mix(curRgb, prevRgb, uHold);

  // Authentic Solitaire cascade stamp: foreground pixels stamp cleanly ON TOP of persisted trails!
  const stamped = mix(decayedPrev, curRgb, isForeground);
  const outRgb = mix(stamped, curRgb, uReset);

  mat.colorNode = clamp(outRgb, vec3(0.0), vec3(1.0));
  const q = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  q.frustumCulled = false;
  sc.add(q);
  return sc;
}

function minDist(a, b) {
  return a.lessThan(b).select(a, b);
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
  uHold.value = Number(p.hold ?? 0.996);
  uTear.value = Number(p.tear ?? 0.004);
  uShift.value = Number(p.shift ?? 0.0022);
  uKeyTol.value = Number(p.key_tol ?? 0.14);

  const resetNow = !initialized || Boolean(ctx.feedbackReset) || ctx.frame === 0;
  uReset.value = resetNow ? 1.0 : 0.0;
  initialized = true;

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
