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

/// Locks camera [cam] onto [targetId] (Z-target), resetting frame offset so the subject sits centered.
/// Keys `target` and offsets at the playhead when animating or already keyed, enabling smooth A->B transitions.
void cameraLockTarget(WorkspaceController ws, int cam, int targetId) {
  if (!projectOpen(ws) || cam == targetId) return;
  _putCameraValues(ws, cam, {
    'target': targetId.toDouble(),
    'x': 0,
    'y': 0,
    'z': 0,
  });
}

/// Releases Z-target on [cam] without jumping by converting the target's exact
/// world-space anchor into [cam]'s parent space in the engine.
void cameraReleaseTarget(WorkspaceController ws, int cam) {
  if (!projectOpen(ws)) return;
  if (cameraTargetOf(ws, cam) == null) return;
  final ticket = stageCameraReleaseTarget(ws, cam);
  if (ticket > 0) {
    ws.after(ticket, (done, _) {
      if (done) ws.reread();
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

/// Resets 3D look-in tilt/pan back to flat 0°/0° (pure Boxcam view).
void cameraResetTilt(WorkspaceController ws, int cam) {
  if (!projectOpen(ws)) return;
  _putCameraValues(ws, cam, {'rotate_x': 0, 'rotate_y': 0});
}

/// Aligns camera [cam]'s look-in angle (`rotate_y`, `rotate_x`, and zero `rotate` roll)
/// to face the current 3D View angle squarely, keeping frame size and position/Z-target intact.
void cameraAlignToView(WorkspaceController ws, int cam) {
  if (!projectOpen(ws) || !ws.freeEye) return;
  final yaw = ws.eye[0];
  final pitch = ws.eye[1].clamp(-89.0, 89.0);
  _putCameraValues(ws, cam, {'rotate_y': yaw, 'rotate_x': pitch, 'rotate': 0});
  ws.notice = 'Aligned frame to view (${yaw.round()}°, ${pitch.round()}°)';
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

  ({double distance, double reach, Offset middle})? _frameFrom; // Boxcam frame distance, reach and centre when corner resize started.
  ({double rotate, double angle, Offset middle})?
  _rollFrom; // Boxcam frame roll angle and centre when roll knob drag started.

  /// The camera the Camera tool acts on: the selected one, else the project's first.
  int? _cameraOf(WorkspaceController ws) =>
      stageCameraLayer(ws, _stage.selected);

  /// Click on a layer while using the Camera tool: locks onto it (Z-target), or releases if already locked onto it.
  void tapLayer(int? hitId) {
    final ws = _stage.workspace, cam = _cameraOf(ws);
    if (cam == null) {
      ws.notice = 'No camera — click + Camera';
      return;
    }
    if (hitId == null || hitId == cam) return;
    if (cameraTargetOf(ws, cam) == hitId) {
      cameraReleaseTarget(ws, cam);
      ws.notice = 'Camera target released';
    } else {
      cameraLockTarget(ws, cam, hitId);
      final name = ws.layers.where((l) => l.id == hitId).firstOrNull?.name;
      if (name != null) ws.notice = 'Camera locked on $name';
    }
  }

  /// Releases the active camera's target when Escape is pressed. Returns true if a target was released.
  bool releaseIfLocked() {
    final ws = _stage.workspace, cam = _cameraOf(ws);
    if (cam == null || cameraTargetOf(ws, cam) == null) return false;
    cameraReleaseTarget(ws, cam);
    ws.notice = 'Camera target released';
    return true;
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

  /// Starts the Camera tool's drag at [local]: pans the Boxcam frame by default (or orbits when Shift is held).
  /// With no camera in the project, nothing is held and a notice says so.
  void orbitDragStart(Offset local) {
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
      ws.notice = 'No camera — click + Camera';
      return;
    }
    final at = ws.frame / ws.composition.frameRate;
    ws.live.hold(cam);
    final pan =
        (_stage.tool.cameraDrag == 0) !=
        HardwareKeyboard.instance.isShiftPressed;
    if (pan) {
      // Pans the Boxcam frame directly in screen space without triggering Shift axis-lock.
      _drag.held = (from: local, moved: false, by: 'cam_pan');
      return;
    }
    _orbitFrom = (
      x: layerValue(ws, cam, 'rotate_x', at) ?? 0,
      y: layerValue(ws, cam, 'rotate_y', at) ?? 0,
    );
    _drag.held = (from: local, moved: false, by: 'orbit');
  }

  /// Starts a drag on a camera's Boxcam frame gizmo in 3D View and returns whether one was hit.
  /// - The top roll knob rotates the frame (roll).
  /// - A corner of the frame resizes the frame (sets distance, like Boxcam).
  /// - The frame centre (g[4]) or interior pans the frame.
  /// [wholeFrame] makes any point in the frame count as a hit, not only its handles.
  bool gizmoDragStart(
    StageViewport v,
    Offset local, {
    required bool wholeFrame,
  }) {
    final ws = _stage.workspace,
        scene = _stage.scene,
        at = ws.frame / ws.composition.frameRate;
    bool tryFrame(int id, List<Offset> frame, Offset? look, bool selected) {
      final rollKnob = cameraFrameRollKnob(frame);
      bool on(Offset? p, double reach) =>
          p != null && (p - local).distance <= reach;
      final String by;
      if (selected && on(rollKnob, 14) && look != null) {
        by = 'gizmo roll';
        final delta = local - look;
        _rollFrom = (
          rotate: layerValue(ws, id, 'rotate', at) ?? 0,
          angle: math.atan2(delta.dy, delta.dx),
          middle: look,
        );
      } else if (selected && frame.any((p) => on(p, 14)) && look != null) {
        by = 'gizmo frame';
        _frameFrom = (
          distance: layerValue(ws, id, 'distance', at) ?? 1,
          reach: math.max((local - look).distance, 1.0),
          middle: look,
        );
      } else if (((selected || wholeFrame) && on(look, 12)) ||
          (wholeFrame &&
              frame.length == 4 &&
              (Path()..addPolygon(frame, true)).contains(local))) {
        by = 'place';
      } else {
        return false;
      }
      ws.live.hold(id);
      ws.select(id);
      _drag.held = (from: local, moved: false, by: by == 'place' ? null : by);
      return true;
    }

    for (final id in scene.gizmos.keys) {
      final g = [
        for (final p in scene.gizmo(id)) p == null ? null : v.toScreen(p),
      ];
      if (g.length < 5) continue;
      final frame = [g[0], g[1], g[2], g[3]].nonNulls.toList();
      if (tryFrame(id, frame, g[4], _stage.selected == id)) return true;
    }
    // In camera-through view, the composition rect itself is the Boxcam frame while in camera mode.
    // Only grab corner/roll handles here (never steal center layer picks or Orbit interior drags).
    if (scene.gizmos.isEmpty) {
      final cam = _cameraOf(ws);
      final camMode =
          _stage.tool.make == 'camera' ||
          (_stage.selected != null && _stage.selected == cam);
      if (cam != null && camMode) {
        final comp = v.compositionRect;
        final frame = [
          comp.topLeft,
          comp.topRight,
          comp.bottomRight,
          comp.bottomLeft,
        ];
        final allowInterior = wholeFrame && _stage.tool.cameraDrag == 0;
        final rollKnob = cameraFrameRollKnob(frame);
        bool on(Offset? p, double reach) =>
            p != null && (p - local).distance <= reach;
        if (on(rollKnob, 14) ||
            frame.any((p) => on(p, 14)) ||
            (allowInterior &&
                (Path()..addPolygon(frame, true)).contains(local))) {
          flushDolly();
          if (tryFrame(cam, frame, comp.center, true)) return true;
        }
      }
    }
    return false;
  }

  /// Carries a camera drag on to [local].
  /// Returns false, having done nothing, when the drag in progress is not an orbit or a gizmo's.
  bool dragUpdate(Offset local) {
    final h = _drag.held, ws = _stage.workspace;
    if (h == null || !projectOpen(ws)) return false;
    if (h.by == 'gizmo roll' && _rollFrom != null) {
      final r = _rollFrom!;
      final now = local - r.middle;
      final deltaDeg = (math.atan2(now.dy, now.dx) - r.angle) * 180 / math.pi;
      var next = r.rotate - deltaDeg;
      if (HardwareKeyboard.instance.isShiftPressed) {
        next = (next / 15.0).round() * 15.0;
      }
      ws.live.update('rotate', next);
      _drag.held = (from: h.from, moved: true, by: h.by);
      notifyListeners();
      return true;
    }
    if (h.by == 'gizmo frame' && _frameFrom != null) {
      // Larger Boxcam frame = larger distance (zoom out); smaller frame = smaller distance (zoom in).
      final f = _frameFrom!;
      final next = (f.distance * (local - f.middle).distance / f.reach).clamp(
        .05,
        100.0,
      );
      ws.live.update('distance', next);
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
      final scale = e[2] * 0.0035;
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
    _frameFrom = null;
    _rollFrom = null;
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
