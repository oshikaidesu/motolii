// Three.js r186 TSL Lightweight Multi-Bounce Raytracer driven LIVE by Motolii's
// Jolt Physics bodies (`NEEDS_SCENE`) + Skia Graphite emissive stage (`NEEDS_INPUT`).
// Pure `three/webgpu` + `three/tsl` compiled to native WGSL on Google Dawn (zero-copy IOSurface).
// --track@reflect:Floor Gloss,0.05,1.0,0.68,0.01
// --track@gi:Emissive GI,0.0,2.5,1.35,0.05
// --track@cam_orbit:Camera Orbit,-0.8,0.8,0.0,0.01
// --track@exposure:Exposure,0.5,2.2,1.15,0.02
import * as THREE from 'three/webgpu';
import {
  Break,
  Fn,
  If,
  Loop,
  abs,
  clamp,
  cos,
  cross,
  dot,
  exp,
  float,
  floor,
  int,
  length,
  max,
  min,
  mix,
  normalize,
  pow,
  reflect,
  refract,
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

export const TITLE = 'TSL Lightweight Raytracer (Jolt + Skia GI)';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_SCENE = true;

const MAX_BODIES = 16;

let renderer = null;
let cam = null;
let lastW = 0;
let lastH = 0;
const scenes = new WeakMap();

const uTime = uniform(0.0);
const uAspect = uniform(16 / 9);
const uReflect = uniform(0.68);
const uGi = uniform(1.35);
const uCamOrbit = uniform(0.0);
const uExposure = uniform(1.15);
const uBodyCount = uniform(0);

// Live Jolt rigid-body arrays uploaded every frame from `ctx.scene.bodies`:
// posRad = (x, y, z, radius), colImp = (r, g, b, impactEnergy)
const posRadArr = Array.from({ length: MAX_BODIES }, () => new THREE.Vector4(0, -100, 0, 0.001));
const colImpArr = Array.from({ length: MAX_BODIES }, () => new THREE.Vector4(1, 1, 1, 0));
const uBodyPosRad = uniformArray(posRadArr, 'vec4');
const uBodyColImp = uniformArray(colImpArr, 'vec4');

function buildRaytraceScene(inGpu) {
  const sc = new THREE.Scene();
  const inTex = inGpu ? new THREE.ExternalTexture(inGpu) : null;
  if (inTex) inTex.colorSpace = THREE.SRGBColorSpace;

  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = false;
  mat.depthTest = false;
  mat.depthWrite = false;

  const sampleBackWall = (p) => {
    // Back wall sits at z = -1.65, spanning x in [-3.1, 3.1], y in [-1.45, 2.05]
    const wu = clamp(p.x.div(6.2).add(0.5), 0.002, 0.998);
    const wv = clamp(float(1.0).sub(p.y.add(1.45).div(3.5)), 0.002, 0.998);
    const edgeMask = smoothstep(0.0, 0.03, wu)
      .mul(smoothstep(1.0, 0.97, wu))
      .mul(smoothstep(0.0, 0.04, wv))
      .mul(smoothstep(1.0, 0.96, wv));
    if (!inTex) return vec3(0.05, 0.08, 0.14).mul(edgeMask);
    const texC = texture(inTex, vec2(wu, wv));
    return texC.rgb.mul(edgeMask);
  };

  const tracePixel = Fn(() => {
    // Screen coordinates in [-1, 1], Y up (flip uv.y because WebGPU UV is bottom-up in Three ortho quad)
    const pUv = uv();
    const ndc = vec2(pUv.x.mul(2.0).sub(1.0).mul(uAspect), pUv.y.mul(2.0).sub(1.0));

    // Orbiting studio camera looking at the Jolt physics arena.
    const orbit = uCamOrbit.add(sin(uTime.mul(0.55)).mul(0.14));
    const camDist = float(4.85);
    const ro0 = vec3(sin(orbit).mul(camDist), float(0.42).add(cos(uTime.mul(0.4)).mul(0.08)), cos(orbit).mul(camDist));
    const target = vec3(0.0, -0.05, -0.15);
    const fwd = normalize(target.sub(ro0));
    const right = normalize(cross(fwd, vec3(0.0, 1.0, 0.0)));
    const up = cross(right, fwd);
    const rd0 = normalize(fwd.mul(2.15).add(right.mul(ndc.x)).add(up.mul(ndc.y)));

    const floorY = float(-1.28);
    const wallZ = float(-1.65);
    const lightPos = vec3(1.8, 3.6, 2.2);

    const ro = ro0.toVar();
    const rd = rd0.toVar();
    const throughput = vec3(1.0, 1.0, 1.0).toVar();
    const accum = vec3(0.0, 0.0, 0.0).toVar();

    // 3-bounce analytical raytracer (primary -> reflection/refraction -> secondary bounce)
    Loop({ start: int(0), end: int(3) }, ({ i: bounce }) => {
      const hitT = float(1e6).toVar();
      const hitKind = int(0).toVar(); // 0=sky, 1=floor, 2=backwall, 3=sphere
      const hitIdx = int(-1).toVar();
      const hitN = vec3(0.0, 1.0, 0.0).toVar();

      // 1. Intersect reflective studio floor plane (y = floorY)
      If(rd.y.lessThan(-1e-4), () => {
        const tf = floorY.sub(ro.y).div(rd.y);
        If(tf.greaterThan(0.002).and(tf.lessThan(hitT)), () => {
          hitT.assign(tf);
          hitKind.assign(int(1));
          hitN.assign(vec3(0.0, 1.0, 0.0));
        });
      });

      // 2. Intersect holographic Skia Graphite back wall (z = wallZ)
      If(rd.z.lessThan(-1e-4), () => {
        const tw = wallZ.sub(ro.z).div(rd.z);
        If(tw.greaterThan(0.002).and(tw.lessThan(hitT)), () => {
          const wp = ro.add(rd.mul(tw));
          If(abs(wp.x).lessThan(3.15).and(wp.y.greaterThan(floorY)).and(wp.y.lessThan(2.08)), () => {
            hitT.assign(tw);
            hitKind.assign(int(2));
            hitN.assign(vec3(0.0, 0.0, 1.0));
          });
        });
      });

      // 3. Intersect all live Jolt rigid-body spheres!
      Loop({ start: int(0), end: int(MAX_BODIES) }, ({ i: idx }) => {
        If(idx.lessThan(uBodyCount), () => {
          const pr = uBodyPosRad.element(idx);
          const center = pr.xyz;
          const rad = pr.w;
          const oc = ro.sub(center);
          const b = dot(oc, rd);
          const c = dot(oc, oc).sub(rad.mul(rad));
          const disc = b.mul(b).sub(c);
          If(disc.greaterThan(0.0), () => {
            const s = sqrt(disc);
            const t0 = b.negate().sub(s);
            const t1 = b.negate().add(s);
            const ts = select(t0.greaterThan(0.002), t0, t1);
            If(ts.greaterThan(0.002).and(ts.lessThan(hitT)), () => {
              hitT.assign(ts);
              hitKind.assign(int(3));
              hitIdx.assign(idx);
              hitN.assign(normalize(ro.add(rd.mul(ts)).sub(center)));
            });
          });
        });
      });

      // Sky gradient miss
      If(hitKind.equal(int(0)), () => {
        const skyT = clamp(rd.y.mul(0.5).add(0.5), 0.0, 1.0);
        const sky = mix(vec3(0.015, 0.02, 0.045), vec3(0.055, 0.085, 0.165), skyT);
        // Subtle studio overhead softbox strip in sky reflection
        const box = smoothstep(0.62, 0.85, rd.y).mul(smoothstep(0.45, 0.08, abs(rd.x)));
        accum.addAssign(throughput.mul(sky.add(vec3(0.7, 0.85, 1.0).mul(box.mul(0.85)))));
        Break();
      });

      const hitP = ro.add(rd.mul(hitT));

      // Back wall (emissive Skia Graphite display + subtle glossy sheen!)
      If(hitKind.equal(int(2)), () => {
        const wallCol = sampleBackWall(hitP);
        // Frame bezel glow
        const frameDist = max(abs(hitP.x).sub(3.05), abs(hitP.y.sub(0.38)).sub(1.62));
        const bezel = smoothstep(0.06, 0.0, abs(frameDist));
        const emit = wallCol.mul(1.25).add(vec3(0.08, 0.55, 0.85).mul(bezel.mul(0.45)));
        accum.addAssign(throughput.mul(emit));
        Break();
      });

      // Compute soft analytical shadow from overhead key light against all Jolt spheres
      const toL = normalize(lightPos.sub(hitP));
      const shadow = float(1.0).toVar();
      Loop({ start: int(0), end: int(MAX_BODIES) }, ({ i: idx }) => {
        If(idx.lessThan(uBodyCount).and(idx.notEqual(hitIdx)), () => {
          const pr = uBodyPosRad.element(idx);
          const oc = hitP.sub(pr.xyz);
          const proj = dot(oc, toL);
          If(proj.lessThan(0.0), () => {
            const perp2 = dot(oc, oc).sub(proj.mul(proj));
            const r2 = pr.w.mul(pr.w);
            // Smooth penumbra shadow cone
            const pen = smoothstep(r2.mul(0.65), r2.mul(2.1), perp2);
            shadow.assign(min(shadow, mix(0.14, 1.0, pen)));
          });
        });
      });

      // Real-time Color-Bleeding GI from EVERY live Jolt orb (spikes on collision impact!)
      // + emissive back-wall area light bounce!
      const giLight = vec3(0.0, 0.0, 0.0).toVar();
      Loop({ start: int(0), end: int(MAX_BODIES) }, ({ i: idx }) => {
        If(idx.lessThan(uBodyCount).and(idx.notEqual(hitIdx)), () => {
          const pr = uBodyPosRad.element(idx);
          const ci = uBodyColImp.element(idx);
          const diff = pr.xyz.sub(hitP);
          const d2 = dot(diff, diff).add(0.18);
          const ndl = max(0.0, dot(hitN, normalize(diff)));
          const power = float(0.14).add(ci.w.mul(0.42));
          giLight.addAssign(ci.xyz.mul(ndl.mul(power).div(d2)));
        });
      });
      // Emissive Skia back-wall indirect bounce onto floor & spheres
      const wallSampleP = vec3(clamp(hitP.x, -2.9, 2.9), clamp(hitP.y.add(0.35), -1.2, 1.9), wallZ);
      const wallBounce = sampleBackWall(wallSampleP);
      const wallNdl = max(0.12, dot(hitN, normalize(wallSampleP.sub(hitP))));
      const wallDist2 = max(0.5, hitP.z.sub(wallZ).mul(hitP.z.sub(wallZ)).mul(0.45).add(0.6));
      giLight.addAssign(wallBounce.mul(wallNdl.mul(0.65).div(wallDist2)));

      // Studio floor shading + glossy mirror reflection bounce
      If(hitKind.equal(int(1)), () => {
        const gx = abs(floor(hitP.x.mul(2.0)).add(floor(hitP.z.mul(2.0))).mod(2.0));
        const checker = mix(vec3(0.045, 0.055, 0.08), vec3(0.085, 0.10, 0.145), gx);
        const gridLine = smoothstep(0.028, 0.0, abs(hitP.x.mul(2.0).fract().sub(0.5)).min(abs(hitP.z.mul(2.0).fract().sub(0.5))));
        const albedo = checker.add(vec3(0.05, 0.18, 0.28).mul(gridLine.mul(0.28)));
        const ndl = max(0.0, dot(hitN, toL));
        const direct = albedo.mul(ndl.mul(0.85).mul(shadow).add(0.12)).add(albedo.mul(giLight.mul(uGi).mul(2.4)));
        const fog = exp(hitT.mul(-0.045));
        const fresnel = pow(float(1.0).sub(max(0.0, dot(hitN, rd.negate()))), 4.0);
        const reflAmt = clamp(mix(uReflect.mul(0.42), uReflect, fresnel), 0.0, 0.92);
        accum.addAssign(throughput.mul(direct).mul(float(1.0).sub(reflAmt.mul(0.55))).mul(fog));
        throughput.mulAssign(vec3(reflAmt).mul(fog));
        ro.assign(hitP.add(hitN.mul(0.003)));
        rd.assign(reflect(rd, hitN));
      });

      // Live Jolt Sphere shading (3 material archetypes: Chrome Mirror, Crystal Glass, Impact-Glowing Ceramic!)
      If(hitKind.equal(int(3)), () => {
        const ci = uBodyColImp.element(hitIdx);
        const baseCol = ci.xyz;
        const impGlow = ci.w;
        const ndv = max(0.0, dot(hitN, rd.negate()));
        const ndl = max(0.0, dot(hitN, toL));
        const fresnel = pow(float(1.0).sub(ndv), 3.5);
        const halfV = normalize(toL.sub(rd));
        const spec = pow(max(0.0, dot(hitN, halfV)), 72.0).mul(shadow);

        const mod3 = hitIdx.mod(int(3));
        // Archetype 0: Mirror-polished colored chrome metallic orb
        If(mod3.equal(int(0)), () => {
          const direct = baseCol.mul(ndl.mul(0.35).mul(shadow).add(0.06))
            .add(baseCol.mul(impGlow.mul(1.8)))
            .add(vec3(1.0).mul(spec.mul(1.2)));
          accum.addAssign(throughput.mul(direct));
          throughput.mulAssign(mix(baseCol.mul(0.75), vec3(0.95), fresnel));
          ro.assign(hitP.add(hitN.mul(0.003)));
          rd.assign(reflect(rd, hitN));
        });
        // Archetype 1: Optical crystal glass orb (real Snell refraction + Fresnel rim reflection!)
        If(mod3.equal(int(1)), () => {
          const emitCore = baseCol.mul(float(0.18).add(impGlow.mul(1.6)));
          accum.addAssign(throughput.mul(emitCore.add(vec3(1.0).mul(spec.mul(1.5)))));
          const refrDir = refract(rd, hitN, float(0.68));
          const isTotal = length(refrDir).lessThan(0.01);
          const nextDir = select(isTotal.or(fresnel.greaterThan(0.55)), reflect(rd, hitN), normalize(refrDir));
          const tint = mix(vec3(0.92, 0.97, 1.0), baseCol.mul(0.65).add(0.45), 0.45);
          throughput.mulAssign(tint.mul(0.92));
          ro.assign(hitP.add(nextDir.mul(0.015)));
          rd.assign(nextDir);
        });
        // Archetype 2: Glossy neon ceramic orb with impact plasma burst & clearcoat reflection
        If(mod3.equal(int(2)), () => {
          const coat = clamp(float(0.18).add(fresnel.mul(0.72)), 0.0, 0.88);
          const diffuse = baseCol.mul(ndl.mul(0.95).mul(shadow).add(0.12))
            .add(baseCol.mul(giLight.mul(uGi).mul(1.6)))
            .add(baseCol.mul(float(0.25).add(impGlow.mul(2.4))))
            .add(vec3(1.0).mul(spec.mul(0.9)));
          accum.addAssign(throughput.mul(diffuse.mul(float(1.0).sub(coat.mul(0.45)))));
          throughput.mulAssign(vec3(coat));
          ro.assign(hitP.add(hitN.mul(0.003)));
          rd.assign(reflect(rd, hitN));
        });
      });

      // Early terminate negligible bounce rays
      If(max(throughput.x, max(throughput.y, throughput.z)).lessThan(0.03), () => {
        Break();
      });
    });

    // ACES Filmic Tone Mapping (Three.js WebGPURenderer handles linear -> sRGB
    // output encoding automatically, so keep output strictly linear HDR-mapped!)
    const hdr = accum.mul(uExposure);
    const aces = hdr.mul(hdr.mul(2.51).add(0.03)).div(hdr.mul(hdr.mul(2.43).add(0.59)).add(0.14));
    return vec4(clamp(aces, 0.0, 1.0), 1.0);
  });

  mat.colorNode = tracePixel();
  const quad = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), mat);
  sc.add(quad);
  return sc;
}

export async function render(ctx) {
  const w = ctx.width || 1280;
  const h = ctx.height || 720;
  if (!renderer) {
    renderer = new THREE.WebGPURenderer({ canvas: ctx.canvas, antialias: false, alpha: false });
    await renderer.init();
    cam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);
  }
  if (w !== lastW || h !== lastH) {
    renderer.setSize(w, h, false);
    lastW = w;
    lastH = h;
  }

  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uAspect.value = w / Math.max(1, h);
  uReflect.value = p.reflect ?? 0.68;
  uGi.value = p.gi ?? 1.35;
  uCamOrbit.value = p.cam_orbit ?? 0.0;
  uExposure.value = p.exposure ?? 1.15;

  // Populate live Jolt Physics spheres directly from `ctx.scene.bodies`!
  const bodies = (ctx.scene && Array.isArray(ctx.scene.bodies)) ? ctx.scene.bodies : [];
  const studioPalette = [
    [0.05, 0.92, 1.0],
    [1.0, 0.22, 0.56],
    [1.0, 0.78, 0.18],
    [0.68, 0.32, 1.0],
    [0.18, 0.95, 0.62],
    [1.0, 0.45, 0.18],
  ];
  let n = 0;
  for (let i = 0; i < bodies.length && n < MAX_BODIES; i++) {
    const b = bodies[i];
    if (b.mass <= 0) continue; // dynamic Jolt bodies become raytraced orbs!
    const rad = Math.max(0.16, Math.min(0.45, Math.max(b.hx || 0.2, b.hy || 0.2) * 1.18));
    // Give orbs gentle depth stagger in Z so reflections overlap dramatically in 3D space!
    const zStagger = Math.sin(n * 1.9) * 0.46;
    posRadArr[n].set(b.x * 1.15, b.y * 1.05 - 0.12, (b.z || 0) + zStagger, rad);
    const pal = studioPalette[n % studioPalette.length];
    const col = Array.isArray(b.color) && b.copy === 0 ? b.color : pal;
    const imp = Math.min(2.6, (b.impact || 0) * 0.48);
    colImpArr[n].set(col[0], col[1], col[2], imp);
    n++;
  }
  // Fallback studio showcase orbs if used standalone without dynamic Jolt layers
  if (n === 0) {
    const t = uTime.value;
    const demo = [
      [-1.1, Math.abs(Math.sin(t * 2.2)) * 1.1 - 0.85, 0.1, 0.36, 0.05, 0.92, 1.0, 0.5],
      [0.0, Math.abs(Math.sin(t * 2.6 + 1.1)) * 1.25 - 0.85, 0.4, 0.40, 1.0, 0.25, 0.55, 0.4],
      [1.1, Math.abs(Math.sin(t * 1.9 + 2.2)) * 1.0 - 0.85, -0.2, 0.34, 1.0, 0.82, 0.25, 0.6],
    ];
    for (const d of demo) {
      posRadArr[n].set(d[0], d[1], d[2], d[3]);
      colImpArr[n].set(d[4], d[5], d[6], d[7]);
      n++;
    }
  }
  uBodyCount.value = n;

  const key = ctx.inputTexture || renderer;
  let sc = scenes.get(key);
  if (!sc) {
    sc = buildRaytraceScene(ctx.inputTexture);
    scenes.set(key, sc);
  }
  renderer.render(sc, cam);
}
