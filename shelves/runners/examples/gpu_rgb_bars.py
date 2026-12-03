# GPU Zero-Copy Bars: Writes BGRA8 directly into Motolii's shared GPU surface
# --track@speed:Speed,0,5,1.2,0.05
# --track@glow:Glow,0,1,0.35,0.01

import math

TITLE = "GPU Zero-Copy Bars"
NEEDS_INPUT = False
GPU_SURFACE = True


def _build_scanline_bgra(w, phase, glow):
    row = bytearray(w * 4)
    third = max(1, w // 3)
    for x in range(w):
        if x < third:
            r, g, b = 245, 42, 32
        elif x < third * 2:
            r, g, b = 32, 225, 78
        else:
            r, g, b = 36, 120, 250
        band = int(glow * 70.0 * (0.5 + 0.5 * math.sin(x * 0.03 + phase)))
        o = x * 4
        row[o] = min(255, b + band)
        row[o + 1] = min(255, g + band)
        row[o + 2] = min(255, r + band)
        row[o + 3] = 255
    return bytes(row)


def render(ctx):
    w, h = ctx.width, ctx.height
    speed = float(ctx.params.get("speed", 1.2))
    glow = float(ctx.params.get("glow", 0.35))
    phase = ctx.time * speed * 4.0

    if ctx.gpu_out and ctx.gpu_out.get("kind") in ("iosurface", "dxgi"):
        with ctx.lock_gpu_out(premultiplied=True) as surf:
            bpr = surf.bytes_per_row
            row = _build_scanline_bgra(w, phase, glow)
            row_bytes = w * 4
            mv = surf.view
            for y in range(h):
                off = y * bpr
                mv[off : off + row_bytes] = row
        return

    # Graceful SHM fallback on non-IOSurface platforms (RGBA order).
    row_bgra = _build_scanline_bgra(w, phase, glow)
    row_rgba = bytearray(w * 4)
    for x in range(w):
        o = x * 4
        row_rgba[o] = row_bgra[o + 2]
        row_rgba[o + 1] = row_bgra[o + 1]
        row_rgba[o + 2] = row_bgra[o]
        row_rgba[o + 3] = 255
    line = bytes(row_rgba)
    row_bytes = w * 4
    for y in range(h):
        off = y * row_bytes
        ctx.output[off : off + row_bytes] = line
