// Three.js r186 TSL 2D Global Illumination (JFA SDF + Radiance Raymarch + AE Saber Corona)
// Takes ANY live Motolii input layer (`NEEDS_INPUT` — Skia typography, p5.js shapes, video)
// as shadow-casting occluders + emissive neon surfaces, AND reads live Jolt Physics bodies
// (`NEEDS_SCENE`) as dynamic colored area light emitters whose radiance spikes on impact!
// Pure `three/webgpu` + `three/tsl` running zero-copy on Google Dawn WebGPU.
// --track@gi_power:GI Intensity,0.2,3.5,1.65,0.05
// --track@saber:Saber SDF Aura,0.0,2.0,0.85,0.05
// --track@ambient:Ambient Lift,0.0,0.3,0.03,0.005
// --track@view_mode:View Mode (0=Final 1=GI 2=SDF 3=Split),0,3,0,1
import * as THREE from 'three/webgpu';
import {
  Break,
  Fn,
  If,
  Loop,
  abs,
  clamp,
  cos,
  dot,
  exp,
  float,
  fract,
  int,
  length,
  max,
  min,
  mix,
  pow,
  select,
  sin,
  smoothstep,
  sqrt,
  texture,
  uniform,
  uniformArray,
  uv,
  vec2,
  vec3,
  vec4,
} from 'three/tsl';

export const TITLE = 'TSL 2D Radiance GI + JFA SDF (AE Saber)';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_SCENE = true;

const MAX_LIGHTS = 14;
const JFA_W = 512;
const JFA_H = 288;
const GI_W = 640;
const GI_H = 360;

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;

// Offscreen GPU RenderTargets for Jump Flood SDF & Radiance Gathering
let jfaA = null;
let jfaB = null;
let sdfRt = null;
let giRt = null;

// Cached per-inputTexture seed & composite pipelines
const seedScenes = new WeakMap();
const finalScenes = new WeakMap();
let jfaStepSceneAtoB = null;
let jfaStepSceneBtoA = null;
let sdfDistScene = null;
let giScene = null;

const uTime = uniform(0.0);
const uAspect = uniform(16 / 9);
const uGiPower = uniform(1.65);
const uSaber = uniform(0.85);
const uAmbient = uniform(0.03);
const uViewMode = uniform(0.0);
const uJfaStep = uniform(128.0);
const uLightCount = uniform(0);

// Live Jolt Physics light emitters: posRad = (u, v, radiusUv, impact), colPow = (r, g, b, power)
const lightPosArr = Array.from({ length: MAX_LIGHTS }, () => new THREE.Vector4(-10, -10, 0.02, 0));
const lightColArr = Array.from({ length: MAX_LIGHTS }, () => new THREE.Vector4(0, 0, 0, 0));
const uLightPos = uniformArray(lightPosArr, 'vec4');
const uLightCol = uniformArray(lightColArr, 'vec4');

function makeRt(w, h, type = THREE.HalfFloatType, filter = THREE.LinearFilter) {
  const rt = new THREE.RenderTarget(w, h, {
    type,
    minFilter: filter,
    magFilter: filter,
    depthBuffer: false,
    stencilBuffer: false,
  });
  return rt;
}

function buildSeedScene(inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.depthTest = false;
  mat.depthWrite = false;

  // Unified WebGPU texture-space UV: (0,0) = top-left, (1,1) = bottom-right!
  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const src = texture(inTex, pUv);
  // Any solid pixel (alpha > 0.25) seeds JFA with its exact top-left UV in RG, valid=1 in B.
  const solid = src.a.greaterThan(0.25);
  const seed = select(solid, vec4(pUv.x, pUv.y, 1.0, 1.0), vec4(-1.0, -1.0, 0.0, 1.0));
  mat.colorNode = seed;
  sc.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat));
  return sc;
}

function buildJfaStepScene(srcTex) {
  const sc = new THREE.Scene();
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.depthTest = false;
  mat.depthWrite = false;

  const stepFn = Fn(() => {
    const pUv = vec2(uv().x, float(1.0).sub(uv().y));
    const texel = vec2(1.0 / JFA_W, 1.0 / JFA_H);
    const best = vec4(-1.0, -1.0, 0.0, 1.0).toVar();
    const bestD2 = float(1e9).toVar();

    Loop({ start: int(-1), end: int(2) }, ({ i: dy }) => {
      Loop({ start: int(-1), end: int(2) }, ({ i: dx }) => {
        const sUv = pUv.add(vec2(float(dx), float(dy)).mul(texel).mul(uJfaStep));
        If(sUv.x.greaterThanEqual(0.0).and(sUv.x.lessThanEqual(1.0))
          .and(sUv.y.greaterThanEqual(0.0)).and(sUv.y.lessThanEqual(1.0)), () => {
          const cand = texture(srcTex, sUv);
          If(cand.z.greaterThan(0.5), () => {
            const diff = cand.xy.sub(pUv).mul(vec2(uAspect, 1.0));
            const d2 = dot(diff, diff);
            If(d2.lessThan(bestD2), () => {
              bestD2.assign(d2);
              best.assign(vec4(cand.xy, 1.0, 1.0));
            });
          });
        });
      });
    });
    return best;
  });

  mat.colorNode = stepFn();
  sc.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat));
  return sc;
}

function buildSdfScene(jfaTex, inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.depthTest = false;
  mat.depthWrite = false;

  const pUv = vec2(uv().x, float(1.0).sub(uv().y));
  const jfa = texture(jfaTex, pUv);
  const src = texture(inTex, pUv);
  const diff = jfa.xy.sub(pUv).mul(vec2(uAspect, 1.0));
  const rawDist = select(jfa.z.greaterThan(0.5), length(diff), float(2.0));
  // Pack strictly into RGB (never rely on opaque RenderTarget alpha!):
  // R = exact Euclidean SDF distance, G = solid mask, B = emitter luma flag
  const luma = max(src.r, max(src.g, src.b));
  const isEmitter = smoothstep(0.42, 0.70, luma).mul(stepMask(src.a));
  mat.colorNode = vec4(rawDist, stepMask(src.a), isEmitter, 1.0);
  sc.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat));
  return sc;
}

function stepMask(a) {
  return smoothstep(0.2, 0.4, a);
}

function buildGiScene(sdfTex, inGpu) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.depthTest = false;
  mat.depthWrite = false;

  const gatherGi = Fn(() => {
    const pUv = vec2(uv().x, float(1.0).sub(uv().y));
    const sdf0 = texture(sdfTex, pUv);
    const accum = vec3(0.0, 0.0, 0.0).toVar();

    // 1. Direct Analytical Shadow-Raymarched Illumination from EVERY live Jolt Light Orb!
    // Uses the exact JFA SDF for razor-sharp soft penumbra shadows (zero noise!).
    Loop({ start: int(0), end: int(MAX_LIGHTS) }, ({ i: li }) => {
      If(li.lessThan(uLightCount), () => {
        const lp = uLightPos.element(li);
        const lc = uLightCol.element(li);
        const lightUv = lp.xy;
        const lightRad = lp.z;
        const delta = lightUv.sub(pUv).mul(vec2(uAspect, 1.0));
        const distToLight = length(delta);
        const dir = delta.div(max(distToLight, 1e-4));

        // Inside the orb itself: bright glowing plasma core!
        If(distToLight.lessThan(lightRad), () => {
          const core = smoothstep(lightRad, lightRad.mul(0.25), distToLight);
          accum.addAssign(lc.xyz.mul(lc.w).mul(float(1.8).add(core.mul(2.2))));
        }).Else(() => {
          // Sphere-trace from pUv toward lightUv through the exact JFA SDF!
          const vis = float(1.0).toVar();
          const tMarch = float(0.012).toVar();
          const maxT = max(0.0, distToLight.sub(lightRad.mul(0.95)));
          Loop({ start: int(0), end: int(24) }, () => {
            If(tMarch.greaterThanEqual(maxT), () => { Break(); });
            const qUv = pUv.add(vec2(dir.x.div(uAspect), dir.y).mul(tMarch));
            If(qUv.x.lessThan(0.0).or(qUv.x.greaterThan(1.0))
              .or(qUv.y.lessThan(0.0)).or(qUv.y.greaterThan(1.0)), () => { Break(); });
            const d = texture(sdfTex, qUv).r;
            // Penumbra angle ratio (Inigo Quilez soft shadow formula over exact JFA SDF!)
            const pen = clamp(d.mul(22.0).div(max(tMarch, 0.015)), 0.0, 1.0);
            vis.assign(min(vis, pen));
            If(d.lessThan(0.002), () => {
              vis.assign(0.0);
              Break();
            });
            tMarch.addAssign(max(d.mul(0.9), 0.006));
          });
          const atten = float(1.0).div(distToLight.mul(distToLight).mul(24.0).add(0.025));
          accum.addAssign(lc.xyz.mul(lc.w).mul(vis).mul(atten).mul(0.32));
        });
      });
    });

    // 2. 2D Radiance Cascades-inspired 32-ray Omnidirectional SDF Raymarch for
    //    emissive scene surfaces (p5.js neon plasma bars bouncing real GI!).
    const hashSeed = fract(sin(dot(pUv.mul(vec2(GI_W, GI_H)), vec2(12.9898, 78.233))).mul(43758.5453));
    const numRays = 32;
    const bounceSum = vec3(0.0, 0.0, 0.0).toVar();
    Loop({ start: int(0), end: int(numRays) }, ({ i: ri }) => {
      const ang = float(ri).add(hashSeed).mul(6.2831853 / numRays);
      const rDir = vec2(cos(ang), sin(ang));
      const tR = float(0.012).toVar();
      Loop({ start: int(0), end: int(16) }, () => {
        const qUv = pUv.add(vec2(rDir.x.div(uAspect), rDir.y).mul(tR));
        If(qUv.x.lessThan(0.0).or(qUv.x.greaterThan(1.0))
          .or(qUv.y.lessThan(0.0)).or(qUv.y.greaterThan(1.0)), () => { Break(); });
        const s = texture(sdfTex, qUv);
        If(s.r.lessThan(0.004), () => {
          If(s.b.greaterThan(0.25), () => {
            const em = texture(inTex, qUv).rgb.mul(s.b);
            const falloff = float(1.0).div(tR.mul(8.5).add(0.28));
            bounceSum.addAssign(em.mul(falloff));
          });
          Break();
        });
        tR.addAssign(max(s.r.mul(0.9), 0.008));
      });
    });
    accum.addAssign(bounceSum.div(float(numRays)).mul(1.25));

    return vec4(accum, 1.0);
  });

  mat.colorNode = gatherGi();
  sc.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat));
  return sc;
}

function buildFinalScene(inGpu, sdfTex, giTex) {
  const sc = new THREE.Scene();
  const inTex = new THREE.ExternalTexture(inGpu);
  inTex.colorSpace = THREE.SRGBColorSpace;
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.depthTest = false;
  mat.depthWrite = false;

  const compose = Fn(() => {
    const pUv = vec2(uv().x, float(1.0).sub(uv().y));
    const src = texture(inTex, pUv);
    const sdfSample = texture(sdfTex, pUv);
    const dist = sdfSample.r;
    const isEmit = sdfSample.b;

    // 9-tap smooth Gaussian gather on GI buffer for completely noiseless lighting
    const gx = float(2.0 / GI_W);
    const gy = float(2.0 / GI_H);
    const sAt = (ox, oy) => texture(giTex, clamp(pUv.add(vec2(ox, oy)), vec2(0.002), vec2(0.998))).rgb;
    const gi = sAt(0.0, 0.0).mul(0.24)
      .add(sAt(gx, 0.0).add(sAt(gx.negate(), 0.0)).add(sAt(0.0, gy)).add(sAt(0.0, gy.negate())).mul(0.12))
      .add(sAt(gx, gy).add(sAt(gx.negate(), gy)).add(sAt(gx, gy.negate())).add(sAt(gx.negate(), gy.negate())).mul(0.07))
      .mul(uGiPower);

    // AE Saber-style animated electric energy corona right along the exact JFA SDF iso-contour!
    const wave = sin(pUv.x.mul(44.0).add(uTime.mul(8.0)))
      .mul(cos(pUv.y.mul(32.0).sub(uTime.mul(6.0))))
      .mul(0.5).add(0.5);
    const saberBand = exp(dist.mul(-68.0)).mul(float(0.55).add(wave.mul(0.65)));
    const saberRim = exp(dist.mul(-220.0));
    const saberCol = gi.add(vec3(0.02, 0.35, 0.65).mul(0.14)).mul(saberBand.mul(0.55).add(saberRim.mul(0.95))).mul(uSaber);

    // Deep obsidian architectural studio wall so volumetric light shafts & penumbras pop!
    const wallAlbedo = vec3(0.08, 0.095, 0.13);
    const occAlbedo = vec3(0.02, 0.025, 0.04);
    const occEmit = src.rgb.mul(isEmit).mul(2.2);
    const litWall = wallAlbedo.mul(gi.add(vec3(uAmbient))).add(gi.mul(0.22)).add(saberCol);
    // Occluders stay sleek dark obsidian silhouettes with glowing GI rim + Saber edge + native emission!
    const litOcc = occAlbedo.mul(gi.mul(0.4).add(vec3(0.06))).add(occEmit).add(saberCol.mul(0.35));
    const isSolid = smoothstep(0.15, 0.55, src.a);

    const hdrFinal = mix(litWall, litOcc, isSolid);
    const tone = (c) => clamp(c.mul(c.mul(2.51).add(0.03)).div(c.mul(c.mul(2.43).add(0.59)).add(0.14)), 0.0, 1.0);

    // Optional debug visualization modes (0=Final, 1=Pure GI, 2=JFA SDF Rings, 3=Split)
    const sdfVis = vec3(
      sin(dist.mul(130.0)).mul(0.5).add(0.5).mul(exp(dist.mul(-3.2))),
      exp(dist.mul(-22.0)).mul(0.85),
      clamp(float(1.0).sub(dist.mul(2.2)), 0.0, 1.0).mul(0.7),
    );
    const outCol = select(
      uViewMode.lessThan(0.5),
      tone(hdrFinal),
      select(
        uViewMode.lessThan(1.5),
        tone(gi),
        select(
          uViewMode.lessThan(2.5),
          sdfVis,
          select(pUv.x.lessThan(0.5), sdfVis, tone(hdrFinal))
        )
      )
    );
    return vec4(outCol, 1.0);
  });

  mat.colorNode = compose();
  sc.add(new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat));
  return sc;
}

export async function render(ctx) {
  const w = ctx.width || 1280;
  const h = ctx.height || 720;
  if (!renderer) {
    renderer = new THREE.WebGPURenderer({ canvas: ctx.canvas, antialias: false, alpha: false });
    await renderer.init();
    cam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
    // CRITICAL JFA INVARIANT: Voronoi seed textures MUST use NearestFilter + FloatType
    // so bilinear interpolation never fabricates bogus mid-screen seed coordinates!
    jfaA = makeRt(JFA_W, JFA_H, THREE.FloatType, THREE.NearestFilter);
    jfaB = makeRt(JFA_W, JFA_H, THREE.FloatType, THREE.NearestFilter);
    sdfRt = makeRt(JFA_W, JFA_H, THREE.HalfFloatType, THREE.LinearFilter);
    giRt = makeRt(GI_W, GI_H, THREE.HalfFloatType, THREE.LinearFilter);
    jfaStepSceneAtoB = buildJfaStepScene(jfaA.texture);
    jfaStepSceneBtoA = buildJfaStepScene(jfaB.texture);
  }
  if (w !== lastW || h !== lastH) {
    renderer.setSize(w, h, false);
    lastW = w;
    lastH = h;
  }
  if (!ctx.inputTexture) return;

  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uAspect.value = w / Math.max(1, h);
  uGiPower.value = p.gi_power ?? 1.65;
  uSaber.value = p.saber ?? 0.85;
  uAmbient.value = p.ambient ?? 0.03;
  uViewMode.value = p.view_mode ?? 0.0;

  // Map live Jolt Physics dynamic bodies (`ctx.scene.bodies`) into 2D screen-UV area light emitters!
  // At Motolii's default 1920x1080 camera, stage height = 3.22 -> Y in [-1.61, 1.61], X in [-2.86, 2.86]
  const halfStageY = 1.61;
  const halfStageX = halfStageY * (w / Math.max(1, h));
  const palette = [
    [0.05, 0.95, 1.0],
    [1.0, 0.22, 0.58],
    [1.0, 0.78, 0.16],
    [0.65, 0.30, 1.0],
    [0.18, 1.0, 0.58],
    [1.0, 0.44, 0.15],
  ];
  const bodies = (ctx.scene && Array.isArray(ctx.scene.bodies)) ? ctx.scene.bodies : [];
  let n = 0;
  for (let i = 0; i < bodies.length && n < MAX_LIGHTS; i++) {
    const b = bodies[i];
    if (b.mass <= 0) continue;
    const lu = (b.x / (2.0 * halfStageX)) + 0.5;
    // Top-left UV space: stage +Y (up) maps to smaller V (top of texture)!
    const lv = 0.5 - (b.y / (2.0 * halfStageY));
    const radUv = Math.max(0.022, Math.min(0.065, ((b.hy || 0.15) / (2.0 * halfStageY)) * 1.1));
    const imp = Math.min(2.5, (b.impact || 0) * 0.55);
    const col = palette[n % palette.length];
    lightPosArr[n].set(lu, lv, radUv, imp);
    lightColArr[n].set(col[0], col[1], col[2], 1.25 + imp * 1.45);
    n++;
  }
  if (n === 0) {
    const t = uTime.value;
    lightPosArr[0].set(0.5 + Math.cos(t * 1.4) * 0.34, 0.5 + Math.sin(t * 1.9) * 0.28, 0.032, 0.4);
    lightColArr[0].set(0.05, 0.95, 1.0, 1.8);
    lightPosArr[1].set(0.5 - Math.cos(t * 1.1) * 0.32, 0.5 + Math.cos(t * 1.6) * 0.26, 0.032, 0.4);
    lightColArr[1].set(1.0, 0.24, 0.60, 1.8);
    n = 2;
  }
  uLightCount.value = n;

  let seedSc = seedScenes.get(ctx.inputTexture);
  if (!seedSc) {
    seedSc = buildSeedScene(ctx.inputTexture);
    seedScenes.set(ctx.inputTexture, seedSc);
    sdfDistScene = buildSdfScene(jfaA.texture, ctx.inputTexture);
    giScene = buildGiScene(sdfRt.texture, ctx.inputTexture);
    finalScenes.set(ctx.inputTexture, buildFinalScene(ctx.inputTexture, sdfRt.texture, giRt.texture));
  }

  // Pass 1: Seed JFA from input layer alpha
  renderer.setRenderTarget(jfaA);
  renderer.render(seedSc, cam);

  // Pass 2..11: Rong & Tan JFA+1 (10 even passes -> zero Voronoi islands, lands in `jfaA`)
  const steps = [256, 128, 64, 32, 16, 8, 4, 2, 1, 1];
  for (let s = 0; s < steps.length; s++) {
    uJfaStep.value = steps[s];
    if (s % 2 === 0) {
      renderer.setRenderTarget(jfaB);
      renderer.render(jfaStepSceneAtoB, cam);
    } else {
      renderer.setRenderTarget(jfaA);
      renderer.render(jfaStepSceneBtoA, cam);
    }
  }

  // Pass 10: Exact Euclidean SDF + emissive surface classification
  renderer.setRenderTarget(sdfRt);
  renderer.render(sdfDistScene, cam);

  // Pass 11: SDF-accelerated 2D Global Illumination + Penumbra Soft Shadows
  renderer.setRenderTarget(giRt);
  renderer.render(giScene, cam);

  // Pass 12: Full-res composite + AE Saber SDF Corona
  renderer.setRenderTarget(null);
  renderer.render(finalScenes.get(ctx.inputTexture), cam);
}
