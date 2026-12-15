// The easing graph.

import 'package:motolii/workspace/tool_panel/ease/ease_graph_painter.dart';
import 'package:motolii/workspace/easing/ease.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_tool.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_handle.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_speed.dart';

import 'package:motolii/widgets/gestures/two_finger_gestures.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;

/// The graph: value up, time across.
/// The user drags handles, and only a drag or hover repaints it. The two ends each stand on a bar, left and right,
/// and are dragged up and down them. [onEnd] receives which end moved and how far, measured in the bars' own scale:
/// 1 is the distance between the two key values as they first were. [ends] is where the ends stand.
/// With [jump] on, a dashed line shows the value jumping there, as the keys it creates will.
class EaseGraph extends StatefulWidget {
  const EaseGraph({
    super.key,
    required this.ease,
    required this.span,
    required this.frame,
    this.moment,
    required this.onChanged,
    this.onEnd,
    this.onEndMove,
    this.onEndCancel,
    this.endSays,
    this.jump = true,
    this.overshoot = false,
    this.beats = const [],
    this.trial,
    this.onion,
    this.ends = (0, 1),
    this.cancelSeq = 0,
    this.speedMode = false,
    this.siblings = const [],
    this.speedScale,
  });

  final Ease ease;

  /// Where the start and end stand on their bars, in the bars' scale.
  final (double, double) ends;

  /// What all the cards make together, drawn faint behind the card being edited.
  final Ease? onion;

  /// The span being edited, or null for none.
  final EaseSpan? span;

  final int frame;
  final ValueListenable<int>? moment;

  final ValueChanged<Ease> onChanged;

  /// Called when an end drag is released ([onEnd]), updated ([onEndMove]), or cancelled ([onEndCancel]).
  final void Function(bool start, double by)? onEnd, onEndMove;
  final VoidCallback? onEndCancel;

  /// The text shown beside the dragged end, describing the value it now gives.
  final String? Function(bool start, double by)? endSays;

  /// [jump] draws the dashed jump at a dragged end. [overshoot] lets the view and the handles go past 0 and 1,
  final bool jump, overshoot;

  /// Progress of a preview of the easing, 0 to 1, shown when there is no span to follow (ease_trial.dart).
  final double? trial;

  /// Where the document's beats fall in the span, 0 to 1. Each gets a line, and a handle snaps to one it comes near,
  /// as on the timeline's grid.
  final List<double> beats;

  /// Incremented by the host when Escape cancels an active drag so the graph clears its drag state immediately.
  final int cancelSeq;

  /// When true, renders and edits the analytic Speed Graph (`|f'(u)|`) instead of the Value Graph.
  final bool speedMode;
  final List<SiblingVelocity> siblings;
  final SpeedScale? speedScale;
  @override
  State<EaseGraph> createState() => _EaseGraphState();
}

class _EaseGraphState extends State<EaseGraph> {
  int? _drag, _hot;
  double? _endAt;
  double _endFrom = 0;
  // The vertical range, frozen while something is dragged so the graph does not move under the pointer.
  (double, double)? _reachHeld;
  double? _speedMaxHeld;
  // Where the drag began, and where the handle was then. The handle moves by the pointer's movement
  Offset _from = Offset.zero, _handle = Offset.zero;
  Offset _curveP1 = Offset.zero, _curveP2 = Offset.zero;
  Ease? _curveStartEase;
  double _curveU = 0.5;
  static const _curveBody = 200;

  @override
  void didUpdateWidget(EaseGraph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.cancelSeq != widget.cancelSeq ||
            oldWidget.speedMode != widget.speedMode) &&
        _drag != null) {
      _drag = _endAt = _reachHeld = _speedMaxHeld = _curveStartEase = null;
    }
  }

  (double, double) get _reach =>
      _reachHeld ??
      easeFit(widget.ease, widget.overshoot, widget.ends, widget.onion);

  double get _speedMaxY {
    if (_speedMaxHeld != null) return _speedMaxHeld!;
    var m = evaluateEaseSpeed(widget.ease, steps: 64).maxY;
    for (final s in widget.siblings) {
      m = math.max(m, s.peakSpeed * 1.18);
    }
    return math.max(2.0, m);
  }

  Offset _spx(Rect g, double u, double v) => Offset(
    g.left + u.clamp(0.0, 1.0) * g.width,
    g.bottom - (v / _speedMaxY).clamp(0.0, 1.05) * g.height,
  );
  Offset _px(Rect g, Offset v) => easePx(
    g,
    _reach,
    Offset(v.dx, widget.ends.$1 + (widget.ends.$2 - widget.ends.$1) * v.dy),
  );

  int? _near(Rect g, Offset p) {
    if (widget.speedMode) {
      if (speedHandlesFor(widget.ease) case final sh?) {
        final d0 = (_spx(g, sh.outHandle.dx, sh.outHandle.dy) - p).distance;
        final d1 = (_spx(g, sh.inHandle.dx, sh.inHandle.dy) - p).distance;
        if (d0 <= 14 || d1 <= 14) return d0 <= d1 ? 0 : 1;
        final curve = evaluateEaseSpeed(widget.ease, steps: 48);
        for (final pt in curve.samples) {
          if ((_spx(g, pt.u, pt.speed) - p).distance <= 10.0) {
            return _curveBody;
          }
        }
      }
      return null;
    }
    if (widget.onEnd != null && widget.span != null) {
      final reach = Shape.z(9);
      if ((p.dx - (g.left - easeBarOut)).abs() < reach) return easeEnd;
      if ((p.dx - (g.right + easeBarOut)).abs() < reach) return easeEnd + 1;
    }
    final d = [
      for (final (i, h) in easeHandles(widget.ease).indexed)
        ((_px(g, Offset(h.x, h.y)) - p).distance, i),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (d.isNotEmpty && d.first.$1 <= 14) return d.first.$2;
    // Direct curve-body bend hit (lower priority than handles/end bars).
    if (widget.ease.kind == EaseKind.bezier && !easeOther(widget.ease)) {
      for (var i = 2; i <= 18; i++) {
        final u = i / 20.0;
        final pt = _px(g, Offset(u, widget.ease.at(u)));
        if ((pt - p).distance <= 10.0) return _curveBody;
      }
    }
    return null;
  }

  void _take(Rect g, int? which, Offset at) {
    _drag = which;
    _from = at;
    if (widget.speedMode) {
      if (which != null) _speedMaxHeld = _speedMaxY;
      if (which == _curveBody) {
        _curveStartEase = widget.ease;
        return;
      }
      if (which != null && (which == 0 || which == 1)) {
        final sh = speedHandlesFor(widget.ease);
        if (sh != null) {
          _handle = which == 0 ? sh.outHandle : sh.inHandle;
        }
      }
      return;
    }
    if (which != null) _reachHeld = _reach;
    if (which == _curveBody) {
      _curveP1 = widget.ease.p1;
      _curveP2 = widget.ease.p2;
      _curveU = ((at.dx - g.left) / math.max(1.0, g.width)).clamp(0.15, 0.85);
      return;
    }
    if (which != null && which >= easeEnd) {
      _endFrom = which == easeEnd ? widget.ends.$1 : widget.ends.$2;
    }
    final hs = easeHandles(widget.ease);
    if (which != null && which < hs.length) {
      _handle = Offset(hs[which].x, hs[which].y);
    }
  }

  void _move(Rect g, Offset p) {
    if (widget.speedMode) {
      final maxY = _speedMaxY;
      final noSnap =
          HardwareKeyboard.instance.isMetaPressed ||
          HardwareKeyboard.instance.isControlPressed;
      if (_drag == _curveBody && _curveStartEase != null) {
        final du = (p.dx - _from.dx) / math.max(1.0, g.width);
        final dv = -(p.dy - _from.dy) / math.max(1.0, g.height);
        var next = easeFromSpeedBodyDrag(
          _curveStartEase!,
          du,
          dv,
          allowOvershoot: widget.overshoot,
        );
        if (!noSnap && widget.siblings.isNotEmpty) {
          final pk = evaluateEaseSpeed(next, steps: 48).peakU;
          for (final sib in widget.siblings) {
            if ((sib.peakU - pk).abs() * g.width <= 6.0) {
              next = easeFromSpeedBodyDrag(
                _curveStartEase!,
                du + (sib.peakU - pk),
                dv,
                allowOvershoot: widget.overshoot,
              );
              break;
            }
          }
        }
        widget.onChanged(next);
        return;
      }
      if (_drag == 0 || _drag == 1) {
        var u = ((p.dx - g.left) / math.max(1.0, g.width)).clamp(0.0, 1.0);
        if (!noSnap) {
          for (final b in widget.beats) {
            if ((b - u).abs() * g.width <= Shape.z(6)) u = b;
          }
        }
        final v = ((g.bottom - p.dy) / math.max(1.0, g.height) * maxY).clamp(
          0.0,
          speedMaxClamp,
        );
        widget.onChanged(
          easeFromSpeedHandle(
            widget.ease,
            outgoing: _drag == 0,
            u: u,
            v: v,
            mirror: HardwareKeyboard.instance.isAltPressed,
            allowOvershoot: widget.overshoot,
          ),
        );
      }
      return;
    }
    final (lo, hi) = _reach;
    final (y0, y1) = widget.ends;
    if (_drag == _curveBody) {
      final dx = (p.dx - _from.dx) / g.width;
      final dy =
          -(p.dy - _from.dy) /
          g.height *
          (hi - lo) /
          ((y1 - y0).abs() < 1e-6 ? 1 : y1 - y0);
      final minY = widget.overshoot ? lo : 0.0;
      final maxY = widget.overshoot ? hi : 1.0;
      // Weight each Bezier handle by proximity to the grab point along t so left/right bends feel local.
      final w1 = 2.0 * (1.0 - _curveU);
      final w2 = 2.0 * _curveU;
      final p1 = Offset(
        (_curveP1.dx + dx * w1 * 0.9).clamp(0.0, 1.0),
        (_curveP1.dy + dy * w1 * 1.15).clamp(minY, maxY),
      );
      final p2 = Offset(
        (_curveP2.dx + dx * w2 * 0.9).clamp(0.0, 1.0),
        (_curveP2.dy + dy * w2 * 1.15).clamp(minY, maxY),
      );
      widget.onChanged(widget.ease.withHandles(p1, p2));
      return;
    }
    if (_drag! >= easeEnd) {
      setState(
        () => _endAt = (lo + (g.bottom - p.dy) / g.height * (hi - lo)).clamp(
          lo + .02,
          hi - .02,
        ),
      );
      return widget.onEndMove?.call(_drag == easeEnd, _endAt! - _endFrom);
    }
    final hs = easeHandles(widget.ease);
    if (_drag! >= hs.length) return;
    final h = hs[_drag!], d = (p - _from) * h.damping;
    var u = (_handle.dx + d.dx / g.width).clamp(0.0, 1.0);
    final v =
        _handle.dy -
        d.dy / g.height * (hi - lo) / ((y1 - y0).abs() < 1e-6 ? 1 : y1 - y0);
    if (!HardwareKeyboard.instance.isMetaPressed &&
        !HardwareKeyboard.instance.isControlPressed) {
      for (final b in widget.beats) {
        if ((b - u).abs() * g.width <= Shape.z(6)) u = b;
      }
    }
    final clampedV = h.along
        ? u
        : h.overshoot || widget.overshoot
        ? v.clamp(lo, hi)
        : v.clamp(0.0, 1.0);
    // Holding Alt while dragging a Bezier handle mirrors the opposite handle symmetrically for clean S-curves.
    if (!h.param &&
        HardwareKeyboard.instance.isAltPressed &&
        widget.ease.kind == EaseKind.bezier &&
        !easeOther(widget.ease) &&
        (_drag == 0 || _drag == 1)) {
      final a = Offset(u, clampedV);
      final b = Offset(
        (1.0 - u).clamp(0.0, 1.0),
        (1.0 - clampedV).clamp(
          widget.overshoot ? lo : 0.0,
          widget.overshoot ? hi : 1.0,
        ),
      );
      widget.onChanged(
        _drag == 0
            ? widget.ease.withHandles(a, b)
            : widget.ease.withHandles(b, a),
      );
      return;
    }
    widget.onChanged(h.moved(u, clampedV));
  }

  void _let(_) {
    final end = _drag, at = _endAt;
    setState(() {
      _drag = _endAt = _reachHeld = _speedMaxHeld = _curveStartEase = null;
    });
    if (end != null && end >= easeEnd && at != null) {
      widget.onEnd?.call(end == easeEnd, at - _endFrom);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final g = easeBox(box.biggest);
      final active = _drag ?? _hot;
      final cursor = active == null
          ? MouseCursor.defer
          : active >= easeEnd && active != _curveBody
          ? SystemMouseCursors.resizeUpDown
          : (_drag != null
                ? SystemMouseCursors.grabbing
                : SystemMouseCursors.grab);
      return MouseRegion(
        cursor: cursor,
        onHover: (e) {
          final n = _near(g, e.localPosition);
          if (n != _hot) setState(() => _hot = n);
        },
        onExit: (_) {
          if (_hot != null) setState(() => _hot = null);
        },
        child: GestureDetector(
          supportedDevices: pressingDevices,
          behavior: HitTestBehavior.opaque,
          onPanDown: (d) {
            _take(g, _near(g, d.localPosition), d.localPosition);
            if (_drag != null) setState(() {});
          },
          onPanUpdate: (d) {
            if (_drag != null) _move(g, d.localPosition);
          },
          onPanEnd: _let,
          onPanCancel: () {
            final wasEnd =
                _drag != null && _drag! >= easeEnd && _drag != _curveBody;
            setState(() {
              _drag = _endAt = _reachHeld = _speedMaxHeld = _curveStartEase =
                  null;
            });
            if (wasEnd) widget.onEndCancel?.call();
          },
          child: Stack(
            children: [
              CustomPaint(
                size: box.biggest,
                painter: EaseGraphPainter(
                  ease: widget.ease,
                  from: widget.span?.from,
                  to: widget.span?.to,
                  frame: widget.frame,
                  moment: widget.moment,
                  active: _drag ?? _hot,
                  dragging: _drag != null,
                  endAt: _endAt,
                  jump: widget.jump,
                  beats: widget.beats,
                  trial: widget.trial,
                  overshoot: widget.overshoot,
                  onion: widget.onion,
                  ends: widget.ends,
                  reach: _reach,
                  speedMode: widget.speedMode,
                  siblings: widget.siblings,
                  speedScale: widget.speedScale,
                  speedMaxY: _speedMaxHeld,
                ),
              ),
              if (_drag != null && _drag! >= easeEnd && _endAt != null
                      ? widget.endSays?.call(
                          _drag == easeEnd,
                          _endAt! - _endFrom,
                        )
                      : null
                  case final says?)
                Positioned(
                  left: _drag == easeEnd ? g.left + 10 : null,
                  right: _drag == easeEnd + 1
                      ? box.maxWidth - g.right + 10
                      : null,
                  top: (easePx(g, _reach, Offset(0, _endAt!)).dy - 18).clamp(
                    0.0,
                    math.max(0.0, box.maxHeight - 16),
                  ),
                  child: IgnorePointer(
                    child: Text(
                      says,
                      key: const ValueKey('ease-end-says'),
                      style: TextStyles.value(Grey.g95)
                          .copyWith(fontSize: TextStyles.px(10)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ).withHints([
        const ActionHint.drag('movepoint'),
        const ActionHint.alt('mirror'),
        if (widget.beats.isNotEmpty) const ActionHint.cmd('nosnap'),
        const ActionHint.esc('cancel'),
      ]);
    },
  );
}
