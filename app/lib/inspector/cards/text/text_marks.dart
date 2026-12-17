// Live vector typography marks for the Text card's compact numeric rows
// (mirroring transform/row_marks.dart): each glyph reads at a glance without
// reading its word and responds subtly to the live parameter value.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Two T glyphs (small left, large right) whose height ratio tracks font size.
void drawTextSize(Canvas c, Size s, Color ink, double value) {
  final t = (value / 0.25).clamp(0.25, 1.0);
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  final bot = s.height - 1.2;
  // Small reference T on the left.
  final smallTop = bot - s.height * 0.44;
  c
    ..drawLine(Offset(1.0, smallTop), Offset(4.4, smallTop), p)
    ..drawLine(Offset(2.7, smallTop), Offset(2.7, bot), p);
  // Larger T on the right growing with size.
  final bigTop = bot - s.height * (0.58 + 0.26 * t);
  c
    ..drawLine(Offset(5.4, bigTop), Offset(s.width - 0.8, bigTop), p)
    ..drawLine(
      Offset((5.4 + s.width - 0.8) * 0.5, bigTop),
      Offset((5.4 + s.width - 0.8) * 0.5, bot),
      p,
    );
}

/// Slanted serif I glyph that tilts live with the oblique angle.
void drawTextSlant(Canvas c, Size s, Color ink, double degrees) {
  // Show a gentle canonical italic tilt at 0° so the icon reads immediately,
  // then lean further as slant increases.
  final rad = ((degrees == 0 ? 14.0 : degrees) * math.pi / 180.0).clamp(
    -0.6,
    0.6,
  );
  final dx = math.sin(rad) * (s.height * 0.42);
  final cx = s.width * 0.5;
  final top = 1.6;
  final bot = s.height - 1.6;
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(Offset(cx + dx - 2.0, top), Offset(cx + dx + 2.2, top), p)
    ..drawLine(Offset(cx + dx, top), Offset(cx - dx, bot), p)
    ..drawLine(Offset(cx - dx - 2.2, bot), Offset(cx - dx + 2.0, bot), p);
}

/// Baseline rule with a letter bar rising or sinking according to baseline shift.
void drawTextBaseline(Canvas c, Size s, Color ink, double shiftEm) {
  final baseY = s.height * 0.78;
  final lift = (shiftEm * 3.0).clamp(-2.0, 3.2);
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;
  // Reference baseline rule.
  c.drawLine(
    Offset(0.8, baseY),
    Offset(s.width - 0.8, baseY),
    Paint()
      ..color = ink.withValues(alpha: 0.45)
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round,
  );
  // Shifted A glyph above/below the baseline.
  final footY = (baseY - 1.4 - lift).clamp(4.5, s.height - 1.0);
  final topY = (footY - 5.2).clamp(1.0, footY - 3.0);
  final cx = s.width * 0.5;
  c
    ..drawLine(Offset(cx, topY), Offset(cx - 2.6, footY), p)
    ..drawLine(Offset(cx, topY), Offset(cx + 2.6, footY), p)
    ..drawLine(
      Offset(cx - 1.4, (topY + footY) * 0.58),
      Offset(cx + 1.4, (topY + footY) * 0.58),
      p..strokeWidth = 1.0,
    );
}

/// Two letter stems over a horizontal double-headed arrow whose gap follows tracking.
void drawTextTracking(Canvas c, Size s, Color ink, double tracking) {
  final t = ((tracking + 100.0) / 600.0).clamp(0.0, 1.0);
  final spread = 1.6 + t * 2.4;
  final cx = s.width * 0.5;
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  // Two vertical letter stems moving apart with tracking.
  c
    ..drawLine(
      Offset(cx - spread, 1.2),
      Offset(cx - spread, s.height * 0.54),
      p,
    )
    ..drawLine(
      Offset(cx + spread, 1.2),
      Offset(cx + spread, s.height * 0.54),
      p,
    );
  // Horizontal bidirectional arrow underneath.
  final ay = s.height - 2.0;
  final aPaint = Paint()
    ..color = ink.withValues(alpha: 0.8)
    ..strokeWidth = 1.0
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(Offset(1.4, ay), Offset(s.width - 1.4, ay), aPaint)
    ..drawLine(Offset(2.9, ay - 1.4), Offset(1.2, ay), aPaint)
    ..drawLine(Offset(2.9, ay + 1.4), Offset(1.2, ay), aPaint)
    ..drawLine(
      Offset(s.width - 2.9, ay - 1.4),
      Offset(s.width - 1.2, ay),
      aPaint,
    )
    ..drawLine(
      Offset(s.width - 2.9, ay + 1.4),
      Offset(s.width - 1.2, ay),
      aPaint,
    );
}

/// Vertical double-headed arrow beside two stacked text lines whose gap follows line height.
void drawTextLineHeight(Canvas c, Size s, Color ink, double lineHeight) {
  final t = ((lineHeight - 0.5) / 2.5).clamp(0.0, 1.0);
  final halfGap = 1.8 + t * 2.2;
  final midY = s.height * 0.5;
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  // Two stacked lines on the right.
  c
    ..drawLine(
      Offset(4.8, midY - halfGap),
      Offset(s.width - 1.0, midY - halfGap),
      p,
    )
    ..drawLine(
      Offset(4.8, midY + halfGap),
      Offset(s.width - 2.2, midY + halfGap),
      p,
    );
  // Vertical double-headed arrow on the left.
  final ax = 2.2;
  final aPaint = Paint()
    ..color = ink.withValues(alpha: 0.8)
    ..strokeWidth = 1.0
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(Offset(ax, 1.4), Offset(ax, s.height - 1.4), aPaint)
    ..drawLine(Offset(ax - 1.3, 2.8), Offset(ax, 1.2), aPaint)
    ..drawLine(Offset(ax + 1.3, 2.8), Offset(ax, 1.2), aPaint)
    ..drawLine(
      Offset(ax - 1.3, s.height - 2.8),
      Offset(ax, s.height - 1.2),
      aPaint,
    )
    ..drawLine(
      Offset(ax + 1.3, s.height - 2.8),
      Offset(ax, s.height - 1.2),
      aPaint,
    );
}

/// Two lines bounded by a movable right margin rail for Wrap at.
void drawTextWrapWidth(Canvas c, Size s, Color ink, double wrapAt) {
  final t = ((wrapAt - 4.0) / 36.0).clamp(0.0, 1.0);
  final rx = s.width * (0.58 + 0.30 * t);
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(
      Offset(1.0, s.height * 0.30),
      Offset(rx - 2.0, s.height * 0.30),
      p,
    )
    ..drawLine(
      Offset(1.0, s.height * 0.70),
      Offset(rx * 0.65, s.height * 0.70),
      p,
    )
    ..drawLine(
      Offset(rx, 1.2),
      Offset(rx, s.height - 1.2),
      Paint()
        ..color = ink.withValues(alpha: 0.85)
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round,
    );
}

/// Variable-font axis mark: weight thickens the stroke, width stretches the A.
void drawTextAxis(
  Canvas c,
  Size s,
  Color ink,
  String tag,
  double value,
  double min,
  double max,
) {
  final t = max > min ? ((value - min) / (max - min)).clamp(0.0, 1.0) : 0.5;
  final strokeW = tag == 'wght' ? (0.8 + t * 1.4) : 1.15;
  final spread = tag == 'wdth' ? (2.0 + t * 2.4) : 3.0;
  final cx = s.width * 0.5;
  final p = Paint()
    ..color = ink
    ..strokeWidth = strokeW
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(Offset(cx, 1.4), Offset(cx - spread, s.height - 1.4), p)
    ..drawLine(Offset(cx, 1.4), Offset(cx + spread, s.height - 1.4), p)
    ..drawLine(
      Offset(cx - spread * 0.52, s.height * 0.62),
      Offset(cx + spread * 0.52, s.height * 0.62),
      p..strokeWidth = math.min(strokeW, 1.4),
    );
}

/// Three horizontal dots (`⋯`) matching Figma's Type Settings trigger.
void drawMoreDots(Canvas c, Size s, Color ink) {
  final p = Paint()..color = ink;
  final cy = s.height * 0.5;
  final r = s.height * 0.11;
  for (final fx in const [0.22, 0.50, 0.78]) {
    c.drawCircle(Offset(s.width * fx, cy), r, p);
  }
}

/// Rounded backdrop pill icon (`Bg` toggle).
void drawBackdropMark(Canvas c, Size s, Color ink, {bool filled = false}) {
  final rect = Rect.fromLTWH(1.2, 2.0, s.width - 2.4, s.height - 4.0);
  final rr = RRect.fromRectAndRadius(rect, const Radius.circular(2.4));
  if (filled) {
    c.drawRRect(rr, Paint()..color = ink);
  } else {
    c.drawRRect(
      rr,
      Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15,
    );
    c.drawLine(
      Offset(3.2, s.height * 0.5),
      Offset(s.width - 3.2, s.height * 0.5),
      Paint()
        ..color = ink
        ..strokeWidth = 1.15
        ..strokeCap = StrokeCap.round,
    );
  }
}

/// Backdrop mode: unified block vs per-line bars.
void drawBackdropMode(Canvas c, Size s, Color ink, {required bool perLine}) {
  final p = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.15;
  if (!perLine) {
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(1.5, 1.8, s.width - 3.0, s.height - 3.6),
        const Radius.circular(2.0),
      ),
      p,
    );
  } else {
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(1.5, 1.8, s.width - 3.0, s.height * 0.34),
        const Radius.circular(1.4),
      ),
      p,
    );
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(1.5, s.height * 0.56, s.width * 0.68, s.height * 0.30),
        const Radius.circular(1.4),
      ),
      p,
    );
  }
}

/// Horizontal padding arrow (`↔`) whose span responds subtly to pad X.
void drawPadXMark(Canvas c, Size s, Color ink, double value) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final cy = s.height * 0.5;
  final inset = 1.0 + (1.0 - (value / 2.0).clamp(0.0, 1.0)) * 0.8;
  final l = inset;
  final r = s.width - inset;
  c
    ..drawLine(Offset(l, cy), Offset(r, cy), p)
    ..drawLine(Offset(l + 2.2, cy - 2.0), Offset(l, cy), p)
    ..drawLine(Offset(l + 2.2, cy + 2.0), Offset(l, cy), p)
    ..drawLine(Offset(r - 2.2, cy - 2.0), Offset(r, cy), p)
    ..drawLine(Offset(r - 2.2, cy + 2.0), Offset(r, cy), p);
}

/// Vertical padding arrow (`↕`) whose span responds subtly to pad Y.
void drawPadYMark(Canvas c, Size s, Color ink, double value) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final cx = s.width * 0.5;
  final inset = 1.0 + (1.0 - (value / 2.0).clamp(0.0, 1.0)) * 0.8;
  final t = inset;
  final b = s.height - inset;
  c
    ..drawLine(Offset(cx, t), Offset(cx, b), p)
    ..drawLine(Offset(cx - 2.0, t + 2.2), Offset(cx, t), p)
    ..drawLine(Offset(cx + 2.0, t + 2.2), Offset(cx, t), p)
    ..drawLine(Offset(cx - 2.0, b - 2.2), Offset(cx, b), p)
    ..drawLine(Offset(cx + 2.0, b - 2.2), Offset(cx, b), p);
}

/// Corner radius arc (`╭`) bending live with radius value.
void drawRadiusMark(Canvas c, Size s, Color ink, double value) {
  final r = 1.2 + value.clamp(0.0, 1.0) * (s.width * 0.55);
  final p = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round;
  final path = Path()
    ..moveTo(1.8, s.height - 1.8)
    ..lineTo(1.8, 1.8 + r)
    ..quadraticBezierTo(1.8, 1.8, 1.8 + r, 1.8)
    ..lineTo(s.width - 1.8, 1.8);
  c.drawPath(path, p);
}

/// Proportional metrics mark: two glyph boxes tightening when proportional/half-width.
void drawMetricsMark(Canvas c, Size s, Color ink, int mode) {
  final p = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.15;
  final w1 = mode == 0 ? s.width * 0.34 : s.width * 0.42;
  final w2 = mode == 0
      ? s.width * 0.34
      : (mode == 1 ? s.width * 0.24 : s.width * 0.18);
  final gap = mode == 0 ? 1.8 : 1.0;
  final startX = (s.width - (w1 + w2 + gap)) * 0.5;
  c.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(startX, 2.2, w1, s.height - 4.4),
      const Radius.circular(1.2),
    ),
    p,
  );
  c.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(startX + w1 + gap, 2.2, w2, s.height - 4.4),
      const Radius.circular(1.2),
    ),
    p,
  );
}

/// Kinsoku line-break guard mark: two lines with a margin guard dot.
void drawKinsokuMark(Canvas c, Size s, Color ink) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(Offset(1.4, 3.2), Offset(s.width - 3.6, 3.2), p)
    ..drawLine(
      Offset(1.4, s.height - 3.2),
      Offset(s.width - 5.2, s.height - 3.2),
      p,
    )
    ..drawLine(
      Offset(s.width - 1.6, 1.8),
      Offset(s.width - 1.6, s.height - 1.8),
      p,
    );
  c.drawCircle(
    Offset(s.width - 3.2, s.height - 3.2),
    1.05,
    Paint()..color = ink,
  );
}

/// Hanging punctuation mark: margin rule with period `。` hanging outside.
void drawHangingMark(Canvas c, Size s, Color ink) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  final rx = s.width * 0.66;
  c
    ..drawLine(Offset(1.4, 3.5), Offset(rx - 1.5, 3.5), p)
    ..drawLine(Offset(1.4, s.height - 3.5), Offset(rx - 1.5, s.height - 3.5), p)
    ..drawLine(Offset(rx, 1.8), Offset(rx, s.height - 1.8), p);
  c.drawCircle(
    Offset(s.width - 1.9, s.height - 3.5),
    1.3,
    Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1,
  );
}

/// Hyphenation mark: wrapped bar ending with `-`.
void drawHyphenMark(Canvas c, Size s, Color ink) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(Offset(1.4, 3.6), Offset(s.width * 0.56, 3.6), p)
    ..drawLine(Offset(s.width * 0.72, 3.6), Offset(s.width - 1.4, 3.6), p)
    ..drawLine(
      Offset(1.4, s.height - 3.6),
      Offset(s.width * 0.72, s.height - 3.6),
      p,
    );
}

/// Auto-fit shrink-to-box mark: outer frame with inward corners.
void drawAutoFitMark(Canvas c, Size s, Color ink) {
  final p = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round;
  c.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(1.4, 1.4, s.width - 2.8, s.height - 2.8),
      const Radius.circular(1.8),
    ),
    p,
  );
  c
    ..drawLine(Offset(3.6, 3.6), Offset(5.6, 5.6), p)
    ..drawLine(
      Offset(s.width - 3.6, s.height - 3.6),
      Offset(s.width - 5.6, s.height - 5.6),
      p,
    );
}

/// Smart typography arrow mark (`→`).
void drawSmartArrowMark(Canvas c, Size s, Color ink) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final cy = s.height * 0.5;
  c
    ..drawLine(Offset(1.8, cy), Offset(s.width - 2.0, cy), p)
    ..drawLine(Offset(s.width - 4.6, cy - 2.6), Offset(s.width - 1.8, cy), p)
    ..drawLine(Offset(s.width - 4.6, cy + 2.6), Offset(s.width - 1.8, cy), p);
}

/// Split granularity icons: 0=None, 1=Letters, 2=Words, 3=Lines, 4=Contours.
void drawSplitMark(Canvas c, Size s, Color ink, int mode) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.3
    ..strokeCap = StrokeCap.round;
  final cy = s.height * 0.5;
  switch (mode) {
    case 0:
      c.drawLine(Offset(1.8, cy), Offset(s.width - 1.8, cy), p);
    case 1:
      for (final fx in const [0.22, 0.50, 0.78]) {
        c.drawLine(
          Offset(s.width * fx, cy - 2.4),
          Offset(s.width * fx, cy + 2.4),
          p,
        );
      }
    case 2:
      c
        ..drawLine(Offset(1.6, cy), Offset(s.width * 0.42, cy), p)
        ..drawLine(Offset(s.width * 0.58, cy), Offset(s.width - 1.6, cy), p);
    case 3:
      c
        ..drawLine(Offset(1.8, cy - 2.4), Offset(s.width - 1.8, cy - 2.4), p)
        ..drawLine(Offset(1.8, cy + 2.4), Offset(s.width - 3.6, cy + 2.4), p);
    default:
      final r = Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15;
      final cx = s.width * 0.5;
      c
        ..drawRect(Rect.fromLTWH(2.0, cy - 3.0, cx - 3.2, 2.4), r)
        ..drawRect(Rect.fromLTWH(2.0, cy + 0.6, cx - 3.2, 2.4), r)
        ..drawRect(Rect.fromLTWH(cx + 1.2, cy - 3.0, cx - 3.2, 6.0), r);
  }
}

/// Freeform text box shape silhouettes: 0=Rect, 1=Circle, 2=Diamond, 3=Arch, 4=Path.
void drawBoxShapeMark(Canvas c, Size s, Color ink, int kind) {
  final p = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.15
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final cx = s.width * 0.5;
  final cy = s.height * 0.5;
  final r = s.shortestSide * 0.38;
  switch (kind) {
    case 0:
      c.drawRect(
        Rect.fromCenter(center: Offset(cx, cy), width: r * 2, height: r * 1.7),
        p,
      );
    case 1:
      c.drawCircle(Offset(cx, cy), r, p);
    case 2:
      c.drawPath(
        Path()
          ..moveTo(cx, cy - r)
          ..lineTo(cx + r, cy)
          ..lineTo(cx, cy + r)
          ..lineTo(cx - r, cy)
          ..close(),
        p,
      );
    case 3:
      c.drawPath(
        Path()
          ..moveTo(cx - r, cy + r)
          ..lineTo(cx - r, cy)
          ..arcToPoint(Offset(cx + r, cy), radius: Radius.circular(r))
          ..lineTo(cx + r, cy + r)
          ..close(),
        p,
      );
    default:
      c.drawPath(
        Path()
          ..moveTo(cx - r, cy + r * 0.7)
          ..cubicTo(
            cx - r * 0.3,
            cy - r,
            cx + r * 0.3,
            cy + r,
            cx + r,
            cy - r * 0.7,
          ),
        p,
      );
  }
}

/// Wrap-around exclusion silhouettes: 0=Off, 1=Circle, 2=Left, 3=Right, 4=Path.
void drawAvoidShapeMark(Canvas c, Size s, Color ink, int kind) {
  final p = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.1
    ..strokeCap = StrokeCap.round;
  final fill = Paint()..color = ink;
  final w = s.width;
  final h = s.height;
  switch (kind) {
    case 0:
      c
        ..drawLine(Offset(2.2, 2.2), Offset(w - 2.2, h - 2.2), p)
        ..drawCircle(Offset(w * 0.5, h * 0.5), w * 0.34, p);
    case 1:
      c
        ..drawCircle(Offset(w * 0.5, h * 0.5), w * 0.22, fill)
        ..drawLine(Offset(1.4, 2.2), Offset(w - 1.4, 2.2), p)
        ..drawLine(Offset(1.4, h - 2.2), Offset(w - 1.4, h - 2.2), p);
    case 2:
      c
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(1.5, 2.2, w * 0.34, h - 4.4),
            const Radius.circular(1.2),
          ),
          fill,
        )
        ..drawLine(Offset(w * 0.6, 3.0), Offset(w - 1.4, 3.0), p)
        ..drawLine(Offset(w * 0.6, h * 0.5), Offset(w - 1.4, h * 0.5), p)
        ..drawLine(Offset(w * 0.6, h - 3.0), Offset(w - 1.4, h - 3.0), p);
    case 3:
      c
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(w - 1.5 - w * 0.34, 2.2, w * 0.34, h - 4.4),
            const Radius.circular(1.2),
          ),
          fill,
        )
        ..drawLine(Offset(1.4, 3.0), Offset(w * 0.4, 3.0), p)
        ..drawLine(Offset(1.4, h * 0.5), Offset(w * 0.4, h * 0.5), p)
        ..drawLine(Offset(1.4, h - 3.0), Offset(w * 0.4, h - 3.0), p);
    default:
      drawBoxShapeMark(c, s, ink, 4);
  }
}

/// Ruby mark: two tiny furigana dots hovering above a parent character bar.
void drawRubyMark(Canvas c, Size s, Color ink) {
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.25
    ..strokeCap = StrokeCap.round;
  c
    ..drawCircle(Offset(s.width * 0.36, 2.4), 1.0, Paint()..color = ink)
    ..drawCircle(Offset(s.width * 0.64, 2.4), 1.0, Paint()..color = ink)
    ..drawLine(
      Offset(2.0, s.height - 2.6),
      Offset(s.width - 2.0, s.height - 2.6),
      p,
    );
}

/// Emphasis mark: three sesame dots hovering above a character bar.
void drawEmphasisMark(Canvas c, Size s, Color ink) {
  final dot = Paint()..color = ink;
  for (final fx in const [0.24, 0.50, 0.76]) {
    c.drawCircle(Offset(s.width * fx, 2.5), 1.05, dot);
  }
  c.drawLine(
    Offset(1.8, s.height - 2.6),
    Offset(s.width - 1.8, s.height - 2.6),
    Paint()
      ..color = ink
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round,
  );
}

/// Tatechuyoko mark: framed vertical cell containing two upright side-by-side strokes (`[||]`).
void drawTatechuyokoMark(Canvas c, Size s, Color ink) {
  final frame = Paint()
    ..color = ink.withValues(alpha: 0.55)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;
  c.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(1.2, 1.4, s.width - 2.4, s.height - 2.8),
      const Radius.circular(1.8),
    ),
    frame,
  );
  final p = Paint()
    ..color = ink
    ..strokeWidth = 1.25
    ..strokeCap = StrokeCap.round;
  c
    ..drawLine(
      Offset(s.width * 0.36, 3.4),
      Offset(s.width * 0.36, s.height - 3.4),
      p,
    )
    ..drawLine(
      Offset(s.width * 0.64, 3.4),
      Offset(s.width * 0.64, s.height - 3.4),
      p,
    );
}
