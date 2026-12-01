// TSL 3D Fusion (A+B): combines Filament's IBL Color+Depth (A: zero-copy GPU ExternalTexture)
// with live 3D extruded mesh TSL vertex displacement & Fresnel shell (B: ctx.mesh + synced camera).
// --track@scanline:3D Depth Scanline,0,2,0.85,0.01
// --track@rim:3D Depth Rim,0,3,1.35,0.01
// --track@shell_wave:TSL Mesh Wave,0,0.08,0.022,0.001
// --track@shell_glow:TSL Fresnel Shell,0,2.5,1.15,0.01
import * as THREE from 'three/webgpu';
import {
  Fn,
  abs,
  clamp,
  cos,
  dot,
  float,
  length,
  max,
  mix,
  normalLocal,
  normalView,
  positionLocal,
  positionViewDirection,
  positionWorld,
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

export const TITLE = 'TSL 3D Fusion (IBL Depth + Mesh)';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = true;
export const NEEDS_CAMERA = true;
export const NEEDS_MESH = true;

let renderer = null;
let bgScene = null;
let bgCam = null;
let bgMesh = null;
let meshScene = null;
let meshCam = null;
let meshObj = null;
let meshGeo = null;
let lastMeshVersion = -1;
let lastW = 0;
let lastH = 0;

let inputExtTex = null;
let depthExtTex = null;
let lastInputGpu = null;
let lastDepthGpu = null;

const uTime = uniform(0.0);
const uScanline = uniform(0.85);
const uRim = uniform(1.35);
const uShellWave = uniform(0.022);
const uShellGlow = uniform(1.15);
const uTexel = uniform(new THREE.Vector2(1 / 512, 1 / 512));

function buildBgMaterial(inTex, depTex) {
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = true;
  mat.depthTest = false;
  mat.depthWrite = false;

  const sampleUv = vec2(uv().x, float(1.0).sub(uv().y));
  const src = texture(inTex, sampleUv);
  const dep = texture(depTex, sampleUv);

  // Neighbor depth gradient highlights true 3D extruded silhouettes & bevels.
  const dR = texture(depTex, sampleUv.add(vec2(uTexel.x.mul(2.0), 0.0))).r;
  const dL = texture(depTex, sampleUv.sub(vec2(uTexel.x.mul(2.0), 0.0))).r;
  const dU = texture(depTex, sampleUv.add(vec2(0.0, uTexel.y.mul(2.0)))).r;
  const dD = texture(depTex, sampleUv.sub(vec2(0.0, uTexel.y.mul(2.0)))).r;
  const depthEdge = clamp(
    abs(dR.sub(dL)).add(abs(dU.sub(dD))).mul(18.0),
    0.0,
    1.0,
  );

  // 3D depth-space holographic scanlines travelling along Z from Filament's depth buffer.
  const linZ = dep.r;
  const hit = smoothstep(0.1, 0.9, dep.a);
  const wave = pow(
    sin(linZ.mul(95.0).sub(uTime.mul(5.5))).mul(0.5).add(0.5),
    float(4.0),
  );
  const scanColor = mix(
    vec3(0.05, 0.92, 1.0),
    vec3(1.0, 0.22, 0.78),
    sin(linZ.mul(18.0).add(uTime.mul(2.2))).mul(0.5).add(0.5),
  );
  const rimColor = mix(
    vec3(0.15, 0.95, 1.0),
    vec3(1.0, 0.82, 0.25),
    cos(uv().y.mul(6.28).sub(uTime.mul(2.0))).mul(0.5).add(0.5),
  );

  const enhanced = src.rgb
    .add(scanColor.mul(wave).mul(uScanline).mul(hit).mul(0.28))
    .add(rimColor.mul(depthEdge).mul(uRim).mul(hit).mul(0.55));
  const outAlpha = clamp(max(src.a, depthEdge.mul(hit).mul(0.75)), 0.0, 1.0);

  mat.colorNode = enhanced;
  mat.opacityNode = outAlpha;
  return mat;
}

function buildShellMaterial() {
  const mat = new THREE.MeshBasicNodeMaterial();
  mat.transparent = true;
  mat.depthTest = true;
  mat.depthWrite = false;
  mat.blending = THREE.AdditiveBlending;
  mat.side = THREE.DoubleSide;

  // Pattern B: real 3D TSL vertex displacement on the live extruded geometry.
  const ripple = sin(
    positionLocal.y.mul(16.0).add(positionLocal.x.mul(10.0)).sub(uTime.mul(6.2831853)),
  ).mul(0.5).add(0.5);
  const pulse = uShellWave.mul(float(0.25).add(ripple.mul(1.0)));
  mat.positionNode = positionLocal.add(normalLocal.mul(pulse));

  // Grazing-angle 3D Fresnel aura so the Filament IBL core & ASCII text stay crisp
  // while the undulating 3D TSL shell glows vibrantly around the extruded silhouette.
  const ndotv = abs(dot(normalView.normalize(), positionViewDirection.normalize()));
  const fresnel = pow(float(1.0).sub(clamp(ndotv, 0.0, 1.0)), float(3.2));
  const band = sin(
    positionWorld.y.mul(14.0).add(positionWorld.z.mul(18.0)).sub(uTime.mul(6.2831853)),
  ).mul(0.5).add(0.5);
  const colA = vec3(0.08, 0.88, 1.0);
  const colB = vec3(1.0, 0.18, 0.78);
  const colC = vec3(1.0, 0.82, 0.22);
  const irid = mix(mix(colA, colB, band), colC, pow(fresnel, float(1.4)));

  mat.colorNode = irid.mul(float(0.18).add(fresnel.mul(1.65))).mul(uShellGlow);
  mat.opacityNode = clamp(
    fresnel.mul(0.75).add(band.mul(0.06)).mul(uShellGlow),
    0.0,
    0.85,
  );
  return mat;
}

export async function setup(ctx) {
  renderer = new THREE.WebGPURenderer({
    canvas: ctx.canvas,
    antialias: false,
    alpha: true,
  });
  renderer.setPixelRatio(1);
  renderer.setSize(ctx.width || 512, ctx.height || 512, false);
  renderer.autoClear = false;
  renderer.setClearColor(0x000000, 0);
  await renderer.init();

  bgScene = new THREE.Scene();
  bgCam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 1);

  meshScene = new THREE.Scene();
  meshCam = new THREE.PerspectiveCamera(45, 1, 0.05, 100);
  meshCam.matrixAutoUpdate = false;

  meshGeo = new THREE.BufferGeometry();
  meshObj = new THREE.Mesh(meshGeo, buildShellMaterial());
  meshObj.matrixAutoUpdate = false;
  meshObj.frustumCulled = false;
  meshObj.visible = false;
  meshScene.add(meshObj);
}

function syncExternalTextures(ctx) {
  if (!ctx.inputTexture || !ctx.depthTexture) return false;
  if (ctx.inputTexture !== lastInputGpu || ctx.depthTexture !== lastDepthGpu) {
    lastInputGpu = ctx.inputTexture;
    lastDepthGpu = ctx.depthTexture;
    inputExtTex = new THREE.ExternalTexture(ctx.inputTexture);
    depthExtTex = new THREE.ExternalTexture(ctx.depthTexture);
    if (bgMesh) {
      bgScene.remove(bgMesh);
      bgMesh.material.dispose();
    }
    bgMesh = new THREE.Mesh(
      new THREE.PlaneGeometry(2, 2),
      buildBgMaterial(inputExtTex, depthExtTex),
    );
    bgMesh.frustumCulled = false;
    bgScene.add(bgMesh);
  }
  return true;
}

function syncMesh(ctx) {
  const m = ctx.mesh;
  if (!m || !m.position || m.vertexCount === 0) {
    meshObj.visible = false;
    return;
  }
  if (m.version !== lastMeshVersion) {
    lastMeshVersion = m.version;
    const nextGeo = new THREE.BufferGeometry();
    nextGeo.setAttribute('position', new THREE.BufferAttribute(m.position, 3));
    nextGeo.setAttribute('normal', new THREE.BufferAttribute(m.normal, 3));
    nextGeo.setAttribute('uv', new THREE.BufferAttribute(m.uv, 2));
    if (m.index && m.indexCount > 0) {
      nextGeo.setIndex(new THREE.BufferAttribute(m.index, 1));
    }
    meshObj.geometry = nextGeo;
    if (meshGeo) meshGeo.dispose();
    meshGeo = nextGeo;
  }
  if (m.modelMatrix) {
    meshObj.matrix.fromArray(m.modelMatrix);
    meshObj.matrixWorld.copy(meshObj.matrix);
  }
  meshObj.visible = true;
}

export function render(ctx) {
  const w = ctx.width || 512;
  const h = ctx.height || 512;
  if (w !== lastW || h !== lastH) {
    renderer.setSize(w, h, false);
    uTexel.value.set(1 / w, 1 / h);
    lastW = w;
    lastH = h;
  }

  const p = ctx.params || {};
  uTime.value = ctx.time || 0;
  uScanline.value = p.scanline ?? 0.85;
  uRim.value = p.rim ?? 1.35;
  uShellWave.value = p.shell_wave ?? 0.022;
  uShellGlow.value = p.shell_glow ?? 1.15;

  if (ctx.camera && Array.isArray(ctx.camera.view) && ctx.camera.view.length === 16) {
    meshCam.fov = ctx.camera.fov || 45;
    meshCam.aspect = ctx.camera.aspect || (w / h);
    meshCam.near = ctx.camera.near || 0.05;
    meshCam.far = ctx.camera.far || 100;
    meshCam.updateProjectionMatrix();
    meshCam.matrixWorldInverse.fromArray(ctx.camera.view);
    meshCam.matrixWorld.copy(meshCam.matrixWorldInverse).invert();
  }

  const hasBg = syncExternalTextures(ctx);
  syncMesh(ctx);

  renderer.clear();
  if (hasBg && bgMesh) {
    renderer.render(bgScene, bgCam);
  }
  if (meshObj && meshObj.visible) {
    renderer.render(meshScene, meshCam);
  }
}
