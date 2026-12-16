// World-space top-down (XZ) radar model for the Depth panel: camera pose, FOV/DOF, Boxcam frame, and 3D slabs.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show cameraTargetOf;
import 'package:motolii/workspace/state/document/document_reads.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageCameraLayer;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// Default reach of the focus slider and radar distance readout, in canvas points.
const depthZMax = 3000.0;

/// Stage-unit distance from camera eye to Boxcam frame when `distance == 1` (matches kStageBack in camera.cpp).
const _stageBack = 6.0;

/// Active camera optics and world-space XZ pose read from the document.
class DepthLens {
  double focal = 45, focus = 1120, fstop = 22;
  double eyeX = 0, eyeY = 0, eyeZ = _stageBack;
  double lookX = 0, lookY = 0, lookZ = 0;
  double yaw = 0, pitch = 0, distance = 1.0, point = 1.0;
  bool autoFocus = true;
  bool dofEnabled = false;
  bool ortho = false;
  int? target;
  int? lockTarget;

  // Matches engine/document/evaluate/camera.cpp: 24 mm sensor height, half = 12 mm.
  double get fov => 2 * math.atan(12 / math.max(focal, 1.0));

  /// Forward unit vector in XZ (from eye toward look).
  (double, double) get forward => (-math.sin(yaw), -math.cos(yaw));

  /// Full 3D forward unit vector matching camera.cpp R_y(yaw) * R_x(pitch) * (0,0,-1).
  (double, double, double) get forward3d => (
    -math.sin(yaw) * math.cos(pitch),
    math.sin(pitch),
    -math.cos(yaw) * math.cos(pitch),
  );

  /// Right unit vector in XZ (perpendicular to forward).
  (double, double) get right => (math.cos(yaw), -math.sin(yaw));

  /// Camera-to-frame distance in stage units.
  double get frameDepth => _stageBack * distance;

  /// Focus distance in stage units along the view direction.
  double get focusUnits => point > 0 ? focus / point : _stageBack;

  /// Thin-lens depth of field in canvas points (1 canvas px = 4 mm, CoC = 0.03 mm).
  ({double near, double far}) get dof {
    const c = .03, k = 4.0;
    final f = math.max(focal, 1.0);
    final s = math.max(focus * k, f + 1.0), h = f * f / (fstop * c) + f;
    final denom = math.max(h + s - 2 * f, 1e-3);
    final near = s * (h - f) / denom,
        far = s >= h ? double.infinity : s * (h - f) / math.max(h - s, 1e-3);
    return (near: near / k, far: far / k);
  }
}

final depthLenses = Expando<DepthLens>();

/// Active camera layer for the Depth radar: selected camera if one is selected,
/// else the active visible camera at the current playhead.
Layer? activeDepthCamera(WorkspaceController ws) {
  final id = stageCameraLayer(ws, ws.selected);
  if (id == null) return null;
  return ws.layers.where((e) => e.id == id).firstOrNull;
}

double _liveOrStored(
  WorkspaceController ws,
  int id,
  String prop,
  double at,
  double fallback,
) => layerValueOrShown(ws, id, prop, at) ?? fallback;

/// Reads the active camera's world-space XZ pose and lens optics at the current playhead time into [lens].
/// Returns null when the document has no camera.
({int camera, double eye, double point})? depthLensOf(
  WorkspaceController ws,
  DepthLens lens,
) {
  final cam = activeDepthCamera(ws);
  if (!projectOpen(ws) || cam == null) return null;
  final t = cam.id,
      at = ws.frame / ws.composition.frameRate,
      p = documentPoint(ws) ?? 1.0;

  final lockId = cameraTargetOf(ws, t);
  double tx = 0, ty = 0, tz = 0;
  if (lockId != null &&
      lockId != t &&
      layerWord(ws, lockId, 'kind').isNotEmpty) {
    tx = _liveOrStored(ws, lockId, 'x', at, 0);
    ty = _liveOrStored(ws, lockId, 'y', at, 0);
    tz = _liveOrStored(ws, lockId, 'z', at, 0);
  }
  final lx = tx + _liveOrStored(ws, t, 'x', at, 0),
      ly = ty + _liveOrStored(ws, t, 'y', at, 0),
      lz = tz + _liveOrStored(ws, t, 'z', at, 0),
      dist = _liveOrStored(ws, t, 'distance', at, 1.0).clamp(0.05, 100.0),
      yawRad = _liveOrStored(ws, t, 'rotate_y', at, 0.0) * math.pi / 180.0,
      pitchRad = _liveOrStored(ws, t, 'rotate_x', at, 0.0) * math.pi / 180.0;

  // Matches doc_view_camera_of: eye = look + R_y(yaw) * R_x(pitch) * (0, 0, kStageBack * dist).
  final horiz = _stageBack * dist * math.cos(pitchRad);
  final ex = lx + horiz * math.sin(yawRad),
      ey = ly - _stageBack * dist * math.sin(pitchRad),
      ez = lz + horiz * math.cos(yawRad);

  final eyePx = _stageBack * dist * p;
  final persp = _liveOrStored(ws, t, 'perspective', at, 50.0).clamp(0.0, 100.0);
  final pNorm = persp / 100.0;
  final perspScale = pNorm <= 0.005
      ? 0.0
      : (pNorm <= 0.5 ? pNorm / 0.5 : math.pow(pNorm / 0.5, 2.0).toDouble());
  final derivedFocal = perspScale <= 0.0 ? 45.0 : (45.0 / perspScale);
  final dblur = _liveOrStored(ws, t, 'depth_blur', at, 0.0).clamp(0.0, 100.0);
  final stop = dblur > 1e-4
      ? (1.0 / math.max((dblur / 100.0) * 1.4, 1e-4))
      : _liveOrStored(ws, t, 'aperture', at, 0);
  final rawFocus = _liveOrStored(ws, t, 'focus', at, 0);
  final isOrtho =
      persp <= 0.5 || layerWord(ws, t, 'projection') == 'orthographic';

  lens
    ..point = p
    ..eyeX = ex
    ..eyeY = ey
    ..eyeZ = ez
    ..lookX = lx
    ..lookY = ly
    ..lookZ = lz
    ..yaw = yawRad
    ..pitch = pitchRad
    ..distance = dist
    ..lockTarget = lockId
    ..ortho = isOrtho
    ..focal = derivedFocal > 0 ? derivedFocal : 45.0
    ..dofEnabled = stop > 0
    ..fstop = stop > 0 ? stop : 22
    ..autoFocus = rawFocus <= 0
    ..focus = rawFocus > 0 ? rawFocus * p : eyePx;
  return (camera: t, eye: eyePx, point: p);
}

/// Inverse of the Boxcam perspective curve in [depthLensOf]: maps an equivalent
/// 35mm focal length (mm) back to the `perspective` percentage (0..100).
double focalToPerspective(double focal) {
  final scale = 45.0 / focal.clamp(1.0, 400.0);
  final pNorm = scale <= 1.0 ? scale * 0.5 : math.sqrt(scale) * 0.5;
  return (pNorm * 100.0).clamp(0.0, 100.0);
}

/// One spatial (3D / 2.5D) layer plotted on the world XZ radar.
typedef DepthSlab = ({
  int id,
  String name,
  Color tone,
  double x,
  double z,
  double yaw,
  double widthUnits,
  double depthPx,
});

/// Returns world-space XZ slabs for all spatial (non-2D, non-camera, non-audio) layers at the current playhead time.
List<DepthSlab> depthSlabsOf(WorkspaceController ws, DepthLens lens) {
  if (!projectOpen(ws)) return const [];
  final at = ws.frame / ws.composition.frameRate, p = documentPoint(ws) ?? 1.0;
  final frame = ws.frame;
  final (fx, fy, fz) = lens.forward3d;
  final out = <DepthSlab>[];
  for (final l in ws.layers) {
    if (l.hidden || frame < l.inF || frame >= l.outF) continue;
    if (l.kind == LayerKind.camera ||
        l.kind == LayerKind.audio ||
        l.kind == LayerKind.light ||
        l.kind == LayerKind.environment ||
        l.kind == LayerKind.group) {
      continue;
    }
    final kind = layerWord(ws, l.id, 'kind');
    if (kind == 'camera' ||
        kind == 'audio' ||
        kind == 'light' ||
        kind == 'environment') {
      continue;
    }
    // 2D layers always stick to the viewing camera and have no fixed world position on the radar.
    if (layerWord(ws, l.id, 'space') == '2d') continue;
    final x = _liveOrStored(ws, l.id, 'x', at, 0.0);
    final y = _liveOrStored(ws, l.id, 'y', at, 0.0);
    final z = _liveOrStored(ws, l.id, 'z', at, 0.0);
    final yaw = _liveOrStored(ws, l.id, 'rotate_y', at, 0.0) * math.pi / 180.0;
    final scaleX = _liveOrStored(ws, l.id, 'scale_x', at, 1.0).abs();
    final widthUnits = math.max(0.35, scaleX * 1.4);
    final depthUnits =
        (x - lens.eyeX) * fx + (y - lens.eyeY) * fy + (z - lens.eyeZ) * fz;
    out.add((
      id: l.id,
      name: l.name,
      tone: layerKindColor(l.kind),
      x: x,
      z: z,
      yaw: yaw,
      widthUnits: widthUnits,
      depthPx: depthUnits * p,
    ));
  }
  return out;
}
