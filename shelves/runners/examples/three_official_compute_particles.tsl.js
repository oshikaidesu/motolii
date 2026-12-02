// Ported verbatim from official Three.js WebGPU example:
// https://github.com/mrdoob/three.js/blob/dev/examples/webgpu_compute_particles.html (MIT License)
// Runs 200,000 GPU compute particles (`instancedArray` + `renderer.compute()`) natively
// inside Motolii's zero-copy Dawn WebGPU worker, with timeline-driven shockwave & camera!
// --track@gravity:Gravity,-0.004,0,-0.0012,0.0001
// --track@bounce:Bounce,0.1,1.0,0.82,0.01
// --track@friction:Friction,0.92,0.995,0.985,0.001
// --track@size:Particle Size,0.06,0.45,0.16,0.01
import * as THREE from 'three/webgpu';
import {
  Fn,
  If,
  float,
  hash,
  instancedArray,
  instanceIndex,
  shapeCircle,
  uniform,
  uv,
  vec3,
} from 'three/tsl';

export const TITLE = 'Three.js Official Compute Particles (200k)';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;
export const NEEDS_FEEDBACK = true;

const particleCount = 200000;
const gravity = uniform(-0.0012);
const bounce = uniform(0.82);
const friction = uniform(0.985);
const size = uniform(0.16);
const clickPosition = uniform(new THREE.Vector3(0, -1, 0));

let camera = null;
let scene = null;
let renderer = null;
let computeInit = null;
let computeParticles = null;
let computeHit = null;
let lastW = 0;
let lastH = 0;

export async function setup(ctx) {
  const w = ctx.width || 540;
  const h = ctx.height || 540;
  camera = new THREE.PerspectiveCamera(50, w / h, 0.1, 1000);
  camera.position.set(0, 10, 22);
  camera.lookAt(0, 1.5, 0);

  scene = new THREE.Scene();
  scene.background = new THREE.Color(0x05060b);

  // --- Verbatim Three.js official webgpu_compute_particles.html GPU Compute pipeline ---
  const positions = instancedArray(particleCount, 'vec3');
  const velocities = instancedArray(particleCount, 'vec3');
  const colors = instancedArray(particleCount, 'vec3');

  const separation = 0.2;
  const amount = Math.sqrt(particleCount);
  const offset = float(amount / 2);

  computeInit = Fn(() => {
    const position = positions.element(instanceIndex);
    const velocity = velocities.element(instanceIndex);
    const color = colors.element(instanceIndex);

    const x = instanceIndex.mod(amount);
    const z = instanceIndex.div(amount);

    position.x = offset.sub(x).mul(separation);
    position.y = float(0.0);
    position.z = offset.sub(z).mul(separation);
    velocity.assign(vec3(0.0, 0.0, 0.0));

    color.x = hash(instanceIndex);
    color.y = hash(instanceIndex.add(2));
    color.z = hash(instanceIndex.add(4)).mul(0.5);
  })().compute(particleCount).setName('Init Particles');

  const computeUpdate = Fn(() => {
    const position = positions.element(instanceIndex);
    const velocity = velocities.element(instanceIndex);

    velocity.addAssign(vec3(0.0, gravity, 0.0));
    position.addAssign(velocity);
    velocity.mulAssign(friction);

    If(position.y.lessThan(0), () => {
      position.y = 0;
      velocity.y = velocity.y.negate().mul(bounce);
      velocity.x = velocity.x.mul(0.9);
      velocity.z = velocity.z.mul(0.9);
    });
  });

  computeParticles = computeUpdate().compute(particleCount).setName('Update Particles');

  computeHit = Fn(() => {
    const position = positions.element(instanceIndex);
    const velocity = velocities.element(instanceIndex);

    const dist = position.distance(clickPosition);
    const direction = position.sub(clickPosition).normalize();
    const distArea = float(5.5).sub(dist).max(0);

    const power = distArea.mul(0.032);
    const relativePower = power.mul(hash(instanceIndex).mul(1.5).add(0.5));
    velocity.assign(velocity.add(direction.mul(relativePower)));
  })().compute(particleCount).setName('Hit Particles');

  const material = new THREE.SpriteNodeMaterial();
  material.colorNode = uv().mul(colors.element(instanceIndex)).mul(1.4);
  material.positionNode = positions.toAttribute();
  material.scaleNode = size;
  material.opacityNode = shapeCircle();
  material.alphaToCoverage = false;
  material.transparent = true;
  material.depthWrite = false;
  material.blending = THREE.AdditiveBlending;

  const particles = new THREE.Sprite(material);
  particles.count = particleCount;
  particles.frustumCulled = false;
  scene.add(particles);

  const helper = new THREE.GridHelper(90, 45, 0x263248, 0x161d2b);
  scene.add(helper);

  renderer = new THREE.WebGPURenderer({
    canvas: ctx.canvas,
    antialias: false,
    alpha: false,
  });
  renderer.setPixelRatio(1);
  renderer.setSize(w, h, false);
  await renderer.init();

  await renderer.computeAsync(computeInit);
}

export async function render(ctx) {
  const w = ctx.width || 540;
  const h = ctx.height || 540;
  if (w !== lastW || h !== lastH) {
    lastW = w;
    lastH = h;
    camera.aspect = w / h;
    camera.updateProjectionMatrix();
    renderer.setSize(w, h, false);
  }

  const p = ctx.params || {};
  gravity.value = Number(p.gravity ?? -0.0012);
  bounce.value = Number(p.bounce ?? 0.82);
  friction.value = Number(p.friction ?? 0.985);
  size.value = Number(p.size ?? 0.16);

  if (ctx.feedbackReset) {
    await renderer.computeAsync(computeInit);
  }

  // Timeline-driven dual shockwave sweeping smoothly across the 200,000-particle field
  const t = ctx.time || 0;
  const phase = (t / 3.0) * Math.PI * 2.0;
  clickPosition.value.set(Math.sin(phase) * 13.0, -1.0, Math.cos(phase * 2.0) * 10.0);
  await renderer.computeAsync(computeHit);

  // Two simulation substeps per 30fps frame (=60Hz physics)
  await renderer.computeAsync(computeParticles);
  await renderer.computeAsync(computeParticles);

  camera.position.set(Math.sin(phase) * 9.0, 12.5 + Math.cos(phase) * 2.5, 22.0 + Math.cos(phase) * 3.0);
  camera.lookAt(0, 1.0, 0);

  renderer.render(scene, camera);
}
