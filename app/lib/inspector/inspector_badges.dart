import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart' show DarkGrey;
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Badge;

typedef _MarkPainter = void Function(Canvas c, Offset o, double u, Color ink);

Offset _pt(Offset o, double u, double x, double y) => o + Offset(x, y) * u;

Paint _fillPaint(Color ink, [double alpha = 1.0]) =>
    Paint()..color = alpha < 1.0 ? ink.withValues(alpha: alpha) : ink;

Paint _strokePaint(Color ink, double u, double w) => Paint()
  ..color = ink
  ..style = PaintingStyle.stroke
  ..strokeWidth = w * u
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

/// Draws the fallback stacked-layer mark in [ink], for use as the child of a [Badge].
/// The badge is 16 square and its corner radius is 0.32 of that.
void drawLayerMark(Canvas c, Size s, Color ink) {
  final u = s.width / 20, o = s.center(Offset.zero);
  Path dia(double y) => Path()
    ..moveTo(_pt(o, u, 0, y - 3.2).dx, _pt(o, u, 0, y - 3.2).dy)
    ..lineTo(_pt(o, u, 6, y).dx, _pt(o, u, 6, y).dy)
    ..lineTo(_pt(o, u, 0, y + 3.2).dx, _pt(o, u, 0, y + 3.2).dy)
    ..lineTo(_pt(o, u, -6, y).dx, _pt(o, u, -6, y).dy)
    ..close();
  c.drawPath(dia(2.2), _strokePaint(ink, u, 1.5));
  c.drawPath(dia(-1.8), _fillPaint(ink));
}

void _drawTransformMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.55);
  c
    ..drawLine(_pt(o, u, -5.6, 0), _pt(o, u, 5.6, 0), st)
    ..drawLine(_pt(o, u, 0, -5.6), _pt(o, u, 0, 5.6), st);
  for (final (dx, dy) in const [
    (1.0, 0.0),
    (-1.0, 0.0),
    (0.0, 1.0),
    (0.0, -1.0),
  ]) {
    final tip = _pt(o, u, dx * 5.8, dy * 5.8);
    final back = _pt(o, u, dx * 3.4, dy * 3.4);
    final perp = Offset(-dy, dx) * (2.1 * u);
    c.drawPath(
      Path()
        ..moveTo(back.dx + perp.dx, back.dy + perp.dy)
        ..lineTo(tip.dx, tip.dy)
        ..lineTo(back.dx - perp.dx, back.dy - perp.dy),
      st,
    );
  }
}

void _drawBlendingMark(Canvas c, Offset o, double u, Color ink) {
  final r = 4.1 * u;
  final st = _strokePaint(ink, u, 1.5);
  c
    ..drawCircle(_pt(o, u, -2.2, 0), r, st)
    ..drawCircle(_pt(o, u, 2.2, 0), r, _fillPaint(ink, 0.38))
    ..drawCircle(_pt(o, u, 2.2, 0), r, st);
}

void _drawFillMark(Canvas c, Offset o, double u, Color ink) {
  final p0 = _pt(o, u, 0, -5.8);
  final p1 = _pt(o, u, 4.8, -0.4);
  final p2 = _pt(o, u, 4.8, 5.4);
  final p3 = _pt(o, u, 0, 5.4);
  final p4 = _pt(o, u, -4.8, 5.4);
  final p5 = _pt(o, u, -4.8, -0.4);
  final drop = Path()
    ..moveTo(p0.dx, p0.dy)
    ..cubicTo(p1.dx, p1.dy, p2.dx, p2.dy, p3.dx, p3.dy)
    ..cubicTo(p4.dx, p4.dy, p5.dx, p5.dy, p0.dx, p0.dy)
    ..close();
  c.drawPath(drop, _fillPaint(ink));
}

void _drawStrokeMark(Canvas c, Offset o, double u, Color ink) {
  c.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromCenter(center: o, width: 9.6 * u, height: 9.6 * u),
      Radius.circular(2.4 * u),
    ),
    _strokePaint(ink, u, 1.9),
  );
}

void _drawPathsMark(Canvas c, Offset o, double u, Color ink) {
  final a = _pt(o, u, -4.8, 4.2);
  final c1 = _pt(o, u, -4.6, -3.6);
  final c2 = _pt(o, u, 4.6, 3.6);
  final b = _pt(o, u, 4.8, -4.2);
  final fill = _fillPaint(ink);
  c
    ..drawPath(
      Path()
        ..moveTo(a.dx, a.dy)
        ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, b.dx, b.dy),
      _strokePaint(ink, u, 1.6),
    )
    ..drawRect(
      Rect.fromCenter(center: a, width: 3.0 * u, height: 3.0 * u),
      fill,
    )
    ..drawRect(
      Rect.fromCenter(center: b, width: 3.0 * u, height: 3.0 * u),
      fill,
    );
}

void _drawTextMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.8);
  c
    ..drawLine(_pt(o, u, -4.6, -4.6), _pt(o, u, 4.6, -4.6), st)
    ..drawLine(_pt(o, u, 0, -4.6), _pt(o, u, 0, 5.0), st)
    ..drawLine(
      _pt(o, u, -2.2, 5.0),
      _pt(o, u, 2.2, 5.0),
      _strokePaint(ink, u, 1.4),
    );
}

void _drawGroupMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.5);
  final back = RRect.fromRectAndRadius(
    Rect.fromCenter(
      center: _pt(o, u, -1.6, -1.6),
      width: 7.4 * u,
      height: 7.4 * u,
    ),
    Radius.circular(1.8 * u),
  );
  final front = RRect.fromRectAndRadius(
    Rect.fromCenter(
      center: _pt(o, u, 1.8, 1.8),
      width: 7.4 * u,
      height: 7.4 * u,
    ),
    Radius.circular(1.8 * u),
  );
  c
    ..drawRRect(back, _fillPaint(ink, 0.35))
    ..drawRRect(back, st)
    ..drawRRect(front, st);
}

void _drawCameraMark(Canvas c, Offset o, double u, Color ink) {
  final fill = _fillPaint(ink);
  final a = _pt(o, u, 2.8, -1.4);
  final b = _pt(o, u, 6.0, -3.4);
  final d = _pt(o, u, 6.0, 3.4);
  final e = _pt(o, u, 2.8, 1.4);
  c
    ..drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: _pt(o, u, -1.4, 0),
          width: 8.0 * u,
          height: 6.4 * u,
        ),
        Radius.circular(1.6 * u),
      ),
      fill,
    )
    ..drawPath(
      Path()
        ..moveTo(a.dx, a.dy)
        ..lineTo(b.dx, b.dy)
        ..lineTo(d.dx, d.dy)
        ..lineTo(e.dx, e.dy)
        ..close(),
      fill,
    );
}

void _drawAudioMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.8);
  c
    ..drawLine(_pt(o, u, -4.2, -2.2), _pt(o, u, -4.2, 2.2), st)
    ..drawLine(_pt(o, u, 0, -5.2), _pt(o, u, 0, 5.2), st)
    ..drawLine(_pt(o, u, 4.2, -3.0), _pt(o, u, 4.2, 3.0), st);
}

void _drawLightMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.4);
  c.drawCircle(o, 2.6 * u, _fillPaint(ink));
  for (var i = 0; i < 8; i++) {
    final a = i * math.pi / 4;
    c.drawLine(
      o + Offset(math.cos(a), math.sin(a)) * (4.1 * u),
      o + Offset(math.cos(a), math.sin(a)) * (5.9 * u),
      st,
    );
  }
}

void _drawRoomMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.5);
  final dome = Rect.fromCenter(
    center: _pt(o, u, 0, 1.2),
    width: 10.6 * u,
    height: 10.6 * u,
  );
  c
    ..drawArc(dome, math.pi, math.pi, false, st)
    ..drawLine(_pt(o, u, -5.6, 1.6), _pt(o, u, 5.6, 1.6), st)
    ..drawLine(
      _pt(o, u, -3.4, 4.2),
      _pt(o, u, 3.4, 4.2),
      _strokePaint(ink, u, 1.3),
    );
}

void _drawScriptMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.6);
  c
    ..drawPath(
      Path()
        ..moveTo(_pt(o, u, -2.2, -3.6).dx, _pt(o, u, -2.2, -3.6).dy)
        ..lineTo(_pt(o, u, -5.6, 0).dx, _pt(o, u, -5.6, 0).dy)
        ..lineTo(_pt(o, u, -2.2, 3.6).dx, _pt(o, u, -2.2, 3.6).dy),
      st,
    )
    ..drawPath(
      Path()
        ..moveTo(_pt(o, u, 2.2, -3.6).dx, _pt(o, u, 2.2, -3.6).dy)
        ..lineTo(_pt(o, u, 5.6, 0).dx, _pt(o, u, 5.6, 0).dy)
        ..lineTo(_pt(o, u, 2.2, 3.6).dx, _pt(o, u, 2.2, 3.6).dy),
      st,
    );
}

void _drawTimeMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.55);
  c
    ..drawCircle(o, 5.2 * u, st)
    ..drawLine(o, _pt(o, u, 0, -2.8), st)
    ..drawLine(o, _pt(o, u, 2.4, 1.2), st);
}

void _drawPlaybackMark(Canvas c, Offset o, double u, Color ink) {
  final p0 = _pt(o, u, -3.4, -4.6);
  final p1 = _pt(o, u, 4.8, 0);
  final p2 = _pt(o, u, -3.4, 4.6);
  c.drawPath(
    Path()
      ..moveTo(p0.dx, p0.dy)
      ..lineTo(p1.dx, p1.dy)
      ..lineTo(p2.dx, p2.dy)
      ..close(),
    _fillPaint(ink),
  );
}

void _drawShineMark(Canvas c, Offset o, double u, Color ink) {
  final star = Path()
    ..moveTo(_pt(o, u, 0, -5.8).dx, _pt(o, u, 0, -5.8).dy)
    ..quadraticBezierTo(
      _pt(o, u, 0.8, -0.8).dx,
      _pt(o, u, 0.8, -0.8).dy,
      _pt(o, u, 5.8, 0).dx,
      _pt(o, u, 5.8, 0).dy,
    )
    ..quadraticBezierTo(
      _pt(o, u, 0.8, 0.8).dx,
      _pt(o, u, 0.8, 0.8).dy,
      _pt(o, u, 0, 5.8).dx,
      _pt(o, u, 0, 5.8).dy,
    )
    ..quadraticBezierTo(
      _pt(o, u, -0.8, 0.8).dx,
      _pt(o, u, -0.8, 0.8).dy,
      _pt(o, u, -5.8, 0).dx,
      _pt(o, u, -5.8, 0).dy,
    )
    ..quadraticBezierTo(
      _pt(o, u, -0.8, -0.8).dx,
      _pt(o, u, -0.8, -0.8).dy,
      _pt(o, u, 0, -5.8).dx,
      _pt(o, u, 0, -5.8).dy,
    )
    ..close();
  c.drawPath(star, _fillPaint(ink));
}

void _drawSurfaceMark(Canvas c, Offset o, double u, Color ink) {
  c
    ..drawCircle(o, 5.0 * u, _fillPaint(ink, 0.3))
    ..drawCircle(o, 5.0 * u, _strokePaint(ink, u, 1.5))
    ..drawCircle(_pt(o, u, -1.8, -1.8), 1.4 * u, _fillPaint(ink));
}

void _drawBevelMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.55);
  final p = Path()
    ..moveTo(_pt(o, u, -5.0, -1.2).dx, _pt(o, u, -5.0, -1.2).dy)
    ..lineTo(_pt(o, u, -1.2, -5.0).dx, _pt(o, u, -1.2, -5.0).dy)
    ..lineTo(_pt(o, u, 5.0, -5.0).dx, _pt(o, u, 5.0, -5.0).dy)
    ..lineTo(_pt(o, u, 5.0, 5.0).dx, _pt(o, u, 5.0, 5.0).dy)
    ..lineTo(_pt(o, u, -5.0, 5.0).dx, _pt(o, u, -5.0, 5.0).dy)
    ..close();
  c
    ..drawPath(p, st)
    ..drawLine(
      _pt(o, u, -1.2, -5.0),
      _pt(o, u, -1.2, -1.2),
      _strokePaint(ink, u, 1.2),
    )
    ..drawLine(
      _pt(o, u, -5.0, -1.2),
      _pt(o, u, -1.2, -1.2),
      _strokePaint(ink, u, 1.2),
    );
}

void _drawSideMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.5);
  final front = Rect.fromLTWH(
    _pt(o, u, -5.2, -3.2).dx,
    _pt(o, u, -5.2, -3.2).dy,
    7.2 * u,
    8.2 * u,
  );
  final side = Path()
    ..moveTo(_pt(o, u, 2.0, -3.2).dx, _pt(o, u, 2.0, -3.2).dy)
    ..lineTo(_pt(o, u, 5.2, -5.2).dx, _pt(o, u, 5.2, -5.2).dy)
    ..lineTo(_pt(o, u, 5.2, 3.0).dx, _pt(o, u, 5.2, 3.0).dy)
    ..lineTo(_pt(o, u, 2.0, 5.0).dx, _pt(o, u, 2.0, 5.0).dy)
    ..close();
  c
    ..drawPath(side, _fillPaint(ink, 0.45))
    ..drawRect(front, st)
    ..drawPath(side, st);
}

void _drawConnectMark(Canvas c, Offset o, double u, Color ink) {
  final a = _pt(o, u, -4.0, 3.6);
  final b = _pt(o, u, 4.0, -3.6);
  c
    ..drawLine(a, b, _strokePaint(ink, u, 1.6))
    ..drawCircle(a, 2.1 * u, _fillPaint(ink))
    ..drawCircle(b, 2.1 * u, _fillPaint(ink));
}

void _drawLineMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.6);
  c
    ..drawLine(_pt(o, u, -5.2, 3.8), _pt(o, u, 4.6, -3.8), st)
    ..drawPath(
      Path()
        ..moveTo(_pt(o, u, 0.8, -4.0).dx, _pt(o, u, 0.8, -4.0).dy)
        ..lineTo(_pt(o, u, 4.8, -3.8).dx, _pt(o, u, 4.8, -3.8).dy)
        ..lineTo(_pt(o, u, 3.6, 0.2).dx, _pt(o, u, 3.6, 0.2).dy),
      st,
    );
}

void _drawDrawingMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.55);
  c
    ..drawLine(_pt(o, u, -4.4, 4.4), _pt(o, u, 3.8, -3.8), st)
    ..drawLine(_pt(o, u, 1.4, -4.6), _pt(o, u, 4.6, -1.4), st)
    ..drawCircle(_pt(o, u, -4.6, 4.6), 1.3 * u, _fillPaint(ink));
}

void _drawDataMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.5);
  c
    ..drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: o, width: 10.4 * u, height: 9.2 * u),
        Radius.circular(1.6 * u),
      ),
      st,
    )
    ..drawLine(_pt(o, u, -5.0, -1.4), _pt(o, u, 5.0, -1.4), st)
    ..drawLine(_pt(o, u, -1.0, -1.4), _pt(o, u, -1.0, 4.4), st);
}

void _drawPointsMark(Canvas c, Offset o, double u, Color ink) {
  final fill = _fillPaint(ink);
  for (final (x, y, r) in const [
    (-3.8, -2.8, 1.5),
    (2.6, -3.6, 1.3),
    (0.0, 0.2, 1.8),
    (-3.4, 3.4, 1.3),
    (3.8, 2.8, 1.5),
  ]) {
    c.drawCircle(_pt(o, u, x, y), r * u, fill);
  }
}

void _drawDatamoshMark(Canvas c, Offset o, double u, Color ink) {
  final st = _strokePaint(ink, u, 1.8);
  c
    ..drawLine(_pt(o, u, -5.2, -3.4), _pt(o, u, 2.2, -3.4), st)
    ..drawLine(_pt(o, u, -2.0, 0.0), _pt(o, u, 5.2, 0.0), st)
    ..drawLine(_pt(o, u, -4.6, 3.4), _pt(o, u, 3.2, 3.4), st);
}

const Map<String, _MarkPainter> _cardMarks = {
  'transform': _drawTransformMark,
  'blending': _drawBlendingMark,
  'fill': _drawFillMark,
  'stroke': _drawStrokeMark,
  'paths': _drawPathsMark,
  'text': _drawTextMark,
  'group': _drawGroupMark,
  'camera': _drawCameraMark,
  'audio': _drawAudioMark,
  'room': _drawRoomMark,
  'lighting': _drawLightMark,
  'light': _drawLightMark,
  'lit': _drawLightMark,
  'shine': _drawShineMark,
  'script': _drawScriptMark,
  'element': _drawTimeMark,
  'time remap': _drawTimeMark,
  'playback': _drawPlaybackMark,
  'drawing': _drawDrawingMark,
  'data': _drawDataMark,
  'parent': _drawConnectMark,
  'connect': _drawConnectMark,
  'line': _drawLineMark,
  'bevel': _drawBevelMark,
  'side': _drawSideMark,
  'surface': _drawSurfaceMark,
  'glass': _drawSurfaceMark,
  'lacquer': _drawSurfaceMark,
  'bubble': _drawSurfaceMark,
  'datamosh': _drawDatamoshMark,
  'points': _drawPointsMark,
};

/// Draws a card-specific vector glyph in [ink] so each Inspector card reads at a glance.
void drawCardMark(String title, Canvas c, Size s, Color ink) {
  final painter = _cardMarks[title.toLowerCase()];
  if (painter == null) {
    drawLayerMark(c, s, ink);
    return;
  }
  painter(c, s.center(Offset.zero), s.width / 20, ink);
}

// Equal-contrast midpoint between dark onAccent (~0.005) and white (1.0) is L ≈ 0.19.
Color _badgeInk(Color tone) =>
    tone.computeLuminance() > 0.19 ? InspectorSkin.onAccent : DarkGrey.g100;

/// The small round badge at the head of a card or a ghost of one.
Widget layerBadge(Color tone) {
  final ink = _badgeInk(tone);
  return Badge(
    tone,
    size: 16,
    radius: const Radius.circular(16 * .32),
    mark: Draw((c, s) => drawLayerMark(c, s, ink), ink),
  );
}

/// Card-specific header badge drawn with a distinct vector glyph per built-in card.
Widget cardBadge(String title, Color tone) {
  final ink = _badgeInk(tone);
  return Badge(
    tone,
    size: 16,
    radius: const Radius.circular(16 * .32),
    mark: Draw((c, s) => drawCardMark(title, c, s, ink), (
      title.toLowerCase(),
      ink,
    )),
  );
}
