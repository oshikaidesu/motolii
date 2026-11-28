/*{
    "CATEGORIES": [
        "Stylize",
        "Holo"
    ],
    "CREDIT": "Dmitry Kurash (holospot, MIT) — physically-based diffraction grating foil",
    "DESCRIPTION": "Physically-based holographic diffraction grating foil (Prism Rainbow: thin-phase sinusoidal grating with Bessel order efficiencies, CIE spectral dispersion, clear coat, and micro-waviness).",
    "ISFVSN": "2",
    "INPUTS": [
        {
            "NAME": "inputImage",
            "TYPE": "image"
        },
        {
            "NAME": "pattern",
            "LABEL": "Pattern",
            "TYPE": "long",
            "VALUES": [0, 1, 2],
            "LABELS": ["Linear", "Concentric (CD)", "Radial"],
            "DEFAULT": 1
        },
        {
            "NAME": "pitchNm",
            "LABEL": "Pitch (nm)",
            "TYPE": "float",
            "DEFAULT": 1150.0,
            "MIN": 500.0,
            "MAX": 2000.0
        },
        {
            "NAME": "depthNm",
            "LABEL": "Groove Depth (nm)",
            "TYPE": "float",
            "DEFAULT": 95.0,
            "MIN": 0.0,
            "MAX": 200.0
        },
        {
            "NAME": "grooveAngle",
            "LABEL": "Groove Angle",
            "TYPE": "float",
            "DEFAULT": 120.0,
            "MIN": 0.0,
            "MAX": 180.0
        },
        {
            "NAME": "tiltX",
            "LABEL": "Tilt X",
            "TYPE": "float",
            "DEFAULT": 0.42,
            "MIN": -1.2,
            "MAX": 1.2
        },
        {
            "NAME": "tiltY",
            "LABEL": "Tilt Y",
            "TYPE": "float",
            "DEFAULT": -0.14,
            "MIN": -1.2,
            "MAX": 1.2
        },
        {
            "NAME": "autoTilt",
            "LABEL": "Auto Tilt Speed",
            "TYPE": "float",
            "DEFAULT": 0.5,
            "MIN": 0.0,
            "MAX": 3.0
        },
        {
            "NAME": "fanDeg",
            "LABEL": "Fan Spread",
            "TYPE": "float",
            "DEFAULT": 6.5,
            "MIN": 1.0,
            "MAX": 22.0
        },
        {
            "NAME": "roughnessDeg",
            "LABEL": "Roughness",
            "TYPE": "float",
            "DEFAULT": 0.25,
            "MIN": 0.05,
            "MAX": 3.0
        },
        {
            "NAME": "waviness",
            "LABEL": "Waviness",
            "TYPE": "float",
            "DEFAULT": 0.22,
            "MIN": 0.0,
            "MAX": 1.5
        },
        {
            "NAME": "wear",
            "LABEL": "Micro Wear",
            "TYPE": "float",
            "DEFAULT": 0.25,
            "MIN": 0.0,
            "MAX": 1.0
        },
        {
            "NAME": "tintMode",
            "LABEL": "Lacquer Tint",
            "TYPE": "long",
            "VALUES": [0, 1, 2],
            "LABELS": ["Silver (Clear)", "Gold (Longpass)", "Cyan (Shortpass)"],
            "DEFAULT": 0
        },
        {
            "NAME": "foilBlend",
            "LABEL": "Foil Blend",
            "TYPE": "float",
            "DEFAULT": 1.0,
            "MIN": 0.0,
            "MAX": 1.0
        }
    ]
}*/

// Physically-based holographic diffraction grating ported from dmitrykurash/holospot (MIT).
const float PI = 3.14159265359;
const float DEG = 0.01745329252;
const float NC = 1.5;

float hash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

float vnoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + vec2(1.0, 0.0));
    float c = hash21(i + vec2(0.0, 1.0));
    float d = hash21(i + vec2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    mat2 rot = mat2(0.8, -0.6, 0.6, 0.8);
    for (int i = 0; i < 4; ++i) {
        v += a * vnoise(p);
        p = rot * p * 2.03 + vec2(17.1, 31.7);
        a *= 0.5;
    }
    return v;
}

// 8-term Bessel J_m(x) series for thin-phase sinusoidal grating efficiency.
float besselJ(int m, float x) {
    float h = 0.5 * x;
    float t = 1.0;
    for (int i = 1; i <= 4; ++i) {
        if (i <= m) t *= h / float(i);
    }
    float sum = 0.0;
    float h2 = h * h;
    float fm = float(m);
    for (int k = 0; k < 8; ++k) {
        sum += t;
        t *= -h2 / ((float(k) + 1.0) * (float(k) + 1.0 + fm));
    }
    return sum;
}

float orderEff(int m, float lam, float hNm, float ciIn, float coIn) {
    float x = min(PI * NC * hNm * (ciIn + coIn) / max(lam, 1.0), 5.5);
    float j = besselJ(m, x);
    return j * j;
}

// Wyman et al. (2013) analytic CIE 1931 XYZ -> linear sRGB colour matching.
vec3 cieLinearRgb(float lam) {
    if (lam < 360.0 || lam > 780.0) return vec3(0.0);
    float t1 = (lam - 442.0) * ((lam < 442.0) ? 0.0624 : 0.0374);
    float t2 = (lam - 599.8) * ((lam < 599.8) ? 0.0264 : 0.0323);
    float t3 = (lam - 501.1) * ((lam < 501.1) ? 0.0490 : 0.0382);
    float X = 0.362 * exp(-0.5 * t1 * t1) + 1.056 * exp(-0.5 * t2 * t2) - 0.065 * exp(-0.5 * t3 * t3);

    float u1 = (lam - 568.8) * ((lam < 568.8) ? 0.0213 : 0.0247);
    float u2 = (lam - 530.9) * ((lam < 530.9) ? 0.0613 : 0.0322);
    float Y = 0.821 * exp(-0.5 * u1 * u1) + 0.286 * exp(-0.5 * u2 * u2);

    float v1 = (lam - 437.0) * ((lam < 437.0) ? 0.0845 : 0.0278);
    float v2 = (lam - 459.0) * ((lam < 459.0) ? 0.0385 : 0.0725);
    float Z = 1.217 * exp(-0.5 * v1 * v1) + 0.681 * exp(-0.5 * v2 * v2);

    vec3 rgb = vec3(
         3.2406 * X - 1.5372 * Y - 0.4986 * Z,
        -0.9689 * X + 1.8758 * Y + 0.0415 * Z,
         0.0557 * X - 0.2040 * Y + 1.0570 * Z
    );
    return max(rgb, vec3(0.0));
}

// Lacquer spectral transmission (0=clear silver, 1=gold longpass, 2=cyan shortpass).
float lacquerDye(float lam) {
    if (tintMode == 1) {
        return mix(0.06, 1.0, smoothstep(470.0, 540.0, lam));
    }
    if (tintMode == 2) {
        return mix(0.08, 1.0, 1.0 - smoothstep(520.0, 610.0, lam));
    }
    return 1.0;
}

// 5-tap Gauss-Hermite spectral convolution around (lam, sigL).
vec3 convolvedSpectrum(float lam, float sigL) {
    float s = clamp(sigL, 4.0, 140.0);
    vec3 c = cieLinearRgb(lam) * lacquerDye(lam) * 0.34;
    c += (cieLinearRgb(lam - 0.85 * s) * lacquerDye(lam - 0.85 * s) +
          cieLinearRgb(lam + 0.85 * s) * lacquerDye(lam + 0.85 * s)) * 0.23;
    c += (cieLinearRgb(lam - 1.75 * s) * lacquerDye(lam - 1.75 * s) +
          cieLinearRgb(lam + 1.75 * s) * lacquerDye(lam + 1.75 * s)) * 0.10;
    return c;
}

// Snell refraction of unit vector D into lacquer of index NC (returns internal unit vector).
vec3 refractIn(vec3 D, vec3 N) {
    float c = clamp(dot(D, N), 0.0, 1.0);
    vec3 dt = (D - c * N) / NC;
    float cz = sqrt(max(1.0 - dot(dt, dt), 0.0001));
    return normalize(dt + cz * N);
}

float fresnelSchlick(float cosTheta, float f0) {
    return f0 + (1.0 - f0) * pow(clamp(1.0 - cosTheta, 0.0, 1.0), 5.0);
}

float ggxD(float ndh, float alpha) {
    float a2 = alpha * alpha;
    float d = ndh * ndh * (a2 - 1.0) + 1.0;
    return a2 / max(PI * d * d, 1e-5);
}

vec3 evalLight(
    vec3 Ldir,
    float lightRad,
    float lightSig,
    vec3 V,
    vec3 Vp,
    vec3 Nf,
    vec3 gHat,
    vec3 tHat,
    float invD,
    float hNm,
    float fanQ,
    float sigS,
    float coatAlpha
) {
    float ci = dot(Nf, Ldir);
    float co = dot(Nf, V);
    if (ci <= 0.0 || co <= 0.0) return vec3(0.0);

    vec3 Lp = refractIn(Ldir, Nf);
    float ciIn = dot(Nf, Lp);
    float coIn = dot(Nf, Vp);

    float tc = (1.0 - fresnelSchlick(ci, 0.04)) * (1.0 - fresnelSchlick(co, 0.04));

    vec3 H = NC * (Lp + Vp);
    float qg = dot(H, gHat);
    float qt = dot(H, tHat);
    float sn = dot(H, Nf);

    float sigQ2 = lightSig * lightSig + (sn * sigS) * (sn * sigS) + 0.00015;
    float sigT2 = sigQ2 + fanQ * fanQ;
    float alongFactor = exp(-0.5 * qt * qt / max(sigT2, 1e-5)) / sqrt(2.0 * PI * max(sigT2, 1e-5));

    vec3 diffRgb = vec3(0.0);
    for (int m = 1; m <= 3; ++m) {
        float fm = float(m);
        float lam = abs(qg) / (fm * invD);
        float sigL = sqrt(sigQ2) / (fm * invD) + lam * 0.008;
        if (lam + 2.5 * sigL >= 360.0 && lam - 2.5 * sigL <= 780.0) {
            float eff = orderEff(m, lam, hNm, ciIn, coIn);
            vec3 spec = convolvedSpectrum(lam, sigL);
            diffRgb += spec * (eff * alongFactor * lightRad * tc * 1.45);
        }
    }

    // Zeroth-order dyed mirror reflection weighted by J_0^2(Phi).
    vec3 Hsurf = normalize(Ldir + V);
    float ndh = max(dot(Nf, Hsurf), 0.0);
    float mirLobe = exp(-0.5 * (qg * qg + qt * qt) / max(sigQ2 * 2.2, 1e-4));
    vec3 mirColor = vec3(
        orderEff(0, 620.0, hNm, ciIn, coIn) * lacquerDye(620.0),
        orderEff(0, 540.0, hNm, ciIn, coIn) * lacquerDye(540.0),
        orderEff(0, 455.0, hNm, ciIn, coIn) * lacquerDye(455.0)
    );
    vec3 zeroRgb = mirColor * (mirLobe * lightRad * tc * 0.16);

    // Clear lacquer coat GGX specular reflection.
    float F = fresnelSchlick(max(dot(V, Hsurf), 0.0), 0.04);
    float D = ggxD(ndh, coatAlpha);
    vec3 coatRgb = vec3(F * D * lightRad * 0.018);

    return diffRgb + zeroRgb + coatRgb;
}

vec3 acesToneMap(vec3 x) {
    const float a = 2.51;
    const float b = 0.03;
    const float c = 2.43;
    const float d = 0.59;
    const float e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

void main() {
    vec2 uv = isf_FragNormCoord;
    vec4 src = IMG_THIS_NORM_PIXEL(inputImage);

    float aspect = RENDERSIZE.x / max(RENDERSIZE.y, 1.0);
    vec2 p = (uv - 0.5) * vec2(aspect, 1.0) * 2.0;

    // Smooth 3D card tilt (manual + gentle orbital auto-tilt when autoTilt > 0).
    float t = TIME * autoTilt;
    float ax = tiltX + (autoTilt > 0.001 ? 0.22 * sin(t * 0.9) : 0.0);
    float ay = tiltY + (autoTilt > 0.001 ? 0.18 * cos(t * 0.7) : 0.0);

    float cx = cos(ax), sx = sin(ax);
    float cy = cos(ay), sy = sin(ay);
    mat3 Rx = mat3(1.0, 0.0, 0.0, 0.0, cx, -sx, 0.0, sx, cx);
    mat3 Ry = mat3(cy, 0.0, sy, 0.0, 1.0, 0.0, -sy, 0.0, cy);
    mat3 R = Ry * Rx;

    // Surface point and macro tangent frame on tilted foil plane.
    vec3 X = R * vec3(p * 0.92, 0.0);
    vec3 T = normalize(R * vec3(1.0, 0.0, 0.0));
    vec3 B = normalize(R * vec3(0.0, 1.0, 0.0));
    vec3 N = normalize(R * vec3(0.0, 0.0, 1.0));

    // Gentle sheet waviness (~0.3 deg physical scale) + fine micro-wear / surface dust.
    float eps = 0.04;
    float w0 = fbm(p * 1.15 + vec2(3.1, 1.7));
    vec2 wGrad = vec2(
        fbm(p * 1.15 + vec2(3.1 + eps, 1.7)) - w0,
        fbm(p * 1.15 + vec2(3.1, 1.7 + eps)) - w0
    ) * (waviness * 0.32);

    float smudge = smoothstep(0.46, 0.82, fbm(p * 3.8 + vec2(7.3, -2.4))) * wear;
    vec2 pxCoord = gl_FragCoord.xy;
    float fineGrain = (hash21(floor(pxCoord)) - 0.5) * 0.022;
    float dustCluster = smoothstep(0.55, 0.88, fbm(p * 6.5 + vec2(-1.4, 4.2)));
    float dustSparkle = pow(hash21(floor(pxCoord * 0.5) + vec2(19.0, 7.0)), 14.0) * dustCluster * wear;
    vec2 scratchGrad = vec2(
        vnoise(vec2(p.x * 26.0 + p.y * 120.0, p.y * 1.8)) - 0.5,
        vnoise(vec2(p.x * 1.8, p.y * 26.0 - p.x * 110.0)) - 0.5
    ) * (wear * 0.008);

    vec3 Nf = normalize(N + (wGrad.x + scratchGrad.x) * T + (wGrad.y + scratchGrad.y) * B);
    vec3 Tf = normalize(T - dot(T, Nf) * Nf);
    vec3 Bf = normalize(cross(Nf, Tf));

    // Groove orientation gHat in card frame (matches holo_prism.frag prismElem).
    vec2 gc;
    if (pattern == 0) {
        float ang = grooveAngle * DEG;
        gc = vec2(cos(ang), sin(ang));
    } else {
        float rl = length(p);
        vec2 u = rl < 0.002 ? vec2(1.0, 0.0) : p / rl;
        gc = (pattern == 1 || rl < 0.002) ? u : vec2(-u.y, u.x);
    }
    vec3 gHat = normalize(gc.x * Tf + gc.y * Bf);
    vec3 tHat = normalize(cross(Nf, gHat));

    vec3 camPos = vec3(0.0, 0.0, 2.45);
    vec3 V = normalize(camPos - X);
    vec3 Vp = refractIn(V, Nf);

    float invD = 1.0 / max(pitchNm, 100.0);
    float fanQ = fanDeg * DEG * 1.45;
    float sigS = roughnessDeg * DEG * 1.4 + smudge * 0.022;
    float coatAlpha = clamp(0.035 + smudge * 0.12, 0.015, 0.45);

    // Two studio area lamps (strong overhead key + subtle cool rim) for crisp foil contrast.
    vec3 L1 = normalize(vec3(0.28, 1.05, 1.55) - X);
    vec3 L2 = normalize(vec3(-1.15, 0.55, 1.40) - X);

    vec3 L = vec3(0.0);
    L += evalLight(L1, 1.55, 0.036, V, Vp, Nf, gHat, tHat, invD, depthNm, fanQ, sigS, coatAlpha);
    L += evalLight(L2, 0.55, 0.065, V, Vp, Nf, gHat, tHat, invD, depthNm, fanQ, sigS, coatAlpha);

    // Deep dark metallic shadow + delicate violet/cyan dust glints in dark regions.
    float ndv = max(dot(Nf, V), 0.0);
    vec3 baseFoil = vec3(0.003, 0.0035, 0.007) * (0.3 + 0.7 * ndv);
    L += baseFoil + vec3(0.32, 0.18, 0.65) * (dustSparkle * 1.6 + smudge * 0.012);

    // Film-like ACES tonemap + sRGB encode + subtle analog film grain.
    vec3 holoSrgb = clamp(pow(acesToneMap(L), vec3(1.0 / 2.2)) + vec3(fineGrain), 0.0, 1.0);

    // Preserve input layer alpha; blend foil over/with input color via foilBlend.
    float srcLuma = dot(src.rgb, vec3(0.2126, 0.7152, 0.0722));
    vec3 tinted = mix(holoSrgb, holoSrgb * (0.35 + 0.95 * src.rgb), 1.0 - clamp(foilBlend, 0.0, 1.0));
    vec3 outRgb = mix(src.rgb, mix(tinted, holoSrgb, clamp(foilBlend, 0.0, 1.0) * (0.65 + 0.35 * (1.0 - srcLuma * 0.2))), clamp(foilBlend, 0.0, 1.0));
    gl_FragColor = vec4(outRgb, src.a);
}
