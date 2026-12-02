// Ported verbatim from official Three.js WebGPU TSL example:
// https://github.com/mrdoob/three.js/blob/dev/examples/webgpu_tsl_raging_sea.html (MIT License)
// Uses Three.js TSL Loop(), MaterialX mx_noise_float(), analytical normal recomputation,
// and emissive trough glow driven directly by Motolii's timeline clock via dawn.node!
// --track@wave_amp:Large Wave Amp,0.02,0.45,0.16,0.01
// --track@small_amp:Detail Wave Amp,0.0,0.45,0.18,0.01
// --track@speed:Wave Speed,0.0,4.0,1.4,0.05
// --track@glow:Emissive Power,2,12,6.5,0.2
import * as THREE from 'three/webgpu';
import {
  Fn,
  Loop,
  color,
  float,
  mul,
  mx_noise_float,
  positionLocal,
  sin,
  transformNormalToView,
  uniform,
  vec2,
  vec3,
} from 'three/tsl';

export const TITLE = 'Three.js Official TSL Raging Sea';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_MESH = false;

const uTime = uniform(0.0);
const emissiveColor = uniform(color('#ff0a81'));
const emissiveLow = uniform(-0.25);
const emissiveHigh = uniform(0.2);
const emissivePower = uniform(6.5);
const largeWavesFrequency = uniform(vec2(3, 1));
const largeWavesSpeed = uniform(1.4);
const largeWavesMultiplier = uniform(0.16);
const smallWavesIterations = uniform(3);
const smallWavesFrequency = uniform(2);
const smallWavesSpeed = uniform(0.35);
const smallWavesMultiplier = uniform(0.18);
const normalComputeShift = uniform(0.01);

let camera = null;
let scene = null;
let renderer = null;
let lastW = 0;
let lastH = 0;

export async function setup(ctx) {
  const w = ctx.width || 540;
  const h = ctx.height || 540;
  camera = new THREE.PerspectiveCamera(46, w / h, 0.1, 20);
  camera.position.set(1.35, 1.15, 1.35);
  camera.lookAt(0, -0.22, 0);

  scene = new THREE.Scene();
  scene.background = new THREE.Color(0x070510);

  const directionalLight = new THREE.DirectionalLight('#ffffff', 3.4);
  directionalLight.position.set(-4, 2.5, 0.5);
  scene.add(directionalLight);

  const rimLight = new THREE.DirectionalLight('#44aaff', 1.2);
  rimLight.position.set(3, 1.5, -3);
  scene.add(rimLight);

  // --- Verbatim Three.js official webgpu_tsl_raging_sea.html TSL node graph ---
  const material = new THREE.MeshStandardNodeMaterial({
    color: '#271442',
    roughness: 0.14,
  });

  const wavesElevation = Fn(([position]) => {
    const elevation = mul(
      sin(position.x.mul(largeWavesFrequency.x).add(uTime.mul(largeWavesSpeed))),
      sin(position.z.mul(largeWavesFrequency.y).add(uTime.mul(largeWavesSpeed))),
      largeWavesMultiplier,
    ).toVar();

    Loop({ start: float(1), end: smallWavesIterations.add(1) }, ({ i }) => {
      const noiseInput = vec3(
        position.xz.add(2).mul(smallWavesFrequency).mul(i),
        uTime.mul(smallWavesSpeed),
      );
      const wave = mx_noise_float(noiseInput, 1, 0)
        .mul(smallWavesMultiplier)
        .div(i)
        .abs();
      elevation.subAssign(wave);
    });

    return elevation;
  });

  const elevation = wavesElevation(positionLocal);
  const position = positionLocal.add(vec3(0, elevation, 0));
  material.positionNode = position;

  let positionA = positionLocal.add(vec3(normalComputeShift, 0, 0));
  let positionB = positionLocal.add(vec3(0, 0, normalComputeShift.negate()));
  positionA = positionA.add(vec3(0, wavesElevation(positionA), 0));
  positionB = positionB.add(vec3(0, wavesElevation(positionB), 0));

  const toA = positionA.sub(position).normalize();
  const toB = positionB.sub(position).normalize();
  const normal = toA.cross(toB);
  material.normalNode = transformNormalToView(normal);

  const emissive = elevation.remap(emissiveHigh, emissiveLow).pow(emissivePower);
  material.emissiveNode = emissiveColor.mul(emissive);

  const geometry = new THREE.PlaneGeometry(2.3, 2.3, 224, 224);
  geometry.rotateX(-Math.PI * 0.5);
  const mesh = new THREE.Mesh(geometry, material);
  scene.add(mesh);

  renderer = new THREE.WebGPURenderer({
    canvas: ctx.canvas,
    antialias: false,
    alpha: false,
  });
  renderer.setPixelRatio(1);
  renderer.setSize(w, h, false);
  await renderer.init();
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
  const t = ctx.time || 0;
  uTime.value = t;
  largeWavesMultiplier.value = Number(p.wave_amp ?? 0.16);
  smallWavesMultiplier.value = Number(p.small_amp ?? 0.18);
  largeWavesSpeed.value = Number(p.speed ?? 1.4);
  emissivePower.value = Number(p.glow ?? 6.5);

  // Smooth 3.0s orbital camera around the raging TSL wave slab
  const phase = (t / 3.0) * Math.PI * 2.0;
  camera.position.set(Math.cos(phase) * 1.65, 1.02 + Math.sin(phase) * 0.14, Math.sin(phase) * 1.65);
  camera.lookAt(0, -0.18, 0);

  renderer.render(scene, camera);
}
