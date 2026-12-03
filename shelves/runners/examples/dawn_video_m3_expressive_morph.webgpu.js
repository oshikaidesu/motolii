// Pure Google Dawn WebGPU: Material 3 Expressive Continuous Shape-Morphing Video Clipper!
// Clips live real-world video (`NEEDS_INPUT`) into 100% opaque, razor-crisp AA signed-distance shapes
// modeled after Google's Material 3 Expressive 35-shape library (Squircle, 12-Petal Cookie/Scallop,
// 4-Leaf Clover, Soft Starburst, Arch, Pill) driven by underdamped harmonic spring physics
// (`MotionScheme.expressive()`), positioned anywhere on screen via (cx, cy, scale) with zero black margin,
// crisp tonal container borders, and grounded Material elevation shadows!
// --track@shape:Shape Preset,0.0,6.0,1.0,0.05
// --track@morph:Auto Morph Speed,0.0,2.0,0.85,0.05
// --track@cx:Center X,0.05,0.95,0.50,0.01
// --track@cy:Center Y,0.05,0.95,0.50,0.01
// --track@scale:Shape Scale,0.18,1.25,0.52,0.02
// --track@border:Tonal Border,0.0,0.12,0.026,0.002
// --track@hue:Accent Hue,0.0,1.0,0.04,0.02
export const TITLE = 'Dawn Material 3 Expressive Shape-Morph Video Clipper';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = false;
export const NEEDS_FEEDBACK = false;

const VS_WGSL = /* wgsl */ `
struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}
`;

const FS_WGSL = /* wgsl */ `
struct Uniforms {
  time: f32,
  shapePreset: f32,
  morphSpeed: f32,
  borderW: f32,
  accentHue: f32,
  bass: f32,
  aspect: f32,
  scale: f32,
  cx: f32,
  cy: f32,
  pad0: f32,
  pad1: f32,
};

@group(0) @binding(0) var inputTex: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var<uniform> u: Uniforms;

const PI: f32 = 3.14159265359;

// Underdamped M3 Expressive spatial spring step (damping ~ 0.62 -> playful overshoot & clean settle)
fn expressiveSpring(t: f32) -> f32 {
  let x = clamp(t, 0.0, 1.0);
  if (x <= 0.0) { return 0.0; }
  if (x >= 1.0) { return 1.0; }
  let omega = 13.5;
  let decay = exp(-6.2 * x);
  return 1.0 - decay * (cos(omega * x) + 0.45 * sin(omega * x));
}

fn rot2(p: vec2f, a: f32) -> vec2f {
  let c = cos(a);
  let s = sin(a);
  return vec2f(p.x * c - p.y * s, p.x * s + p.y * c);
}

// 0: M3 Extra-Large Rounded Container (Squircle-like soft rectangle)
fn sdM3RoundedBox(p: vec2f, b: vec2f, r: f32) -> f32 {
  let q = abs(p) - b + vec2f(r);
  return length(max(q, vec2f(0.0))) + min(max(q.x, q.y), 0.0) - r;
}

// 1: M3 Expressive 12-Petal Cookie / Scallop
fn sdM3Cookie12(p: vec2f, rad: f32, a: f32) -> f32 {
  let q = rot2(p, a);
  let ang = atan2(q.y, q.x);
  let r = length(q);
  let wave = 0.068 * cos(ang * 12.0);
  return r - (rad + wave);
}

// 2: M3 Expressive 4-Leaf Clover
fn sdM3Clover4(p: vec2f, rad: f32, a: f32) -> f32 {
  let q = rot2(p, a);
  let ang = atan2(q.y, q.x);
  let r = length(q);
  let wave = 0.125 * cos(ang * 4.0) + 0.022 * cos(ang * 8.0);
  return r - (rad * 0.90 + wave);
}

// 3: M3 Expressive Soft 8-Point Burst / Flower
fn sdM3SoftBurst(p: vec2f, rad: f32, a: f32) -> f32 {
  let q = rot2(p, a);
  let ang = atan2(q.y, q.x);
  let r = length(q);
  let wave = 0.105 * cos(ang * 8.0);
  return r - (rad * 0.92 + wave);
}

// 4: M3 Expressive Capsule / Pill
fn sdM3Pill(p: vec2f, halfLen: f32, rad: f32) -> f32 {
  let q = vec2f(p.x - clamp(p.x, -halfLen, halfLen), p.y);
  return length(q) - rad;
}

// 5: M3 Expressive Arch (flat rounded base, semicircular dome top)
fn sdM3Arch(p: vec2f, w: f32, h: f32) -> f32 {
  if (p.y < 0.0) {
    let q = vec2f(p.x, p.y + h * 0.08);
    return length(q) - w;
  }
  return sdM3RoundedBox(p - vec2f(0.0, 0.06), vec2f(w, h * 0.78), 0.11);
}

fn evalM3Shape(p: vec2f, id: i32, rotAng: f32) -> f32 {
  let m = ((id % 6) + 6) % 6;
  if (m == 0) { return sdM3RoundedBox(p, vec2f(0.64, 0.42), 0.15); }
  if (m == 1) { return sdM3Cookie12(p, 0.42, rotAng); }
  if (m == 2) { return sdM3Clover4(p, 0.43, rotAng * 0.8); }
  if (m == 3) { return sdM3SoftBurst(p, 0.42, -rotAng); }
  if (m == 4) { return sdM3Pill(p, 0.34, 0.34); }
  return sdM3Arch(p, 0.41, 0.42);
}

// Expressive Material 3 palette lookup (Coral, Google Blue, Lime, Butter Yellow, Lilac, Teal)
fn m3AccentColor(h: f32) -> vec3f {
  let idx = i32(floor(fract(h) * 6.0));
  if (idx == 0) { return vec3f(1.00, 0.36, 0.21); } // Coral Expressive (#FF5C35)
  if (idx == 1) { return vec3f(0.17, 0.38, 1.00); } // Google Blue (#2B62FF)
  if (idx == 2) { return vec3f(0.64, 0.91, 0.33); } // Expressive Lime (#A4E854)
  if (idx == 3) { return vec3f(1.00, 0.83, 0.23); } // Butter Yellow (#FFD43B)
  if (idx == 4) { return vec3f(0.72, 0.57, 1.00); } // Lilac Container (#B892FF)
  return vec3f(0.07, 0.72, 0.65);                   // Deep Teal (#12B8A6)
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let asp = max(0.5, u.aspect);
  let center = vec2f(u.cx, u.cy);
  let sc = max(0.12, u.scale);

  // Expressive spring morph timing
  let cyclePos = u.shapePreset + u.time * u.morphSpeed;
  let baseIdx = i32(floor(cyclePos));
  let fracT = fract(cyclePos);
  let morphT = expressiveSpring(clamp((fracT - 0.30) / 0.58, 0.0, 1.0));
  let springPulse = sc * (1.0 + 0.045 * sin(morphT * PI) + u.bass * 0.05);

  // Local shape-space coordinates centered at (cx, cy)
  let p = ((uv - center) * vec2f(asp, 1.0)) / springPulse;
  let rotAng = u.time * 0.30 + sin(u.time * 1.5 + u.shapePreset) * 0.14;

  let dA = evalM3Shape(p, baseIdx, rotAng);
  let dB = evalM3Shape(p, baseIdx + 1, rotAng);
  let d = mix(dA, dB, clamp(morphT, -0.15, 1.15));

  // Grounded Material elevation drop shadow offset down-right
  let shP = (((uv - center) - vec2f(0.008, 0.014)) * vec2f(asp, 1.0)) / springPulse;
  let dSh = mix(evalM3Shape(shP, baseIdx, rotAng), evalM3Shape(shP, baseIdx + 1, rotAng), clamp(morphT, -0.15, 1.15));

  let aa = 0.0045 / sc;
  let bw = max(0.0, u.borderW) / sc;
  let innerMask = 1.0 - smoothstep(-aa, aa, d + bw);
  let outerMask = 1.0 - smoothstep(-aa, aa, d);

  if (outerMask > 0.001) {
    // Map shape-local coords cleanly into full-frame video UV (cover-fit, zero black margin!)
    let vidUv = clamp(vec2f(0.5) + p * vec2f(0.52 / asp, 0.56) * 1.15, vec2f(0.02), vec2f(0.98));
    var vidCol = clamp(textureSampleLevel(inputTex, samp, vidUv, 0.0).rgb, vec3f(0.0), vec3f(1.0));
    let l = dot(vidCol, vec3f(0.2126, 0.7152, 0.0722));
    vidCol = clamp(mix(vec3f(l), vidCol, 1.18) * 1.06, vec3f(0.0), vec3f(1.0));

    let accent = m3AccentColor(u.accentHue);
    let keyline = smoothstep(-0.012 / sc, -0.003 / sc, d) * outerMask;
    let borderCol = mix(accent, vec3f(0.09, 0.10, 0.13), keyline * 0.22);
    let col = mix(borderCol, vidCol, innerMask);
    return vec4f(col, outerMask);
  }

  let shAlpha = (1.0 - smoothstep(-0.01, 0.085, dSh)) * 0.30;
  if (shAlpha > 0.002) {
    return vec4f(vec3f(0.06, 0.07, 0.11), shAlpha);
  }
  return vec4f(0.0);
}
`;

let ready = false;
let uBuf = null;
let dummyTex = null;
let samp = null;
let bgl = null;
let pipe = null;

function initGpu(device) {
  if (ready) return;
  uBuf = device.createBuffer({ size: 48, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  dummyTex = device.createTexture({
    size: [1, 1, 1],
    format: 'bgra8unorm',
    usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
  });
  device.queue.writeTexture({ texture: dummyTex }, new Uint8Array([30, 35, 45, 255]), { bytesPerRow: 4 }, [1, 1, 1]);
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

  const vsMod = device.createShaderModule({ code: VS_WGSL });
  const fsMod = device.createShaderModule({ code: FS_WGSL });
  bgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
    ],
  });
  pipe = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [bgl] }),
    vertex: { module: vsMod, entryPoint: 'vs_main' },
    fragment: { module: fsMod, entryPoint: 'fs_main', targets: [{ format: 'bgra8unorm' }] },
  });
  ready = true;
}

export function render(ctx) {
  const { device, canvas, inputTexture, width, height, time, params, audio } = ctx;
  initGpu(device);

  const w = width || 1920;
  const h = height || 1080;
  const p = params || {};
  const f32 = new Float32Array(12);
  f32[0] = time || 0;
  f32[1] = Number(p.shape ?? 1.0);
  f32[2] = Number(p.morph ?? 0.85);
  f32[3] = Number(p.border ?? 0.026);
  f32[4] = Number(p.hue ?? 0.04);
  f32[5] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  f32[6] = w / Math.max(1, h);
  f32[7] = Number(p.scale ?? 0.52);
  f32[8] = Number(p.cx ?? 0.50);
  f32[9] = Number(p.cy ?? 0.50);
  f32[10] = 0;
  f32[11] = 0;
  device.queue.writeBuffer(uBuf, 0, f32);

  const bg = device.createBindGroup({
    layout: bgl,
    entries: [
      { binding: 0, resource: (inputTexture || dummyTex).createView() },
      { binding: 1, resource: samp },
      { binding: 2, resource: { buffer: uBuf } },
    ],
  });

  const enc = device.createCommandEncoder();
  const outTex = canvas.getContext('webgpu').getCurrentTexture();
  const rp = enc.beginRenderPass({
    colorAttachments: [{
      view: outTex.createView(),
      loadOp: 'clear',
      storeOp: 'store',
      clearValue: { r: 0, g: 0, b: 0, a: 0 },
    }],
  });
  rp.setPipeline(pipe);
  rp.setBindGroup(0, bg);
  rp.draw(3);
  rp.end();
  device.queue.submit([enc.finish()]);
}
