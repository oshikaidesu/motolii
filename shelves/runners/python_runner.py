#!/usr/bin/env python3
"""Persistent Motolii external worker runner for Python (.py) scripts.

Protocol v1 (newline-delimited JSON on stdin/stdout + mmap frame buffers):
  - describe : inspect script headers/PARAMS/functions -> return params & caps
  - render   : read optional in_color(+in_depth) from mmap, run render(ctx), write out_color(+out_depth)
  - analyze  : run one-shot analyze(ctx) and return JSON result / ops
  - reload   : reload the user script module and return updated describe payload
"""

import importlib.util
import inspect
import json
import mmap
import os
import re
import sys
import traceback

try:
    import numpy as _np
except Exception:
    _np = None

_HEADER_TRACK = re.compile(
    r"^\s*#\s*--(track|check|color|select|text)@([A-Za-z0-9_]+)\s*:\s*(.+)$"
)


def _send(obj):
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def _parse_headers(path):
    title = ""
    params = []
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            lines = [f.readline() for _ in range(80)]
    except OSError:
        return title, params

    for idx, raw in enumerate(lines):
        if not raw:
            break
        line = raw.rstrip("\r\n")
        if idx == 0 and line.startswith("# ") and ":" in line:
            title = line[2 : line.index(":")].strip()
        m = _HEADER_TRACK.match(line)
        if not m:
            continue
        kind, name, rest = m.group(1), m.group(2), m.group(3).strip()
        parts = [p.strip() for p in rest.split(",")]
        label = parts[0] if parts and parts[0] else name
        p = {"kind": kind, "name": name, "label": label}
        if kind == "track":
            p["min"] = float(parts[1]) if len(parts) > 1 and parts[1] else 0.0
            p["max"] = float(parts[2]) if len(parts) > 2 and parts[2] else 1.0
            p["default"] = float(parts[3]) if len(parts) > 3 and parts[3] else 0.0
            p["step"] = float(parts[4]) if len(parts) > 4 and parts[4] else 0.0
        elif kind == "check":
            d = parts[1].lower() if len(parts) > 1 else "0"
            p["default"] = 1.0 if d in ("1", "true", "yes", "on") else 0.0
        elif kind == "color":
            hexv = (parts[1] if len(parts) > 1 else "ffffff").lstrip("#")
            p["default"] = hexv if len(hexv) == 6 else "ffffff"
        elif kind == "select":
            choices = parts[1:] if len(parts) > 1 else []
            p["choices"] = choices
            p["default"] = 0.0
        elif kind == "text":
            p["default"] = parts[1] if len(parts) > 1 else ""
        params.append(p)
    return title, params


def _merge_module_params(mod, header_params):
    seen = {p["name"] for p in header_params}
    out = list(header_params)
    raw = getattr(mod, "PARAMS", None)
    if isinstance(raw, list):
        for item in raw:
            if isinstance(item, dict) and item.get("name") and item["name"] not in seen:
                out.append(item)
                seen.add(item["name"])
    elif isinstance(raw, dict):
        for name, spec in raw.items():
            if name in seen:
                continue
            if isinstance(spec, dict):
                entry = dict(spec)
                entry.setdefault("name", name)
                entry.setdefault("label", name)
                entry.setdefault("kind", "track")
                out.append(entry)
            elif isinstance(spec, (int, float)):
                out.append(
                    {
                        "kind": "track",
                        "name": name,
                        "label": name,
                        "min": 0.0,
                        "max": max(1.0, float(spec) * 2.0),
                        "default": float(spec),
                        "step": 0.0,
                    }
                )
            elif isinstance(spec, bool):
                out.append(
                    {
                        "kind": "check",
                        "name": name,
                        "label": name,
                        "default": 1.0 if spec else 0.0,
                    }
                )
            seen.add(name)
    return out


class _ShmMap:
    def __init__(self):
        self.path = ""
        self.size = 0
        self.file = None
        self.mm = None

    def ensure(self, path, size):
        if self.path == path and self.size == size and self.mm is not None:
            return self.mm
        self.close()
        self.file = open(path, "r+b")
        self.mm = mmap.mmap(self.file.fileno(), size)
        self.path = path
        self.size = size
        return self.mm

    def close(self):
        if self.mm is not None:
            try:
                self.mm.close()
            except Exception:
                pass
            self.mm = None
        if self.file is not None:
            try:
                self.file.close()
            except Exception:
                pass
            self.file = None
        self.path = ""
        self.size = 0


class RenderContext:
    __slots__ = (
        "width",
        "height",
        "time",
        "duration",
        "frame",
        "fps",
        "params",
        "audio",
        "camera",
        "layers",
        "input",
        "output",
        "np_in",
        "np_out",
        "depth_in",
        "depth_out",
        "has_input",
        "wrote_depth",
    )

    def __init__(self):
        self.width = 0
        self.height = 0
        self.time = 0.0
        self.duration = 0.0
        self.frame = 0
        self.fps = 60.0
        self.params = {}
        self.audio = {}
        self.camera = {}
        self.layers = []
        self.input = None
        self.output = None
        self.np_in = None
        self.np_out = None
        self.depth_in = None
        self.depth_out = None
        self.has_input = False
        self.wrote_depth = False


def _load_module(script_path):
    script_dir = os.path.dirname(os.path.abspath(script_path))
    if script_dir and script_dir not in sys.path:
        sys.path.insert(0, script_dir)
    spec = importlib.util.spec_from_file_location("motolii_user_script", script_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load Python script: {script_path}")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _describe_module(script_path, mod):
    title, header_params = _parse_headers(script_path)
    params = _merge_module_params(mod, header_params)
    mod_title = getattr(mod, "TITLE", "") or title
    needs_input = bool(getattr(mod, "NEEDS_INPUT", True))
    needs_depth = bool(getattr(mod, "NEEDS_DEPTH", False))
    outputs_depth = bool(getattr(mod, "OUTPUTS_DEPTH", False))
    needs_camera = bool(getattr(mod, "NEEDS_CAMERA", False))
    needs_audio = bool(getattr(mod, "NEEDS_AUDIO", False))
    supports_analyze = callable(getattr(mod, "analyze", None))
    return {
        "ok": True,
        "title": mod_title,
        "params": params,
        "needsInput": needs_input,
        "needsDepth": needs_depth,
        "outputsDepth": outputs_depth,
        "needsCamera": needs_camera,
        "needsAudio": needs_audio,
        "supportsAnalyze": supports_analyze,
    }


def _copy_returned_image(ret, out_mv, np_out, w, h):
    if ret is None:
        return
    if _np is not None and isinstance(ret, _np.ndarray):
        arr = ret
        if arr.dtype != _np.uint8:
            arr = _np.clip(arr, 0, 255).astype(_np.uint8)
        if arr.ndim == 3 and arr.shape[2] == 3:
            np_out[:, :, :3] = arr[:h, :w, :3]
            np_out[:, :, 3] = 255
        else:
            np_out[:] = arr[:h, :w, :4]
        return
    # Support PIL.Image.Image without importing Pillow unconditionally.
    if hasattr(ret, "convert") and hasattr(ret, "tobytes"):
        img = ret
        if getattr(img, "size", None) != (w, h):
            img = img.resize((w, h))
        if getattr(img, "mode", None) != "RGBA":
            img = img.convert("RGBA")
        out_mv[:] = img.tobytes()
        return
    if isinstance(ret, (bytes, bytearray, memoryview)):
        n = min(len(out_mv), len(ret))
        out_mv[:n] = ret[:n]


def main():
    if len(sys.argv) < 2:
        _send({"ok": False, "error": "missing script path"})
        return 1
    script_path = sys.argv[1]
    shm = _ShmMap()
    mod = None

    def ensure_mod():
        nonlocal mod
        if mod is None:
            mod = _load_module(script_path)
        return mod

    # Readiness banner so the host knows the runner process is up.
    _send({"ok": True, "ready": True, "runner": "python", "numpy": _np is not None})

    try:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            try:
                req = json.loads(line)
            except Exception as exc:
                _send({"ok": False, "error": f"invalid json: {exc}"})
                continue

            op = req.get("op", "")
            try:
                if op == "describe":
                    m = ensure_mod()
                    _send(_describe_module(script_path, m))
                elif op == "reload":
                    mod = _load_module(script_path)
                    _send(_describe_module(script_path, mod))
                elif op == "render":
                    m = ensure_mod()
                    fn = getattr(m, "render", None)
                    if not callable(fn):
                        _send({"ok": False, "error": "script defines no render(ctx)"})
                        continue
                    w = int(req["width"])
                    h = int(req["height"])
                    shm_path = req["shmPath"]
                    shm_size = int(req["shmSize"])
                    in_off = int(req.get("inOffset", 0))
                    out_off = int(req.get("outOffset", 0))
                    depth_in_off = int(req.get("depthInOffset", -1))
                    depth_out_off = int(req.get("depthOutOffset", -1))
                    px_bytes = w * h * 4
                    depth_bytes = w * h * 4

                    mm = shm.ensure(shm_path, shm_size)
                    ctx = RenderContext()
                    ctx.width = w
                    ctx.height = h
                    ctx.time = float(req.get("time", 0.0))
                    ctx.duration = float(req.get("duration", 0.0))
                    ctx.frame = int(req.get("frame", 0))
                    ctx.fps = float(req.get("fps", 60.0))
                    ctx.params = req.get("params") or {}
                    ctx.audio = req.get("audio") or {}
                    ctx.camera = req.get("camera") or {}
                    ctx.layers = req.get("layers") or []
                    ctx.has_input = bool(req.get("hasInput", False))

                    in_mv = memoryview(mm)[in_off : in_off + px_bytes]
                    out_mv = memoryview(mm)[out_off : out_off + px_bytes]
                    d_in_mv = (
                        memoryview(mm)[depth_in_off : depth_in_off + depth_bytes].cast("f")
                        if depth_in_off >= 0
                        else None
                    )
                    d_out_mv = (
                        memoryview(mm)[depth_out_off : depth_out_off + depth_bytes].cast("f")
                        if depth_out_off >= 0
                        else None
                    )
                    ctx.input = in_mv
                    ctx.output = out_mv
                    ctx.depth_in = d_in_mv
                    ctx.depth_out = d_out_mv
                    if _np is not None:
                        ctx.np_in = _np.frombuffer(in_mv, dtype=_np.uint8).reshape((h, w, 4))
                        ctx.np_out = _np.frombuffer(out_mv, dtype=_np.uint8).reshape((h, w, 4))
                        if d_in_mv is not None:
                            ctx.depth_in = _np.frombuffer(d_in_mv, dtype=_np.float32).reshape((h, w))
                        if d_out_mv is not None:
                            ctx.depth_out = _np.frombuffer(d_out_mv, dtype=_np.float32).reshape((h, w))

                    try:
                        ret = fn(ctx)
                        _copy_returned_image(ret, out_mv, ctx.np_out, w, h)
                    finally:
                        ctx.np_in = None
                        ctx.np_out = None
                        ctx.depth_in = None
                        ctx.depth_out = None
                        ctx.input = None
                        ctx.output = None
                        if d_in_mv is not None:
                            d_in_mv.release()
                        if d_out_mv is not None:
                            d_out_mv.release()
                        in_mv.release()
                        out_mv.release()

                    _send({"ok": True, "hasDepth": bool(ctx.wrote_depth)})
                elif op == "analyze":
                    m = ensure_mod()
                    fn = getattr(m, "analyze", None)
                    if not callable(fn):
                        _send({"ok": False, "error": "script defines no analyze(ctx)"})
                        continue
                    sig = inspect.signature(fn)
                    res = fn(req.get("payload") or {}) if len(sig.parameters) >= 1 else fn()
                    _send({"ok": True, "result": res})
                elif op == "quit":
                    _send({"ok": True})
                    break
                else:
                    _send({"ok": False, "error": f"unknown op: {op}"})
            except Exception as exc:
                tb = traceback.format_exc(limit=4)
                _send({"ok": False, "error": f"{exc}\n{tb}"})
    finally:
        shm.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
