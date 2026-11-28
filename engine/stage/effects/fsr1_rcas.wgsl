// AMD FidelityFX FSR 1.0 RCAS (Robust Contrast Adaptive Sharpening).
// Source: https://github.com/GPUOpen-Effects/FidelityFX-FSR (MIT, Copyright (c)
// 2021 Advanced Micro Devices, Inc., ffx-fsr/ffx_fsr1.h: FsrRcasF).

struct RcasParams {
  sharpness: f32,
  _pad0: f32,
  _pad1: f32,
  _pad2: f32,
};

@group(0) @binding(0) var source: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;
@group(0) @binding(2) var<uniform> params: RcasParams;

const FSR_RCAS_LIMIT: f32 = 0.1875;

fn luma2(c: vec3f) -> f32 {
  return c.b * 0.5 + (c.r * 0.5 + c.g);
}

fn load_px(p: vec2i, dims: vec2i) -> vec4f {
  return textureLoad(source, clamp(p, vec2i(0), dims - vec2i(1)), 0);
}

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
  let dims = vec2i(textureDimensions(source, 0));
  let sp = vec2i(frag.xy);
  let b = load_px(sp + vec2i( 0, -1), dims).rgb;
  let d = load_px(sp + vec2i(-1,  0), dims).rgb;
  let ee = load_px(sp, dims);
  let e = ee.rgb;
  let f = load_px(sp + vec2i( 1,  0), dims).rgb;
  let h = load_px(sp + vec2i( 0,  1), dims).rgb;

  let bL = luma2(b); let dL = luma2(d); let eL = luma2(e); let fL = luma2(f); let hL = luma2(h);
  let span = max(max(max(bL, dL), max(eL, fL)), hL) - min(min(min(bL, dL), min(eL, fL)), hL);
  var nz = 0.25 * (bL + dL + fL + hL) - eL;
  nz = select(0.0, clamp(abs(nz) / span, 0.0, 1.0), span > 1e-6);
  nz = -0.5 * nz + 1.0;

  let mn4 = min(min(b, d), min(f, h));
  let mx4 = max(max(b, d), max(f, h));
  let hitMin = min(mn4, e) / max(4.0 * mx4, vec3f(1e-6));
  let hitMax = (vec3f(1.0) - max(mx4, e)) / min(4.0 * mn4 - vec3f(4.0), vec3f(-1e-6));
  let lobeRGB = max(-hitMin, hitMax);
  let sharp = exp2(-clamp(params.sharpness, 0.0, 2.0));
  var lobe = max(-FSR_RCAS_LIMIT, min(max(lobeRGB.r, max(lobeRGB.g, lobeRGB.b)), 0.0)) * sharp;
  lobe *= nz;

  let rcpL = 1.0 / (4.0 * lobe + 1.0);
  let rgb = (lobe * (b + d + h + f) + e) * rcpL;
  let a = clamp(ee.a, 0.0, 1.0);
  // Keep premultiplied alpha invariant (rgb <= a) to avoid fringing on alpha edges.
  return vec4f(clamp(rgb, vec3f(0.0), vec3f(a)), a);
}
