// TSL Swiss Risograph / Silkscreen Print: zero-copy WebGPU 4-plate spot-ink halftone
// with authentic angled rosette screens, subtle plate misregistration, and archival paper grain.
// Supports both bright-paper subtractive CMYK (invert_dark=0) and dark-source ink transfer
// onto warm cotton stock (invert_dark=1) for chaining after Gray-Scott, Slit-Scan, or GI!
// --track@lpi:Screen Density,40,220,120,2
// --track@misreg:Plate Shift,0,0.012,0.0032,0.0002
// --track@grain:Paper Grain,0,0.25,0.06,0.005
// --track@invert_dark:Ink on Paper Mode,0,1,0,1
// --track@mix_amt:Print Mix,0,1,0.92,0.02
import * as THREE from 'three/webgpu';
import {
  clamp,
  dot,
  float,
  fract,
  length,
  max,
  mix,
  pow,
  sin,
  smoothstep,
  texture,
  uniform,
  uv,
  vec2,
  vec3,
} from 'three/tsl';

export const TITLE = 'TSL Swiss Risograph Halftone Print';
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
const uAspect = uniform(16 / 9);
const uLpi = uniform(120.0);
const uMisreg = uniform(0.0032);
const uGrain = uniform(0.06);
const uInvertDark = uniform(0.0);
const uMix = uniform(0.92);

function buildScene(inGpu) {
  const scene = new THREE.Scene();
  const inputTex = new THREE.ExternalTexture(inGpu);
  inputTex.colorSpace = THREE.SRGBColorSpace;
  const vUv = vec2(uv().x, float(1.0).sub(uv().y));

  // Subtle Swiss silkscreen plate misregistration offsets
  const offC = vec2(uMisreg.mul(-0.9), uMisreg.mul(0.45));
  const offM = vec2(uMisreg.mul(0.85), uMisreg.mul(-0.55));
  const offY = vec2(uMisreg.mul(0.35), uMisreg.mul(0.85));

  const src0 = texture(inputTex, vUv);
  const srcC = texture(inputTex, clamp(vUv.add(offC), vec2(0.001), vec2(0.999)));
  const srcM = texture(inputTex, clamp(vUv.add(offM), vec2(0.001), vec2(0.999)));
  const srcY = texture(inputTex, clamp(vUv.add(offY), vec2(0.001), vec2(0.999)));

  // Mode 0 (bright poster -> CMYK): ink density = 1 - channel
  // Mode 1 (dark shader/PDE/GI -> Swiss Riso print on paper): luminous color becomes rich spot ink!
  const cVal = mix(
    float(1.0).sub(srcC.r),
    smoothstep(0.05, 0.90, srcC.b.mul(0.80).add(srcC.g.mul(0.45))),
    uInvertDark,
  );
  const mVal = mix(
    float(1.0).sub(srcM.g),
    smoothstep(0.06, 0.88, srcM.r.mul(0.90).add(srcM.b.mul(0.35))),
    uInvertDark,
  );
  const yVal = mix(
    float(1.0).sub(srcY.b),
    smoothstep(0.08, 0.90, srcY.r.mul(0.55).add(srcY.g.mul(0.70))),
    uInvertDark,
  );
  const luma0 = dot(src0.rgb, vec3(0.299, 0.587, 0.114));
  const kDark = smoothstep(0.18, 0.96, float(1.0).sub(max(max(src0.r, src0.g), src0.b))).mul(0.88);
  const kEdge = smoothstep(0.42, 0.96, luma0).mul(0.46);
  const kPlate = mix(kDark, kEdge, uInvertDark);

  // Classic Swiss rosette halftone angles (15, 75, 0, 45 deg)
  const aspectUv = vec2(vUv.x.mul(uAspect), vUv.y);
  const halftoneDot = (angRad, density) => {
    const ca = float(Math.cos(angRad));
    const sa = float(Math.sin(angRad));
    const rot = vec2(
      aspectUv.x.mul(ca).sub(aspectUv.y.mul(sa)),
      aspectUv.x.mul(sa).add(aspectUv.y.mul(ca)),
    ).mul(uLpi);
    const cell = fract(rot).sub(0.5);
    const dist = length(cell);
    const rad = pow(max(float(0.0001), clamp(density, 0.0, 1.0)), 0.56).mul(0.68);
    return float(1.0).sub(smoothstep(max(float(0.0), rad.sub(0.07)), rad.add(0.07), dist));
  };

  const dotC = halftoneDot(0.2618, cVal.mul(0.96)); // 15 deg
  const dotM = halftoneDot(1.3090, mVal.mul(0.96)); // 75 deg
  const dotY = halftoneDot(0.0000, yVal.mul(0.92)); // 0 deg
  const dotK = halftoneDot(0.7854, kPlate);          // 45 deg

  // Archival warm Swiss cotton stock + deterministic paper fiber tooth
  const seed = dot(vUv.mul(vec2(1920.0, 1080.0)), vec2(12.9898, 78.233));
  const fiber = fract(sin(seed).mul(43758.5453)).sub(0.5);
  const paper = vec3(0.962, 0.944, 0.908).add(fiber.mul(uGrain));

  // Subtractive Swiss Risograph spot inks (Cobalt Blue, International Vermilion, Signal Gold, Carbon)
  const inkC = vec3(0.02, 0.34, 0.92);
  const inkM = vec3(0.94, 0.18, 0.16);
  const inkY = vec3(0.98, 0.74, 0.04);
  const inkK = vec3(0.06, 0.07, 0.10);

  let printed = paper;
  printed = mix(printed, printed.mul(mix(vec3(1.0), inkC, 0.88)), dotC.mul(0.86));
  printed = mix(printed, printed.mul(mix(vec3(1.0), inkM, 0.90)), dotM.mul(0.88));
  printed = mix(printed, printed.mul(mix(vec3(1.0), inkY, 0.84)), dotY.mul(0.78));
  printed = mix(printed, inkK, dotK.mul(0.72));

  // Subtle metallic specular sheen from Liquid Glass refractions
  const specLift = smoothstep(0.88, 1.0, luma0).mul(0.16);
  printed = clamp(printed.add(specLift), vec3(0.0), vec3(1.0));

  const outRgb = mix(src0.rgb, printed, uMix);
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.colorNode = clamp(outRgb, vec3(0.0), vec3(1.0));
  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  scene.add(quad);
  return scene;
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
  const { width, height, time, params, inputTexture } = ctx;
  if (!inputTexture || !renderer) return;
  if (lastW !== width || lastH !== height) {
    renderer.setSize(width, height, false);
    lastW = width;
    lastH = height;
  }

  uTime.value = time;
  uAspect.value = width / Math.max(1, height);
  uLpi.value = Number(params.lpi ?? 120.0);
  uMisreg.value = Number(params.misreg ?? 0.0032);
  uGrain.value = Number(params.grain ?? 0.06);
  uInvertDark.value = Number(params.invert_dark ?? 0.0);
  uMix.value = Number(params.mix_amt ?? 0.92);

  let scene = scenes.get(inputTexture);
  if (!scene) {
    scene = buildScene(inputTexture);
    scenes.set(inputTexture, scene);
  }
  renderer.setRenderTarget(null);
  renderer.render(scene, cam);
}
