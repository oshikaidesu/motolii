// Three.js TSL Neon PBR Knot: native zero-copy WebGPURenderer + TSL + MotoliiGui.
// Runs inside motolii_webgpu_worker (QuickJS-ng native ESM + Dawn IOSurface/DXGI)
// with zero Node.js, zero Deno, zero bundler, and zero translation glue.
import * as THREE from "three/webgpu";
import { positionLocal, sin, cos, vec3, float, uniform, color, mix, length } from "three/tsl";

export const TITLE = "Three.js TSL Neon Knot";
export const NEEDS_INPUT = false;

const state = {
  speed: 1.0,
  twist: 3.0,
  glow: 1.2,
  metalness: 0.45,
};

let renderer = null;
let scene = null;
let camera = null;
let knot = null;
let uTime = null;
let uTwist = null;
let uGlow = null;
let knotMat = null;
let lastW = 0;
let lastH = 0;

export async function setup({ gui, canvas }) {
  gui.add(state, "speed", 0.0, 4.0, 0.05).name("Speed");
  gui.add(state, "twist", 0.5, 8.0, 0.1).name("TSL Wave");
  gui.add(state, "glow", 0.2, 2.5, 0.05).name("Neon Glow");
  gui.add(state, "metalness", 0.0, 1.0, 0.05).name("Metalness");

  renderer = new THREE.WebGPURenderer({ canvas, antialias: false, alpha: true });
  await renderer.init();
  renderer.setPixelRatio(1);
  renderer.setClearColor(0x000000, 0.0);

  scene = new THREE.Scene();
  camera = new THREE.PerspectiveCamera(45, 1, 0.1, 100);
  camera.position.set(0, 0, 3.6);

  const key = new THREE.DirectionalLight(0xffffff, 2.4);
  key.position.set(3, 4, 5);
  scene.add(key);
  const rim = new THREE.DirectionalLight(0x38e8ff, 1.6);
  rim.position.set(-4, -2, 3);
  scene.add(rim);
  scene.add(new THREE.AmbientLight(0x283456, 0.9));

  uTime = uniform(0.0);
  uTwist = uniform(state.twist);
  uGlow = uniform(state.glow);

  const p = positionLocal;
  const wave1 = sin(p.x.mul(uTwist).add(uTime.mul(2.1))).mul(0.5).add(0.5);
  const wave2 = cos(p.y.mul(uTwist).sub(uTime.mul(1.7))).mul(0.5).add(0.5);
  const pulse = sin(length(p).mul(6.0).sub(uTime.mul(3.0))).mul(0.5).add(0.5);

  const cCyan = color(0x00e8ff);
  const cMagenta = color(0xff2a9d);
  const cGold = color(0xffd24a);
  const neon = mix(mix(cCyan, cMagenta, wave1), cGold, wave2.mul(pulse));

  knotMat = new THREE.MeshStandardNodeMaterial({
    metalness: state.metalness,
    roughness: 0.2,
  });
  knotMat.colorNode = neon;
  knotMat.emissiveNode = neon.mul(uGlow);

  knot = new THREE.Mesh(new THREE.TorusKnotGeometry(0.85, 0.28, 128, 28), knotMat);
  scene.add(knot);
}

export function render({ width, height, time }) {
  if (!renderer) return;
  if (width !== lastW || height !== lastH) {
    lastW = width;
    lastH = height;
    renderer.setSize(width, height, false);
    camera.aspect = width / Math.max(1, height);
    camera.updateProjectionMatrix();
  }
  const t = time * state.speed;
  uTime.value = t;
  uTwist.value = state.twist;
  uGlow.value = state.glow;
  knotMat.metalness = state.metalness;

  knot.rotation.x = t * 0.7;
  knot.rotation.y = t * 1.1;
  renderer.render(scene, camera);
}
