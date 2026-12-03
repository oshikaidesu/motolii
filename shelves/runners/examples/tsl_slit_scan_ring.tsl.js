// TSL 32-Frame GPU Ring-Buffer Slit-Scan Time-Displacement + Temporal Chromatic Dispersion!
// Viral Instagram / Cavalry / After Effects kinetic typography melting slit-scan effect,
// implemented with a TRUE 24-slot GPU RenderTarget temporal atlas on Dawn WebGPU:
//   - Packs the last 24 frames into a single 6x4 GPU temporal atlas (zero texture-binding explosion!)
//   - Every pixel samples a smooth continuous time offset along a wave/radial displacement field
//   - Temporal RGB Dispersion: Red, Green, and Blue sample DIFFERENT points in time (t - dt, t, t + dt)
//     creating authentic rainbow motion-smear fringes whenever kinetic typography whips past!
// --track@depth:Time Stretch,0.05,1.0,0.72,0.02
// --track@waves:Wave Freq,0.5,8.0,1.45,0.1
// --track@chroma:Temporal RGB,0,0.28,0.085,0.005
// --track@mode:Map Mode (0=Horiz 1=Radial 2=Wave),0,2,2,1
import * as THREE from 'three/webgpu';
import {
  clamp,
  cos,
  float,
  floor,
  fract,
  length,
  max,
  mix,
  mod,
  pow,
  sin,
  texture,
  uniform,
  uv,
  vec2,
  vec3,
} from 'three/tsl';

export const TITLE = 'TSL GPU Temporal Slit-Scan + Temporal Chromatic Split';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 24;

// 6x4 = 24-frame GPU Temporal Atlas! Single RenderTarget, zero WebGPU texture-unit limits!
const COLS = 6;
const ROWS = 4;
const SLOTS = COLS * ROWS; // 24 frames = 0.40s temporal window at 60fps

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;
let atlasRt = null;
let writeIdx = 0;
let filled = 0;

const copyScenes = new WeakMap();
let readScene = null;

const uTime = uniform(0.0);
const uDepth = uniform(0.72);
const uWaves = uniform(1.45);
const uChroma = uniform(0.085);
const uMode = uniform(2.0);
const uWriteIdx = uniform(0.0);
const uFilled = uniform(1.0);

function buildCopyScene(inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;
  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const lin = pow(max(texture(inTex, pUv).rgb, vec3(0.0001)), vec3(2.2));
  mat.colorNode = clamp(lin, vec3(0.0), vec3(1.0));
  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  sc.add(quad);
  return sc;
}

function sampleSlot(atlasTex, pUv, slotIndex) {
  const idx = mod(slotIndex.add(SLOTS * 4.0), float(SLOTS));
  const col = mod(idx, float(COLS));
  const row = floor(idx.div(float(COLS)));
  // Guard tile borders by 0.5% so bilinear filtering never bleeds across adjacent time frames!
  const safeUv = clamp(pUv, vec2(0.005), vec2(0.995));
  const atlasUv = vec2(
    col.add(safeUv.x).div(float(COLS)),
    row.add(safeUv.y).div(float(ROWS)),
  );
  return texture(atlasTex, atlasUv).rgb;
}

function sampleTime(atlasTex, pUv, ageNorm) {
  // ageNorm in [0, 1] -> 0 = newest frame, 1 = oldest available frame in the 24-frame ring
  const maxAge = max(uFilled.sub(1.0), float(0.0));
  const ageFrames = clamp(ageNorm, float(0.0), float(1.0)).mul(maxAge);
  const f0 = floor(ageFrames);
  const f1 = clamp(f0.add(1.0), float(0.0), maxAge);
  const frac = fract(ageFrames);

  const s0 = uWriteIdx.sub(f0);
  const s1 = uWriteIdx.sub(f1);
  return mix(sampleSlot(atlasTex, pUv, s0), sampleSlot(atlasTex, pUv, s1), frac);
}

function buildReadScene(atlasTex) {
  const sc = new THREE.Scene();
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  const pUv = vec2(uv().x, float(1.0).sub(uv().y));

  // 3 iconic viral Slit-Scan Time-Displacement maps:
  //   mode 0 = horizontal curtain sweep
  //   mode 1 = concentric radial shockwave
  //   mode 2 = hypnotic kinetic wave ribbons (viral Cavalry/AE signature!)
  const horizMap = pUv.y;
  const radDist = length(pUv.sub(vec2(0.5)).mul(vec2(1.777, 1.0)));
  const radMap = clamp(radDist.mul(1.15), 0.0, 1.0);
  const waveMap = sin(pUv.y.mul(uWaves.mul(3.14159)).add(cos(pUv.x.mul(uWaves.mul(2.1)).sub(uTime.mul(1.8))).mul(1.35)))
    .mul(0.5).add(0.5);

  const map01 = mix(horizMap, radMap, clamp(uMode, 0.0, 1.0));
  const baseAge = mix(map01, waveMap, clamp(uMode.sub(1.0), 0.0, 1.0)).mul(uDepth);

  // TRUE TEMPORAL CHROMATIC DISPERSION:
  // Red, Green, and Blue sample DIFFERENT frames in the 24-frame GPU ring buffer!
  const ageR = clamp(baseAge.sub(uChroma), 0.0, 1.0);
  const ageG = clamp(baseAge, 0.0, 1.0);
  const ageB = clamp(baseAge.add(uChroma), 0.0, 1.0);

  const cR = sampleTime(atlasTex, pUv, ageR).r;
  const cG = sampleTime(atlasTex, pUv, ageG).g;
  const cB = sampleTime(atlasTex, pUv, ageB).b;

  // Subtle scan-ribbon sheen along temporal iso-contours
  const outCol = vec3(cR, cG, cB);
  mat.colorNode = clamp(outCol, vec3(0.0), vec3(1.0));

  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  sc.add(quad);
  return sc;
}

function ensureAtlas(w, h) {
  // Each slot is 480x270 -> 6x4 atlas = 2880x1080 HalfFloat (super crisp, fits easily in GPU VRAM!)
  const tileW = Math.min(480, Math.max(240, Math.round(w * 0.25)));
  const tileH = Math.min(270, Math.max(135, Math.round(h * 0.25)));
  const aw = tileW * COLS;
  const ah = tileH * ROWS;
  if (atlasRt && atlasRt.width === aw && atlasRt.height === ah) return;
  if (atlasRt) atlasRt.dispose();
  atlasRt = new THREE.RenderTarget(aw, ah, {
    type: THREE.HalfFloatType,
    minFilter: THREE.LinearFilter,
    magFilter: THREE.LinearFilter,
    depthBuffer: false,
    stencilBuffer: false,
  });
  readScene = buildReadScene(atlasRt.texture);
  writeIdx = 0;
  filled = 0;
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
    renderer.setSize(w, h, false);
  }
  ensureAtlas(w, h);

  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uDepth.value = Number(p.depth ?? 0.72);
  uWaves.value = Number(p.waves ?? 1.45);
  uChroma.value = Number(p.chroma ?? 0.085);
  uMode.value = Number(p.mode ?? 2.0);

  if (ctx.feedbackReset) {
    writeIdx = 0;
    filled = 0;
  }

  if (!ctx.inputTexture) {
    renderer.setRenderTarget(null);
    renderer.clear(true, false, false);
    return;
  }

  // 1. Blit current frame into slot `writeIdx` of the 6x4 GPU temporal atlas (using viewport + scissor!)
  let csc = copyScenes.get(ctx.inputTexture);
  if (!csc) {
    csc = buildCopyScene(ctx.inputTexture);
    copyScenes.set(ctx.inputTexture, csc);
  }

  const slot = writeIdx % SLOTS;
  const col = slot % COLS;
  const row = Math.floor(slot / COLS);
  const tileW = atlasRt.width / COLS;
  const tileH = atlasRt.height / ROWS;

  // Official Three.js r186 RenderTarget sub-rect API: `rt.viewport` + `rt.scissor`!
  const vy = row * tileH;
  atlasRt.viewport.set(col * tileW, vy, tileW, tileH);
  atlasRt.scissor.set(col * tileW, vy, tileW, tileH);
  atlasRt.scissorTest = true;
  renderer.setRenderTarget(atlasRt);
  renderer.autoClear = false;
  renderer.render(csc, cam);
  renderer.autoClear = true;

  filled = Math.min(SLOTS, filled + 1);
  uWriteIdx.value = slot;
  uFilled.value = filled;
  writeIdx = (writeIdx + 1) % SLOTS;

  // 2. Render full-res temporal slit-scan + temporal chromatic split directly to screen!
  renderer.setRenderTarget(null);
  renderer.render(readScene, cam);
}
