// TSL Viral TouchDesigner CRT + Bayer Ordered Dither + 45-deg Halftone Post-Processor
// Combines the signature Instagram/X TouchDesigner surveillance aesthetic natively on Dawn WebGPU:
//   - Barrel CRT lens curvature + corner bezel mask
//   - Radial RGB chromatic aberration split
//   - 45-degree rotated halftone dot screen blended with 4x4 Bayer ordered dithering
//   - Horizontal phosphor aperture-grille scanlines + subtle analog flicker & vignette
// --track@curve:CRT Curve,0,0.45,0.16,0.01
// --track@chroma:RGB Split,0,0.02,0.0055,0.0005
// --track@dither:Bayer Dither,0,1,0.42,0.02
// --track@halftone:Halftone Mix,0,1,0.38,0.02
// --track@scan:Scanlines,0,1,0.45,0.02
import * as THREE from 'three/webgpu';
import {
  abs,
  clamp,
  cos,
  dot,
  float,
  floor,
  fract,
  length,
  max,
  mix,
  mod,
  pow,
  sin,
  smoothstep,
  step,
  texture,
  uniform,
  uv,
  vec2,
  vec3,
} from 'three/tsl';

export const TITLE = 'TSL CRT + Bayer Dither + Halftone (TouchDesigner Style)';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;
const scenes = new WeakMap();

const uTime = uniform(0.0);
const uCurve = uniform(0.16);
const uChroma = uniform(0.0055);
const uDither = uniform(0.42);
const uHalftone = uniform(0.38);
const uScan = uniform(0.45);
const uRes = uniform(new THREE.Vector2(1920, 1080));

// Analytical 4x4 Bayer ordered dither threshold in [0, 1] using pure bitwise-free mod arithmetic
function bayer4x4(px) {
  const x = mod(floor(px.x), 4.0);
  const y = mod(floor(px.y), 4.0);
  // Recursively construct 2x2 bit planes (exact standard Bayer M4 / 16)
  const x0 = mod(x, 2.0);
  const y0 = mod(y, 2.0);
  const x1 = floor(x.mul(0.5));
  const y1 = floor(y.mul(0.5));
  const xor0 = abs(x0.sub(y0));
  const xor1 = abs(x1.sub(y1));
  // M4 = 4*(2*xor0 + y0) + (2*xor1 + y1) -> divide by 16
  const b0 = xor0.mul(2.0).add(y0);
  const b1 = xor1.mul(2.0).add(y1);
  return b0.mul(4.0).add(b1).add(0.5).div(16.0);
}

function buildCrtScene(inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  // Unified top-left texture UV
  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const centered = pUv.sub(vec2(0.5));
  const r2 = dot(centered, centered);

  // 1. Barrel CRT glass distortion: uv' = 0.5 + c * (1 + k * r^2)
  const distUv = centered.mul(float(1.0).add(r2.mul(uCurve))).add(vec2(0.5));

  // Crisp CRT bezel edge mask
  const inBounds = step(0.0, distUv.x)
    .mul(step(distUv.x, 1.0))
    .mul(step(0.0, distUv.y))
    .mul(step(distUv.y, 1.0));

  // 2. Radial RGB Chromatic Aberration (stronger toward glass corners!)
  const caShift = centered.mul(uChroma.mul(float(1.0).add(r2.mul(2.4))));
  const uvR = clamp(distUv.add(caShift), vec2(0.001), vec2(0.999));
  const uvG = clamp(distUv, vec2(0.001), vec2(0.999));
  const uvB = clamp(distUv.sub(caShift), vec2(0.001), vec2(0.999));

  // Explicit sRGB->linear decode on ExternalTexture
  const toLin = (c) => pow(max(c, vec3(0.0001)), vec3(2.2));
  const rawR = toLin(texture(inTex, uvR).rgb).r;
  const rawG = toLin(texture(inTex, uvG).rgb).g;
  const rawB = toLin(texture(inTex, uvB).rgb).b;
  const baseCol = vec3(rawR, rawG, rawB);
  const luma = dot(baseCol, vec3(0.2126, 0.7152, 0.0722));

  // 3. 45-degree Rotated Halftone Dot Screen (viral TouchDesigner / comic-print look)
  const pxPos = distUv.mul(uRes);
  const cell = float(6.5);
  const c45 = float(0.70710678);
  const rotPos = vec2(
    pxPos.x.mul(c45).sub(pxPos.y.mul(c45)),
    pxPos.x.mul(c45).add(pxPos.y.mul(c45)),
  ).div(cell);
  const localCell = fract(rotPos).sub(vec2(0.5));
  const dotDist = length(localCell);
  const dotRadius = pow(clamp(luma, 0.0, 1.0), 0.55).mul(0.56);
  const htMask = smoothstep(dotRadius.add(0.08), dotRadius.sub(0.06), dotDist);
  // Preserve vivid neon hue while punching crisp halftone dots
  const htCol = baseCol.mul(float(0.32).add(htMask.mul(0.95)));

  // 4. 4x4 Bayer Ordered Dithering (retro 1-bit / 4-level surveillance monitor quantization)
  const bThresh = bayer4x4(pxPos.div(2.5));
  const levels = float(4.0);
  const dithered = floor(clamp(baseCol, vec3(0.0), vec3(1.0)).mul(levels).add(bThresh)).div(levels);

  let col = mix(baseCol, htCol, uHalftone);
  col = mix(col, dithered, uDither);

  // 5. CRT Horizontal Phosphor Scanlines + Aperture Grille micro-stripes + subtle analog hum
  const scanWave = sin(pxPos.y.mul(1.55)).mul(0.5).add(0.5);
  const grille = sin(pxPos.x.mul(2.1)).mul(0.08).add(0.92);
  const hum = sin(distUv.y.mul(14.0).sub(uTime.mul(7.0))).mul(0.045).add(0.98);
  const scanFactor = mix(float(1.0), scanWave.mul(0.55).add(0.45), uScan);
  col = col.mul(scanFactor).mul(grille).mul(hum);

  // Phosphor bloom boost on hot highlights + dark CRT corner vignette
  const vig = clamp(float(1.0).sub(r2.mul(1.15)), 0.15, 1.0);
  col = col.mul(vig).mul(1.15);

  // Subtle green-cyan phosphor bezel glow
  const finalCol = col.mul(inBounds);
  mat.colorNode = clamp(finalCol, vec3(0.0), vec3(1.0));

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
    uRes.value.set(w, h);
    renderer.setSize(w, h, false);
  }
  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uCurve.value = Number(p.curve ?? 0.16);
  uChroma.value = Number(p.chroma ?? 0.0055);
  uDither.value = Number(p.dither ?? 0.42);
  uHalftone.value = Number(p.halftone ?? 0.38);
  uScan.value = Number(p.scan ?? 0.45);

  if (!ctx.inputTexture) {
    renderer.clear(true, false, false);
    return;
  }
  let sc = scenes.get(ctx.inputTexture);
  if (!sc) {
    sc = buildCrtScene(ctx.inputTexture);
    scenes.set(ctx.inputTexture, sc);
  }
  renderer.render(sc, cam);
}
