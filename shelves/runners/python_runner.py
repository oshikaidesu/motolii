#!/usr/bin/env python3
"""Persistent Motolii external worker runner for Python (.py) scripts.

Protocol v1 (newline-delimited JSON on stdin/stdout + mmap frame buffers):
  - describe : inspect script headers/PARAMS/functions -> return params & caps
  - render   : read optional in_color(+in_depth) from mmap, run render(ctx), write out_color(+out_depth)
  - analyze  : run one-shot analyze(ctx) and return JSON result / ops
  - reload   : reload the user script module and return updated describe payload
"""

import contextlib
import ctypes
import importlib.util
import inspect
import json
import mmap
import os
import re
import sys
import time
import traceback
import uuid

try:
    import numpy as _np
except Exception:
    _np = None


class _IOSurfaceBridge:
    """Zero-copy macOS IOSurface access using stdlib ctypes (zero pip deps)."""

    def __init__(self):
        self._ready = False
        self._cache = {}
        self._in_use = {}
        if sys.platform != "darwin":
            return
        try:
            ios = ctypes.CDLL(
                "/System/Library/Frameworks/IOSurface.framework/IOSurface"
            )
            cf = ctypes.CDLL(
                "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
            )
            ios.IOSurfaceLookup.argtypes = [ctypes.c_uint32]
            ios.IOSurfaceLookup.restype = ctypes.c_void_p
            ios.IOSurfaceLock.argtypes = [
                ctypes.c_void_p,
                ctypes.c_uint32,
                ctypes.POINTER(ctypes.c_uint32),
            ]
            ios.IOSurfaceLock.restype = ctypes.c_int
            ios.IOSurfaceUnlock.argtypes = [
                ctypes.c_void_p,
                ctypes.c_uint32,
                ctypes.POINTER(ctypes.c_uint32),
            ]
            ios.IOSurfaceUnlock.restype = ctypes.c_int
            ios.IOSurfaceGetBaseAddress.argtypes = [ctypes.c_void_p]
            ios.IOSurfaceGetBaseAddress.restype = ctypes.c_void_p
            ios.IOSurfaceGetBytesPerRow.argtypes = [ctypes.c_void_p]
            ios.IOSurfaceGetBytesPerRow.restype = ctypes.c_size_t
            ios.IOSurfaceGetAllocSize.argtypes = [ctypes.c_void_p]
            ios.IOSurfaceGetAllocSize.restype = ctypes.c_size_t
            ios.IOSurfaceGetWidth.argtypes = [ctypes.c_void_p]
            ios.IOSurfaceGetWidth.restype = ctypes.c_size_t
            ios.IOSurfaceGetHeight.argtypes = [ctypes.c_void_p]
            ios.IOSurfaceGetHeight.restype = ctypes.c_size_t
            cf.CFRelease.argtypes = [ctypes.c_void_p]
            cf.CFRelease.restype = None
            self._ios = ios
            self._cf = cf
            self._ready = True
        except Exception:
            self._ready = False

    def lookup(self, surf_id):
        if not self._ready or not surf_id:
            return None
        sid = int(surf_id)
        ref = self._cache.get(sid)
        if ref:
            self._cache[sid] = self._cache.pop(sid)
            return ref
        ref = self._ios.IOSurfaceLookup(ctypes.c_uint32(sid))
        if not ref:
            return None
        while len(self._cache) >= 8:
            victim = next((k for k in self._cache if self._in_use.get(k, 0) == 0), None)
            if victim is None:
                break
            old_ref = self._cache.pop(victim)
            self._cf.CFRelease(old_ref)
        self._cache[sid] = ref
        return ref

    def close(self):
        if self._ready:
            for ref in self._cache.values():
                try:
                    self._cf.CFRelease(ref)
                except Exception:
                    pass
        self._cache.clear()
        self._in_use.clear()

    @contextlib.contextmanager
    def lock(self, desc, readonly=False):
        if not desc or desc.get("kind") != "iosurface":
            raise RuntimeError("GPU surface lock requires a macOS IOSurface descriptor")
        sid = int(desc.get("id") or 0)
        ref = self.lookup(sid)
        if not ref:
            raise RuntimeError(f"IOSurfaceLookup failed for id={desc.get('id')}")
        self._in_use[sid] = self._in_use.get(sid, 0) + 1
        opts = 1 if readonly else 0  # kIOSurfaceLockReadOnly = 1
        locked = False
        raw_mv = None
        mv = None
        try:
            rc = self._ios.IOSurfaceLock(ref, opts, None)
            if rc != 0:
                raise RuntimeError(f"IOSurfaceLock failed: {rc}")
            locked = True
            base = self._ios.IOSurfaceGetBaseAddress(ref)
            alloc = int(self._ios.IOSurfaceGetAllocSize(ref))
            bpr = int(self._ios.IOSurfaceGetBytesPerRow(ref))
            w = int(self._ios.IOSurfaceGetWidth(ref))
            h = int(self._ios.IOSurfaceGetHeight(ref))
            raw = (ctypes.c_uint8 * alloc).from_address(base)
            raw_mv = memoryview(raw)
            mv = raw_mv.cast("B")
            np_view = None
            if _np is not None:
                np_view = _np.ndarray(
                    shape=(h, w, 4),
                    dtype=_np.uint8,
                    buffer=mv,
                    strides=(bpr, 4, 1),
                )
            yield _LockedSurface(mv, bpr, w, h, desc.get("format", "bgra8"), np_view)
        finally:
            if mv is not None:
                mv.release()
            if raw_mv is not None:
                raw_mv.release()
            if locked:
                self._ios.IOSurfaceUnlock(ref, opts, None)
            rem = self._in_use.get(sid, 1) - 1
            if rem <= 0:
                self._in_use.pop(sid, None)
            else:
                self._in_use[sid] = rem


class _D3D11SampleDesc(ctypes.Structure):
    _fields_ = [("Count", ctypes.c_uint), ("Quality", ctypes.c_uint)]


class _D3D11Texture2DDesc(ctypes.Structure):
    _fields_ = [
        ("Width", ctypes.c_uint),
        ("Height", ctypes.c_uint),
        ("MipLevels", ctypes.c_uint),
        ("ArraySize", ctypes.c_uint),
        ("Format", ctypes.c_uint),
        ("SampleDesc", _D3D11SampleDesc),
        ("Usage", ctypes.c_uint),
        ("BindFlags", ctypes.c_uint),
        ("CPUAccessFlags", ctypes.c_uint),
        ("MiscFlags", ctypes.c_uint),
    ]


class _D3D11MappedSubresource(ctypes.Structure):
    _fields_ = [
        ("pData", ctypes.c_void_p),
        ("RowPitch", ctypes.c_uint),
        ("DepthPitch", ctypes.c_uint),
    ]


class _D3D11QueryDesc(ctypes.Structure):
    _fields_ = [("Query", ctypes.c_uint), ("MiscFlags", ctypes.c_uint)]


def _com_method(obj, index, restype, *argtypes):
    vtbl = ctypes.cast(obj, ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
    return ctypes.WINFUNCTYPE(restype, ctypes.c_void_p, *argtypes)(vtbl[index])


def _com_release(obj):
    if obj:
        _com_method(obj, 2, ctypes.c_ulong)(obj)


def _com_iid(text):
    return ctypes.create_string_buffer(uuid.UUID(text).bytes_le, 16)


def _hr(hr):
    return f"0x{(hr & 0xFFFFFFFF):08x}"


class _DXGISurfaceBridge:
    """Windows DXGI shared-surface access through D3D11 staging textures."""

    def __init__(self):
        self._ready = False
        self._cache = {}
        self._in_use = {}
        self._device = None
        self._device1 = None
        self._context = None
        self._event = None
        if sys.platform != "win32":
            return
        try:
            d3d11 = ctypes.CDLL("d3d11.dll")
            d3d11.D3D11CreateDevice.argtypes = [
                ctypes.c_void_p,
                ctypes.c_int,
                ctypes.c_void_p,
                ctypes.c_uint,
                ctypes.c_void_p,
                ctypes.c_uint,
                ctypes.c_uint,
                ctypes.POINTER(ctypes.c_void_p),
                ctypes.POINTER(ctypes.c_uint),
                ctypes.POINTER(ctypes.c_void_p),
            ]
            d3d11.D3D11CreateDevice.restype = ctypes.c_long
            device = ctypes.c_void_p()
            context = ctypes.c_void_p()
            feature_level = ctypes.c_uint()
            hr = d3d11.D3D11CreateDevice(
                None, 1, None, 0, None, 0, 7,
                ctypes.byref(device), ctypes.byref(feature_level), ctypes.byref(context),
            )
            if hr < 0:
                return
            self._device = device
            self._context = context

            device1 = ctypes.c_void_p()
            device1_iid = _com_iid("a04bfb29-08ef-43d6-a49c-a9bdbdcbe686")
            qi = _com_method(
                self._device, 0, ctypes.c_long,
                ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p),
            )
            hr = qi(self._device, device1_iid, ctypes.byref(device1))
            if hr < 0 or not device1:
                self.close()
                return
            self._device1 = device1

            query = ctypes.c_void_p()
            query_desc = _D3D11QueryDesc(0, 0)  # D3D11_QUERY_EVENT
            create_query = _com_method(
                self._device, 24, ctypes.c_long,
                ctypes.POINTER(_D3D11QueryDesc), ctypes.POINTER(ctypes.c_void_p),
            )
            hr = create_query(self._device, ctypes.byref(query_desc), ctypes.byref(query))
            if hr < 0 or not query:
                self.close()
                return
            self._event = query

            self._create_texture = _com_method(
                self._device, 5, ctypes.c_long,
                ctypes.POINTER(_D3D11Texture2DDesc), ctypes.c_void_p,
                ctypes.POINTER(ctypes.c_void_p),
            )
            self._open_shared_by_name = _com_method(
                self._device1, 49, ctypes.c_long,
                ctypes.c_wchar_p, ctypes.c_uint, ctypes.c_void_p,
                ctypes.POINTER(ctypes.c_void_p),
            )
            # ID3D11DeviceContext inherits ID3D11DeviceChild; these are full vtable indexes.
            self._map = _com_method(
                self._context, 14, ctypes.c_long,
                ctypes.c_void_p, ctypes.c_uint, ctypes.c_uint, ctypes.c_uint,
                ctypes.POINTER(_D3D11MappedSubresource),
            )
            self._unmap = _com_method(self._context, 15, None, ctypes.c_void_p, ctypes.c_uint)
            self._end_query = _com_method(self._context, 28, None, ctypes.c_void_p)
            self._get_data = _com_method(
                self._context, 29, ctypes.c_long,
                ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint, ctypes.c_uint,
            )
            self._copy_resource = _com_method(
                self._context, 47, None, ctypes.c_void_p, ctypes.c_void_p,
            )
            self._flush = _com_method(self._context, 111, None)
            self._ready = True
        except Exception:
            self.close()

    def close(self):
        for entry in self._cache.values():
            _com_release(entry.get("staging"))
            _com_release(entry.get("shared"))
        self._cache.clear()
        self._in_use.clear()
        for obj in (self._event, self._context, self._device1, self._device):
            _com_release(obj)
        self._event = None
        self._context = None
        self._device1 = None
        self._device = None
        self._ready = False

    def _wait_gpu(self):
        self._end_query(self._context, self._event)
        self._flush(self._context)
        done = ctypes.c_uint(0)
        for _ in range(10000):
            hr = self._get_data(
                self._context, self._event, ctypes.byref(done), 4, 0,
            )
            if hr == 0 and done.value:
                return
            if hr < 0:
                raise RuntimeError(f"D3D11 event query failed: {_hr(hr)}")
            time.sleep(0.0002)
        raise RuntimeError("D3D11 event query timed out")

    def _release_entry(self, entry):
        _com_release(entry.get("staging"))
        _com_release(entry.get("shared"))

    def lookup(self, name):
        if not self._ready or not name:
            return None
        key = str(name)
        entry = self._cache.get(key)
        if entry:
            self._cache[key] = self._cache.pop(key)
            return entry

        shared = ctypes.c_void_p()
        texture_iid = _com_iid("6f15aaf2-d208-4e89-9ab4-489535d34f9c")
        hr = self._open_shared_by_name(
            self._device1, key, 0x10000000, texture_iid, ctypes.byref(shared),
        )
        if hr < 0 or not shared:
            return None

        desc = _D3D11Texture2DDesc()
        get_desc = _com_method(shared, 10, None, ctypes.POINTER(_D3D11Texture2DDesc))
        get_desc(shared, ctypes.byref(desc))
        staging = ctypes.c_void_p()
        staging_desc = _D3D11Texture2DDesc(
            desc.Width,
            desc.Height,
            1,
            1,
            desc.Format,
            _D3D11SampleDesc(1, 0),
            3,  # D3D11_USAGE_STAGING
            0,
            0x10000 | 0x20000,  # CPU write | read
            0,
        )
        hr = self._create_texture(
            self._device, ctypes.byref(staging_desc), None, ctypes.byref(staging),
        )
        if hr < 0 or not staging:
            _com_release(shared)
            raise RuntimeError(f"D3D11 staging texture creation failed: {_hr(hr)}")

        while len(self._cache) >= 8:
            victim = next((k for k in self._cache if self._in_use.get(k, 0) == 0), None)
            if victim is None:
                break
            oldest = self._cache.pop(victim)
            self._release_entry(oldest)
        entry = {
            "shared": shared,
            "staging": staging,
            "width": int(desc.Width),
            "height": int(desc.Height),
            "dxgi_format": int(desc.Format),
        }
        self._cache[key] = entry
        return entry

    @contextlib.contextmanager
    def lock(self, desc, readonly=False):
        if not desc or desc.get("kind") != "dxgi":
            raise RuntimeError("GPU surface lock requires a DXGI descriptor")
        name = desc.get("name")
        entry = self.lookup(name)
        if not entry:
            raise RuntimeError(f"OpenSharedResourceByName failed for {name}")
        key = str(name)
        self._in_use[key] = self._in_use.get(key, 0) + 1
        mapped_ok = False
        raw_mv = None
        mv = None
        try:
            if readonly:
                self._copy_resource(self._context, entry["staging"], entry["shared"])
                self._wait_gpu()
                map_type = 1  # D3D11_MAP_READ
            else:
                map_type = 2  # D3D11_MAP_WRITE

            mapped = _D3D11MappedSubresource()
            hr = self._map(
                self._context, entry["staging"], 0, map_type, 0, ctypes.byref(mapped),
            )
            if hr < 0 or not mapped.pData:
                raise RuntimeError(f"D3D11 staging texture map failed: {_hr(hr)}")
            mapped_ok = True

            width = entry["width"]
            height = entry["height"]
            bpr = int(mapped.RowPitch)
            raw = (ctypes.c_uint8 * (bpr * height)).from_address(mapped.pData)
            raw_mv = memoryview(raw)
            mv = raw_mv.cast("B")
            np_view = None
            if _np is not None:
                np_view = _np.ndarray(
                    shape=(height, width, 4),
                    dtype=_np.uint8,
                    buffer=mv,
                    strides=(bpr, 4, 1),
                )
            yield _LockedSurface(mv, bpr, width, height, desc.get("format", "bgra8"), np_view)
        finally:
            if mv is not None:
                mv.release()
            if raw_mv is not None:
                raw_mv.release()
            if mapped_ok:
                self._unmap(self._context, entry["staging"], 0)
                if not readonly:
                    self._copy_resource(self._context, entry["shared"], entry["staging"])
                    self._wait_gpu()
            rem = self._in_use.get(key, 1) - 1
            if rem <= 0:
                self._in_use.pop(key, None)
            else:
                self._in_use[key] = rem


def _make_surface_bridge():
    if sys.platform == "win32":
        return _DXGISurfaceBridge()
    return _IOSurfaceBridge()


class _LockedSurface:
    __slots__ = ("view", "bytes_per_row", "width", "height", "format", "np")

    def __init__(self, view, bpr, w, h, fmt, np_view):
        self.view = view
        self.bytes_per_row = bpr
        self.width = w
        self.height = h
        self.format = fmt
        self.np = np_view

_HEADER_TRACK = re.compile(
    r"^\s*#\s*--(track|check|color|select|text)@([A-Za-z0-9_]+)\s*:\s*(.+)$"
)


_proto_out = sys.stdout


def _send(obj):
    _proto_out.write(json.dumps(obj, separators=(",", ":")) + "\n")
    _proto_out.flush()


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
        "scene",
        "input",
        "output",
        "np_in",
        "np_out",
        "depth_in",
        "depth_out",
        "has_input",
        "wrote_depth",
        "gpu_in",
        "gpu_prev",
        "gpu_out",
        "feedback_reset",
        "used_gpu_out",
        "gpu_out_premultiplied",
        "external_gpu_out",
        "_surface",
    )

    def __init__(self, surface=None):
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
        self.scene = {"bodies": []}
        self.input = None
        self.output = None
        self.np_in = None
        self.np_out = None
        self.depth_in = None
        self.depth_out = None
        self.has_input = False
        self.wrote_depth = False
        self.gpu_in = None
        self.gpu_prev = None
        self.gpu_out = None
        self.feedback_reset = False
        self.used_gpu_out = False
        self.gpu_out_premultiplied = True
        self.external_gpu_out = None
        self._surface = surface

    @contextlib.contextmanager
    def lock_gpu_in(self):
        with self._surface.lock(self.gpu_in, readonly=True) as surf:
            yield surf

    @contextlib.contextmanager
    def lock_gpu_prev(self):
        with self._surface.lock(self.gpu_prev, readonly=True) as surf:
            yield surf

    @contextlib.contextmanager
    def lock_gpu_out(self, premultiplied=True):
        with self._surface.lock(self.gpu_out, readonly=False) as surf:
            yield surf
            self.used_gpu_out = True
            self.gpu_out_premultiplied = bool(premultiplied)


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
    needs_scene = bool(getattr(mod, "NEEDS_SCENE", False))
    needs_feedback = bool(getattr(mod, "NEEDS_FEEDBACK", False))
    feedback_window = max(0, int(round(float(getattr(mod, "FEEDBACK_WINDOW", 0) or 0))))
    supports_analyze = callable(getattr(mod, "analyze", None))
    supports_gpu_surface = sys.platform in ("darwin", "win32") and bool(
        getattr(mod, "GPU_SURFACE", getattr(mod, "SUPPORTS_GPU_SURFACE", False))
    )
    return {
        "ok": True,
        "title": mod_title,
        "params": params,
        "needsInput": needs_input,
        "needsDepth": needs_depth,
        "outputsDepth": outputs_depth,
        "needsCamera": needs_camera,
        "needsAudio": needs_audio,
        "needsScene": needs_scene,
        "needsFeedback": needs_feedback,
        "feedbackWindow": feedback_window,
        "supportsAnalyze": supports_analyze,
        "supportsGpuSurface": supports_gpu_surface,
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
    global _proto_out
    # Isolate JSON-lines replies on a dup'd fd so user print() or native library
    # writes to fd 1 route to stderr and cannot corrupt the IPC stream.
    try:
        sys.stdout.flush()
    except Exception:
        pass
    proto_fd = os.dup(1)
    os.dup2(2, 1)
    sys.stdout = sys.stderr
    _proto_out = os.fdopen(proto_fd, "w", buffering=1, encoding="utf-8")

    try:
        if len(sys.argv) < 2:
            _send({"ok": False, "error": "missing script path"})
            return 1
        script_path = sys.argv[1]
        shm = _ShmMap()
        surface = _make_surface_bridge()
        mod = None

        def ensure_mod():
            nonlocal mod
            if mod is None:
                mod = _load_module(script_path)
            return mod

        # Readiness banner so the host knows the runner process is up.
        _send(
            {
                "ok": True,
                "ready": True,
                "runner": "python",
                "numpy": _np is not None,
                "iosurface": sys.platform == "darwin" and surface._ready,
                "dxgi": sys.platform == "win32" and surface._ready,
            }
        )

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
                        shm_path = req.get("shmPath") or ""
                        shm_size = int(req.get("shmSize", 0))
                        in_off = int(req.get("inOffset", 0))
                        out_off = int(req.get("outOffset", 0))
                        depth_in_off = int(req.get("depthInOffset", -1))
                        depth_out_off = int(req.get("depthOutOffset", -1))
                        px_bytes = w * h * 4
                        depth_bytes = w * h * 4

                        ctx = RenderContext(surface=surface)
                        ctx.width = w
                        ctx.height = h
                        ctx.time = float(req.get("time", 0.0))
                        ctx.duration = float(req.get("duration", 0.0))
                        ctx.frame = int(req.get("frame", 0))
                        ctx.fps = float(req.get("fps", 60.0))
                        ctx.params = req.get("params") or {}
                        ctx.audio = req.get("audio") or {}
                        ctx.camera = req.get("camera") or {}
                        ctx.scene = req.get("scene") or {"bodies": []}
                        ctx.layers = req.get("layers") or ctx.scene.get("bodies") or []
                        ctx.has_input = bool(req.get("hasInput", False))
                        ctx.gpu_in = req.get("gpuIn")
                        ctx.gpu_prev = req.get("gpuPrev")
                        ctx.gpu_out = req.get("gpuOut")
                        ctx.feedback_reset = bool(req.get("feedbackReset", False))

                        in_mv = out_mv = d_in_mv = d_out_mv = None
                        if shm_path and shm_size > 0:
                            mm = shm.ensure(shm_path, shm_size)
                            if in_off + px_bytes <= shm_size:
                                in_mv = memoryview(mm)[in_off : in_off + px_bytes]
                            if out_off + px_bytes <= shm_size:
                                out_mv = memoryview(mm)[out_off : out_off + px_bytes]
                            if depth_in_off >= 0 and depth_in_off + depth_bytes <= shm_size:
                                d_in_mv = memoryview(mm)[
                                    depth_in_off : depth_in_off + depth_bytes
                                ].cast("f")
                            if depth_out_off >= 0 and depth_out_off + depth_bytes <= shm_size:
                                d_out_mv = memoryview(mm)[
                                    depth_out_off : depth_out_off + depth_bytes
                                ].cast("f")
                            ctx.input = in_mv
                            ctx.output = out_mv
                            ctx.depth_in = d_in_mv
                            ctx.depth_out = d_out_mv
                            if _np is not None:
                                if in_mv is not None:
                                    ctx.np_in = _np.frombuffer(in_mv, dtype=_np.uint8).reshape(
                                        (h, w, 4)
                                    )
                                if out_mv is not None:
                                    ctx.np_out = _np.frombuffer(out_mv, dtype=_np.uint8).reshape(
                                        (h, w, 4)
                                    )
                                if d_in_mv is not None:
                                    ctx.depth_in = _np.frombuffer(
                                        d_in_mv, dtype=_np.float32
                                    ).reshape((h, w))
                                if d_out_mv is not None:
                                    ctx.depth_out = _np.frombuffer(
                                        d_out_mv, dtype=_np.float32
                                    ).reshape((h, w))

                        try:
                            ret = fn(ctx)
                            if not ctx.used_gpu_out and ctx.external_gpu_out is None and out_mv is not None:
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
                            if in_mv is not None:
                                in_mv.release()
                            if out_mv is not None:
                                out_mv.release()

                        reply = {"ok": True, "hasDepth": bool(ctx.wrote_depth)}
                        if ctx.external_gpu_out is not None:
                            reply["gpuOut"] = ctx.external_gpu_out
                        elif ctx.used_gpu_out:
                            reply["usedGpuOut"] = True
                            reply["premultiplied"] = bool(ctx.gpu_out_premultiplied)
                        _send(reply)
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
            surface.close()
            shm.close()
    finally:
        try:
            _proto_out.flush()
            _proto_out.close()
        except Exception:
            pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
