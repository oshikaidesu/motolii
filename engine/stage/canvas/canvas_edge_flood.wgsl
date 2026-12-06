// Edge flood: a Jump-Flooding pass. Each pixel checks its 8 neighbours at
// stride `step_length` and keeps the shortest delta to the nearest edge
// (inward in xy, outward in zw). Run once per halving step_length, so a
// radius-R distance field completes in log2(R) passes.
struct Parameters { step_length: f32, a: f32, b: f32, c: f32 };
@group(0) @binding(0) var screen_texture: texture_2d<f32>;
@group(0) @binding(1) var near: sampler;
@group(0) @binding(2) var<uniform> instance: Parameters;
@fragment fn main(@builtin(position) frag: vec4f, @location(0) uv: vec2f) -> @location(0) vec4f {
    let dims = vec2i(textureDimensions(screen_texture));
    let step = i32(instance.step_length);
    let pos = vec2i(frag.xy);
    let own = textureLoad(screen_texture, pos, 0);
    var result = own.xy;
    var closest_dist = dot(result, result);
    var outer = own.zw;
    var closest_out = dot(outer, outer);
    for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) { continue; }
            let offset = vec2i(dx * step, dy * step);
            let neighbour_coord = pos + offset;
            if (any(neighbour_coord < vec2i(0)) || any(neighbour_coord >= dims)) { continue; }
            let seen = textureLoad(screen_texture, neighbour_coord, 0);
            let offset_f = vec2f(offset);
            if (seen.x < 4000.0) {
                let delta = seen.xy + offset_f;
                let dist_sq = dot(delta, delta);
                if (dist_sq < closest_dist) { closest_dist = dist_sq; result = delta; }
            }
            if (seen.z < 4000.0) {
                let out_delta = seen.zw + offset_f;
                let out_dist_sq = dot(out_delta, out_delta);
                if (out_dist_sq < closest_out) { closest_out = out_dist_sq; outer = out_delta; }
            }
        }
    }
    return vec4f(result, outer);
}
