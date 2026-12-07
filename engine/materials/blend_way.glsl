// blend_way.glsl: a thing laid on what is under it by reading it, for flat.mat and effected.mat (their `backdrop`, `blendWay`).
// The W3C's compositing ways, as After Effects and ThorVG have them, on the screen's own numbers (0 to 1): b what
// lies under, s what it lays on it.
float wayLum(vec3 c) { return dot(c, vec3(0.3, 0.59, 0.11)); }
vec3 wayClip(vec3 c) {
    float l = wayLum(c), n = min(c.r, min(c.g, c.b)), x = max(c.r, max(c.g, c.b));
    if (n < 0.0) c = l + (c - l) * l / max(l - n, 1e-5);
    if (x > 1.0) c = l + (c - l) * (1.0 - l) / max(x - l, 1e-5);
    return c;
}
vec3 waySetLum(vec3 c, float l) { return wayClip(c + (l - wayLum(c))); }
float waySat(vec3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
vec3 waySetSat(vec3 c, float sat) {
    float n = min(c.r, min(c.g, c.b)), x = max(c.r, max(c.g, c.b));
    return x > n ? (c - n) * sat / (x - n) : vec3(0.0);
}
vec3 waySoft(vec3 b, vec3 s) {
    vec3 d = mix(sqrt(b), ((16.0 * b - 12.0) * b + 4.0) * b, step(b, vec3(0.25)));
    return mix(b + (2.0 * s - 1.0) * (d - b), b - (1.0 - 2.0 * s) * b * (1.0 - b), step(s, vec3(0.5)));
}
vec3 wayHard(vec3 b, vec3 s) { return mix(1.0 - (1.0 - b) * (1.0 - (2.0 * s - 1.0)), b * 2.0 * s, step(s, vec3(0.5))); }
vec3 wayDodge(vec3 b, vec3 s) { return mix(min(vec3(1.0), b / max(1.0 - s, vec3(1e-5))), vec3(1.0), step(1.0, s)) * step(1e-5, b); }
vec3 wayBurn(vec3 b, vec3 s) { return mix(1.0 - min(vec3(1.0), (1.0 - b) / max(s, vec3(1e-5))), vec3(0.0), step(s, vec3(0.0))) * step(b, vec3(0.99999)) + step(vec3(0.99999), b); }
vec3 way(int k, vec3 b, vec3 s) {
    if (k == 1) return min(b, s);
    if (k == 2) return max(b, s);
    if (k == 3) return wayHard(s, b);   // (overlay: hard light with the two the other way round)
    if (k == 4) return waySoft(b, s);
    if (k == 5) return wayHard(b, s);
    if (k == 6) return wayDodge(b, s);   // (color dodge)
    if (k == 7) return wayBurn(b, s);   // (color burn)
    if (k == 8) return abs(b - s);
    if (k == 9) return b + s - 2.0 * b * s;
    if (k == 10) return waySetLum(waySetSat(s, waySat(b)), wayLum(b));   // (hue)
    if (k == 11) return waySetLum(waySetSat(b, waySat(s)), wayLum(b));   // (saturation)
    if (k == 12) return waySetLum(s, wayLum(b));   // (color)
    if (k == 13) return waySetLum(b, wayLum(s));   // (luminosity)
    if (k == 14) return b + s - 1.0;   // (linear burn)
    if (k == 15) return b + 2.0 * s - 1.0;   // (linear light)
    if (k == 16) return mix(wayDodge(b, 2.0 * s - 1.0), wayBurn(b, 2.0 * s), step(s, vec3(0.5)));   // (vivid light: burn below the middle, dodge above)
    if (k == 17) return mix(max(b, 2.0 * s - 1.0), min(b, 2.0 * s), step(s, vec3(0.5)));   // (pin light)
    if (k == 18) return wayLum(s) < wayLum(b) ? s : b;   // (darker color: the whole colour)
    if (k == 19) return wayLum(s) > wayLum(b) ? s : b;   // (lighter color)
    if (k == 20) return b - s;   // (subtract)
    if (k == 21) return mix(b / max(s, vec3(1e-5)), vec3(1.0), step(s, vec3(0.0)));   // (divide)
    if (k == 22) return b * s;   // (multiply — shader-side for continuous blend morphing)
    if (k == 23) return vec3(1.0) - (vec3(1.0) - b) * (vec3(1.0) - s);   // (screen)
    if (k == 24) return min(b + s, vec3(1.0));   // (add)
    return s;
}
vec3 toLight(vec3 c) { return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c)); }
vec3 toScreen(vec3 c) { return mix(c * 12.92, 1.055 * pow(max(c, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c)); }

vec3 wayEval(int k, vec3 b, vec3 s) {
    return k == 0 ? s : clamp(way(k, b, s), 0.0, 1.0);
}

float wayHash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}
float wayVNoise(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(wayHash21(i), wayHash21(i + vec2(1.0, 0.0)), u.x),
        mix(wayHash21(i + vec2(0.0, 1.0)), wayHash21(i + vec2(1.0, 1.0)), u.x),
        u.y);
}

// Laid on what is under by reading it: the way's colour where it is, as much of it as it is there. Where nothing is under,
// as itself: the W3C's (1 - ab) Cs + ab B.
// `blendWay` packs either a plain code (1..24) or two modes + 8-bit weight + 2-bit collapse operator:
//   kA | (kB << 5) | (uQ << 10) | (mode << 18)   [mode: 0=lerp, 1=quantum STBN, 2=ising spinodal, 3=cell voronoi]
vec3 wayLaid(vec4 c) {
    vec2 vp = getNormalizedViewportCoord().xy;
    vec4 below = textureLod(materialParams_backdrop, uvToRenderTargetUV(vp), 0.0);
    vec3 under = toScreen(below.a > 1e-4 ? below.rgb / below.a : vec3(0.0));
    vec3 over = toScreen(c.rgb / c.a);
    int packed = int(materialParams.blendWay + 0.5);
    int kA = packed & 31;
    int kB = (packed >> 5) & 31;
    int uQ = (packed >> 10) & 255;
    int mode = (packed >> 18) & 3;
    vec3 resA = wayEval(kA, under, over);
    vec3 res = resA;
    if (uQ > 0) {
        vec3 resB = wayEval(kB, under, over);
        float p = clamp(float(uQ) / 255.0, 0.0, 1.0);
        if (mode == 0) {
            res = mix(resA, resB, p);
        } else if (mode == 1) {
            // Conflict-driven STBN binary collapse: strict 0 or 1, zero translucency.
            float conflict = clamp(length(resA - resB), 0.0, 1.0);
            vec2 px = floor(gl_FragCoord.xy * 0.5) + vec2(p * 37.0 * (0.2 + conflict), p * 53.0);
            float n = fract(52.9829189 * fract(dot(px, vec2(0.06711056, 0.00583715))));
            res = n < p ? resB : resA;
        } else if (mode == 2) {
            // Critical Ising / spinodal fractal phase separation: conflict warps domain walls without biasing 50/50 balance.
            float conflict = clamp(length(resA - resB), 0.0, 1.0);
            vec2 q = vec2(wayVNoise(vp * 6.0 + vec2(p * 3.0, -p * 2.0)),
                          wayVNoise(vp * 6.0 + vec2(-p * 2.5 + 3.1, p * 3.5 + 1.7)));
            vec2 r = vp * 7.5 + (q - 0.5) * (2.2 + conflict * 1.4) + vec2(conflict * 0.65, -conflict * 0.45);
            float f = 0.5 * wayVNoise(r) + 0.3 * wayVNoise(r * 2.2) + 0.2 * wayVNoise(r * 4.7);
            float field = clamp((f - 0.5) * 1.65 + 0.5, 0.0, 1.0);
            res = field < p ? resB : resA;
        } else {
            // Voronoi fault-line binary subtraction.
            vec2 cell = floor(vp * vec2(10.0, 7.0));
            float h = wayHash21(cell + floor(p * 12.0));
            res = h < p ? resB : resA;
        }
    }
    vec3 mixed = mix(over, res, clamp(below.a, 0.0, 1.0));
    return toLight(mixed) * c.a;
}
