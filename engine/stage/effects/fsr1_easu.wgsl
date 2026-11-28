// AMD FidelityFX FSR 1.0 EASU (Edge Adaptive Spatial Upsampling).
// Source: https://github.com/GPUOpen-Effects/FidelityFX-FSR (MIT, Copyright (c)
// 2021 Advanced Micro Devices, Inc., ffx-fsr/ffx_fsr1.h: FsrEasuF).

@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;

fn luma2(c: vec3f) -> f32 {
  return c.b * 0.5 + (c.r * 0.5 + c.g);
}

fn load_src(p: vec2i, dims: vec2i) -> vec4f {
  return textureLoad(source, clamp(p, vec2i(0), dims - vec2i(1)), 0);
}

fn easu_set(dir: ptr<function, vec2f>, len: ptr<function, f32>, w: f32,
            lA: f32, lB: f32, lC: f32, lD: f32, lE: f32) {
  let dc = lD - lC;
  let cb = lC - lB;
  let lenX0 = max(abs(dc), abs(cb));
  let dirX = lD - lB;
  (*dir).x += dirX * w;
  var lenX = select(0.0, clamp(abs(dirX) / lenX0, 0.0, 1.0), lenX0 > 1e-6);
  lenX *= lenX;
  *len += lenX * w;

  let ec = lE - lC;
  let ca = lC - lA;
  let lenY0 = max(abs(ec), abs(ca));
  let dirY = lE - lA;
  (*dir).y += dirY * w;
  var lenY = select(0.0, clamp(abs(dirY) / lenY0, 0.0, 1.0), lenY0 > 1e-6);
  lenY *= lenY;
  *len += lenY * w;
}

fn easu_tap(aC: ptr<function, vec4f>, aW: ptr<function, f32>, off: vec2f,
            dir: vec2f, len2: vec2f, lob: f32, clp: f32, c: vec4f) {
  var v = vec2f(off.x * dir.x + off.y * dir.y, off.x * (-dir.y) + off.y * dir.x);
  v *= len2;
  let d2 = min(dot(v, v), clp);
  var wB = 0.4 * d2 - 1.0;
  var wA = lob * d2 - 1.0;
  wB *= wB;
  wA *= wA;
  wB = (25.0 / 16.0) * wB - (9.0 / 16.0);
  let w = wB * wA;
  *aC += c * w;
  *aW += w;
}

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let dims_u = textureDimensions(source, 0);
  let dims = vec2i(dims_u);
  let p_src = uv * vec2f(dims_u) - vec2f(0.5);
  let fp = floor(p_src);
  let pp = p_src - fp;
  let base = vec2i(fp);

  let b = load_src(base + vec2i( 0, -1), dims);
  let c = load_src(base + vec2i( 1, -1), dims);
  let e = load_src(base + vec2i(-1,  0), dims);
  let f = load_src(base + vec2i( 0,  0), dims);
  let g = load_src(base + vec2i( 1,  0), dims);
  let h = load_src(base + vec2i( 2,  0), dims);
  let i = load_src(base + vec2i(-1,  1), dims);
  let j = load_src(base + vec2i( 0,  1), dims);
  let k = load_src(base + vec2i( 1,  1), dims);
  let l = load_src(base + vec2i( 2,  1), dims);
  let n = load_src(base + vec2i( 0,  2), dims);
  let o = load_src(base + vec2i( 1,  2), dims);

  var dir = vec2f(0.0);
  var len: f32 = 0.0;
  easu_set(&dir, &len, (1.0 - pp.x) * (1.0 - pp.y), luma2(b.rgb), luma2(e.rgb), luma2(f.rgb), luma2(g.rgb), luma2(j.rgb));
  easu_set(&dir, &len, pp.x * (1.0 - pp.y),         luma2(c.rgb), luma2(f.rgb), luma2(g.rgb), luma2(h.rgb), luma2(k.rgb));
  easu_set(&dir, &len, (1.0 - pp.x) * pp.y,         luma2(f.rgb), luma2(i.rgb), luma2(j.rgb), luma2(k.rgb), luma2(n.rgb));
  easu_set(&dir, &len, pp.x * pp.y,                 luma2(g.rgb), luma2(j.rgb), luma2(k.rgb), luma2(l.rgb), luma2(o.rgb));

  let dirR0 = dot(dir, dir);
  if (dirR0 < (1.0 / 32768.0)) {
    dir = vec2f(1.0, 0.0);
  } else {
    dir *= inverseSqrt(dirR0);
  }

  len = len * 0.5;
  len *= len;
  let stretch = dot(dir, dir) / max(max(abs(dir.x), abs(dir.y)), 1e-6);
  let len2 = vec2f(1.0 + (stretch - 1.0) * len, 1.0 - 0.5 * len);
  let lob = 0.5 + ((0.25 - 0.04) - 0.5) * len;
  let clp = 1.0 / lob;

  let min4 = min(min(f, g), min(j, k));
  let max4 = max(max(f, g), max(j, k));

  var aC = vec4f(0.0);
  var aW: f32 = 0.0;
  easu_tap(&aC, &aW, vec2f( 0.0, -1.0) - pp, dir, len2, lob, clp, b);
  easu_tap(&aC, &aW, vec2f( 1.0, -1.0) - pp, dir, len2, lob, clp, c);
  easu_tap(&aC, &aW, vec2f(-1.0,  1.0) - pp, dir, len2, lob, clp, i);
  easu_tap(&aC, &aW, vec2f( 0.0,  1.0) - pp, dir, len2, lob, clp, j);
  easu_tap(&aC, &aW, vec2f( 0.0,  0.0) - pp, dir, len2, lob, clp, f);
  easu_tap(&aC, &aW, vec2f(-1.0,  0.0) - pp, dir, len2, lob, clp, e);
  easu_tap(&aC, &aW, vec2f( 1.0,  1.0) - pp, dir, len2, lob, clp, k);
  easu_tap(&aC, &aW, vec2f( 2.0,  1.0) - pp, dir, len2, lob, clp, l);
  easu_tap(&aC, &aW, vec2f( 2.0,  0.0) - pp, dir, len2, lob, clp, h);
  easu_tap(&aC, &aW, vec2f( 1.0,  0.0) - pp, dir, len2, lob, clp, g);
  easu_tap(&aC, &aW, vec2f( 1.0,  2.0) - pp, dir, len2, lob, clp, o);
  easu_tap(&aC, &aW, vec2f( 0.0,  2.0) - pp, dir, len2, lob, clp, n);

  return clamp(aC / max(aW, 1e-6), min4, max4);
}
