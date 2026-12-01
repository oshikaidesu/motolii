# Python Plasma: Generates an animated RGBA plasma texture with zero GPU readback.
# --track@scale:Scale,0.5,12,3.5,0.1
# --track@speed:Speed,0,10,1.8,0.1
# --track@opacity:Opacity,0,1,1,0.01

import math

NEEDS_INPUT = False


def render(ctx):
    w, h = ctx.width, ctx.height
    scale = float(ctx.params.get("scale", 3.5))
    speed = float(ctx.params.get("speed", 1.8))
    alpha = int(max(0.0, min(1.0, float(ctx.params.get("opacity", 1.0)))) * 255.0)
    t = ctx.time * speed

    if ctx.np_out is not None:
        import numpy as np

        xs = np.linspace(-scale, scale, w, dtype=np.float32)[None, :]
        ys = np.linspace(-scale, scale, h, dtype=np.float32)[:, None]
        v = np.sin(xs + t) + np.sin(ys - t * 0.7) + np.sin((xs + ys) * 0.7 + t * 0.5)
        ctx.np_out[:, :, 0] = ((0.5 + 0.5 * np.sin(v)) * 255.0).astype(np.uint8)
        ctx.np_out[:, :, 1] = ((0.5 + 0.5 * np.sin(v + 2.094)) * 255.0).astype(np.uint8)
        ctx.np_out[:, :, 2] = ((0.5 + 0.5 * np.sin(v + 4.188)) * 255.0).astype(np.uint8)
        ctx.np_out[:, :, 3] = alpha
        return

    out = bytearray(w * h * 4)
    idx = 0
    for y in range(h):
        ny = ((y / max(1, h - 1)) * 2.0 - 1.0) * scale
        sy = math.sin(ny - t * 0.7)
        for x in range(w):
            nx = ((x / max(1, w - 1)) * 2.0 - 1.0) * scale
            v = math.sin(nx + t) + sy + math.sin((nx + ny) * 0.7 + t * 0.5)
            out[idx] = int((0.5 + 0.5 * math.sin(v)) * 255.0)
            out[idx + 1] = int((0.5 + 0.5 * math.sin(v + 2.094)) * 255.0)
            out[idx + 2] = int((0.5 + 0.5 * math.sin(v + 4.188)) * 255.0)
            out[idx + 3] = alpha
            idx += 4
    ctx.output[:] = out
