// Zero-copy WebGPU / Three.js TSL worker powered directly by Google Dawn's official dawn.node
// (W3C WebIDL generated) running on Node.js with multi-instance multiplexing over one shared WGPUDevice.
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { builtinModules, createRequire, registerHooks } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const _proc = process;
const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const selfUrl = pathToFileURL(__filename).href;
const repoRoot = path.resolve(__dirname, '..', '..');

// Isolate JSON-lines protocol on stdout fd 1 while routing script console output to stderr.
function sendJson(obj) {
  fs.writeSync(1, JSON.stringify(obj) + '\n');
}
_proc.stdout.write = _proc.stderr.write.bind(_proc.stderr);
console.log = (...args) => console.error(...args);
// Prevent an unhandled async error in one multiplexed layer script from crashing the shared worker.
_proc.on('unhandledRejection', (reason) => {
  console.error('[motolii:dawn_worker] unhandledRejection:', reason && reason.stack ? reason.stack : reason);
});

// Resolve bare Three.js specifiers directly to Motolii's vendored engine/third_party/js/three/,
// and block user scripts from importing Node.js built-in modules (fs, child_process, net, etc.).
const threeDir = _proc.env.MOTOLII_THREE_DIR
  || path.join(repoRoot, 'engine', 'third_party', 'js', 'three');
const blockedBuiltins = new Set(builtinModules.flatMap((m) => [m, 'node:' + m]));

// Fail closed if Node does not support synchronous module.registerHooks.
if (typeof registerHooks !== 'function') {
  sendJson({ ok: false, error: 'Node.js v22.15+ with module.registerHooks is required' });
  _proc.exit(1);
}
const virtualGuiSpecifiers = new Set([
  'lil-gui',
  'dat.gui',
  'tweakpane',
  'three/addons/libs/lil-gui.module.min.js',
]);
const virtualOrbitSpecifiers = new Set([
  'three/addons/controls/OrbitControls.js',
  'three/examples/jsm/controls/OrbitControls.js',
]);
registerHooks({
  resolve(specifier, context, nextResolve) {
    if (specifier === 'motolii-internal:three-webgpu-raw' &&
        context.parentURL === 'motolii-virtual:three-webgpu') {
      return { url: pathToFileURL(path.join(threeDir, 'three.webgpu.js')).href, shortCircuit: true };
    }
    const isHttp = /^https?:\/\//i.test(specifier);
    const cleanSpec = specifier.split(/[?#]/)[0];
    if (specifier === 'three/webgpu' ||
        (isHttp && /three\.webgpu(?:\.min)?\.js$/i.test(cleanSpec))) {
      return { url: 'motolii-virtual:three-webgpu', shortCircuit: true };
    }
    if (specifier === 'three/tsl' ||
        (isHttp && /three\.tsl(?:\.min)?\.js$/i.test(cleanSpec))) {
      return { url: pathToFileURL(path.join(threeDir, 'three.tsl.js')).href, shortCircuit: true };
    }
    if (specifier === 'three' ||
        (isHttp && /three\.(?:module|core)(?:\.min)?\.js$/i.test(cleanSpec))) {
      return { url: pathToFileURL(path.join(threeDir, 'three.core.js')).href, shortCircuit: true };
    }
    if ((isHttp || specifier.startsWith('three/')) && cleanSpec.endsWith('/BufferGeometryUtils.js')) {
      return { url: pathToFileURL(path.join(threeDir, 'BufferGeometryUtils.js')).href, shortCircuit: true };
    }
    if ((isHttp || specifier.startsWith('three/')) && cleanSpec.endsWith('/RoundedBoxGeometry.js')) {
      return { url: pathToFileURL(path.join(threeDir, 'RoundedBoxGeometry.js')).href, shortCircuit: true };
    }
    if (virtualGuiSpecifiers.has(specifier)) {
      return { url: 'motolii-virtual:gui', shortCircuit: true };
    }
    if (virtualOrbitSpecifiers.has(specifier)) {
      return { url: 'motolii-virtual:orbit-controls', shortCircuit: true };
    }
    if (context.parentURL && context.parentURL !== selfUrl && blockedBuiltins.has(specifier)) {
      throw new Error(`Blocked Node built-in module import from effect script: ${specifier}`);
    }
    return nextResolve(specifier, context);
  },
  load(url, context, nextLoad) {
    if (url === 'motolii-virtual:three-webgpu') {
      return {
        format: 'module',
        shortCircuit: true,
        source: `
          export * from 'motolii-internal:three-webgpu-raw';
          import { WebGPURenderer as _MotoliiBaseWebGPURenderer } from 'motolii-internal:three-webgpu-raw';
          export class WebGPURenderer extends _MotoliiBaseWebGPURenderer {
            constructor(params = {}) {
              const hooks = globalThis.__motoliiThreeHooks;
              const origAlpha = params && params.alpha;
              const wrapped = Object.assign({}, params, {
                canvas: (params && params.canvas) || (hooks ? hooks.getCanvas() : globalThis.canvas),
                antialias: false,
                alpha: true,
              });
              super(wrapped);
              this.__motoliiScriptAlpha = origAlpha;
              this.__motoliiInitPromise = null;
              this.__motoliiInitPending = false;
              this.__motoliiLoopCb = null;
              this.__motoliiLastW = 0;
              this.__motoliiLastH = 0;
              if (hooks) hooks.registerRenderer(this);
            }
            init() {
              if (!this.__motoliiInitPromise) {
                this.__motoliiInitPending = true;
                this.__motoliiInitPromise = super.init().then(
                  (res) => { this.__motoliiInitPending = false; return res; },
                  (err) => { this.__motoliiInitPending = false; this.__motoliiInitPromise = null; throw err; },
                );
              }
              return this.__motoliiInitPromise;
            }
            setAnimationLoop(cb) {
              this.__motoliiLoopCb = typeof cb === 'function' ? cb : null;
              return Promise.resolve();
            }
            render(scene, camera) {
              const hooks = globalThis.__motoliiThreeHooks;
              const isMainPass = typeof this.getRenderTarget === 'function'
                ? this.getRenderTarget() === null
                : true;
              if (!hooks || !isMainPass) {
                return super.render(scene, camera);
              }
              return hooks.withRenderOverrides(this, scene, camera, () => super.render(scene, camera));
            }
          }
        `,
      };
    }
    if (url === 'motolii-virtual:gui') {
      return {
        format: 'module',
        shortCircuit: true,
        source: `
          export class GUI {
            constructor() { return globalThis.motoliiGui; }
          }
          export const Pane = GUI;
          export default GUI;
        `,
      };
    }
    if (url === 'motolii-virtual:orbit-controls') {
      return {
        format: 'module',
        shortCircuit: true,
        source: `
          export class OrbitControls {
            constructor(camera) {
              this.camera = camera;
              this.target = { x: 0, y: 0, z: 0, set(x, y, z) { this.x = x; this.y = y; this.z = z; return this; } };
              this.enableDamping = false;
              this.autoRotate = false;
            }
            update() {}
            dispose() {}
            addEventListener() {}
            removeEventListener() {}
          }
          export default OrbitControls;
        `,
      };
    }
    return nextLoad(url, context);
  },
});

// Locate Google Dawn's compiled dawn.node addon beside libmotolii.
function findDawnNode() {
  const candidates = [
    _proc.env.MOTOLII_DAWN_NODE,
    path.join(repoRoot, 'engine', 'out', 'dawn.node'),
  ].filter(Boolean);
  for (const p of candidates) {
    if (fs.existsSync(p)) return p;
  }
  throw new Error('dawn.node not found (searched: ' + candidates.join(', ') + ')');
}

const require = createRequire(import.meta.url);
const dawn = require(findDawnNode());

// Lazily locate Google ANGLE's compiled angle.node addon for native WebGL 1/2.
let angleAddon = null;
function loadAngleAddon() {
  if (angleAddon) return angleAddon;
  const candidates = [
    _proc.env.MOTOLII_ANGLE_NODE,
    path.join(repoRoot, 'engine', 'out', 'angle.node'),
  ].filter(Boolean);
  for (const p of candidates) {
    if (fs.existsSync(p)) {
      angleAddon = require(p);
      if (angleAddon.WebGL2RenderingContext) {
        globalThis.WebGL2RenderingContext = angleAddon.WebGL2RenderingContext;
        globalThis.WebGLRenderingContext = angleAddon.WebGL2RenderingContext;
      }
      return angleAddon;
    }
  }
  throw new Error('angle.node not found (searched: ' + candidates.join(', ') + ')');
}

// Install official W3C WebGPU globals from dawn.node onto globalThis.
Object.assign(globalThis, dawn.globals);
if (!globalThis.GPURenderBundleEncoder) {
  globalThis.GPURenderBundleEncoder = class GPURenderBundleEncoder {};
}

const { host: hostHandle, device } = dawn.createHostDevice();
// Multiple layer instances share one WGPUDevice; prevent renderer.dispose() or user scripts from destroying it.
if (device) {
  try {
    Object.defineProperty(device, 'destroy', {
      value() {},
      writable: false,
      configurable: false,
    });
  } catch {
    try { device.destroy = () => {}; } catch {}
  }
}
if (device && typeof device.addEventListener === 'function') {
  device.addEventListener('uncapturederror', (ev) => {
    const msg = ev?.error?.message || String(ev?.error || ev);
    console.error('[dawn_webgpu_runner] WebGPU validation error:', msg);
  });
}

// Shared readback staging buffer across instances (serialized by command queue).
let readbackBuf = null;
let readbackBufSize = 0;

// Expose navigator.gpu returning our shared IOSurface-capable Dawn device.
const adapterProxy = {
  features: device.features,
  limits: device.limits,
  info: device.adapterInfo || {},
  async requestDevice() { return device; },
};
const gpuProxy = {
  async requestAdapter() { return adapterProxy; },
  getPreferredCanvasFormat() { return 'bgra8unorm'; },
};
Object.defineProperty(globalThis, 'navigator', {
  value: { gpu: gpuProxy, userAgent: 'MotoliiDawnWorker' },
  configurable: true,
});

// Lightweight dat.GUI / lil-gui / Tweakpane collector so unaltered demos expose sliders.
class MotoliiGui {
  constructor() { this.controls = []; }
  add(target, prop, minOrOpts, max, step) {
    const cur = target[prop];
    let def;
    if (Array.isArray(minOrOpts)) {
      const idx = Math.max(0, minOrOpts.indexOf(String(cur ?? '')));
      def = { kind: 'select', name: prop, label: prop, choices: minOrOpts.map(String), default: idx };
    } else if (typeof cur === 'boolean') {
      def = { kind: 'check', name: prop, label: prop, default: cur ? 1 : 0 };
    } else {
      const num = Number(cur ?? 0);
      const lo = typeof minOrOpts === 'number' ? minOrOpts : 0;
      const hi = typeof max === 'number' ? max : Math.max(1, num * 2);
      def = { kind: 'track', name: prop, label: prop, min: lo, max: hi, default: num, step: typeof step === 'number' ? step : 0 };
    }
    const bound = { def, target, prop, onChange: [] };
    this.controls.push(bound);
    const h = {
      name(l) { bound.def.label = l; return h; },
      min(v) { bound.def.min = v; return h; },
      max(v) { bound.def.max = v; return h; },
      step(v) { bound.def.step = v; return h; },
      listen() { return h; },
      onChange(fn) { bound.onChange.push(fn); return h; },
      onFinishChange(fn) { bound.onChange.push(fn); return h; },
    };
    return h;
  }
  addColor(target, prop) {
    const raw = String(target[prop] ?? '#ffffff').replace(/^#/, '');
    const bound = {
      def: { kind: 'color', name: prop, label: prop, default: raw.length === 6 ? raw : 'ffffff' },
      target, prop, onChange: [],
    };
    this.controls.push(bound);
    const h = {
      name(l) { bound.def.label = l; return h; },
      onChange(fn) { bound.onChange.push(fn); return h; },
    };
    return h;
  }
  addBinding(target, prop, opts) {
    const choices = opts && opts.options ? Object.keys(opts.options) : undefined;
    const h = choices ? this.add(target, prop, choices)
                      : this.add(target, prop, opts?.min, opts?.max, opts?.step);
    if (opts?.label) h.name(opts.label);
    return { on(_ev, fn) { h.onChange(v => fn({ value: v })); } };
  }
  addFolder() { return this; }
  applyParams(params) {
    for (const c of this.controls) {
      if (c.def.kind === 'color') {
        const r = Math.round(params[c.def.name + '_r'] ?? 255);
        const g = Math.round(params[c.def.name + '_g'] ?? 255);
        const b = Math.round(params[c.def.name + '_b'] ?? 255);
        const hex = '#' + [r, g, b].map(x => Math.max(0, Math.min(255, x)).toString(16).padStart(2, '0')).join('');
        if (c.target[c.prop] !== hex) {
          c.target[c.prop] = hex;
          for (const fn of c.onChange) fn(hex);
        }
        continue;
      }
      if (!(c.def.name in params)) continue;
      const raw = params[c.def.name];
      let next = raw;
      if (c.def.kind === 'check') next = raw !== 0;
      else if (c.def.kind === 'select' && c.def.choices) {
        const idx = Math.max(0, Math.min(c.def.choices.length - 1, Math.round(raw)));
        next = c.def.choices[idx];
      }
      if (c.target[c.prop] !== next) {
        c.target[c.prop] = next;
        for (const fn of c.onChange) fn(next);
      }
    }
  }
}

// Per-layer isolated runtime context sharing the same V8 isolate and WGPUDevice.
const FULLSCREEN_VS_WGSL = `
struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}
`;
let sharedFullscreenVs = null;
let sharedLinearSampler = null;
let sharedDummyTex = null;
let sharedShaderBgl = null;
let sharedShaderPl = null;
function ensureShaderHelpers() {
  if (!sharedFullscreenVs) {
    sharedFullscreenVs = device.createShaderModule({ code: FULLSCREEN_VS_WGSL });
  }
  if (!sharedLinearSampler) {
    sharedLinearSampler = device.createSampler({
      magFilter: 'linear',
      minFilter: 'linear',
      addressModeU: 'clamp-to-edge',
      addressModeV: 'clamp-to-edge',
    });
  }
  if (!sharedDummyTex) {
    sharedDummyTex = device.createTexture({
      size: [1, 1, 1],
      format: 'rgba8unorm',
      usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    device.queue.writeTexture({ texture: sharedDummyTex }, new Uint8Array([0, 0, 0, 0]), { bytesPerRow: 4 }, [1, 1, 1]);
  }
  if (!sharedShaderBgl) {
    sharedShaderBgl = device.createBindGroupLayout({
      entries: [
        { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
        { binding: 1, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
        { binding: 2, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      ],
    });
    sharedShaderPl = device.createPipelineLayout({ bindGroupLayouts: [sharedShaderBgl] });
  }
}

function createInstance(id, scriptPath) {
  const inst = {
    id,
    scriptPath,
    userMod: null,
    reloadSeq: 0,
    gui: new MotoliiGui(),
    rafQueue: [],
    threeRenderers: [],
    hasThreeScene: false,
    currentParams: {},
    currentSyncCamera: null,
    isStandaloneLoop: false,
    currentOutputTexture: null,
    fallbackOutputTex: null,
    fallbackW: 0,
    fallbackH: 0,
    shmInputTex: null,
    shmInputW: 0,
    shmInputH: 0,
    shaderDepthTex: null,
    shaderDepthW: 0,
    shaderDepthH: 0,
    shaderPipelines: new Map(),
    cachedMesh: null,
    canvas: null,
    webgpuContext: null,
    webglContext: null,
    usesWebGl: false,
    boundIosurfaceId: 0,
  };
  inst.ensureWebGlContext = (opts) => {
    if (!inst.webglContext) {
      const angle = loadAngleAddon();
      inst.webglContext = angle.createContext(
        inst.canvas.width || 512,
        inst.canvas.height || 512,
        opts || { alpha: true, depth: true, antialias: false, premultipliedAlpha: false },
      );
      inst.webglContext.canvas = inst.canvas;
    }
    inst.usesWebGl = true;
    return inst.webglContext;
  };
  inst.ensureFallbackTarget = (w, h) => {
    if (inst.fallbackOutputTex && inst.fallbackW === w && inst.fallbackH === h) {
      return inst.fallbackOutputTex;
    }
    if (inst.fallbackOutputTex) inst.fallbackOutputTex.destroy();
    inst.fallbackOutputTex = device.createTexture({
      size: [w, h, 1],
      format: 'bgra8unorm',
      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC | GPUTextureUsage.TEXTURE_BINDING,
    });
    inst.fallbackW = w;
    inst.fallbackH = h;
    return inst.fallbackOutputTex;
  };
  inst.ensureShmInput = (w, h, shmPath, inOffset) => {
    if (!inst.shmInputTex || inst.shmInputW !== w || inst.shmInputH !== h) {
      if (inst.shmInputTex) inst.shmInputTex.destroy();
      inst.shmInputTex = device.createTexture({
        size: [w, h, 1],
        format: 'rgba8unorm',
        usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
      });
      inst.shmInputW = w;
      inst.shmInputH = h;
    }
    const pxBytes = w * h * 4;
    const buf = Buffer.allocUnsafe(pxBytes);
    const fd = fs.openSync(shmPath, 'r');
    try {
      fs.readSync(fd, buf, 0, pxBytes, Number(inOffset || 0));
    } finally {
      fs.closeSync(fd);
    }
    device.queue.writeTexture({ texture: inst.shmInputTex }, buf, { bytesPerRow: w * 4, rowsPerImage: h }, [w, h, 1]);
    return inst.shmInputTex;
  };
  inst.ensureShaderDepth = (w, h) => {
    if (!inst.shaderDepthTex || inst.shaderDepthW !== w || inst.shaderDepthH !== h) {
      if (inst.shaderDepthTex) inst.shaderDepthTex.destroy();
      inst.shaderDepthTex = device.createTexture({
        size: [w, h, 1],
        format: 'r32float',
        usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
      });
      inst.shaderDepthW = w;
      inst.shaderDepthH = h;
    }
    return inst.shaderDepthTex;
  };
  inst.webgpuContext = {
    configure() {},
    unconfigure() {},
    getCurrentTexture() {
      return inst.currentOutputTexture || inst.ensureFallbackTarget(inst.canvas.width, inst.canvas.height);
    },
  };
  inst.canvas = {
    id: 'canvas',
    tagName: 'CANVAS',
    width: 512,
    height: 512,
    clientWidth: 512,
    clientHeight: 512,
    style: {},
    addEventListener() {},
    removeEventListener() {},
    getContext(kind, opts) {
      if (kind === 'webgpu') return inst.webgpuContext;
      if (kind === 'webgl2' || kind === 'webgl' || kind === 'experimental-webgl') {
        return inst.ensureWebGlContext(opts);
      }
      return null;
    },
    getBoundingClientRect() {
      return {
        x: 0, y: 0,
        width: this.width, height: this.height,
        left: 0, top: 0, right: this.width, bottom: this.height,
      };
    },
  };
  return inst;
}

let activeInst = createInstance('__boot__', '');

function activateInstance(inst) {
  activeInst = inst;
  globalThis.canvas = inst.canvas;
  globalThis.motoliiGui = inst.gui;
  globalThis.innerWidth = inst.canvas.width;
  globalThis.innerHeight = inst.canvas.height;
}

globalThis.window = globalThis;
globalThis.self = globalThis;
globalThis.devicePixelRatio = 1;
globalThis.innerWidth = 512;
globalThis.innerHeight = 512;
globalThis.addEventListener = () => {};
globalThis.removeEventListener = () => {};
globalThis.canvas = activeInst.canvas;
globalThis.MotoliiGui = MotoliiGui;
globalThis.motoliiGui = activeInst.gui;
Object.defineProperty(globalThis, '__motoliiThreeHooks', {
  value: Object.freeze({
    getCanvas() { return activeInst.canvas; },
    registerRenderer(r) {
      activeInst.hasThreeScene = true;
      if (!activeInst.threeRenderers.includes(r)) {
        activeInst.threeRenderers.push(r);
      }
    },
    withRenderOverrides(renderer, scene, camera, doRender) {
      const p = activeInst.currentParams || {};
      const sceneBg = Number(p.scene_bg ?? 0);
      const syncCam = Number(p.sync_camera ?? 0) > 0.5;
      const prevBg = scene ? scene.background : undefined;
      const prevBgNode = scene && 'backgroundNode' in scene ? scene.backgroundNode : undefined;
      const hasClearAlpha = typeof renderer.getClearAlpha === 'function'
        && typeof renderer.setClearAlpha === 'function';
      const prevAlpha = hasClearAlpha ? renderer.getClearAlpha() : 1;

      if (syncCam && activeInst.currentSyncCamera && camera) {
        if (!camera.__motoliiSavedCam) {
          camera.__motoliiSavedCam = {
            matrixAutoUpdate: camera.matrixAutoUpdate,
            matrix: camera.matrix?.clone ? camera.matrix.clone() : null,
            matrixWorld: camera.matrixWorld?.clone ? camera.matrixWorld.clone() : null,
            matrixWorldInverse: camera.matrixWorldInverse?.clone ? camera.matrixWorldInverse.clone() : null,
            position: camera.position?.clone ? camera.position.clone() : null,
            quaternion: camera.quaternion?.clone ? camera.quaternion.clone() : null,
            projectionMatrix: camera.projectionMatrix?.clone ? camera.projectionMatrix.clone() : null,
            projectionMatrixInverse: camera.projectionMatrixInverse?.clone ? camera.projectionMatrixInverse.clone() : null,
          };
        }
        activeInst.currentSyncCamera(camera);
      } else if (camera) {
        if (camera.__motoliiSavedCam) {
          const saved = camera.__motoliiSavedCam;
          camera.__motoliiSavedCam = null;
          camera.matrixAutoUpdate = saved.matrixAutoUpdate;
          if (saved.position && camera.position?.copy) camera.position.copy(saved.position);
          if (saved.quaternion && camera.quaternion?.copy) camera.quaternion.copy(saved.quaternion);
          if (saved.matrix && camera.matrix?.copy) camera.matrix.copy(saved.matrix);
          if (saved.matrixWorld && camera.matrixWorld?.copy) camera.matrixWorld.copy(saved.matrixWorld);
          if (saved.matrixWorldInverse && camera.matrixWorldInverse?.copy) camera.matrixWorldInverse.copy(saved.matrixWorldInverse);
          if (saved.projectionMatrix && camera.projectionMatrix?.copy) camera.projectionMatrix.copy(saved.projectionMatrix);
          if (saved.projectionMatrixInverse && camera.projectionMatrixInverse?.copy) camera.projectionMatrixInverse.copy(saved.projectionMatrixInverse);
        }
        if (activeInst.isStandaloneLoop && typeof camera.aspect === 'number') {
          const nextAspect = activeInst.canvas.width / Math.max(1, activeInst.canvas.height);
          if (Math.abs(camera.aspect - nextAspect) > 1e-4) {
            camera.aspect = nextAspect;
            if (typeof camera.updateProjectionMatrix === 'function') {
              camera.updateProjectionMatrix();
            }
          }
        }
      }

      if (sceneBg < 0.5) {
        if (scene && scene.background != null) scene.background = null;
        if (scene && 'backgroundNode' in scene && scene.backgroundNode != null) scene.backgroundNode = null;
        if (hasClearAlpha) renderer.setClearAlpha(0);
      } else if (renderer.__motoliiScriptAlpha === false && hasClearAlpha) {
        renderer.setClearAlpha(1);
      }

      try {
        return doRender();
      } finally {
        if (scene) {
          scene.background = prevBg;
          if ('backgroundNode' in scene) scene.backgroundNode = prevBgNode;
        }
        if (hasClearAlpha) renderer.setClearAlpha(prevAlpha);
      }
    },
  }),
  configurable: false,
  writable: false,
  enumerable: false,
});
globalThis.document = {
  getElementById(id) { return id === 'canvas' ? activeInst.canvas : null; },
  createElement(tag) {
    if (tag === 'canvas') return activeInst.canvas;
    return { style: {}, addEventListener() {}, removeEventListener() {} };
  },
  createElementNS(_ns, tag) { return this.createElement(tag); },
  body: { appendChild() {}, removeChild() {}, style: {} },
  addEventListener() {},
  removeEventListener() {},
};
globalThis.requestAnimationFrame = (cb) => {
  if (typeof cb === 'function') activeInst.rafQueue.push(cb);
  return activeInst.rafQueue.length;
};
globalThis.cancelAnimationFrame = () => {};

function parseHeaderComments(src) {
  let title = '';
  const params = [];
  const lines = src.split(/\r?\n/).slice(0, 80);
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (i === 0 && line.startsWith('// ')) {
      const colon = line.indexOf(':');
      if (colon > 3) title = line.slice(3, colon).trim();
    }
    const t = line.trim();
    if (!t.startsWith('//')) continue;
    const body = t.slice(2).trim();
    if (body.startsWith('@param ')) {
      const m = body.match(/^@param\s+([A-Za-z_][A-Za-z0-9_]*)\s+(-?\d*\.?\d+)\s+(-?\d*\.?\d+)\s+(-?\d*\.?\d+)(?:\s+(.+))?$/);
      if (m) {
        params.push({
          kind: 'track',
          name: m[1],
          label: (m[5] || m[1]).trim(),
          min: Number(m[2]),
          max: Number(m[3]),
          default: Number(m[4]),
          step: 0,
        });
      }
      continue;
    }
    if (!body.startsWith('--')) continue;
    const rest = body.slice(2);
    const at = rest.indexOf('@');
    const colon = rest.indexOf(':');
    if (at < 0 || colon < at) continue;
    const kind = rest.slice(0, at).trim();
    const name = rest.slice(at + 1, colon).trim();
    if (!name) continue;
    const parts = rest.slice(colon + 1).split(',').map(s => s.trim());
    const label = parts[0] || name;
    if (kind === 'track') {
      const min = parts[1] ? Number(parts[1]) : 0;
      const max = parts[2] ? Number(parts[2]) : 1;
      const def = parts[3] ? Number(parts[3]) : min;
      const step = parts[4] ? Number(parts[4]) : 0;
      params.push({ kind, name, label, min, max, default: def, step });
    } else if (kind === 'check') {
      const v = (parts[1] || '0').toLowerCase();
      params.push({ kind, name, label, default: (v === '1' || v === 'true' || v === 'yes' || v === 'on') ? 1 : 0 });
    } else if (kind === 'color') {
      const hex = (parts[1] || 'ffffff').replace(/^#/, '');
      params.push({ kind, name, label, default: hex.length === 6 ? hex : 'ffffff' });
    } else if (kind === 'select') {
      params.push({ kind, name, label, choices: parts.slice(1), default: 0 });
    } else if (kind === 'text') {
      params.push({ kind, name, label, default: parts[1] || '' });
    }
  }
  return { title, params };
}

// Zero-copy shared-surface slot LRU cache keyed by the host's surface (shared across instances):
// macOS IOSurfaceID ({ kind: 'iosurface', id }), Windows named DXGI NT handle ({ kind: 'dxgi', name }).
const surfaceSlots = new Map();
const activeSurfaceIds = new Set();
function acquireSurfaceSlot(obj, w, h, asInput) {
  if (!obj) return null;
  const isDxgi = obj.kind === 'dxgi' && typeof obj.name === 'string' && obj.name;
  if (!isDxgi && (obj.kind !== 'iosurface' || !obj.id)) return null;
  const id = isDxgi ? 'dxgi:' + obj.name : Number(obj.id);
  const sw = Number(obj.width || w);
  const sh = Number(obj.height || h);
  const existing = surfaceSlots.get(id);
  // Output slots already carry TextureBinding|RenderAttachment|CopySrc, so they
  // can be reused zero-copy as next-frame prevTexture inputs without re-importing.
  if (existing && existing.w === sw && existing.h === sh && (!existing.asInput || asInput)) {
    surfaceSlots.delete(id);
    surfaceSlots.set(id, existing);
    activeSurfaceIds.add(id);
    return existing;
  }
  if (existing) {
    if (activeSurfaceIds.has(id)) return null;
    dawn.releaseSurface(existing.slot);
    surfaceSlots.delete(id);
  }
  while (surfaceSlots.size >= 32) {
    let evicted = false;
    for (const [k, v] of surfaceSlots) {
      if (!activeSurfaceIds.has(k)) {
        dawn.releaseSurface(v.slot);
        surfaceSlots.delete(k);
        evicted = true;
        break;
      }
    }
    if (!evicted) break;
  }
  const imported = isDxgi
    ? dawn.importDXGI(hostHandle, obj.name, sw, sh, asInput)
    : dawn.importIOSurface(hostHandle, id, sw, sh, asInput);
  if (!imported) return null;
  const rec = { id, w: sw, h: sh, asInput, texture: imported.texture, slot: imported.slot };
  surfaceSlots.set(id, rec);
  activeSurfaceIds.add(id);
  return rec;
}

function loadMesh(inst, meshObj) {
  if (!meshObj || !meshObj.shmPath || !meshObj.vertexCount) return null;
  const ver = Number(meshObj.version || 0);
  if (!inst.cachedMesh || inst.cachedMesh.version !== ver) {
    const vcount = Number(meshObj.vertexCount);
    const icount = Number(meshObj.indexCount || 0);
    const posBytes = vcount * 12;
    const nrmBytes = vcount * 12;
    const uvBytes = vcount * 8;
    const idxBytes = icount * 4;
    const total = posBytes + nrmBytes + uvBytes + idxBytes;
    const raw = fs.readFileSync(meshObj.shmPath);
    if (raw.byteLength < total) return null;
    const ab = raw.buffer.slice(raw.byteOffset, raw.byteOffset + total);
    inst.cachedMesh = {
      version: ver,
      vertexCount: vcount,
      indexCount: icount,
      position: new Float32Array(ab, 0, vcount * 3),
      normal: new Float32Array(ab, posBytes, vcount * 3),
      uv: new Float32Array(ab, posBytes + nrmBytes, vcount * 2),
      index: icount > 0 ? new Uint32Array(ab, posBytes + nrmBytes + uvBytes, icount) : null,
      modelMatrix: new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
    };
  }
  if (Array.isArray(meshObj.model) && meshObj.model.length === 16) {
    inst.cachedMesh.modelMatrix.set(meshObj.model);
  }
  return inst.cachedMesh;
}

async function mapTextureReadback(tex, w, h, readFn) {
  const bpr = (w * 4 + 255) & ~255;
  const total = bpr * h;
  if (!readbackBuf || readbackBufSize < total) {
    if (readbackBuf) readbackBuf.destroy();
    readbackBuf = device.createBuffer({
      size: total,
      usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    });
    readbackBufSize = total;
  }
  const enc = device.createCommandEncoder();
  enc.copyTextureToBuffer({ texture: tex }, { buffer: readbackBuf, bytesPerRow: bpr, rowsPerImage: h }, [w, h, 1]);
  device.queue.submit([enc.finish()]);
  await readbackBuf.mapAsync(GPUMapMode.READ, 0, total);
  try {
    return readFn(new Uint8Array(readbackBuf.getMappedRange(0, total)), bpr);
  } finally {
    readbackBuf.unmap();
  }
}

function writeShmBytes(shmPath, bytes, offset) {
  const fd = fs.openSync(shmPath, 'r+');
  try {
    fs.writeSync(fd, bytes, 0, bytes.byteLength, Number(offset || 0));
  } finally {
    fs.closeSync(fd);
  }
}

async function readbackToShm(tex, w, h, shmPath, outOffset) {
  const rgba = await mapTextureReadback(tex, w, h, (src, bpr) => {
    const out = new Uint8Array(w * h * 4);
    for (let y = 0; y < h; y++) {
      const rowOff = y * bpr;
      const dstOff = y * w * 4;
      for (let x = 0; x < w; x++) {
        const s = rowOff + x * 4;
        const d = dstOff + x * 4;
        out[d] = src[s + 2];
        out[d + 1] = src[s + 1];
        out[d + 2] = src[s];
        out[d + 3] = src[s + 3];
      }
    }
    return out;
  });
  writeShmBytes(shmPath, rgba, outOffset);
}

async function readbackDepthToShm(depthSrc, w, h, shmPath, depthOutOffset) {
  if (!depthSrc || !shmPath || depthOutOffset < 0) return false;
  const count = w * h;
  let raw = null;
  if (depthSrc instanceof Float32Array) {
    const floats = depthSrc.length === count ? depthSrc : depthSrc.subarray(0, count);
    raw = new Uint8Array(floats.buffer, floats.byteOffset, floats.byteLength);
  } else {
    raw = await mapTextureReadback(depthSrc, w, h, (srcBytes, bpr) => {
      const outBytes = new Uint8Array(count * 4);
      const rowBytes = w * 4;
      for (let y = 0; y < h; y++) {
        outBytes.set(srcBytes.subarray(y * bpr, y * bpr + rowBytes), y * rowBytes);
      }
      return outBytes;
    });
  }
  writeShmBytes(shmPath, raw, depthOutOffset);
  return true;
}

const defaultScriptPath = _proc.argv[2] || '';

// Zero-copy surfaces: IOSurface on macOS, named DXGI handles on Windows (dawn.node importIOSurface / importDXGI).
const hasGpuSurface = _proc.platform === 'darwin' || _proc.platform === 'win32';

// Defense-in-depth: hide globalThis.process from user scripts (OS Seatbelt is
// the real security boundary, this removes casual access to getBuiltinModule/env).
Object.defineProperty(globalThis, 'process', {
  value: undefined,
  configurable: false,
  writable: false,
});

const instances = new Map();

function getOrCreateInstance(req) {
  const id = (req && typeof req.instance === 'string' && req.instance) ? req.instance : 'default';
  const scriptPath = (req && typeof req.script === 'string' && req.script) ? req.script : defaultScriptPath;
  let inst = instances.get(id);
  if (!inst) {
    if (!scriptPath) throw new Error('missing script path for instance: ' + id);
    inst = createInstance(id, scriptPath);
    instances.set(id, inst);
  } else if (scriptPath && inst.scriptPath !== scriptPath) {
    inst.scriptPath = scriptPath;
    if (inst.webglContext) {
      try { if (angleAddon) angleAddon.destroyContext(inst.webglContext); } catch {}
      inst.webglContext = null;
      inst.usesWebGl = false;
      inst.boundIosurfaceId = 0;
    }
    inst.userMod = null;
    inst.cachedMesh = null;
  }
  return inst;
}

function disposeThreeRenderers(inst) {
  if (!inst || !Array.isArray(inst.threeRenderers)) return;
  for (const r of inst.threeRenderers) {
    try {
      if (r && typeof r.dispose === 'function') r.dispose();
    } catch {}
  }
  inst.threeRenderers = [];
  inst.hasThreeScene = false;
}

function releaseInstance(id) {
  const inst = instances.get(id);
  if (!inst) return;
  disposeThreeRenderers(inst);
  if (inst.fallbackOutputTex) {
    inst.fallbackOutputTex.destroy();
    inst.fallbackOutputTex = null;
  }
  if (inst.shmInputTex) {
    inst.shmInputTex.destroy();
    inst.shmInputTex = null;
  }
  if (inst.shaderDepthTex) {
    inst.shaderDepthTex.destroy();
    inst.shaderDepthTex = null;
  }
  for (const rec of inst.shaderPipelines.values()) {
    if (rec.uBuf) rec.uBuf.destroy();
  }
  inst.shaderPipelines.clear();
  if (inst.webglContext) {
    try { if (angleAddon) angleAddon.destroyContext(inst.webglContext); } catch {}
    inst.webglContext = null;
    inst.usesWebGl = false;
    inst.boundIosurfaceId = 0;
  }
  inst.userMod = null;
  inst.cachedMesh = null;
  instances.delete(id);
}

async function loadScript(inst) {
  disposeThreeRenderers(inst);
  inst.gui = new MotoliiGui();
  inst.rafQueue = [];
  activateInstance(inst);
  const abs = path.resolve(inst.scriptPath);
  // Unique query per (instance, reloadSeq) isolates top-level script state across
  // layers while sharing V8's compiled module cache for three/webgpu and three/tsl.
  const url = pathToFileURL(abs).href + '?inst=' + encodeURIComponent(inst.id) + '&v=' + (++inst.reloadSeq);
  inst.userMod = await import(url);
  if (typeof inst.userMod.setup === 'function') {
    await inst.userMod.setup({
      device,
      gui: inst.gui,
      canvas: inst.canvas,
      width: inst.canvas.width,
      height: inst.canvas.height,
    });
  }
  // Await pending WebGPURenderer.init() promises (e.g. verbatim Three.js async init() IIFEs)
  // so lil-gui controls and setAnimationLoop callbacks are registered before describe/render.
  for (let pass = 0; pass < 3; pass++) {
    const pending = inst.threeRenderers
      .filter((r) => r.__motoliiInitPending && r.__motoliiInitPromise)
      .map((r) => r.__motoliiInitPromise);
    if (pending.length === 0) break;
    await Promise.allSettled(pending);
    await new Promise((resolve) => setTimeout(resolve, 0));
  }
}

function buildDescribe(inst) {
  const src = fs.readFileSync(inst.scriptPath, 'utf8');
  const header = parseHeaderComments(src);
  const params = [];
  const seen = new Set();
  for (const p of header.params) {
    seen.add(p.name);
    params.push(p);
  }
  if (inst.userMod && Array.isArray(inst.userMod.PARAMS)) {
    for (const p of inst.userMod.PARAMS) {
      if (p && p.name && !seen.has(p.name)) {
        seen.add(p.name);
        params.push(p);
      }
    }
  }
  for (const c of inst.gui.controls) {
    if (!seen.has(c.def.name)) {
      seen.add(c.def.name);
      params.push(c.def);
    }
  }
  if (inst.hasThreeScene) {
    if (!seen.has('scene_bg')) {
      seen.add('scene_bg');
      params.push({
        kind: 'select',
        name: 'scene_bg',
        label: 'Scene BG',
        choices: ['Transparent', 'Scene'],
        default: 0,
      });
    }
    if (!seen.has('sync_camera')) {
      seen.add('sync_camera');
      params.push({
        kind: 'check',
        name: 'sync_camera',
        label: 'Comp Camera',
        default: 0,
      });
    }
  }
  return {
    ok: true,
    title: (inst.userMod && typeof inst.userMod.TITLE === 'string' && inst.userMod.TITLE) || header.title || '',
    params,
    needsInput: inst.userMod && inst.userMod.NEEDS_INPUT !== undefined ? Boolean(inst.userMod.NEEDS_INPUT) : false,
    needsDepth: Boolean(inst.userMod && inst.userMod.NEEDS_DEPTH),
    outputsDepth: Boolean(inst.userMod && inst.userMod.OUTPUTS_DEPTH),
    needsCamera: Boolean(inst.hasThreeScene || (inst.userMod && inst.userMod.NEEDS_CAMERA)),
    needsMesh: Boolean(inst.userMod && inst.userMod.NEEDS_MESH),
    needsAudio: Boolean(inst.userMod && inst.userMod.NEEDS_AUDIO),
    needsScene: Boolean(inst.userMod && inst.userMod.NEEDS_SCENE),
    needsFeedback: Boolean(inst.userMod && inst.userMod.NEEDS_FEEDBACK),
    feedbackWindow: Math.max(0, Math.round(Number((inst.userMod && inst.userMod.FEEDBACK_WINDOW) || 0))),
    supportsAnalyze: Boolean(inst.userMod && typeof inst.userMod.analyze === 'function'),
    supportsGpuSurface: hasGpuSurface,
  };
}

async function handleRender(inst, req) {
  if (!inst.userMod) await loadScript(inst);
  const w = Number(req.width || 512);
  const h = Number(req.height || 512);
  if (inst.canvas.width !== w || inst.canvas.height !== h) {
    inst.canvas.width = inst.canvas.clientWidth = w;
    inst.canvas.height = inst.canvas.clientHeight = h;
    if (inst.webglContext) inst.webglContext.resize(w, h);
  }
  activateInstance(inst);
  if (!inst.usesWebGl && inst.scriptPath && inst.scriptPath.toLowerCase().endsWith('.webgl.js')) {
    inst.ensureWebGlContext();
  }

  // Native WebGL 1/2 path powered by Google ANGLE (angle.node) directly into host IOSurface.
  if (inst.usesWebGl && inst.webglContext) {
    const angle = loadAngleAddon();
    const gl = inst.webglContext;
    const gpuOutId = (req.gpuOut && req.gpuOut.kind === 'iosurface' && req.gpuOut.id)
      ? Number(req.gpuOut.id) : 0;
    let boundGpuOut = false;
    if (gpuOutId) {
      boundGpuOut = Boolean(angle.bindIOSurface(gl, gpuOutId, w, h));
      if (boundGpuOut) {
        inst.boundIosurfaceId = gpuOutId;
      } else if (inst.boundIosurfaceId) {
        angle.unbindIOSurface(gl);
        inst.boundIosurfaceId = 0;
        gl.resize(w, h);
      }
    } else if (inst.boundIosurfaceId) {
      angle.unbindIOSurface(gl);
      inst.boundIosurfaceId = 0;
      gl.resize(w, h);
    }
    const params = req.params || {};
    inst.gui.applyParams(params);
    const syncThreeCamera = (threeCam) => {
      const c = req.camera;
      if (!threeCam || !c || !Array.isArray(c.view) || c.view.length !== 16) return false;
      if (typeof c.near === 'number' && c.near > 0) threeCam.near = c.near;
      if (typeof c.far === 'number' && c.far > threeCam.near) threeCam.far = c.far;
      if (c.orthographic && threeCam.isOrthographicCamera) {
        const oh = (typeof c.orthoHeight === 'number' && c.orthoHeight > 0) ? c.orthoHeight : 2.0;
        const asp = (typeof c.aspect === 'number' && c.aspect > 0.05) ? c.aspect : (w / Math.max(1, h));
        threeCam.top = oh * 0.5;
        threeCam.bottom = -oh * 0.5;
        threeCam.left = -oh * 0.5 * asp;
        threeCam.right = oh * 0.5 * asp;
      } else {
        if (typeof c.fov === 'number' && c.fov > 1 && c.fov < 179) threeCam.fov = c.fov;
        if (typeof c.aspect === 'number' && c.aspect > 0.05) threeCam.aspect = c.aspect;
      }
      if (typeof threeCam.updateProjectionMatrix === 'function') threeCam.updateProjectionMatrix();
      if (Array.isArray(c.shift) && c.shift.length >= 2 && threeCam.projectionMatrix && Array.isArray(threeCam.projectionMatrix.elements)) {
        const sx = Number(c.shift[0]) || 0;
        const sy = Number(c.shift[1]) || 0;
        if (c.orthographic) {
          threeCam.projectionMatrix.elements[12] -= sx;
          threeCam.projectionMatrix.elements[13] -= sy;
        } else {
          threeCam.projectionMatrix.elements[8] -= sx;
          threeCam.projectionMatrix.elements[9] -= sy;
        }
        if (threeCam.projectionMatrixInverse && typeof threeCam.projectionMatrixInverse.copy === 'function') {
          threeCam.projectionMatrixInverse.copy(threeCam.projectionMatrix).invert();
        }
      }
      if (threeCam.matrixWorldInverse && typeof threeCam.matrixWorldInverse.fromArray === 'function') {
        threeCam.matrixWorldInverse.fromArray(c.view);
        if (threeCam.matrixWorld && typeof threeCam.matrixWorld.copy === 'function') {
          threeCam.matrixWorld.copy(threeCam.matrixWorldInverse).invert();
          if (threeCam.position && threeCam.quaternion && threeCam.scale && typeof threeCam.matrixWorld.decompose === 'function') {
            threeCam.matrixWorld.decompose(threeCam.position, threeCam.quaternion, threeCam.scale);
          }
        }
        threeCam.matrixAutoUpdate = false;
      }
      return true;
    };
    if (typeof inst.userMod.render === 'function') {
      await inst.userMod.render({
        gl,
        gui: inst.gui,
        canvas: inst.canvas,
        width: w,
        height: h,
        time: Number(req.time || 0),
        duration: Number(req.duration || 0),
        frame: Number(req.frame || 0),
        fps: Number(req.fps || 60),
        params,
        camera: req.camera || null,
        syncThreeCamera,
        audio: req.audio || null,
        scene: req.scene || { bodies: [] },
        hasInput: Boolean(req.hasInput),
      });
    } else {
      const q = inst.rafQueue;
      inst.rafQueue = [];
      const nowMs = Number(req.time || 0) * 1000;
      for (const fn of q) fn(nowMs);
    }
    if (boundGpuOut) {
      angle.flushToSurface(gl, true);
    } else if (req.shmPath) {
      const prevFb = gl.getParameter(gl.FRAMEBUFFER_BINDING);
      const prevPackAlign = gl.getParameter(gl.PACK_ALIGNMENT);
      const prevPbo = gl.PIXEL_PACK_BUFFER_BINDING
        ? gl.getParameter(gl.PIXEL_PACK_BUFFER_BINDING) : null;
      if (prevFb) gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      if (prevPbo) gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
      if (prevPackAlign !== 1) gl.pixelStorei(gl.PACK_ALIGNMENT, 1);
      const px = new Uint8Array(w * h * 4);
      try {
        gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, px);
      } finally {
        if (prevPackAlign !== 1) gl.pixelStorei(gl.PACK_ALIGNMENT, prevPackAlign);
        if (prevPbo) gl.bindBuffer(gl.PIXEL_PACK_BUFFER, prevPbo);
        if (prevFb) gl.bindFramebuffer(gl.FRAMEBUFFER, prevFb);
      }
      // Flip GL bottom-up pixels to top-down for SHM consumers.
      const rowBytes = w * 4;
      const topDown = new Uint8Array(px.byteLength);
      for (let y = 0; y < h; y++) {
        topDown.set(px.subarray((h - 1 - y) * rowBytes, (h - y) * rowBytes), y * rowBytes);
      }
      writeShmBytes(req.shmPath, topDown, req.outOffset);
    }
    return {
      ok: true,
      usedGpuOut: boundGpuOut,
      premultiplied: false,
      bottomUp: boundGpuOut,
      hasDepth: false,
    };
  }

  let outSlot = null;
  let inSlot = null;
  let depthSlot = null;
  let prevSlot = null;
  const begunSlots = [];
  let err = null;
  let pendingDepth = null;
  try {
    outSlot = acquireSurfaceSlot(req.gpuOut, w, h, false);
    inSlot = acquireSurfaceSlot(req.gpuIn, w, h, true);
    depthSlot = acquireSurfaceSlot(req.gpuDepthIn, w, h, true);
    prevSlot = acquireSurfaceSlot(req.gpuPrev, w, h, true);

    if (outSlot) { dawn.beginSurface(outSlot.slot, false); begunSlots.push(outSlot.slot); }
    if (inSlot) { dawn.beginSurface(inSlot.slot, true); begunSlots.push(inSlot.slot); }
    if (depthSlot) { dawn.beginSurface(depthSlot.slot, true); begunSlots.push(depthSlot.slot); }
    if (prevSlot) { dawn.beginSurface(prevSlot.slot, true); begunSlots.push(prevSlot.slot); }

    inst.currentOutputTexture = outSlot ? outSlot.texture : inst.ensureFallbackTarget(w, h);
    const mesh = loadMesh(inst, req.mesh);
    const params = req.params || {};
    inst.gui.applyParams(params);

    let inputTexForRender = inSlot ? inSlot.texture : null;
    if (!inputTexForRender && req.hasInput && req.shmPath) {
      inputTexForRender = inst.ensureShmInput(w, h, req.shmPath, req.inOffset);
    }
    const renderShader = ({ key, wgsl, uniforms, outputsDepth = false }) => {
      ensureShaderHelpers();
      const cacheKey = `${key || 'main'}|${outputsDepth ? 1 : 0}`;
      let rec = inst.shaderPipelines.get(cacheKey);
      if (!rec) {
        const fsMod = device.createShaderModule({ code: wgsl });
        const targets = [{ format: 'bgra8unorm' }];
        if (outputsDepth) targets.push({ format: 'r32float' });
        const pipeline = device.createRenderPipeline({
          layout: sharedShaderPl,
          vertex: { module: sharedFullscreenVs, entryPoint: 'vs_main' },
          fragment: { module: fsMod, entryPoint: 'fs_main', targets },
        });
        rec = { pipeline, uBuf: null, uSize: 0 };
        inst.shaderPipelines.set(cacheKey, rec);
      }
      const rawU = uniforms instanceof Float32Array
        ? uniforms
        : new Float32Array(Array.isArray(uniforms) ? uniforms : [0, 0, 0, 0]);
      const paddedBytes = Math.max(16, (rawU.byteLength + 15) & ~15);
      if (!rec.uBuf || rec.uSize < paddedBytes) {
        if (rec.uBuf) rec.uBuf.destroy();
        rec.uBuf = device.createBuffer({
          size: paddedBytes,
          usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
        });
        rec.uSize = paddedBytes;
      }
      const upload = new Uint8Array(paddedBytes);
      upload.set(new Uint8Array(rawU.buffer, rawU.byteOffset, rawU.byteLength));
      device.queue.writeBuffer(rec.uBuf, 0, upload);
      const bg = device.createBindGroup({
        layout: sharedShaderBgl,
        entries: [
          { binding: 0, resource: (inputTexForRender || sharedDummyTex).createView() },
          { binding: 1, resource: sharedLinearSampler },
          { binding: 2, resource: { buffer: rec.uBuf, size: paddedBytes } },
        ],
      });
      const outTex = inst.currentOutputTexture;
      const colorAttachments = [{
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0, g: 0, b: 0, a: 0 },
      }];
      let depthOutTex = null;
      if (outputsDepth) {
        depthOutTex = inst.ensureShaderDepth(w, h);
        colorAttachments.push({
          view: depthOutTex.createView(),
          loadOp: 'clear',
          storeOp: 'store',
          clearValue: { r: 0, g: 0, b: 0, a: 0 },
        });
      }
      const enc = device.createCommandEncoder();
      const pass = enc.beginRenderPass({ colorAttachments });
      pass.setPipeline(rec.pipeline);
      pass.setBindGroup(0, bg);
      pass.draw(3);
      pass.end();
      device.queue.submit([enc.finish()]);
      if (depthOutTex) pendingDepth = depthOutTex;
    };
    const syncThreeCamera = (threeCam) => {
      const c = req.camera;
      if (!threeCam || !c || !Array.isArray(c.view) || c.view.length !== 16) return false;
      if (typeof c.near === 'number' && c.near > 0) threeCam.near = c.near;
      if (typeof c.far === 'number' && c.far > threeCam.near) threeCam.far = c.far;
      if (c.orthographic && threeCam.isOrthographicCamera) {
        const oh = (typeof c.orthoHeight === 'number' && c.orthoHeight > 0) ? c.orthoHeight : 2.0;
        const asp = (typeof c.aspect === 'number' && c.aspect > 0.05) ? c.aspect : (w / Math.max(1, h));
        threeCam.top = oh * 0.5;
        threeCam.bottom = -oh * 0.5;
        threeCam.left = -oh * 0.5 * asp;
        threeCam.right = oh * 0.5 * asp;
      } else {
        if (typeof c.fov === 'number' && c.fov > 1 && c.fov < 179) threeCam.fov = c.fov;
        if (typeof c.aspect === 'number' && c.aspect > 0.05) threeCam.aspect = c.aspect;
      }
      if (typeof threeCam.updateProjectionMatrix === 'function') threeCam.updateProjectionMatrix();
      if (Array.isArray(c.shift) && c.shift.length >= 2 && threeCam.projectionMatrix && Array.isArray(threeCam.projectionMatrix.elements)) {
        const sx = Number(c.shift[0]) || 0;
        const sy = Number(c.shift[1]) || 0;
        if (c.orthographic) {
          threeCam.projectionMatrix.elements[12] -= sx;
          threeCam.projectionMatrix.elements[13] -= sy;
        } else {
          threeCam.projectionMatrix.elements[8] -= sx;
          threeCam.projectionMatrix.elements[9] -= sy;
        }
        if (threeCam.projectionMatrixInverse && typeof threeCam.projectionMatrixInverse.copy === 'function') {
          threeCam.projectionMatrixInverse.copy(threeCam.projectionMatrix).invert();
        }
      }
      if (threeCam.matrixWorldInverse && typeof threeCam.matrixWorldInverse.fromArray === 'function') {
        threeCam.matrixWorldInverse.fromArray(c.view);
        if (threeCam.matrixWorld && typeof threeCam.matrixWorld.copy === 'function') {
          threeCam.matrixWorld.copy(threeCam.matrixWorldInverse).invert();
          if (threeCam.position && threeCam.quaternion && threeCam.scale && typeof threeCam.matrixWorld.decompose === 'function') {
            threeCam.matrixWorld.decompose(threeCam.position, threeCam.quaternion, threeCam.scale);
          }
        }
        threeCam.matrixAutoUpdate = false;
      }
      return true;
    };
    inst.currentParams = params;
    inst.currentSyncCamera = syncThreeCamera;
    inst.isStandaloneLoop = false;
    if (typeof inst.userMod.render === 'function') {
      const res = await inst.userMod.render({
        device,
        gui: inst.gui,
        canvas: inst.canvas,
        width: w,
        height: h,
        time: Number(req.time || 0),
        duration: Number(req.duration || 0),
        frame: Number(req.frame || 0),
        fps: Number(req.fps || 60),
        params,
        camera: req.camera || null,
        syncThreeCamera,
        audio: req.audio || null,
        scene: req.scene || { bodies: [] },
        hasInput: Boolean(req.hasInput),
        inputTexture: inputTexForRender,
        depthTexture: depthSlot ? depthSlot.texture : null,
        prevTexture: prevSlot ? prevSlot.texture : null,
        feedbackReset: Boolean(req.feedbackReset),
        mesh,
        renderShader,
        writeDepth(src) { pendingDepth = src; },
      });
      if (!pendingDepth && res && typeof res === 'object') {
        if (res.depthTexture) pendingDepth = res.depthTexture;
        else if (res.depth) pendingDepth = res.depth;
      }
    } else {
      const nowMs = Number(req.time || 0) * 1000;
      let ranLoop = false;
      for (const r of inst.threeRenderers) {
        await r.init();
        if (r.__motoliiLastW !== w || r.__motoliiLastH !== h) {
          r.setSize(w, h, false);
          r.__motoliiLastW = w;
          r.__motoliiLastH = h;
        }
        if (typeof r.__motoliiLoopCb === 'function') {
          inst.isStandaloneLoop = true;
          await r.__motoliiLoopCb(nowMs);
          ranLoop = true;
        }
      }
      if (!ranLoop) {
        const q = inst.rafQueue;
        inst.rafQueue = [];
        for (const fn of q) await fn(nowMs);
      }
    }
    dawn.waitQueueDone(hostHandle);
  } catch (e) {
    err = e;
  } finally {
    for (const s of begunSlots) dawn.endSurface(s);
    activeSurfaceIds.clear();
  }

  if (err) throw err;

  if (!outSlot && req.shmPath) {
    await readbackToShm(inst.currentOutputTexture, w, h, req.shmPath, req.outOffset);
  }

  let hasDepth = false;
  if (pendingDepth && req.shmPath && Number(req.depthOutOffset ?? -1) >= 0) {
    hasDepth = await readbackDepthToShm(pendingDepth, w, h, req.shmPath, Number(req.depthOutOffset));
  }

  return {
    ok: true,
    usedGpuOut: Boolean(outSlot),
    premultiplied: false,
    hasDepth,
  };
}

function cleanupAll() {
  for (const id of Array.from(instances.keys())) releaseInstance(id);
  for (const s of surfaceSlots.values()) dawn.releaseSurface(s.slot);
  surfaceSlots.clear();
  if (readbackBuf) {
    readbackBuf.destroy();
    readbackBuf = null;
    readbackBufSize = 0;
  }
}

sendJson({ ok: true, ready: true, runner: 'dawn_node', multiplex: true });

const rl = readline.createInterface({ input: _proc.stdin, crlfDelay: Infinity });
let chain = Promise.resolve();
rl.on('line', (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;
  chain = chain.then(async () => {
    try {
      const req = JSON.parse(trimmed);
      if (req.op === 'quit') {
        sendJson({ ok: true });
        cleanupAll();
        _proc.exit(0);
      } else if (req.op === 'release') {
        releaseInstance((typeof req.instance === 'string' && req.instance) ? req.instance : 'default');
        sendJson({ ok: true });
      } else if (req.op === 'describe') {
        const inst = getOrCreateInstance(req);
        if (!inst.userMod) await loadScript(inst);
        sendJson(buildDescribe(inst));
      } else if (req.op === 'reload') {
        const inst = getOrCreateInstance(req);
        await loadScript(inst);
        sendJson(buildDescribe(inst));
      } else if (req.op === 'render') {
        const inst = getOrCreateInstance(req);
        sendJson(await handleRender(inst, req));
      } else if (req.op === 'analyze') {
        const inst = getOrCreateInstance(req);
        if (!inst.userMod) await loadScript(inst);
        const result = await inst.userMod.analyze(req.payload ?? {});
        sendJson({ ok: true, result });
      } else {
        sendJson({ ok: false, error: 'unknown op: ' + req.op });
      }
    } catch (e) {
      sendJson({ ok: false, error: (e && e.stack) ? String(e.stack) : String(e) });
    }
  });
});
rl.on('close', () => {
  chain.finally(() => {
    cleanupAll();
    _proc.exit(0);
  });
});
