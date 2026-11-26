#!/usr/bin/env python3
"""Procedural Motolii generator for authentic filled Japanese packaging-back marks & MIT ISO/Tabler SVGs."""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
from pathlib import Path

SYMBOLS_DIR = Path(__file__).resolve().parent.parent / "symbols"


def _svg_y(y: float) -> float:
    """Convert Motolii stage +y-up coordinate into SVG path +y-down coordinate."""
    return -y


def _fmt(v: float) -> str:
    return f"{v:.4f}".rstrip("0").rstrip(".")


def _poly(pts: list[tuple[float, float]]) -> str:
    head = f"M {_fmt(pts[0][0])} {_fmt(pts[0][1])}"
    rest = " ".join(f"L {_fmt(px)} {_fmt(py)}" for px, py in pts[1:])
    return f"{head} {rest} Z"


def _rect_path(x: float, y: float, w: float, h: float) -> str:
    x0, x1 = x - w / 2.0, x + w / 2.0
    y0, y1 = _svg_y(y + h / 2.0), _svg_y(y - h / 2.0)
    return _poly([(x0, y0), (x1, y0), (x1, y1), (x0, y1)])


def kanji_box(x: float, y: float, s: float, char: str, color: str = "5e6470", name: str = "Kanji Box") -> list[dict]:
    """Crisp industrial square-framed single Kanji mark (e.g. [音], [鳥])."""
    return [
        {
            "kind": "shape", "file": "path",
            "props": {
                "name": f"{name} Frame", "path": _rect_path(x, y, s, s),
                "fill": "none", "stroke": color, "stroke_width": 1.6, "space": "2d",
            },
        },
        {
            "kind": "text", "file": "Arial Unicode",
            "props": {
                "name": f"{name} Char", "text": char, "fill": color, "space": "2d",
                "x": x, "y": y, "size": round(s * 0.64, 4), "align": "center",
            },
        },
    ]


def chamfer_pill(x: float, y: float, w: float, h: float, label: str, fill: str = "5e6470", text_fill: str = "f3f4f6", name: str = "Chamfer Pill") -> list[dict]:
    """Solid badge with right-slanted diagonal cut (e.g. [ S++ / or [ 1781 /)."""
    x0, x1 = x - w / 2.0, x + w / 2.0
    y0, y1 = _svg_y(y + h / 2.0), _svg_y(y - h / 2.0)
    slant = h * 0.42
    d = _poly([(x0, y0), (x1, y0), (x1 - slant, y1), (x0, y1)])
    return [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Fill", "path": d, "fill": fill, "stroke": "", "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Label", "text": label, "fill": text_fill, "space": "2d",
                "x": round(x - slant * 0.20, 4), "y": y, "size": round(h * 0.56, 4),
                "align": "center", "letter_spacing": 25,
            },
        },
    ]


def oval_badge(x: float, y: float, w: float, h: float, label: str, color: str = "5e6470", name: str = "Oval Badge") -> list[dict]:
    """Bold elliptical outline mark (e.g. ( !!! ) or ( Em ))."""
    rx, ry = w / 2.0, h / 2.0
    cy = _svg_y(y)
    kx, ky = rx * 0.5523, ry * 0.5523
    d = (
        f"M {_fmt(x)} {_fmt(cy - ry)} "
        f"C {_fmt(x + kx)} {_fmt(cy - ry)} {_fmt(x + rx)} {_fmt(cy - ky)} {_fmt(x + rx)} {_fmt(cy)} "
        f"C {_fmt(x + rx)} {_fmt(cy + ky)} {_fmt(x + kx)} {_fmt(cy + ry)} {_fmt(x)} {_fmt(cy + ry)} "
        f"C {_fmt(x - kx)} {_fmt(cy + ry)} {_fmt(x - rx)} {_fmt(cy + ky)} {_fmt(x - rx)} {_fmt(cy)} "
        f"C {_fmt(x - rx)} {_fmt(cy - ky)} {_fmt(x - kx)} {_fmt(cy - ry)} {_fmt(x)} {_fmt(cy - ry)} Z"
    )
    return [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Oval", "path": d, "fill": "none", "stroke": color, "stroke_width": 2.2, "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Text", "text": label, "fill": color, "space": "2d",
                "x": x, "y": y, "size": round(h * 0.50, 4), "align": "center", "letter_spacing": 25,
            },
        },
    ]


def pla_mark(x: float, y: float, s: float, code: str, color: str = "5e6470", name: str = "Pla Mark") -> list[dict]:
    """Authentic Japanese プラ-style THICK FILLED dual-ribbon rounded loop wrapping a short code."""
    cy = _svg_y(y)

    def _half(flip: float) -> str:
        # Local unit coords [-0.5..0.5], rotated 180 deg when flip=-1
        def P(lx: float, ly: float) -> str:
            return f"{_fmt(x + flip * lx * s)} {_fmt(cy + flip * ly * s)}"

        # Thick solid ribbon: top horizontal bar -> rounded TR corner -> right down-shaft -> chunky solid arrowhead!
        return (
            f"M {P(-0.34, -0.48)} "
            f"L {P(0.28, -0.48)} "
            f"Q {P(0.48, -0.48)} {P(0.48, -0.28)} "
            f"L {P(0.48, 0.14)} "
            f"L {P(0.58, 0.14)} "
            f"L {P(0.41, 0.36)} "
            f"L {P(0.24, 0.14)} "
            f"L {P(0.34, 0.14)} "
            f"L {P(0.34, -0.22)} "
            f"Q {P(0.34, -0.34)} {P(0.22, -0.34)} "
            f"L {P(-0.34, -0.34)} Z"
        )

    d = _half(1.0) + " " + _half(-1.0)
    return [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Ribbon", "path": d, "fill": color, "stroke": "", "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Code", "text": code, "fill": color, "space": "2d",
                "x": x, "y": y, "size": round(s * 0.31, 4), "align": "center", "letter_spacing": -25,
            },
        },
    ]


def recycle_tri_mark(x: float, y: float, s: float, code: str, sub: str = "", color: str = "5e6470", name: str = "Recycle Tri") -> list[dict]:
    """Authentic THICK FILLED 3-arrow industrial recycling triangle wrapping a code + sub-label."""
    cy = _svg_y(y)
    # Build one thick filled ribbon arrow along a side of an equilateral triangle, rotated 0/120/240 deg
    r = s * 0.54
    verts = [(math.sin(math.radians(a)) * r, -math.cos(math.radians(a)) * r) for a in (0, 120, 240)]
    t = s * 0.068  # half ribbon thickness (total width = 0.136*s, chunky industrial print weight!)
    ah_w = s * 0.135
    ah_l = s * 0.17
    parts = []
    for i in range(3):
        p0, p1 = verts[i], verts[(i + 1) % 3]
        vx, vy = p1[0] - p0[0], p1[1] - p0[1]
        ln = max(math.hypot(vx, vy), 1e-5)
        ux, uy = vx / ln, vy / ln
        # Outward normal for clockwise triangle in +y-down SVG coords
        nx, ny = uy, -ux
        # Start/end inset along edge for crisp corner separation
        sx, sy = p0[0] + ux * (ln * 0.14), p0[1] + uy * (ln * 0.14)
        tip_x, tip_y = p0[0] + ux * (ln * 0.85), p0[1] + uy * (ln * 0.85)
        base_x, base_y = tip_x - ux * ah_l, tip_y - uy * ah_l
        poly = [
            (x + sx + nx * t, cy + sy + ny * t),
            (x + base_x + nx * t, cy + base_y + ny * t),
            (x + base_x + nx * ah_w, cy + base_y + ny * ah_w),
            (x + tip_x, cy + tip_y),
            (x + base_x - nx * ah_w, cy + base_y - ny * ah_w),
            (x + base_x - nx * t, cy + base_y - ny * t),
            (x + sx - nx * t, cy + sy - ny * t),
        ]
        parts.append(_poly(poly))

    out = [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Ribbon", "path": " ".join(parts), "fill": color, "stroke": "", "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Code", "text": code, "fill": color, "space": "2d",
                "x": x, "y": round(y - s * 0.06, 4), "size": round(s * 0.27, 4), "align": "center", "letter_spacing": -15,
            },
        },
    ]
    if sub:
        out.append({
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Sub", "text": sub, "fill": color, "space": "2d",
                "x": x, "y": round(y - s * 0.56, 4), "size": round(s * 0.21, 4), "align": "center", "letter_spacing": 30,
            },
        })
    return out


def svg_symbol(symbol_name: str, x: float, y: float, size: float, color: str = "5e6470", cache_dir: Path | None = None, name: str | None = None) -> dict:
    """Load a bundled MIT ISO/Tabler SVG from symbols/, tint it to `color`, and return a Motolii image layer op."""
    src = SYMBOLS_DIR / f"{symbol_name}.svg"
    if not src.exists():
        raise FileNotFoundError(f"Unknown symbol '{symbol_name}' in {SYMBOLS_DIR}")
    svg = src.read_text(encoding="utf-8")
    hex_col = f"#{color.lstrip('#')}"
    svg = svg.replace('stroke="currentColor"', f'stroke="{hex_col}"').replace('stroke="#000"', f'stroke="{hex_col}"')
    # Slightly firm stroke weight on ISO 64x64 SVGs so they match 24x24 Tabler icons optically
    if symbol_name.startswith("iso-"):
        svg = re.sub(r'stroke-width="2"', 'stroke-width="3.6"', svg)
    else:
        svg = re.sub(r'stroke-width="2"', 'stroke-width="2.1"', svg)

    out_root = cache_dir or (Path.home() / "Library/Application Support/Motolii/programs/fx/_symbols")
    out_root.mkdir(parents=True, exist_ok=True)
    out_file = out_root / f"{symbol_name}_{color.lstrip('#')}.svg"
    out_file.write_text(svg, encoding="utf-8")
    return {
        "kind": "image",
        "file": str(out_file),
        "props": {
            "name": name or symbol_name,
            "space": "2d",
            "x": x, "y": y,
            "scale_x": size, "scale_y": size,
        },
    }


def boxed_stamp(x: float, y: float, w: float, top_text: str, box_text: str, color: str = "5e6470", name: str = "Boxed Stamp") -> list[dict]:
    """CD-style stacked spec stamp (e.g. STEREO over [26.10.25])."""
    h = 0.058
    return [
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Top", "text": top_text, "fill": color, "space": "2d",
                "x": x, "y": round(y + 0.052, 4), "size": 0.040, "align": "center", "letter_spacing": 55,
            },
        },
        {
            "kind": "shape", "file": "path",
            "props": {
                "name": f"{name} Box", "path": _rect_path(x, round(y - 0.015, 4), w, h),
                "fill": "none", "stroke": color, "stroke_width": 1.35, "space": "2d",
            },
        },
        {
            "kind": "text", "file": "SFNSMono",
            "props": {
                "name": f"{name} Val", "text": box_text, "fill": color, "space": "2d",
                "x": x, "y": round(y - 0.015, 4), "size": 0.036, "align": "center", "letter_spacing": 30,
            },
        },
    ]


def barcode_bars(x: float, y: float, w: float, h: float, seed_text: str, color: str = "5e6470", name: str = "Barcode") -> dict:
    """Deterministic Code128-style crisp variable-width barcode bars built as one native SVG path."""
    digest = hashlib.sha256(seed_text.encode("utf-8")).digest()
    widths = [1, 1, 1, 2]
    for b in digest[:14]:
        widths.append(1 + (b & 3))
        widths.append(1 + ((b >> 2) & 1))
    widths.extend([2, 1, 1, 1])
    u = w / sum(widths)
    cur = x
    y_top, y_bot = _svg_y(y + h / 2.0), _svg_y(y - h / 2.0)
    rects = []
    for idx, wu in enumerate(widths):
        bw = wu * u
        if idx % 2 == 0:
            rects.append(_poly([(cur, y_top), (cur + bw, y_top), (cur + bw, y_bot), (cur, y_bot)]))
        cur += bw
    return {
        "kind": "shape", "file": "path",
        "props": {"name": name, "path": " ".join(rects), "fill": color, "stroke": "", "space": "2d"},
    }


def spec_block(x: float, y: float, title: str, spec_line: str, manifest_lines: list[str], icon: str = "picto-disc", color: str = "5e6470", name: str = "Spec Block") -> list[dict]:
    """Neo-industrial media/specimen block using a real MIT SVG icon + Title™ + hairline + specs + manifest."""
    tx = round(x + 0.145, 4)
    rule_d = f"M {_fmt(x + 0.14)} {_fmt(_svg_y(y - 0.045))} L {_fmt(x + 0.90)} {_fmt(_svg_y(y - 0.045))}"
    return [
        svg_symbol(icon, round(x + 0.055, 4), round(y + 0.015, 4), 0.115, color=color, name=f"{name} Icon"),
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Rule", "path": rule_d, "fill": "none", "stroke": color, "stroke_width": 1.1, "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Unicode",
            "props": {
                "name": f"{name} Title", "text": title, "fill": color, "space": "2d",
                "x": tx, "y": round(y + 0.045, 4), "size": 0.062, "anchor_x": -1, "align": "left", "letter_spacing": 20,
            },
        },
        {
            "kind": "text", "file": "SFNSMono",
            "props": {
                "name": f"{name} Spec", "text": spec_line, "fill": color, "space": "2d",
                "x": tx, "y": round(y - 0.015, 4), "size": 0.036, "anchor_x": -1, "align": "left", "letter_spacing": 35,
            },
        },
        {
            "kind": "text", "file": "SFNSMono",
            "props": {
                "name": f"{name} Manifest", "text": "\n".join(manifest_lines), "fill": color, "space": "2d",
                "x": tx, "y": round(y - 0.115, 4), "size": 0.032, "anchor_x": -1, "align": "left",
                "letter_spacing": 30, "line_spacing": 1.45,
            },
        },
    ]


def main():
    ap = argparse.ArgumentParser(description="Generate authentic Motolii packaging-back marks & MIT SVG pictograms")
    ap.add_argument("--list-symbols", action="store_true", help="List bundled MIT SVG symbols")
    ap.add_argument("--demo-json", action="store_true", help="Print a sample Eudyptula minor packaging-back mark strip")
    args = ap.parse_args()
    if args.list_symbols:
        for p in sorted(SYMBOLS_DIR.glob("*.svg")):
            print(p.stem)
    elif args.demo_json:
        items = []
        items += chamfer_pill(-2.30, -1.27, 0.30, 0.105, "1781")
        items += kanji_box(-2.01, -1.27, 0.115, "鳥")
        items += oval_badge(-1.74, -1.27, 0.23, 0.105, "Em")
        items += pla_mark(-1.45, -1.27, 0.14, "488")
        items += recycle_tri_mark(-1.16, -1.255, 0.15, "33", "CM")
        items.append(svg_symbol("iso-wash-hand", -0.92, -1.27, 0.125))
        items.append(svg_symbol("iso-dry-tumble-do-not", -0.77, -1.27, 0.125))
        items.append(svg_symbol("picto-snowflake", -0.62, -1.27, 0.11))
        print(json.dumps(items, ensure_ascii=False, indent=2))
    else:
        ap.print_help()


if __name__ == "__main__":
    main()
