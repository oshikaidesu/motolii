#!/usr/bin/env python3
"""Lightweight Motolii-RALF layout retriever: matches anonymous ornament skeletons to a hero frame with zero collision."""

import argparse
import json
import math
import statistics
import sys
from pathlib import Path
from PIL import Image

STAGE_W = 5.716
STAGE_H = 3.215
HALF_W = STAGE_W / 2.0
HALF_H = STAGE_H / 2.0


def stage_to_norm(x: float, y: float) -> tuple[float, float]:
    """Convert Motolii 16:9 stage coords (+x right, +y up) to normalized image coords (0..1, +y down)."""
    return (x + HALF_W) / STAGE_W, (HALF_H - y) / STAGE_H


def zone_to_norm_box(zone: list[float]) -> tuple[float, float, float, float]:
    """Convert [left, bottom, right, top] in Motolii stage coords to (x0, y0, x1, y1) in 0..1 (+y down)."""
    x0, y1 = stage_to_norm(zone[0], zone[1])
    x1, y0 = stage_to_norm(zone[2], zone[3])
    return (max(0.0, min(x0, x1)), max(0.0, min(y0, y1)), min(1.0, max(x0, x1)), min(1.0, max(y0, y1)))


def analyze_hero_stage(image_path: Path) -> dict:
    """Measure hero silhouette box, centroid, polarity, and facing/skew directly from a stage PNG."""
    im = Image.open(image_path).convert("RGB")
    aw, ah = 192, 108
    small = im.resize((aw, ah), Image.Resampling.BILINEAR)
    px = list(small.getdata())

    # Estimate uniform ground RGB from outer 5% border
    border = []
    for y in range(ah):
        for x in range(aw):
            if y < 5 or y >= ah - 5 or x < 9 or x >= aw - 9:
                border.append(px[y * aw + x])
    bg = tuple(int(statistics.median(c[i] for c in border)) for i in range(3))
    bg_lum = (0.2126 * bg[0] + 0.7152 * bg[1] + 0.0722 * bg[2]) / 255.0 * 100.0
    polarity = "light" if bg_lum >= 55 else "dark"

    # Foreground occupancy mask (pixels differing significantly from ground OR strong local edges)
    occ = [0] * (aw * ah)
    xs, ys = [], []
    for y in range(ah):
        off = y * aw
        for x in range(aw):
            r, g, b = px[off + x]
            dist = abs(r - bg[0]) + abs(g - bg[1]) + abs(b - bg[2])
            if dist > 28:
                occ[off + x] = 1
                xs.append(x / aw)
                ys.append(y / ah)

    if len(xs) < 20:
        return {
            "polarity": polarity, "ground_lum": round(bg_lum, 1),
            "hero_box": [0.32, 0.16, 0.68, 0.84], "cx": 0.5, "cy": 0.5,
            "w": 0.36, "h": 0.68, "aspect": "tall", "facing": "center",
            "occ": occ, "aw": aw, "ah": ah,
        }

    xs_s, ys_s = sorted(xs), sorted(ys)
    x0, x1 = xs_s[int(0.02 * len(xs_s))], xs_s[int(0.98 * len(xs_s))]
    y0, y1 = ys_s[int(0.02 * len(ys_s))], ys_s[int(0.98 * len(ys_s))]
    cx = statistics.mean(xs)
    cy = statistics.mean(ys)
    w = max(0.05, x1 - x0)
    h = max(0.05, y1 - y0)
    phys_ar = (w * STAGE_W) / max(h * STAGE_H, 1e-4)
    aspect = "wide" if phys_ar >= 1.32 else ("tall" if phys_ar <= 0.86 else "square")

    # Estimate upper-half horizontal skew to infer facing direction (e.g., beak/head leaning left or right)
    upper_x = [x for x, y in zip(xs, ys) if y < y0 + 0.35 * h]
    skew = (statistics.mean(upper_x) - cx) / max(w, 0.05) if upper_x else 0.0
    facing = "left" if skew < -0.04 else ("right" if skew > 0.04 else "center")

    return {
        "polarity": polarity, "ground_lum": round(bg_lum, 1),
        "hero_box": [round(x0, 3), round(y0, 3), round(x1, 3), round(y1, 3)],
        "cx": round(cx, 3), "cy": round(cy, 3),
        "w": round(w, 3), "h": round(h, 3),
        "aspect": aspect, "facing": facing,
        "occ": occ, "aw": aw, "ah": ah,
    }


def analyze_hero_rect(rect_str: str, polarity: str, facing: str) -> dict:
    """Build hero profile directly from Motolii layer rect 'left,bottom,right,top'."""
    vals = [float(v) for v in rect_str.split(",")]
    x0, y0, x1, y1 = zone_to_norm_box(vals)
    w, h = max(0.05, x1 - x0), max(0.05, y1 - y0)
    cx, cy = (x0 + x1) / 2.0, (y0 + y1) / 2.0
    phys_ar = (w * STAGE_W) / max(h * STAGE_H, 1e-4)
    aspect = "wide" if phys_ar >= 1.32 else ("tall" if phys_ar <= 0.86 else "square")
    aw, ah = 192, 108
    occ = [0] * (aw * ah)
    for y in range(int(y0 * ah), min(ah, int(y1 * ah))):
        for x in range(int(x0 * aw), min(aw, int(x1 * aw))):
            occ[y * aw + x] = 1
    return {
        "polarity": polarity, "ground_lum": 95.0 if polarity == "light" else 10.0,
        "hero_box": [round(x0, 3), round(y0, 3), round(x1, 3), round(y1, 3)],
        "cx": round(cx, 3), "cy": round(cy, 3),
        "w": round(w, 3), "h": round(h, 3),
        "aspect": aspect, "facing": facing,
        "occ": occ, "aw": aw, "ah": ah,
    }


def slot_collision_ratio(occ: list[int], aw: int, ah: int, zone: list[float]) -> float:
    x0, y0, x1, y1 = zone_to_norm_box(zone)
    ix0, ix1 = max(0, int(x0 * aw)), min(aw, max(int(x0 * aw) + 1, int(x1 * aw)))
    iy0, iy1 = max(0, int(y0 * ah)), min(ah, max(int(y0 * ah) + 1, int(y1 * ah)))
    hits = total = 0
    for y in range(iy0, iy1):
        off = y * aw
        for x in range(ix0, ix1):
            hits += occ[off + x]
            total += 1
    return hits / max(total, 1)


def score_layout(layout: dict, hero: dict, mood_filter: str) -> dict:
    score = 100.0
    hf = layout["hero_fit"]

    # 1. Polarity fit
    if layout["polarity"] != "any" and layout["polarity"] != hero["polarity"]:
        score -= 30.0

    # 2. Hero position & size fit
    pos_dist = math.hypot(hero["cx"] - hf["cx"], hero["cy"] - hf["cy"])
    score -= min(35.0, pos_dist * 95.0)
    size_dist = abs(hero["w"] - hf["w"]) + abs(hero["h"] - hf["h"])
    score -= min(18.0, size_dist * 22.0)

    # 3. Aspect & facing synergy
    if hf["aspect"] == hero["aspect"]:
        score += 5.0
    if hf["facing"] != "center" and hero["facing"] != "center":
        score += 6.0 if hf["facing"] == hero["facing"] else -6.0

    # 4. Mood bonus
    if mood_filter and mood_filter.lower() in [m.lower() for m in layout.get("mood", [])]:
        score += 8.0

    # 5. Hard foreground slot collision penalty (never cover the hero!)
    collisions = []
    max_col = 0.0
    for slot in layout.get("slots", []):
        col = slot_collision_ratio(hero["occ"], hero["aw"], hero["ah"], slot["zone"])
        max_col = max(max_col, col)
        if col > 0.03:
            collisions.append({"role": slot["role"], "overlap_pct": round(col * 100, 1)})
            score -= min(35.0, col * 140.0)

    return {
        "id": layout["id"],
        "title": layout["title"],
        "score": round(max(0.0, min(100.0, score)), 1),
        "max_slot_overlap_pct": round(max_col * 100, 1),
        "collisions": collisions,
        "layout": layout,
    }


def load_catalogs(extra_dirs: list[Path]) -> list[dict]:
    layouts = []
    bundled = Path(__file__).resolve().parent.parent / "layouts" / "catalog.json"
    if bundled.exists():
        layouts.extend(json.loads(bundled.read_text()).get("layouts", []))
    for d in extra_dirs:
        if not d.exists():
            continue
        for f in sorted(d.glob("*.json")):
            try:
                data = json.loads(f.read_text())
                if "layouts" in data:
                    layouts.extend(data["layouts"])
                elif "id" in data and "slots" in data:
                    layouts.append(data)
            except Exception:
                pass
    return layouts


def main():
    ap = argparse.ArgumentParser(description="Motolii-RALF anonymous layout skeleton retriever")
    ap.add_argument("stage_image", nargs="?", help="Path to stage.png or hero PNG")
    ap.add_argument("--hero-rect", help="Motolii hero rect 'left,bottom,right,top' (alternative to image)")
    ap.add_argument("--polarity", choices=["light", "dark"], default="light")
    ap.add_argument("--facing", choices=["left", "right", "center"], default="center")
    ap.add_argument("--mood", default="", help="Optional mood preference (editorial, museum, cinema, technical, dark)")
    ap.add_argument("--top", type=int, default=3)
    ap.add_argument("--user-dir", default=str(Path.home() / "Library/Application Support/Motolii/layouts"))
    ap.add_argument("--json", action="store_true", help="Output full matched skeletons as JSON")
    # Allow negative coordinates after --hero-rect without requiring '=' syntax.
    argv = []
    raw_argv = sys.argv[1:]
    i = 0
    while i < len(raw_argv):
        if raw_argv[i] == "--hero-rect" and i + 1 < len(raw_argv):
            argv.append(f"--hero-rect={raw_argv[i + 1]}")
            i += 2
        else:
            argv.append(raw_argv[i])
            i += 1
    args = ap.parse_args(argv)

    if args.stage_image:
        hero = analyze_hero_stage(Path(args.stage_image))
    elif args.hero_rect:
        hero = analyze_hero_rect(args.hero_rect, args.polarity, args.facing)
    else:
        print("Provide either stage_image or --hero-rect.", file=sys.stderr)
        sys.exit(1)

    layouts = load_catalogs([Path(args.user_dir)])
    ranked = sorted((score_layout(l, hero, args.mood) for l in layouts), key=lambda r: -r["score"])
    top = ranked[: args.top]

    hero_summary = {k: v for k, v in hero.items() if k not in ("occ", "aw", "ah")}
    if args.json:
        print(json.dumps({"hero": hero_summary, "matches": top}, ensure_ascii=False, indent=2))
        return

    print(f"Hero silhouette: cx={hero['cx']} cy={hero['cy']} w={hero['w']} h={hero['h']} aspect={hero['aspect']} facing={hero['facing']} polarity={hero['polarity']}")
    print(f"Evaluated {len(layouts)} skeletons (bundled + user BYO):")
    for i, m in enumerate(top, 1):
        col_txt = "0% overlap" if not m["collisions"] else f"overlaps={m['collisions']}"
        print(f"  {i}. [{m['score']:5.1f}] {m['id']} — {m['title']} ({col_txt})")


if __name__ == "__main__":
    main()
