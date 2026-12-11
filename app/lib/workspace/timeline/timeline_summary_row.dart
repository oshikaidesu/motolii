// Pinned multi-selection Summary row rendered under the timeline ruler: aggregates keyframes across
// all selected unlocked layers into one row for vertical-slice selection, slide, and stretch.
import 'dart:math' as math;

import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph, Glyphs;
import 'package:motolii/widgets/gestures/single_pointer.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart'
    show stretchHandlePositions, stretchHandleReachPx;
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

/// Aggregated keyframe data across all multi-selected unlocked layers.
class TimelineSummaryData {
  const TimelineSummaryData({
    required this.layerCount,
    required this.totalKeyCount,
    required this.frames,
    required this.keysByFrame,
    required this.allKeys,
    required this.pickedFrames,
    required this.partialFrames,
  });

  /// Number of selected layers summarized by this row.
  final int layerCount;

  /// Total keyframe occurrences across the summarized layers.
  final int totalKeyCount;

  /// Sorted unique frame numbers that hold at least one keyframe.
  final List<int> frames;

  /// Vertical slice of `(layer, frame, property: null)` keys at each unique frame.
  final Map<int, List<SelectedKeyframe>> keysByFrame;

  /// Every summarized keyframe across all selected unlocked layers.
  final List<SelectedKeyframe> allKeys;

  /// Frames where every summarized key at that frame is currently selected.
  final Set<int> pickedFrames;

  /// Frames where some (but not all) summarized keys at that frame are selected.
  final Set<int> partialFrames;

  bool get isEmpty => frames.isEmpty;

  /// Computes summary data for [selectedLayers], or returns null unless >= 2 layers are selected and >= 1 key exists.
  static TimelineSummaryData? fromLayers({
    required List<Layer> selectedLayers,
    required Set<SelectedKeyframe> pickedKeys,
    bool Function(int layerId)? isLocked,
  }) {
    if (selectedLayers.length < 2) return null;
    final byFrame = <int, List<SelectedKeyframe>>{};
    final all = <SelectedKeyframe>[];
    var total = 0;
    for (final l in selectedLayers) {
      if (isLocked?.call(l.id) ?? false) continue;
      for (final f in l.keys) {
        final k = (layer: l.id, frame: f, property: null);
        (byFrame[f] ??= <SelectedKeyframe>[]).add(k);
        all.add(k);
        total++;
      }
    }
    if (byFrame.isEmpty) return null;
    final frames = byFrame.keys.toList()..sort();
    final picked = <int>{};
    final partial = <int>{};
    for (final f in frames) {
      final slice = byFrame[f]!;
      var hit = 0;
      for (final k in slice) {
        if (pickedKeys.any((p) => p.layer == k.layer && p.frame == k.frame)) {
          hit++;
        }
      }
      if (hit == slice.length) {
        picked.add(f);
      } else if (hit > 0) {
        partial.add(f);
      }
    }
    return TimelineSummaryData(
      layerCount: selectedLayers.length,
      totalKeyCount: total,
      frames: frames,
      keysByFrame: byFrame,
      allKeys: all,
      pickedFrames: picked,
      partialFrames: partial,
    );
  }

  /// Convenience builder reading the active multi-selection from [ws].
  static TimelineSummaryData? of(WorkspaceController ws) {
    if (ws.many.length < 2) return null;
    final flags = RowFlags(ws);
    final selected = [
      for (final l in ws.layers)
        if (ws.many.contains(l.id)) l,
    ];
    return fromLayers(
      selectedLayers: selected,
      pickedKeys: ws.keys,
      isLocked: flags.isEffectivelyLocked,
    );
  }

  /// All summarized keys whose frame lies within `[lo, hi]` inclusive.
  List<SelectedKeyframe> keysInRange(int lo, int hi) => [
    for (final f in frames)
      if (f >= lo && f <= hi) ...keysByFrame[f]!,
  ];
}

/// Hit-test target on the pinned Summary track row.
sealed class SummaryHit {
  const SummaryHit();
}

final class SummaryStretchHit extends SummaryHit {
  const SummaryStretchHit({
    required this.isLeft,
    required this.lo,
    required this.hi,
  });
  final bool isLeft;
  final int lo;
  final int hi;
}

final class SummaryKeyHit extends SummaryHit {
  const SummaryKeyHit(this.frame);
  final int frame;
}

final class SummaryBlankHit extends SummaryHit {
  const SummaryBlankHit();
}

/// Pure hit-test at horizontal coordinate [dx] on the Summary track.
/// Direct keyframe diamonds always win over the outer `[` / `]` stretch grips.
SummaryHit hitTestSummaryTrack({
  required TimelineSummaryData data,
  required TimelineView view,
  required double dx,
  required (int, int)? stretchHandles,
  int Function(int layerId, int frame)? previewFrameOf,
}) {
  int? bestFrame;
  var bestDist = Shape.z(8);
  for (final f in data.frames) {
    final slice = data.keysByFrame[f]!;
    final shownFrame = previewFrameOf == null
        ? f
        : previewFrameOf(slice.first.layer, f);
    final dist = (dx - view.x(shownFrame)).abs();
    if (dist <= bestDist) {
      bestDist = dist;
      bestFrame = f;
    }
  }
  if (bestFrame != null) return SummaryKeyHit(bestFrame);
  if (stretchHandles case (final lo, final hi)?) {
    final grips = stretchHandlePositions(view, lo, hi);
    final dL = (dx - grips.leftX).abs();
    final dR = (dx - grips.rightX).abs();
    if (dL <= stretchHandleReachPx && (dL <= dR || dR > stretchHandleReachPx)) {
      return SummaryStretchHit(isLeft: true, lo: lo, hi: hi);
    }
    if (dR <= stretchHandleReachPx) {
      return SummaryStretchHit(isLeft: false, lo: lo, hi: hi);
    }
  }
  return const SummaryBlankHit();
}

/// Left label-column row aligned with [TimelineSummaryTrack].
class TimelineSummaryLabel extends StatelessWidget {
  const TimelineSummaryLabel({
    super.key,
    required this.data,
    required this.onSelectAll,
  });

  final TimelineSummaryData data;
  final VoidCallback onSelectAll;

  @override
  Widget build(BuildContext context) {
    final allPicked = data.pickedFrames.length == data.frames.length;
    return Container(
      key: const ValueKey('ws-tl-summary-label'),
      height: TimelineMetrics.row,
      padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
      decoration: BoxDecoration(
        color: Grey.light ? Grey.g13 : Grey.g10,
        border: Border(bottom: BorderSide(color: Grey.g20)),
      ),
      child: Pressable(
        tip:
            'Select all ${data.totalKeyCount} keyframes across ${data.layerCount} layers',
        onTap: onSelectAll,
        builder: (_, hot) => Row(
          children: [
            Glyph(
              Glyphs.grid,
              size: Shape.z(11),
              color: allPicked || hot ? Accent.ink : Grey.g63,
            ),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: Text(
                '${data.layerCount} layers',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(allPicked || hot ? Grey.g100 : Grey.g76)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Text(
              '${data.frames.length}k',
              maxLines: 1,
              style: TextStyles.micro(Grey.g56),
            ),
          ],
        ),
      ),
    );
  }
}

/// Right track-column pinned row displaying consolidated keyframes across selected layers.
class TimelineSummaryTrack extends StatefulWidget {
  const TimelineSummaryTrack({
    super.key,
    required this.ws,
    required this.data,
    required this.viewport,
    required this.drag,
  });

  final WorkspaceController ws;
  final TimelineSummaryData data;
  final TimelineViewport viewport;
  final TrackDrag drag;

  @override
  State<TimelineSummaryTrack> createState() => _TimelineSummaryTrackState();
}

class _TimelineSummaryTrackState extends State<TimelineSummaryTrack> {
  int? _pointer;
  Offset? _downPos;
  SummaryHit? _downHit;
  bool _dragging = false;
  bool _marquee = false;
  (double, double)? _marqueeX;
  MouseCursor _cursor = SystemMouseCursors.basic;

  bool _onKey(KeyEvent e) {
    if (e is KeyDownEvent &&
        e.logicalKey == LogicalKeyboardKey.escape &&
        _marquee &&
        _pointer != null) {
      _onCancel(_pointer!);
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  SummaryHit _hitAt(double dx) => hitTestSummaryTrack(
    data: widget.data,
    view: widget.viewport.view,
    dx: dx,
    stretchHandles: widget.drag.stretchHandles,
    previewFrameOf: (layerId, frame) =>
        widget.drag.previewKeyFrame(layerId, frame),
  );

  void _updateHover(Offset p) {
    final hit = _hitAt(p.dx);
    final next = switch (hit) {
      SummaryStretchHit() => SystemMouseCursors.resizeColumn,
      SummaryKeyHit() => SystemMouseCursors.grab,
      SummaryBlankHit() => SystemMouseCursors.basic,
    };
    if (next != _cursor) setState(() => _cursor = next);
  }

  void _onDown(int pointer, Offset p) {
    if (_pointer != null) return;
    _pointer = pointer;
    _downPos = p;
    _dragging = false;
    _marquee = false;
    _marqueeX = null;
    final hit = _hitAt(p.dx);
    _downHit = hit;
    if (hit is SummaryKeyHit) {
      final slice = widget.data.keysByFrame[hit.frame] ?? const [];
      if (slice.isEmpty) return;
      final shift = HardwareKeyboard.instance.isShiftPressed;
      final allPicked = widget.data.pickedFrames.contains(hit.frame);
      if (shift) {
        final next = Set<SelectedKeyframe>.of(widget.ws.keys);
        if (allPicked) {
          next.removeWhere(
            (k) => slice.any((s) => s.layer == k.layer && s.frame == k.frame),
          );
        } else {
          next.addAll(slice);
        }
        widget.ws.pickKeys(next);
      } else if (!allPicked) {
        widget.ws.pickKeys(slice);
      }
    }
  }

  void _onMove(int pointer, Offset p) {
    if (pointer != _pointer) return;
    final origin = _downPos!;
    if (!_dragging) {
      if ((p - origin).distance < Gestures.dragSlop) return;
      _dragging = true;
      final hit = _downHit ?? _hitAt(origin.dx);
      switch (hit) {
        case SummaryStretchHit(:final isLeft, :final lo, :final hi):
          widget.drag.beginSummaryStretch(isLeft: isLeft, lo: lo, hi: hi);
        case SummaryKeyHit(:final frame):
          final slice = widget.data.keysByFrame[frame] ?? const [];
          final keys = widget.ws.keys.isNotEmpty
              ? widget.ws.keys.toList()
              : slice;
          widget.drag.beginSummarySlide(keys, frame);
        case SummaryBlankHit():
          _marquee = true;
          setState(() => _marqueeX = (origin.dx, p.dx));
          return;
      }
    }
    if (_marquee) {
      setState(() => _marqueeX = (origin.dx, p.dx));
      return;
    }
    widget.drag.move(p);
  }

  void _onUp(int pointer, Offset p) {
    if (pointer != _pointer) return;
    final wasDragging = _dragging;
    final wasMarquee = _marquee;
    final marquee = _marqueeX;
    final hit = _downHit;
    _pointer = null;
    _downPos = null;
    _downHit = null;
    _dragging = false;
    _marquee = false;
    if (_marqueeX != null) setState(() => _marqueeX = null);

    if (wasMarquee && marquee != null) {
      final v = widget.viewport.view;
      final f0 = v.frameAt(math.min(marquee.$1, marquee.$2)).floor();
      final f1 = v.frameAt(math.max(marquee.$1, marquee.$2)).ceil();
      final found = widget.data.keysInRange(f0, f1);
      if (HardwareKeyboard.instance.isShiftPressed) {
        widget.ws.pickKeys({...widget.ws.keys, ...found});
      } else {
        widget.ws.pickKeys(found);
      }
      return;
    }
    if (wasDragging) {
      widget.drag.up(keep: true);
      return;
    }
    // Plain click on blank space clears keyframe selection while keeping layer multi-selection intact.
    if (hit is SummaryBlankHit && !HardwareKeyboard.instance.isShiftPressed) {
      widget.ws.clearKeys();
    }
  }

  void _onCancel(int pointer) {
    if (pointer != _pointer) return;
    final wasDragging = _dragging && !_marquee;
    _pointer = null;
    _downPos = null;
    _downHit = null;
    _dragging = false;
    _marquee = false;
    if (_marqueeX != null) setState(() => _marqueeX = null);
    if (wasDragging) widget.drag.up(keep: false);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: _dragging && !_marquee ? SystemMouseCursors.grabbing : _cursor,
    onHover: (e) => _updateHover(e.localPosition),
    onExit: (_) {
      if (_cursor != SystemMouseCursors.basic) {
        setState(() => _cursor = SystemMouseCursors.basic);
      }
    },
    child: SinglePointerSurface(
      key: const ValueKey('ws-tl-summary-track'),
      onDown: _onDown,
      onMove: _onMove,
      onUp: _onUp,
      onCancel: _onCancel,
      child: SizedBox(
        height: TimelineMetrics.row,
        child: ClipRect(
          child: CustomPaint(
            size: Size.infinite,
            painter: _TimelineSummaryPainter(
              data: widget.data,
              viewport: widget.viewport,
              drag: widget.drag,
              marqueeX: _marqueeX,
            ),
          ),
        ),
      ),
    ),
  );
}

class _TimelineSummaryPainter extends CustomPainter {
  _TimelineSummaryPainter({
    required this.data,
    required this.viewport,
    required this.drag,
    required this.marqueeX,
  }) : super(repaint: Listenable.merge([viewport.horizontalChanged, drag]));

  final TimelineSummaryData data;
  final TimelineViewport viewport;
  final TrackDrag drag;
  final (double, double)? marqueeX;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Grey.light ? Grey.g13 : Grey.g10;
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      Paint()
        ..color = Grey.g20
        ..strokeWidth = 1,
    );

    final v = viewport.view;
    final cy = size.height / 2;

    // Subtle span connecting first and last summarized keyframe.
    if (data.frames.length >= 2) {
      final firstSlice = data.keysByFrame[data.frames.first]!;
      final lastSlice = data.keysByFrame[data.frames.last]!;
      final x0 = v.x(
        drag.previewKeyFrame(firstSlice.first.layer, data.frames.first),
      );
      final x1 = v.x(
        drag.previewKeyFrame(lastSlice.first.layer, data.frames.last),
      );
      if (x1 > x0) {
        canvas.drawLine(
          Offset(x0, cy),
          Offset(x1, cy),
          Paint()
            ..color = Grey.g26
            ..strokeWidth = 1.5,
        );
      }
    }

    // Selected stretch span + outer `[` / `]` bracket grips (kept clear of diamonds).
    if (drag.stretchHandles case (final lo, final hi)?) {
      final lx = v.x(lo);
      final rx = v.x(hi);
      final grips = stretchHandlePositions(v, lo, hi);
      canvas.drawLine(
        Offset(lx, cy),
        Offset(rx, cy),
        Paint()
          ..color = Accent.ink.withValues(alpha: 0.7)
          ..strokeWidth = 2,
      );
      final bracketPaint = Paint()
        ..color = Accent.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.square;
      final halfH = Shape.z(6);
      const cap = 3.5;
      for (final (gx, dir) in [(grips.leftX, 1.0), (grips.rightX, -1.0)]) {
        final path = Path()
          ..moveTo(gx + dir * cap, cy - halfH)
          ..lineTo(gx, cy - halfH)
          ..lineTo(gx, cy + halfH)
          ..lineTo(gx + dir * cap, cy + halfH);
        canvas.drawPath(path, bracketPaint);
      }
    }

    // Draw consolidated keyframe diamonds (shifted live during drags).
    for (final f in data.frames) {
      final slice = data.keysByFrame[f]!;
      final shownF = drag.previewKeyFrame(slice.first.layer, f);
      final x = v.x(shownF);
      if (x < -12 || x > size.width + 12) continue;
      final full = data.pickedFrames.contains(f);
      final part = data.partialFrames.contains(f);
      final r = full ? TimelineMetrics.keyPicked : TimelineMetrics.key;
      final diamond = Path()
        ..moveTo(x, cy - r)
        ..lineTo(x + r, cy)
        ..lineTo(x, cy + r)
        ..lineTo(x - r, cy)
        ..close();
      canvas.drawPath(
        diamond,
        Paint()
          ..color = full
              ? Accent.ink
              : (part ? Accent.ink.withValues(alpha: 0.55) : Grey.g76),
      );
      if (!full) {
        canvas.drawPath(
          diamond,
          Paint()
            ..color = Grey.g10
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
      }
    }

    // Horizontal marquee range overlay.
    if (marqueeX case (final a, final b)?) {
      final rect = Rect.fromLTRB(
        math.min(a, b),
        2,
        math.max(a, b),
        size.height - 2,
      );
      canvas.drawRect(rect, Paint()..color = WindowTokens.accent.withAlpha(22));
      canvas.drawRect(
        rect,
        Paint()
          ..color = WindowTokens.accent.withValues(alpha: 0.75)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(_TimelineSummaryPainter old) =>
      old.data != data || old.marqueeX != marqueeX;
}
