// TSL Fluid Wake Feedback: zero-copy GPU ping-pong advection + ink wake emitter
// driven by any live input layer (kinetic typography, p5.js, 3D solids, video).
// --track@swirl:Vortex Swirl,0,3,1.35,0.02
// --track@decay:Trail Decay,0.75,0.992,0.955,0.002
// --track@push:Edge Push,0,3,1.45,0.05
// --track@ink:Ink Vivid,0,2.5,1.25,0.02
import * as THREE from 'three/webgpu';
import {
  abs,
  clamp,
  cos,
  dot,
  float,
  max,
  min,
  mix,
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

export const TITLE = 'TSL Fluid Wake Feedback';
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

// Cache compiled ping-pong materials per (inputTex, prevTex) pair so double-buffered
// IOSurface ping-pong hits zero shader recompilations after the first 2 frames!
const pairScenes = new Map();
let pairSeq = 0;
const texIds = new WeakMap();
function texId(t) {
  if (!t) return 0;
  let id = texIds.get(t);
  if (!id) {
    id = ++pairSeq;
    texIds.set(t, id);
  }
  return id;
}

const uTime = uniform(0.0);
const uSwirl = uniform(1.35);
const uDecay = uniform(0.955);
const uPush = uniform(1.45);
const uInk = uniform(1.25);
const uReset = uniform(0.0);
const uTexel = uniform(new THREE.Vector2(1 / 512, 1 / 512));

function buildFeedbackScene(inGpu, prevGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const prevTex = prevGpu ? new THREE.ExternalTexture(prevGpu) : null;
  if (prevTex) prevTex.colorSpace = THREE.SRGBColorSpace;

  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const src = texture(inTex, pUv);

  // Use luminance * alpha so both alpha-cutout layers and black-background video/shaders emit wakes.
  const lumaOf = (c) => max(c.r, max(c.g, c.b)).mul(c.a);
  const srcMask = lumaOf(src);
  const sR = lumaOf(texture(inTex, clamp(pUv.add(vec2(uTexel.x.mul(2.5), 0.0)), vec2(0.002), vec2(0.998))));
  const sL = lumaOf(texture(inTex, clamp(pUv.sub(vec2(uTexel.x.mul(2.5), 0.0)), vec2(0.002), vec2(0.998))));
  const sU = lumaOf(texture(inTex, clamp(pUv.add(vec2(0.0, uTexel.y.mul(2.5))), vec2(0.002), vec2(0.998))));
  const sD = lumaOf(texture(inTex, clamp(pUv.sub(vec2(0.0, uTexel.y.mul(2.5))), vec2(0.002), vec2(0.998))));
  const grad = vec2(sR.sub(sL), sU.sub(sD));
  const edge = clamp(abs(grad.x).add(abs(grad.y)).mul(2.2), 0.0, 1.0);

  let wakeCol = vec3(0.0);
  if (prevTex) {
    // Divergence-free curl-like swirl field + input-edge pressure push for real fluid advection
    const p = pUv.sub(vec2(0.5)).mul(5.2);
    const curlX = sin(p.y.mul(1.8).add(uTime.mul(2.1))).add(cos(p.x.mul(2.3).sub(uTime.mul(1.7))).mul(0.65));
    const curlY = cos(p.x.mul(1.9).sub(uTime.mul(2.0))).sub(sin(p.y.mul(2.4).add(uTime.mul(1.5))).mul(0.65));
    const vel = vec2(curlX, curlY).mul(uSwirl.mul(0.0042))
      .add(grad.mul(uPush.mul(0.014)))
      .add(vec2(0.0, -0.0018)); // gentle upward thermal buoyancy

    const advUv = clamp(pUv.sub(vel), vec2(0.002), vec2(0.998));
    // 5-tap mild viscous diffusion with explicit sRGB->linear decode (ExternalTexture
    // on bgra8unorm IOSurface reads raw sRGB bytes, so decode before multiplying decay!).
    const srgbPrev = (u) => pow(max(texture(prevTex, u).rgb, vec3(0.0001)), vec3(2.2));
    const prevC = srgbPrev(advUv);
    const prevR = srgbPrev(clamp(advUv.add(vec2(uTexel.x.mul(1.5), 0.0)), vec2(0.002), vec2(0.998)));
    const prevL = srgbPrev(clamp(advUv.sub(vec2(uTexel.x.mul(1.5), 0.0)), vec2(0.002), vec2(0.998)));
    const prevU = srgbPrev(clamp(advUv.add(vec2(0.0, uTexel.y.mul(1.5))), vec2(0.002), vec2(0.998)));
    const prevD = srgbPrev(clamp(advUv.sub(vec2(0.0, uTexel.y.mul(1.5))), vec2(0.002), vec2(0.998)));
    const blurred = prevC.mul(0.60).add(prevR.add(prevL).add(prevU).add(prevD).mul(0.10));

    // Pure linear exponential decay preserves exact RGB chroma/hue across 60fps feedback
    // (never apply per-channel Reinhard inside feedback, which pulls all channels to a grey fixed point!).
    wakeCol = blurred.mul(uDecay).mul(float(1.0).sub(uReset));
  }

  // Iridescent ink injection strictly along the moving layer's outline & interior
  const huePhase = pUv.x.mul(4.5).add(pUv.y.mul(3.5)).sub(uTime.mul(2.4));
  const dyeA = vec3(0.02, 0.88, 1.0);
  const dyeB = vec3(1.0, 0.12, 0.52);
  const dyeC = vec3(1.0, 0.68, 0.04);
  const t1 = sin(huePhase).mul(0.5).add(0.5);
  const t2 = cos(huePhase.mul(0.7).add(1.2)).mul(0.5).add(0.5);
  const dye = mix(mix(dyeA, dyeB, t1), dyeC, t2.mul(0.45));

  // Decode input RGB to linear too so injected ink retains rich saturation!
  const srcLin = pow(max(src.rgb, vec3(0.0001)), vec3(2.2));
  const edgeInject = mix(srcLin, dye, 0.35).mul(edge).mul(uInk).mul(0.85);
  const bodyInject = srcLin.mul(srcMask).mul(0.18);
  const fluidField = min(wakeCol.add(edgeInject).add(bodyInject), vec3(1.0));

  // Crisp bright core of the live input object sits cleanly over its glowing fluid wake.
  const outRgb = mix(fluidField, srcLin.mul(1.05).add(dye.mul(0.12)), smoothstep(0.35, 0.92, srcMask).mul(0.92));

  mat.colorNode = clamp(outRgb, vec3(0.0), vec3(1.0));
  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  sc.add(quad);
  return sc;
}

export async function setup(ctx) {
  renderer = new THREE.WebGPURenderer({
    canvas: ctx.canvas,
    antialias: false,
    alpha: false,
  });
  renderer.setPixelRatio(1);
  renderer.setSize(ctx.width || 512, ctx.height || 512, false);
  renderer.setClearColor(0x04060c, 1);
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
    uTexel.value.set(1 / Math.max(1, w), 1 / Math.max(1, h));
    pairScenes.clear();
  }
  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uSwirl.value = Number(p.swirl ?? 1.35);
  uDecay.value = Number(p.decay ?? 0.955);
  uPush.value = Number(p.push ?? 1.45);
  uInk.value = Number(p.ink ?? 1.25);
  uReset.value = ctx.feedbackReset ? 1.0 : 0.0;

  if (!ctx.inputTexture) {
    renderer.clear(true, false, false);
    return;
  }
  const key = texId(ctx.inputTexture) + ':' + texId(ctx.prevTexture);
  let sc = pairScenes.get(key);
  if (!sc) {
    if (pairScenes.size >= 8) pairScenes.clear();
    sc = buildFeedbackScene(ctx.inputTexture, ctx.prevTexture);
    pairScenes.set(key, sc);
  }
  renderer.render(sc, cam);
}
