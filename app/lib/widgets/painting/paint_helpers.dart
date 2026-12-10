// Shared CustomPainter drawing helpers (Draw, glyph, drawStar, paintInk, drawWell, toolText, dashed).
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';

/// A painter that calls [fn]. It repaints when [key] changes.
class Draw extends CustomPainter {
  const Draw(this.fn, [this.key]);
  final void Function(Canvas canvas, Size size) fn;
  final Object? key;
  @override
  void paint(Canvas canvas, Size size) => fn(canvas, size);
  @override
  bool shouldRepaint(Draw o) => o.key != key;
}

/// A square box of side [size] painted by [fn]. It repaints when [key] changes.
Widget glyph(double size, void Function(Canvas, Size) fn, [Object? key]) =>
    SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: Draw(fn, key)),
    );

/// Paints a five-pointed star, filled or outlined.
void drawStar(Canvas c, Size s, Color col, bool fill) {
  final ctr = Offset(s.width / 2, s.height / 2 + .5),
      ro = s.width * .46,
      ri = ro * .45;
  final p = Path();
  for (var i = 0; i < 10; i++) {
    final rr = i.isEven ? ro : ri, an = -math.pi / 2 + i * math.pi / 5;
    final pt = ctr + Offset(math.cos(an) * rr, math.sin(an) * rr);
    i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
  }
  p.close();
  c.drawPath(
    p,
    Paint()
      ..color = col
      ..style = fill ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeJoin = StrokeJoin.round,
  );
}

/// A painted glyph for an [IconPress] tile: fills the tile, in the ink the press gives.
Widget Function(Color) paintInk(CustomPainter Function(Color ink) glyph) =>
    (ink) => SizedBox.expand(child: CustomPaint(painter: glyph(ink)));

/// Fills [s] with the dark rounded well a card's drawing sits in, and gives its outline to clip to.
RRect drawWell(Canvas c, Size s) {
  final body = RRect.fromRectAndRadius(Offset.zero & s, Shape.r(8));
  c.drawRRect(body, Paint()..color = Grey.g07);
  return body;
}

/// Draws a line of text in a painter, anchored by [ax] / [ay] (0 left/top, 1 right/bottom).
void toolText(
  Canvas c,
  String s,
  Offset at,
  TextStyle st, {
  double ax = 0,
  double ay = 0,
}) {
  final tp = lineText(s, st);
  tp.paint(c, at - Offset(tp.width * ax, tp.height * ay));
  tp.dispose();
}

/// A straight dashed line from [p] to [q]: [on] long, [off] apart.
void dashed(
  Canvas c,
  Offset p,
  Offset q,
  Color ink,
  double wide,
  double on,
  double off,
) {
  final line = Paint()
        ..color = ink
        ..strokeWidth = wide,
      far = (q - p).distance;
  for (var d = 0.0; d < far; d += on + off) {
    c.drawLine(
      Offset.lerp(p, q, d / far)!,
      Offset.lerp(p, q, ((d + on) / far).clamp(0.0, 1.0))!,
      line,
    );
  }
}
