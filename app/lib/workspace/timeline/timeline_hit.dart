// Single source of truth for timeline track hit-testing and cursor mapping.
// Shared by hover cursors, left clicks, right-click menus, and drag pickup so hit geometry never drifts across gestures.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/audio_fade.dart'
    show layerHasAudio, readAudioFade;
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

final class BarFadeHit extends TrackHit {
  const BarFadeHit({required this.layer, required this.isIn});
  final Layer layer;
  final bool isIn;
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

/// Hit-tests point [p] on the timeline tracks area, returning a typed [TrackHit].
TrackHit hitTestTrack({
  required WorkspaceController ws,
  required TimelineViewport viewport,
  required TimelineRows rows,
  required Offset p,
  (int, int)? stretchHandles,
  (int, int)? Function(Layer layer)? slipRangeOf,
}) {
  final view = viewport.view;

  // 1. Multi-keyframe stretch handles within the vertical span of selected keyframe rows.
  if (stretchHandles case (final lo, final hi)?) {
    final flags = RowFlags(ws);
    final pickedLayers = {
      for (final k in ws.keys)
        if (!flags.isEffectivelyLocked(k.layer)) k.layer,
    };
    if (pickedLayers.isNotEmpty) {
      final span = stretchHandleRowSpan(
        rowLayerIds: [
          for (final entry in rows.order)
            if (entry.layer >= 0 && entry.layer < ws.layers.length)
              ws.layers[entry.layer].id
            else
              -1,
        ],
        pickedLayers: pickedLayers,
        verticalScroll: viewport.verticalScroll,
      );
      if (span != null && p.dy >= span.top && p.dy <= span.bottom) {
        final lx = view.x(lo), hx = view.x(hi);
        if ((p.dx - lx).abs() <= 6) {
          return StretchHandleHit(isLeft: true, lo: lo, hi: hi);
        }
        if ((p.dx - hx).abs() <= 6) {
          return StretchHandleHit(isLeft: false, lo: lo, hi: hi);
        }
      }
    }
  }

  // 2. Row lookup.
  final row = rows.rowAt(p.dy);
  if (row == null) return const EmptyTrackHit();
  final l = row.l;
  final locked = RowFlags(ws).isEffectivelyLocked(l.id);

  // 3. Property lane row (or relation link row where value == '').
  if (row.value case final prop?) {
    if (prop.isEmpty || locked) return EmptyTrackHit(layer: l, locked: locked);
    final lane = l.lanes.where((a) => a.name == prop).firstOrNull;
    final frames = lane == null
        ? const <int>[]
        : ([for (final sec in lane.at) (sec * WorkspaceController.fps).round()]
            ..sort());
    if (closestKeyFrame(frames, view, p.dx) case final frame?) {
      return LaneKeyHit(layer: l, property: prop, frame: frame);
    }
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

  // 4. Layer bar row.
  final a = view.x(l.inF), b = view.x(l.outF);
  final off = p.dx < a - 6 || p.dx > b + 6;
  if (locked) {
    return EmptyTrackHit(layer: l, locked: true);
  }
  if (off) {
    final whole = slipRangeOf?.call(l);
    if (whole != null && p.dx >= view.x(whole.$1) && p.dx <= view.x(whole.$2)) {
      return BarSlipHit(layer: l);
    }
    return EmptyTrackHit(layer: l);
  }

  // 4a. Audio fade-in / fade-out corner handle.
  // Require selection for uncreated (0-frame) corner fades and inset them past
  // the trim edges so unselected bars never lose their trim handles to invisible fades.
  final cy =
      row.i * TimelineMetrics.row -
      viewport.verticalScroll +
      TimelineMetrics.row / 2;
  final barW = b - a;
  if (layerHasAudio(l) && barW >= 28) {
    final barTop = cy - TimelineMetrics.bar / 2;
    if (p.dy >= barTop - 1 && p.dy <= barTop + 7) {
      final fade = readAudioFade(l, fps: WorkspaceController.fps);
      final isSelected = ws.selected == l.id || ws.many.contains(l.id);
      if (fade.fadeInF > 0) {
        final inX = view.x(l.inF + fade.fadeInF);
        if ((p.dx - inX).abs() <= 6) return BarFadeHit(layer: l, isIn: true);
      } else if (isSelected && barW >= 32 && (p.dx - (a + 10)).abs() <= 5) {
        return BarFadeHit(layer: l, isIn: true);
      }
      if (fade.fadeOutF > 0) {
        final outX = view.x(l.outF - fade.fadeOutF);
        if ((p.dx - outX).abs() <= 6) return BarFadeHit(layer: l, isIn: false);
      } else if (isSelected && barW >= 32 && (p.dx - (b - 10)).abs() <= 5) {
        return BarFadeHit(layer: l, isIn: false);
      }
    }
  }

  // 4b. Bar keyframe diamond.
  if ((p.dy - cy).abs() <= TimelineMetrics.bar / 2 + 2) {
    if (closestKeyFrame(l.keys, view, p.dx) case final frame?) {
      return BarKeyHit(layer: l, frame: frame);
    }
  }

  // 4c. Head/tail trim handles or bar body (shrink trim reach on short bars so the center stays grabbable).
  final trimReach = barW < 20 ? math.max(2.0, barW * 0.25) : 6.0;
  if ((p.dx - b).abs() <= trimReach) return BarTrimHit(layer: l, isHead: false);
  if ((p.dx - a).abs() <= trimReach) return BarTrimHit(layer: l, isHead: true);
  return BarBodyHit(layer: l);
}

/// Cursor corresponding to [hit], guaranteed to match left-click and drag targets.
MouseCursor cursorForTrackHit(TrackHit hit) => switch (hit) {
  StretchHandleHit() ||
  BarFadeHit() ||
  BarTrimHit() => SystemMouseCursors.resizeLeftRight,
  LaneKeyHit() || LaneStretchHit() || BarKeyHit() => SystemMouseCursors.click,
  BarBodyHit() || BarSlipHit() => SystemMouseCursors.grab,
  LaneBlankHit() => SystemMouseCursors.precise,
  EmptyTrackHit(:final layer) =>
    layer == null ? MouseCursor.defer : SystemMouseCursors.precise,
};
