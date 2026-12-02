// TSL Reeded Architectural Glass: zero-copy WebGPU fluted/ribbed glass lens refraction
// with per-rib cylindrical normals, Fresnel ridge highlights, and 6-channel dispersion
// over any live layer (Swiss CSS Grid, typography, p5.js, 3D solids, video).
// --track@ribs:Rib Count,4,48,18,1
// --track@refract:Refraction,0,0.18,0.068,0.002
// --track@disp:Dispersion,0,0.05,0.015,0.001
// --track@band_x:Glass Center X,0,1,0.52,0.01
// --track@band_w:Glass Width,0.1,1.0,0.62,0.01
// --track@tilt:Rib Angle,-0.6,0.6,0.0,0.01
import * as THREE from 'three/webgpu';
import {
  abs,
  clamp,
  cos,
  float,
  fract,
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

export const TITLE = 'TSL Reeded Glass';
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
const uRibs = uniform(18.0);
const uRefract = uniform(0.068);
const uDisp = uniform(0.015);
const uBandX = uniform(0.52);
const uBandW = uniform(0.62);
const uTilt = uniform(0.0);

function buildGlassScene(inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const raw = texture(inTex, pUv);

  // Smoothly oscillating architectural glass slab mask (or full-frame when band_w >= 0.99)
  const c = pUv.sub(vec2(0.5));
  const cs = cos(uTilt);
  const sn = sin(uTilt);
  const rx = c.x.mul(cs).sub(c.y.mul(sn)).add(0.5);
  const ry = c.x.mul(sn).add(c.y.mul(cs)).add(0.5);

  const halfW = uBandW.mul(0.5);
  const distEdge = abs(rx.sub(uBandX)).sub(halfW);
  const slabMask = smoothstep(0.008, -0.006, distEdge);
  const slabRim = smoothstep(0.014, 0.0, abs(distEdge));

  // Cylindrical fluted/reeded rib coordinate in [-1, 1] per flute
  const ribCoord = rx.mul(uRibs);
  const flute = fract(ribCoord).mul(2.0).sub(1.0);
  // Real circular cylindrical lens profile: normal.x = flute, normal.z = sqrt(1 - flute^2)
  const nx = flute;
  const nz = pow(max0(float(1.0).sub(flute.mul(flute))), 0.5);
  // Steep magnification near the center of each rib, sharp optical fold near rib seams
  const lensShift = nx.mul(float(1.0).sub(nz.mul(0.35))).mul(uRefract);
  const microWave = sin(ry.mul(18.0).add(uTime.mul(2.094))).mul(0.0022);

  // Subtle vertical lens stretch + cylindrical horizontal refraction with chromatic dispersion
  const offR = vec2(lensShift.mul(float(1.0).add(uDisp.mul(16.0))), microWave);
  const offG = vec2(lensShift, microWave.mul(0.4));
  const offB = vec2(lensShift.mul(float(1.0).sub(uDisp.mul(16.0))), microWave.negate());

  // 3-tap frosted architectural glass micro-softening along each flute
  const sampleCh = (off, ch) => {
    const u0 = clamp(pUv.add(off), vec2(0.002), vec2(0.998));
    const u1 = clamp(pUv.add(off).add(vec2(0.0025, 0.0)), vec2(0.002), vec2(0.998));
    const u2 = clamp(pUv.add(off).sub(vec2(0.0025, 0.0)), vec2(0.002), vec2(0.998));
    const c0 = texture(inTex, u0);
    const c1 = texture(inTex, u1);
    const c2 = texture(inTex, u2);
    if (ch === 'r') return c0.r.mul(0.56).add(c1.r.mul(0.22)).add(c2.r.mul(0.22));
    if (ch === 'g') return c0.g.mul(0.56).add(c1.g.mul(0.22)).add(c2.g.mul(0.22));
    return c0.b.mul(0.56).add(c1.b.mul(0.22)).add(c2.b.mul(0.22));
  };

  const refracted = vec3(sampleCh(offR, 'r'), sampleCh(offG, 'g'), sampleCh(offB, 'b'));

  // Physical architectural glass lighting: crisp directional specular ridge + seam shadow + cool tint
  const fresnel = pow(abs(nx), 2.8);
  const ridgeSpec = pow(clamp(float(1.0).sub(abs(flute.sub(-0.32)).mul(3.4)), 0.0, 1.0), 3.0);
  const seamDark = pow(abs(nx), 5.0).mul(0.14);
  const glassTint = vec3(0.975, 0.992, 1.0);
  const glassCol = refracted
    .mul(glassTint)
    .mul(float(1.0).sub(seamDark))
    .add(vec3(0.95, 0.98, 1.0).mul(ridgeSpec.mul(0.16)))
    .add(vec3(0.88, 0.94, 1.0).mul(fresnel.mul(0.09)));

  // Sharp beveled physical edge of the floating glass panel + soft drop shadow behind it
  const shadowMask = smoothstep(0.045, 0.0, abs(rx.sub(uBandX.add(0.012))).sub(halfW)).mul(float(1.0).sub(slabMask));
  const shadowedRaw = raw.rgb.mul(float(1.0).sub(shadowMask.mul(0.16)));

  const composed = mix(shadowedRaw, glassCol, slabMask)
    .add(vec3(0.98, 0.99, 1.0).mul(slabRim.mul(0.22)));

  mat.colorNode = clamp(composed, vec3(0.0), vec3(1.0));
  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  quad.frustumCulled = false;
  sc.add(quad);
  return sc;
}

function max0(x) {
  return clamp(x, 0.0, 1.0);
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
  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uRibs.value = Number(p.ribs ?? 18.0);
  uRefract.value = Number(p.refract ?? 0.068);
  uDisp.value = Number(p.disp ?? 0.015);
  uBandX.value = Number(p.band_x ?? 0.52);
  uBandW.value = Number(p.band_w ?? 0.62);
  uTilt.value = Number(p.tilt ?? 0.0);

  if (!ctx.inputTexture) {
    renderer.clear(true, false, false);
    return;
  }
  let sc = scenes.get(ctx.inputTexture);
  if (!sc) {
    sc = buildGlassScene(ctx.inputTexture);
    scenes.set(ctx.inputTexture, sc);
  }
  renderer.render(sc, cam);
}
