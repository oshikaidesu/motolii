// TSL 200k WebGPU Compute Particles driven live by Jolt Physics Rigid Bodies (NEEDS_SCENE)
// AE Trapcode Particular / Form / Stardust algorithmic origin, accelerated natively on Dawn WebGPU.
// Every Jolt rigid body (position, radius, linear velocity, collision impact, color) pushes,
// swirls, and blasts radial shockwaves through 200,000 GPU-simulated particles every frame!
// --track@gravity:Gravity,-0.004,0.002,-0.00025,0.00005
// --track@wake:Wake Push,0.2,4.0,1.65,0.05
// --track@shock:Impact Blast,0.2,4.0,2.10,0.05
// --track@size:Particle Size,0.005,0.04,0.013,0.001
import * as THREE from 'three/webgpu';
import {
  Fn,
  If,
  clamp,
  cos,
  float,
  hash,
  instancedArray,
  instanceIndex,
  length,
  max,
  min,
  mix,
  normalize,
  shapeCircle,
  sin,
  smoothstep,
  uniform,
  uv,
  vec2,
  vec3,
} from 'three/tsl';

export const TITLE = 'TSL 200k Compute Particles (Jolt Scene Bus)';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_FEEDBACK = true;
export const FEEDBACK_WINDOW = 0;
export const NEEDS_SCENE = true;

const PARTICLE_COUNT = 200000;
const MAX_BODIES = 12;

const uGravity = uniform(-0.00025);
const uWake = uniform(1.65);
const uShock = uniform(2.10);
const uSize = uniform(0.013);
const uTime = uniform(0.0);
const uBodyCount = uniform(0);

// Fixed uniform slots compile to ultra-fast unrolled WGSL registers inside the compute kernel.
const uBodyPosRad = Array.from({ length: MAX_BODIES }, () => uniform(new THREE.Vector4(0, 0, 0, 0)));
const uBodyVelImp = Array.from({ length: MAX_BODIES }, () => uniform(new THREE.Vector4(0, 0, 0, 0)));
const uBodyCol = Array.from({ length: MAX_BODIES }, () => uniform(new THREE.Vector3(0.1, 0.85, 1.0)));

let renderer = null;
let scene = null;
let camera = null;
let computeInit = null;
let computeStep = null;
let orbMeshes = [];
let rimMeshes = [];
let lastW = 0;
let lastH = 0;
let initialized = false;

export async function setup(ctx) {
  const w = ctx.width || 1280;
  const h = ctx.height || 720;

  // Match Motolii's default stage frustum (height = 3.22 -> halfH = 1.61, halfW = 1.61 * aspect)
  const halfH = 1.61;
  const halfW = halfH * (w / h);
  camera = new THREE.OrthographicCamera(-halfW, halfW, halfH, -halfH, -20, 20);
  camera.position.set(0, 0, 10);
  camera.lookAt(0, 0, 0);

  scene = new THREE.Scene();
  scene.background = new THREE.Color(0x03050a);

  const positions = instancedArray(PARTICLE_COUNT, 'vec3');
  const velocities = instancedArray(PARTICLE_COUNT, 'vec3');
  const colors = instancedArray(PARTICLE_COUNT, 'vec3');
  const energy = instancedArray(PARTICLE_COUNT, 'float');

  computeInit = Fn(() => {
    const pos = positions.element(instanceIndex);
    const vel = velocities.element(instanceIndex);
    const col = colors.element(instanceIndex);
    const en = energy.element(instanceIndex);

    const hx = hash(instanceIndex.add(11));
    const hy = hash(instanceIndex.add(29));
    const hz = hash(instanceIndex.add(53));

    // Distribute 200k particles across a dense cosmic dust sea across the full 16:9 stage
    pos.x = hx.sub(0.5).mul(5.55);
    pos.y = hy.sub(0.5).mul(3.10);
    pos.z = hz.sub(0.5).mul(0.8);

    vel.assign(vec3(0.0, 0.0, 0.0));

    // Base deep indigo / slate-cyan bioluminescent resting palette
    const grad = clamp(hx.mul(0.65).add(hy.mul(0.35)), 0.0, 1.0);
    col.assign(mix(vec3(0.06, 0.22, 0.52), vec3(0.16, 0.42, 0.72), grad));
    en.assign(float(0.12));
  })().compute(PARTICLE_COUNT).setName('Init200kParticles');

  computeStep = Fn(() => {
    const pos = positions.element(instanceIndex);
    const vel = velocities.element(instanceIndex);
    const col = colors.element(instanceIndex);
    const en = energy.element(instanceIndex);

    // Subtle divergence-free ambient curl + gentle micro-gravity
    const p = pos.xy.mul(1.85);
    const cx = sin(p.y.mul(1.7).add(uTime.mul(1.6))).mul(0.00085);
    const cy = cos(p.x.mul(1.5).sub(uTime.mul(1.3))).mul(0.00085);
    vel.x.addAssign(cx);
    vel.y.addAssign(cy.add(uGravity));

    // Interact with every live Jolt Physics rigid body on the Stage Scene Bus!
    for (let bi = 0; bi < MAX_BODIES; bi++) {
      const bpr = uBodyPosRad[bi];
      const bvi = uBodyVelImp[bi];
      const bcol = uBodyCol[bi];
      const rad = bpr.w;

      If(rad.greaterThan(0.001), () => {
        const diff = pos.xy.sub(bpr.xy);
        const d = length(diff).add(0.0001);
        const dir = diff.div(d);
        const tang = vec2(dir.y.negate(), dir.x);

        // 1. Direct rigid-body displacement & aerodynamic wake transfer
        const wakeRad = rad.mul(3.6);
        If(d.lessThan(wakeRad), () => {
          const wFall = float(1.0).sub(d.div(wakeRad));
          const w2 = wFall.mul(wFall);
          // Push out of the solid core
          const corePush = smoothstep(rad.mul(1.35), rad.mul(0.6), d).mul(0.065);
          // Inherit Jolt body's true velocity (vx, vy) + vortex curl
          const bVel = bvi.xy.mul(0.011).mul(uWake);
          const bSpd = length(bvi.xy);
          const swirl = tang.mul(bSpd.mul(0.0042).add(0.0025)).mul(w2).mul(uWake);

          vel.xy.addAssign(dir.mul(corePush).add(bVel.mul(w2)).add(swirl));
          // Transfer the colliding Jolt orb's neon color onto disturbed particles!
          const dyeAmt = clamp(w2.mul(0.32).add(corePush.mul(3.0)), 0.0, 0.75);
          col.assign(mix(col, bcol, dyeAmt));
          en.assign(max(en, clamp(wFall.mul(0.85).add(bSpd.mul(0.08)), 0.0, 1.0)));
        });

        // 2. Real Jolt Collision-Impact Shockwave Nova!
        const imp = bvi.w;
        If(imp.greaterThan(0.18), () => {
          const blastRad = rad.mul(5.8).add(imp.mul(0.14));
          If(d.lessThan(blastRad), () => {
            const bFall = float(1.0).sub(d.div(blastRad));
            const bPow = bFall.mul(bFall).mul(min(imp, float(3.2))).mul(0.014).mul(uShock);
            // Smooth coherent ripple (no white TV-static jitter!) so the 200k field ripples like liquid silk!
            const coherent = hash(instanceIndex.add(bi * 97)).mul(0.16).add(0.92);
            vel.xy.addAssign(dir.mul(bPow.mul(coherent)).add(tang.mul(bPow.mul(0.45))));
            col.assign(mix(col, bcol.mul(1.15), bFall.mul(0.68)));
            en.assign(max(en, clamp(bFall.mul(0.95), 0.0, 0.95)));
          });
        });
      });
    }

    // Integrate + velvety air drag
    pos.addAssign(vel);
    vel.mulAssign(0.968);

    // Arena floor & side wall elastic bounces + gentle upward thermal draft off floor
    If(pos.y.lessThan(-1.54), () => {
      pos.y = float(-1.54);
      vel.y = vel.y.abs().mul(0.75).add(0.004);
      vel.x = vel.x.mul(0.94);
    });
    If(pos.y.greaterThan(1.54), () => {
      pos.y = float(1.54);
      vel.y = vel.y.abs().negate().mul(0.75);
    });
    If(pos.x.lessThan(-2.78), () => {
      pos.x = float(-2.78);
      vel.x = vel.x.abs().mul(0.78);
    });
    If(pos.x.greaterThan(2.78), () => {
      pos.x = float(2.78);
      vel.x = vel.x.abs().negate().mul(0.78);
    });

    // Slowly cool energy back toward bioluminescent indigo base while keeping vibrant color memory
    en.assign(max(float(0.08), en.mul(0.982)));
    col.assign(mix(col, vec3(0.05, 0.18, 0.48), float(0.006)));
  })().compute(PARTICLE_COUNT).setName('Step200kParticles');

  // Render all 200,000 GPU compute particles as razor-fine bioluminescent silk stardust
  // calibrated for additive stacking (deep saturated nebula ribbons, zero white blowout!)
  const pMat = new THREE.SpriteNodeMaterial();
  const spd = length(velocities.element(instanceIndex));
  const enAttr = energy.element(instanceIndex);
  const boost = float(0.35).add(enAttr.mul(0.62)).add(clamp(spd.mul(4.5), 0.0, 0.55));
  pMat.colorNode = colors.element(instanceIndex).mul(boost);
  pMat.positionNode = positions.toAttribute();
  pMat.scaleNode = uSize.mul(float(0.62).add(enAttr.mul(0.48)).add(clamp(spd.mul(3.5), 0.0, 0.45)));
  const radial = clamp(float(1.0).sub(length(uv().sub(vec2(0.5))).mul(2.0)), 0.0, 1.0);
  const softGlow = radial.mul(radial);
  pMat.opacityNode = softGlow.mul(float(0.036).add(enAttr.mul(0.085)).add(clamp(spd.mul(1.1), 0.0, 0.08)));
  pMat.alphaToCoverage = false;
  pMat.transparent = true;
  pMat.depthWrite = false;
  pMat.blending = THREE.AdditiveBlending;

  const spriteCloud = new THREE.Sprite(pMat);
  spriteCloud.count = PARTICLE_COUNT;
  spriteCloud.frustumCulled = false;
  scene.add(spriteCloud);

  // Subtle glowing glass/neon orb halos at the live Jolt body positions so the physical bodies pop!
  const orbGeo = new THREE.CircleGeometry(1, 32);
  const ringGeo = new THREE.RingGeometry(0.84, 1.0, 40);
  for (let i = 0; i < MAX_BODIES; i++) {
    const oMat = new THREE.MeshBasicMaterial({
      color: 0xffffff,
      transparent: true,
      opacity: 0.24,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    });
    const m = new THREE.Mesh(orbGeo, oMat);
    m.visible = false;
    m.position.z = 1.0;
    scene.add(m);
    orbMeshes.push(m);

    const rMat = new THREE.MeshBasicMaterial({
      color: 0xffffff,
      transparent: true,
      opacity: 0.88,
      blending: THREE.AdditiveBlending,
      depthWrite: false,
    });
    const r = new THREE.Mesh(ringGeo, rMat);
    r.visible = false;
    r.position.z = 1.2;
    scene.add(r);
    rimMeshes.push(r);
  }

  renderer = new THREE.WebGPURenderer({
    canvas: ctx.canvas,
    antialias: false,
    alpha: false,
  });
  renderer.setPixelRatio(1);
  renderer.setSize(w, h, false);
  await renderer.init();

  await renderer.computeAsync(computeInit);
  initialized = true;
}

export async function render(ctx) {
  const w = ctx.width || 1280;
  const h = ctx.height || 720;
  if (w !== lastW || h !== lastH) {
    lastW = w;
    lastH = h;
    const halfH = 1.61;
    const halfW = halfH * (w / h);
    camera.left = -halfW;
    camera.right = halfW;
    camera.top = halfH;
    camera.bottom = -halfH;
    camera.updateProjectionMatrix();
    renderer.setSize(w, h, false);
  }

  const p = ctx.params || {};
  uGravity.value = Number(p.gravity ?? -0.00025);
  uWake.value = Number(p.wake ?? 1.65);
  uShock.value = Number(p.shock ?? 2.10);
  uSize.value = Number(p.size ?? 0.013);
  uTime.value = ctx.time || 0;

  if (!initialized || ctx.feedbackReset) {
    await renderer.computeAsync(computeInit);
    initialized = true;
  }

  // Pull live Jolt dynamic rigid bodies straight from Motolii's Stage Scene Bus (`ctx.scene.bodies`)
  const rawBodies = (ctx.scene && Array.isArray(ctx.scene.bodies)) ? ctx.scene.bodies : [];
  const dynamicOrbs = rawBodies.filter((b) =>
    b && (b.name === 'JoltOrbs' || (b.physics && b.halfX > 0.02 && b.halfX < 0.8))
  );

  const palette = [
    [0.02, 0.92, 1.0],
    [1.0, 0.16, 0.56],
    [1.0, 0.78, 0.08],
    [0.14, 1.0, 0.58],
    [0.72, 0.32, 1.0],
    [1.0, 0.42, 0.12],
  ];

  const count = Math.min(MAX_BODIES, dynamicOrbs.length);
  uBodyCount.value = count;
  for (let i = 0; i < MAX_BODIES; i++) {
    if (i < count) {
      const b = dynamicOrbs[i];
      const rad = Math.max(0.08, Math.min(0.45, Math.max(b.halfX || 0.14, b.halfY || 0.14)));
      uBodyPosRad[i].value.set(b.x || 0, b.y || 0, b.z || 0, rad);
      uBodyVelImp[i].value.set(b.vx || 0, b.vy || 0, b.vz || 0, b.impact || 0);
      const rgb = (b.r + b.g + b.b > 0.05) ? [b.r, b.g, b.b] : palette[i % palette.length];
      uBodyCol[i].value.set(rgb[0], rgb[1], rgb[2]);

      const impGlow = 1.15 + Math.min(1.4, (b.impact || 0) * 0.55);
      orbMeshes[i].visible = true;
      orbMeshes[i].position.set(b.x || 0, b.y || 0, 1.0);
      orbMeshes[i].scale.set(rad * impGlow, rad * impGlow, 1);
      orbMeshes[i].material.color.setRGB(rgb[0], rgb[1], rgb[2]);
      orbMeshes[i].material.opacity = Math.min(0.45, 0.14 + (b.impact || 0) * 0.18);

      rimMeshes[i].visible = (b.impact || 0) > 0.25;
      rimMeshes[i].position.set(b.x || 0, b.y || 0, 1.2);
      rimMeshes[i].scale.set(rad * (1.35 + (b.impact || 0) * 0.45), rad * (1.35 + (b.impact || 0) * 0.45), 1);
      rimMeshes[i].material.color.setRGB(rgb[0], rgb[1], rgb[2]);
    } else {
      uBodyPosRad[i].value.set(0, 0, 0, 0);
      uBodyVelImp[i].value.set(0, 0, 0, 0);
      orbMeshes[i].visible = false;
      rimMeshes[i].visible = false;
    }
  }

  // Run 2 GPU compute substeps per 60fps frame for silky high-speed Jolt collision waves
  await renderer.computeAsync(computeStep);
  await renderer.computeAsync(computeStep);

  renderer.render(scene, camera);
}
