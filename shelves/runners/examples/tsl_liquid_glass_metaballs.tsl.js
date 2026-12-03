// TSL Liquid Glass Metaballs (Viral Instagram/X Apple Liquid Glass + Three.js TSL SDF Aesthetic)
// Driven LIVE by Jolt Physics rigid bodies (`NEEDS_SCENE`) over any typography/graphic (`NEEDS_INPUT`)!
//   - Polynomial smooth-min (`smin`) fuses approaching Jolt bodies with organic liquid surface tension
//   - Analytical 3D dome surface normals produce realistic thick glass lens magnification
//   - 6-wavelength chromatic dispersion splits fast-moving typography into prismatic rainbow edges
//   - Studio Fresnel rim highlights, internal caustics, and soft ambient occlusion shadow under the glass
// --track@smooth:Liquid Merge,0.03,0.28,0.135,0.005
// --track@refract:Glass IOR Push,0.02,0.25,0.115,0.005
// --track@disp:Chromatic Split,0,0.08,0.028,0.001
// --track@gloss:Specular Gloss,0.2,3.0,1.65,0.05
import * as THREE from 'three/webgpu';
import {
  clamp,
  cos,
  dot,
  float,
  length,
  max,
  min,
  mix,
  normalize,
  pow,
  sin,
  smoothstep,
  sqrt,
  texture,
  uniform,
  uv,
  vec2,
  vec3,
} from 'three/tsl';

export const TITLE = 'TSL Liquid Glass Metaballs (Jolt SDF + Chromatic Dispersion)';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_SCENE = true;

const MAX_BLOBS = 10;

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;
const scenes = new WeakMap();

const uTime = uniform(0.0);
const uAspect = uniform(16 / 9);
const uSmooth = uniform(0.135);
const uRefract = uniform(0.115);
const uDisp = uniform(0.028);
const uGloss = uniform(1.65);

// Live Jolt bodies in top-left UV space: (u, v, radUv, impact)
const uBlobs = Array.from({ length: MAX_BLOBS }, () => uniform(new THREE.Vector4(-10, -10, 0, 0)));

// Inigo Quilez polynomial smooth minimum for organic liquid surface-tension fusion
function smin(a, b, k) {
  const h = max(k.sub(a.sub(b).abs()), float(0.0)).div(k);
  return min(a, b).sub(h.mul(h).mul(k).mul(0.25));
}

function evalMetaballSdf(pUv) {
  let d = float(10.0);
  for (let i = 0; i < MAX_BLOBS; i++) {
    const bl = uBlobs[i];
    const diff = vec2(pUv.x.sub(bl.x).mul(uAspect), pUv.y.sub(bl.y));
    const dist = length(diff);
    const rad = bl.z;
    // Impact pulse sends a micro-ripple wave across the liquid glass droplet
    const imp = min(bl.w, float(4.0));
    const ripple = sin(dist.mul(48.0).sub(uTime.mul(14.0))).mul(0.0045).mul(imp);
    const di = dist.sub(rad.add(ripple));
    // Inactive slots (rad == 0) stay at +10.0 so they never affect the SDF
    const safeDi = mix(float(10.0), di, smoothstep(0.001, 0.005, rad));
    d = i === 0 ? safeDi : smin(d, safeDi, uSmooth);
  }
  return d;
}

function buildLiquidGlassScene(inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const toLin = (c) => pow(max(c, vec3(0.0001)), vec3(2.2));
  const bgRaw = toLin(texture(inTex, pUv).rgb);

  // Evaluate SDF + finite-difference gradient for smooth 3D glass dome normal
  const eps = float(0.0032);
  const d0 = evalMetaballSdf(pUv);
  const dR = evalMetaballSdf(pUv.add(vec2(eps.div(uAspect), 0.0)));
  const dL = evalMetaballSdf(pUv.sub(vec2(eps.div(uAspect), 0.0)));
  const dD = evalMetaballSdf(pUv.add(vec2(0.0, eps)));
  const dU = evalMetaballSdf(pUv.sub(vec2(0.0, eps)));

  // Smooth spherical glass lens profile: flat magnifying apex at center (slope -> 0, ZERO center pinch!)
  // steep refracting bezel toward the droplet rim (slope -> 1.55) -> authentic Apple Liquid Glass!
  const rimWidth = float(0.115);
  const inside = smoothstep(0.004, -0.004, d0);
  const depthNorm = clamp(d0.negate().div(rimWidth), 0.0, 1.0);
  const domeSlope = pow(float(1.0).sub(depthNorm), float(1.45)).mul(1.55);
  const grad2 = vec2(dR.sub(dL), dD.sub(dU)).div(eps.mul(2.0));
  const N = normalize(vec3(grad2.x.mul(domeSlope), grad2.y.mul(domeSlope).negate(), float(0.68)));
  const V = vec3(0.0, 0.0, 1.0);

  // 6-wavelength prismatic chromatic dispersion through the curved liquid glass lens!
  const refractVec = vec2(N.x.div(uAspect), N.y.negate()).mul(uRefract);
  const sampleDisp = (mult) => {
    const u = clamp(pUv.sub(refractVec.mul(mult)), vec2(0.002), vec2(0.998));
    return toLin(texture(inTex, u).rgb);
  };
  const s1 = sampleDisp(float(1.0).add(uDisp.mul(18.0)));
  const s2 = sampleDisp(float(1.0).add(uDisp.mul(9.0)));
  const s3 = sampleDisp(float(1.0));
  const s4 = sampleDisp(float(1.0).sub(uDisp.mul(9.0)));
  const s5 = sampleDisp(float(1.0).sub(uDisp.mul(18.0)));

  // Spectral recombination (vivid rainbow caustics along sharp glass bends)
  const refracted = vec3(
    s1.r.mul(0.55).add(s2.r.mul(0.45)),
    s2.g.mul(0.25).add(s3.g.mul(0.50)).add(s4.g.mul(0.25)),
    s4.b.mul(0.45).add(s5.b.mul(0.55)),
  );

  // Physical Apple Liquid Glass lighting: dual studio key/rim lights + crisp Fresnel edge + caustics
  const L1 = normalize(vec3(cos(uTime.mul(0.7)).mul(0.55).sub(0.3), 0.65, 0.85));
  const L2 = normalize(vec3(0.65, -0.55, 0.60));
  const H1 = normalize(L1.add(V));
  const H2 = normalize(L2.add(V));

  const ndotv = clamp(dot(N, V), 0.0, 1.0);
  const fresnel = pow(float(1.0).sub(ndotv), float(2.8));
  const spec1 = pow(max(dot(N, H1), float(0.0)), float(64.0)).mul(uGloss);
  const spec2 = pow(max(dot(N, H2), float(0.0)), float(32.0)).mul(uGloss.mul(0.55));
  const edgeCaustic = smoothstep(0.045, 0.0, d0.abs()).mul(0.45);

  // Subtle cool-prismatic glass tint + bright Fresnel bevel + specular glints
  const rimRainbow = vec3(
    sin(fresnel.mul(6.0).add(uTime)).mul(0.5).add(0.5),
    sin(fresnel.mul(6.0).add(uTime).add(2.094)).mul(0.5).add(0.5),
    sin(fresnel.mul(6.0).add(uTime).add(4.188)).mul(0.5).add(0.5),
  );
  const glassCol = refracted.mul(vec3(0.96, 0.99, 1.03))
    .add(rimRainbow.mul(fresnel).mul(0.32))
    .add(vec3(0.92, 0.97, 1.0).mul(fresnel).mul(0.42))
    .add(vec3(1.0, 0.99, 0.97).mul(spec1))
    .add(vec3(0.75, 0.92, 1.0).mul(spec2))
    .add(vec3(0.95, 0.98, 1.0).mul(edgeCaustic).mul(fresnel));

  // Soft physical drop shadow projected below/right of the floating liquid glass droplets!
  const dShadow = evalMetaballSdf(pUv.sub(vec2(0.012, 0.022)));
  const shadow = smoothstep(0.055, -0.01, dShadow).mul(float(1.0).sub(inside));
  const bgShadowed = bgRaw.mul(float(1.0).sub(shadow.mul(0.38)));

  const composed = mix(bgShadowed, glassCol, inside);
  mat.colorNode = clamp(composed, vec3(0.0), vec3(1.0));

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
    uAspect.value = w / Math.max(1, h);
    renderer.setSize(w, h, false);
  }

  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uSmooth.value = Number(p.smooth ?? 0.135);
  uRefract.value = Number(p.refract ?? 0.115);
  uDisp.value = Number(p.disp ?? 0.028);
  uGloss.value = Number(p.gloss ?? 1.65);

  const halfH = 1.61;
  const halfW = halfH * (w / Math.max(1, h));
  const rawBodies = (ctx.scene && Array.isArray(ctx.scene.bodies)) ? ctx.scene.bodies : [];
  const dyn = rawBodies.filter((b) => b && b.mass > 0);
  for (let i = 0; i < MAX_BLOBS; i++) {
    if (i < dyn.length) {
      const b = dyn[i];
      const u = 0.5 + (b.x || 0) / (2 * halfW);
      const v = 0.5 - (b.y || 0) / (2 * halfH);
      const radUv = Math.max(0.06, Math.min(0.22, (Math.max(b.halfX || 0.22, b.halfY || 0.22) * 1.45) / (2 * halfH)));
      uBlobs[i].value.set(u, v, radUv, b.impact || 0);
    } else {
      uBlobs[i].value.set(-10, -10, 0, 0);
    }
  }

  if (!ctx.inputTexture) {
    renderer.clear(true, false, false);
    return;
  }
  let sc = scenes.get(ctx.inputTexture);
  if (!sc) {
    sc = buildLiquidGlassScene(ctx.inputTexture);
    scenes.set(ctx.inputTexture, sc);
  }
  renderer.render(sc, cam);
}
