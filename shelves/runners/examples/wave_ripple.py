# Python Wave Ripple: Displaces the previous layer's RGBA image with a horizontal sine wave.
# --track@amount:Amount,0,120,24,0.5
# --track@freq:Frequency,0.5,24,6,0.1
# --track@speed:Speed,0,12,2.5,0.1

import math

NEEDS_INPUT = True


def render(ctx):
    w, h = ctx.width, ctx.height
    amount = float(ctx.params.get("amount", 24.0))
    freq = float(ctx.params.get("freq", 6.0))
    speed = float(ctx.params.get("speed", 2.5))
    t = ctx.time

    if ctx.np_in is not None and ctx.np_out is not None:
        import numpy as np

        y = np.linspace(0.0, 2.0 * math.pi * freq, h, dtype=np.float32)
        shifts = np.round(np.sin(y + t * speed) * amount).astype(np.int32)
        xs = np.arange(w, dtype=np.int32)[None, :]
        src_x = np.clip(xs - shifts[:, None], 0, w - 1)
        src_y = np.arange(h, dtype=np.int32)[:, None]
        ctx.np_out[:] = ctx.np_in[src_y, src_x]
        return

    row_bytes = w * 4
    src = ctx.input
    dst = ctx.output
    for row in range(h):
        dx = int(round(math.sin((row / max(1, h)) * 2.0 * math.pi * freq + t * speed) * amount))
        base = row * row_bytes
        if dx == 0:
            dst[base : base + row_bytes] = src[base : base + row_bytes]
        elif dx > 0:
            s = min(dx, w) * 4
            dst[base : base + s] = bytes(src[base : base + 4]) * (s // 4)
            dst[base + s : base + row_bytes] = src[base : base + row_bytes - s]
        else:
            s = min(-dx, w) * 4
            dst[base : base + row_bytes - s] = src[base + s : base + row_bytes]
            dst[base + row_bytes - s : base + row_bytes] = bytes(src[base + row_bytes - 4 : base + row_bytes]) * (s // 4)
