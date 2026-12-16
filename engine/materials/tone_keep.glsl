// Exact inverse of Filament's ColorGrading(PBRNeutralToneMapper) on linear sRGB
// (Filament converts sRGB -> Rec.2020 -> PBRNeutral -> Rec.2020 -> sRGB), so
// unlit 2D layers, point clouds, backdrops, and pre-graded offscreen layers keep
// exact sRGB colors while the stage runs PBR Neutral for 3D lit objects.
vec3 toneKeepLinear(vec3 y) {
    // Filament ColorSpaceUtils.h: sRGB_to_Rec2020 and Rec2020_to_sRGB (column-major).
    const mat3 sRGBTo2020 = mat3(
        0.6274039, 0.0690973, 0.0163914,
        0.3292830, 0.9195404, 0.0880133,
        0.0433131, 0.0113623, 0.8955953
    );
    const mat3 rec2020ToSRGB = mat3(
         1.6604910, -0.1245505, -0.0181508,
        -0.5876411,  1.1328999, -0.1005789,
        -0.0728499, -0.0083494,  1.1187297
    );
    vec3 c = max(sRGBTo2020 * max(y, vec3(0.0)), vec3(0.0));
    float np = max(c.r, max(c.g, c.b));
    if (np > 0.76) {
        float cl = min(np, 0.9975);
        float excess = max(np - 0.9975, 0.0);
        float peak = 0.52 + 0.0576 / (1.0 - cl);
        float g = 1.0 - 1.0 / (0.15 * (peak - cl) + 1.0);
        vec3 cScaled = max((c * (cl / np) - vec3(g * cl)) / max(1.0 - g, 1e-4), vec3(0.0));
        c = cScaled * ((peak + excess * 4.0) / cl);
    }
    float m = min(c.r, min(c.g, c.b));
    float off = m < 0.04 ? (0.4 * sqrt(m) - m) : 0.04;
    return max(rec2020ToSRGB * (c + vec3(off)), vec3(0.0));
}

vec3 undoToneKeepLinear(vec3 x) {
    const mat3 sRGBTo2020 = mat3(
        0.6274039, 0.0690973, 0.0163914,
        0.3292830, 0.9195404, 0.0880133,
        0.0433131, 0.0113623, 0.8955953
    );
    const mat3 rec2020ToSRGB = mat3(
         1.6604910, -0.1245505, -0.0181508,
        -0.5876411,  1.1328999, -0.1005789,
        -0.0728499, -0.0083494,  1.1187297
    );
    vec3 c = max(sRGBTo2020 * max(x, vec3(0.0)), vec3(0.0));
    float m = min(c.r, min(c.g, c.b));
    c = max(c - vec3(m < 0.08 ? (m - 6.25 * m * m) : 0.04), vec3(0.0));
    float peak = max(c.r, max(c.g, c.b));
    if (peak > 0.76) {
        float newPeak = 1.0 - 0.0576 / (peak - 0.52);
        c = mix(c * (newPeak / peak), vec3(newPeak), 1.0 - 1.0 / (0.15 * (peak - newPeak) + 1.0));
    }
    return max(rec2020ToSRGB * c, vec3(0.0));
}

// toneKeep encoding: 0 = ungraded view, 1 = tone-mapped view + unlit foreground,
// 2 = tone-mapped view + lit 3D foreground (pass through for normal blend; undo/reapply in wayLaid).
vec4 toneKeepPremul(vec4 premul, float on) {
    if (on < 0.5 || on > 1.5 || premul.a <= 1e-4) return premul;
    vec3 straight = premul.rgb / premul.a;
    return vec4(toneKeepLinear(straight) * premul.a, premul.a);
}
