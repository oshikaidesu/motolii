// The camera on the stage: Boxcam frame gizmo (pan, resize distance, roll),
// Camera tool drag (orbit / Shift-pan), Match View angle alignment, Z-target lock-on/release, and wheel dolly.
import 'dart:async' show Timer;
import 'dart:math' as math;
import 'dart:ui' show Offset, Path;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart' show HardwareKeyboard;

import 'package:motolii/widgets/gestures/gestures.dart';
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';

import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerKeyTimes, layerKeyValues, layerValue;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/media/create_service.dart'
    show addLayer;

/// Creates and selects a camera layer immediately when none exists yet.
/// When [keepTool] is true (e.g. triggered from the Camera tool), stays on the Camera tool.
void ensureCameraLayer(WorkspaceController ws, {bool keepTool = false}) {
  if (!projectOpen(ws) || ws.hasCamera) return;
  groupBegin(ws);
  var made = 0;
  ws.after(addLayer(ws, 'camera', 'camera'), null, (t) => made = t);
  ws.after(groupEnd(ws), (done, _) {
    if (!done || made <= 0) return;
    ws.select(made);
    if (!keepTool) ws.setView(StageViewKey.tool, 0);
  });
}

/// Roll handle position extending from the top midpoint of a 4-corner camera frame.
Offset? cameraFrameRollKnob(List<Offset> frame) {
  if (frame.length != 4) return null;
  final topMid = (frame[0] + frame[1]) * .5;
  final botMid = (frame[3] + frame[2]) * .5;
  final up = topMid - botMid;
  final len = up.distance;
  if (len < 12) return null;
  return topMid + (up / len) * 20;
}

/// The layer ID camera [cam] is currently locked onto, or null when free.
/// When `target` is keyframed, steps to the latest keyframe at-or-before [at]
/// rather than rounding an interpolated bogus intermediate ID.
int? cameraTargetOf(WorkspaceController ws, int cam) {
  if (!projectOpen(ws)) return null;
  final at = ws.frame / ws.composition.frameRate;
  final keys = layerKeyTimes(ws, cam, 'target');
  if (keys.isNotEmpty) {
    final vals = layerKeyValues(ws, cam, 'target');
    if (vals.length == keys.length) {
      var idx = 0;
      for (var i = 0; i < keys.length; i++) {
        if (keys[i] <= at + 1e-4) {
          idx = i;
        } else {
          break;
        }
      }
      final id = vals[idx].round();
      return id > 0 ? id : null;
    }
  }
  final id = (layerValue(ws, cam, 'target', at) ?? 0).round();
  return id > 0 ? id : null;
}

/// Writes [values] to [cam] in one undo step through [WorkspaceController.live],
/// so the engine's `doc_put` handles Animate All and existing keyframes consistently.
void _putCameraValues(
  WorkspaceController ws,
  int cam,
  Map<String, double> values,
) => ws.live.put(cam, values);

bool _isCameraLocked(WorkspaceController ws, int cam) =>
    ws.layers.where((l) => l.id == cam).firstOrNull?.locked ?? false;

/// Bakes a one-shot Ease In-Out pan onto [cam]'s x/y/z toward [targetId].
/// Keeps the camera free (no Z-target lock) so frame-in animation is never hindered.
void cameraFrameLayer(
  WorkspaceController ws,
  int cam,
  int targetId, {
  double duration = 0.4,
}) {
  if (!projectOpen(ws) || cam == targetId) return;
  if (_isCameraLocked(ws, cam)) {
    ws.notice = 'Camera layer is locked';
    return;
  }
  final name = ws.layers.where((l) => l.id == targetId).firstOrNull?.name;
  final ticket = stageCameraFrameLayer(ws, cam, targetId, duration: duration);
  if (ticket > 0) {
    ws.after(ticket, (done, _) {
      if (done) {
        ws.reread();
        if (name != null) {
          ws.notice = duration > 0
              ? 'Framed $name (${duration.toStringAsFixed(1)}s)'
              : 'Framed $name';
        }
      } else {
        final err = stageError(ws);
        if (err.isNotEmpty) ws.notice = err;
      }
    });
  }
}

/// Locks camera [cam] onto [targetId] (Z-target). Defaults to keeping the
/// current framing (`keepFraming: true`); set `keepFraming: false` to center.
void cameraLockTarget(
  WorkspaceController ws,
  int cam,
  int targetId, {
  bool keepFraming = true,
}) {
  if (!projectOpen(ws) || cam == targetId) return;
  if (_isCameraLocked(ws, cam)) {
    ws.notice = 'Camera layer is locked';
    return;
  }
  final name = ws.layers.where((l) => l.id == targetId).firstOrNull?.name;
  final ticket = stageCameraLockTarget(
    ws,
    cam,
    targetId,
    keepFraming: keepFraming,
  );
  if (ticket > 0) {
    ws.after(ticket, (done, _) {
      if (done) {
        ws.reread();
        if (name != null) ws.notice = 'Tracking $name';
      } else {
        final err = stageError(ws);
        if (err.isNotEmpty) ws.notice = err;
      }
    });
    return;
  }
  _putCameraValues(ws, cam, {
    'target': targetId.toDouble(),
    if (!keepFraming) ...{'x': 0, 'y': 0, 'z': 0},
  });
}

/// Releases Z-target on [cam] without jumping by converting the target's exact
/// world-space anchor into [cam]'s parent space in the engine.
void cameraReleaseTarget(WorkspaceController ws, int cam) {
  if (!projectOpen(ws)) return;
  if (cameraTargetOf(ws, cam) == null) return;
  if (_isCameraLocked(ws, cam)) {
    ws.notice = 'Camera layer is locked';
    return;
  }
  final ticket = stageCameraReleaseTarget(ws, cam);
  if (ticket > 0) {
    ws.after(ticket, (done, _) {
      if (done) {
        ws.reread();
        ws.notice = 'Camera target released';
      } else {
        final err = stageError(ws);
        if (err.isNotEmpty) ws.notice = err;
      }
    });
    return;
  }
  final targetId = cameraTargetOf(ws, cam)!;
  final at = ws.frame / ws.composition.frameRate;
  final tx = layerValue(ws, targetId, 'x', at) ?? 0;
  final ty = layerValue(ws, targetId, 'y', at) ?? 0;
  final tz = layerValue(ws, targetId, 'z', at) ?? 0;
  final cx = layerValue(ws, cam, 'x', at) ?? 0;
  final cy = layerValue(ws, cam, 'y', at) ?? 0;
  final cz = layerValue(ws, cam, 'z', at) ?? 0;
  _putCameraValues(ws, cam, {
    'x': tx + cx,
    'y': ty + cy,
    'z': tz + cz,
    'target': 0,
  });
}

/// Resets Z-target relative offset `(x, y, z)` to `(0, 0, 0)` so the tracked
/// subject sits centered in the frame.
void cameraCenterOffset(WorkspaceController ws, int cam) {
  if (!projectOpen(ws)) return;
  if (_isCameraLocked(ws, cam)) {
    ws.notice = 'Camera layer is locked';
    return;
  }
  _putCameraValues(ws, cam, {'x': 0, 'y': 0, 'z': 0});
}

/// Resets 3D look-in tilt/pan back to flat 0°/0° (pure Boxcam view).
void cameraResetTilt(WorkspaceController ws, int cam) {
  if (!projectOpen(ws)) return;
  if (_isCameraLocked(ws, cam)) {
    ws.notice = 'Camera layer is locked';
    return;
  }
  _putCameraValues(ws, cam, {'rotate_x': 0, 'rotate_y': 0});
}

/// Aligns camera [cam]'s angle, distance, and focus to the current Edit View
/// via C++ parent-aware Y-X-Z decomposition (preserving Z-target offset).
void cameraAlignToView(WorkspaceController ws, int cam) {
  if (!projectOpen(ws) || !ws.freeEye) return;
  if (_isCameraLocked(ws, cam)) {
    ws.notice = 'Camera layer is locked';
    return;
  }
  final ticket = stageCameraAlignToView(ws, cam);
  if (ticket > 0) {
    ws.after(ticket, (done, _) {
      if (done) {
        ws.reread();
        ws.notice =
            'Aligned frame to view (${ws.eye[0].round()}°, ${ws.eye[1].round()}°)';
      } else {
        final err = stageError(ws);
        if (err.isNotEmpty) ws.notice = err;
      }
    });
    return;
  }
  final yaw = ws.eye[0];
  final pitch = ws.eye[1].clamp(-89.0, 89.0);
  _putCameraValues(ws, cam, {'rotate_y': yaw, 'rotate_x': pitch, 'rotate': 0});
}

/// Adds a new camera stacked above existing cameras with current framing and
/// a Cinemachine-style `opacity` fade-in (default 0.4 s), optionally tracking [targetId].
void cameraAddFollow(
  WorkspaceController ws, {
  int? targetId,
  double fadeSec = 0.4,
  bool center = false,
}) {
  if (!projectOpen(ws)) return;
  final name = targetId == null
      ? null
      : ws.layers.where((l) => l.id == targetId).firstOrNull?.name;
  final ticket = stageCameraAddFollow(
    ws,
    targetId: targetId,
    fadeSec: fadeSec,
    center: center,
  );
  if (ticket > 0) {
    ws.after(
      ticket,
      (done, _) {
        if (done) {
          ws.reread();
          ws.notice = name != null
              ? 'Added Follow Camera for $name'
              : 'Added blended camera';
        } else {
          final err = stageError(ws);
          if (err.isNotEmpty) ws.notice = err;
        }
      },
      (made) {
        if (made > 0) ws.select(made);
      },
    );
  }
}

/// Re-centers Edit View (`s.god`) onto the selected layer or active camera frame.
void cameraFocusEditView(WorkspaceController ws) {
  if (!projectOpen(ws) || !ws.freeEye) return;
  final at = ws.frame / ws.composition.frameRate;
  final focusLayer = ws.selected ?? stageCameraLayer(ws, null);
  var fx = 0.0, fy = 0.0, fz = 0.0, dist = 1.25;
  if (focusLayer != null) {
    fx = layerValue(ws, focusLayer, 'x', at) ?? 0.0;
    fy = layerValue(ws, focusLayer, 'y', at) ?? 0.0;
    fz = layerValue(ws, focusLayer, 'z', at) ?? 0.0;
    if (ws.layers.where((l) => l.id == focusLayer).firstOrNull?.kind ==
        LayerKind.camera) {
      final tId = cameraTargetOf(ws, focusLayer);
      if (tId != null) {
        fx += layerValue(ws, tId, 'x', at) ?? 0.0;
        fy += layerValue(ws, tId, 'y', at) ?? 0.0;
        fz += layerValue(ws, tId, 'z', at) ?? 0.0;
      }
      dist = ((layerValue(ws, focusLayer, 'distance', at) ?? 1.0) * 1.25).clamp(
        0.2,
        20.0,
      );
    }
  }
  final cur = ws.eye;
  final yaw = cur.isNotEmpty ? cur[0] : 0.0;
  final pitch = cur.length > 1 ? cur[1] : 0.0;
  ws.setView(
    StageViewKey.eye,
    fx == 0 && fy == 0 && fz == 0
        ? [yaw, pitch, dist]
        : [yaw, pitch, dist, fx, fy, fz],
  );
}

/// The gestures that move a camera on the stage: the Camera tool's drag, a drag on a camera's gizmo, and the wheel.
/// A camera drag is a drag on the stage like any other, so it is begun and carried on through the [StageDrag] given
/// here. Listeners are told when a drag has changed what the stage draws.
class CameraGestures extends ChangeNotifier {
  /// The camera gestures of the view [_stage], whose drags are held in [_drag].
  CameraGestures(this._stage, this._drag);

  final StageContext _stage;
  final StageDrag _drag;

  ({double x, double y})?
  _orbitFrom; // The camera's rotation when the drag started.
  ({double fx, double fy, double fz})?
  _focusFrom; // The Edit View focus point when a free-pan drag started.
  double? _dollyAt; // Its distance while the wheel turns.
  WorkspaceController? _dollyWs;
  int? _dollyToken;
  Timer? _dollyRest;

  /// The camera the Camera tool acts on: in Camera View, always the visible
  /// production camera (prevents editing an off-range selected camera); in Edit
  /// View, prefers the selected camera.
  int? _cameraOf(WorkspaceController ws) =>
      stageCameraLayer(ws, ws.freeEye ? _stage.selected : null);

  /// Click on a layer while using the Camera tool in Camera View: bakes an
  /// Ease In-Out pan onto x/y/z (`Shift` = instant cut). Disabled in Edit View
  /// so accidental clicks on scene layers never alter the camera.
  void tapLayer(int? hitId, {bool pickTarget = false}) {
    final ws = _stage.workspace, cam = _cameraOf(ws);
    if (cam == null) {
      ws.notice = 'No camera — click + Camera';
      return;
    }
    if (hitId == null || hitId == cam) return;
    if (pickTarget) {
      cameraLockTarget(ws, cam, hitId, keepFraming: true);
      return;
    }
    if (ws.freeEye) return;
    final cut = HardwareKeyboard.instance.isShiftPressed;
    cameraFrameLayer(ws, cam, hitId, duration: cut ? 0.0 : 0.4);
  }

  /// Moves the camera nearer to or further from its frame centre by a multiplicative
  /// pinch [ratio] (> 1 zooms in / decreases distance, < 1 zooms out).
  void dollyPinch(double ratio) {
    if (!ratio.isFinite || ratio <= 0 || (ratio - 1).abs() < 1e-4) return;
    dolly(-math.log(ratio) / .002);
  }

  static List<double> _withEye(
    List<double> cur, {
    double? yaw,
    double? pitch,
    double? dist,
    double? fx,
    double? fy,
    double? fz,
  }) {
    final y = yaw ?? (cur.isNotEmpty ? cur[0] : 0.0);
    final p = pitch ?? (cur.length > 1 ? cur[1] : 0.0);
    final d = dist ?? (cur.length > 2 ? cur[2] : 1.0);
    final x = fx ?? (cur.length > 3 ? cur[3] : 0.0);
    final gy = fy ?? (cur.length > 4 ? cur[4] : 0.0);
    final z = fz ?? (cur.length > 5 ? cur[5] : 0.0);
    if (x == 0.0 && gy == 0.0 && z == 0.0) return [y, p, d];
    return [y, p, d, x, gy, z];
  }

  /// Moves the camera nearer to or further from its frame centre (Boxcam zoom / dolly).
  /// All wheel turns until the wheel rests for 300 ms form one undo step.
  void dolly(double by) {
    if (!by.isFinite) return;
    final ws = _stage.workspace;
    if (ws.freeEye) {
      // In overview mode, the wheel dollies the overview eye, not the camera layer.
      final next = ws.eye[2] * math.exp(by * .002);
      if (!next.isFinite) return;
      return ws.setView(
        StageViewKey.eye,
        _withEye(ws.eye, dist: next.clamp(.05, 100.0)),
      );
    }
    final cam = _cameraOf(ws);
    if (cam == null) return;
    if (_isCameraLocked(ws, cam)) {
      ws.notice = 'Camera layer is locked';
      return;
    }
    if (_dollyAt == null || ws.live.carryToken != _dollyToken) {
      ws.live.hold(cam);
      _dollyWs = ws;
      _dollyToken = ws.live.carryToken;
      _dollyAt =
          layerValue(
            ws,
            cam,
            'distance',
            ws.frame / ws.composition.frameRate,
          ) ??
          1;
    }
    final nextDist = _dollyAt! * math.exp(by * .002);
    if (!nextDist.isFinite) return;
    _dollyAt = nextDist.clamp(.05, 100.0);
    ws.live.update('distance', _dollyAt!);
    final token = _dollyToken;
    _dollyRest?.cancel();
    _dollyRest = Timer(Gestures.burstRest, () {
      _dollyAt = null;
      _dollyWs = null;
      _dollyToken = null;
      if (projectOpen(ws)) {
        ws.live.letGo(keep: true, token: token);
      }
    });
  }

  /// Immediately commits (or discards) any pending wheel-dolly burst so a new
  /// drag or Esc cancel is never hijacked by the delayed timer.
  void flushDolly({bool keep = true}) {
    _dollyRest?.cancel();
    _dollyRest = null;
    if (_dollyAt != null) {
      final ws = _dollyWs;
      final token = _dollyToken;
      _dollyAt = null;
      _dollyWs = null;
      _dollyToken = null;
      if (ws != null && projectOpen(ws)) {
        ws.live.letGo(keep: keep, token: token);
      }
    }
  }

  /// Materializes the implicit default Boxcam into a real Timeline Camera layer
  /// and holds it immediately in the same render-thread queue (zero dropped first drag).
  void _materializeAndHoldDefaultCamera(WorkspaceController ws) {
    var made = 0;
    ws.after(addLayer(ws, 'camera', 'camera'), (done, _) {
      if (done && made > 0) ws.select(made);
    }, (t) => made = t);
    ws.live.hold(-1);
  }

  /// Starts the Camera tool's drag at [local]: pans the Boxcam frame by default,
  /// Shift flips Pan <-> Orbit, Option rolls around the frame center.
  void orbitDragStart(StageViewport v, Offset local) {
    flushDolly();
    final ws = _stage.workspace;
    if (ws.freeEye) {
      if (HardwareKeyboard.instance.isShiftPressed) {
        final e = ws.eye;
        _focusFrom = (
          fx: e.length > 3 ? e[3] : 0.0,
          fy: e.length > 4 ? e[4] : 0.0,
          fz: e.length > 5 ? e[5] : 0.0,
        );
        _drag.held = (from: local, moved: false, by: 'free_pan');
        return;
      }
      _orbitFrom = (x: ws.eye[1], y: ws.eye[0]);
      _drag.held = (from: local, moved: false, by: 'orbit');
      return;
    }
    final cam = _cameraOf(ws);
    if (cam == null) {
      _materializeAndHoldDefaultCamera(ws);
    } else {
      if (_isCameraLocked(ws, cam)) {
        ws.notice = 'Camera layer is locked';
        return;
      }
      ws.live.hold(cam);
    }
    final at = ws.frame / ws.composition.frameRate;
    if (HardwareKeyboard.instance.isAltPressed) {
      final comp = v.toComposition(local);
      ws.live.update('cam_roll', comp.dx, comp.dy);
      _drag.held = (from: local, moved: false, by: 'gizmo roll');
      return;
    }
    final pan =
        (_stage.tool.cameraDrag == 0) !=
        HardwareKeyboard.instance.isShiftPressed;
    if (pan) {
      _drag.held = (from: local, moved: false, by: 'cam_pan');
      return;
    }
    _orbitFrom = (
      x: cam == null ? 0.0 : (layerValue(ws, cam, 'rotate_x', at) ?? 0),
      y: cam == null ? 0.0 : (layerValue(ws, cam, 'rotate_y', at) ?? 0),
    );
    _drag.held = (from: local, moved: false, by: 'orbit');
  }

  /// Starts a drag on a camera's Boxcam frame gizmo in Edit View and returns whether one was hit.
  /// Camera View renders thirds guides only (no edge handles, never hijacks Select lasso).
  bool gizmoDragStart(
    StageViewport v,
    Offset local, {
    required bool wholeFrame,
  }) {
    final ws = _stage.workspace, scene = _stage.scene;
    if (!ws.freeEye || scene.gizmos.isEmpty) return false;
    bool tryFrame(int id, List<Offset> frame, Offset? look, bool selected) {
      final rollKnob = cameraFrameRollKnob(frame);
      bool on(Offset? p, double reach) =>
          p != null && (p - local).distance <= reach;
      final canGrabHandles = selected || wholeFrame;
      final String by;
      if (canGrabHandles && on(rollKnob, 18) && look != null) {
        by = 'gizmo roll';
      } else if (canGrabHandles &&
          frame.any((p) => on(p, 16)) &&
          look != null) {
        by = 'gizmo frame';
      } else if ((canGrabHandles && on(look, 14)) ||
          (wholeFrame &&
              frame.length == 4 &&
              (Path()..addPolygon(frame, true)).contains(local))) {
        by = 'place';
      } else {
        return false;
      }
      if (id == 0) {
        _materializeAndHoldDefaultCamera(ws);
      } else {
        if (_isCameraLocked(ws, id)) {
          ws.select(id);
          ws.notice = 'Camera layer is locked';
          return true;
        }
        ws.live.hold(id);
        ws.select(id);
      }
      if (by == 'gizmo frame' || by == 'gizmo roll') {
        final comp = v.toComposition(local);
        ws.live.update(
          by == 'gizmo frame' ? 'cam_frame' : 'cam_roll',
          comp.dx,
          comp.dy,
        );
      }
      _drag.held = (from: local, moved: false, by: by == 'place' ? null : by);
      return true;
    }

    for (final id in scene.gizmos.keys) {
      final g = [
        for (final p in scene.gizmo(id)) p == null ? null : v.toScreen(p),
      ];
      if (g.length < 5) continue;
      final frame = [g[0], g[1], g[2], g[3]].nonNulls.toList();
      if (tryFrame(id, frame, g[4], id == 0 || _stage.selected == id)) {
        return true;
      }
    }
    return false;
  }

  /// Carries a camera drag on to [local].
  /// Returns false, having done nothing, when the drag in progress is not an orbit or a gizmo's.
  bool dragUpdate(StageViewport v, Offset local) {
    final h = _drag.held, ws = _stage.workspace;
    if (h == null || !projectOpen(ws)) return false;
    if (h.by == 'gizmo roll') {
      final comp = v.toComposition(local);
      final even = HardwareKeyboard.instance.isShiftPressed ? 'even_' : '';
      ws.live.update('${even}cam_roll', comp.dx, comp.dy);
      _drag.held = (from: h.from, moved: true, by: h.by);
      notifyListeners();
      return true;
    }
    if (h.by == 'gizmo frame') {
      final comp = v.toComposition(local);
      ws.live.update('cam_frame', comp.dx, comp.dy);
      _drag.held = (from: h.from, moved: true, by: h.by);
      notifyListeners();
      return true;
    }
    if (h.by == 'free_pan' && _focusFrom != null && ws.freeEye) {
      final d = local - h.from, f = _focusFrom!, e = ws.eye;
      final yawRad = e[0] * math.pi / 180.0;
      final pitchRad = e[1] * math.pi / 180.0;
      final cy = math.cos(yawRad), sy = math.sin(yawRad);
      final cp = math.cos(pitchRad), sp = math.sin(pitchRad);
      // Match camera.cpp `working_view_shown` basis: right = R_y*R_x*(1,0,0), up = R_y*R_x*(0,1,0).
      final rx = cy, rz = -sy;
      final ux = sy * sp, uy = cp, uz = cy * sp;
      // Resolution & zoom exact 1:1 world units per screen pixel at the focus plane.
      final scale =
          2.0 *
          6.0 *
          e[2] *
          (12.0 / 45.0) /
          math.max(1.0, ws.composition.size.height * v.scale);
      ws.setView(
        StageViewKey.eye,
        _withEye(
          e,
          fx: f.fx + (-rx * d.dx + ux * d.dy) * scale,
          fy: f.fy + (uy * d.dy) * scale,
          fz: f.fz + (-rz * d.dx + uz * d.dy) * scale,
        ),
      );
      _drag.held = (from: h.from, moved: true, by: h.by);
      return true;
    }
    if (h.by == 'orbit' && _orbitFrom != null) {
      final d = local - h.from, o = _orbitFrom!;
      if (ws.freeEye) {
        ws.setView(
          StageViewKey.eye,
          _withEye(
            ws.eye,
            yaw: o.y - d.dx * .25,
            pitch: (o.x - d.dy * .25).clamp(-89.0, 89.0),
          ),
        );
        return true;
      }
      ws.live.update('rotate_y', o.y - d.dx * .25);
      ws.live.update('rotate_x', (o.x - d.dy * .25).clamp(-89.0, 89.0));
      _drag.held = (from: h.from, moved: true, by: 'orbit');
      notifyListeners();
      return true;
    }
    return false;
  }

  /// Forgets where the camera stood when the drag began, once the drag is over.
  void dragEnd() {
    _orbitFrom = null;
    _focusFrom = null;
  }

  /// Cancels an active camera drag, restoring 3D Edit View's starting eye angle or focus.
  void dragCancel() {
    flushDolly(keep: false);
    final ws = _stage.workspace;
    if (ws.freeEye && _orbitFrom != null) {
      ws.setView(
        StageViewKey.eye,
        _withEye(ws.eye, yaw: _orbitFrom!.y, pitch: _orbitFrom!.x),
      );
    } else if (ws.freeEye && _focusFrom != null) {
      ws.setView(
        StageViewKey.eye,
        _withEye(
          ws.eye,
          fx: _focusFrom!.fx,
          fy: _focusFrom!.fy,
          fz: _focusFrom!.fz,
        ),
      );
    }
    dragEnd();
  }

  @override
  void dispose() {
    flushDolly(keep: true);
    super.dispose();
  }
}
