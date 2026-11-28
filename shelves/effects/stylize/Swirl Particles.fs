/*{
    "CATEGORIES": [
        "Stylize",
        "Particles"
    ],
    "CREDIT": "AMAGI (fand/vfx-js SwirlParticleEffect, MIT) — swirling particle fibers over extruded silhouette",
    "DESCRIPTION": "Luminous curl-noise particle fibers and firefly sparkles swirling over any text, logo, or shape silhouette with extruded 3D shading, bloom, and soft drop shadow.",
    "ISFVSN": "2",
    "PAD": "56",
    "INPUTS": [
        {
            "NAME": "inputImage",
            "TYPE": "image"
        },
        {
            "NAME": "palette",
            "LABEL": "Palette",
            "TYPE": "long",
            "VALUES": [0, 1, 2, 3, 4, 5],
            "LABELS": ["Nebula", "Ocean", "Ember", "Aurora", "Sakura", "Mono"],
            "DEFAULT": 0
        },
        {
            "NAME": "swirl",
            "LABEL": "Swirl Flow",
            "TYPE": "float",
            "DEFAULT": 1.15,
            "MIN": 0.0,
            "MAX": 3.0
        },
        {
            "NAME": "curlScale",
            "LABEL": "Curl Scale",
            "TYPE": "float",
            "DEFAULT": 5.5,
            "MIN": 1.5,
            "MAX": 14.0
        },
        {
            "NAME": "speed",
            "LABEL": "Flow Speed",
            "TYPE": "float",
            "DEFAULT": 1.0,
            "MIN": 0.0,
            "MAX": 4.0
        },
        {
            "NAME": "fiberDensity",
            "LABEL": "Fiber Density",
            "TYPE": "float",
            "DEFAULT": 1.0,
            "MIN": 0.3,
            "MAX": 2.5
        },
        {
            "NAME": "peel",
            "LABEL": "Edge Peel",
            "TYPE": "float",
            "DEFAULT": 0.45,
            "MIN": 0.0,
            "MAX": 1.0
        },
        {
            "NAME": "firefly",
            "LABEL": "Fireflies",
            "TYPE": "float",
            "DEFAULT": 0.85,
            "MIN": 0.0,
            "MAX": 2.0
        },
        {
            "NAME": "bloom",
            "LABEL": "Bloom",
            "TYPE": "float",
            "DEFAULT": 0.75,
            "MIN": 0.0,
            "MAX": 2.0
        },
        {
            "NAME": "shadowStrength",
            "LABEL": "Drop Shadow",
            "TYPE": "float",
            "DEFAULT": 0.42,
            "MIN": 0.0,
            "MAX": 1.0
        },
        {
            "NAME": "sourceColor",
            "LABEL": "Source Tint",
            "TYPE": "float",
            "DEFAULT": 0.0,
            "MIN": 0.0,
            "MAX": 1.0
        }
    ],
    "PASSES": [
        {
            "DESCRIPTION": "Pass 0: silhouette SDF, smooth normal, and soft drop shadow",
            "TARGET": "sdfBuf"
        },
        {
            "DESCRIPTION": "Pass 1: swirling extruded fibers, 3D lighting, and fireflies",
            "TARGET": "fiberBuf"
        },
        {
            "DESCRIPTION": "Pass 2: bloom and drop shadow composite"
        }
    ]
}*/

// Inspired by AMAGI's VFX-JS SwirlParticleEffect (MIT, github.com/fand/vfx-js).
const float PI = 3.14159265359;

float hash21(vec2 p) {
    p = fract(p * vec2(127.1, 311.7));
    p += dot(p, p + 34.53);
    return fract(p.x * p.y);
}

vec2 hash22(vec2 p) {
    vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.xx + p3.yz) * p3.zy);
}

float vnoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(
        mix(hash21(i), hash21(i + vec2(1.0, 0.0)), u.x),
        mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), u.x),
        u.y
    );
}

float fbm(vec2 p) {
    float v = 0.0;
    float a = 0.5;
    mat2 m = mat2(0.8, -0.6, 0.6, 0.8);
    for (int i = 0; i < 4; ++i) {
        v += a * vnoise(p);
        p = m * p * 2.04 + vec2(13.7, 29.3);
        a *= 0.5;
    }
    return v;
}

// Divergence-free 2D curl noise velocity field.
vec2 curlField(vec2 p, float t) {
    float e = 0.035;
    vec2 drift = vec2(t * 0.22, -t * 0.16);
    float n0 = fbm(p + drift);
    float nx = fbm(p + vec2(e, 0.0) + drift);
    float ny = fbm(p + vec2(0.0, e) + drift);
    return vec2(ny - n0, -(nx - n0)) / e;
}

// VFX-JS SWIRL_PARTICLE_PALETTES (exact 4-stop gradients: 0, 0.45, 0.80, 1.0).
vec3 evalPalette(int idx, float t) {
    vec3 c0, c1, c2, c3;
    if (idx == 1) { // ocean
        c0 = vec3(0.008, 0.102, 0.208);
        c1 = vec3(0.039, 0.380, 0.639);
        c2 = vec3(0.184, 0.776, 0.855);
        c3 = vec3(0.914, 0.988, 1.000);
    } else if (idx == 2) { // ember
        c0 = vec3(0.165, 0.024, 0.012);
        c1 = vec3(0.690, 0.149, 0.047);
        c2 = vec3(1.000, 0.604, 0.180);
        c3 = vec3(1.000, 0.953, 0.812);
    } else if (idx == 3) { // aurora
        c0 = vec3(0.012, 0.149, 0.165);
        c1 = vec3(0.051, 0.561, 0.447);
        c2 = vec3(0.361, 0.949, 0.690);
        c3 = vec3(0.894, 1.000, 0.984);
    } else if (idx == 4) { // sakura
        c0 = vec3(0.231, 0.051, 0.184);
        c1 = vec3(0.659, 0.208, 0.478);
        c2 = vec3(0.961, 0.639, 0.780);
        c3 = vec3(1.000, 0.949, 0.969);
    } else if (idx == 5) { // mono
        c0 = vec3(0.078, 0.082, 0.098);
        c1 = vec3(0.294, 0.310, 0.345);
        c2 = vec3(0.706, 0.722, 0.753);
        c3 = vec3(1.000, 1.000, 1.000);
    } else { // nebula (default)
        c0 = vec3(0.055, 0.082, 0.329);
        c1 = vec3(0.227, 0.314, 0.831);
        c2 = vec3(0.769, 0.471, 0.878);
        c3 = vec3(0.957, 0.902, 1.000);
    }
    t = clamp(t, 0.0, 1.0);
    if (t < 0.45) return mix(c0, c1, t / 0.45);
    if (t < 0.80) return mix(c1, c2, (t - 0.45) / 0.35);
    return mix(c2, c3, (t - 0.80) / 0.20);
}

float sampleMask(vec2 uv) {
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) return 0.0;
    return IMG_NORM_PIXEL(inputImage, uv).a;
}

// True curved streamline LIC: integrates curl+tangent flow along +/-8 steps
// so strands bend into real swirling hair/fiber bundles instead of straight lines.
vec2 advectFibers(vec2 p, vec2 tangent, float t, float freq, float phaseShift) {
    float acc = 0.0;
    float maxStrand = 0.0;
    float wSum = 0.0;
    float ds = 0.0048;

    vec2 fwd = p;
    vec2 bwd = p;
    for (int i = 0; i <= 8; ++i) {
        float fi = float(i);
        float w = exp(-0.048 * fi * fi);

        if (i == 0) {
            vec2 s0 = p * freq - tangent * (t * 2.2 + phaseShift);
            float n0 = pow(vnoise(s0), 2.6);
            acc += n0 * w;
            maxStrand = max(maxStrand, n0);
            wSum += w;
        } else {
            vec2 vf = normalize(tangent * swirl + curlField(fwd * curlScale, t) * 1.35 + vec2(1e-4, 0.0));
            fwd += vf * ds;
            float nf = pow(vnoise(fwd * freq - vf * (t * 2.2 + phaseShift)), 2.6);

            vec2 vb = normalize(tangent * swirl + curlField(bwd * curlScale, t) * 1.35 + vec2(1e-4, 0.0));
            bwd -= vb * ds;
            float nb = pow(vnoise(bwd * freq - vb * (t * 2.2 + phaseShift)), 2.6);

            acc += (nf + nb) * w;
            maxStrand = max(maxStrand, max(nf, nb));
            wSum += 2.0 * w;
        }
    }
    return vec2(acc / max(wSum, 1e-4), maxStrand);
}

void main() {
    vec2 uv = isf_FragNormCoord;
    vec2 texel = 1.0 / max(RENDERSIZE, vec2(1.0));
    float aspect = RENDERSIZE.x / max(RENDERSIZE.y, 1.0);

    // =========================================================================
    // PASS 0: Build smooth silhouette distance field, gradient, and soft shadow
    // =========================================================================
    if (PASSINDEX == 0) {
        float a0 = sampleMask(uv);
        float inside = step(0.35, a0);
        float minDist = 1.0;
        vec2 grad = vec2(0.0);

        for (int r = 1; r <= 5; ++r) {
            float rad = float(r) * float(r) * 1.65;
            for (int k = 0; k < 12; ++k) {
                float ang = (float(k) + 0.31 * float(r)) * (2.0 * PI / 12.0);
                vec2 dir = vec2(cos(ang), sin(ang));
                float s = sampleMask(uv + dir * rad * texel);
                float diff = step(0.35, s) - inside;
                if (abs(diff) > 0.5) {
                    minDist = min(minDist, rad / 42.0);
                }
                grad += dir * s / (1.0 + rad * 0.18);
            }
        }
        float signedD = (inside > 0.5) ? -minDist : minDist;
        vec2 gNorm = (length(grad) > 1e-4) ? normalize(grad) : vec2(0.0, 1.0);

        // Wide, soft studio drop shadow (bottom-right, 5 concentric Gaussian rings).
        vec2 shOffset = vec2(-26.0, 30.0) * texel;
        float sh = sampleMask(uv + shOffset) * 0.18;
        float shW = 0.18;
        for (int r = 1; r <= 4; ++r) {
            float rad = float(r) * 11.0;
            float w = exp(-0.14 * float(r) * float(r));
            for (int i = 0; i < 10; ++i) {
                float ang = (float(i) + 0.4 * float(r)) * (2.0 * PI / 10.0);
                sh += sampleMask(uv + shOffset + vec2(cos(ang), sin(ang)) * rad * texel) * w;
                shW += w;
            }
        }
        sh = sh / max(shW, 1.0);

        gl_FragColor = vec4(
            clamp(signedD * 0.5 + 0.5, 0.0, 1.0),
            gNorm.x * 0.5 + 0.5,
            gNorm.y * 0.5 + 0.5,
            clamp(sh, 0.0, 1.0)
        );
        return;
    }

    // =========================================================================
    // PASS 1: Swirling curved particle fibers + extruded 3D shading + fireflies
    // =========================================================================
    if (PASSINDEX == 1) {
        vec4 sdf = IMG_NORM_PIXEL(sdfBuf, uv);
        float signedD = (sdf.r - 0.5) * 2.0; // <0 inside, >0 outside
        vec2 inNorm = normalize((sdf.gb - 0.5) * 2.0 + vec2(1e-5, 0.0));
        vec2 tangent = vec2(-inNorm.y, inNorm.x);

        vec2 p = (uv - 0.5) * vec2(aspect, 1.0);
        float t = TIME * speed;

        // Early out far outside silhouette to keep WebGPU blazing fast.
        if (signedD > 0.55) {
            gl_FragColor = vec4(0.0);
            return;
        }

        // Combine silhouette-hugging tangent flow with divergence-free curl turbulence.
        vec2 cVel = curlField(p * curlScale, t);
        vec2 flow = tangent * swirl + cVel * 1.25;
        float flowMag = length(flow);
        vec2 flowDir = (flowMag > 1e-4) ? (flow / flowMag) : tangent;

        // Curved streamline fiber bundles at 3 scales (coarse locks + mid strands + fine wisps).
        float baseFreq = 92.0 * fiberDensity;
        vec2 fCoarse = advectFibers(p, tangent, t * 0.85, baseFreq * 0.55, 0.0);
        vec2 fMid    = advectFibers(p + cVel * 0.012, normalize(tangent + cVel * 0.45), t * 1.15, baseFreq * 1.15, 4.1);
        vec2 fFine   = advectFibers(p - cVel * 0.008, normalize(tangent - cVel * 0.25), t * 1.45, baseFreq * 2.10, 8.9);

        float strandEnergy = clamp(fCoarse.x * 0.42 + fMid.x * 0.52 + fFine.x * 0.46, 0.0, 1.0);
        float strandPeak = max(fMid.y, fFine.y);

        // Organic hairy / peeling silhouette boundary driven directly by the curved strands!
        float curlWarp = (fbm(p * (curlScale * 2.2) - flowDir * t * 0.4) - 0.35) * 0.28;
        float hairyEdge = (strandEnergy - 0.22) * (0.48 + 0.45 * peel) + curlWarp * (0.45 + 0.55 * peel);
        float effD = signedD - hairyEdge;

        // Dense woven interior, breaking cleanly into separated flying wisps at the rim.
        float coreMask = smoothstep(0.06, -0.14, effD);
        float wispMask = smoothstep(0.24, -0.02, signedD - hairyEdge * 1.35) *
                         smoothstep(0.20, 0.62, strandEnergy * 0.85 + strandPeak * 0.35);
        float finalAlpha = clamp(max(coreMask * smoothstep(0.04, 0.28, strandEnergy + 0.14), wispMask), 0.0, 1.0);
        if (finalAlpha <= 0.004) {
            gl_FragColor = vec4(0.0);
            return;
        }

        // 3D extruded normal: rounded pillow profile from SDF + deep ridge relief between fiber locks.
        float rimProfile = clamp(1.0 - max(-signedD, 0.0) * 2.4, 0.0, 1.0);
        float ridge = (fMid.x - fCoarse.x) * 1.45 + (fFine.x - 0.28) * 0.95;
        vec2 perp = vec2(-flowDir.y, flowDir.x);
        vec2 grad2 = -inNorm * (rimProfile * 0.88) + perp * (ridge * 0.85);
        vec3 N3 = normalize(vec3(grad2, sqrt(max(0.14, 1.0 - dot(grad2, grad2) * 0.72))));

        // High-contrast studio lighting so woven locks read like silky 3D strands.
        vec3 Lkey = normalize(vec3(-0.52, 0.75, 0.82));
        vec3 Lrim = normalize(vec3(0.70, -0.40, 0.48));
        vec3 V = vec3(0.0, 0.0, 1.0);
        vec3 H = normalize(Lkey + V);

        float diff = clamp(dot(N3, Lkey), 0.0, 1.0);
        float rimDiff = clamp(dot(N3, Lrim), 0.0, 1.0);
        float spec = pow(clamp(dot(N3, H), 0.0, 1.0), 18.0);
        float fresnel = pow(1.0 - clamp(N3.z, 0.0, 1.0), 2.0);

        // Deep shadowed crevices between fibers, luminous crests along fast-moving strands.
        float crevice = smoothstep(0.06, 0.58, strandEnergy);
        float palT = clamp(
            0.05 + crevice * 0.48 + diff * 0.34 + spec * 0.52 + clamp(flowMag * 0.12, 0.0, 0.25),
            0.0,
            1.0
        );
        vec3 col = evalPalette(palette, palT);

        vec4 src = IMG_NORM_PIXEL(inputImage, uv);
        if (sourceColor > 0.001 && src.a > 0.01) {
            col = mix(col, src.rgb * (0.35 + 1.15 * crevice), sourceColor);
        }

        float ao = mix(0.22, 1.12, crevice * 0.78 + smoothstep(-0.30, 0.08, signedD) * 0.22);
        vec3 lit = col * (0.26 + 0.86 * diff + 0.28 * rimDiff) * ao;
        lit += evalPalette(palette, 0.96) * (spec * 0.78 + fresnel * 0.32);

        // Fireflies: crisp HDR stardust dots riding the swirling strands.
        float ffAcc = 0.0;
        if (firefly > 0.001) {
            vec2 ffUv = (p - flowDir * t * 0.055) * 48.0;
            vec2 cell = floor(ffUv);
            vec2 loc = fract(ffUv);
            for (int dy = -1; dy <= 1; ++dy) {
                for (int dx = -1; dx <= 1; ++dx) {
                    vec2 cId = cell + vec2(float(dx), float(dy));
                    vec2 rnd = hash22(cId);
                    float gate = step(0.86 - clamp(firefly * 0.07, 0.0, 0.14), hash21(cId + vec2(41.2, 17.8)));
                    if (gate > 0.5) {
                        vec2 center = vec2(float(dx), float(dy)) + 0.2 + 0.6 * rnd;
                        float d = length(loc - center);
                        float twinkle = 0.35 + 0.65 * sin(t * (2.6 + 3.4 * rnd.x) + rnd.y * 6.2831);
                        ffAcc += exp(-d * d * 54.0) * twinkle;
                    }
                }
            }
            vec2 ffUv2 = (p + flowDir * t * 0.035) * 86.0;
            vec2 cell2 = floor(ffUv2);
            vec2 loc2 = fract(ffUv2);
            vec2 rnd2 = hash22(cell2 + vec2(9.1, 3.7));
            float gate2 = step(0.92, hash21(cell2 + vec2(77.0, 12.0)));
            float d2 = length(loc2 - (0.25 + 0.5 * rnd2));
            float tw2 = 0.4 + 0.6 * sin(t * 4.2 + rnd2.x * 6.2831);
            ffAcc += gate2 * exp(-d2 * d2 * 64.0) * tw2 * 0.9;
        }
        vec3 ffCol = mix(evalPalette(palette, 0.94), vec3(1.0), 0.78);
        lit += ffCol * (ffAcc * firefly * 2.4 * finalAlpha);

        gl_FragColor = vec4(lit * finalAlpha, finalAlpha);
        return;
    }

    // =========================================================================
    // PASS 2: Bloom over bright fireflies/crests + soft studio drop shadow
    // =========================================================================
    vec4 base = IMG_NORM_PIXEL(fiberBuf, uv);
    float shadow = IMG_NORM_PIXEL(sdfBuf, uv).a * shadowStrength;

    // Soft additive bloom around bright highlights & fireflies.
    vec3 bloomSum = vec3(0.0);
    if (bloom > 0.001) {
        float wTot = 0.0;
        for (int r = 1; r <= 3; ++r) {
            float rad = float(r) * 4.5;
            for (int k = 0; k < 8; ++k) {
                float ang = float(k) * (2.0 * PI / 8.0) + float(r) * 0.39;
                vec2 off = vec2(cos(ang), sin(ang)) * rad * texel;
                vec3 s = IMG_NORM_PIXEL(fiberBuf, uv + off).rgb;
                float luma = dot(s, vec3(0.2126, 0.7152, 0.0722));
                vec3 bright = max(s - vec3(0.55), vec3(0.0)) * smoothstep(0.45, 1.35, luma);
                float w = 1.0 / (1.0 + float(r) * 0.65);
                bloomSum += bright * w;
                wTot += w;
            }
        }
        bloomSum = (bloomSum / max(wTot, 1.0)) * (bloom * 1.35);
    }

    // Composite fibers + bloom over soft dark shadow (straight-alpha output).
    float bloomAlpha = clamp(max(bloomSum.r, max(bloomSum.g, bloomSum.b)) * 0.85, 0.0, 1.0);
    float fgAlpha = clamp(base.a + bloomAlpha * (1.0 - base.a), 0.0, 1.0);
    vec3 fgPremul = base.rgb + bloomSum;

    // Soft dark shadow behind the extruded swirl body.
    vec3 shColor = vec3(0.04, 0.05, 0.08);
    float outAlpha = fgAlpha + shadow * (1.0 - fgAlpha);
    vec3 outPremul = fgPremul + shColor * shadow * (1.0 - fgAlpha);
    vec3 outRgb = outAlpha > 1e-4 ? clamp(outPremul / outAlpha, 0.0, 1.0) : vec3(0.0);

    gl_FragColor = vec4(outRgb, clamp(outAlpha, 0.0, 1.0));
}
