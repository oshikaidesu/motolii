// Pure Google Dawn WebGPU 3D Gaussian Splatting (3DGS) Engine — 65,536 Anisotropic EWA Gaussians!
// Implements real 3DGS EWA 3D->2D covariance projection (@compute) + Depth-Weighted OIT Splatting:
//   - Phase 1: Converged Photoreal Architectural Rotunda / Classical Monolith
//   - Phase 2: Out-of-Distribution Covariance Blowout (anisotropic eigenvector needle/petal collapse!)
//   - Phase 3: Direct Latent-Space 3DGS Morph (Classical Alabaster Temple <-> Brutalist Obsidian/Cyan Megastructure)
// Driven live by Filament 3D Orbit Camera (`NEEDS_CAMERA`) + Jolt Physics covariance disruptors (`NEEDS_SCENE`).
// --track@morph:Latent Morph (A->B),0,1,0,0.01
// --track@collapse:3DGS Overfit Blowout,0,1,0,0.01
// --track@scale:Splat Sigma Scale,0.35,2.5,1.0,0.05
// --track@sh:Iridescent SH Shift,0,1,0.28,0.02
export const TITLE = 'Dawn 3D Gaussian Splatting (65k EWA Collapse & Latent Morph)';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = true;
export const NEEDS_SCENE = true;

const SPLAT_COUNT = 65536; // 256 workgroups * 256 threads
const MAX_JOLT = 8;

const COMPUTE_PROJ_WGSL = /* wgsl */ `
struct Uniforms {
  camPosTime: vec4f,   // xyz = camPos, w = time
  camRightP00: vec4f,  // xyz = camRight, w = p00 (proj[0])
  camUpP11: vec4f,     // xyz = camUp, w = p11 (proj[5])
  camFwdNear: vec4f,   // xyz = camFwd, w = near
  params: vec4f,       // x = morph, y = collapse, z = splatScale, w = shShift
  resCount: vec4f,     // x = w, y = h, z = joltCount, w = pad
  joltPosRad: array<vec4f, 8>, // xyz = world pos, w = radius
};

struct Splat2D {
  centerDepthOp: vec4f, // xy = ndc, z = viewZ, w = opacity
  axis1Axis2: vec4f,    // xy = ndc major eigenvector, zw = ndc minor eigenvector
  colorKind: vec4f,     // rgb = SH-shaded linear color, w = blowout factor
};

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read_write> splats: array<Splat2D>;

const PI: f32 = 3.14159265359;
const TAU: f32 = 6.28318530718;

fn hash(n: u32) -> f32 {
  var x = n;
  x = (x ^ 61u) ^ (x >> 16u);
  x = x + (x << 3u);
  x = x ^ (x >> 4u);
  x = x * 0x27d4eb2du;
  x = x ^ (x >> 15u);
  return f32(x) / 4294967295.0;
}

fn hash3(id: u32, salt: u32) -> vec3f {
  return vec3f(
    hash(id * 1664525u + salt * 1013904223u + 17u),
    hash(id * 22695477u + salt * 747796405u + 91u),
    hash(id * 2891336453u + salt * 277803737u + 131u)
  );
}

fn rotY(p: vec3f, a: f32) -> vec3f {
  let c = cos(a);
  let s = sin(a);
  return vec3f(c * p.x + s * p.z, p.y, -s * p.x + c * p.z);
}

// Procedural 3DGS Scan A: Classical Alabaster Rotunda + Fluted Colonnade + Sculptural Torus Bust
fn sampleScanA(id: u32, r: vec3f, r2: vec3f, outPos: ptr<function, vec3f>, outTan: ptr<function, vec3f>, outCol: ptr<function, vec3f>, outScale: ptr<function, vec3f>) {
  let bucket = id % 16u;
  if (bucket < 5u) {
    // Central neoclassical sculptural torus-knot monument (dense porcelain + warm museum rim)
    let u0 = r.x * TAU;
    let v0 = r.y * TAU;
    let R = 0.62 + 0.14 * cos(u0 * 3.0);
    let tube = 0.24 + 0.05 * sin(u0 * 6.0 + v0 * 2.0);
    let cp = vec3f(
      (R + tube * cos(v0)) * cos(u0),
      tube * sin(v0) + 0.18 * sin(u0 * 3.0),
      (R + tube * cos(v0)) * sin(u0)
    );
    *outPos = cp;
    *outTan = normalize(vec3f(-sin(u0), 0.3 * cos(v0), cos(u0)));
    let warm = 0.5 + 0.5 * sin(u0 * 3.0 + v0);
    *outCol = mix(vec3f(0.95, 0.91, 0.84), vec3f(0.96, 0.72, 0.28), smoothstep(0.65, 0.95, warm));
    *outScale = vec3f(0.017, 0.009, 0.009);
  } else if (bucket < 11u) {
    // 12 Fluted Classical Columns in a circular rotunda (R = 1.38)
    let colIdx = f32(id % 12u);
    let ang = (colIdx / 12.0) * TAU;
    let cx = cos(ang) * 1.38;
    let cz = sin(ang) * 1.38;
    let h = (r.x - 0.5) * 2.15;
    let fa = r.y * TAU;
    let flute = 0.125 + 0.014 * cos(fa * 14.0);
    // Capital & base flare
    let flare = 1.0 + 0.42 * smoothstep(0.84, 1.05, abs(h));
    *outPos = vec3f(cx + cos(fa) * flute * flare, h, cz + sin(fa) * flute * flare);
    *outTan = vec3f(0.0, 1.0, 0.0);
    let vein = 0.5 + 0.5 * sin(h * 11.0 + fa * 3.0);
    *outCol = mix(vec3f(0.82, 0.84, 0.88), vec3f(0.96, 0.93, 0.87), vein);
    *outScale = vec3f(0.019, 0.009, 0.009);
  } else if (bucket < 14u) {
    // Upper Coffered Dome Crown Ring & Pedestal Plinth
    let topSign = select(-1.0, 1.0, (id & 1u) == 0u);
    let ang = r.x * TAU;
    let rad = mix(1.08, 1.56, r.y);
    let yy = topSign * (1.12 + 0.18 * (1.0 - r.y) * smoothstep(0.0, 1.0, topSign));
    *outPos = vec3f(cos(ang) * rad, yy + (r2.x - 0.5) * 0.06, sin(ang) * rad);
    *outTan = normalize(vec3f(-sin(ang), 0.0, cos(ang)));
    *outCol = mix(vec3f(0.76, 0.78, 0.84), vec3f(0.98, 0.74, 0.28), smoothstep(0.72, 0.98, r.y));
    *outScale = vec3f(0.022, 0.010, 0.010);
  } else {
    // Crisp Photogrammetry Floating Calibration Halo Splats
    let a = r.x * TAU;
    let el = (r.y - 0.5) * PI * 0.75;
    let rad = 1.62 + r.z * 0.55;
    *outPos = vec3f(cos(a) * cos(el) * rad, sin(el) * rad * 0.82, sin(a) * cos(el) * rad);
    *outTan = normalize(vec3f(-sin(a), cos(el), cos(a)));
    *outCol = mix(vec3f(0.18, 0.68, 1.0), vec3f(1.0, 0.36, 0.18), r2.y);
    *outScale = vec3f(0.026, 0.006, 0.006);
  }
}

// Procedural 3DGS Scan B: Brutalist Obsidian-Chrome Megastructure Lattice + Neon Energy Core
fn sampleScanB(id: u32, r: vec3f, r2: vec3f, outPos: ptr<function, vec3f>, outTan: ptr<function, vec3f>, outCol: ptr<function, vec3f>, outScale: ptr<function, vec3f>) {
  let bucket = id % 16u;
  if (bucket < 6u) {
    // Recursive Brutalist Cantilevered Monolith Slabs (X/Y/Z orthogonal hyper-architecture!)
    let slab = id % 9u;
    let sy = (f32(slab) / 8.0 - 0.5) * 2.15;
    let rotIdx = f32(slab) * 0.52;
    let lx = (r.x - 0.5) * (1.85 - abs(sy) * 0.45);
    let lz = (r.y - 0.5) * 0.62;
    let ly = sy + (r.z - 0.5) * 0.07;
    let p = rotY(vec3f(lx, ly, lz), rotIdx);
    *outPos = p;
    *outTan = rotY(vec3f(1.0, 0.0, 0.0), rotIdx);
    let edge = smoothstep(0.84, 0.99, abs(r.x - 0.5) * 2.0);
    let edgeCol = select(vec3f(0.08, 0.92, 1.0), vec3f(1.0, 0.24, 0.12), (slab & 1u) == 0u);
    *outCol = mix(vec3f(0.14, 0.18, 0.26), edgeCol * 1.65, edge);
    *outScale = vec3f(0.024, 0.009, 0.009);
  } else if (bucket < 11u) {
    // 4 Towering Vertical Obsidian/Chrome Pylons + Cross-Trusses
    let py = id % 4u;
    let sx = select(-1.0, 1.0, (py & 1u) != 0u) * 1.05;
    let sz = select(-1.0, 1.0, (py & 2u) != 0u) * 1.05;
    let h = (r.x - 0.5) * 2.55;
    let ox = (r.y - 0.5) * 0.22;
    let oz = (r.z - 0.5) * 0.22;
    *outPos = vec3f(sx + ox, h, sz + oz);
    *outTan = vec3f(0.0, 1.0, 0.0);
    let band = smoothstep(0.86, 0.98, abs(sin(h * 14.0)));
    *outCol = mix(vec3f(0.24, 0.30, 0.42), vec3f(0.22, 0.96, 1.0) * 1.55, band);
    *outScale = vec3f(0.021, 0.009, 0.009);
  } else {
    // Central Floating Hyper-Sphere Energy Core & Geodesic Ring
    let a = r.x * TAU;
    let b = (r.y - 0.5) * PI;
    let isRing = (id % 3u) == 0u;
    if (isRing) {
      let rad = 1.42 + (r.z - 0.5) * 0.06;
      let p = vec3f(cos(a) * rad, sin(a * 2.0) * 0.36, sin(a) * rad);
      *outPos = p;
      *outTan = normalize(vec3f(-sin(a), cos(a * 2.0) * 0.5, cos(a)));
      *outCol = vec3f(1.0, 0.28, 0.14) * 1.55;
      *outScale = vec3f(0.026, 0.008, 0.008);
    } else {
      let rad = 0.48 + 0.06 * sin(a * 6.0) * cos(b * 6.0);
      *outPos = vec3f(cos(a) * cos(b) * rad, sin(b) * rad, sin(a) * cos(b) * rad);
      *outTan = normalize(vec3f(-sin(a), 0.4, cos(a)));
      *outCol = mix(vec3f(0.16, 0.84, 1.0), vec3f(0.95, 0.98, 1.0), r2.x);
      *outScale = vec3f(0.016, 0.010, 0.010);
    }
  }
}

@compute @workgroup_size(256)
fn cs_project(@builtin(global_invocation_id) gid: vec3u) {
  let id = gid.x;
  if (id >= 65536u) { return; }

  let time = u.camPosTime.w;
  let morph = clamp(u.params.x, 0.0, 1.0);
  let collapse = clamp(u.params.y, 0.0, 1.0);
  let splatScale = max(0.25, u.params.z);
  let shShift = u.params.w;

  let r1 = hash3(id, 1u);
  let r2 = hash3(id, 2u);

  var posA: vec3f; var tanA: vec3f; var colA: vec3f; var sclA: vec3f;
  var posB: vec3f; var tanB: vec3f; var colB: vec3f; var sclB: vec3f;
  sampleScanA(id, r1, r2, &posA, &tanA, &colA, &sclA);
  sampleScanB(id, r1, r2, &posB, &tanB, &colB, &sclB);

  // Staggered per-Gaussian latent phase transition (creates dramatic wave-front morphing!)
  let wave = smoothstep(0.0, 1.0, clamp((morph * 1.45) - (r1.z * 0.45), 0.0, 1.0));
  let midSwirl = sin(wave * PI);

  var pos = mix(posA, posB, wave);
  var tanDir = normalize(mix(tanA, tanB, wave) + vec3f(1e-4, 0.0, 0.0));
  var col = mix(colA, colB, wave);
  var scl = mix(sclA, sclB, wave);

  // Mid-transition latent manifold curl swirl
  if (midSwirl > 0.001) {
    let swirlAng = midSwirl * (1.8 + r2.x * 1.4) * select(-1.0, 1.0, (id & 1u) == 0u);
    pos = rotY(pos, swirlAng);
    pos += normalize(pos + vec3f(1e-4)) * midSwirl * (0.28 * (r2.y - 0.35));
    tanDir = normalize(rotY(tanDir, swirlAng));
  }

  // Jolt Physics Localized Covariance Disruptors!
  var localBlowout = collapse;
  let jCount = u32(u.resCount.z);
  for (var j = 0u; j < jCount; j++) {
    let jb = u.joltPosRad[j];
    let diff = pos - jb.xyz;
    let d = length(diff);
    let rad = jb.w * 1.65;
    if (d < rad && d > 1e-4) {
      let f = 1.0 - d / rad;
      let f2 = f * f;
      localBlowout = max(localBlowout, f2 * 1.25);
      pos += (diff / d) * f2 * 0.48;
      tanDir = normalize(mix(tanDir, normalize(diff), f2 * 0.85));
    }
  }

  // 3DGS Overfit / Unconverged Eigenvector Needle Blowout!
  // 22% of splats explode into dramatic razor-sharp translucent glass needles & shards while 78%
  // condense into crisp crystalline point-cloud dust -> zero milky overdraw, 60+ FPS, ultra-sharp!
  let blowout = clamp(localBlowout + midSwirl * 0.48, 0.0, 1.25);
  if (blowout > 0.01) {
    let spikeSeed = hash(id * 747796405u + 991u);
    let isSpike = spikeSeed > 0.78;
    let driftDir = normalize(vec3f(r2.x - 0.5, r2.y - 0.5, r2.z - 0.5) + tanDir * 1.6);
    let driftMag = blowout * blowout * select(0.28 + 0.45 * spikeSeed, 0.55 + 1.25 * spikeSeed, isSpike);
    pos += driftDir * driftMag;
    if (isSpike) {
      scl.x *= (1.0 + blowout * (5.5 + 7.5 * spikeSeed));
      scl.y *= mix(1.0, 0.24, clamp(blowout, 0.0, 1.0));
    } else {
      scl.x *= mix(1.0, 0.65, clamp(blowout, 0.0, 1.0));
      scl.y *= mix(1.0, 0.45, clamp(blowout, 0.0, 1.0));
    }
    tanDir = normalize(mix(tanDir, driftDir, clamp(blowout * 0.8, 0.0, 0.95)));
  }

  // Slow sculptural rotation so the monument breathes
  pos = rotY(pos, time * 0.14);
  tanDir = rotY(tanDir, time * 0.14);

  // Transform into Filament camera eye space
  let rel = pos - u.camPosTime.xyz;
  let camX = dot(rel, u.camRightP00.xyz);
  let camY = dot(rel, u.camUpP11.xyz);
  let viewZ = dot(rel, u.camFwdNear.xyz);

  if (viewZ < max(0.18, u.camFwdNear.w) || viewZ > 16.0) {
    splats[id] = Splat2D(vec4f(2.0, 2.0, 99.0, 0.0), vec4f(0.0), vec4f(0.0));
    return;
  }

  let p00 = u.camRightP00.w;
  let p11 = u.camUpP11.w;
  let ndcX = (camX * p00) / viewZ;
  let ndcY = (camY * p11) / viewZ;
  if (abs(ndcX) > 1.38 || abs(ndcY) > 1.38) {
    splats[id] = Splat2D(vec4f(2.0, 2.0, 99.0, 0.0), vec4f(0.0), vec4f(0.0));
    return;
  }

  // Exact EWA Jacobian projection of 3D tangent & perpendicular minor axis into 2D NDC!
  let tCamX = dot(tanDir, u.camRightP00.xyz);
  let tCamY = dot(tanDir, u.camUpP11.xyz);
  let tCamZ = dot(tanDir, u.camFwdNear.xyz);
  // Perspective Jacobian J = [p00/z, 0, -p00*x/z^2; 0, p11/z, -p11*y/z^2]
  let jMaj = vec2f(
    (tCamX - (camX / viewZ) * tCamZ) * (p00 / viewZ),
    (tCamY - (camY / viewZ) * tCamZ) * (p11 / viewZ)
  );
  let majLen = length(jMaj);
  let majDir = select(vec2f(1.0, 0.0), jMaj / max(majLen, 1e-5), majLen > 1e-4);
  let aspect = u.resCount.x / max(1.0, u.resCount.y);
  // True orthogonal screen-space minor axis accounting for aspect ratio
  let minDir = normalize(vec2f(-majDir.y / aspect, majDir.x * aspect));

  let pxMin = 1.4 / max(1.0, u.resCount.y);
  let sMaj = clamp(scl.x * splatScale * (p11 / viewZ) * (0.50 + 0.50 * min(majLen * viewZ / max(p11, 0.1), 1.3)), pxMin, 0.135);
  let sMin = clamp(scl.y * splatScale * (p11 / viewZ), pxMin * 0.65, 0.032);

  let axis1 = vec2f(majDir.x / aspect, majDir.y) * sMaj;
  let axis2 = vec2f(minDir.x / aspect, minDir.y) * sMin;

  // High-contrast chiaroscuro museum gallery lighting + view-dependent Spherical Harmonics
  let viewDir = normalize(-rel);
  let shLobe = dot(viewDir, tanDir);
  let approxN = normalize(pos + vec3f(0.0, 0.15, 0.0));
  let keyLight = 0.16 + 0.92 * pow(max(dot(approxN, normalize(vec3f(0.60, 0.72, 0.35))), 0.0), 1.15);
  let rimLight = 0.35 * pow(1.0 - abs(dot(viewDir, approxN)), 2.2);
  let irid = vec3f(
    0.5 + 0.5 * cos(shLobe * 4.8 + time * 1.4 + 0.0),
    0.5 + 0.5 * cos(shLobe * 4.8 + time * 1.4 + 2.1),
    0.5 + 0.5 * cos(shLobe * 4.8 + time * 1.4 + 4.2)
  );
  var shadedCol = col * (keyLight + rimLight);
  shadedCol = mix(shadedCol, shadedCol * (0.55 + 0.95 * irid), clamp(shShift + blowout * 0.52, 0.0, 0.88));
  shadedCol += mix(vec3f(0.14, 0.88, 1.0), vec3f(1.0, 0.30, 0.14), r2.z) * (blowout * blowout * 0.42);

  let op = clamp(mix(0.88, 0.32, clamp(blowout * 0.9, 0.0, 1.0)), 0.14, 0.94);
  splats[id] = Splat2D(
    vec4f(ndcX, ndcY, viewZ, op),
    vec4f(axis1, axis2),
    vec4f(shadedCol, blowout)
  );
}
`;

const SPLAT_RENDER_WGSL = /* wgsl */ `
struct Splat2D {
  centerDepthOp: vec4f,
  axis1Axis2: vec4f,
  colorKind: vec4f,
};

@group(0) @binding(0) var<storage, read> splats: array<Splat2D>;

struct VsOut {
  @builtin(position) pos: vec4f,
  @location(0) localUv: vec2f,
  @location(1) color: vec3f,
  @location(2) depthOp: vec2f,
};

@vertex
fn vs_splat(@builtin(vertex_index) vid: u32, @builtin(instance_index) iid: u32) -> VsOut {
  let s = splats[iid];
  if (s.centerDepthOp.w <= 0.001) {
    return VsOut(vec4f(2.0, 2.0, 2.0, 1.0), vec2f(0.0), vec3f(0.0), vec2f(99.0, 0.0));
  }
  var corners = array<vec2f, 6>(
    vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0),
    vec2f(-1.0,  1.0), vec2f(1.0, -1.0), vec2f( 1.0, 1.0)
  );
  let c = corners[vid] * 2.15; // +/- 2.15 sigma tight Gaussian support (crisp & low overdraw!)
  let ndc = s.centerDepthOp.xy + s.axis1Axis2.xy * c.x + s.axis1Axis2.zw * c.y;
  return VsOut(
    vec4f(ndc, 0.0, 1.0),
    c,
    s.colorKind.rgb,
    vec2f(s.centerDepthOp.z, s.centerDepthOp.w)
  );
}

struct FsOit {
  @location(0) accum: vec4f,
  @location(1) reveal: vec4f,
};

@fragment
fn fs_splat(in: VsOut) -> FsOit {
  let r2 = dot(in.localUv, in.localUv);
  if (r2 > 4.6225) { discard; }
  let g = exp(-0.5 * r2);
  let a = clamp(in.depthOp.y * g, 0.0, 0.96);
  if (a < 0.003) { discard; }

  // McGuire-Bavoil Depth-Weighted Order-Independent Transparency:
  // Exponential z-weighting lets foreground 3DGS surfaces cleanly occlude back walls
  // while keeping translucent stretched covariance needles silky & flicker-free!
  let zNorm = clamp(in.depthOp.x / 4.2, 0.08, 3.0);
  let w = clamp(a * 12.0 / (1e-4 + pow(zNorm, 5.2)), 0.005, 4000.0);

  return FsOit(
    vec4f(in.color * a * w, a * w),
    vec4f(a, 0.0, 0.0, 1.0)
  );
}
`;

const RESOLVE_WGSL = /* wgsl */ `
struct VsOut { @builtin(position) pos: vec4f, @location(0) uv: vec2f };
@vertex fn vs_resolve(@builtin(vertex_index) vid: u32) -> VsOut {
  var pts = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
  let xy = pts[vid];
  return VsOut(vec4f(xy, 0.0, 1.0), vec2f(xy.x * 0.5 + 0.5, 0.5 - xy.y * 0.5));
}

@group(0) @binding(0) var accumTex: texture_2d<f32>;
@group(0) @binding(1) var revealTex: texture_2d<f32>;
@group(0) @binding(2) var samp: sampler;

@fragment
fn fs_resolve(@location(0) uv: vec2f) -> @location(0) vec4f {
  let acc = textureSample(accumTex, samp, uv);
  let rev = textureSample(revealTex, samp, uv).r; // product of (1 - alpha_i)

  // Deep museum gallery obsidian-cobalt studio backdrop with subtle horizon sweep
  let dCenter = length(uv - vec2f(0.5, 0.5));
  let bg = mix(vec3f(0.036, 0.048, 0.078), vec3f(0.012, 0.016, 0.028), clamp(dCenter * 1.45, 0.0, 1.0));

  let avgCol = acc.rgb / max(acc.a, 1e-4);
  let cov = clamp(1.0 - rev, 0.0, 1.0);
  var rgb = mix(bg, avgCol, cov);

  // Subtle architectural gallery studio tone mapping (ACES-like shoulder)
  rgb = (rgb * (2.51 * rgb + 0.03)) / (rgb * (2.43 * rgb + 0.59) + 0.14);
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(1.0)), 1.0);
}
`;

let ready = false;
let uBuf = null;
let splatBuf = null;
let compPipe = null;
let compBg = null;
let splatPipe = null;
let splatBg = null;
let resolvePipe = null;
let resolveBgl = null;
let samp = null;

let accumTex = null;
let revealTex = null;
let resolveBg = null;
let curW = 0;
let curH = 0;

function ensureTargets(device, w, h) {
  if (accumTex && curW === w && curH === h) return;
  if (accumTex) accumTex.destroy();
  if (revealTex) revealTex.destroy();
  curW = w;
  curH = h;
  accumTex = device.createTexture({
    size: [w, h, 1],
    format: 'rgba16float',
    usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING,
  });
  revealTex = device.createTexture({
    size: [w, h, 1],
    format: 'r16float',
    usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING,
  });
  resolveBg = device.createBindGroup({
    layout: resolveBgl,
    entries: [
      { binding: 0, resource: accumTex.createView() },
      { binding: 1, resource: revealTex.createView() },
      { binding: 2, resource: samp },
    ],
  });
}

function initGpu(device) {
  if (ready) return;
  // 6 * 16 + 8 * 16 = 224 bytes
  uBuf = device.createBuffer({
    size: 224,
    usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
  });
  // Splat2D = 3 * vec4f = 48 bytes * 65536 = 3.14 MB
  splatBuf = device.createBuffer({
    size: SPLAT_COUNT * 48,
    usage: GPUBufferUsage.STORAGE,
  });

  const compMod = device.createShaderModule({ code: COMPUTE_PROJ_WGSL });
  const compBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'uniform' } },
      { binding: 1, visibility: GPUShaderStage.COMPUTE, buffer: { type: 'storage' } },
    ],
  });
  compPipe = device.createComputePipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [compBgl] }),
    compute: { module: compMod, entryPoint: 'cs_project' },
  });
  compBg = device.createBindGroup({
    layout: compBgl,
    entries: [
      { binding: 0, resource: { buffer: uBuf } },
      { binding: 1, resource: { buffer: splatBuf } },
    ],
  });

  const splatMod = device.createShaderModule({ code: SPLAT_RENDER_WGSL });
  const splatBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.VERTEX, buffer: { type: 'read-only-storage' } },
    ],
  });
  splatPipe = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [splatBgl] }),
    vertex: { module: splatMod, entryPoint: 'vs_splat' },
    fragment: {
      module: splatMod,
      entryPoint: 'fs_splat',
      targets: [
        {
          format: 'rgba16float',
          blend: {
            color: { srcFactor: 'one', dstFactor: 'one', operation: 'add' },
            alpha: { srcFactor: 'one', dstFactor: 'one', operation: 'add' },
          },
        },
        {
          format: 'r16float',
          blend: {
            color: { srcFactor: 'zero', dstFactor: 'one-minus-src', operation: 'add' },
            alpha: { srcFactor: 'zero', dstFactor: 'one-minus-src-alpha', operation: 'add' },
          },
        },
      ],
    },
    primitive: { topology: 'triangle-list' },
  });
  splatBg = device.createBindGroup({
    layout: splatBgl,
    entries: [{ binding: 0, resource: { buffer: splatBuf } }],
  });

  const resMod = device.createShaderModule({ code: RESOLVE_WGSL });
  resolveBgl = device.createBindGroupLayout({
    entries: [
      { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
      { binding: 2, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
    ],
  });
  resolvePipe = device.createRenderPipeline({
    layout: device.createPipelineLayout({ bindGroupLayouts: [resolveBgl] }),
    vertex: { module: resMod, entryPoint: 'vs_resolve' },
    fragment: { module: resMod, entryPoint: 'fs_resolve', targets: [{ format: 'bgra8unorm' }] },
  });
  samp = device.createSampler({ magFilter: 'linear', minFilter: 'linear' });
  ready = true;
}

export function render(ctx) {
  const { device, canvas, width, height, time, params, camera, scene } = ctx;
  const w = width || 1920;
  const h = height || 1080;
  initGpu(device);
  ensureTargets(device, w, h);

  let camPos = [0, 0.2, 4.2];
  let camRight = [1, 0, 0];
  let camUp = [0, 1, 0];
  let camFwd = [0, 0, -1];
  let p00 = (h / Math.max(1, w)) / Math.tan((35 * Math.PI) / 360);
  let p11 = 1.0 / Math.tan((35 * Math.PI) / 360);
  let near = 0.05;

  if (camera && Array.isArray(camera.view) && camera.view.length === 16 &&
      Array.isArray(camera.proj) && camera.proj.length === 16) {
    const v = camera.view;
    const pr = camera.proj;
    const rx = v[0], ry = v[4], rz = v[8];
    const ux = v[1], uy = v[5], uz = v[9];
    const bx = v[2], by = v[6], bz = v[10];
    const tx = v[12], ty = v[13], tz = v[14];
    camRight = [rx, ry, rz];
    camUp = [ux, uy, uz];
    camFwd = [-bx, -by, -bz];
    camPos = [
      -(rx * tx + ux * ty + bx * tz),
      -(ry * tx + uy * ty + by * tz),
      -(rz * tx + uz * ty + bz * tz),
    ];
    if (Math.abs(pr[0]) > 1e-5) p00 = Math.abs(pr[0]);
    if (Math.abs(pr[5]) > 1e-5) p11 = Math.abs(pr[5]);
    if (Number.isFinite(camera.near) && camera.near > 0) near = camera.near;
  }

  const bodies = (scene && Array.isArray(scene.bodies)) ? scene.bodies : [];
  const joltPacked = new Float32Array(MAX_JOLT * 4);
  let jCount = 0;
  for (let i = 0; i < bodies.length && jCount < MAX_JOLT; i++) {
    const b = bodies[i];
    if (!b || b.mass <= 0) continue;
    joltPacked[jCount * 4 + 0] = b.x || 0;
    joltPacked[jCount * 4 + 1] = b.y || 0;
    joltPacked[jCount * 4 + 2] = b.z || 0;
    joltPacked[jCount * 4 + 3] = Math.max(0.28, Math.max(b.hx || 0.3, b.hy || 0.3));
    jCount++;
  }

  const p = params || {};
  const uData = new Float32Array(56);
  uData.set([
    camPos[0], camPos[1], camPos[2], time || 0,
    camRight[0], camRight[1], camRight[2], p00,
    camUp[0], camUp[1], camUp[2], p11,
    camFwd[0], camFwd[1], camFwd[2], near,
    Number(p.morph ?? 0.0), Number(p.collapse ?? 0.0), Number(p.scale ?? 1.0), Number(p.sh ?? 0.28),
    w, h, jCount, 0,
  ], 0);
  uData.set(joltPacked, 24);
  device.queue.writeBuffer(uBuf, 0, uData);

  const enc = device.createCommandEncoder();
  // 1. @compute EWA 3D->2D Covariance Projection & Latent Morph for 65,536 Gaussians
  {
    const cp = enc.beginComputePass();
    cp.setPipeline(compPipe);
    cp.setBindGroup(0, compBg);
    cp.dispatchWorkgroups(SPLAT_COUNT / 256);
    cp.end();
  }
  // 2. Hardware Instanced Depth-Weighted OIT Splatting (65,536 Elliptical Gaussians!)
  {
    const rp = enc.beginRenderPass({
      colorAttachments: [
        {
          view: accumTex.createView(),
          loadOp: 'clear',
          storeOp: 'store',
          clearValue: { r: 0, g: 0, b: 0, a: 0 },
        },
        {
          view: revealTex.createView(),
          loadOp: 'clear',
          storeOp: 'store',
          clearValue: { r: 1, g: 1, b: 1, a: 1 },
        },
      ],
    });
    rp.setPipeline(splatPipe);
    rp.setBindGroup(0, splatBg);
    rp.draw(6, SPLAT_COUNT);
    rp.end();
  }
  // 3. Filmic Resolve directly into Dawn's Zero-Copy 1080p IOSurface!
  {
    const outTex = canvas.getContext('webgpu').getCurrentTexture();
    const rp = enc.beginRenderPass({
      colorAttachments: [{
        view: outTex.createView(),
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: { r: 0, g: 0, b: 0, a: 1 },
      }],
    });
    rp.setPipeline(resolvePipe);
    rp.setBindGroup(0, resolveBg);
    rp.draw(3);
    rp.end();
  }
  device.queue.submit([enc.finish()]);
}
