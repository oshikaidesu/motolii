#!/usr/bin/env python3
"""Quantitative Design-Science visual telemetry meter for single frames or reference folders."""

import argparse
import colorsys
import json
import math
import statistics
import sys
from pathlib import Path
from PIL import Image


def hue_bucket(h_deg: float) -> str:
    if h_deg < 15 or h_deg >= 340:
        return "Red/Crimson"
    if h_deg < 42:
        return "Orange/Amber"
    if h_deg < 68:
        return "Yellow"
    if h_deg < 155:
        return "Lime/Green"
    if h_deg < 205:
        return "Cyan/Aqua"
    if h_deg < 255:
        return "Cobalt/Blue"
    if h_deg < 305:
        return "Violet/Purple"
    return "Magenta/Pink"


def analyze_image(path: Path) -> dict:
    im = Image.open(path).convert("RGB")
    ow, oh = im.size
    ar = ow / max(oh, 1)
    aw = 240
    ah = max(72, round(aw * oh / max(ow, 1)))
    small = im.resize((aw, ah), Image.Resampling.BILINEAR)
    px = list(small.getdata())

    lums = []
    border_lums = []
    neutral = muted = vivid = 0
    hue_counts = {}
    bx = max(2, int(aw * 0.07))
    by = max(2, int(ah * 0.07))

    for y in range(ah):
        row_off = y * aw
        is_by = y < by or y >= ah - by
        for x in range(aw):
            r, g, b = px[row_off + x]
            lum = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
            lums.append(lum)
            if is_by or x < bx or x >= aw - bx:
                border_lums.append(lum)
            h, s, v = colorsys.rgb_to_hsv(r / 255.0, g / 255.0, b / 255.0)
            if s < 0.16 or v < 0.12:
                neutral += 1
            elif s < 0.50:
                muted += 1
            else:
                vivid += 1
                if v >= 0.25:
                    hb = hue_bucket(h * 360.0)
                    hue_counts[hb] = hue_counts.get(hb, 0) + 1

    total = len(px)
    ground_lum = statistics.median(border_lums) * 100.0
    ground_pol = "light" if ground_lum >= 72 else ("mid" if ground_lum >= 35 else "dark")
    lums_sorted = sorted(lums)
    val_contrast = (lums_sorted[int(0.95 * total)] - lums_sorted[int(0.05 * total)]) * 100.0
    top_hue = max(hue_counts.items(), key=lambda kv: kv[1])[0] if hue_counts else "Achromatic"
    sig_hues = sorted([k for k, c in hue_counts.items() if c / total >= 0.015])

    ortho_e = diag_e = curve_e = total_e = 0.0
    wx = wy = wsum = 0.0
    quad = [0.0, 0.0, 0.0, 0.0]  # TL, TR, BL, BR
    grid_n = 8
    cell_e = [0.0] * (grid_n * grid_n)
    cell_cnt = [0] * (grid_n * grid_n)
    cell_lums = [[] for _ in range(grid_n * grid_n)]

    for y in range(1, ah - 1):
        gy_idx = min(grid_n - 1, (y * grid_n) // ah)
        r0, r1, r2 = (y - 1) * aw, y * aw, (y + 1) * aw
        for x in range(1, aw - 1):
            gx_idx = min(grid_n - 1, (x * grid_n) // aw)
            tl, tc, tr = lums[r0 + x - 1], lums[r0 + x], lums[r0 + x + 1]
            ml, mc, mr = lums[r1 + x - 1], lums[r1 + x], lums[r1 + x + 1]
            bl, bc, br = lums[r2 + x - 1], lums[r2 + x], lums[r2 + x + 1]
            gx = -tl + tr - 2 * ml + 2 * mr - bl + br
            gy = -tl - 2 * tc - tr + bl + 2 * bc + br
            mag = math.hypot(gx, gy)
            ci = gy_idx * grid_n + gx_idx
            cell_e[ci] += mag
            cell_cnt[ci] += 1
            cell_lums[ci].append(mc)
            if mag > 0.16:
                total_e += mag
                ang = abs(math.degrees(math.atan2(gy, gx))) % 180.0
                if ang <= 12 or ang >= 168 or (78 <= ang <= 102):
                    ortho_e += mag
                elif (18 <= ang <= 72) or (108 <= ang <= 162):
                    diag_e += mag
                else:
                    curve_e += mag
                nx, ny = x / aw, y / ah
                wx += nx * mag
                wy += ny * mag
                wsum += mag
                qi = (0 if ny < 0.5 else 2) + (0 if nx < 0.5 else 1)
                quad[qi] += mag

    cx = (wx / wsum) if wsum > 0 else 0.5
    cy = (wy / wsum) if wsum > 0 else 0.5
    asym = math.hypot(cx - 0.5, cy - 0.5)
    qsum = max(sum(quad), 1e-6)
    quad_pct = [round(q / qsum * 100, 1) for q in quad]

    block_means = [cell_e[i] / max(1, cell_cnt[i]) for i in range(grid_n * grid_n)]
    ma_cells = 0
    for i in range(grid_n * grid_n):
        ls = cell_lums[i]
        lspan = (max(ls) - min(ls)) if ls else 0.0
        if block_means[i] < 0.14 and lspan < 0.22:
            ma_cells += 1
    ma_pct = ma_cells / (grid_n * grid_n) * 100.0
    bm_sorted = sorted(block_means)
    p50 = bm_sorted[len(bm_sorted) // 2]
    p90 = bm_sorted[int(len(bm_sorted) * 0.90)]
    somitsu = p90 / max(p50, 0.02)

    return {
        "file": str(path),
        "size": [ow, oh],
        "aspect": round(ar, 2),
        "ground_lum": round(ground_lum, 1),
        "ground_polarity": ground_pol,
        "value_contrast": round(val_contrast, 1),
        "color_area_pct": {
            "neutral": round(neutral / total * 100, 1),
            "muted": round(muted / total * 100, 1),
            "vivid": round(vivid / total * 100, 1),
        },
        "top_accent_hue": top_hue,
        "vivid_hues": sig_hues,
        "edge_orientation_pct": {
            "orthogonal": round(ortho_e / max(total_e, 1e-6) * 100, 1),
            "diagonal": round(diag_e / max(total_e, 1e-6) * 100, 1),
            "other": round(curve_e / max(total_e, 1e-6) * 100, 1),
        },
        "ma_negative_space_pct": round(ma_pct, 1),
        "somitsu_ratio": round(somitsu, 2),
        "visual_centroid": [round(cx, 3), round(cy, 3)],
        "asymmetry_offset": round(asym, 3),
        "quadrant_energy_pct": {
            "TL": quad_pct[0],
            "TR": quad_pct[1],
            "BL": quad_pct[2],
            "BR": quad_pct[3],
        },
    }


def score_jp_ornament(m: dict) -> dict:
    """Score a frame (0-100) against the 74-pin empirical JP Ornament telemetry."""
    score = 100
    notes = []

    vc = m["value_contrast"]
    if vc < 50:
        score -= 20
        notes.append(f"Low Albers grayscale contrast ({vc} < 50): darken ink or brighten ground.")
    elif vc < 62:
        score -= 8
        notes.append(f"Moderate grayscale contrast ({vc}): stronger light/dark separation helps.")

    vivid = m["color_area_pct"]["vivid"]
    neutral = m["color_area_pct"]["neutral"]
    if vivid > 30:
        score -= 18
        notes.append(f"Vivid accent bloat ({vivid}% > 30%): restore ~70:15:15 Itten restraint.")
    elif vivid < 2.0 and m["top_accent_hue"] != "Achromatic":
        score -= 5
        notes.append(f"Very timid accent ({vivid}%): give the single accent clearer presence.")

    if len(m["vivid_hues"]) > 2:
        score -= 15
        notes.append(f"Too many vivid hue families ({m['vivid_hues']}): lock to 0-1 signature hue.")
    if any(h in ("Violet/Purple", "Magenta/Pink") for h in m["vivid_hues"]):
        score -= 6
        notes.append("AI-slop purple/magenta hue detected; verify it is genuinely hero-motivated.")

    if neutral < 45:
        score -= 12
        notes.append(f"Low neutral breathing ground ({neutral}% < 45%).")

    if m["somitsu_ratio"] < 2.0:
        score -= 15
        notes.append(f"Flat spatial density (疎密比 {m['somitsu_ratio']}x < 2.0x): tighten micro-clusters vs quiet Ma.")

    if m["ma_negative_space_pct"] < 15:
        score -= 12
        notes.append(f"Crowded canvas (Ma {m['ma_negative_space_pct']}% < 15%): subtract filler to open breathing room.")

    ortho = m["edge_orientation_pct"]["orthogonal"]
    diag = m["edge_orientation_pct"]["diagonal"]
    if ortho < 20 and diag < 20:
        score -= 10
        notes.append("Weak graphic structure: reinforce orthogonal grid hairlines or diagonal slash tension.")

    return {"target": "jp-ornament", "score": max(0, score), "diagnostics": notes}


def main():
    ap = argparse.ArgumentParser(description="Quantitative Design-Science visual meter")
    ap.add_argument("paths", nargs="+", help="Image file(s) or directory of images")
    ap.add_argument("--target", choices=["none", "jp-ornament"], default="jp-ornament")
    ap.add_argument("--json", action="store_true", help="Emit raw JSON")
    args = ap.parse_args()

    files = []
    for raw in args.paths:
        p = Path(raw)
        if p.is_dir():
            for ext in ("*.png", "*.jpg", "*.jpeg", "*.webp"):
                files.extend(sorted(p.glob(ext)))
        elif p.exists():
            files.append(p)

    if not files:
        print("No image files found.", file=sys.stderr)
        sys.exit(1)

    results = []
    for f in files:
        m = analyze_image(f)
        if args.target == "jp-ornament":
            m["evaluation"] = score_jp_ornament(m)
        results.append(m)

    if args.json:
        print(json.dumps(results if len(results) > 1 else results[0], ensure_ascii=False, indent=2))
        return

    for m in results:
        c = m["color_area_pct"]
        e = m["edge_orientation_pct"]
        print(f"=== {Path(m['file']).name} ({m['size'][0]}x{m['size'][1]}, ar={m['aspect']}) ===")
        print(f"  Ground: {m['ground_polarity']} (L={m['ground_lum']}/100) | Albers ΔL={m['value_contrast']}/100")
        print(f"  Itten Area: Neutral {c['neutral']}% : Muted {c['muted']}% : Vivid {c['vivid']}% | Accent: {m['top_accent_hue']} ({len(m['vivid_hues'])} hues)")
        print(f"  Edges: Ortho(0/90°) {e['orthogonal']}% vs Diag(18-72°) {e['diagonal']}% | Ma(余白): {m['ma_negative_space_pct']}% | 疎密比: {m['somitsu_ratio']}x")
        print(f"  Centroid: ({m['visual_centroid'][0]}, {m['visual_centroid'][1]}) asym={m['asymmetry_offset']} | Quads: {m['quadrant_energy_pct']}")
        if "evaluation" in m:
            ev = m["evaluation"]
            print(f"  Score ({ev['target']}): {ev['score']}/100")
            for note in ev["diagnostics"]:
                print(f"    - {note}")


if __name__ == "__main__":
    main()
