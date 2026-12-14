// The selected layer's handles on the stage: geometry, hit-testing, and painting.
import 'dart:math' as math;
import 'dart:ui'
    show
        Canvas,
        Color,
        Offset,
        Paint,
        PaintingStyle,
        Path,
        Radius,
        Rect,
        RRect,
        StrokeJoin;

import 'package:motolii/skin/tokens.dart' show DarkGrey;
import 'package:motolii/skin/window_tokens.dart' show WindowTokens;
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';

/// The selected layer's handles where the stage draws them now, by name, in the stage's own coordinates.
/// The user, or a test as in tldraw and Excalidraw, presses a handle to take hold of it.
abstract interface class StageHandles {
  Map<String, Offset> get handles;

  /// The layer under a screen point, as a click there would select it, or null when there is none.
  int? hitAt(Offset global);
}

/// The selection's handles where they are drawn, by name.
/// They are the four corners, the rotation knob, the anchor point and the middle (the body).
/// The painter draws them from here and [StageHandles] hands them out from here.
/// While an image is being cropped (after a double click), [crop] holds the left, top, right and bottom amounts cut
/// away, as shares of its width or height. A bar is shown on each side where it is cut, in place of the side handles.
Map<String, Offset> selectionHandles(
  Offset Function(Offset doc) scr,
  ArtBox b, {
  required bool knob,
  List<double> crop = const [],
}) {
  final top = scr(b.top),
      dir = top - scr(b.c),
      n = dir.distance < 1 ? const Offset(0, -1) : dir / dir.distance;
  final c = [for (final p in b.corners) scr(p)];
  final boxW = (c[1] - c[0]).distance;
  final boxH = (c[3] - c[0]).distance;
  return {
    for (final (i, p) in c.indexed) 'corner $i': p,
    if (knob && crop.length != 4) ...{
      // Omit side handles on narrow edges so corner and body grabs stay unobstructed.
      if (boxH >= 28) 'side 0': (c[0] + c[3]) / 2,
      if (boxW >= 28) 'side 1': (c[0] + c[1]) / 2,
      if (boxH >= 28) 'side 2': (c[1] + c[2]) / 2,
      if (boxW >= 28) 'side 3': (c[3] + c[2]) / 2,
    },
    if (knob) 'turn': top + n * StageTokens.stem,
    'anchor': scr(b.anchor),
    'body': scr(b.c),
    if (crop.length == 4)
      ...() {
        // Corners of the kept rectangle, then side bars centered along the kept edges.
        final c0 = c[0] + (c[1] - c[0]) * crop[0] + (c[3] - c[0]) * crop[1];
        final c1 =
            c[0] + (c[1] - c[0]) * (1 - crop[2]) + (c[3] - c[0]) * crop[1];
        final c2 =
            c[0] +
            (c[1] - c[0]) * (1 - crop[2]) +
            (c[3] - c[0]) * (1 - crop[3]);
        final c3 =
            c[0] + (c[1] - c[0]) * crop[0] + (c[3] - c[0]) * (1 - crop[3]);
        return {
          'crop 0': (c0 + c3) / 2,
          'crop 1': (c0 + c1) / 2,
          'crop 2': (c1 + c2) / 2,
          'crop 3': (c3 + c2) / 2,
          'crop c0': c0,
          'crop c1': c1,
          'crop c2': c2,
          'crop c3': c3,
        };
      }(),
  };
}

/// The engine's value name for the crop of each side of an image, in the order of the crop handles: left, top,
/// right, bottom.
const cropSides = ['crop_left', 'crop_top', 'crop_right', 'crop_bottom'];

/// Finds the selection handle hit at [local], returning `(by, grip)` or null.
/// Prioritizes whole-layer body movement near the center on tiny layers (< 24px),
/// supports corners (`scale`), side pills (`edge`), `turn`, optional `anchor` (`pivot`),
/// `crop` bars/corners, and the 14.58px outside-corner rotation zone.
(String by, String grip)? hitSelectionHandle(
  Map<String, Offset> handles,
  Offset local, {
  bool allowAnchor = false,
  bool altPressed = false,
}) {
  if (handles.isEmpty) return null;
  final c0 = handles['corner 0'];
  final c1 = handles['corner 1'];
  final c3 = handles['corner 3'];
  final body = handles['body'];
  // On tiny layers, prioritize whole-layer body movement near the center over cramped handles.
  final tiny =
      c0 != null &&
      c1 != null &&
      c3 != null &&
      math.min((c1 - c0).distance, (c3 - c0).distance) < 24.0;
  if (tiny && body != null && (body - local).distance <= 6.0) {
    return null;
  }
  var near = 10.0;
  String? by, grip;
  for (final MapEntry(:key, :value) in handles.entries) {
    final kind = switch (key.split(' ').first) {
      'corner' => 'scale',
      'side' => 'edge',
      'turn' => 'turn',
      'anchor' => allowAnchor ? 'pivot' : null,
      'crop' => key,
      _ => null,
    };
    if (kind == null) continue;
    // Prevent grabbing a centered anchor by accident during normal center drags; hold Alt to grab it.
    if (kind == 'pivot' &&
        !altPressed &&
        body != null &&
        (value - body).distance <= 14.0) {
      continue;
    }
    final d = (value - local).distance;
    if (d > near) continue;
    near = d;
    by = kind;
    grip = key;
  }
  // Just outside a corner the drag rotates (14.58 px zone).
  for (var i = 0; by == null && handles.containsKey('turn') && i < 4; i++) {
    final c = handles['corner $i'];
    final a = handles['corner ${(i + 1) % 4}'];
    final b = handles['corner ${(i + 3) % 4}'];
    if (c == null ||
        a == null ||
        b == null ||
        (c - a).distance < 1 ||
        (c - b).distance < 1) {
      continue;
    }
    final p = local - c;
    final u = (c - a) / (c - a).distance;
    final w = (c - b) / (c - b).distance;
    final s = p.dx * u.dx + p.dy * u.dy;
    final r = p.dx * w.dx + p.dy * w.dy;
    if (s >= 0 && r >= 0 && s <= 14.58 && r <= 14.58) {
      by = 'turn';
      grip = 'turn';
    }
  }
  return by == null || grip == null ? null : (by, grip);
}

/// Unit vector along the 1-axis side scaling direction for `'side <0..3>'`, or null.
Offset? edgeAxisForHandle(Map<String, Offset> handles, String grip) {
  if (!grip.startsWith('side ')) return null;
  final idx = int.tryParse(grip.substring(5));
  if (idx == null || idx < 0 || idx > 3) return null;
  final gAt = handles[grip];
  final across = handles['side ${(idx + 2) % 4}'];
  if (gAt == null || across == null) return null;
  final diff = gAt - across;
  final len = diff.distance;
  return len > 1 ? diff / len : null;
}

Paint _handleStroke(Color color, double width) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeJoin = StrokeJoin.round
  ..isAntiAlias = true
  ..color = color;

/// Paints the Google Slides-style selection outline, rotation stem + knob,
/// crisp white-filled corner squares, and edge-aligned pill side handles.
void paintSelectionHandles(
  Canvas c,
  Map<String, Offset> handles,
  Offset topScreen, {
  String? grip,
  Color? color,
}) {
  final c0 = handles['corner 0'];
  final c1 = handles['corner 1'];
  final c2 = handles['corner 2'];
  final c3 = handles['corner 3'];
  if (c0 == null || c1 == null || c2 == null || c3 == null) return;
  final pts = [c0, c1, c2, c3];
  final lit = (color ?? WindowTokens.accent).withValues(alpha: 1);
  c.drawPath(Path()..addPolygon(pts, true), _handleStroke(lit, 1.25));
  bool seen(String k) => grip == null || grip == k;
  if (handles['turn'] case final knob? when seen('turn')) {
    c.drawLine(topScreen, knob, _handleStroke(lit, 1.0));
    final big = grip == 'turn' ? 1.35 : 1.0;
    c.drawCircle(knob, 3.6 * big, Paint()..color = DarkGrey.g100);
    c.drawCircle(knob, 3.6 * big, _handleStroke(lit, 1.25));
  }
  for (final (i, p) in pts.indexed) {
    final key = 'corner $i';
    if (!seen(key)) continue;
    final size = grip == key ? StageTokens.handle + 2.0 : StageTokens.handle;
    final r = RRect.fromRectAndRadius(
      Rect.fromCenter(center: p, width: size, height: size),
      const Radius.circular(1.5),
    );
    c.drawRRect(r, Paint()..color = grip == key ? lit : DarkGrey.g100);
    c.drawRRect(r, _handleStroke(lit, 1.25));
  }
  for (var i = 0; i < 4; i++) {
    final key = 'side $i';
    if (handles[key] case final s? when seen(key)) {
      final edge = i.isEven ? (pts[3] - pts[0]) : (pts[1] - pts[0]);
      final angle = math.atan2(edge.dy, edge.dx);
      final pillLen = grip == key ? 10.5 : 8.5;
      final pillThk = grip == key ? 4.0 : 3.5;
      c.save();
      c.translate(s.dx, s.dy);
      c.rotate(angle);
      final r = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: pillLen, height: pillThk),
        const Radius.circular(1.6),
      );
      c.drawRRect(r, Paint()..color = grip == key ? lit : DarkGrey.g100);
      c.drawRRect(r, _handleStroke(lit, 1.25));
      c.restore();
    }
  }
}
