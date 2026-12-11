// Depth Blur: rack-focus variable lens blur driven by a Depth map layer (Vision ONNX depth or 3D Z pass).
// --label:Blur
// --picture@depth:Depth Map
// --about:Blurs pixels proportionally to their distance from Focus using a linked Depth Map layer for cinematic rack-focus and MV depth separation.
diagnostic(off, derivative_uniformity);

struct FSIn {
  @builtin(position) pos: vec4<f32>,
};
struct FSOut {
  @location(0) color: vec4<f32>,
};
struct Knobs {
  @auto resolution: vec2<f32>,
  @auto time: f32,
  @range(0, 1, 0.01, 0.5)   focus: f32,
  @range(0, 0.5, 0.01, 0.1) dofRange: f32,
  @range(0, 64, 0.5, 18)    radius: f32,
  @toggle(0)                invert: f32,
  layerRect: vec4<f32>,
  depthBox: vec4<f32>,
};

@group(0) @binding(4) var<uniform> u: Knobs;
@group(0) @binding(1) var image_Sampler: sampler;
@group(0) @binding(0) var image_Texture: texture_2d<f32>;
@group(0) @binding(3) var depthPic_Sampler: sampler;
@group(0) @binding(2) var depthPic_Texture: texture_2d<f32>;

@fragment fn main(in: FSIn) -> FSOut {
  var out: FSOut;
  let uv = in.pos.xy / max(u.resolution, vec2<f32>(1.0));
  let base = textureSample(image_Texture, image_Sampler, uv);
  let duv = select(uv, u.depthBox.xy + uv * u.depthBox.zw, u.depthBox.z > 0.0);
  let dSample = textureSample(depthPic_Texture, depthPic_Sampler, duv);
  var d = dot(dSample.rgb, vec3<f32>(0.2126, 0.7152, 0.0722));
  if (u.invert > 0.5) {
    d = 1.0 - d;
  }
  let coc = clamp((abs(d - u.focus) - u.dofRange) / max(1.0 - u.dofRange, 0.001), 0.0, 1.0);
  let r = max(u.radius, 0.0) * coc;
  if (r < 0.5) {
    out.color = base;
    return out;
  }
  let spin = fract(sin(dot(floor(in.pos.xy), vec2<f32>(12.9898, 78.233))) * 43758.5469) * 6.28318548;
  var sum = vec4<f32>(0.0);
  const SAMPLES: i32 = 24;
  for (var i: i32 = 0; i < SAMPLES; i = i + 1) {
    let k = (f32(i) + 0.5) / f32(SAMPLES);
    let a = f32(i) * 2.39996314 + spin;
    let off = (sqrt(k) * r) * vec2<f32>(cos(a), sin(a)) / max(u.resolution, vec2<f32>(1.0));
    sum = sum + textureSample(image_Texture, image_Sampler, clamp(uv + off, vec2<f32>(0.0), vec2<f32>(1.0)));
  }
  out.color = sum / f32(SAMPLES);
  return out;
}
