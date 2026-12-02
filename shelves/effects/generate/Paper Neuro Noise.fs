/*{
    "DESCRIPTION": "Neuro Noise from @paper-design/shaders (Apache-2.0, github.com/paper-design/shaders; original algorithm by @zozuar) brought directly into Motolii via ISF -> glslang -> Tint -> WGSL.",
    "CREDIT": "Paper Design (Apache-2.0) / @zozuar",
    "ISFVSN": "2",
    "CATEGORIES": ["Generator"],
    "INPUTS": [
        { "NAME": "colorFront", "TYPE": "color", "DEFAULT": [1.0, 0.96, 0.90, 1.0], "LABEL": "Front Color" },
        { "NAME": "colorMid",   "TYPE": "color", "DEFAULT": [0.90, 0.20, 0.13, 1.0], "LABEL": "Mid Color" },
        { "NAME": "colorBack",  "TYPE": "color", "DEFAULT": [0.04, 0.04, 0.06, 1.0], "LABEL": "Back Color" },
        { "NAME": "brightness", "TYPE": "float", "DEFAULT": 0.15, "MIN": 0.0, "MAX": 1.2, "LABEL": "Brightness" },
        { "NAME": "contrast",   "TYPE": "float", "DEFAULT": 0.35, "MIN": 0.0, "MAX": 1.0, "LABEL": "Contrast" },
        { "NAME": "scale",      "TYPE": "float", "DEFAULT": 1.0,  "MIN": 0.2, "MAX": 3.0, "LABEL": "Scale" },
        { "NAME": "speed",      "TYPE": "float", "DEFAULT": 1.0,  "MIN": 0.0, "MAX": 4.0, "LABEL": "Speed" }
    ]
}*/

// Verbatim shader logic from github.com/paper-design/shaders/blob/main/packages/shaders/src/shaders/neuro-noise.ts (Apache-2.0)
vec2 rotate2d(vec2 uv, float th) {
    return mat2(cos(th), sin(th), -sin(th), cos(th)) * uv;
}

float neuroShape(vec2 uv, float t) {
    vec2 sine_acc = vec2(0.0);
    vec2 res = vec2(0.0);
    float sc = 8.0;
    for (int j = 0; j < 15; j++) {
        uv = rotate2d(uv, 1.0);
        sine_acc = rotate2d(sine_acc, 1.0);
        vec2 layer = uv * sc + float(j) + sine_acc - t;
        sine_acc += sin(layer);
        res += (0.5 + 0.5 * cos(layer)) / sc;
        sc *= 1.2;
    }
    return res.x + res.y;
}

void main() {
    vec2 aspect = vec2(RENDERSIZE.x / RENDERSIZE.y, 1.0);
    vec2 shape_uv = (isf_FragNormCoord - 0.5) * aspect * 2.0 * scale;
    shape_uv *= 0.13;

    float t = 0.5 * TIME * speed;
    float noise = neuroShape(shape_uv, t);

    noise = (1.0 + brightness) * noise * noise;
    noise = pow(max(noise, 0.0), 0.7 + 6.0 * contrast);
    noise = min(1.4, noise);

    float blend = smoothstep(0.7, 1.4, noise);

    vec4 frontC = colorFront;
    frontC.rgb *= frontC.a;
    vec4 midC = colorMid;
    midC.rgb *= midC.a;
    vec4 blendFront = mix(midC, frontC, blend);

    float safeNoise = max(noise, 0.0);
    vec3 color = blendFront.rgb * safeNoise;
    float opacity = clamp(blendFront.a * safeNoise, 0.0, 1.0);

    vec3 bgColor = colorBack.rgb * colorBack.a;
    color = color + bgColor * (1.0 - opacity);
    opacity = opacity + colorBack.a * (1.0 - opacity);

    color += (1.0 / 256.0) * (fract(sin(dot(0.014 * gl_FragCoord.xy, vec2(12.9898, 78.233))) * 43758.5453123) - 0.5);
    gl_FragColor = vec4(clamp(color, 0.0, 1.0), clamp(opacity, 0.0, 1.0));
}
