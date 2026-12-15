// Dragging on the stage: layer/handle/crop grabs, edge snapping, and guides.
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart' show HardwareKeyboard;

import 'package:motolii/widgets/gestures/gestures.dart';
import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;
import 'package:motolii/workspace/stage/draw_tools.dart' show snapAngle45;
import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_trail_edit.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentNow, documentPoint;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerBounds, layerValue, layerValueOrShown, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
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

  /// Live spatial Bezier overrides, serialized spec, and hovered segment index for the motion trail.
  Map<int, TrailDeviation>? liveTrailOverride;
  String? liveTrailSpec;
  int? _trailSettlingRev;
  int? _trailSettlingLayer;
  int _trailSettleSeq = 0;
  int? hoverTrailSeg;

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Clears settled live trail overrides once the committed snapshot arrives or selection changes.
  void syncTrailSettle(int rev, int? selected) {
    if (_trailSettlingRev != null &&
        (rev != _trailSettlingRev || selected != _trailSettlingLayer)) {
      _trailSettlingRev = null;
      _trailSettlingLayer = null;
      liveTrailOverride = null;
      liveTrailSpec = null;
    }
  }

  ({
    List<TrailSegment> segments,
    double pt,
    Map<int, TrailDeviation> baseMap,
    bool wasSmooth,
  })?
  _trailSnap;

  /// Updates the hovered motion-path segment index; returns true if changed.
  bool updateTrailHover(StageViewport v, Offset? local) {
    final tr = _stage.trail;
    int? next;
    if (local != null && tr != null && tr.segments.isNotEmpty) {
      final hit = hitStageTrail(
        v,
        tr.segments,
        tr.pt,
        local,
        liveOverride: liveTrailOverride,
        hoveredSeg: hoverTrailSeg,
      );
      if (hit != null && (hit.$1 == 'trail_bend' || hit.$1 == 'trail_handle')) {
        next = int.tryParse(hit.$2.split(':').first);
      }
    }
    if (next == hoverTrailSeg) return false;
    hoverTrailSeg = next;
    return true;
  }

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
    if (held?.by != 'point' || !projectOpen(ws)) return;
    _pointFalloff = (_pointFalloff - wheelDy * 0.0012).clamp(0.0, 1.0);
    ws.live.update('path_falloff', _pointFalloff);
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

  /// Collects snap targets, excluding only the layers that actually move during
  /// this drag (selected layers, their descendants, and linked Each-group members)
  /// so siblings inside a group still snap cleanly to one another.
  void _snapFrom(int id) {
    final boxes = _stage.scene.boxes, ws = _stage.workspace;
    final grabbed = boxes[id];
    if (grabbed == null || !projectOpen(ws)) {
      return _snapTo = null;
    }
    final moving = <int>{id, ...ws.many};
    final byId = {for (final l in ws.layers) l.id: l};
    var grew = true;
    while (grew) {
      grew = false;
      for (final l in ws.layers) {
        if (moving.contains(l.id)) continue;
        if (l.parent != null && moving.contains(l.parent)) {
          moving.add(l.id);
          grew = true;
        }
      }
      for (final mId in moving.toList()) {
        final links = byId[mId]?.groupLinks;
        if (links == null || links.isEmpty) continue;
        for (final lid in links) {
          if (moving.add(lid)) grew = true;
        }
      }
    }
    final c = ws.composition.size;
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
      if (moving.contains(key) || is2dLayer(ws, key)) continue;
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
    if (!projectOpen(ws)) return false;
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
    if (p == null || !projectOpen(ws)) return;
    final over = p.axis == 'y' ? local.dy < v.area.top : local.dx < v.area.left,
        at = v.toComposition(local);
    // Group the guide changes into one undo step.
    groupBegin(ws);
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
    ws.after(groupEnd(ws));
  }

  void guideDragCancel() {
    _pulling = null;
  }

  // Exact composition coordinate of the grabbed path vertex/handle (zoom-independent).
  Offset? _pointGrip;

  /// Finds a handle or path point near [local] without starting a drag.
  (String, String?)? findHandle(StageViewport v, Offset local) {
    final ws = _stage.workspace;
    final picked = _stage.selected;
    if (!projectOpen(ws) || picked == null || is2dLayer(ws, picked)) {
      return null;
    }
    String? by, grip;
    Offset? pointComp;
    var near = 10.0;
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
        pointComp = p;
      }
      _pointGrip = pointComp;
    } else {
      _pointGrip = null;
      final hit = hitSelectionHandle(
        _stage.handles,
        local,
        allowAnchor: true,
        altPressed: HardwareKeyboard.instance.isAltPressed,
      );
      if (hit != null) return hit;
    }
    if (by == null) {
      final tr = _stage.trail;
      if (tr != null && tr.segments.isNotEmpty) {
        final hit = hitStageTrail(
          v,
          tr.segments,
          tr.pt,
          local,
          liveOverride: liveTrailOverride,
          hoveredSeg: hoverTrailSeg,
        );
        if (hit != null &&
            (hit.$1 == 'trail_handle' || hit.$1 == 'trail_bend')) {
          return hit;
        }
      }
    }
    return by == null ? null : (by, grip);
  }

  /// Whether [local] sits on a handle, path point, ruler, or guide.
  bool hasHandleOrGuideAt(StageViewport v, Offset local) {
    if (findHandle(v, local) != null) return true;
    if (local.dy < v.area.top || local.dx < v.area.left) return true;
    final ws = _stage.workspace;
    if (!projectOpen(ws)) return false;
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
    if (projectOpen(ws) && picked != null) {
      final found = findHandle(v, local);
      final by = found?.$1;
      final grip = found?.$2;
      if (by != null) {
        if ((by == 'trail_handle' || by == 'trail_bend') && grip != null) {
          final tr = _stage.trail;
          if (tr == null || tr.segments.isEmpty) return false;
          final baseMap = parseMotionPathSpec(
            layerWord(ws, picked, 'motion_path'),
          );
          final parts = grip.split(':');
          final segIdx = int.tryParse(parts.first) ?? 0;
          final isOut = parts.length > 1 && parts[1] == 'out';
          _trailSnap = (
            segments: tr.segments,
            pt: tr.pt,
            baseMap: baseMap,
            wasSmooth:
                by == 'trail_handle' &&
                isTrailKeySmooth(tr.segments, baseMap, segIdx, isOut, tr.pt),
          );
          liveTrailOverride = Map<int, TrailDeviation>.of(baseMap);
          ws.live.hold(picked, onCancel: _clearDragUi);
          held = (from: local, moved: false, by: by);
          _heldGrip = grip;
          notifyListeners();
          return true;
        }
        final peers =
            (by == 'scale' || by == 'edge' || by == 'turn') &&
                ws.many.length > 1 &&
                ws.many.contains(picked)
            ? [
                for (final other in ws.many)
                  if (other != picked) other,
              ]
            : const <int>[];
        ws.live.hold(picked, peers: peers, onCancel: _clearDragUi);
        // For path vertices/handles send the exact composition point found in screen space
        // so engine lookup stays accurate at any viewport zoom.
        final at =
            (by == 'point' ? _pointGrip : null) ?? v.toComposition(local);
        ws.live.update('grip', at.dx, at.dy);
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
        _edgeAxis = by == 'edge' && grip != null
            ? edgeAxisForHandle(_stage.handles, grip)
            : null;
        if (by == 'point') {
          _pointFalloff =
              (layerValue(ws, picked, 'path_falloff', documentNow(ws) ?? 0) ??
                      0.35)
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
    if (!projectOpen(ws) || is2dLayer(ws, id)) return;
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
    ws.live.hold(id, peers: peers, onCancel: _clearDragUi);
    held = (from: local, moved: false, by: null);
    _snapFrom(id);
  }

  void dragUpdate(StageViewport v, Offset local) {
    final h = held, ws = _stage.workspace;
    if (h == null || !projectOpen(ws)) return;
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
        ws.live.update(
          cropSides[hIdx],
          (crop[hIdx] + (leftSide ? overW : -overW)).clamp(
            0.0,
            math.max(0.0, .95 - crop[(hIdx + 2) % 4]),
          ),
        );
        ws.live.update(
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
        ws.live.update(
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
    if (h.by == 'trail_bend' || h.by == 'trail_handle') {
      final snap = _trailSnap, grip = _heldGrip;
      if (snap != null && grip != null) {
        final parts = grip.split(':');
        final segIdx = int.tryParse(parts.first) ?? -1;
        final listIdx = snap.segments.indexWhere((s) => s.index == segIdx);
        if (listIdx >= 0) {
          final seg = snap.segments[listIdx];
          Map<int, TrailDeviation> next;
          if (h.by == 'trail_bend') {
            final u = parts.length > 1
                ? (double.tryParse(parts[1]) ?? 0.5)
                : 0.5;
            final deltaComp = v.toComposition(local) - v.toComposition(h.from);
            final baseDev =
                snap.baseMap[segIdx] ??
                (d0: Offset.zero, d1: Offset.zero, d0z: 0, d1z: 0);
            next = Map<int, TrailDeviation>.of(snap.baseMap)
              ..[segIdx] = applyTrailBend(seg, baseDev, u, deltaComp, snap.pt);
          } else {
            final isOut = parts.length > 1 && parts[1] == 'out';
            var target = v.toComposition(local);
            final anchor = isOut ? seg.p0 : seg.p1;
            if (HardwareKeyboard.instance.isShiftPressed) {
              target = anchor + snapAngle45(Offset.zero, target - anchor);
            }
            next = applyTrailHandleMove(
              segments: snap.segments,
              baseMap: snap.baseMap,
              segIdx: segIdx,
              isOut: isOut,
              targetComp: target,
              pt: snap.pt,
              breakC1: HardwareKeyboard.instance.isAltPressed,
              wasSmooth: snap.wasSmooth,
            );
          }
          final spec = formatMotionPathSpec(next);
          _trailSettlingRev = null;
          _trailSettlingLayer = null;
          liveTrailOverride = next;
          liveTrailSpec = spec;
          ws.live.updateWord('motion_path', spec);
          held = (from: h.from, moved: true, by: h.by);
          notifyListeners();
        }
      }
      return;
    }
    if (h.by == 'cam_pan') {
      // Camera View pan moves the camera opposite to pointer travel via C++
      // `cam_pan` (camera-local XY, foreshortening & parent safe).
      ws.live.update('cam_pan', all.dx, all.dy);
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
      ws.live.update(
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
    ws.live.update('place', by.dx, by.dy);
    held = (from: h.from, moved: true, by: null);
    notifyListeners();
  }

  void _clearDragUi({bool keepTrailUntilRev = false}) {
    held = null;
    _snapTo = null;
    _cropStart = null;
    _edgeAxis = null;
    _trailSnap = null;
    if (keepTrailUntilRev && liveTrailSpec != null) {
      _trailSettlingRev = _stage.workspace.rev;
      _trailSettlingLayer = _stage.selected;
    } else if (liveTrailOverride != null || liveTrailSpec != null) {
      _trailSettlingRev = null;
      _trailSettlingLayer = null;
      liveTrailOverride = null;
      liveTrailSpec = null;
      notifyListeners();
    }
    var changed = false;
    if (_pointCenter != null) {
      _pointCenter = null;
      changed = true;
    }
    if (_heldGrip != null) {
      _heldGrip = null;
      changed = true;
    }
    if (_met != (null, null) || _gaps.isNotEmpty) {
      _met = (null, null);
      _gaps = const [];
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Ends the drag. With [keep] false or nothing moved, the change is discarded.
  void dragEnd({bool keep = true}) {
    final h = held,
        ws = _stage.workspace,
        free = (h?.by == 'orbit' || h?.by == 'free_pan') && ws.freeEye,
        trailCommit =
            keep &&
            (h?.moved ?? false) &&
            (h?.by == 'trail_bend' || h?.by == 'trail_handle');
    _clearDragUi(keepTrailUntilRev: trailCommit);
    if (h == null || !projectOpen(ws) || free) return;
    if (keep && h.moved) {
      if (trailCommit) {
        final seq = ++_trailSettleSeq;
        ws.live.letGo(
          keep: true,
          then: (_, _) {
            if (!_disposed &&
                _trailSettleSeq == seq &&
                _trailSettlingRev != null) {
              _trailSettlingRev = null;
              _trailSettlingLayer = null;
              liveTrailOverride = null;
              liveTrailSpec = null;
              notifyListeners();
            }
          },
        );
      } else {
        ws.live.letGo(keep: true);
      }
    } else {
      ws.live.cancel();
    }
  }

  /// Readout for the current drag: position, size, rotation, anchor, or camera optics.
  String? heldSays(String? by) {
    final ws = _stage.workspace;
    if (by == 'cam_pan' ||
        by == 'orbit' ||
        by == 'gizmo frame' ||
        by == 'gizmo roll') {
      if (ws.freeEye && by == 'orbit') {
        return 'Y ${ws.eye[0].round()}° · P ${ws.eye[1].round()}°';
      }
      final cam = stageCameraLayer(ws, ws.freeEye ? _stage.selected : null);
      if (cam == null) return null;
      final at = ws.frame / ws.composition.frameRate;
      return switch (by) {
        'gizmo frame' =>
          'Dist ${(layerValueOrShown(ws, cam, 'distance', at) ?? 1.0).toStringAsFixed(2)}×',
        'gizmo roll' =>
          'Roll ${((layerValueOrShown(ws, cam, 'rotate', at) ?? 0.0) % 360).round()}°',
        'orbit' =>
          'Y ${(layerValueOrShown(ws, cam, 'rotate_y', at) ?? 0.0).round()}° · P ${-(layerValueOrShown(ws, cam, 'rotate_x', at) ?? 0.0).round()}°',
        'cam_pan' => () {
          final p = documentPoint(ws) ?? 1.0;
          final x = ((layerValueOrShown(ws, cam, 'x', at) ?? 0.0) * p).round();
          final y = (-(layerValueOrShown(ws, cam, 'y', at) ?? 0.0) * p).round();
          return '$x, $y px';
        }(),
        _ => null,
      };
    }
    final t = _stage.selected;
    final f = t == null ? null : layerBounds(ws, t);
    if (f == null || f.length < 7 || !f.take(7).every((v) => v.isFinite)) {
      return null;
    }
    return switch (by) {
      null => '${f[0].round()}, ${f[1].round()}',
      'scale' || 'edge' => '${f[2].round()} × ${f[3].round()}',
      'turn' => '${(f[4] % 360).round()}°',
      'pivot' => '${f[5].round()}, ${f[6].round()}',
      _ => null,
    };
  }
}
