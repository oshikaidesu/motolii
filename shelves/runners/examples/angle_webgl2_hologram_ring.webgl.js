// Google ANGLE Native WebGL2 (GLSL ES 3.00) — Holographic Harmonic Resonance & Jolt Field!
// Runs unmodified OpenGL ES 3.00 GLSL directly on Apple Metal IOSurface via `angle.node`
// (zero CPU readback), coupled live to Jolt Physics rigid bodies (`NEEDS_SCENE`) and audio!
// --track@rings:Harmonic Rings,2,12,6,1
// --track@glow:Field Intensity,0.2,2.5,1.25,0.05
// --track@speed:Phase Speed,0.2,3.0,1.15,0.05
export const TITLE = 'ANGLE Native WebGL2 Hologram Field (GLSL ES 3.00)';
export const NEEDS_INPUT = false;
export const NEEDS_DEPTH = false;
export const OUTPUTS_DEPTH = false;
export const NEEDS_CAMERA = false;
export const NEEDS_SCENE = true;

const VS_SRC = `#version 300 es
precision highp float;
in vec2 aPos;
out vec2 vUv;
void main() {
  vUv = aPos * 0.5 + 0.5;
  gl_Position = vec4(aPos, 0.0, 1.0);
}
`;

const FS_SRC = `#version 300 es
precision highp float;
in vec2 vUv;
out vec4 fragColor;

uniform float uTime;
uniform vec2 uRes;
uniform float uRings;
uniform float uGlow;
uniform float uSpeed;
uniform float uBass;
uniform int uBodyCount;
uniform vec4 uBodies[8]; // xy = UV [0..1] (bottom-left GL), z = radius, w = impact

const float PI = 3.14159265359;

float ringLine(float d, float r, float w) {
  return smoothstep(w, w * 0.15, abs(d - r));
}

void main() {
  float aspect = uRes.x / max(1.0, uRes.y);
  // Flip Y for top-left logical coordinates matching Jolt screen projection
  vec2 uv = vec2(vUv.x, 1.0 - vUv.y);
  vec2 p = vec2((uv.x - 0.5) * aspect, uv.y - 0.5);

  float r = length(p);
  float ang = atan(p.y, p.x);

  // 1. Central GLSL ES 3.00 Geodesic Astrolabe / Harmonic Interferometer
  vec3 col = vec3(0.0);
  float alpha = 0.0;

  // Concentric precision telemetry rings with rotating dashed Vernier ticks
  float r1 = ringLine(r, 0.34, 0.0032);
  float r2 = ringLine(r, 0.44, 0.0022);
  float r3 = ringLine(r, 0.22 + sin(uTime * 1.6 * uSpeed) * 0.015, 0.0025);

  // Vernier angular ticks along outer ring (r in [0.425, 0.455])
  float tickBand = smoothstep(0.018, 0.002, abs(r - 0.44));
  float ticks = smoothstep(0.92, 0.985, cos((ang + uTime * 0.35 * uSpeed) * 36.0)) * tickBand;

  // Harmonic polar Fourier wave modulated by audio bass
  float waveR = 0.34 + (0.022 + uBass * 0.038) * sin(ang * uRings + uTime * 2.8 * uSpeed)
                     + 0.012 * cos(ang * (uRings * 2.0) - uTime * 4.1 * uSpeed);
  float waveGlow = exp(-abs(r - waveR) * 58.0);
  float waveCore = smoothstep(0.0055, 0.001, abs(r - waveR));

  // Sweeping radar phase sector
  float sweepAng = mod(ang - uTime * 1.45 * uSpeed + PI * 4.0, 2.0 * PI);
  float sweep = exp(-sweepAng * 3.8) * smoothstep(0.45, 0.18, r) * smoothstep(0.14, 0.22, r);

  vec3 emerald = vec3(0.12, 0.96, 0.72);
  vec3 cyan    = vec3(0.20, 0.88, 1.00);
  vec3 gold    = vec3(1.00, 0.82, 0.32);

  col += emerald * (waveCore * 1.35 + waveGlow * 0.55) * uGlow;
  col += cyan * (r1 * 0.65 + r2 * 0.45 + r3 * 0.55 + ticks * 0.85 + sweep * 0.42) * uGlow;
  alpha = clamp((waveCore * 0.92 + waveGlow * 0.45 + r1 * 0.65 + r2 * 0.45 + r3 * 0.55 + ticks * 0.8 + sweep * 0.32) * 0.88, 0.0, 0.95);

  // 2. Live Jolt Physics Body Interference Ripples + Tangent Connecting Vectors!
  float fieldSum = 0.0;
  for (int i = 0; i < 8; i++) {
    if (i >= uBodyCount) break;
    vec4 b = uBodies[i];
    vec2 dp = vec2((uv.x - b.x) * aspect, uv.y - b.y);
    float d = length(dp);
    // Expanding concentric GLSL ES 3.00 harmonic interference rings around every Jolt body
    float ripple = sin(d * 52.0 - uTime * 6.5 * uSpeed + float(i) * 1.3);
    float env = exp(-d * 5.2) * smoothstep(b.z * 0.6, b.z * 1.15, d);
    fieldSum += ripple * env;

    // Crisp emerald orbital lock-on reticle around each Jolt body
    float ba = atan(dp.y, dp.x) + uTime * (i % 2 == 0 ? 1.2 : -1.2);
    float bracket = smoothstep(0.35, 0.55, abs(sin(ba * 2.0)));
    float lockRing = ringLine(d, b.z * 1.32, 0.0028) * bracket;
    col += mix(emerald, gold, clamp(b.w * 0.4, 0.0, 1.0)) * lockRing * 1.25 * uGlow;
    alpha = max(alpha, clamp(lockRing * 0.92, 0.0, 0.95));
  }

  float interf = smoothstep(0.55, 0.95, abs(fieldSum));
  col += mix(emerald, cyan, 0.45) * interf * 0.72 * uGlow;
  alpha = max(alpha, clamp(interf * 0.58, 0.0, 0.85));

  // Subtle corner ANGLE badge tick frame (proving full 1080p native WebGL2 coverage)
  vec2 edgeDist = min(uv, 1.0 - uv);
  float cornerMask = step(max(edgeDist.x, edgeDist.y), 0.99);
  float border = ringLine(min(edgeDist.x * aspect, edgeDist.y), 0.022, 0.0012) * cornerMask;
  col += emerald * border * 0.22;
  alpha = max(alpha, border * 0.25);

  fragColor = vec4(clamp(col, 0.0, 1.0), clamp(alpha, 0.0, 0.95));
}
`;

let prog = null;
let vao = null;
let vbo = null;
let locs = null;

function compile(gl, type, src) {
  const sh = gl.createShader(type);
  gl.shaderSource(sh, src);
  gl.compileShader(sh);
  if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
    const log = gl.getShaderInfoLog(sh);
    throw new Error('ANGLE WebGL2 shader compile failed: ' + log);
  }
  return sh;
}

function ensureGl(gl) {
  if (prog) return;
  const vs = compile(gl, gl.VERTEX_SHADER, VS_SRC);
  const fs = compile(gl, gl.FRAGMENT_SHADER, FS_SRC);
  prog = gl.createProgram();
  gl.attachShader(prog, vs);
  gl.attachShader(prog, fs);
  gl.linkProgram(prog);
  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
    throw new Error('ANGLE WebGL2 link failed: ' + gl.getProgramInfoLog(prog));
  }
  gl.deleteShader(vs);
  gl.deleteShader(fs);

  vao = gl.createVertexArray();
  gl.bindVertexArray(vao);
  vbo = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
  const aPos = gl.getAttribLocation(prog, 'aPos');
  gl.enableVertexAttribArray(aPos);
  gl.vertexAttribPointer(aPos, 2, gl.FLOAT, false, 0, 0);
  gl.bindVertexArray(null);

  locs = {
    uTime: gl.getUniformLocation(prog, 'uTime'),
    uRes: gl.getUniformLocation(prog, 'uRes'),
    uRings: gl.getUniformLocation(prog, 'uRings'),
    uGlow: gl.getUniformLocation(prog, 'uGlow'),
    uSpeed: gl.getUniformLocation(prog, 'uSpeed'),
    uBass: gl.getUniformLocation(prog, 'uBass'),
    uBodyCount: gl.getUniformLocation(prog, 'uBodyCount'),
    uBodies: gl.getUniformLocation(prog, 'uBodies'),
  };
}

export function render(ctx) {
  const { gl, width, height, time, params, scene, audio } = ctx;
  const w = width || 1920;
  const h = height || 1080;
  ensureGl(gl);

  const p = params || {};
  const halfH = 1.61;
  const halfW = halfH * (w / Math.max(1, h));
  const rawBodies = (scene && Array.isArray(scene.bodies)) ? scene.bodies : [];
  const packed = new Float32Array(8 * 4);
  let count = 0;
  for (let i = 0; i < rawBodies.length && count < 8; i++) {
    const b = rawBodies[i];
    if (!b || b.mass <= 0) continue;
    packed[count * 4 + 0] = 0.5 + (b.x || 0) / (2 * halfW);
    packed[count * 4 + 1] = 0.5 - (b.y || 0) / (2 * halfH);
    packed[count * 4 + 2] = Math.max(0.05, Math.min(0.14, (Math.max(b.hx || 0.2, b.hy || 0.2) * 1.05) / (2 * halfH)));
    packed[count * 4 + 3] = b.impact || 0;
    count++;
  }

  gl.viewport(0, 0, w, h);
  gl.disable(gl.DEPTH_TEST);
  gl.disable(gl.BLEND);
  gl.clearColor(0, 0, 0, 0);
  gl.clear(gl.COLOR_BUFFER_BIT);

  gl.useProgram(prog);
  gl.uniform1f(locs.uTime, time || 0);
  gl.uniform2f(locs.uRes, w, h);
  gl.uniform1f(locs.uRings, Number(p.rings ?? 6.0));
  gl.uniform1f(locs.uGlow, Number(p.glow ?? 1.25));
  gl.uniform1f(locs.uSpeed, Number(p.speed ?? 1.15));
  gl.uniform1f(locs.uBass, (audio && Number.isFinite(audio.bass)) ? audio.bass : 0.0);
  gl.uniform1i(locs.uBodyCount, count);
  gl.uniform4fv(locs.uBodies, packed);

  gl.bindVertexArray(vao);
  gl.drawArrays(gl.TRIANGLES, 0, 3);
  gl.bindVertexArray(null);
}
