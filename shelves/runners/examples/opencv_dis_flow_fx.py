"""Zero-copy Python OpenCV 4.11 DIS Optical Flow + Canny Neon Edge + Jolt Body Overlay.

Runs inside Motolii's `python_runner.py` over macOS IOSurface zero-copy shared memory
(`GPU_SURFACE = True`, `NEEDS_INPUT = True`, `NEEDS_SCENE = True`).
Requires OpenCV (`cv2`) + NumPy (e.g. `MOTOLII_PYTHON=.../anaconda3-.../bin/python3`).
"""
# --track@flow_gain:Flow Gain,0.2,4.0,1.6,0.05
# --track@edge_mix:Canny Edge Glow,0.0,2.0,0.85,0.05

import cv2
import numpy as np

TITLE = "OpenCV 4.11 DIS Optical Flow + Canny + Jolt Overlay"
NEEDS_INPUT = True
NEEDS_SCENE = True
GPU_SURFACE = True

_dis = cv2.DISOpticalFlow_create(cv2.DISOPTICAL_FLOW_PRESET_ULTRAFAST)
_prev_gray = None


def render(ctx):
    global _prev_gray
    w, h = ctx.width, ctx.height
    p = ctx.params or {}
    flow_gain = float(p.get("flow_gain", 1.6))
    edge_mix = float(p.get("edge_mix", 0.85))

    if ctx.gpu_in and ctx.gpu_out:
        with ctx.lock_gpu_in() as src_surf, ctx.lock_gpu_out() as dst_surf:
            bgra = src_surf.np  # (H, W, 4) zero-copy IOSurface BGRA view!
            out = _process_bgra(bgra, w, h, flow_gain, edge_mix, ctx.scene)
            dst_surf.np[:, :, :] = out
            return True
    return None


def _process_bgra(bgra, w, h, flow_gain, edge_mix, scene):
    global _prev_gray
    bgr = bgra[:, :, :3]
    # Compute dense DIS Optical Flow at 1/4 res for blazing 1080p60 real-time speed!
    sw, sh = max(64, w // 4), max(36, h // 4)
    small_gray = cv2.cvtColor(cv2.resize(bgr, (sw, sh), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2GRAY)

    flow_bgr = np.zeros((h, w, 3), dtype=np.uint8)
    if _prev_gray is not None and _prev_gray.shape == small_gray.shape:
        flow = _dis.calc(_prev_gray, small_gray, None)
        mag, ang = cv2.cartToPolar(flow[:, :, 0], flow[:, :, 1], angleInDegrees=True)
        hsv = np.zeros((sh, sw, 3), dtype=np.uint8)
        hsv[:, :, 0] = np.clip(ang * 0.5, 0, 179).astype(np.uint8)
        hsv[:, :, 1] = 240
        hsv[:, :, 2] = np.clip(mag * 28.0 * flow_gain, 0, 255).astype(np.uint8)
        flow_small = cv2.cvtColor(hsv, cv2.COLOR_HSV2BGR)
        flow_bgr = cv2.resize(flow_small, (w, h), interpolation=cv2.INTER_LINEAR)
    _prev_gray = small_gray

    # Crisp Canny neon edge glow on the live scene
    gray_half = cv2.cvtColor(cv2.resize(bgr, (w // 2, h // 2)), cv2.COLOR_BGR2GRAY)
    edges = cv2.Canny(gray_half, 60, 150)
    edges_full = cv2.resize(edges, (w, h), interpolation=cv2.INTER_LINEAR)
    edge_bgr = np.zeros_like(bgr)
    edge_bgr[:, :, 0] = edges_full  # B
    edge_bgr[:, :, 1] = (edges_full.astype(np.uint16) * 220 // 255).astype(np.uint8)  # G
    edge_bgr[:, :, 2] = (edges_full.astype(np.uint16) * 90 // 255).astype(np.uint8)   # R

    # Composite base + DIS dense optical flow veil + Canny neon edges
    comp = cv2.addWeighted(bgr, 0.78, flow_bgr, 0.58, 0)
    if edge_mix > 0.01:
        comp = cv2.addWeighted(comp, 1.0, edge_bgr, min(1.0, edge_mix * 0.55), 0)

    # Annotate live Jolt Physics bodies from `ctx.scene.bodies` directly in OpenCV!
    bodies = (scene or {}).get("bodies") or []
    half_y = 1.61
    half_x = half_y * (w / max(1, h))
    for b in bodies:
        if float(b.get("mass", -1)) <= 0:
            continue
        px = int((float(b.get("x", 0)) / (2.0 * half_x) + 0.5) * w)
        py = int((0.5 - float(b.get("y", 0)) / (2.0 * half_y)) * h)
        if 0 <= px < w and 0 <= py < h:
            vx = float(b.get("vx", 0))
            vy = float(b.get("vy", 0))
            cv2.circle(comp, (px, py), 10, (120, 255, 255), 2, cv2.LINE_AA)
            cv2.arrowedLine(
                comp,
                (px, py),
                (int(px + vx * 22), int(py - vy * 22)),
                (255, 120, 255),
                2,
                cv2.LINE_AA,
                tipLength=0.28,
            )

    out = np.empty((h, w, 4), dtype=np.uint8)
    out[:, :, :3] = comp
    out[:, :, 3] = 255
    return out
