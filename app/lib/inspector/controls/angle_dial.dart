import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart';

/// A dial for an angle. The user turns it by dragging around its centre, or drags the number beside it.
/// One turn of the pointer is one turn of the value, so the dial always follows the pointer's direction. A drag is one undo step.
class AngleDial extends StatefulWidget {
  const AngleDial({super.key, required this.id, required this.p});
  final String id;
  final Parameter p;
  @override
  State<AngleDial> createState() => _AngleDialState();
}

class _AngleDialState extends State<AngleDial> {
  final _focus = FocusNode(debugLabel: 'angle-dial');
  double? _last;
  double? _startVal;
  InspectorValues? _dragDoc;
  bool _hot = false;

  double _angle(Offset local) {
    // The dial is drawn around this centre. Its slot may be smaller than the size it asks for (InspectorSkin.glyph).
    final o = (context.size ?? const Size(22, 22)).center(Offset.zero);
    return math.atan2(local.dy - o.dy, local.dx - o.dx);
  }

  void _finish({required bool cancel}) {
    if (_last == null) return;
    final doc = _dragDoc;
    final start = _startVal;
    _last = null;
    _startVal = null;
    _dragDoc = null;
    if (cancel && doc != null && start != null) {
      doc.set(widget.id, start);
    }
    if (doc != null && !doc.isDisposed) doc.endGesture();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (_last != null) _finish(cancel: true);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final x = InspectorScope.of(context), doc = x.doc;
    return Focus(
      focusNode: _focus,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent &&
            e.logicalKey == LogicalKeyboardKey.escape &&
            _last != null) {
          _finish(cancel: true);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        onEnter: (_) => setState(() => _hot = true),
        onExit: (_) => setState(() => _hot = false),
        child: Listener(
          onPointerDown: (e) {
            if (e.buttons != kPrimaryButton) return;
            _focus.requestFocus();
            _last = _angle(e.localPosition);
            _startVal = doc.get(widget.id);
            _dragDoc = doc;
            doc.beginGesture();
          },
          onPointerMove: (e) {
            final last = _last;
            if (last == null) return;
            final a = _angle(e.localPosition);
            var d = a - last;
            if (d > math.pi) d -= 2 * math.pi;
            if (d < -math.pi) d += 2 * math.pi;
            _last = a;
            // The limits are those of a typed number, not the slider's ends. An angle in After Effects turns without end and counts
            // its revolutions. A closed range of at least one turn wraps around inside the range, as Godot's wrapf does.
            final p = widget.p, lo = p.typedMin, hi = p.typedMax;
            var v = (doc.get(widget.id) ?? 0) + d * 180 / math.pi;
            if (hi - lo >= 360) {
              v = v > hi
                  ? v - 360 * ((v - hi) / 360).ceil()
                  : (v < lo ? v + 360 * ((lo - v) / 360).ceil() : v);
            }
            doc.set(widget.id, p.typed(v).roundToDouble());
          },
          onPointerUp: (_) => _finish(cancel: false),
          onPointerCancel: (_) => _finish(cancel: true),
          // Repaints when its value changes, as a number field does (InspectorValues.watch), without rebuilding the Inspector.
          child: ListenableBuilder(
            listenable: doc.watch(widget.id),
            builder: (context, _) => CustomPaint(
              size: const Size(22, 22),
              painter: _DialPainter(
                doc.get(widget.id) ?? 0,
                _hot || _last != null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DialPainter extends CustomPainter {
  const _DialPainter(this.deg, this.hot);
  final double deg;
  final bool hot;
  @override
  void paint(Canvas c, Size s) {
    final o = s.center(Offset.zero), r = 9.0;
    c.drawCircle(o, r, Paint()..color = hot ? Grey.g38 : Grey.g26);
    final a = deg * math.pi / 180;
    c.drawArc(
      Rect.fromCircle(center: o, radius: r - 1.5),
      -math.pi / 2,
      a.clamp(-2 * math.pi, 2 * math.pi),
      false,
      Paint()
        ..color = Grey.g63
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    final tip = o + Offset(math.sin(a), -math.cos(a)) * (r - 1);
    c.drawLine(
      o,
      tip,
      Paint()
        ..color = Grey.g95
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round,
    );
    c.drawCircle(o, 1.8, Paint()..color = Grey.g95);
  }

  @override
  bool shouldRepaint(_DialPainter o) => o.deg != deg || o.hot != hot;
}
