// Timeline helpers: ruler tick spacing and the timeline's icon set.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show GlyphKind;

// ---------------------------------------------------------------- ruler ticks

double majorTickSpacing(double ppf, int fps) {
  final steps = {
    1,
    2,
    5,
    10,
    fps ~/ 2,
    fps,
    2 * fps,
    5 * fps,
    10 * fps,
    30 * fps,
    60 * fps,
  }.where((f) => f > 0).toList()..sort();
  return steps
      .firstWhere((f) => f * ppf >= 70, orElse: () => steps.last)
      .toDouble();
}

double fineTickSpacing(double ppf, int fps, double major) {
  final steps = {
    1,
    2,
    5,
    10,
    fps ~/ 2,
    fps,
    2 * fps,
    5 * fps,
    10 * fps,
  }.where((f) => f > 0 && f < major && major % f == 0 && f * ppf >= 12);
  var best = major;
  for (final f in steps) {
    if ((f * ppf - 30).abs() < (best * ppf - 30).abs()) best = f.toDouble();
  }
  return best;
}

// ---------------------------------------------------------------- glyphs

enum TimelineGlyphs implements GlyphKind {
  eye,
  eyeOff,
  solo,
  lock,
  unlock,
  clip,
  caretR,
  caretD,
  play,
  pause,
  toStart,
  toEnd,
  stepBack,
  stepFwd,
  loop,
  clamp,
  fit,
  plus,
  minus,
  grip,
  more,
  link,
  snap;

  @override
  String get skin => 'tp.$name';
  @override
  // The stroke width on the centred 12-unit grid used by [draw].
  double stroke(double w) => 1.2;
  @override
  void draw(Canvas c, Size s, Paint line, Paint fill) {
    c.translate(s.width / 2, s.height / 2);
    c.scale(s.shortestSide / 12);
    Path tri(
      double x0,
      double y0,
      double x1,
      double y1,
      double x2,
      double y2,
    ) => Path()
      ..moveTo(x0, y0)
      ..lineTo(x1, y1)
      ..lineTo(x2, y2)
      ..close();
    switch (this) {
      case TimelineGlyphs.eye:
        c.drawPath(
          Path()
            ..moveTo(-5.5, 0)
            ..quadraticBezierTo(0, -6, 5.5, 0)
            ..quadraticBezierTo(0, 6, -5.5, 0),
          line,
        );
        c.drawCircle(Offset.zero, 1.7, fill);
      case TimelineGlyphs.eyeOff:
        c.drawPath(
          Path()
            ..moveTo(-5.5, -1)
            ..quadraticBezierTo(0, 4, 5.5, -1),
          line,
        );
        c.drawLine(const Offset(-3, 2), const Offset(-4, 3.6), line);
        c.drawLine(const Offset(0, 3), const Offset(0, 4.8), line);
        c.drawLine(const Offset(3, 2), const Offset(4, 3.6), line);
      case TimelineGlyphs.solo:
        c.drawCircle(Offset.zero, 4.6, line);
        c.drawCircle(Offset.zero, 1.8, fill);
      case TimelineGlyphs.lock:
      case TimelineGlyphs.unlock:
        c.drawRRect(RRect.fromLTRBR(-3.6, 0, 3.6, 5.2, Shape.r(1.2)), line);
        final sh = Path()
          ..moveTo(-2.3, 0)
          ..lineTo(-2.3, -1.8)
          ..arcTo(
            Rect.fromCircle(center: const Offset(0, -1.8), radius: 2.3),
            math.pi,
            math.pi,
            false,
          );
        if (this == TimelineGlyphs.lock) sh.lineTo(2.3, 0);
        c.drawPath(sh, line);
      case TimelineGlyphs.clip:
        // ↳ bent-arrow: "this layer is clipped to the one below."
        c.drawLine(const Offset(-3.5, -4.5), const Offset(-3.5, 1), line);
        c.drawLine(const Offset(-3.5, 1), const Offset(3, 1), line);
        c.drawPath(
          Path()
            ..moveTo(1, -1.5)
            ..lineTo(3.5, 1)
            ..lineTo(1, 3.5),
          line,
        );
      case TimelineGlyphs.caretR:
        c.drawPath(tri(-2, -3.6, 2.8, 0, -2, 3.6), fill);
      case TimelineGlyphs.caretD:
        c.drawPath(tri(-3.6, -2, 3.6, -2, 0, 2.8), fill);
      case TimelineGlyphs.play:
        c.drawPath(tri(-3, -4.6, 4.8, 0, -3, 4.6), fill);
      case TimelineGlyphs.pause:
        c.drawRect(const Rect.fromLTRB(-3.6, -4.4, -1, 4.4), fill);
        c.drawRect(const Rect.fromLTRB(1, -4.4, 3.6, 4.4), fill);
      case TimelineGlyphs.toStart:
        c.drawRect(const Rect.fromLTRB(-5, -4.6, -3.8, 4.6), fill);
        c.drawPath(tri(5, -4.6, -2.2, 0, 5, 4.6), fill);
      case TimelineGlyphs.toEnd:
        c.drawRect(const Rect.fromLTRB(3.8, -4.6, 5, 4.6), fill);
        c.drawPath(tri(-5, -4.6, 2.2, 0, -5, 4.6), fill);
      case TimelineGlyphs.stepBack:
        c.drawPath(tri(3, -4.2, -3, 0, 3, 4.2), fill);
      case TimelineGlyphs.stepFwd:
        c.drawPath(tri(-3, -4.2, 3, 0, -3, 4.2), fill);
      case TimelineGlyphs.loop:
        c.drawRRect(RRect.fromLTRBR(-5, -3, 5, 3, Shape.r(3)), line);
        c.drawPath(tri(1.5, -5.6, 4.6, -3, 1.5, -.4), fill);
      case TimelineGlyphs.clamp:
        // [ ] work-area loop bracket.
        c.drawPath(
          Path()
            ..moveTo(-2.2, -4.4)
            ..lineTo(-4.6, -4.4)
            ..lineTo(-4.6, 4.4)
            ..lineTo(-2.2, 4.4),
          line,
        );
        c.drawPath(
          Path()
            ..moveTo(2.2, -4.4)
            ..lineTo(4.6, -4.4)
            ..lineTo(4.6, 4.4)
            ..lineTo(2.2, 4.4),
          line,
        );
        c.drawLine(const Offset(-2.0, 0), const Offset(2.0, 0), line);
      case TimelineGlyphs.fit:
        for (final sx in const [-1.0, 1.0]) {
          for (final sy in const [-1.0, 1.0]) {
            c.drawPath(
              Path()
                ..moveTo(sx * 5, sy * 1.8)
                ..lineTo(sx * 5, sy * 5)
                ..lineTo(sx * 1.8, sy * 5),
              line,
            );
          }
        }
      case TimelineGlyphs.plus:
        c.drawLine(const Offset(-4, 0), const Offset(4, 0), line);
        c.drawLine(const Offset(0, -4), const Offset(0, 4), line);
      case TimelineGlyphs.minus:
        c.drawLine(const Offset(-4, 0), const Offset(4, 0), line);
      case TimelineGlyphs.grip:
        for (final y in const [-3.2, 0.0, 3.2]) {
          c.drawCircle(Offset(-1.7, y), 0.95, fill);
          c.drawCircle(Offset(1.7, y), 0.95, fill);
        }
      case TimelineGlyphs.more:
        for (final y in const [-3.4, 0.0, 3.4]) {
          c.drawCircle(Offset(0, y), 1.05, fill);
        }
      case TimelineGlyphs.link:
        c.save();
        c.rotate(-math.pi / 4);
        final left = Path()
          ..moveTo(-1.1, -2.1)
          ..lineTo(-3.3, -2.1)
          ..arcToPoint(
            const Offset(-3.3, 2.1),
            radius: const Radius.circular(2.1),
            clockwise: false,
          )
          ..lineTo(-1.1, 2.1);
        final right = Path()
          ..moveTo(1.1, -2.1)
          ..lineTo(3.3, -2.1)
          ..arcToPoint(
            const Offset(3.3, 2.1),
            radius: const Radius.circular(2.1),
            clockwise: true,
          )
          ..lineTo(1.1, 2.1);
        c.drawPath(left, line);
        c.drawPath(right, line);
        c.drawLine(const Offset(-2.1, 0), const Offset(2.1, 0), line);
        c.restore();
      case TimelineGlyphs.snap:
        final magnet = Path()
          ..moveTo(-3.2, -4.0)
          ..lineTo(-3.2, 0.8)
          ..arcToPoint(
            const Offset(3.2, 0.8),
            radius: const Radius.circular(3.2),
            clockwise: false,
          )
          ..lineTo(3.2, -4.0);
        c.drawPath(magnet, line);
        c.drawLine(const Offset(-4.0, -2.0), const Offset(-2.4, -2.0), line);
        c.drawLine(const Offset(2.4, -2.0), const Offset(4.0, -2.0), line);
    }
  }
}
