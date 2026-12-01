// WebGPU 3D SDF Raymarcher: Twisting torus + orbiting orb outputting RGBA + linear depth for 3D Z-Merge.
export const TITLE = "WebGPU Raymarch 3D";
export const NEEDS_INPUT = false;
export const OUTPUTS_DEPTH = true;
export const NEEDS_CAMERA = true;

const state = {
  speed: 1.4,
  radius: 0.72,
  thickness: 0.24,
  zOffset: 0.0,
  tint: "#38e8ff",
};

// Standard lil-gui style setup: Motolii hooks these into ValuesCard + keyframes automatically.
export function setup({ gui }: { gui: any }) {
  gui.add(state, "speed", 0, 6, 0.05).name("Spin Speed");
  gui.add(state, "radius", 0.2, 2.0, 0.02).name("Torus Radius");
  gui.add(state, "thickness", 0.05, 0.6, 0.01).name("Tube Thick");
  gui.add(state, "zOffset", -3.0, 3.0, 0.05).name("Depth Offset");
  gui.addColor(state, "tint").name("Neon Tint");
}

const WGSL = /* wgsl */ `
struct Uniforms {
  time: f32,
  width: f32,
  height: f32,
  camZ: f32,
  radius: f32,
  thickness: f32,
  zOffset: f32,
  fovY: f32,
  tint: vec4f,
};
@group(0) @binding(0) var inputTex: texture_2d<f32>;
@group(0) @binding(1) var inputSamp: sampler;
@group(0) @binding(2) var<uniform> u: Uniforms;

struct FSOut {
  @location(0) color: vec4f,
  @location(1) depth: f32,
};

fn rot2(p: vec2f, a: f32) -> vec2f {
  let c = cos(a);
  let s = sin(a);
  return vec2f(p.x * c - p.y * s, p.x * s + p.y * c);
}

fn mapScene(p: vec3f) -> vec2f {
  let q0 = p - vec3f(0.0, 0.0, u.zOffset);
  var q = q0;
  let ry = rot2(vec2f(q.x, q.z), u.time);
  q.x = ry.x;
  q.z = ry.y;
  let rx = rot2(vec2f(q.y, q.z), u.time * 0.65);
  q.y = rx.x;
  q.z = rx.y;
  let tq = vec2f(length(q.xz) - u.radius, q.y);
  let dTorus = length(tq) - u.thickness;

  let orbPos = vec3f(cos(u.time * 1.3) * (u.radius + 0.35), sin(u.time * 1.1) * 0.4, sin(u.time * 1.3) * (u.radius + 0.35) + u.zOffset);
  let dOrb = length(p - orbPos) - 0.24;
  if (dOrb < dTorus) {
    return vec2f(dOrb, 2.0);
  }
  return vec2f(dTorus, 1.0);
}

fn calcNormal(p: vec3f) -> vec3f {
  let e = 0.0025;
  let d = mapScene(p).x;
  return normalize(vec3f(
    mapScene(p + vec3f(e, 0.0, 0.0)).x - d,
    mapScene(p + vec3f(0.0, e, 0.0)).x - d,
    mapScene(p + vec3f(0.0, 0.0, e)).x - d,
  ));
}

@fragment
fn fs_main(@location(0) uv: vec2f) -> FSOut {
  let aspect = u.width / max(u.height, 1.0);
  let ndc = vec2f(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
  let halfH = tan(u.fovY * 0.5);
  let ro = vec3f(0.0, 0.0, u.camZ);
  let rd = normalize(vec3f(ndc.x * aspect * halfH, ndc.y * halfH, -1.0));

  var t = 0.05;
  var hitMat = 0.0;
  for (var i = 0; i < 72; i++) {
    let h = mapScene(ro + rd * t);
    if (h.x < 0.002) {
      hitMat = h.y;
      break;
    }
    t += h.x;
    if (t > 25.0) {
      break;
    }
  }
  if (hitMat == 0.0) {
    return FSOut(vec4f(0.0), 0.0);
  }
  let pos = ro + rd * t;
  let n = calcNormal(pos);
  let lightDir = normalize(vec3f(0.55, 0.75, 0.65));
  let diff = max(dot(n, lightDir), 0.0);
  let viewDir = -rd;
  let halfVec = normalize(lightDir + viewDir);
  let spec = pow(max(dot(n, halfVec), 0.0), 42.0);
  let rim = pow(1.0 - max(dot(n, viewDir), 0.0), 3.0);

  let baseCol = select(vec3f(1.0, 0.42, 0.28), u.tint.rgb, hitMat < 1.5);
  let rgb = clamp(baseCol * (0.18 + 0.82 * diff) + vec3f(1.0) * spec * 0.65 + u.tint.rgb * rim * 0.45, vec3f(0.0), vec3f(1.0));
  // Linear camera-space Z distance along camera forward (-Z): matches Filament's linear_depth.
  let linearZ = t * (-rd.z);
  return FSOut(vec4f(rgb, 1.0), linearZ);
}
`;

function hexToRgb(hex: string): [number, number, number] {
  const h = hex.replace(/^#/, "");
  const n = parseInt(h.length === 6 ? h : "38e8ff", 16);
  return [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255];
}

export function render(ctx: any) {
  // Derive camera distance & vertical FOV from Motolii's shared camera when provided.
  let camZ = 4.5;
  let fovY = (45 * Math.PI) / 180;
  if (ctx.camera && Array.isArray(ctx.camera.view) && Array.isArray(ctx.camera.proj)) {
    const vz = Number(ctx.camera.view[14]);
    if (Number.isFinite(vz) && Math.abs(vz) > 0.1) camZ = -vz;
    const p11 = Number(ctx.camera.proj[5]);
    if (Number.isFinite(p11) && p11 > 0.01) fovY = 2 * Math.atan(1 / p11);
  }
  const [tr, tg, tb] = hexToRgb(state.tint);
  const uniforms = new Float32Array([
    ctx.time * state.speed,
    ctx.width,
    ctx.height,
    camZ,
    state.radius,
    state.thickness,
    state.zOffset,
    fovY,
    tr,
    tg,
    tb,
    1.0,
  ]);
  ctx.renderShader({ key: "raymarch_v1", wgsl: WGSL, uniforms, outputsDepth: true });
}
