// Layer Displace: warps this layer using another layer's luminance/color as a real-time displacement map.
// --sampler:mirror
// --picture@map:Displacement Map
// --track@strength:Strength,0,0.3,0.06,0.001
// --track@angle:Angle,-180,180,0,1
@group(0) @binding(0) var img: texture_2d<f32>;
@group(0) @binding(1) var samp: sampler;
@group(0) @binding(2) var mapTex: texture_2d<f32>;
@group(0) @binding(3) var mapSamp: sampler;

struct Params {
    strength: f32,
    angle: f32,
};
@group(0) @binding(4) var<uniform> p: Params;

@fragment
fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
    let m = textureSampleLevel(mapTex, mapSamp, uv, 0.0);
    let dx = (m.r - 0.5) * 2.0 * m.a;
    let dy = (m.g - 0.5) * 2.0 * m.a;
    let rad = p.angle * 0.0174532925;
    let ca = cos(rad);
    let sa = sin(rad);
    let off = vec2f(dx * ca - dy * sa, dx * sa + dy * ca) * p.strength;
    return textureSampleLevel(img, samp, uv + off, 0.0);
}
