#!/usr/bin/env python3
"""Procedural Motolii native shape/text generator for Japanese packaging-back & media micro-graphics."""

import argparse
import hashlib
import json
import math


def _svg_y(y: float) -> float:
    """Convert Motolii stage +y-up coordinate into SVG path +y-down coordinate."""
    return -y


def _fmt(v: float) -> str:
    return f"{v:.4f}".rstrip("0").rstrip(".")


def _rect_path(x: float, y: float, w: float, h: float) -> str:
    """Closed rectangle SVG path (+y down) so ultra-small hollow boxes never clip top/bottom strokes."""
    x0, x1 = x - w / 2.0, x + w / 2.0
    y0, y1 = _svg_y(y + h / 2.0), _svg_y(y - h / 2.0)
    return f"M {_fmt(x0)} {_fmt(y0)} L {_fmt(x1)} {_fmt(y0)} L {_fmt(x1)} {_fmt(y1)} L {_fmt(x0)} {_fmt(y1)} Z"


def kanji_box(x: float, y: float, s: float, char: str, color: str = "686e7a", name: str = "Kanji Box") -> list[dict]:
    """Square-framed single Kanji mark (e.g. [音], [鳥])."""
    return [
        {
            "kind": "shape", "file": "path",
            "props": {
                "name": f"{name} Frame", "path": _rect_path(x, y, s, s),
                "fill": "none", "stroke": color, "stroke_width": 1.4, "space": "2d",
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


def chamfer_pill(x: float, y: float, w: float, h: float, label: str, fill: str = "686e7a", text_fill: str = "f3f4f6", name: str = "Chamfer Pill") -> list[dict]:
    """Solid badge with right-slanted diagonal cut (e.g. [ S++ / or [ 1781 /)."""
    x0, x1 = x - w / 2.0, x + w / 2.0
    y0, y1 = _svg_y(y + h / 2.0), _svg_y(y - h / 2.0)  # top, bottom in SVG (+y down)
    slant = h * 0.45
    d = f"M {_fmt(x0)} {_fmt(y0)} L {_fmt(x1)} {_fmt(y0)} L {_fmt(x1 - slant)} {_fmt(y1)} L {_fmt(x0)} {_fmt(y1)} Z"
    return [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Fill", "path": d, "fill": fill, "stroke": "", "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Label", "text": label, "fill": text_fill, "space": "2d",
                "x": round(x - slant * 0.22, 4), "y": y, "size": round(h * 0.56, 4),
                "align": "center", "letter_spacing": 20,
            },
        },
    ]


def oval_badge(x: float, y: float, w: float, h: float, label: str, color: str = "686e7a", name: str = "Oval Badge") -> list[dict]:
    """Elliptical outline mark (e.g. ( !!! ) or ( 488 ))."""
    rx, ry = w / 2.0, h / 2.0
    cy = _svg_y(y)
    # 4-segment cubic Bezier approximation of an ellipse (kappa = 0.5523)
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
            "props": {"name": f"{name} Oval", "path": d, "fill": "none", "stroke": color, "stroke_width": 1.35, "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Text", "text": label, "fill": color, "space": "2d",
                "x": x, "y": y, "size": round(h * 0.50, 4), "align": "center", "letter_spacing": 30,
            },
        },
    ]


def pla_mark(x: float, y: float, s: float, code: str, color: str = "686e7a", name: str = "Pla Mark") -> list[dict]:
    """Japanese プラ-style open rounded-square dual-arrow loop wrapping a short hero code."""
    r = s * 0.48
    cy = _svg_y(y)
    a = s * 0.14  # arrowhead size
    # Top-right bent arrow + bottom-left bent arrow forming an open packaging loop
    d = (
        f"M {_fmt(x - r * 0.72)} {_fmt(cy - r)} "
        f"L {_fmt(x + r * 0.65)} {_fmt(cy - r)} "
        f"Q {_fmt(x + r)} {_fmt(cy - r)} {_fmt(x + r)} {_fmt(cy - r * 0.62)} "
        f"L {_fmt(x + r)} {_fmt(cy + r * 0.42)} "
        f"M {_fmt(x + r - a)} {_fmt(cy + r * 0.42 - a * 1.1)} "
        f"L {_fmt(x + r)} {_fmt(cy + r * 0.52)} "
        f"L {_fmt(x + r + a)} {_fmt(cy + r * 0.42 - a * 1.1)} "
        f"M {_fmt(x + r * 0.72)} {_fmt(cy + r)} "
        f"L {_fmt(x - r * 0.65)} {_fmt(cy + r)} "
        f"Q {_fmt(x - r)} {_fmt(cy + r)} {_fmt(x - r)} {_fmt(cy + r * 0.62)} "
        f"L {_fmt(x - r)} {_fmt(cy - r * 0.42)} "
        f"M {_fmt(x - r - a)} {_fmt(cy - r * 0.42 + a * 1.1)} "
        f"L {_fmt(x - r)} {_fmt(cy - r * 0.52)} "
        f"L {_fmt(x - r + a)} {_fmt(cy - r * 0.42 + a * 1.1)}"
    )
    return [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Loop", "path": d, "fill": "none", "stroke": color, "stroke_width": 2.1, "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Code", "text": code, "fill": color, "space": "2d",
                "x": x, "y": y, "size": round(s * 0.34, 4), "align": "center", "letter_spacing": -20,
            },
        },
    ]


def recycle_tri_mark(x: float, y: float, s: float, code: str, sub: str = "", color: str = "686e7a", name: str = "Recycle Tri") -> list[dict]:
    """Triangular 3-arrow recycling loop wrapping a hero code + optional tiny sub-label."""
    cy = _svg_y(y)
    # 3 vertices of equilateral triangle centered at (x, cy)
    r = s * 0.56
    pts = [(x + r * math.sin(math.radians(a)), cy - r * math.cos(math.radians(a))) for a in (0, 120, 240)]
    segs = []
    for i in range(3):
        p0, p1 = pts[i], pts[(i + 1) % 3]
        # Inset start/end slightly to leave iconic recycling gaps at corners
        sx = p0[0] + (p1[0] - p0[0]) * 0.14
        sy = p0[1] + (p1[1] - p0[1]) * 0.14
        ex = p0[0] + (p1[0] - p0[0]) * 0.84
        ey = p0[1] + (p1[1] - p0[1]) * 0.84
        dx, dy = ex - sx, ey - sy
        ln = max(math.hypot(dx, dy), 1e-5)
        ux, uy = dx / ln, dy / ln
        nx, ny = -uy, ux
        ah = s * 0.13
        segs.append(f"M {_fmt(sx)} {_fmt(sy)} L {_fmt(ex)} {_fmt(ey)}")
        segs.append(
            f"M {_fmt(ex - ux * ah + nx * ah * 0.65)} {_fmt(ey - uy * ah + ny * ah * 0.65)} "
            f"L {_fmt(ex)} {_fmt(ey)} "
            f"L {_fmt(ex - ux * ah - nx * ah * 0.65)} {_fmt(ey - uy * ah - ny * ah * 0.65)}"
        )
    out = [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Loop", "path": " ".join(segs), "fill": "none", "stroke": color, "stroke_width": 1.95, "space": "2d"},
        },
        {
            "kind": "text", "file": "Arial Black",
            "props": {
                "name": f"{name} Code", "text": code, "fill": color, "space": "2d",
                "x": x, "y": round(y - s * 0.06, 4), "size": round(s * 0.28, 4), "align": "center", "letter_spacing": -15,
            },
        },
    ]
    if sub:
        out.append({
            "kind": "text", "file": "SFNSMono",
            "props": {
                "name": f"{name} Sub", "text": sub, "fill": color, "space": "2d",
                "x": x, "y": round(y - s * 0.56, 4), "size": round(s * 0.22, 4), "align": "center", "letter_spacing": 40,
            },
        })
    return out


def boxed_stamp(x: float, y: float, w: float, top_text: str, box_text: str, color: str = "686e7a", name: str = "Boxed Stamp") -> list[dict]:
    """CD-style stacked spec stamp (e.g. STEREO over [26.10.25])."""
    h = 0.056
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
                "fill": "none", "stroke": color, "stroke_width": 1.2, "space": "2d",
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


def barcode_bars(x: float, y: float, w: float, h: float, seed_text: str, color: str = "1c202a", name: str = "Barcode") -> dict:
    """Deterministic Code128-style crisp variable-width barcode bars built as one native SVG path."""
    digest = hashlib.sha256(seed_text.encode("utf-8")).digest()
    # Build alternating bar/space widths (guard bars at both ends)
    widths = [1, 1, 1, 2]
    for b in digest[:14]:
        widths.append(1 + (b & 3))
        widths.append(1 + ((b >> 2) & 1))
    widths.extend([2, 1, 1, 1])
    total_units = sum(widths)
    u = w / total_units
    cur = x
    y_top, y_bot = _svg_y(y + h / 2.0), _svg_y(y - h / 2.0)
    rects = []
    for idx, wu in enumerate(widths):
        bw = wu * u
        if idx % 2 == 0:
            rects.append(
                f"M {_fmt(cur)} {_fmt(y_top)} L {_fmt(cur + bw)} {_fmt(y_top)} "
                f"L {_fmt(cur + bw)} {_fmt(y_bot)} L {_fmt(cur)} {_fmt(y_bot)} Z"
            )
        cur += bw
    return {
        "kind": "shape", "file": "path",
        "props": {"name": name, "path": " ".join(rects), "fill": color, "stroke": "", "space": "2d"},
    }


def spec_block(x: float, y: float, title: str, spec_line: str, manifest_lines: list[str], color: str = "686e7a", name: str = "Spec Block") -> list[dict]:
    """Neo-industrial media/specimen block: disc icon + Title™ + underline + specs + manifest filenames."""
    cy = _svg_y(y + 0.02)
    r_out, r_in = 0.052, 0.014
    kx, ky = r_out * 0.5523, r_out * 0.5523
    ix = x + r_out
    disc_d = (
        f"M {_fmt(ix)} {_fmt(cy - r_out)} "
        f"C {_fmt(ix + kx)} {_fmt(cy - r_out)} {_fmt(ix + r_out)} {_fmt(cy - ky)} {_fmt(ix + r_out)} {_fmt(cy)} "
        f"C {_fmt(ix + r_out)} {_fmt(cy + ky)} {_fmt(ix + kx)} {_fmt(cy + r_out)} {_fmt(ix)} {_fmt(cy + r_out)} "
        f"C {_fmt(ix - kx)} {_fmt(cy + r_out)} {_fmt(ix - r_out)} {_fmt(cy + ky)} {_fmt(ix - r_out)} {_fmt(cy)} "
        f"C {_fmt(ix - r_out)} {_fmt(cy - ky)} {_fmt(ix - kx)} {_fmt(cy - r_out)} {_fmt(ix)} {_fmt(cy - r_out)} Z "
        f"M {_fmt(ix - r_in)} {_fmt(cy)} L {_fmt(ix + r_in)} {_fmt(cy)} "
        f"M {_fmt(ix)} {_fmt(cy - r_in)} L {_fmt(ix)} {_fmt(cy + r_in)} "
        f"M {_fmt(x + 0.14)} {_fmt(_svg_y(y - 0.045))} L {_fmt(x + 0.88)} {_fmt(_svg_y(y - 0.045))}"
    )
    tx = round(x + 0.145, 4)
    return [
        {
            "kind": "shape", "file": "path",
            "props": {"name": f"{name} Icon & Rule", "path": disc_d, "fill": "none", "stroke": color, "stroke_width": 1.0, "space": "2d"},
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
    ap = argparse.ArgumentParser(description="Generate Motolii native vernacular packaging-back marks JSON")
    ap.add_argument("--demo-json", action="store_true", help="Print a sample Eudyptula minor packaging-back mark strip")
    args = ap.parse_args()
    if args.demo_json:
        items = []
        items += kanji_box(-2.40, -1.26, 0.13, "鳥")
        items += pla_mark(-2.14, -1.26, 0.15, "488")
        items += recycle_tri_mark(-1.84, -1.24, 0.16, "33", "CM")
        items += chamfer_pill(-1.46, -1.26, 0.28, 0.11, "1781")
        items += oval_badge(-1.12, -1.26, 0.24, 0.11, "Em")
        items += boxed_stamp(-0.74, -1.26, 0.30, "SPECIMEN", "U+1F427")
        items.append(barcode_bars(1.62, -1.26, 0.84, 0.12, "EUDYPTULA-MINOR-U+1F427"))
        print(json.dumps(items, ensure_ascii=False, indent=2))
    else:
        ap.print_help()


if __name__ == "__main__":
    main()
