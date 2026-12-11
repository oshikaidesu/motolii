// The whole project in miniature under the tracks. The visible part is
// highlighted and can be dragged. Dragging either end of the visible window
// zooms the lanes
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/widgets/gestures/two_finger_gestures.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';

enum _Grab { body, start, end }

class TimelineOverview extends StatefulWidget {
  const TimelineOverview({
    super.key,
    required this.from,
    required this.to,
    required this.total,
    required this.span,
    this.duration,
    required this.frame,
    this.moment,
    required this.onScrollTo,
    required this.onZoom,
    this.work,
    this.loopNotifier,
  });
  final double from, to, total, span;
  final int? duration;
  final int frame;
  final ValueListenable<int>? moment;
  final ValueChanged<double> onScrollTo;
  final void Function(double zoom, int anchor) onZoom;
  final (int, int)? work;
  final ValueListenable<bool>? loopNotifier;
  @override
  State<TimelineOverview> createState() => _OverviewState();
}

class _OverviewState extends State<TimelineOverview> {
  bool _h = false;
  _Grab? _grab;
  _Grab? _hoverGrab;
  // Offset in frames from the thumb's left edge where the user grabbed it.
  double _grabOffsetFrames = 0;
  // Frozen anchor and initial span for edge/vertical-zoom drags so repeated moves never accumulate drift.
  int _edgeAnchor = 0;
  double _edgeStartSpan = 1;
  double _edgeStartDx = 0;
  double _bodyStartDy = 0;
  double _bodyStartSpan = 1;
  int _bodyZoomAnchor = 0;

  double _x(double f, double w) =>
      4 + f / math.max(1.0, widget.total) * (w - 8);

  double _frameAt(double dx, double w) =>
      (dx - 4) / math.max(1.0, w - 8) * math.max(1.0, widget.total);

  _Grab _hitTest(Offset p, double w) {
    final a = _x(widget.from, w), b = _x(widget.to, w);
    if ((p.dx - a).abs() <= 6) return _Grab.start;
    if ((p.dx - b).abs() <= 6) return _Grab.end;
    return _Grab.body;
  }

  MouseCursor get _cursor {
    final active = _grab ?? _hoverGrab;
    if (active == _Grab.start || active == _Grab.end) {
      return SystemMouseCursors.resizeLeftRight;
    }
    if (_grab == _Grab.body) return SystemMouseCursors.grabbing;
    return _h ? SystemMouseCursors.grab : MouseCursor.defer;
  }

  void _updateHover(Offset localPosition) {
    final box = context.findRenderObject() as RenderBox?;
    final w = box?.size.width ?? 0;
    final next = w > 0 ? _hitTest(localPosition, w) : _Grab.body;
    if (!_h || next != _hoverGrab) {
      setState(() {
        _h = true;
        _hoverGrab = next;
      });
    }
  }

  void _down(DragDownDetails d) {
    final w = (context.findRenderObject() as RenderBox).size.width;
    final grab = _hitTest(d.localPosition, w);
    setState(() => _grab = grab);
    if (grab == _Grab.body) {
      final f = _frameAt(d.localPosition.dx, w);
      final a = _x(widget.from, w), b = _x(widget.to, w);
      _bodyStartDy = d.localPosition.dy;
      _bodyStartSpan = math.max(1.0, widget.to - widget.from);
      _bodyZoomAnchor = f.round().clamp(0, math.max(1.0, widget.total).round());
      if (d.localPosition.dx >= a && d.localPosition.dx <= b) {
        // Grab inside the thumb: drag smoothly without jumping.
        _grabOffsetFrames = f - widget.from;
      } else {
        // Click outside the thumb: center the viewport on the clicked frame.
        _grabOffsetFrames = (widget.to - widget.from) / 2;
        widget.onScrollTo(f - _grabOffsetFrames);
      }
    } else {
      final dur = math.max(1.0, widget.total).round();
      _edgeAnchor = (grab == _Grab.start ? widget.to : widget.from)
          .round()
          .clamp(0, dur);
      _edgeStartSpan = math.max(1.0, widget.to - widget.from);
      _edgeStartDx = d.localPosition.dx;
    }
  }

  void _update(DragUpdateDetails d) {
    if (_grab == null) return;
    final w = (context.findRenderObject() as RenderBox).size.width;
    final dur = math.max(1.0, widget.total);
    final baseSpan = math.max(1.0, widget.span);
    final strip = math.max(1.0, w - 8);
    if (_grab == _Grab.body) {
      // Ableton Overview: dragging vertically zooms smoothly while horizontal drags scroll.
      final dy = d.localPosition.dy - _bodyStartDy;
      if (dy.abs() > 8) {
        final newSpan = (_bodyStartSpan * math.exp(-dy * 0.014)).clamp(
          6.0,
          dur,
        );
        widget.onZoom(baseSpan / newSpan, _bodyZoomAnchor);
      }
      final f = _frameAt(d.localPosition.dx, w);
      widget.onScrollTo(f - _grabOffsetFrames);
      return;
    }

    final totalDf = (d.localPosition.dx - _edgeStartDx) / strip * dur;
    final newSpan = math.max(
      6.0,
      _grab == _Grab.start
          ? _edgeStartSpan - totalDf
          : _edgeStartSpan + totalDf,
    );
    widget.onZoom(baseSpan / newSpan, _edgeAnchor);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: _cursor,
    onEnter: (e) => _updateHover(e.localPosition),
    onHover: (e) => _updateHover(e.localPosition),
    onExit: (_) => setState(() {
      _h = false;
      _hoverGrab = null;
    }),
    child: GestureDetector(
      supportedDevices: pressingDevices,
      behavior: HitTestBehavior.opaque,
      onPanDown: _down,
      onPanUpdate: _update,
      onPanEnd: (_) => setState(() => _grab = null),
      onPanCancel: () => setState(() => _grab = null),
      child: SizedBox(
        height: TimelineMetrics.overview,
        child: CustomPaint(
          painter: TimelineOverviewPainter(
            from: widget.from,
            to: widget.to,
            total: widget.total,
            duration: widget.duration ?? CompositionSettings.defaultDuration,
            frame: widget.frame,
            moment: widget.moment,
            hot: _h,
            work: widget.work,
            loopNotifier: widget.loopNotifier,
          ),
        ),
      ),
    ),
  ).withHints(const [ActionHint.drag('pan'), ActionHint.drag('zoom')]);
}
