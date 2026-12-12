#!/usr/bin/env python3
"""Persistent Motolii external worker runner for Blender (.blend, .blend.py).

Runs inside Blender (`blender --background --factory-startup --python blender_runner.py -- <file>`).
Speaks Motolii worker_fx multiplex protocol v1 (newline-delimited JSON on dup'd stdout + mmap RGBA/Depth).

Supports unmodified community Blender assets:
  1. .blend files: opens via bpy.ops.wm.open_mainfile(), auto-exposes Geometry Nodes
     modifier input sockets (Float/Int/Bool/Color) + numeric custom properties.
  2. Single-file Blender Add-ons (.blend.py with bl_info + register()): registers the
     addon, auto-exposes newly added Scene PropertyGroup fields, and invokes its
     create/generate Operator cleanly.
  3. Standalone bpy scripts or Motolii recipes (.blend.py with optional PARAMS + build()).
"""
import importlib.util
import json
import math
import mmap
import os
import re
import shutil
import sys
import tempfile
import traceback

# Isolate Motolii's JSON protocol pipe on fd 1 before importing bpy so Blender's
# C++ render progress logs never corrupt newline-delimited JSON responses.
_PROTO_FD = os.dup(1)
os.dup2(2, 1)
_PROTO_OUT = os.fdopen(_PROTO_FD, "w", encoding="utf-8", buffering=1)
sys.stdout = sys.stderr

import bpy
from mathutils import Euler, Matrix, Vector
import numpy as np

# Prevent macOS Dock from showing/bouncing a Blender icon for headless background workers.
if sys.platform == "darwin":
    try:
        import ctypes

        _objc = ctypes.cdll.LoadLibrary("/usr/lib/libobjc.A.dylib")
        ctypes.cdll.LoadLibrary("/System/Library/Frameworks/AppKit.framework/AppKit")
        _objc.objc_getClass.restype = ctypes.c_void_p
        _objc.objc_getClass.argtypes = [ctypes.c_char_p]
        _objc.sel_registerName.restype = ctypes.c_void_p
        _objc.sel_registerName.argtypes = [ctypes.c_char_p]
        _send_id = ctypes.CFUNCTYPE(ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p)(
            ("objc_msgSend", _objc)
        )
        _send_bool_long = ctypes.CFUNCTYPE(
            ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_long
        )(("objc_msgSend", _objc))
        _ns_app_cls = _objc.objc_getClass(b"NSApplication")
        if _ns_app_cls:
            _app = _send_id(_ns_app_cls, _objc.sel_registerName(b"sharedApplication"))
            if _app:
                # NSApplicationActivationPolicyProhibited = 2
                _send_bool_long(
                    _app, _objc.sel_registerName(b"setActivationPolicy:"), 2
                )
    except Exception:
        pass

# Guard against headless Blender crash when third-party add-ons invoke popup_menu().
if getattr(bpy.app, "background", False):
    try:
        bpy.types.WindowManager.popup_menu = lambda *a, **kw: None
    except Exception:
        pass


def _send(obj):
    _PROTO_OUT.write(json.dumps(obj, ensure_ascii=False) + "\n")
    _PROTO_OUT.flush()


class _ShmView:
    def __init__(self):
        self._path = ""
        self._size = 0
        self._fd = -1
        self._mm = None

    def ensure(self, path, size):
        if self._mm is not None and self._path == path and self._size == size:
            return self._mm
        self.close()
        fd = os.open(path, os.O_RDWR)
        mm = mmap.mmap(fd, size, access=mmap.ACCESS_WRITE)
        self._path = path
        self._size = size
        self._fd = fd
        self._mm = mm
        return mm

    def close(self):
        if self._mm is not None:
            try:
                self._mm.close()
            except Exception:
                pass
            self._mm = None
        if self._fd >= 0:
            try:
                os.close(self._fd)
            except Exception:
                pass
            self._fd = -1
        self._path = ""
        self._size = 0


def _sanitize_key(raw):
    s = re.sub(r"[^0-9A-Za-z_]+", "_", str(raw or "")).strip("_")
    return s or "param"


def _scene_bounds():
    """Returns (center: Vector, radius: float) enclosing all visible mesh/curve objects."""
    lo = Vector((1e9, 1e9, 1e9))
    hi = Vector((-1e9, -1e9, -1e9))
    found = False
    for obj in bpy.context.scene.objects:
        if obj.type not in ("MESH", "CURVE", "SURFACE", "FONT", "GPENCIL", "GREASEPENCIL"):
            continue
        if obj.hide_render:
            continue
        for corner in obj.bound_box:
            w = obj.matrix_world @ Vector(corner)
            lo.x = min(lo.x, w.x)
            lo.y = min(lo.y, w.y)
            lo.z = min(lo.z, w.z)
            hi.x = max(hi.x, w.x)
            hi.y = max(hi.y, w.y)
            hi.z = max(hi.z, w.z)
            found = True
    if not found:
        return Vector((0.0, 0.0, 0.0)), 2.5
    center = (lo + hi) * 0.5
    radius = max(0.25, (hi - lo).length * 0.5)
    return center, radius


def _ensure_camera_and_lights(scene):
    """Creates a clean fallback camera and studio 3-point lighting if the asset has none."""
    has_cam = scene.camera is not None
    if not has_cam:
        for obj in scene.objects:
            if obj.type == "CAMERA":
                scene.camera = obj
                has_cam = True
                break
    if not has_cam:
        cam_data = bpy.data.cameras.new("MotoliiAutoCam")
        cam_data.lens = 42.0
        cam_data.clip_start = 0.05
        cam_data.clip_end = 1000.0
        cam_obj = bpy.data.objects.new("MotoliiAutoCam", cam_data)
        scene.collection.objects.link(cam_obj)
        scene.camera = cam_obj

    has_light = any(o.type == "LIGHT" for o in scene.objects)
    has_world_emit = False
    if scene.world and scene.world.use_nodes and scene.world.node_tree:
        for n in scene.world.node_tree.nodes:
            if n.type == "BACKGROUND" and n.inputs["Strength"].default_value > 0.05:
                c = n.inputs["Color"].default_value
                if max(c[0], c[1], c[2]) > 0.05:
                    has_world_emit = True
                    break
    if not has_light and not has_world_emit:
        sun_data = bpy.data.lights.new("MotoliiKeySun", type="SUN")
        sun_data.energy = 3.2
        sun_obj = bpy.data.objects.new("MotoliiKeySun", sun_data)
        sun_obj.rotation_euler = Euler((math.radians(52), math.radians(12), math.radians(38)), "XYZ")
        scene.collection.objects.link(sun_obj)

        rim_data = bpy.data.lights.new("MotoliiRimSun", type="SUN")
        rim_data.energy = 1.1
        rim_data.color = (0.72, 0.85, 1.0)
        rim_obj = bpy.data.objects.new("MotoliiRimSun", rim_data)
        rim_obj.rotation_euler = Euler((math.radians(38), math.radians(-18), math.radians(-140)), "XYZ")
        scene.collection.objects.link(rim_obj)

    if scene.world is None:
        scene.world = bpy.data.worlds.new("MotoliiWorld")
    if not scene.world.use_nodes:
        scene.world.use_nodes = True
    bg = next((n for n in scene.world.node_tree.nodes if n.type == "BACKGROUND"), None)
    if bg and not has_world_emit:
        bg.inputs["Color"].default_value = (0.12, 0.14, 0.19, 1.0)
        bg.inputs["Strength"].default_value = 0.65

    return has_cam


def _position_auto_orbit_camera(cam_obj, scene, center, radius, orbit_deg, elev_deg, zoom):
    # Compute exact bounding-sphere framing for both landscape and portrait aspects.
    aspect = float(max(1, scene.render.resolution_x)) / float(max(1, scene.render.resolution_y))
    cam_obj.data.lens_unit = "MILLIMETERS"
    lens = max(12.0, float(cam_obj.data.lens or 38.0))
    sensor_w = float(cam_obj.data.sensor_width or 36.0)
    hfov = 2.0 * math.atan((sensor_w * 0.5) / lens)
    vfov = 2.0 * math.atan(math.tan(hfov * 0.5) / max(0.2, aspect))
    min_fov = max(0.15, min(hfov, vfov))
    dist = max(0.5, (radius / math.sin(min_fov * 0.5)) * 1.12 / max(0.2, zoom))
    az = math.radians(orbit_deg - 42.0)
    el = math.radians(max(-80.0, min(85.0, elev_deg)))
    cx = center.x + dist * math.cos(el) * math.cos(az)
    cy = center.y + dist * math.cos(el) * math.sin(az)
    cz = center.z + dist * math.sin(el)
    cam_obj.location = Vector((cx, cy, cz))
    direction = (center - cam_obj.location).normalized()
    cam_obj.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()
    cam_obj.data.clip_start = max(0.01, dist * 0.01)
    cam_obj.data.clip_end = max(200.0, dist * 20.0)


def _apply_motolii_camera(cam_obj, cam_dict):
    """Maps Motolii's Y-up 3D camera (4x4 view/proj or pos/target/fov) into Blender's Z-up space."""
    view = cam_dict.get("view")
    proj = cam_dict.get("proj")
    if isinstance(view, (list, tuple)) and len(view) == 16:
        # Column-major Y-up view matrix V = [R | t]; rows of R are right, up, back in world space.
        rx, ry, rz = float(view[0]), float(view[4]), float(view[8])
        ux, uy, uz = float(view[1]), float(view[5]), float(view[9])
        bx, by, bz = float(view[2]), float(view[6]), float(view[10])
        tx, ty, tz = float(view[12]), float(view[13]), float(view[14])
        px = -(rx * tx + ux * ty + bx * tz)
        py = -(ry * tx + uy * ty + by * tz)
        pz = -(rz * tx + uz * ty + bz * tz)
        # Convert Y-up (x, y, z) -> Blender Z-up (x, -z, y) (det = +1).
        cam_obj.matrix_world = Matrix((
            (rx, ux, bx, px),
            (-rz, -uz, -bz, -pz),
            (ry, uy, by, py),
            (0.0, 0.0, 0.0, 1.0),
        ))
    else:
        pos = cam_dict.get("position") or cam_dict.get("eye")
        tgt = cam_dict.get("target") or cam_dict.get("center")
        if isinstance(pos, (list, tuple)) and len(pos) >= 3:
            bpos = Vector((float(pos[0]), -float(pos[2]), float(pos[1])))
            cam_obj.location = bpos
            if isinstance(tgt, (list, tuple)) and len(tgt) >= 3:
                btgt = Vector((float(tgt[0]), -float(tgt[2]), float(tgt[1])))
                d = btgt - bpos
                if d.length > 1e-5:
                    cam_obj.rotation_euler = d.normalized().to_track_quat("-Z", "Y").to_euler()

    cam_obj.data.sensor_fit = "VERTICAL"
    cam_obj.data.lens_unit = "FOV"
    is_ortho = bool(cam_dict.get("orthographic"))
    if not is_ortho and isinstance(proj, (list, tuple)) and len(proj) == 16:
        is_ortho = abs(float(proj[11])) < 1e-6 and abs(float(proj[15]) - 1.0) < 1e-4
    if is_ortho:
        cam_obj.data.type = "ORTHO"
        ortho_h = cam_dict.get("orthoHeight")
        if not isinstance(ortho_h, (int, float)) or float(ortho_h) <= 0.0:
            if isinstance(proj, (list, tuple)) and len(proj) == 16 and abs(float(proj[5])) > 1e-6:
                ortho_h = 2.0 / abs(float(proj[5]))
            else:
                ortho_h = 2.0
        cam_obj.data.ortho_scale = max(0.01, float(ortho_h))
    else:
        cam_obj.data.type = "PERSP"
        if isinstance(proj, (list, tuple)) and len(proj) == 16 and abs(float(proj[5])) > 1e-5:
            vfov = 2.0 * math.atan(1.0 / abs(float(proj[5])))
            cam_obj.data.angle = max(math.radians(5.0), min(math.radians(170.0), vfov))
        else:
            fov = cam_dict.get("fov")
            if isinstance(fov, (int, float)) and 5.0 <= float(fov) <= 170.0:
                cam_obj.data.angle = math.radians(float(fov))

    shift = cam_dict.get("shift")
    if isinstance(shift, (list, tuple)) and len(shift) >= 2:
        # NDC shift in [-1, 1] maps to Blender sensor shift (fraction of sensor size).
        cam_obj.data.shift_x = float(shift[0]) * 0.5
        cam_obj.data.shift_y = float(shift[1]) * 0.5
    elif isinstance(proj, (list, tuple)) and len(proj) == 16:
        sx = -float(proj[12] if is_ortho else proj[8]) * 0.5
        sy = -float(proj[13] if is_ortho else proj[9]) * 0.5
        cam_obj.data.shift_x = sx
        cam_obj.data.shift_y = sy
    else:
        cam_obj.data.shift_x = 0.0
        cam_obj.data.shift_y = 0.0

    near = cam_dict.get("near")
    far = cam_dict.get("far")
    if isinstance(near, (int, float)) and float(near) > 0.0:
        cam_obj.data.clip_start = max(0.005, float(near))
    if isinstance(far, (int, float)) and float(far) > 1.0:
        cam_obj.data.clip_end = max(100.0, float(far))


def _discover_geonodes_params(scene):
    """Extracts Geometry Nodes modifier inputs from every object in the scene."""
    params = []
    bindings = []
    used = set()
    for obj in scene.objects:
        for mod in obj.modifiers:
            if mod.type != "NODES" or mod.node_group is None:
                continue
            ng = mod.node_group
            iface = getattr(ng, "interface", None)
            if iface is None:
                continue
            for item in iface.items_tree:
                if getattr(item, "item_type", "") != "SOCKET" or getattr(item, "in_out", "") != "INPUT":
                    continue
                ident = getattr(item, "identifier", "")
                if not ident or ident not in mod.keys():
                    continue
                stype = getattr(item, "socket_type", "")
                label = getattr(item, "name", "") or ident
                key = _sanitize_key(f"gn_{obj.name}_{label}")
                while key in used:
                    key += "_"
                used.add(key)

                val = mod[ident]
                if stype == "NodeSocketFloat":
                    lo = float(getattr(item, "min_value", -100.0))
                    hi = float(getattr(item, "max_value", 100.0))
                    if not math.isfinite(lo) or lo < -1e6:
                        lo = min(0.0, float(val) * 2.0 - 10.0)
                    if not math.isfinite(hi) or hi > 1e6:
                        hi = max(10.0, float(val) * 2.0 + 10.0)
                    params.append({
                        "name": key, "label": label, "kind": "track",
                        "min": lo, "max": hi, "default": float(val), "step": 0.01,
                    })
                    bindings.append(("gn_float", obj.name, mod.name, ident, key))
                elif stype == "NodeSocketInt":
                    lo = int(getattr(item, "min_value", 0))
                    hi = int(getattr(item, "max_value", 100))
                    if lo < -100000:
                        lo = min(0, int(val) - 20)
                    if hi > 100000:
                        hi = max(20, int(val) + 20)
                    params.append({
                        "name": key, "label": label, "kind": "track",
                        "min": float(lo), "max": float(hi), "default": float(int(val)), "step": 1.0,
                    })
                    bindings.append(("gn_int", obj.name, mod.name, ident, key))
                elif stype == "NodeSocketBool":
                    params.append({
                        "name": key, "label": label, "kind": "check",
                        "default": bool(val),
                    })
                    bindings.append(("gn_bool", obj.name, mod.name, ident, key))
                elif stype == "NodeSocketColor":
                    try:
                        r = max(0, min(255, int(round(val[0] * 255))))
                        g = max(0, min(255, int(round(val[1] * 255))))
                        b = max(0, min(255, int(round(val[2] * 255))))
                        hx = f"#{r:02x}{g:02x}{b:02x}"
                    except Exception:
                        hx = "#ffffff"
                    params.append({
                        "name": key, "label": label, "kind": "color", "default": hx,
                    })
                    bindings.append(("gn_color", obj.name, mod.name, ident, key))
                if len(params) >= 24:
                    return params, bindings
        # Also expose numeric/boolean Object custom properties (skip internal _RNA_UI / _*).
        for prop_name in obj.keys():
            if not isinstance(prop_name, str) or prop_name.startswith("_"):
                continue
            val = obj[prop_name]
            key = _sanitize_key(f"cp_{obj.name}_{prop_name}")
            if key in used:
                continue
            label = f"{obj.name}: {prop_name}" if len(scene.objects) > 1 else prop_name
            if isinstance(val, bool):
                used.add(key)
                params.append({"name": key, "label": label, "kind": "check", "default": val})
                bindings.append(("cp_bool", obj.name, prop_name, key))
            elif isinstance(val, int):
                used.add(key)
                params.append({
                    "name": key, "label": label, "kind": "track",
                    "min": float(min(0, val - 20)), "max": float(max(20, val + 20)),
                    "default": float(val), "step": 1.0,
                })
                bindings.append(("cp_int", obj.name, prop_name, key))
            elif isinstance(val, float) and math.isfinite(val):
                used.add(key)
                params.append({
                    "name": key, "label": label, "kind": "track",
                    "min": float(min(0.0, val * 2.0 - 10.0)), "max": float(max(10.0, val * 2.0 + 10.0)),
                    "default": float(val), "step": 0.01,
                })
                bindings.append(("cp_float", obj.name, prop_name, key))
            if len(params) >= 24:
                return params, bindings
    return params, bindings


def _discover_addon_scene_props(scene, prop_attr):
    """Exposes Scene PropertyGroup fields registered by an unmodified Blender add-on."""
    params = []
    bindings = []
    pg = getattr(scene, prop_attr, None)
    if pg is None or not hasattr(pg, "bl_rna"):
        return params, bindings
    for p in pg.bl_rna.properties:
        pid = p.identifier
        if pid in ("rna_type", "name") or pid.startswith("_") or pid.startswith("show_") or pid.startswith("is_"):
            continue
        ptype = p.type
        label = p.name or pid
        key = _sanitize_key(f"ad_{pid}")
        if ptype == "FLOAT" and not p.is_array:
            lo = float(p.soft_min if math.isfinite(p.soft_min) else p.hard_min)
            hi = float(p.soft_max if math.isfinite(p.soft_max) else p.hard_max)
            val = float(getattr(pg, pid))
            if abs(lo) > 1e5:
                lo = min(0.0, val - 10.0)
            if abs(hi) > 1e5:
                hi = max(10.0, val + 10.0)
            params.append({
                "name": key, "label": label, "kind": "track",
                "min": lo, "max": hi, "default": val, "step": 0.05,
            })
            bindings.append(("addon_float", prop_attr, pid, key))
        elif ptype == "INT" and not p.is_array:
            lo = int(p.soft_min if abs(p.soft_min) < 1e5 else 0)
            hi = int(p.soft_max if abs(p.soft_max) < 1e5 else 100)
            val = int(getattr(pg, pid))
            params.append({
                "name": key, "label": label, "kind": "track",
                "min": float(lo), "max": float(hi), "default": float(val), "step": 1.0,
            })
            bindings.append(("addon_int", prop_attr, pid, key))
        elif ptype == "BOOLEAN" and not p.is_array:
            params.append({
                "name": key, "label": label, "kind": "check",
                "default": bool(getattr(pg, pid)),
            })
            bindings.append(("addon_bool", prop_attr, pid, key))
        elif ptype == "ENUM":
            ids = [e.identifier for e in p.enum_items]
            labels = [_sanitize_key(e.name or e.identifier) for e in p.enum_items]
            cur = getattr(pg, pid)
            didx = ids.index(cur) if cur in ids else 0
            if ids:
                params.append({
                    "name": key, "label": label, "kind": "select",
                    "choices": labels, "default": didx,
                })
                bindings.append(("addon_enum", prop_attr, pid, key, ids))
        if len(params) >= 20:
            break
    return params, bindings


def _find_addon_generator_op(new_op_names):
    """Finds the primary create/generate operator registered by a Blender add-on."""
    preferred = ("create", "generate", "build", "make", "add")
    ranked = []
    for cls_name in new_op_names:
        cls = getattr(bpy.types, cls_name, None)
        bl_id = getattr(cls, "bl_idname", "") if cls else ""
        if "." not in bl_id:
            continue
        low = bl_id.lower()
        score = 100
        for i, kw in enumerate(preferred):
            if kw in low:
                score = i
                break
        ranked.append((score, bl_id))
    ranked.sort()
    return ranked[0][1] if ranked else ""


def _invoke_operator(bl_idname):
    mod_name, op_name = bl_idname.split(".", 1)
    op_cat = getattr(bpy.ops, mod_name, None)
    op_fn = getattr(op_cat, op_name, None) if op_cat else None
    if callable(op_fn):
        op_fn()


def _base_render_params(has_native_camera):
    return [
        {
            "name": "bl_engine", "label": "Renderer", "kind": "select",
            "choices": ["EEVEE_Next", "Workbench", "Cycles_GPU"],
            "default": 0,
        },
        {
            "name": "bl_samples", "label": "Samples", "kind": "track",
            "min": 1.0, "max": 64.0, "default": 8.0, "step": 1.0,
        },
        {
            "name": "bl_camera", "label": "Camera", "kind": "select",
            "choices": ["Auto_Orbit", "Blend_Camera", "Motolii_Camera"],
            "default": 1 if has_native_camera else 0,
        },
        {
            "name": "bl_orbit", "label": "Orbit Angle", "kind": "track",
            "min": -360.0, "max": 360.0, "default": 0.0, "step": 1.0,
        },
        {
            "name": "bl_elev", "label": "Elevation", "kind": "track",
            "min": -45.0, "max": 80.0, "default": 22.0, "step": 1.0,
        },
        {
            "name": "bl_zoom", "label": "Zoom", "kind": "track",
            "min": 0.3, "max": 3.0, "default": 1.0, "step": 0.02,
        },
        {
            "name": "bl_transparent", "label": "Transparent BG", "kind": "check",
            "default": True,
        },
        {
            "name": "bl_anim_speed", "label": "Anim Speed", "kind": "track",
            "min": 0.0, "max": 4.0, "default": 1.0, "step": 0.05,
        },
    ]


def _env_allow_scripts():
    return os.environ.get("MOTOLII_BLENDER_ALLOW_SCRIPTS", "").strip().lower() in (
        "1",
        "true",
        "yes",
        "on",
    )


def _resolve_allow_scripts(req=None):
    # Safe default: embedded .blend Python auto-run stays off unless explicitly opted in.
    if isinstance(req, dict):
        val = req.get("allow_scripts")
        if val is None and isinstance(req.get("params"), dict):
            val = req["params"].get("allow_scripts")
        if val is not None:
            if isinstance(val, bool):
                return val
            if isinstance(val, (int, float)):
                return val != 0
            if isinstance(val, str):
                return val.strip().lower() in ("1", "true", "yes", "on")
            return False
    return _env_allow_scripts()


class _BlenderSession:
    def __init__(self):
        self.work_dir = tempfile.mkdtemp(prefix="motolii_bl_")
        self.loaded_path = ""
        self.loaded_allow_scripts = False
        self.mode = ""  # "blend", "recipe", "addon", "standalone"
        self.title = ""
        self.params = []
        self.bindings = []
        self.recipe_mod = None
        self.addon_op = ""
        self.addon_prop_attr = ""
        self.has_native_camera = False
        self.native_cam_name = ""
        self.native_cam_matrix = None
        self.native_cam_lens = None
        self.last_build_sig = None
        self.cycles_ready = False
        self.bounds_center = Vector((0.0, 0.0, 0.0))
        self.bounds_radius = 2.5

    def close(self):
        shutil.rmtree(self.work_dir, ignore_errors=True)

    def _reset_scene(self):
        bpy.ops.wm.read_factory_settings(use_empty=True)
        if not bpy.context.scene:
            bpy.data.scenes.new("Scene")

    def load(self, script_path, force=False, allow_scripts=None):
        use_scripts = _env_allow_scripts() if allow_scripts is None else bool(allow_scripts)
        if not force and self.loaded_path == script_path and self.loaded_allow_scripts == use_scripts:
            return
        self.loaded_path = script_path
        self.loaded_allow_scripts = use_scripts
        self.recipe_mod = None
        self.addon_op = ""
        self.addon_prop_attr = ""
        self.addon_prop_owner = "scene"
        self.addon_prop_obj = ""
        self.bindings = []
        self.last_build_sig = None
        low = script_path.lower()
        stem = os.path.splitext(os.path.basename(script_path))[0]
        if stem.endswith(".blend"):
            stem = stem[:-6]
        self.title = stem

        if low.endswith(".blend"):
            self.mode = "blend"
            bpy.ops.wm.open_mainfile(filepath=script_path, load_ui=False, use_scripts=use_scripts)
            scene = bpy.context.scene
            self.has_native_camera = _ensure_camera_and_lights(scene)
            self.native_cam_name = scene.camera.name if (self.has_native_camera and scene.camera) else ""
            if self.has_native_camera and scene.camera:
                self.native_cam_matrix = scene.camera.matrix_world.copy()
                self.native_cam_lens = scene.camera.data.lens
            self.bounds_center, self.bounds_radius = _scene_bounds()
            extra_params, self.bindings = _discover_geonodes_params(scene)
            self.params = extra_params + _base_render_params(self.has_native_camera)
            return

        # .blend.py: could be (a) Motolii recipe (PARAMS + build), (b) unmodified Blender add-on
        # with bl_info + register(), or (c) standalone bpy script.
        self._reset_scene()
        script_dir = os.path.dirname(os.path.abspath(script_path))
        if script_dir and script_dir not in sys.path:
            sys.path.insert(0, script_dir)

        before_scene_props = set(dir(bpy.types.Scene))
        before_obj_props = set(dir(bpy.types.Object))
        before_ops = set(dir(bpy.types))

        spec = importlib.util.spec_from_file_location("_motolii_bl_user", script_path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        self.recipe_mod = mod

        if hasattr(mod, "TITLE") and isinstance(mod.TITLE, str) and mod.TITLE.strip():
            self.title = mod.TITLE.strip()
        elif isinstance(getattr(mod, "bl_info", None), dict) and mod.bl_info.get("name"):
            self.title = str(mod.bl_info["name"])

        if callable(getattr(mod, "build", None)):
            self.mode = "recipe"
            raw_params = list(getattr(mod, "PARAMS", []))
            self.params = raw_params + _base_render_params(False)
            defaults = {p["name"]: p.get("default", 0) for p in raw_params if isinstance(p, dict) and "name" in p}
            mod.build(bpy, defaults, {"time": 0.0, "frame": 0, "fps": 30.0})
            self.last_build_sig = json.dumps(defaults, sort_keys=True)
            scene = bpy.context.scene
            self.has_native_camera = _ensure_camera_and_lights(scene)
            self.native_cam_name = scene.camera.name if (self.has_native_camera and scene.camera) else ""
            if self.has_native_camera and scene.camera:
                self.native_cam_matrix = scene.camera.matrix_world.copy()
                self.native_cam_lens = scene.camera.data.lens
            self.bounds_center, self.bounds_radius = _scene_bounds()
            return

        if callable(getattr(mod, "register", None)):
            self.mode = "addon"
            try:
                mod.register()
            except Exception:
                pass
            after_scene_props = set(dir(bpy.types.Scene)) - before_scene_props
            after_obj_props = set(dir(bpy.types.Object)) - before_obj_props
            after_ops = [n for n in (set(dir(bpy.types)) - before_ops) if "_OT_" in n]
            extra_params = []
            for attr in sorted(after_scene_props):
                ep, eb = _discover_addon_scene_props(bpy.context.scene, attr)
                if ep:
                    self.addon_prop_attr = attr
                    self.addon_prop_owner = "scene"
                    extra_params = ep
                    self.bindings = eb
                    break
            self.addon_op = _find_addon_generator_op(after_ops)
            if self.addon_op:
                try:
                    _invoke_operator(self.addon_op)
                except Exception:
                    pass
            if not extra_params and after_obj_props:
                # Some add-ons attach live PropertyGroups onto the created root Object
                # (e.g. bpy.types.Object.generator_room with update= callbacks).
                candidates = []
                if bpy.context.active_object is not None:
                    candidates.append(bpy.context.active_object)
                for obj in bpy.context.scene.objects:
                    if obj not in candidates:
                        candidates.append(obj)
                best = None
                for obj in candidates:
                    for attr in sorted(after_obj_props):
                        ep, eb = _discover_addon_scene_props(obj, attr)
                        if ep and (best is None or len(ep) > len(best[2])):
                            best = (obj.name, attr, ep, eb)
                if best is not None:
                    self.addon_prop_owner = "object"
                    self.addon_prop_obj, self.addon_prop_attr, extra_params, self.bindings = best
            scene = bpy.context.scene
            self.has_native_camera = _ensure_camera_and_lights(scene)
            self.native_cam_name = scene.camera.name if (self.has_native_camera and scene.camera) else ""
            if self.has_native_camera and scene.camera:
                self.native_cam_matrix = scene.camera.matrix_world.copy()
                self.native_cam_lens = scene.camera.data.lens
            self.bounds_center, self.bounds_radius = _scene_bounds()
            self.params = extra_params + _base_render_params(self.has_native_camera)
            return

        # Plain standalone bpy script: already executed above and populated bpy.context.scene.
        self.mode = "standalone"
        scene = bpy.context.scene
        self.has_native_camera = _ensure_camera_and_lights(scene)
        if self.has_native_camera and scene.camera:
            self.native_cam_matrix = scene.camera.matrix_world.copy()
            self.native_cam_lens = scene.camera.data.lens
        self.bounds_center, self.bounds_radius = _scene_bounds()
        extra_params, self.bindings = _discover_geonodes_params(scene)
        self.params = extra_params + _base_render_params(self.has_native_camera)

    def describe(self, script_path, force=False, allow_scripts=None):
        self.load(script_path, force=force, allow_scripts=allow_scripts)
        return {
            "ok": True,
            "title": self.title,
            "needsInput": False,
            "needsDepth": False,
            "outputsDepth": True,
            "needsCamera": True,
            "needsMesh": False,
            "needsAudio": False,
            "needsScene": False,
            "params": self.params,
        }

    def _apply_user_params(self, params, ctx_meta):
        scene = bpy.context.scene
        if self.mode == "recipe" and self.recipe_mod is not None:
            sub = {}
            for p in getattr(self.recipe_mod, "PARAMS", []):
                if not isinstance(p, dict) or "name" not in p:
                    continue
                n = p["name"]
                if p.get("kind") == "color":
                    sub[n] = (
                        float(params.get(n + "_r", 255.0)) / 255.0,
                        float(params.get(n + "_g", 255.0)) / 255.0,
                        float(params.get(n + "_b", 255.0)) / 255.0,
                    )
                else:
                    sub[n] = params.get(n, p.get("default", 0.0))
            sig = json.dumps(sub, sort_keys=True)
            if sig != self.last_build_sig:
                self._reset_scene()
                self.recipe_mod.build(bpy, sub, ctx_meta)
                self.last_build_sig = sig
                scene = bpy.context.scene
                self.has_native_camera = _ensure_camera_and_lights(scene)
                self.bounds_center, self.bounds_radius = _scene_bounds()
            return

        if self.mode == "addon" and self.addon_prop_attr:
            if self.addon_prop_owner == "object":
                target = bpy.data.objects.get(self.addon_prop_obj)
            else:
                target = scene
            pg = getattr(target, self.addon_prop_attr, None) if target is not None else None
            if pg is not None:
                snap = {}
                changed = False
                for b in self.bindings:
                    kind = b[0]
                    if kind == "addon_float" and b[3] in params:
                        val = float(params[b[3]])
                        if abs(float(getattr(pg, b[2])) - val) > 1e-6:
                            setattr(pg, b[2], val)
                            changed = True
                        snap[b[2]] = val
                    elif kind == "addon_int" and b[3] in params:
                        val = int(round(float(params[b[3]])))
                        if int(getattr(pg, b[2])) != val:
                            setattr(pg, b[2], val)
                            changed = True
                        snap[b[2]] = val
                    elif kind == "addon_bool" and b[3] in params:
                        val = bool(float(params[b[3]]) != 0.0)
                        if bool(getattr(pg, b[2])) != val:
                            setattr(pg, b[2], val)
                            changed = True
                        snap[b[2]] = val
                    elif kind == "addon_enum" and b[3] in params:
                        ids = b[4]
                        idx = max(0, min(len(ids) - 1, int(round(float(params[b[3]])))))
                        if getattr(pg, b[2]) != ids[idx]:
                            setattr(pg, b[2], ids[idx])
                            changed = True
                        snap[b[2]] = ids[idx]
                sig = json.dumps(snap, sort_keys=True)
                if self.addon_prop_owner == "object":
                    if changed or sig != self.last_build_sig:
                        self.last_build_sig = sig
                        _ensure_camera_and_lights(scene)
                        self.bounds_center, self.bounds_radius = _scene_bounds()
                elif sig != self.last_build_sig and self.addon_op:
                    # Remove previous generated meshes/lights before regenerating
                    for obj in list(scene.objects):
                        if obj.type != "CAMERA" and not obj.name.startswith("Motolii"):
                            bpy.data.objects.remove(obj, do_unlink=True)
                    try:
                        _invoke_operator(self.addon_op)
                    except Exception:
                        pass
                    self.last_build_sig = sig
                    _ensure_camera_and_lights(scene)
                    self.bounds_center, self.bounds_radius = _scene_bounds()
            return

        # Geometry Nodes live socket & Object custom property updates (.blend / standalone)
        touched = set()
        for b in self.bindings:
            kind = b[0]
            if kind.startswith("cp_"):
                _, obj_name, prop_name, key = b
                obj = bpy.data.objects.get(obj_name)
                if obj is None or prop_name not in obj.keys() or key not in params:
                    continue
                if kind == "cp_float":
                    obj[prop_name] = float(params[key])
                    touched.add(obj)
                elif kind == "cp_int":
                    obj[prop_name] = int(round(float(params[key])))
                    touched.add(obj)
                elif kind == "cp_bool":
                    obj[prop_name] = bool(float(params[key]) != 0.0)
                    touched.add(obj)
                continue
            if not kind.startswith("gn_"):
                continue
            _, obj_name, mod_name, ident, key = b
            obj = bpy.data.objects.get(obj_name)
            mod = obj.modifiers.get(mod_name) if obj else None
            if mod is None or ident not in mod.keys():
                continue
            if kind == "gn_float" and key in params:
                mod[ident] = float(params[key])
                touched.add(obj)
            elif kind == "gn_int" and key in params:
                mod[ident] = int(round(float(params[key])))
                touched.add(obj)
            elif kind == "gn_bool" and key in params:
                mod[ident] = bool(float(params[key]) != 0.0)
                touched.add(obj)
            elif kind == "gn_color" and (key + "_r") in params:
                r = float(params.get(key + "_r", 255.0)) / 255.0
                g = float(params.get(key + "_g", 255.0)) / 255.0
                bl = float(params.get(key + "_b", 255.0)) / 255.0
                mod[ident] = (r, g, bl, 1.0)
                touched.add(obj)
        for obj in touched:
            obj.update_tag()

    def _configure_compositor_depth(self, scene, want_depth):
        scene.view_layers[0].use_pass_z = bool(want_depth)
        if not want_depth:
            return None
        scene.use_nodes = True
        tree = scene.node_tree
        rl = next((n for n in tree.nodes if n.type == "R_LAYERS"), None)
        if rl is None:
            rl = tree.nodes.new("CompositorNodeRLayers")
        comp = next((n for n in tree.nodes if n.type == "COMPOSITE"), None)
        if comp is None:
            comp = tree.nodes.new("CompositorNodeComposite")
            tree.links.new(rl.outputs["Image"], comp.inputs["Image"])
        fo = tree.nodes.get("MotoliiDepthOut")
        if fo is None:
            fo = tree.nodes.new("CompositorNodeOutputFile")
            fo.name = "MotoliiDepthOut"
            fo.format.file_format = "OPEN_EXR"
            fo.format.color_depth = "32"
            fo.format.exr_codec = "NONE"
            fo.file_slots[0].path = "depth_"
        fo.base_path = self.work_dir
        if not fo.inputs[0].is_linked and "Depth" in rl.outputs:
            tree.links.new(rl.outputs["Depth"], fo.inputs[0])
        return fo

    def render(self, req, shm):
        script_path = req.get("script") or self.loaded_path
        self.load(script_path, allow_scripts=_resolve_allow_scripts(req))

        w = max(1, int(req["width"]))
        h = max(1, int(req["height"]))
        t_sec = float(req.get("time", 0.0))
        fps = max(1.0, float(req.get("fps", 30.0)))
        params = req.get("params") or {}
        camera_dict = req.get("camera") or {}

        self._apply_user_params(params, {"time": t_sec, "frame": int(req.get("frame", 0)), "fps": fps})

        scene = bpy.context.scene
        # Frame sync (respecting user animation speed)
        anim_speed = float(params.get("bl_anim_speed", 1.0))
        if anim_speed > 0.0:
            sf = scene.frame_start + t_sec * fps * anim_speed
            f_int = int(math.floor(sf))
            scene.frame_set(f_int, subframe=max(0.0, min(0.999, sf - f_int)))

        # Renderer selection (user-selectable: EEVEE Next / Workbench / Cycles GPU)
        eng_idx = int(round(float(params.get("bl_engine", 0))))
        samples = max(1, min(128, int(round(float(params.get("bl_samples", 8))))))
        if eng_idx == 1:
            scene.render.engine = "BLENDER_WORKBENCH"
        elif eng_idx == 2:
            scene.render.engine = "CYCLES"
            scene.cycles.samples = samples
            scene.cycles.use_denoising = samples >= 4
            if not self.cycles_ready:
                try:
                    prefs = bpy.context.preferences.addons["cycles"].preferences
                    if sys.platform == "darwin":
                        prefs.compute_device_type = "METAL"
                    prefs.get_devices()
                    for dev in prefs.devices:
                        dev.use = True
                    scene.cycles.device = "GPU"
                except Exception:
                    scene.cycles.device = "CPU"
                self.cycles_ready = True
        else:
            scene.render.engine = "BLENDER_EEVEE_NEXT"
            scene.eevee.taa_render_samples = samples

        scene.render.resolution_x = w
        scene.render.resolution_y = h
        scene.render.resolution_percentage = 100
        scene.render.film_transparent = bool(float(params.get("bl_transparent", 1.0)) != 0.0)

        # Camera mode (user-selectable: Auto Orbit / Blend Camera / Motolii Camera)
        _ensure_camera_and_lights(scene)
        cam_mode = int(round(float(params.get("bl_camera", 1 if self.has_native_camera else 0))))
        if cam_mode == 2 and camera_dict:
            sync_cam = bpy.data.objects.get("MotoliiSyncCam")
            if sync_cam is None:
                sc_data = bpy.data.cameras.new("MotoliiSyncCam")
                sync_cam = bpy.data.objects.new("MotoliiSyncCam", sc_data)
                scene.collection.objects.link(sync_cam)
            scene.camera = sync_cam
            _apply_motolii_camera(sync_cam, camera_dict)
        elif cam_mode == 1 and self.native_cam_matrix is not None:
            native_cam = bpy.data.objects.get(self.native_cam_name) if self.native_cam_name else None
            if native_cam is not None:
                scene.camera = native_cam
            cam_animated = False
            cur = scene.camera
            while cur is not None:
                if (cur.animation_data and (cur.animation_data.action or cur.animation_data.drivers)) or cur.constraints:
                    cam_animated = True
                    break
                cur = cur.parent
            if not cam_animated:
                scene.camera.matrix_world = self.native_cam_matrix.copy()
                if self.native_cam_lens is not None:
                    scene.camera.data.lens_unit = "MILLIMETERS"
                    scene.camera.data.lens = self.native_cam_lens
        else:
            native_cam = bpy.data.objects.get(self.native_cam_name) if self.native_cam_name else None
            if native_cam is not None and scene.camera.name == "MotoliiSyncCam":
                scene.camera = native_cam
            _position_auto_orbit_camera(
                scene.camera,
                scene,
                self.bounds_center,
                self.bounds_radius,
                float(params.get("bl_orbit", 0.0)),
                float(params.get("bl_elev", 22.0)),
                float(params.get("bl_zoom", 1.0)),
            )

        depth_out_off = int(req.get("depthOutOffset", -1))
        want_depth = depth_out_off >= 0
        self._configure_compositor_depth(scene, want_depth)

        # Remove stale depth files before rendering
        if want_depth:
            for fn in os.listdir(self.work_dir):
                if fn.startswith("depth_") and fn.endswith(".exr"):
                    try:
                        os.remove(os.path.join(self.work_dir, fn))
                    except Exception:
                        pass

        color_tga = os.path.join(self.work_dir, "color.tga")
        scene.render.image_settings.file_format = "TARGA_RAW"
        scene.render.image_settings.color_mode = "RGBA"
        scene.render.filepath = color_tga

        bpy.ops.render.render(write_still=True)

        shm_path = req.get("shmPath") or ""
        shm_size = int(req.get("shmSize", 0))
        out_off = int(req.get("outOffset", 0))
        px_bytes = w * h * 4
        wrote_depth = False

        if shm_path and shm_size > 0 and out_off + px_bytes <= shm_size:
            mm = shm.ensure(shm_path, shm_size)
            # Fast zero-overhead TARGA_RAW (18-byte header + raw bottom-up BGRA8) -> top-down RGBA8
            with open(color_tga, "rb") as f:
                raw = f.read()
            id_len = raw[0]
            top_origin = (raw[17] & 0x20) != 0
            bgra = np.frombuffer(raw, dtype=np.uint8, offset=18 + id_len, count=px_bytes).reshape((h, w, 4))
            if not top_origin:
                bgra = bgra[::-1, :, :]
            rgba = bgra[:, :, [2, 1, 0, 3]]
            out_mv = memoryview(mm)[out_off : out_off + px_bytes]
            out_mv[:] = np.ascontiguousarray(rgba).tobytes()
            out_mv.release()

            if want_depth and depth_out_off + px_bytes <= shm_size:
                depth_files = [fn for fn in os.listdir(self.work_dir) if fn.startswith("depth_") and fn.endswith(".exr")]
                if depth_files:
                    dfp = os.path.join(self.work_dir, depth_files[0])
                    di = bpy.data.images.load(dfp, check_existing=False)
                    try:
                        n = w * h * 4
                        if len(di.pixels) == n:
                            da = np.empty(n, dtype=np.float32)
                            di.pixels.foreach_get(da)
                            z = da[0::4].reshape((h, w))[::-1, :]
                            z_clean = np.where((z > 0.0) & (z < 1e8), z, 0.0).astype(np.float32)
                            d_mv = memoryview(mm)[depth_out_off : depth_out_off + px_bytes]
                            d_mv[:] = np.ascontiguousarray(z_clean).tobytes()
                            d_mv.release()
                            wrote_depth = True
                    finally:
                        bpy.data.images.remove(di)

        return {"ok": True, "hasDepth": wrote_depth, "premultiplied": False}


def main():
    default_script = ""
    if "--" in sys.argv:
        idx = sys.argv.index("--")
        if idx + 1 < len(sys.argv):
            default_script = sys.argv[idx + 1]

    shm = _ShmView()
    session = _BlenderSession()
    _send({"ok": True, "ready": True, "runner": "blender", "multiplex": True})

    try:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            try:
                req = json.loads(line)
                op = req.get("op")
                script_path = req.get("script") or default_script
                if op == "quit":
                    _send({"ok": True})
                    break
                elif op == "release":
                    _send({"ok": True})
                elif op == "describe":
                    _send(session.describe(script_path, force=False, allow_scripts=_resolve_allow_scripts(req)))
                elif op == "reload":
                    _send(session.describe(script_path, force=True, allow_scripts=_resolve_allow_scripts(req)))
                elif op == "render":
                    _send(session.render(req, shm))
                else:
                    _send({"ok": False, "error": f"unknown op: {op}"})
            except Exception as exc:
                _send({"ok": False, "error": f"{exc}\n{traceback.format_exc(limit=4)}"})
    finally:
        session.close()
        shm.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
