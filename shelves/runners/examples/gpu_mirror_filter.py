# GPU Zero-Copy Wave Mirror: Reads gpuIn surface and writes gpuOut surface
# --track@amp:Amplitude,0,48,18,1
# --track@freq:Frequency,0.5,8,2.5,0.1

import math

TITLE = "GPU Zero-Copy Wave"
NEEDS_INPUT = True
GPU_SURFACE = True


def render(ctx):
    w, h = ctx.width, ctx.height
    amp = int(round(float(ctx.params.get("amp", 18.0))))
    freq = float(ctx.params.get("freq", 2.5))
    phase = ctx.time * 4.0
    row_bytes = w * 4

    if (
        ctx.gpu_in
        and ctx.gpu_out
        and ctx.gpu_in.get("kind") in ("iosurface", "dxgi")
        and ctx.gpu_out.get("kind") in ("iosurface", "dxgi")
    ):
        with ctx.lock_gpu_in() as inp, ctx.lock_gpu_out(premultiplied=True) as out:
            in_mv = inp.view
            out_mv = out.view
            in_bpr = inp.bytes_per_row
            out_bpr = out.bytes_per_row
            for y in range(h):
                shift = int(round(math.sin(y / max(1, h) * math.tau * freq + phase) * amp))
                src_off = y * in_bpr
                dst_off = y * out_bpr
                if shift == 0:
                    out_mv[dst_off : dst_off + row_bytes] = in_mv[src_off : src_off + row_bytes]
                elif shift > 0:
                    s = min(shift, w) * 4
                    out_mv[dst_off : dst_off + s] = bytes(in_mv[src_off : src_off + 4]) * (s // 4)
                    out_mv[dst_off + s : dst_off + row_bytes] = in_mv[
                        src_off : src_off + row_bytes - s
                    ]
                else:
                    s = min(-shift, w) * 4
                    out_mv[dst_off : dst_off + row_bytes - s] = in_mv[
                        src_off + s : src_off + row_bytes
                    ]
                    out_mv[dst_off + row_bytes - s : dst_off + row_bytes] = bytes(
                        in_mv[src_off + row_bytes - 4 : src_off + row_bytes]
                    ) * (s // 4)
        return

    # SHM fallback.
    if ctx.input is not None and ctx.output is not None:
        ctx.output[:] = ctx.input
