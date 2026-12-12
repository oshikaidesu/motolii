// Single source of truth for timeline track hit-testing and cursor mapping.
// Shared by hover cursors, left clicks, right-click menus, and drag pickup so hit geometry never drifts across gestures.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

/// Result of hit-testing a point on the timeline track canvas.
sealed class TrackHit {
  const TrackHit();
}

final class StretchHandleHit extends TrackHit {
  const StretchHandleHit({
    required this.isLeft,
    required this.lo,
    required this.hi,
  });
  final bool isLeft;
  final int lo, hi;
}

final class LaneKeyHit extends TrackHit {
  const LaneKeyHit({
    required this.layer,
    required this.property,
    required this.frame,
  });
  final Layer layer;
  final String property;
  final int frame;
}

final class LaneStretchHit extends TrackHit {
  const LaneStretchHit({
    required this.layer,
    required this.property,
    required this.fromFrame,
    required this.laneFrames,
  });
  final Layer layer;
  final String property;
  final int fromFrame;
  final List<int> laneFrames;
}

final class LaneBlankHit extends TrackHit {
  const LaneBlankHit({
    required this.layer,
    required this.property,
    required this.frame,
  });
  final Layer layer;
  final String property;
  final double frame;
}

final class BarKeyHit extends TrackHit {
  const BarKeyHit({required this.layer, required this.frame});
  final Layer layer;
  final int frame;
}

final class BarTrimHit extends TrackHit {
  const BarTrimHit({required this.layer, required this.isHead});
  final Layer layer;
  final bool isHead;
}

final class BarFadeHit extends TrackHit {
  const BarFadeHit({required this.layer, required this.isHead});
  final Layer layer;
  final bool isHead;
}

final class BarBodyHit extends TrackHit {
  const BarBodyHit({required this.layer});
  final Layer layer;
}

final class BarSlipHit extends TrackHit {
  const BarSlipHit({required this.layer});
  final Layer layer;
}

final class EmptyTrackHit extends TrackHit {
  const EmptyTrackHit({this.layer, this.locked = false});
  final Layer? layer;
  final bool locked;
}

/// Closest keyframe to [x] within [radius] pixels, or null when none is close enough.
int? closestKeyFrame(
  Iterable<int> frames,
  TimelineView view,
  double x, {
  double? radius,
}) {
  int? best;
  var bestDx = radius ?? TimelineMetrics.keyPicked + 2;
  for (final f in frames) {
    final dx = (view.x(f) - x).abs();
    if (dx <= bestDx) {
      bestDx = dx;
      best = f;
    }
  }
  return best;
}

/// Vertical pixel span covering all rows whose layer ID is in [pickedLayers], or null if none are visible.
({double top, double bottom})? stretchHandleRowSpan({
  required Iterable<int> rowLayerIds,
  required Set<int> pickedLayers,
  required double verticalScroll,
}) {
  if (pickedLayers.isEmpty) return null;
  var topY = double.infinity;
  var botY = -double.infinity;
  var i = 0;
  for (final id in rowLayerIds) {
    if (pickedLayers.contains(id)) {
      final y0 = i * TimelineMetrics.row - verticalScroll;
      final y1 = y0 + TimelineMetrics.row;
      if (y0 < topY) topY = y0;
      if (y1 > botY) botY = y1;
    }
    i++;
  }
  return topY < botY ? (top: topY, bottom: botY) : null;
}

/// Horizontal offset (px) placing outer `[` / `]` stretch grips cleanly outside
/// the leftmost/rightmost selected keyframe diamonds so direct keyframe drags
/// always slide instead of being hijacked by stretch handles.
const double stretchHandleOffsetPx = 11.0;

/// Half-width hit reach (px) centered on each outer `[` / `]` stretch grip.
const double stretchHandleReachPx = 5.5;

/// Screen X coordinates `(leftX, rightX)` of the outer stretch grips for `[lo, hi]`.
({double leftX, double rightX}) stretchHandlePositions(
  TimelineView view,
  int lo,
  int hi,
) => (
  leftX: view.x(lo) - stretchHandleOffsetPx,
  rightX: view.x(hi) + stretchHandleOffsetPx,
);

/// Hit-tests point [p] on the timeline tracks area, returning a typed [TrackHit].
/// Priority follows reference timeline UX: direct keyframe hits always win over
/// outer stretch brackets, followed by bar edges/bodies and blank marquee space.
TrackHit hitTestTrack({
  required WorkspaceController ws,
  required TimelineViewport viewport,
  required TimelineRows rows,
  required Offset p,
  (int, int)? stretchHandles,
  (int, int)? Function(Layer layer)? slipRangeOf,
}) {
  final view = viewport.view;

  StretchHandleHit? checkOuterStretchHandles() {
    if (stretchHandles case (final lo, final hi)?) {
      final flags = RowFlags(ws);
      final pickedLayers = {
        for (final k in ws.keys)
          if (!flags.isEffectivelyLocked(k.layer)) k.layer,
      };
      if (pickedLayers.isNotEmpty) {
        final span = stretchHandleRowSpan(
          rowLayerIds: rows.rowLayerIds,
          pickedLayers: pickedLayers,
          verticalScroll: viewport.verticalScroll,
        );
        if (span != null && p.dy >= span.top && p.dy <= span.bottom) {
          final grips = stretchHandlePositions(view, lo, hi);
          final dL = (p.dx - grips.leftX).abs();
          final dR = (p.dx - grips.rightX).abs();
          if (dL <= stretchHandleReachPx &&
              (dL <= dR || dR > stretchHandleReachPx)) {
            return StretchHandleHit(isLeft: true, lo: lo, hi: hi);
          }
          if (dR <= stretchHandleReachPx) {
            return StretchHandleHit(isLeft: false, lo: lo, hi: hi);
          }
        }
      }
    }
    return null;
  }

  // 1. Row lookup.
  final row = rows.rowAt(p.dy);
  if (row == null) {
    return checkOuterStretchHandles() ?? const EmptyTrackHit();
  }
  final l = row.l;
  final locked = RowFlags(ws).isEffectivelyLocked(l.id);

  // 2. Property lane row (or relation link row where value == '').
  if (row.value case final prop?) {
    if (prop.isEmpty || locked) return EmptyTrackHit(layer: l, locked: locked);
    final lane = l.lanes.where((a) => a.name == prop).firstOrNull;
    final frames = lane == null
        ? const <int>[]
        : ([for (final sec in lane.at) (sec * ws.composition.frameRate).round()]
            ..sort());
    // Direct keyframe grab ALWAYS wins over outer stretch brackets.
    if (closestKeyFrame(frames, view, p.dx) case final frame?) {
      return LaneKeyHit(layer: l, property: prop, frame: frame);
    }
    if (checkOuterStretchHandles() case final sh?) return sh;
    final f = view.frameAt(p.dx);
    final from = frames.where((kf) => kf <= f).lastOrNull;
    if (from != null && frames.any((kf) => kf > f)) {
      return LaneStretchHit(
        layer: l,
        property: prop,
        fromFrame: from,
        laneFrames: frames,
      );
    }
    return LaneBlankHit(layer: l, property: prop, frame: f);
  }

  // 3. Layer bar row.
  final a = view.x(l.inF), b = view.x(l.outF);
  final off = p.dx < a - 8 || p.dx > b + 8;
  if (locked) {
    return EmptyTrackHit(layer: l, locked: true);
  }
  if (off) {
    if (checkOuterStretchHandles() case final sh?) return sh;
    final whole = slipRangeOf?.call(l);
    if (whole != null && p.dx >= view.x(whole.$1) && p.dx <= view.x(whole.$2)) {
      return BarSlipHit(layer: l);
    }
    return EmptyTrackHit(layer: l);
  }

  final cy =
      row.i * TimelineMetrics.row -
      viewport.verticalScroll +
      TimelineMetrics.row / 2;
  final barW = b - a;

  // 3a. Outer overhang trim handles (always reachable even when a keyframe sits right on inF/outF).
  if (p.dx > b + 2 && p.dx <= b + 8) {
    return BarTrimHit(layer: l, isHead: false);
  }
  if (p.dx >= a - 8 && p.dx < a - 2) {
    return BarTrimHit(layer: l, isHead: true);
  }

  // 3b. Direct bar keyframe diamond ALWAYS wins over inner trim and outer stretch brackets,
  // so keyframes sitting at layer start (inF) or end (outF) can be grabbed cleanly.
  if ((p.dy - cy).abs() <= TimelineMetrics.bar / 2 + 2) {
    if (closestKeyFrame(l.keys, view, p.dx) case final frame?) {
      return BarKeyHit(layer: l, frame: frame);
    }
  }

  // 3b2. Upper-corner fade-in / fade-out handles (opacity blend for cameras & visible layers).
  final supportsFade =
      l.kind != LayerKind.audio &&
      l.kind != LayerKind.light &&
      l.kind != LayerKind.environment;
  final barTop = cy - TimelineMetrics.bar / 2;
  if (supportsFade &&
      barW >= 24 &&
      p.dy >= barTop - 2 &&
      p.dy <= barTop + TimelineMetrics.bar * 0.42) {
    final fps = ws.composition.frameRate;
    final opLane = l.lanes.where((a) => a.name == 'opacity').firstOrNull;
    var fIn = 0, fOut = 0;
    if (opLane != null &&
        opLane.at.length >= 2 &&
        opLane.values.length == opLane.at.length) {
      final kf = [for (final s in opLane.at) (s * fps).round()];
      if ((kf.first - l.inF).abs() <= 1 &&
          opLane.values.first <= 0.05 &&
          opLane.values[1] >= 0.95 &&
          kf[1] > l.inF &&
          kf[1] <= l.outF) {
        fIn = kf[1] - l.inF;
      }
      if ((kf.last - l.outF).abs() <= 1 &&
          opLane.values.last <= 0.05 &&
          opLane.values[kf.length - 2] >= 0.95 &&
          kf[kf.length - 2] >= l.inF &&
          kf[kf.length - 2] < l.outF) {
        fOut = l.outF - kf[kf.length - 2];
      }
    }
    final inX = view.x(l.inF + fIn);
    final outX = view.x(l.outF - fOut);
    if ((p.dx - inX).abs() <= 7 || (fIn == 0 && p.dx >= a && p.dx <= a + 10)) {
      return BarFadeHit(layer: l, isHead: true);
    }
    if ((p.dx - outX).abs() <= 7 ||
        (fOut == 0 && p.dx >= b - 10 && p.dx <= b)) {
      return BarFadeHit(layer: l, isHead: false);
    }
  }

  // 3c. Inner head/tail trim handles when no keyframe diamond is under the pointer.
  final trimReach = barW < 28 ? math.max(3.0, barW * 0.28) : 10.0;
  if (p.dx >= b - trimReach && p.dx <= b + 8) {
    return BarTrimHit(layer: l, isHead: false);
  }
  if (p.dx >= a - 8 && p.dx <= a + trimReach) {
    return BarTrimHit(layer: l, isHead: true);
  }

  if (checkOuterStretchHandles() case final sh?) return sh;

  return BarBodyHit(layer: l);
}

/// Cursor corresponding to [hit], guaranteed to match left-click and drag targets.
MouseCursor cursorForTrackHit(TrackHit hit) => switch (hit) {
  StretchHandleHit() ||
  BarTrimHit() ||
  BarFadeHit() => SystemMouseCursors.resizeLeftRight,
  LaneKeyHit() || LaneStretchHit() || BarKeyHit() => SystemMouseCursors.click,
  BarBodyHit() || BarSlipHit() => SystemMouseCursors.grab,
  LaneBlankHit() => SystemMouseCursors.precise,
  EmptyTrackHit() => MouseCursor.defer,
};
