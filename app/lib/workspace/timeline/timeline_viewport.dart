// How much of the project the timeline shows (zoom, scroll, the size of the track area) and where each frame lands.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:motolii/workspace/timeline/timeline_metrics.dart';

/// Where frames land on the track area at one moment.
@immutable
class TimelineView {
  const TimelineView(this.pixelsPerFrame, this.scroll);

  final double pixelsPerFrame;
  final double scroll;

  double x(num f) => TimelineMetrics.padL + (f - scroll) * pixelsPerFrame;

  double frameAt(double x) =>
      (x - TimelineMetrics.padL) / pixelsPerFrame + scroll;

  @override
  bool operator ==(Object other) =>
      other is TimelineView &&
      other.pixelsPerFrame == pixelsPerFrame &&
      other.scroll == scroll;
  @override
  int get hashCode => Object.hash(pixelsPerFrame, scroll);
}

/// The timeline's zoom and scroll. [layout] does not notify (called while building).
class TimelineViewport extends ChangeNotifier {
  TimelineViewport(this._duration, {this.minSpan, this.dragExtent});

  final int Function() _duration;
  final int Function()? minSpan;
  final int Function()? dragExtent;
  double? _pixelsPerFrame;

  final _zoomChanged = _ViewportSignal();
  final _horizontalChanged = _ViewportSignal();
  final _verticalChanged = _ViewportSignal();

  /// Fires only when zoom changes, so TimelineHeader ignores pure scroll ticks.
  Listenable get zoomChanged => _zoomChanged;

  /// Fires only when horizontal scroll or zoom changes, so TimelineOverview ignores vertical scroll.
  Listenable get horizontalChanged => _horizontalChanged;

  /// Fires only when vertical row scroll changes, so label rows and the vertical scrollbar ignore horizontal scroll.
  Listenable get verticalChanged => _verticalChanged;

  @override
  void dispose() {
    _zoomChanged.dispose();
    _horizontalChanged.dispose();
    _verticalChanged.dispose();
    super.dispose();
  }

  int get duration => _duration();

  /// Minimum timeline span in frames (e.g. 10 s), grown dynamically while dragging past the right edge.
  int get span => math.max(
    1,
    math.max(math.max(duration, minSpan?.call() ?? 0), dragExtent?.call() ?? 0),
  );

  /// Locks the current pixels-per-frame scale so extending or shortening layers never shrinks or jumps the ruler.
  void freezeScale() {
    _pixelsPerFrame ??= fit;
  }

  /// Pixels per frame at zoom 1 (whole timeline span fits).
  double get fit => math.max(
    .1,
    (_trackWidth - TimelineMetrics.padL - TimelineMetrics.padR) / span,
  );

  /// Current horizontal scale in pixels per frame. Stays detached from [duration] once frozen or zoomed.
  double get pixelsPerFrame => _pixelsPerFrame ?? fit;

  /// Relative zoom against [fit]. 1 = whole [span] fits; detached scales can exceed or drop below 1 when [duration] changes.
  double get zoom => _pixelsPerFrame == null ? 1.0 : _pixelsPerFrame! / fit;

  double get scroll => _scroll;
  double _scroll = 0;

  double get verticalScroll => _verticalScroll;
  double _verticalScroll = 0;

  double get trackWidth => _trackWidth;
  double _trackWidth = 1000;

  double get rowsHeight => _rowsHeight;
  double _rowsHeight = 200;

  int _rows = 0;

  TimelineView get view => TimelineView(pixelsPerFrame, _scroll);

  double get visible => math.max(
    1.0,
    (_trackWidth - TimelineMetrics.padL - TimelineMetrics.padR) /
        pixelsPerFrame,
  );

  /// Extra horizontal scroll headroom past the timeline span so bars can always be extended further right.
  double get horizontalHeadroom =>
      math.max(visible * 0.25, (minSpan?.call() ?? 0).toDouble());

  /// Total frame range covered by the overview strip (never shorter than [span] or the currently visible end).
  double get overviewSpan => math.max(span.toDouble(), _scroll + visible);

  /// Extra vertical scroll headroom below the last row so the bottom row never sticks to the edge.
  static double get verticalHeadroom => TimelineMetrics.row * 3;

  /// Open-ended rightward scroll: only clamped at frame 0 on the left so the
  /// timeline behaves as an infinite Ableton-style canvas (`0 → ∞`).
  double clampScroll(double s) => (!s.isFinite || s <= 0.0) ? 0.0 : s;

  double clampVerticalScroll(int rows) => _verticalScroll
      .clamp(
        0.0,
        math.max(
          0.0,
          rows * TimelineMetrics.row + verticalHeadroom - _rowsHeight,
        ),
      )
      .toDouble();

  /// Updates track dimensions and clamps both scrolls.
  void layout({
    required double trackWidth,
    required double rowsHeight,
    required int rows,
  }) {
    _trackWidth = trackWidth;
    _rowsHeight = rowsHeight;
    _rows = rows;
    _scroll = clampScroll(_scroll);
    _verticalScroll = clampVerticalScroll(rows);
  }

  /// Zooms to [z] relative to [fit], keeping frame [anchor] where it is on screen.
  /// Allows zooming out below 1 so users can see past the current project length without snapping to Fit.
  void setZoom(double z, {required int anchor}) {
    if (!z.isFinite) return;
    final nz = z.clamp(TimelineMetrics.minZoom, TimelineMetrics.maxZoom);
    final a = anchor, ax = view.x(a);
    final nextPpf = fit * nz;
    _pixelsPerFrame = nextPpf;
    _scroll = clampScroll(a - (ax - TimelineMetrics.padL) / nextPpf);
    _zoomChanged.fire();
    _horizontalChanged.fire();
    notifyListeners();
  }

  /// Sets both relative zoom [z] and scroll position [scroll] in one step (for animated zoom-to-selection / zoom-back).
  void setZoomAndScroll(double z, double scroll) {
    if (!z.isFinite || !scroll.isFinite) return;
    final nz = z.clamp(TimelineMetrics.minZoom, TimelineMetrics.maxZoom);
    _pixelsPerFrame = fit * nz;
    _scroll = clampScroll(scroll);
    _zoomChanged.fire();
    _horizontalChanged.fire();
    notifyListeners();
  }

  /// Explicitly fits the whole [span] into the track width and returns scroll to frame 0.
  void fitToSpan() {
    _pixelsPerFrame = null;
    _scroll = 0;
    _zoomChanged.fire();
    _horizontalChanged.fire();
    notifyListeners();
  }

  /// Keeps frame [f] in view: jumps when it leaves, nudges in the outer 8 %.
  /// Automatically detaches from initial Fit when playback runs past the right edge.
  void follow(int f) {
    if (_trackWidth <= 0) return;
    final v = view, x = v.x(f);
    final right = _trackWidth - TimelineMetrics.padR;
    if (_pixelsPerFrame == null && _scroll <= 0) {
      if (x <= right) return;
      freezeScale();
    }
    final was = _scroll;
    if (x < 0 || x > right) {
      _scroll = clampScroll(f - visible * .1);
    } else {
      final margin = _trackWidth * .08;
      if (margin > 0) {
        if (x < margin) {
          _scroll = clampScroll(
            _scroll - visible * .04 * ((margin - x) / margin),
          );
        } else if (x > right - margin) {
          _scroll = clampScroll(
            _scroll + visible * .04 * ((x - (right - margin)) / margin),
          );
        }
      }
    }
    if (_scroll != was) {
      _horizontalChanged.fire();
      notifyListeners();
    }
  }

  /// Scrolls so that frame [s] is at the left end.
  void scrollTo(double s) {
    if (!s.isFinite) return;
    final next = clampScroll(s);
    if (next == _scroll) return;
    _scroll = next;
    _horizontalChanged.fire();
    notifyListeners();
  }

  void scrollBy(double pixels) {
    if (!pixels.isFinite) return;
    final next = clampScroll(_scroll + pixels / view.pixelsPerFrame);
    if (next == _scroll) return;
    _scroll = next;
    _horizontalChanged.fire();
    notifyListeners();
  }

  double get maxVerticalScroll => math.max(
    0.0,
    _rows * TimelineMetrics.row + verticalHeadroom - _rowsHeight,
  );

  /// Scrolls the rows down by [pixels].
  void scrollRowsBy(double pixels) {
    if (!pixels.isFinite) return;
    final next = (_verticalScroll + pixels)
        .clamp(0.0, maxVerticalScroll)
        .toDouble();
    if (next == _verticalScroll) return;
    _verticalScroll = next;
    _verticalChanged.fire();
    notifyListeners();
  }

  /// Jumps the vertical row scroll directly to [offset] (used by the vertical scrollbar).
  void scrollRowsTo(double offset) {
    if (!offset.isFinite) return;
    final next = offset.clamp(0.0, maxVerticalScroll).toDouble();
    if (next == _verticalScroll) return;
    _verticalScroll = next;
    _verticalChanged.fire();
    notifyListeners();
  }

  /// Ensures [rowIndex] is inside the vertical viewport; scrolls it toward the centre only when out of view.
  void revealRow(int rowIndex, int totalRows) {
    if (rowIndex < 0 || rowIndex >= totalRows || _rowsHeight <= 0) return;
    final rowTop = rowIndex * TimelineMetrics.row;
    final rowBottom = rowTop + TimelineMetrics.row;
    if (rowTop >= _verticalScroll &&
        rowBottom <= _verticalScroll + _rowsHeight) {
      return;
    }
    final max = math.max(
      0.0,
      totalRows * TimelineMetrics.row + verticalHeadroom - _rowsHeight,
    );
    final next = (rowTop + TimelineMetrics.row / 2 - _rowsHeight / 2)
        .clamp(0.0, max)
        .toDouble();
    if (next == _verticalScroll) return;
    _verticalScroll = next;
    _verticalChanged.fire();
    notifyListeners();
  }
}

class _ViewportSignal extends ChangeNotifier {
  void fire() => notifyListeners();
}
