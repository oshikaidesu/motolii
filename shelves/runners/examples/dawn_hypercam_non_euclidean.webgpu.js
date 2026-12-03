// Pure Google Dawn WebGPU Hyper-Camera Non-Euclidean Chrome Domain Warping + Live 3D CT-Slice!
// Contemporary CTM / Unsound / weirdcore / Frederik Heyman avant-garde architectural aesthetics:
//   - Non-human Hyper-Camera: smoothly warps from architectural rectilinear -> 220° stereographic
//     hyper-fisheye -> toroidal wormhole projection
//   - Non-Euclidean Domain-Warped Chrome Megastructure: recursive KIFS folding + sinusoidal space
//     warping causes chrome monoliths to fold & divide like topological cellular mitosis
//   - Real-Time 3D Spatial Clipping-Plane CT-Slice: physically slices through the folded chrome
//     structure, illuminating glowing internal topological cross-section strata!
// --track@lens:Hyper-Lens (0=Rect 1=220° 2=Wormhole),0,2,0.85,0.02
// --track@warp:Non-Euclidean Warp,0,1.5,0.65,0.02
// --track@slice:3D CT-Slice Plane,-2.5,2.5,0.0,0.02
// --track@chrome:Chrome/Obsidian Mix,0,1,0.82,0.02
export const TITLE = 'Dawn Hyper-Camera Non-Euclidean Chrome + Live 3D CT-Slice';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = false;

const WGSL = /* wgsl */ `
struct Uniforms {
  resTime: vec4f,   // x=w, y=h, z=time, w=bass
  params: vec4f,    // x=lens, y=warp, z=slice, w=chrome
};

@group(0) @binding(0) var<uniform> u: Uniforms;

struct VsOut {
  @builtin(position) pos: vec4f,
  @location(0) uv: vec2f,
};

@vertex
fn vs_main(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

fn rot2(a: f32) -> mat2x2f {
  let c = cos(a);
  let s = sin(a);
  return mat2x2f(c, -s, s, c);
}

fn sdBox(p: vec3f, b: vec3f) -> f32 {
  let q = abs(p) - b;
  return length(max(q, vec3f(0.0))) + min(max(q.x, max(q.y, q.z)), 0.0);
}

// Non-Euclidean KIFS + Sinusoidal Domain-Warped Brutalist Chrome Megastructure
// Returns vec3f(signedDistance, materialKind [1=Chrome, 2=CT-Slice Face, 3=Laser Vein], foldOrbit)
fn mapWorld(pIn: vec3f) -> vec3f {
  let t = u.resTime.z;
  let warp = u.params.y;
  let sliceOff = u.params.z;

  // 1. Live 3D Spatial CT-Slice Clipping Plane (cuts open the near side facing camera,
  // exposing glowing topological MRI cross-sections of the folded chrome megastructure!)
  let sliceN = normalize(vec3f(sin(t * 0.65) * 0.36, 0.28 * cos(t * 0.5), 1.0));
  let dSlice = sliceOff - dot(pIn - vec3f(0.0, 0.0, t * 1.45), sliceN);

  // 2. Non-Euclidean Space Folding: tunnel twist + continuous sinusoidal domain warp
  var p = pIn;
  let twistAng = p.z * (0.20 * warp) + sin(t * 0.7) * 0.32;
  let pxy = rot2(twistAng) * p.xy;
  p.x = pxy.x;
  p.y = pxy.y;

  // Domain-warp space itself so rigid architectural geometry ripples into cellular mitosis
  p += warp * 0.22 * vec3f(
    sin(p.y * 1.7 + p.z * 0.85 + t * 1.1),
    cos(p.x * 1.7 - p.z * 0.75 + t * 0.9),
    sin(p.x * 1.2 + p.y * 1.2)
  );

  // Dense repeating brutalist chrome megastructure vault along all 3 axes
  let cell = 2.55;
  var q = p - cell * round(p / cell);
  let tunnelHole = length(pIn.xy - vec2f(sin(pIn.z * 0.38) * 0.26, cos(pIn.z * 0.32) * 0.26)) - 0.56;

  // 3-iteration KIFS brutalist chrome folding (monumental liquid-chrome cantilevers!)
  var scale = 1.0;
  var trap = 1e5;
  let rA = rot2(0.42 + 0.22 * sin(t * 0.55) * warp);
  let rB = rot2(-0.28 + 0.16 * cos(t * 0.42) * warp);
  for (var i = 0; i < 3; i++) {
    q = abs(q) - vec3f(0.58, 0.52, 0.60);
    let qxz = rA * q.xz;
    q.x = qxz.x; q.z = qxz.y;
    let qxy = rB * q.xy;
    q.x = qxy.x; q.y = qxy.y;
    q = q * 1.32 - vec3f(0.28, 0.24, 0.26);
    scale *= 1.32;
    trap = min(trap, length(q.xy));
  }

  let dStruct = (sdBox(q, vec3f(0.54, 0.20, 0.56)) - 0.032) / scale;
  let dRib = (sdBox(q, vec3f(0.18, 0.56, 0.18)) - 0.024) / scale;
  var dArch = min(dStruct, dRib);
  dArch = max(dArch, -tunnelHole);

  // Apply live 3D CT-Slice intersection!
  if (dSlice > dArch) {
    return vec3f(dSlice, 2.0, trap);
  }
  let isVein = select(1.0, 3.0, trap < 0.22);
  return vec3f(dArch, isVein, trap);
}

fn calcNormal(p: vec3f) -> vec3f {
  let e = vec2f(0.0022, -0.0022);
  return normalize(
    e.xyy * mapWorld(p + e.xyy).x +
    e.yyx * mapWorld(p + e.yyx).x +
    e.yxy * mapWorld(p + e.yxy).x +
    e.xxx * mapWorld(p + e.xxx).x
  );
}

// Synthetic Hyper-Clean Architectural Softbox HDRI for Liquid-Chrome Reflections
fn sampleStudioEnv(rd: vec3f, t: f32) -> vec3f {
  let up = clamp(rd.y * 0.5 + 0.5, 0.0, 1.0);
  var env = mix(vec3f(0.03, 0.04, 0.07), vec3f(0.16, 0.22, 0.34), up);
  // Crisp overhead gallery light-strips (creates liquid-chrome zebra specular ribbons!)
  let strip1 = smoothstep(0.86, 0.96, abs(sin(rd.x * 7.5 + rd.z * 3.0 + t * 0.6))) * smoothstep(0.1, 0.8, rd.y);
  let strip2 = smoothstep(0.92, 0.99, abs(sin(rd.y * 9.0 - rd.x * 4.0)));
  let accent = smoothstep(0.90, 0.99, dot(rd, normalize(vec3f(-0.7, 0.35, 0.5))));
  env += vec3f(0.96, 0.98, 1.0) * strip1 * 1.45;
  env += vec3f(0.18, 0.88, 1.0) * strip2 * 0.85;
  env += vec3f(1.0, 0.28, 0.14) * accent * 1.25;
  return env;
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let w = u.resTime.x;
  let h = u.resTime.y;
  let t = u.resTime.z;
  let lensMode = u.params.x;
  let chromeAmt = u.params.w;

  let asp = w / max(1.0, h);
  let p = vec2f((uv.x - 0.5) * 2.0 * asp, (0.5 - uv.y) * 2.0);
  let r = length(p);

  // Camera flies continuously through the Non-Euclidean corridor
  let ro = vec3f(
    sin(t * 0.55) * 0.28,
    cos(t * 0.48) * 0.24,
    t * 1.45 - 2.6
  );

  // NON-HUMAN HYPER-CAMERA PROJECTION:
  // lensMode 0..1: Rectilinear -> 220° Stereographic Hyper-Fisheye
  // lensMode 1..2: 220° Hyper-Fisheye -> Toroidal Panoramic Wormhole Lens!
  let rectRd = normalize(vec3f(p.x, p.y, 1.35));

  // 220° Stereographic spherical lens (extreme architectural distortion!)
  let thetaFisheye = min(r * 1.28, 2.35);
  let phi = atan2(p.y, p.x);
  let fishRd = vec3f(
    sin(thetaFisheye) * cos(phi),
    sin(thetaFisheye) * sin(phi),
    cos(thetaFisheye)
  );

  // Toroidal / Impossible Hyper-Camera (radial folds back on itself!)
  let wormAng = r * 2.15 + sin(phi * 3.0 + t * 1.4) * 0.18;
  let wormRd = normalize(vec3f(
    sin(wormAng) * cos(phi + r * 0.45),
    sin(wormAng) * sin(phi + r * 0.45),
    cos(wormAng) * 0.85 + 0.25
  ));

  var rd = rectRd;
  if (lensMode <= 1.0) {
    rd = normalize(mix(rectRd, fishRd, clamp(lensMode, 0.0, 1.0)));
  } else {
    rd = normalize(mix(fishRd, wormRd, clamp(lensMode - 1.0, 0.0, 1.0)));
  }

  // Slight bank roll for kinetic CTM/Unsound camera motion
  let bank = rot2(sin(t * 0.62) * 0.28);
  let rxy = bank * rd.xy;
  rd.x = rxy.x; rd.y = rxy.y;

  // Fast 56-step raymarch with adaptive relaxation
  var dist = 0.04;
  var hit = vec3f(0.0);
  var hitFlag = false;
  var steps = 0;
  for (var i = 0; i < 56; i++) {
    steps = i;
    hit = mapWorld(ro + rd * dist);
    if (hit.x < 0.0022 * (1.0 + dist * 0.22)) {
      hitFlag = true;
      break;
    }
    dist += hit.x * 0.88;
    if (dist > 13.5) {
      break;
    }
  }

  let fogColor = vec3f(0.024, 0.032, 0.056);
  var rgb = fogColor;

  if (hitFlag) {
    let pos = ro + rd * dist;
    let n = calcNormal(pos);
    let viewDir = -rd;
    let refl = reflect(rd, n);
    let fres = pow(1.0 - max(dot(n, viewDir), 0.0), 3.2);
    let ao = clamp(1.0 - f32(steps) / 56.0, 0.12, 1.0);
    let env = sampleStudioEnv(refl, t);

    if (hit.y > 1.5 && hit.y < 2.5) {
      // EXPOSED 3D CT-SLICE CROSS-SECTION FACE!!
      // Renders razor-sharp topological MRI/CAD contour rings inside the sliced chrome solid!
      let iso = abs(sin(hit.z * 38.0 - t * 4.5));
      let contour = smoothstep(0.84, 0.98, iso);
      let grid = smoothstep(0.93, 0.99, max(abs(sin(pos.x * 24.0)), abs(sin(pos.y * 24.0))));
      let sliceBase = vec3f(0.06, 0.09, 0.14);
      let sliceCol = mix(vec3f(1.0, 0.20, 0.12), vec3f(0.12, 0.94, 1.0), smoothstep(0.15, 0.55, hit.z));
      rgb = sliceBase + sliceCol * (contour * 1.45 + grid * 0.32) + vec3f(0.95, 0.98, 1.0) * fres * 0.35;
    } else {
      // HYPER-REAL LIQUID CHROME & BRUTALIST OBSIDIAN ARCHITECTURE
      let l1 = normalize(vec3f(0.5, 0.8, -0.4));
      let diff = max(dot(n, l1), 0.0);
      let spec = pow(max(dot(refl, l1), 0.0), 48.0);

      let obsidian = vec3f(0.08, 0.10, 0.14) * (0.3 + 0.7 * diff) + env * (0.28 + 0.65 * fres);
      let liquidChrome = env * (0.72 + 0.55 * fres) + vec3f(0.95, 0.98, 1.0) * spec * 0.85;
      rgb = mix(obsidian, liquidChrome, chromeAmt) * (0.35 + 0.65 * ao);

      // Glowing laser structural seam right along the CT-slice boundary!
      let sliceN = normalize(vec3f(sin(t * 0.65) * 0.36, 0.28 * cos(t * 0.5), 1.0));
      let nearSlice = abs(u.params.z - dot(pos - vec3f(0.0, 0.0, t * 1.45), sliceN));
      let laserEdge = exp(-nearSlice * 34.0);
      rgb += vec3f(1.0, 0.22, 0.10) * laserEdge * 1.85;

      // Subtle iridescent structural veins on high-fold regions
      if (hit.y >= 2.5) {
        rgb += vec3f(0.12, 0.85, 1.0) * (0.35 + 0.65 * fres) * ao;
      }
    }

    let fog = exp(-dist * dist * 0.018);
    rgb = mix(fogColor, rgb, fog);
  } else {
    // Deep architectural glow in infinite corridor vanishing point
    let glow = exp(-r * 1.8) * 0.32;
    rgb += vec3f(0.12, 0.42, 0.85) * glow;
  }

  // Subtle hyper-lens chromatic edge dispersion on extreme FOV
  let edgeVig = smoothstep(1.85, 0.72, r);
  rgb *= mix(0.68, 1.0, edgeVig);

  // Crisp ACES filmic tone map
  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let pipe = null;
let bg = null;
let uBuf = null;

function initGpu(device) {
  if (ready) return;
  uBuf = device.createBuffer({ size: 32, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
  const mod = device.createShaderModule({ code: WGSL });
  const bgl = device.createBindGroupLayout({
    entries: [{ binding: 0, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } }],
  });
  pipe = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [bgl] }),
    vertex: { module: mod, entryPoint: 'vs_main' },
    fragment: { module: mod, entryPoint: 'fs_main', targets: [{ format: 'bgra8unorm' }] },
  });
  bg = device.createBindGroup({ layout: bgl, entries: [{ binding: 0, resource: { buffer: uBuf } }] });
  ready = true;
}

export function render(ctx) {
  const { device, canvas, width, height, time, params, audio } = ctx;
  const w = width || 1920;
  const h = height || 1080;
  initGpu(device);

  const p = params || {};
  const uData = new Float32Array([
    w, h, time || 0, (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0,
    Number(p.lens ?? 0.85), Number(p.warp ?? 0.65), Number(p.slice ?? 0.0), Number(p.chrome ?? 0.82),
  ]);
  device.queue.writeBuffer(uBuf, 0, uData);

  const outTex = canvas.getContext('webgpu').getCurrentTexture();
  const enc = device.createCommandEncoder();
  const rp = enc.beginRenderPass({
    colorAttachments: [{
      view: outTex.createView(),
      loadOp: 'clear',
      storeOp: 'store',
      clearValue: { r: 0, g: 0, b: 0, a: 1 },
    }],
  });
  rp.setPipeline(pipe);
  rp.setBindGroup(0, bg);
  rp.draw(3);
  rp.end();
  device.queue.submit([enc.finish()]);
}
