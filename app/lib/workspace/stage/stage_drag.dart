// Dragging on the stage: layer/handle/crop grabs, edge snapping, and guides.
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart' show HardwareKeyboard;

import 'package:motolii/widgets/gestures.dart';
import 'package:motolii/widgets/picks.dart' show clickKeys;
import 'package:motolii/workspace/stage/draw_tools.dart' show snapAngle45;
import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/art_scene.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;

/// `by`: the handle name, or null for a whole-layer move.
typedef StageHold = ({Offset from, bool moved, String? by});

/// An equal-spacing smart guide between two neighboring bounds along one axis.
typedef SnapGap = ({
  bool horizontal,
  double from,
  double to,
  double at,
  double size,
});

class StageDrag extends ChangeNotifier {
  StageDrag(this._stage);

  final StageContext _stage;

  StageHold? held;

  String? get heldGrip => _heldGrip;
  String? _heldGrip;
  // Immutable start snapshots so async handle/crop refreshes never compound mid-drag.
  ({List<Offset> corners, List<double> crop, Offset handleAt})? _cropStart;
  Offset? _edgeAxis;
  Offset? _gizmoAxis;
  double _gizmoStartVal = 0.0;

  // Edges/centre and equal-spacing targets collected on drag start so holding ⌘
  // mid-drag activates snapping immediately.
  ({
    Rect box,
    List<(double, double)> xs,
    List<(double, double)> ys,
    List<Rect> others,
  })?
  _snapTo;

  (double?, double?) get met => _met;
  (double?, double?) _met = (null, null);

  List<SnapGap> get gaps => _gaps;
  List<SnapGap> _gaps = const [];

  /// Screen position and visual radius of the active proportional falloff ring while dragging a path point.
  ({Offset center, double radius})? get falloffRing =>
      held?.by == 'point' && _pointCenter != null && _pointFalloff > 1e-3
      ? (center: _pointCenter!, radius: _pointFalloff * _pointExtent)
      : null;
  Offset? _pointCenter;
  double _pointFalloff = 0.35;
  double _pointExtent = 0;

  /// Adjusts `path_falloff` live with the scroll wheel during a path-point drag (Blender Proportional Editing style).
  void adjustPointFalloff(StageViewport v, double wheelDy, Offset lastLocal) {
    final ws = _stage.workspace;
    if (held?.by != 'point' || !stageConnected(ws)) return;
    _pointFalloff = (_pointFalloff - wheelDy * 0.0012).clamp(0.0, 1.0);
    stageUpdateDrag(ws, 'path_falloff', _pointFalloff);
    dragUpdate(v, lastLocal);
  }

  // A guide pulled from a ruler or dragged. Released over its ruler → deleted.
  ({String axis, double? was})? _pulling;

  bool get isPullingGuide => _pulling != null;

  Rect _bounds(ArtBox b) {
    final p = b.corners;
    return p
        .skip(1)
        .fold(
          Rect.fromPoints(p[0], p[0]),
          (r, q) => r.expandToInclude(Rect.fromPoints(q, q)),
        );
  }

  /// Collects snap targets. Layers in the same parent chain are excluded.
  void _snapFrom(int id) {
    final boxes = _stage.scene.boxes, ws = _stage.workspace;
    final grabbed = boxes[id];
    if (grabbed == null || !stageConnected(ws)) {
      return _snapTo = null;
    }
    final mine = stageOutermost(ws, id), c = ArtGeometry.comp;
    final xs = <(double, double)>[(0, c.width)],
        ys = <(double, double)>[(0, c.height)];
    final others = <Rect>[];
    for (final g in _stage.scene.guidesX) {
      xs.add((g, g));
    }
    for (final g in _stage.scene.guidesY) {
      ys.add((g, g));
    }
    for (final MapEntry(:key, :value) in boxes.entries) {
      if (stageOutermost(ws, key) == mine) continue;
      final r = _bounds(value);
      others.add(r);
      xs.add((r.left, r.right));
      ys.add((r.top, r.bottom));
    }
    _snapTo = (box: _bounds(grabbed), xs: xs, ys: ys, others: others);
  }

  /// Snaps [by] to edges/centres and equal-spacing gaps when magnet is active
  /// (⌘+drag by default; ⌘ temporarily inverts when Snap option is toggled on).
  Offset _snapped(Offset by, double s, {int axis = 0}) {
    final to = _snapTo;
    final keys = HardwareKeyboard.instance;
    final cmd = keys.isMetaPressed || keys.isControlPressed;
    final active = _stage.tool.snap ? !cmd : cmd;
    if (to == null || !active) {
      _met = (null, null);
      _gaps = const [];
      return by;
    }
    final tol = Gestures.snapStage / s;

    (double, double?, List<SnapGap>) snapAxis({
      required bool horizontal,
      required double d,
      required Rect moved,
      required List<(double, double)> lines,
    }) {
      final lo = horizontal ? to.box.left : to.box.top;
      final size = horizontal ? to.box.width : to.box.height;
      double? bestDiff;
      double? bestLine;
      List<SnapGap> bestGaps = const [];

      for (final (a, b) in lines) {
        for (final line in [a, (a + b) / 2, b]) {
          for (final mine in [lo + d, lo + d + size / 2, lo + d + size]) {
            final diff = line - mine;
            if (diff.abs() <= tol &&
                (bestDiff == null || diff.abs() < bestDiff.abs())) {
              bestDiff = diff;
              bestLine = line;
              bestGaps = const [];
            }
          }
        }
      }

      // Equal-spacing (distribution) smart guides along this axis, filtering
      // peers that overlap along the perpendicular band (or all if none do).
      double pLo(Rect r) => horizontal ? r.top : r.left;
      double pHi(Rect r) => horizontal ? r.bottom : r.right;
      double aLo(Rect r) => horizontal ? r.left : r.top;
      double aHi(Rect r) => horizontal ? r.right : r.bottom;
      bool overlapsPerp(Rect a, Rect b) =>
          math.min(pHi(a), pHi(b)) - math.max(pLo(a), pLo(b)) > -24.0;
      double midPerp(Rect a, Rect b) {
        final o0 = math.max(pLo(a), pLo(b));
        final o1 = math.min(pHi(a), pHi(b));
        return o1 >= o0
            ? (o0 + o1) / 2
            : (pLo(a) + pHi(a) + pLo(b) + pHi(b)) / 4;
      }

      final peers = [
        for (final r in to.others)
          if (overlapsPerp(r, moved)) r,
      ]..sort((a, b) => aLo(a).compareTo(aLo(b)));

      if (peers.length >= 2) {
        final mLo = lo + d, mHi = lo + d + size;
        // 1. Center between two neighboring peers (equal left & right gaps).
        for (var i = 0; i + 1 < peers.length; i++) {
          final a = peers[i], b = peers[i + 1];
          final span = aLo(b) - aHi(a);
          if (span < size + 2) continue;
          if (mLo < aHi(a) - tol || mHi > aLo(b) + tol) continue;
          final gap = (span - size) / 2;
          final targetLo = aHi(a) + gap;
          final diff = targetLo - mLo;
          if (diff.abs() <= tol &&
              (bestDiff == null || diff.abs() < bestDiff.abs())) {
            final snappedRect = horizontal
                ? Rect.fromLTWH(targetLo, moved.top, size, moved.height)
                : Rect.fromLTWH(moved.left, targetLo, moved.width, size);
            bestDiff = diff;
            bestLine = null;
            bestGaps = [
              (
                horizontal: horizontal,
                from: aHi(a),
                to: targetLo,
                at: midPerp(a, snappedRect),
                size: gap,
              ),
              (
                horizontal: horizontal,
                from: targetLo + size,
                to: aLo(b),
                at: midPerp(snappedRect, b),
                size: gap,
              ),
            ];
          }
        }
        // 2. Duplicate an existing gap between an adjacent peer pair (A, B).
        for (var i = 0; i + 1 < peers.length; i++) {
          final a = peers[i], b = peers[i + 1];
          final gap = aLo(b) - aHi(a);
          if (gap <= 1) continue;
          // Place dragged object immediately after B by `gap`.
          final afterLo = aHi(b) + gap;
          final afterDiff = afterLo - mLo;
          if (afterDiff.abs() <= tol &&
              (bestDiff == null || afterDiff.abs() < bestDiff.abs())) {
            final snappedRect = horizontal
                ? Rect.fromLTWH(afterLo, moved.top, size, moved.height)
                : Rect.fromLTWH(moved.left, afterLo, moved.width, size);
            bestDiff = afterDiff;
            bestLine = null;
            bestGaps = [
              (
                horizontal: horizontal,
                from: aHi(a),
                to: aLo(b),
                at: midPerp(a, b),
                size: gap,
              ),
              (
                horizontal: horizontal,
                from: aHi(b),
                to: afterLo,
                at: midPerp(b, snappedRect),
                size: gap,
              ),
            ];
          }
          // Place dragged object immediately before A by `gap`.
          final beforeLo = aLo(a) - gap - size;
          final beforeDiff = beforeLo - mLo;
          if (beforeDiff.abs() <= tol &&
              (bestDiff == null || beforeDiff.abs() < bestDiff.abs())) {
            final snappedRect = horizontal
                ? Rect.fromLTWH(beforeLo, moved.top, size, moved.height)
                : Rect.fromLTWH(moved.left, beforeLo, moved.width, size);
            bestDiff = beforeDiff;
            bestLine = null;
            bestGaps = [
              (
                horizontal: horizontal,
                from: beforeLo + size,
                to: aLo(a),
                at: midPerp(snappedRect, a),
                size: gap,
              ),
              (
                horizontal: horizontal,
                from: aHi(a),
                to: aLo(b),
                at: midPerp(a, b),
                size: gap,
              ),
            ];
          }
        }
      }

      return bestDiff == null
          ? (d, null, const [])
          : (d + bestDiff, bestLine, bestGaps);
    }

    final moved = to.box.shift(by);
    final (x, mx, gx) = axis == 2
        ? (by.dx, null, const <SnapGap>[])
        : snapAxis(horizontal: true, d: by.dx, moved: moved, lines: to.xs);
    final movedX = to.box.shift(Offset(x, by.dy));
    final (y, my, gy) = axis == 1
        ? (by.dy, null, const <SnapGap>[])
        : snapAxis(horizontal: false, d: by.dy, moved: movedX, lines: to.ys);
    _met = (mx, my);
    _gaps = [...gx, ...gy];
    return Offset(x, y);
  }

  /// Starts pulling a guide from a ruler or grabbing an existing one.
  bool guideDragStart(StageViewport v, Offset local) {
    final ws = _stage.workspace;
    if (!stageConnected(ws)) return false;
    final at = v.toComposition(local), tol = 4 / v.scale;
    if (local.dy < v.area.top || local.dx < v.area.left) {
      _pulling = (axis: local.dy < v.area.top ? 'y' : 'x', was: null);
      return true;
    }
    for (final (axis, g) in stageGuides(ws)) {
      if (((axis == 'x' ? at.dx : at.dy) - g).abs() > tol) continue;
      _pulling = (axis: axis, was: g);
      return true;
    }
    return false;
  }

  /// Releases a guide. Dropped on the ruler → deleted; on the canvas → saved.
  void guideDragEnd(StageViewport v, Offset local) {
    final p = _pulling, ws = _stage.workspace;
    _pulling = null;
    if (p == null || !stageConnected(ws)) return;
    final over = p.axis == 'y' ? local.dy < v.area.top : local.dx < v.area.left,
        at = v.toComposition(local);
    // Group the guide changes into one undo step.
    stageBeginUndoStep(ws);
    if (p.was != null) {
      stageGuide(ws, axis: p.axis, number: p.was!, word: 'off');
    }
    if (!over) {
      stageGuide(
        ws,
        axis: p.axis,
        number: ((p.axis == 'x' ? at.dx : at.dy)).roundToDouble(),
      );
    }
    ws.after(stageEndUndoStep(ws));
  }

  void guideDragCancel() {
    _pulling = null;
  }

  /// Finds a handle or path point near [local] without starting a drag.
  (String, String?)? _findHandle(StageViewport v, Offset local) {
    final ws = _stage.workspace;
    final picked = _stage.selected;
    if (!stageConnected(ws) || picked == null) return null;
    String? by, grip;
    var near = 8.0;
    if (_stage.editingPath) {
      for (final p in [
        ...stagePathPoints(ws, picked),
        for (final (h, _) in stagePathHandles(ws, picked)) h,
      ]) {
        final d = (v.toScreen(p) - local).distance;
        if (d > near) continue;
        near = d;
        by = 'point';
        grip = null;
      }
    } else {
      final handles = _stage.handles;
      final c0 = handles['corner 0'];
      final c1 = handles['corner 1'];
      final c3 = handles['corner 3'];
      final body = handles['body'];
      // On tiny layers, prioritize whole-layer body movement near the center over cramped handles.
      final tiny =
          c0 != null &&
          c1 != null &&
          c3 != null &&
          math.min((c1 - c0).distance, (c3 - c0).distance) < 24.0;
      if (tiny && body != null && (body - local).distance <= 6.0) {
        return null;
      }
      final alt = HardwareKeyboard.instance.isAltPressed;
      final b = ArtGeometry.boxOf(_stage.scene, picked);
      if (_stage.tool.gizmo && b != null && _stage.crop.length != 4) {
        final g = gizmoGeometry(v.toScreen, b);
        double distToSeg(Offset p, Offset a, Offset b) {
          final ab = b - a;
          final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
          if (len2 < 1e-6) return (p - a).distance;
          final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(
            0.0,
            1.0,
          );
          return (p - (a + ab * t)).distance;
        }

        final dx = distToSeg(local, g.origin + g.xAxis * 10, g.xTip);
        final dy = distToSeg(local, g.origin + g.yAxis * 10, g.yTip);
        if (dx <= 9.0 && dx <= dy) {
          return ('gizmo_x', 'gizmo x');
        }
        if (dy <= 9.0) {
          return ('gizmo_y', 'gizmo y');
        }
        if (stageWord(ws, picked, 'space') != '2d') {
          final g3 = gizmo3dGeometry(v.toScreen, b);
          if ((local - g3.zTip).distance <= 10.0 ||
              distToSeg(local, g3.origin + const Offset(-7, 7), g3.zTip) <=
                  7.0) {
            return ('gizmo_z', 'gizmo z');
          }
          final rel = local - g3.origin;
          final pitchNorm =
              (rel.dx / g3.minorR) * (rel.dx / g3.minorR) +
              (rel.dy / g3.majorR) * (rel.dy / g3.majorR);
          if ((local - g3.pitchTip).distance <= 9.0 ||
              (pitchNorm - 1.0).abs() <= 0.34) {
            return ('gizmo_pitch', 'gizmo pitch');
          }
          final yawNorm =
              (rel.dx / g3.majorR) * (rel.dx / g3.majorR) +
              (rel.dy / g3.minorR) * (rel.dy / g3.minorR);
          if ((local - g3.yawTip).distance <= 9.0 ||
              (yawNorm - 1.0).abs() <= 0.34) {
            return ('gizmo_yaw', 'gizmo yaw');
          }
        }
        final ringDelta = ((local - g.origin).distance - g.ringRadius).abs();
        if (ringDelta <= 7.0) {
          return ('turn', 'gizmo rot');
        }
      }
      for (final MapEntry(:key, :value) in handles.entries) {
        final kind = switch (key.split(' ').first) {
          'corner' => 'scale',
          'side' => 'edge',
          'turn' => 'turn',
          'anchor' => 'pivot',
          'crop' => key,
          _ => null,
        };
        if (kind == null) continue;
        // Prevent grabbing a centered anchor by accident during normal center drags; hold Alt or press D (Pivot Mode) to grab it.
        if (kind == 'pivot' &&
            !alt &&
            !_stage.tool.pivotMode &&
            body != null &&
            (value - body).distance <= 14.0) {
          continue;
        }
        final tol = kind == 'pivot' && _stage.tool.pivotMode ? 16.0 : near;
        final d = (value - local).distance;
        if (d > tol) continue;
        near = math.min(near, d);
        by = kind;
        grip = key;
      }
      // Just outside a corner the drag rotates (14.58 px zone).
      for (var i = 0; by == null && handles.containsKey('turn') && i < 4; i++) {
        final (c, a, b) = (
          handles['corner $i'],
          handles['corner ${(i + 1) % 4}'],
          handles['corner ${(i + 3) % 4}'],
        );
        if (c == null ||
            a == null ||
            b == null ||
            (c - a).distance < 1 ||
            (c - b).distance < 1) {
          continue;
        }
        final p = local - c,
            u = (c - a) / (c - a).distance,
            w = (c - b) / (c - b).distance,
            s = p.dx * u.dx + p.dy * u.dy,
            r = p.dx * w.dx + p.dy * w.dy;
        if (s >= 0 && r >= 0 && s <= 14.58 && r <= 14.58) {
          (by, grip) = ('turn', 'turn');
        }
      }
    }
    return by == null ? null : (by, grip);
  }

  /// Whether [local] sits on a handle, path point, ruler, or guide.
  bool hasHandleOrGuideAt(StageViewport v, Offset local) {
    if (_findHandle(v, local) != null) return true;
    if (local.dy < v.area.top || local.dx < v.area.left) return true;
    final ws = _stage.workspace;
    if (!stageConnected(ws)) return false;
    final at = v.toComposition(local), tol = 4 / v.scale;
    for (final (axis, g) in stageGuides(ws)) {
      if (((axis == 'x' ? at.dx : at.dy) - g).abs() <= tol) return true;
    }
    return false;
  }

  /// Grabs a handle or path point near [local]. Returns whether one was found.
  bool handleDragStart(StageViewport v, Offset local) {
    final ws = _stage.workspace;
    final picked = _stage.selected;
    if (stageConnected(ws) && picked != null) {
      final found = _findHandle(v, local);
      final by = found?.$1;
      final grip = found?.$2;
      if (by != null) {
        final peers =
            (by == 'scale' ||
                    by == 'edge' ||
                    by == 'turn' ||
                    by == 'gizmo_x' ||
                    by == 'gizmo_y' ||
                    by == 'gizmo_pitch' ||
                    by == 'gizmo_yaw' ||
                    by == 'gizmo_z') &&
                ws.many.length > 1 &&
                ws.many.contains(picked)
            ? [
                for (final other in ws.many)
                  if (other != picked) other,
              ]
            : const <int>[];
        ws.live.hold(picked, peers: peers);
        // Canvas coordinates, which is what the engine expects.
        final at = v.toComposition(local);
        stageUpdateDrag(ws, 'grip', at.dx, at.dy);
        if (ws.playing) ws.playing = false;
        held = (from: local, moved: false, by: by);
        _cropStart = by.startsWith('crop ')
            ? (
                corners: [
                  for (var i = 0; i < 4; i++)
                    _stage.handles['corner $i'] ?? Offset.zero,
                ],
                crop: List<double>.of(_stage.crop),
                handleAt: _stage.handles[by] ?? local,
              )
            : null;
        _edgeAxis = null;
        _gizmoAxis = null;
        _gizmoStartVal = switch (by) {
          'gizmo_pitch' =>
            stageValue(ws, picked, 'rotate_x', stageNow(ws)) ?? 0,
          'gizmo_yaw' => stageValue(ws, picked, 'rotate_y', stageNow(ws)) ?? 0,
          'gizmo_z' => stageValue(ws, picked, 'z', stageNow(ws)) ?? 0,
          _ => 0.0,
        };
        if ((by == 'gizmo_x' || by == 'gizmo_y') &&
            ArtGeometry.boxOf(_stage.scene, picked) != null) {
          final b = ArtGeometry.boxOf(_stage.scene, picked)!;
          final raw = by == 'gizmo_x'
              ? (b.corners[1] - b.corners[0])
              : (b.corners[3] - b.corners[0]);
          _gizmoAxis = raw.distance < 1e-4
              ? (by == 'gizmo_x' ? const Offset(1, 0) : const Offset(0, 1))
              : raw / raw.distance;
        }
        if (by == 'edge' && grip != null) {
          final gAt = _stage.handles[grip],
              across = _stage
                  .handles['side ${(int.parse(grip.substring(5)) + 2) % 4}'];
          if (gAt != null && across != null && (gAt - across).distance > 1) {
            _edgeAxis = (gAt - across) / (gAt - across).distance;
          }
        }
        if (by == 'point') {
          _pointFalloff =
              (stageValue(ws, picked, 'path_falloff', stageNow(ws)) ?? 0.35)
                  .clamp(0.0, 1.0);
          final pts = [
            for (final p in stagePathPoints(ws, picked)) v.toScreen(p),
          ];
          var perimeter = 0.0;
          for (var i = 1; i < pts.length; i++) {
            perimeter += (pts[i] - pts[i - 1]).distance;
          }
          if (pts.length > 2) perimeter += (pts.first - pts.last).distance;
          _pointExtent = math.max(36.0, perimeter * 0.25);
          _pointCenter = local;
          notifyListeners();
        }
        if (grip != _heldGrip) {
          _heldGrip = grip;
          notifyListeners();
        }
        return true;
      }
    }
    return false;
  }

  /// Grabs the whole layer and selects it, preserving multi-selection when grabbing an already picked layer.
  void layerDragStart(int id, Offset local) {
    final ws = _stage.workspace;
    if (!stageConnected(ws)) return;
    final mods = clickKeys();
    if (ws.many.length > 1 && ws.many.contains(id)) {
      if (ws.selected != id) {
        applyLayerSelection(
          ws,
          ws.many,
          primary: id,
          lead: ws.selection.lead ?? id,
          inOrder: ws.manyInOrder,
        );
      }
    } else if ((mods.add || mods.span) && ws.many.isNotEmpty) {
      applyLayerSelection(
        ws,
        {...ws.many, id},
        primary: id,
        lead: id,
        inOrder: ws.manyInOrder,
      );
    } else {
      applyLayerSelection(ws, [id], lead: id);
    }
    final peers = ws.many.length > 1 && ws.many.contains(id)
        ? [
            for (final other in ws.many)
              if (other != id) other,
          ]
        : const <int>[];
    ws.live.hold(id, peers: peers);
    if (ws.playing) ws.playing = false;
    if (_stage.tool.pivotMode && ws.selected == id) {
      held = (from: local, moved: false, by: 'pivot');
      _heldGrip = 'anchor';
      notifyListeners();
      return;
    }
    held = (from: local, moved: false, by: null);
    _snapFrom(id);
  }

  void dragUpdate(StageViewport v, Offset local) {
    final h = held, ws = _stage.workspace;
    if (h == null || !stageConnected(ws)) return;
    final all = (local - h.from) / v.scale; // Screen pixels to canvas points.
    if (h.by case final way? when way.startsWith('crop c')) {
      // A crop corner moves its two sides at once from the drag-start snapshot.
      final corner =
              int.parse(
                way.substring(6),
              ), // 0..3: top-left, top-right, bottom-right, bottom-left
          snap = _cropStart;
      if (snap != null && snap.crop.length == 4) {
        final c = snap.corners,
            crop = snap.crop,
            w = c[1] - c[0],
            hgt = c[3] - c[0],
            wlen = math.max(1.0, w.distance),
            hlen = math.max(1.0, hgt.distance),
            wdir = w / wlen,
            hdir = hgt / hlen,
            at = snap.handleAt,
            overW =
                ((local - at).dx * wdir.dx + (local - at).dy * wdir.dy) / wlen,
            overH =
                ((local - at).dx * hdir.dx + (local - at).dy * hdir.dy) / hlen,
            leftSide = corner == 0 || corner == 3,
            topSide = corner == 0 || corner == 1,
            hIdx = leftSide ? 0 : 2,
            vIdx = topSide ? 1 : 3;
        stageUpdateDrag(
          ws,
          cropSides[hIdx],
          (crop[hIdx] + (leftSide ? overW : -overW)).clamp(
            0.0,
            math.max(0.0, .95 - crop[(hIdx + 2) % 4]),
          ),
        );
        stageUpdateDrag(
          ws,
          cropSides[vIdx],
          (crop[vIdx] + (topSide ? overH : -overH)).clamp(
            0.0,
            math.max(0.0, .95 - crop[(vIdx + 2) % 4]),
          ),
        );
      }
      held = (from: h.from, moved: true, by: way);
      notifyListeners();
      return;
    }
    if (h.by case final way? when way.startsWith('crop ')) {
      final side = int.parse(way.substring(5)), snap = _cropStart;
      if (snap != null && snap.crop.length == 4) {
        final c = snap.corners,
            crop = snap.crop,
            across = side.isEven ? c[1] - c[0] : c[3] - c[0],
            len = math.max(1.0, across.distance),
            dir = across / len * (side < 2 ? 1.0 : -1.0),
            at = snap.handleAt,
            inBy = ((local - at).dx * dir.dx + (local - at).dy * dir.dy) / len;
        stageUpdateDrag(
          ws,
          cropSides[side],
          (crop[side] + inBy).clamp(
            0.0,
            math.max(0.0, .95 - crop[(side + 2) % 4]),
          ),
        );
      }
      held = (from: h.from, moved: true, by: way);
      notifyListeners();
      return;
    }
    if (h.by == 'gizmo_pitch' || h.by == 'gizmo_yaw' || h.by == 'gizmo_z') {
      final delta = local - h.from;
      final shift = HardwareKeyboard.instance.isShiftPressed;
      if (h.by == 'gizmo_z') {
        final dz = (delta.dx * -0.7071 + delta.dy * 0.7071) / 140.0;
        stageUpdateDrag(ws, 'z', _gizmoStartVal + dz);
      } else {
        final raw =
            _gizmoStartVal +
            (h.by == 'gizmo_pitch' ? delta.dy : delta.dx) * 0.45;
        final deg = shift ? (raw / 15.0).round() * 15.0 : raw;
        stageUpdateDrag(
          ws,
          h.by == 'gizmo_pitch' ? 'rotate_x' : 'rotate_y',
          deg,
        );
      }
      held = (from: h.from, moved: true, by: h.by);
      notifyListeners();
      return;
    }
    if (h.by == 'gizmo_x' || h.by == 'gizmo_y') {
      final axis =
          _gizmoAxis ??
          (h.by == 'gizmo_x' ? const Offset(1, 0) : const Offset(0, 1));
      final proj = axis * (all.dx * axis.dx + all.dy * axis.dy);
      stageUpdateDrag(ws, 'place', proj.dx, proj.dy);
      held = (from: h.from, moved: true, by: h.by);
      notifyListeners();
      return;
    }
    if (h.by == 'cam_pan') {
      // Camera pan uses Shift as the Orbit<->Pan modifier, so never apply Shift axis-lock here.
      stageUpdateDrag(ws, 'place', all.dx, all.dy);
      held = (from: h.from, moved: true, by: 'cam_pan');
      notifyListeners();
      return;
    }
    if (h.by case final way?) {
      var gone = v.toComposition(local) - v.toComposition(h.from);
      // Corner: free resize from opposite side. Side: one axis. Shift: constrain. Alt: from centre.
      final keys = HardwareKeyboard.instance,
          sized = way == 'scale' || way == 'edge',
          even = keys.isShiftPressed && (sized || way == 'turn') ? 'even_' : '';
      if (way == 'point') {
        if (keys.isShiftPressed) gone = snapAngle45(Offset.zero, gone);
        _pointCenter = h.from + gone * v.scale;
      }
      if (way == 'edge' && _edgeAxis != null) {
        final n = _edgeAxis!;
        gone = n * (gone.dx * n.dx + gone.dy * n.dy);
      }
      stageUpdateDrag(
        ws,
        '$even${sized ? (keys.isAltPressed ? 'scale' : 'side') : way}',
        gone.dx,
        gone.dy,
      );
      held = (from: h.from, moved: true, by: way);
      notifyListeners();
      return;
    }
    // Shift locks to the axis the pointer has gone further along.
    final axis = HardwareKeyboard.instance.isShiftPressed
        ? (all.dx.abs() >= all.dy.abs() ? 1 : 2)
        : 0;
    final by = _snapped(
      switch (axis) {
        1 => Offset(all.dx, 0),
        2 => Offset(0, all.dy),
        _ => all,
      },
      v.scale,
      axis: axis,
    );
    stageUpdateDrag(ws, 'place', by.dx, by.dy);
    held = (from: h.from, moved: true, by: null);
    notifyListeners();
  }

  /// Ends the drag. With [keep] false or nothing moved, the change is discarded.
  void dragEnd({bool keep = true}) {
    final h = held,
        ws = _stage.workspace,
        free = h?.by == 'orbit' && ws.freeEye;
    held = null;
    _snapTo = null;
    _cropStart = null;
    _edgeAxis = null;
    _gizmoAxis = null;
    if (_pointCenter != null) {
      _pointCenter = null;
      notifyListeners();
    }
    if (_heldGrip != null) {
      _heldGrip = null;
      notifyListeners();
    }
    if (_met != (null, null) || _gaps.isNotEmpty) {
      _met = (null, null);
      _gaps = const [];
      notifyListeners();
    }
    if (h == null || !stageConnected(ws) || free) return;
    ws.live.letGo(keep: keep && h.moved);
  }

  /// Readout for the current drag: position, size, rotation or anchor.
  String? heldSays(String? by) {
    final ws = _stage.workspace, t = _stage.selected;
    final f = t == null ? null : stageBounds(ws, t);
    if (f == null || f.length < 7 || !f.take(7).every((v) => v.isFinite)) {
      return null;
    }
    if (by == 'gizmo_pitch' || by == 'gizmo_yaw' || by == 'gizmo_z') {
      final prop = switch (by) {
        'gizmo_pitch' => 'rotate_x',
        'gizmo_yaw' => 'rotate_y',
        _ => 'z',
      };
      final val = stageValue(ws, t!, prop, stageNow(ws)) ?? 0.0;
      return switch (by) {
        'gizmo_pitch' => 'X ${val.round()}°',
        'gizmo_yaw' => 'Y ${val.round()}°',
        _ => 'Z ${val.toStringAsFixed(2)}',
      };
    }
    return switch (by) {
      null || 'gizmo_x' || 'gizmo_y' => '${f[0].round()}, ${f[1].round()}',
      'scale' => '${f[2].round()} × ${f[3].round()}',
      'turn' => '${(f[4] % 360).round()}°',
      'pivot' => '${f[5].round()}, ${f[6].round()}',
      _ => null,
    };
  }
}
