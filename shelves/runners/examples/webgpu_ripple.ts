// WebGPU Chromatic Wave: GPU input-texture refraction + RGB split running natively in Deno WebGPU.
export const TITLE = "WebGPU Chromatic Wave";
export const NEEDS_INPUT = true;
export const OUTPUTS_DEPTH = false;

const state = {
  amount: 0.025,
  freq: 14.0,
  chroma: 0.012,
  speed: 3.0,
};

export function setup({ gui }: { gui: any }) {
  gui.add(state, "amount", 0, 0.12, 0.002).name("Wave Amount");
  gui.add(state, "freq", 2, 40, 0.5).name("Frequency");
  gui.add(state, "chroma", 0, 0.05, 0.001).name("Chroma Split");
  gui.add(state, "speed", 0, 12, 0.1).name("Speed");
}

const WGSL = /* wgsl */ `
struct Uniforms {
  time: f32,
  amount: f32,
  freq: f32,
  chroma: f32,
};
@group(0) @binding(0) var inputTex: texture_2d<f32>;
@group(0) @binding(1) var inputSamp: sampler;
@group(0) @binding(2) var<uniform> u: Uniforms;

@fragment
fn fs_main(@location(0) uv: vec2f) -> @location(0) vec4f {
  let centered = uv - vec2f(0.5);
  let dist = length(centered);
  let dir = select(vec2f(1.0, 0.0), normalize(centered), dist > 1e-4);
  let wave = sin(dist * u.freq - u.time) * u.amount;
  let baseUv = uv + dir * wave;
  let r = textureSampleLevel(inputTex, inputSamp, clamp(baseUv + dir * u.chroma, vec2f(0.0), vec2f(1.0)), 0.0).r;
  let g = textureSampleLevel(inputTex, inputSamp, clamp(baseUv, vec2f(0.0), vec2f(1.0)), 0.0).g;
  let b = textureSampleLevel(inputTex, inputSamp, clamp(baseUv - dir * u.chroma, vec2f(0.0), vec2f(1.0)), 0.0).b;
  let a = textureSampleLevel(inputTex, inputSamp, clamp(baseUv, vec2f(0.0), vec2f(1.0)), 0.0).a;
  return vec4f(r, g, b, a);
}
`;

export function render(ctx: any) {
  const uniforms = new Float32Array([
    ctx.time * state.speed,
    state.amount,
    state.freq,
    state.chroma,
  ]);
  ctx.renderShader({ key: "chromatic_wave_v1", wgsl: WGSL, uniforms, outputsDepth: false });
}
