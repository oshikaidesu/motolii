// Pure Google Dawn WebGPU: Hard-Edge 3D Video Voxel Monolith Extruder + Shared 3D Z-Buffer Merge!
// Uses exact analytical 2D DDA grid raytracing (zero rounded corners, razor-sharp 90-degree architectural pillars)
// to extrude flat real-world video (`NEEDS_INPUT`) into 100% solid 3D color monolith blocks driven by depth/luma/bass,
// while reading & writing Filament's live Z-buffer (`NEEDS_DEPTH`, `OUTPUTS_DEPTH`) for true 3D intersection!
// --track@cols:Grid Density,24.0,96.0,56.0,2.0
// --track@height:Extrude Depth,0.15,1.8,0.95,0.05
// --track@bevel:Edge Crispness,0.0,1.0,0.65,0.02
// --track@seam:Z-Seam Glow,0.0,2.5,1.45,0.05
export const TITLE = 'Dawn Hard-Edge 3D Video Voxel Monoliths + Z-Merge';
export const NEEDS_INPUT = true;
export const NEEDS_DEPTH = true;
export const OUTPUTS_DEPTH = true;
export const NEEDS_CAMERA = true;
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
  camPos: vec4f,    // xyz = world eye, w = time
  camRight: vec4f,  // xyz = world right, w = invP00
  camUp: vec4f,     // xyz = world up, w = invP11
  camFwd: vec4f,    // xyz = world forward, w = near
  params: vec4f,    // x = cols, y = extrudeDepth, z = edgeCrisp, w = seamGlow
  extra: vec4f,     // x = bass, y = aspect, z = pad, w = pad
};

@group(0) @binding(0) var inputTex: texture_2d<f32>;
@group(0) @binding(1) var sceneDepthPack: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;
@group(0) @binding(3) var<uniform> u: Uniforms;

struct FSOut {
  @location(0) color: vec4f,
  @location(1) depth: f32,
};

fn luma(c: vec3f) -> f32 {
  return dot(c, vec3f(0.2126, 0.7152, 0.0722));
}

fn sat(c: vec3f) -> f32 {
  let mx = max(c.r, max(c.g, c.b));
  let mn = min(c.r, min(c.g, c.b));
  return mx - mn;
}

// Compute solid architectural pillar height for cell (cx, cy) from live video texture
fn cellHeightAndColor(cx: i32, cy: i32, cols: f32, rows: f32) -> vec4f {
  let uv = vec2f((f32(cx) + 0.5) / cols, 1.0 - (f32(cy) + 0.5) / rows);
  let col = clamp(textureSampleLevel(inputTex, samp, clamp(uv, vec2f(0.002), vec2f(0.998)), 0.0).rgb, vec3f(0.0), vec3f(1.0));
  let lum = luma(col);
  let s = sat(col);
  // Quantize height into crisp architectural terraces + ground-plane perspective ramp + bass pulse
  let ground = smoothstep(0.15, 0.95, uv.y) * 0.28;
  let rawH = clamp(lum * 0.52 + s * 0.48 + ground + u.extra.x * 0.22 * s, 0.04, 1.0);
  let stepped = floor(rawH * 10.0 + 0.5) / 10.0;
  let h = mix(rawH, stepped, 0.65) * u.params.y;
  return vec4f(col, h);
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> FSOut {
  let ndc = vec2f(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
  let ro = u.camPos.xyz;
  let rd = normalize(
    u.camRight.xyz * (ndc.x * u.camRight.w) +
    u.camUp.xyz * (ndc.y * u.camUp.w) +
    u.camFwd.xyz
  );

  let dPack = textureSampleLevel(sceneDepthPack, samp, uv, 0.0);
  let hasFil = dPack.a > 0.5;
  let filZ = select(99.0, dPack.r * 10.0, hasFil);
  let cosFwd = max(0.001, dot(rd, u.camFwd.xyz));

  // World-space solid voxel wall slab: X in [-W, W], Y in [-H, H], Z in [zBase, zBase + maxH]
  let halfW = 2.65;
  let halfH = 1.49;
  let zBase = -0.82;
  let maxH = max(0.25, u.params.y + 0.05);
  let boxMin = vec3f(-halfW, -halfH, zBase);
  let boxMax = vec3f(halfW, halfH, zBase + maxH);

  let invRd = 1.0 / select(rd, vec3f(1e-6), abs(rd) < vec3f(1e-6));
  let t0v = (boxMin - ro) * invRd;
  let t1v = (boxMax - ro) * invRd;
  let tNearV = min(t0v, t1v);
  let tFarV = max(t0v, t1v);
  let tEntry = max(0.05, max(tNearV.x, max(tNearV.y, tNearV.z)));
  let tExit = min(tFarV.x, min(tFarV.y, tFarV.z));

  if (tEntry >= tExit) {
    return FSOut(vec4f(0.0), 0.0);
  }

  let cols = clamp(floor(u.params.x), 24.0, 96.0);
  let rows = max(14.0, floor(cols * (9.0 / 16.0)));
  let cellW = (2.0 * halfW) / cols;
  let cellH = (2.0 * halfH) / rows;

  // Exact 2D DDA traversal across the solid voxel grid!
  let pStart = ro + rd * (tEntry + 0.0004);
  let gxF = (pStart.x + halfW) / cellW;
  let gyF = (pStart.y + halfH) / cellH;
  var cx = clamp(i32(floor(gxF)), 0, i32(cols) - 1);
  var cy = clamp(i32(floor(gyF)), 0, i32(rows) - 1);

  let stepX = select(-1, 1, rd.x >= 0.0);
  let stepY = select(-1, 1, rd.y >= 0.0);
  let nextBoundX = -halfW + f32(cx + select(0, 1, rd.x >= 0.0)) * cellW;
  let nextBoundY = -halfH + f32(cy + select(0, 1, rd.y >= 0.0)) * cellH;
  var tMaxX = select(1e9, (nextBoundX - ro.x) / rd.x, abs(rd.x) > 1e-6);
  var tMaxY = select(1e9, (nextBoundY - ro.y) / rd.y, abs(rd.y) > 1e-6);
  let tDeltaX = select(1e9, abs(cellW / rd.x), abs(rd.x) > 1e-6);
  let tDeltaY = select(1e9, abs(cellH / rd.y), abs(rd.y) > 1e-6);

  var tCur = tEntry;
  var hit = false;
  var hitT = tExit;
  var hitNormal = vec3f(0.0, 0.0, 1.0);
  var hitCol = vec3f(0.0);
  var hitH = 0.0;
  var hitCell = vec2i(cx, cy);
  var enteredAxis = 0; // 0 = front/back Z, 1 = X side, 2 = Y side

  for (var i = 0; i < 128; i++) {
    let tNext = min(tExit, min(tMaxX, tMaxY));
    let info = cellHeightAndColor(cx, cy, cols, rows);
    let pillarTopZ = zBase + info.w;
    let zEnter = ro.z + rd.z * tCur;
    let zLeave = ro.z + rd.z * tNext;

    if (zEnter <= pillarTopZ) {
      // Entered directly into the solid side wall (or front face) of this pillar!
      hit = true;
      hitT = tCur;
      hitCol = info.rgb;
      hitH = info.w;
      hitCell = vec2i(cx, cy);
      if (enteredAxis == 1) {
        hitNormal = vec3f(-f32(stepX), 0.0, 0.0);
      } else if (enteredAxis == 2) {
        hitNormal = vec3f(0.0, -f32(stepY), 0.0);
      } else {
        hitNormal = vec3f(0.0, 0.0, 1.0);
      }
      break;
    } else if (zLeave <= pillarTopZ && abs(rd.z) > 1e-6) {
      // Ray pierces the flat top cap (Z = pillarTopZ) inside this cell!
      let tCap = (pillarTopZ - ro.z) / rd.z;
      if (tCap >= tCur - 0.0005 && tCap <= tNext + 0.0005) {
        hit = true;
        hitT = clamp(tCap, tCur, tNext);
        hitCol = info.rgb;
        hitH = info.w;
        hitCell = vec2i(cx, cy);
        hitNormal = vec3f(0.0, 0.0, 1.0);
        break;
      }
    }

    if (tNext >= tExit - 0.0002) { break; }
    tCur = tNext;
    if (tMaxX < tMaxY) {
      tMaxX += tDeltaX;
      cx += stepX;
      enteredAxis = 1;
      if (cx < 0 || cx >= i32(cols)) { break; }
    } else {
      tMaxY += tDeltaY;
      cy += stepY;
      enteredAxis = 2;
      if (cy < 0 || cy >= i32(rows)) { break; }
    }
  }

  if (!hit) {
    return FSOut(vec4f(0.0), 0.0);
  }

  let voxZ = hitT * cosFwd;
  if (hasFil && voxZ > filZ) {
    // Filament 3D solid is strictly in front of this voxel pillar -> let Filament win cleanly!
    return FSOut(vec4f(0.0), 0.0);
  }

  let hitP = ro + rd * hitT;
  let localX = fract((hitP.x + halfW) / cellW);
  let localY = fract((hitP.y + halfH) / cellH);
  let localZ = clamp((hitP.z - zBase) / max(0.01, hitH), 0.0, 1.0);

  // Sample crisp high-res video texture on the front face of each voxel pillar!
  let texUv = vec2f((hitP.x + halfW) / (2.0 * halfW), 1.0 - (hitP.y + halfH) / (2.0 * halfH));
  let fineCol = textureSampleLevel(inputTex, samp, clamp(texUv, vec2f(0.001), vec2f(0.999)), 0.0).rgb;

  // Hard architectural lighting: crisp face contrast + dark solid bevel seam + bright top rim!
  let lDir = normalize(vec3f(0.55, 0.65, 0.85));
  let diff = max(0.0, dot(hitNormal, lDir));
  var col = fineCol;
  if (hitNormal.z > 0.5) {
    // Front cap: vivid crisp real-video face with subtle architectural border
    let border = max(smoothstep(0.86, 0.96, abs(localX - 0.5) * 2.0), smoothstep(0.86, 0.96, abs(localY - 0.5) * 2.0));
    col = mix(fineCol, hitCol, 0.28) * (0.82 + 0.30 * diff);
    col = mix(col, vec3f(0.03, 0.04, 0.06), border * 0.72 * u.params.z);
  } else {
    // Extruded 3D side walls: solid shaded color stripes showing physical elevation!
    let sideShade = select(0.46, 0.68, abs(hitNormal.x) > 0.5) * (0.55 + 0.55 * localZ);
    let rib = smoothstep(0.82, 0.95, abs(sin(localZ * 18.8495)));
    let accent = mix(hitCol * 1.15, vec3f(0.04, 0.88, 1.0), 0.18);
    col = accent * sideShade + vec3f(0.18, 0.22, 0.28) * rib * u.params.z * 0.45;
    if (localZ > 0.92) {
      col += hitCol * 0.35 * u.params.z;
    }
  }

  // Crisp glowing intersection seam where Filament 3D solids pierce through the video monoliths!
  if (hasFil) {
    let seamDist = abs(filZ - voxZ);
    let seam = exp(-seamDist * 28.0) * u.params.w;
    col = mix(col, vec3f(1.0, 0.92, 0.22), clamp(seam * 0.85, 0.0, 1.0));
  }

  return FSOut(vec4f(clamp(col, vec3f(0.0), vec3f(1.0)), 1.0), voxZ);
}
`;

let ready = false;
let uBuf = null;
let dummyTex = null;
let dummyDepth = null;
let depthOutTex = null;
let depthW = 0;
let depthH = 0;
let samp = null;
let bgl = null;
let pipe = null;

function initGpu(device, w, h) {
  if (!ready) {
    uBuf = device.createBuffer({ size: 96, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
    dummyTex = device.createTexture({
      size: [1, 1, 1],
      format: 'bgra8unorm',
      usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    device.queue.writeTexture({ texture: dummyTex }, new Uint8Array([10, 14, 22, 255]), { bytesPerRow: 4 }, [1, 1, 1]);
    dummyDepth = device.createTexture({
      size: [1, 1, 1],
      format: 'bgra8unorm',
      usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
    });
    device.queue.writeTexture({ texture: dummyDepth }, new Uint8Array([0, 0, 255, 0]), { bytesPerRow: 4 }, [1, 1, 1]);
    samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });

    const vsMod = device.createShaderModule({ code: VS_WGSL });
    const fsMod = device.createShaderModule({ code: FS_WGSL });
    bgl = device.createBindGroupLayout({
      entries: [
        { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
        { binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
        { binding: 2, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
        { binding: 3, visibility: GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' } },
      ],
    });
    pipe = device.createRenderPipeline({
      layout: device.createPipelineLayout({ bindGroupLayouts: [bgl] }),
      vertex: { module: vsMod, entryPoint: 'vs_main' },
      fragment: {
        module: fsMod,
        entryPoint: 'fs_main',
        targets: [
          { format: 'bgra8unorm' },
          { format: 'r32float' },
        ],
      },
    });
    ready = true;
  }
  if (!depthOutTex || depthW !== w || depthH !== h) {
    if (depthOutTex) depthOutTex.destroy();
    depthOutTex = device.createTexture({
      size: [w, h, 1],
      format: 'r32float',
      usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC,
    });
    depthW = w;
    depthH = h;
  }
}

export function render(ctx) {
  const { device, canvas, depthTexture, writeDepth, inputTexture, width, height, time, params, camera, audio } = ctx;
  const w = width || 1920;
  const h = height || 1080;
  initGpu(device, w, h);

  const aspect = w / Math.max(1, h);
  let eye = [0, 0, 4.5];
  let right = [1, 0, 0];
  let up = [0, 1, 0];
  let fwd = [0, 0, -1];
  let invP00 = aspect * Math.tan((30 * Math.PI) / 360);
  let invP11 = Math.tan((30 * Math.PI) / 360);
  let nearP = 0.05;
  if (camera && Array.isArray(camera.view) && camera.view.length === 16 &&
      Array.isArray(camera.proj) && camera.proj.length === 16) {
    const v = camera.view;
    const pr = camera.proj;
    const rx = v[0], ry = v[4], rz = v[8];
    const ux = v[1], uy = v[5], uz = v[9];
    const bx = v[2], by = v[6], bz = v[10];
    const tx = v[12], ty = v[13], tz = v[14];
    right = [rx, ry, rz];
    up = [ux, uy, uz];
    fwd = [-bx, -by, -bz];
    eye = [
      -(rx * tx + ux * ty + bx * tz),
      -(ry * tx + uy * ty + by * tz),
      -(rz * tx + uz * ty + bz * tz),
    ];
    if (Math.abs(pr[0]) > 1e-5) invP00 = 1.0 / Math.abs(pr[0]);
    if (Math.abs(pr[5]) > 1e-5) invP11 = 1.0 / Math.abs(pr[5]);
    if (Number.isFinite(camera.near) && camera.near > 0) nearP = camera.near;
  }

  const p = params || {};
  const f32 = new Float32Array(24);
  f32[0] = eye[0]; f32[1] = eye[1]; f32[2] = eye[2]; f32[3] = time || 0;
  f32[4] = right[0]; f32[5] = right[1]; f32[6] = right[2]; f32[7] = invP00;
  f32[8] = up[0]; f32[9] = up[1]; f32[10] = up[2]; f32[11] = invP11;
  f32[12] = fwd[0]; f32[13] = fwd[1]; f32[14] = fwd[2]; f32[15] = nearP;
  f32[16] = Number(p.cols ?? 56.0);
  f32[17] = Number(p.height ?? 0.95);
  f32[18] = Number(p.bevel ?? 0.65);
  f32[19] = Number(p.seam ?? 1.45);
  f32[20] = (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0;
  f32[21] = aspect;
  device.queue.writeBuffer(uBuf, 0, f32);

  const bg = device.createBindGroup({
    layout: bgl,
    entries: [
      { binding: 0, resource: (inputTexture || dummyTex).createView() },
      { binding: 1, resource: (depthTexture || dummyDepth).createView() },
      { binding: 2, resource: samp },
      { binding: 3, resource: { buffer: uBuf } },
    ],
  });

  const enc = device.createCommandEncoder();
  const outTex = canvas.getContext('webgpu').getCurrentTexture();
  const rp = enc.beginRenderPass({
    colorAttachments: [
      {
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0, g: 0, b: 0, a: 0 },
      },
      {
        view: depthOutTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0, g: 0, b: 0, a: 0 },
      },
    ],
  });
  rp.setPipeline(pipe);
  rp.setBindGroup(0, bg);
  rp.draw(3);
  rp.end();
  device.queue.submit([enc.finish()]);
  if (writeDepth) writeDepth(depthOutTex);
}
