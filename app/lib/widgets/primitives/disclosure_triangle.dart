import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';

/// The disclosure triangle on a card's heading.
/// It points right when the card is folded and down when it is open, so the user can see that the card folds before touching it.
class DisclosureTriangle extends StatelessWidget {
  const DisclosureTriangle({
    super.key,
    required this.open,
    this.hot = false,
    this.size = 10,
    this.color,
  });

  /// Fields: `open` is whether the card is open (the triangle points down); `hot` is whether the pointer is over the
  /// heading, which draws the triangle brighter when [color] is omitted.
  final bool open, hot;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final ink = color ?? (hot ? Grey.g95 : Grey.g56);
    return AnimatedRotation(
      turns: open ? .25 : 0,
      duration: Motion.durOf(context, Motion.spatialFastDur),
      curve: Motion.curveOf(context, Motion.spatialFastCurve),
      child: glyph(size, (c, s) => _drawFold(c, s, ink), ink),
    );
  }
}

void _drawFold(Canvas c, Size s, Color ink) => c.drawPath(
  Path()
    ..moveTo(s.width * .3, s.height * .12)
    ..lineTo(s.width * .7, s.height * .5)
    ..lineTo(s.width * .3, s.height * .88),
  Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round,
);
