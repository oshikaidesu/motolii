// deep.glsl: a thing with depth (Scale Z): its picture pushed through a box, Alight Motion's Raster Extrude as AbsentMotion
// writes it (effects/am_rasterextrude.wgsl, Apache-2.0): from where a ray comes into the box to where it goes out, 64
// steps through the picture's coverage, the first over a half closed in on six times; on the box's front or back it
// is the picture, else a side, facing down the coverage's slope. A ray that only brushes it is its soft edge. A side's
// shading, light and shine are that effect's own defaults; its front is left as drawn, the same as at Z 0. Here the ray is the world camera's, in the box's own lengths
// (deep_vertex.glsl), and the point it meets is written as the depth (Filament's custom depth, GLSLTools.cpp), so a
// thing crosses others where it really is. The one who reads it says deepThere (how much of it is at a point of its
// picture), deepCells (how many points its picture has) and deepAwayAt (how many from its edge).
// A bevel is one section, how high it stands by how far in from its edge, as a font's height field: After Effects'
// Angular, Convex and Concave, Easy Typography's Ogee and Step; carried on past the middle of a stroke it is Chizzle's
// chisel. It cuts the box's front and back alike, each ray's test being only whether a point is still under the section.
highp vec2 deepUV(highp vec2 q) {   // (a point of the box's front to its picture: its corners as the sheet's, video_layer.h; v turned over as Filament turns a sheet's)
    vec2 o = mat2(materialParams.deepTurn.xy, materialParams.deepTurn.zw) * (q / materialParams.deep.xy) * 0.5 + 0.5;
    return vec2(o.x, 1.0 - o.y);
}
float deepCovered(highp vec2 q) { return all(lessThanEqual(abs(q), materialParams.deep.xy)) ? deepThere(deepUV(q)) : 0.0; }
float deepProfile(float t) {   // (how high it stands, 0 to 1, t of the way in)
    float way = materialParams.deepBevel.z;
    if (way < 1.5) return t;
    if (way < 2.5) return sqrt(max(t * (2.0 - t), 0.0));
    if (way < 3.5) return 1.0 - sqrt(max(1.0 - t * t, 0.0));
    if (way < 4.5) return t * t * (3.0 - 2.0 * t);
    vec4 ends = materialParams.deepSteps;
    if (ends.w > 0.5) {   // (a stair to each stroke, its riser two points wide, within its own)
        float riser = 4.0 * materialParams.deep.x / deepCells().x / materialParams.deepBevel.x, up = 0.0;
        for (int i = 0; i < int(ends.w); i++) up += clamp((t - ends[i]) / riser + 1.0, 0.0, 1.0);
        return up / ends.w;
    }
    float rise = t * 3.0;   // (three stairs; a quarter of each is its riser, or a stair's face is no wider than a line)
    return (min(floor(rise), 2.0) + clamp((fract(rise) - 0.75) * 4.0, 0.0, 1.0) * step(rise, 2.999) + step(2.999, rise)) / 3.0;
}
const vec2 kDeepRing8[8] = vec2[8](
    vec2(1.0, 0.0), vec2(0.70710678, 0.70710678), vec2(0.0, 1.0), vec2(-0.70710678, 0.70710678),
    vec2(-1.0, 0.0), vec2(-0.70710678, -0.70710678), vec2(0.0, -1.0), vec2(0.70710678, -0.70710678)
);
const vec2 kDeepRing12[12] = vec2[12](
    vec2(1.0, 0.0), vec2(0.86602540, 0.5), vec2(0.5, 0.86602540), vec2(0.0, 1.0),
    vec2(-0.5, 0.86602540), vec2(-0.86602540, 0.5), vec2(-1.0, 0.0), vec2(-0.86602540, -0.5),
    vec2(-0.5, -0.86602540), vec2(0.0, -1.0), vec2(0.5, -0.86602540), vec2(0.86602540, -0.5)
);
const vec3 kDeepLight = vec3(-0.45267873, -0.45267873, -0.76822128);   // normalize(vec3(cos(135 deg), -sin(135 deg), -1.2))
float deepAway(highp vec2 q) { return deepAwayAt(deepUV(q)) * 2.0 * materialParams.deep.x / deepCells().x; }
highp vec2 deepSlopeAt(highp vec2 q, highp float away, highp float px) {   // (which way is in: tight near thin spikes, wider inside a bevel to avoid slanted-edge stripes)
    highp float by = clamp(away * 0.75, px, 3.0 * px);
    return vec2(deepAwayAt(deepUV(q + vec2(by, 0.0))) - deepAwayAt(deepUV(q - vec2(by, 0.0))),
                deepAwayAt(deepUV(q + vec2(0.0, by))) - deepAwayAt(deepUV(q - vec2(0.0, by)))) * (px / (2.0 * by));
}
highp vec2 deepSlope(highp vec2 q) {
    highp float px = 2.0 * materialParams.deep.x / deepCells().x;
    return deepSlopeAt(q, deepAwayAt(deepUV(q)) * px, px);
}
// Step slightly inward for solid unpremultiplied side colour, without ever stepping across a thin spike into alpha 0.
highp vec2 deepColorUV(highp vec2 q, vec2 inward, highp vec2 px) {
    highp vec2 best = q;
    float bestA = deepCovered(q);
    highp vec2 q1 = q + inward * (px * 1.5);
    float a1 = deepCovered(q1);
    if (a1 >= 0.9) return deepUV(q1);
    if (a1 > bestA) best = q1, bestA = a1;
    highp vec2 q2 = q + inward * (px * 0.75);
    if (deepCovered(q2) > bestA) best = q2;
    return deepUV(best);
}
float deepIn(highp vec3 q) {   // (how much of it is at a point of its box)
    float a = deepCovered(q.xy);
    highp vec3 cut = materialParams.deepBevel.xyz;
    if (cut.z < 0.5 || a <= 0.0) return a;
    highp float under = materialParams.deep.z - abs(q.z);
    if (under >= cut.y) return a;
    highp float point = 2.0 * materialParams.deep.x / deepCells().x * cut.y / cut.x;   // (a point's width up its section: its edge as soft as a drawn one)
    return a * clamp(0.5 + (under - cut.y * (1.0 - deepProfile(clamp(deepAway(q.xy) / cut.x, 0.0, 1.0)))) / point, 0.0, 1.0);
}
// uv: the point of the picture seen here; k, shine: how it is shaded (AbsentMotion's: k times it, shine on top); edge:
// how much of it is there; part: which it is, After Effects' Front, Bevel, Side and Back, 0 to 3. Nothing seen here: not
// there at all, as a clear point of a sheet.
void deepMeet(inout highp vec2 uv, inout float k, inout float shine, inout float edge, inout int part) {
    highp vec3 h = materialParams.deep.xyz, at = variable_deepAt.xyz;
    if (materialParams.deep.w < 0.5) {   // (Z 0: its box shut, one sheet: as flat as any)
        if (at.z < 0.0) discard;
        return;
    }
    bool eyed = variable_deepEye.w > 0.5;
    highp vec3 rd = eyed ? at - variable_deepEye.xyz : -1000.0 * variable_deepEye.xyz, ro = at - rd;   // (t is 1 here)
    highp vec3 inv = sign(rd + 1e-7) / max(abs(rd), vec3(1e-6)), t1 = (-h - ro) * inv, t2 = (h - ro) * inv, lo = min(t1, t2), hi = max(t1, t2);
    highp float t0 = max(max(lo.x, lo.y), max(lo.z, 0.0)), tEnd = min(hi.x, min(hi.y, hi.z));
    if (t0 >= tEnd || abs(tEnd - 1.0) > abs(t0 - 1.0)) discard;   // (a ray meets the box twice: where it goes out is seen, an eye within it sees out too)
    highp vec2 cells = deepCells();
    highp vec2 px = 2.0 * h.xy / cells;
    highp float pxX = px.x;
    highp vec3 cut = materialParams.deepBevel.xyz;
    bool hasBevel = cut.z > 0.5;
    highp vec2 uv0 = deepUV((ro + rd * t0).xy), uv1 = deepUV((ro + rd * tEnd).xy);
    highp float spanTex = length((uv1 - uv0) * cells);
    // Step <= ~0.75 texel in xy so rays never skip over razor-thin spikes at tilted angles.
    int steps = clamp(int(ceil(spanTex * 1.35)), hasBevel ? 32 : 8, 768);
    highp float dt = (tEnd - t0) / float(steps), t = t0, tp = t0;
    highp vec2 dUv = (uv1 - uv0) / float(steps);
    float peak = 0.0;
    bool hit = false;
    if (hasBevel) {
        highp float invCutX = 1.0 / max(cut.x, 1e-6);
        highp float invPoint = cut.x / max(pxX * cut.y, 1e-6);
        highp float z0 = ro.z + rd.z * t0, dz = rd.z * dt;
        highp float texPerStep = spanTex / float(steps);
        highp float invTexPerStep = texPerStep > 1e-4 ? 1.0 / texPerStep : 0.0;
        int i = 0;
        int lastSkip = 1;
        for (int iter = 0; iter <= 768; iter++) {
            if (i > steps) break;
            highp vec2 curUv = uv0 + dUv * float(i);
            float a = deepThere(curUv);
            if (a <= 0.0) {
                if (i == steps) break;
                int skip = 1;
                if (invTexPerStep > 0.0) {
                    // Gaussian blur radius in edge texture is 6 texels and minimum JFA flood reach is 15 texels.
                    float dTex = -deepAwayAt(curUv);
                    if (dTex > 2000.0) skip = max(1, int(floor(12.0 * invTexPerStep)));
                    else if (dTex > 22.0) skip = max(1, int(floor(7.0 * invTexPerStep)));
                    else if (dTex > 14.0) skip = max(1, int(floor(3.5 * invTexPerStep)));
                }
                if (i + skip > steps) skip = steps - i;
                i += skip;
                lastSkip = skip;
                continue;
            }
            if (lastSkip > 1) {
                i = i - lastSkip + 1;
                lastSkip = 1;
                continue;
            }
            highp float under = h.z - abs(z0 + dz * float(i));
            if (under < cut.y) {
                highp float away = deepAwayAt(curUv) * pxX;
                a *= clamp(0.5 + (under - cut.y * (1.0 - deepProfile(clamp(away * invCutX, 0.0, 1.0)))) * invPoint, 0.0, 1.0);
            }
            t = t0 + dt * float(i);
            if (a > peak) peak = a, tp = t;
            if (a > 0.5) { hit = true; break; }
            if (i == steps) break;
            i += 1;
            lastSkip = 1;
        }
    } else {
        // Without bevel, coverage depends only on XY. Coarse stride 2 (~1.48 texels) stays inside bilinear support and refines i-1 on any non-zero hit.
        int stride = (steps > 32 && spanTex <= 568.0) ? 2 : 1;
        int i = 0;
        for (int iter = 0; iter <= 768; iter++) {
            if (i > steps) break;
            float a = deepThere(uv0 + dUv * float(i));
            if (stride > 1 && a > 0.0 && i > 0) {
                float aPrev = deepThere(uv0 + dUv * float(i - 1));
                highp float tPrev = t0 + dt * float(i - 1);
                if (aPrev > peak) peak = aPrev, tp = tPrev;
                if (aPrev > 0.5) { t = tPrev; hit = true; break; }
            }
            t = t0 + dt * float(i);
            if (a > peak) peak = a, tp = t;
            if (a > 0.5) { hit = true; break; }
            if (i == steps) break;
            i = min(i + (a > 0.0 ? 1 : stride), steps);
        }
    }
    if (!hit && peak < 0.02) discard;
    if (hit) {
        highp float low = max(t - dt, t0), high = t;
        for (int i = 0; i < 7; i++) {
            highp float mid = 0.5 * (low + high);
            if (deepIn(ro + rd * mid) > 0.5) high = mid; else low = mid;
        }
        t = high;
    } else {   // (only brushed: refine peak within [t0, tEnd] so grazing rays never step outside the box)
        highp float by = dt;
        for (int i = 0; i < 5; i++) {
            by *= 0.5;
            highp float tPrev = max(tp - by, t0), tNext = min(tp + by, tEnd);
            float a = deepIn(ro + rd * tPrev), b = deepIn(ro + rd * tNext);
            if (a > peak && a >= b) peak = a, tp = tPrev; else if (b > peak) peak = b, tp = tNext;
        }
        t = tp;
    }
    highp vec3 p = ro + rd * t;
#if defined(LIT)
    highp vec3 sideX = variable_copyOf.yzw, sideY = variable_deepUp.xyz, sideZ = normalize(cross(sideX, sideY)) * variable_deepUp.w;
#endif
    uv = deepUV(p.xy);
    edge = hit ? 1.0 : min(peak * 2.0, 1.0);
    highp vec4 eye = getWorldFromClipMatrix()[2];   // (deep_vertex.glsl)
    highp vec3 ahead = eyed ? vertex_worldPosition.xyz - eye.xyz / eye.w : -1000.0 * normalize(eye.xyz);
    shading_position = vertex_worldPosition.xyz + (t - 1.0) * ahead;
    highp vec4 clip = getClipFromWorldMatrix() * vec4(shading_position, 1.0);
    gl_FragDepth = clip.z / clip.w;
    highp float awayVal = hasBevel ? deepAwayAt(uv) * pxX : 0.0;
    highp float near = max(dt * abs(rd.z) * 0.25, 0.0005), along = hasBevel ? clamp(awayVal / cut.x, 0.0, 1.0) : 1.0;
    bool bevelled = hasBevel && along < 1.0 && h.z - abs(p.z) < cut.y + near;
    part = bevelled ? 1 : 2;
    if (abs(p.z) > h.z - near && !bevelled) {   // (its front and back: the picture as it is, as at Z 0)
        part = p.z < 0.0 ? 3 : 0;
#if defined(LIT)
        shading_geometricNormal = normalize(sideZ * sign(p.z));
#endif
        return;
    }
    vec3 n3;
    if (bevelled) {   // (a bevel faces out by how steep its section is here: its slope across, the way away from the edge)
        highp vec2 g = deepSlopeAt(p.xy, awayVal, pxX);
        float slope = (deepProfile(min(along + 0.02, 1.0)) - deepProfile(max(along - 0.02, 0.0))) / 0.04 * cut.y / cut.x * materialParams.deepBevel.w;   // (w: the box's lengths to the world's: it is the world's slope a lamp sees)
        n3 = normalize(vec3(-g * slope, sign(p.z)));
        if (dot(g, g) > 1e-4 && materialParams.deepSteps.w < 0.5) uv = deepColorUV(p.xy, normalize(g), px);   // (its colour from within its edge; a stroke's stair is its own colour, as drawn)
    } else {
        vec2 n;
        highp vec2 way = hasBevel ? deepSlopeAt(p.xy, awayVal, pxX) : vec2(0.0);
        if (hasBevel && dot(way, way) > 0.5) {
            // Smooth SDF gradient is already reliable away from razor-thin tips; skip the 20-tap coverage rings.
            n = -normalize(way);
        } else {
            // Local 1.25-texel gradient stays crisp on sharp spikes; 4-texel ring smooths slanted sides where wide and straight.
            highp vec2 e1 = 1.25 * px, e2 = 4.0 * px;
            vec2 g1 = vec2(0.0);
            for (int i = 0; i < 8; i++) {
                vec2 round = kDeepRing8[i];
                g1 += round * deepCovered(p.xy + round * e1);
            }
            vec2 g2 = vec2(0.0);
            for (int i = 0; i < 12; i++) {
                vec2 round = kDeepRing12[i];
                g2 += round * deepCovered(p.xy + round * e2);
            }
            vec2 fallback = abs(p.x / h.x) > abs(p.y / h.y) ? vec2(sign(p.x), 0.0) : vec2(0.0, sign(p.y));
            vec2 n1 = length(g1) > 1e-4 ? -normalize(g1) : fallback;
            vec2 n2 = length(g2) > 1e-3 ? -normalize(g2) : n1;
            float wideSmooth = smoothstep(2.0, 3.3, length(g2)) * smoothstep(0.85, 0.97, dot(n1, n2));
            n = normalize(mix(n1, n2, wideSmooth));
            if (hasBevel && length(g1) > 1e-4 && dot(way, way) > 1e-4) {
                vec2 ns = -normalize(way);
                n = normalize(mix(n, ns, smoothstep(0.75, 0.95, dot(n, ns))));
            }
        }
        uv = deepColorUV(p.xy, -n, px);
        n3 = vec3(n, 0.0);
    }
#if defined(LIT)
    shading_geometricNormal = normalize(sideX * n3.x + sideY * n3.y + sideZ * n3.z);   // (in the lamps' light: they shade it, the world's normal; flat.mat turns it to the sheet's)
    return;
#endif
    // (AbsentMotion's own axes: x right, y down, z away)
    vec3 seen = normalize(mat3(getViewFromWorldMatrix()) * (variable_copyOf.yzw * n3.x + variable_deepUp.xyz * n3.y + normalize(cross(variable_copyOf.yzw, variable_deepUp.xyz)) * variable_deepUp.w * n3.z)) * vec3(1.0, -1.0, -1.0);
    vec3 way = normalize(mat3(getViewFromWorldMatrix()) * ahead) * vec3(1.0, -1.0, -1.0);
    k = 0.4 + 0.6 * (0.3 + 0.85 * max(dot(seen, kDeepLight), 0.0));
    shine = 0.3 * pow(max(dot(seen, normalize(kDeepLight - way)), 0.0), 40.0);
}
