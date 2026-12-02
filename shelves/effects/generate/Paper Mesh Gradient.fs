/*{
    "DESCRIPTION": "Mesh Gradient from @paper-design/shaders (Apache-2.0, github.com/paper-design/shaders) brought directly into Motolii via ISF -> glslang -> Tint -> WGSL.",
    "CREDIT": "Paper Design (Apache-2.0)",
    "ISFVSN": "2",
    "CATEGORIES": ["Generator"],
    "INPUTS": [
        { "NAME": "color1",       "TYPE": "color", "DEFAULT": [0.95, 0.93, 0.89, 1.0], "LABEL": "Color 1" },
        { "NAME": "color2",       "TYPE": "color", "DEFAULT": [0.90, 0.20, 0.13, 1.0], "LABEL": "Color 2" },
        { "NAME": "color3",       "TYPE": "color", "DEFAULT": [0.06, 0.18, 0.88, 1.0], "LABEL": "Color 3" },
        { "NAME": "color4",       "TYPE": "color", "DEFAULT": [0.05, 0.05, 0.07, 1.0], "LABEL": "Color 4" },
        { "NAME": "distortion",   "TYPE": "float", "DEFAULT": 0.85, "MIN": 0.0, "MAX": 1.5, "LABEL": "Distortion" },
        { "NAME": "swirl",        "TYPE": "float", "DEFAULT": 0.70, "MIN": 0.0, "MAX": 1.5, "LABEL": "Swirl" },
        { "NAME": "grainMixer",   "TYPE": "float", "DEFAULT": 0.12, "MIN": 0.0, "MAX": 1.0, "LABEL": "Grain Mixer" },
        { "NAME": "grainOverlay", "TYPE": "float", "DEFAULT": 0.18, "MIN": 0.0, "MAX": 1.0, "LABEL": "Grain Overlay" },
        { "NAME": "speed",        "TYPE": "float", "DEFAULT": 1.0,  "MIN": 0.0, "MAX": 4.0, "LABEL": "Speed" }
    ]
}*/

// Verbatim shader logic from github.com/paper-design/shaders/blob/main/packages/shaders/src/shaders/mesh-gradient.ts (Apache-2.0)
vec2 rotate2d(vec2 uv, float th) {
    return mat2(cos(th), sin(th), -sin(th), cos(th)) * uv;
}

float hash21(vec2 p) {
    p = fract(p * vec2(0.3183099, 0.3678794)) + 0.1;
    p += dot(p, p + 19.19);
    return fract(p.x * p.y);
}

float valueNoise(vec2 st) {
    vec2 i = floor(st);
    vec2 f = fract(st);
    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));
    vec2 u = f * f * (3.0 - 2.0 * f);
    float x1 = mix(a, b, u.x);
    float x2 = mix(c, d, u.x);
    return mix(x1, x2, u.y);
}

vec2 getPosition(int i, float t) {
    float a = float(i) * 0.37;
    float b = 0.6 + fract(float(i) / 3.0) * 0.9;
    float c = 0.8 + fract(float(i + 1) / 4.0);
    float x = sin(t * b + a);
    float y = cos(t * c + a * 1.5);
    return 0.5 + 0.5 * vec2(x, y);
}

void main() {
    vec2 uv = isf_FragNormCoord;
    vec2 grainUV = uv * 1000.0;

    float mixerGrain = 0.0;
    if (grainMixer > 0.0) {
        mixerGrain = 0.4 * grainMixer * (valueNoise(grainUV) - 0.5);
    }

    float firstFrameOffset = 41.5;
    float t = 0.5 * (TIME * speed + firstFrameOffset);

    float radius = smoothstep(0.0, 1.0, length(uv - 0.5));
    float center = 1.0 - radius;
    for (float i = 1.0; i <= 2.0; i += 1.0) {
        uv.x += distortion * center / i * sin(t + i * 0.4 * smoothstep(0.0, 1.0, uv.y)) * cos(0.2 * t + i * 2.4 * smoothstep(0.0, 1.0, uv.y));
        uv.y += distortion * center / i * cos(t + i * 2.0 * smoothstep(0.0, 1.0, uv.x));
    }

    vec2 uvRotated = uv - vec2(0.5);
    float angle = 3.0 * swirl * radius;
    uvRotated = rotate2d(uvRotated, -angle) + vec2(0.5);

    vec4 cols[4];
    cols[0] = color1;
    cols[1] = color2;
    cols[2] = color3;
    cols[3] = color4;

    vec3 color = vec3(0.0);
    float opacity = 0.0;
    float totalWeight = 0.0;
    for (int i = 0; i < 4; i++) {
        vec2 pos = getPosition(i, t) + mixerGrain;
        vec3 colorFraction = cols[i].rgb * cols[i].a;
        float opacityFraction = cols[i].a;
        float dist = pow(length(uvRotated - pos), 3.5);
        float weight = 1.0 / (dist + 1e-3);
        color += colorFraction * weight;
        opacity += opacityFraction * weight;
        totalWeight += weight;
    }

    color /= max(1e-4, totalWeight);
    opacity /= max(1e-4, totalWeight);

    if (grainOverlay > 0.0) {
        float g = valueNoise(rotate2d(grainUV, 1.0) + vec2(3.0));
        g = mix(g, valueNoise(rotate2d(grainUV, 2.0) + vec2(-1.0)), 0.5);
        g = pow(max(g, 0.0), 1.3);
        float gv = g * 2.0 - 1.0;
        vec3 gc = vec3(step(0.0, gv));
        float gs = (grainOverlay <= 1.0 ? grainOverlay : sqrt(grainOverlay)) * abs(gv);
        gs = pow(max(gs, 0.0), 0.8);
        color = mix(color, gc, min(1.0, 0.35 * gs));
        opacity += 0.5 * gs;
    }

    gl_FragColor = vec4(clamp(color, 0.0, 1.0), clamp(opacity, 0.0, 1.0));
}
