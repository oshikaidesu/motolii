// The easing graph's painter: the grid, the curves, the handles' guides and the playhead.
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/easing/ease_text.dart';
import 'package:motolii/skin/window_tokens.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_handle.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_speed.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';

/// For a drag or a hover: below this is a handle's index in easeHandles, this is the start end and this + 1 the end end.
const easeEnd = 100;

/// Segments along the width when drawing a curve. Enough that a stack of steep beziers, whose climb is near vertical, reads as a
/// smooth line rather than steps; the curves are evaluated exactly (not from their even samples), so the extra segments are true.
const _fine = 768;

/// Where the point [v] (x from 0 to 1, y in the curve's own values) lies in the graph box [g], for the vertical range [reach].
Offset easePx(Rect g, (double, double) reach, Offset v) => Offset(
  g.left + v.dx * g.width,
  g.bottom - (v.dy - reach.$1) / (reach.$2 - reach.$1) * g.height,
);

/// The rectangle the curve's square occupies in a graph of size [s]: as large as possible, with room at each side for the bars.
Rect easeBox(Size s) {
  // Room below for the bars, the layer name, the frames and the easing name, whatever the size of the graph.
  final side = Shape.z(14) + easeBarOut, top = Shape.z(22), under = Shape.z(36);
  return Rect.fromLTRB(
    side,
    top,
    math.max(side + 1, s.width - side),
    math.max(top + 1, s.height - under),
  );
}

/// How far outside the square the bars stand. It is beyond any handle, which goes no further than the square's edge.
double get easeBarOut => Shape.z(16);

/// The vertical range a graph shows: the easing's own range, widened to include the ends and the whole stack, so one card's overshoot fits too.
(double, double) easeFit(
  Ease e,
  bool over,
  (double, double) ends,
  Ease? onion,
) {
  var (lo, hi) = easeReach(e, over);
  lo = math.min(lo, math.min(ends.$1, ends.$2) - .15);
  hi = math.max(hi, math.max(ends.$1, ends.$2) + .15);
  for (final v in [...?onion?.drawn, if (easeIsLaid(said(e))) ...?e.drawn]) {
    final y = ends.$1 + (ends.$2 - ends.$1) * v;
    lo = math.min(lo, y - .1);
    hi = math.max(hi, y + .1);
  }
  return (lo, hi);
}

class EaseGraphPainter extends CustomPainter {
  const EaseGraphPainter({
    required this.ease,
    required this.from,
    required this.to,
    required this.frame,
    this.moment,
    required this.active,
    required this.dragging,
    this.beats = const [],
    this.trial,
    this.overshoot = false,
    this.onion,
    this.ends = (0, 1),
    required this.reach,
    this.endAt,
    this.jump = true,
    this.speedMode = false,
    this.siblings = const [],
    this.speedScale,
    this.speedMaxY,
  }) : super(repaint: moment);
  final (double, double) reach;
  final List<double> beats;
  final double? trial;
  final Ease ease;
  final int? from, to, active;
  final int frame;
  final ValueListenable<int>? moment;
  final bool dragging, jump, overshoot, speedMode;
  final Ease? onion;
  final (double, double) ends;
  final List<SiblingVelocity> siblings;
  final SpeedScale? speedScale;
  final double? speedMaxY;

  /// Where the key at an end is while it is dragged.
  final double? endAt;

  @override
  void paint(Canvas c, Size s) {
    final g = easeBox(s);
    if (speedMode) {
      _paintSpeedGraph(c, s, g);
      return;
    }
    // Follows AbsentMotion's EasingPanel.kt drawGraph: the grid, dashed 0 and 1 lines, the stems, the curve and the handles.
    final handles = easeHandles(ease), end = easeEnd;
    Offset px(Offset v) => easePx(g, reach, v);
    // While an end is dragged, the curve runs from where the start is to where the end is, as the keys it creates will.
    final pulled = endAt != null && dragging && (active ?? 0) >= end
        ? active
        : null;
    final y0 = pulled == end ? endAt! : ends.$1,
        y1 = pulled == end + 1 ? endAt! : ends.$2;
    double along(double x) => y0 + (y1 - y0) * ease.at(x);
    final a = px(Offset(0, y0)),
        b = px(Offset(1, y1)),
        home = (px(Offset.zero), px(const Offset(1, 1)));
    final top = home.$2.dy, bottom = home.$1.dy;
    final grid = Paint()
      ..strokeWidth = 1
      // Few lines, so the grid stays light.
      ..color = Grey.g20;
    for (var i = 0; i <= 8; i++) {
      final x = (g.left + i * g.width / 8).floorToDouble() + .5;
      c.drawLine(Offset(x, top), Offset(x, bottom), grid);
    }
    for (final b in beats) {
      final x = g.left + g.width * b;
      c.drawLine(
        Offset(x, top),
        Offset(x, bottom),
        Paint()
          ..strokeWidth = 1
          ..color = Grey.g38,
      );
    }
    for (var i = 1; i < 4; i++) {
      final y = (top + i * (bottom - top) / 4).floorToDouble() + .5;
      c.drawLine(Offset(g.left, y), Offset(g.right, y), grid);
    }
    dashed(c, Offset(g.left, top), Offset(g.right, top), Grey.g56, 1, 4, 3);
    dashed(
      c,
      Offset(g.left, bottom),
      Offset(g.right, bottom),
      Grey.g56,
      1,
      4,
      3,
    );
    // Subtle 9% speed silhouette behind Value curve so velocity peaks are readable at zero noise.
    if (ease.kind != EaseKind.hold && (bottom - top) > 8) {
      final spd = evaluateEaseSpeed(ease, steps: 96);
      if (spd.peakSpeed > 1e-3) {
        final sil = Path()..moveTo(g.left, bottom);
        for (final pt in spd.samples) {
          final sx = g.left + pt.u * g.width;
          final sy =
              bottom - (pt.speed / spd.maxY).clamp(0.0, 1.0) * (bottom - top);
          sil.lineTo(sx, sy);
        }
        sil
          ..lineTo(g.right, bottom)
          ..close();
        c.drawPath(
          sil,
          Paint()..color = WindowTokens.accentInk.withValues(alpha: 0.09),
        );
      }
    }
    if (onion case final whole?) {
      final skin = Path()..moveTo(a.dx, a.dy);
      for (var i = 1; i <= _fine; i++) {
        final o = px(Offset(i / _fine, y0 + (y1 - y0) * whole.at(i / _fine)));
        skin.lineTo(o.dx, o.dy);
      }
      c.drawPath(
        skin,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeJoin = StrokeJoin.round
          ..color = Grey.g56,
      );
    }
    // The stems. Handles move with the ends while an end is dragged.
    Offset handle(double x, double y) => px(Offset(x, y0 + (y1 - y0) * y));
    for (final h in handles) {
      if (h.fromX == null || h.fromY == null) continue;
      final o = handle(h.fromX!, h.fromY!),
          ink = h.param ? WindowTokens.keyDot : Grey.g95;
      if (h.dashed) {
        dashed(c, o, handle(h.x, 0), ink, 1, 2.5, 2.5);
      } else {
        c.drawLine(
          o,
          handle(h.x, h.y),
          Paint()
            ..color = ink
            ..strokeWidth = 2.2
            ..strokeCap = StrokeCap.round,
        );
      }
    }
    // The curve. Drawn finely so a stack of steep beziers, which is near vertical, is a smooth climb and not a flight of steps.
    final path = Path()..moveTo(a.dx, a.dy);
    const n = _fine;
    for (var i = 1; i <= n; i++) {
      final x = i / n;
      final o = px(Offset(x, along(x)));
      if (ease.kind == EaseKind.hold && i == n) path.lineTo(o.dx, a.dy);
      path.lineTo(o.dx, o.dy);
    }
    c.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = WindowTokens.accentInk,
    );
    // The timeline position: the playhead in its own color, where the easing is now, and the frame numbers.
    final numbers = TextStyles.micro(Grey.g56);
    final now = moment?.value ?? frame;
    if (from != null && to != null && to! > from!) {
      if (g.width > Shape.z(80)) {
        // When too narrow, only the current frame is shown.
        toolText(c, '$from', Offset(g.left, bottom + 6), numbers);
        toolText(c, '$to', Offset(g.right, bottom + 6), numbers, ax: 1);
      }
      if (now >= from! && now <= to!) {
        final u = (now - from!) / (to! - from!),
            x = g.left + g.width * u,
            y = y0 + (y1 - y0) * (onion ?? ease).at(u),
            line = Paint()
              ..color = WindowTokens.playhead
              ..strokeWidth = 1.5;
        c.drawLine(Offset(x, top - 8), Offset(x, bottom + 4), line);
        c.drawCircle(
          px(Offset(u, y)),
          4.5,
          Paint()..color = WindowTokens.playhead,
        );
        if (now != from && now != to) {
          toolText(
            c,
            '$now',
            Offset(x, bottom + 6),
            TextStyles.micro(WindowTokens.playhead).bold,
            ax: .5,
          );
        }
      } else if (g.width > Shape.z(80)) {
        // The frame is outside this span: show which side it lies on.
        final before = now < from!;
        toolText(
          c,
          before ? '‹ $now' : '$now ›',
          Offset(g.center.dx, bottom + 6),
          TextStyles.micro(WindowTokens.playhead).bold,
          ax: .5,
        );
      }
    }
    // A previewed easing: where it has reached on its curve, and a ball on the bar moving as a value would.
    if (trial case final u?) {
      final at = px(Offset(u, y0 + (y1 - y0) * (onion ?? ease).at(u)));
      c.drawLine(
        Offset(at.dx, top - 8),
        Offset(at.dx, bottom + 4),
        Paint()
          ..color = WindowTokens.playhead
          ..strokeWidth = 1.5,
      );
      c.drawCircle(at, 4.5, Paint()..color = WindowTokens.playhead);
      c.drawCircle(
        Offset(g.right + easeBarOut, at.dy),
        6,
        Paint()..color = WindowTokens.playhead,
      );
    }
    // The jump at the dragged end: from where the value was (the key the jump leaves outside) to where it is now.
    if (pulled != null && jump) {
      final was = pulled == end ? home.$1 : home.$2,
          now = pulled == end ? a : b;
      dashed(c, was, now, Role.warning, 1.6, 3.5, 2.5);
      c.drawCircle(was, 3, Paint()..color = Grey.g63);
    }
    // The handles: large ones are the user's. Yellow marks the preset's parameters, white the rest.
    for (final (i, h) in handles.indexed) {
      final o = handle(h.x, h.y),
          on = active == i,
          ink = h.param ? WindowTokens.keyDot : Grey.g95;
      c.drawCircle(o, on ? 7 : 6, Paint()..color = ink);
      if (dragging && on && !h.param) {
        toolText(
          c,
          '${h.x.toStringAsFixed(2)}, ${h.y.toStringAsFixed(2)}',
          o + Offset(h.x < .5 ? 9 : -9, -9),
          TextStyles.value(Grey.g95).copyWith(fontSize: TextStyles.px(10)),
          ax: h.x < .5 ? 0 : 1,
          ay: 1,
        );
      }
    }
    // The bars at left and right, as tall as the easing's 0 to 100, longer where an end has gone past. Each end has its own grip.
    final rail = easeBarOut;
    for (final (i, (x, k, inward)) in [
      (g.left - rail, a, 1.0),
      (g.right + rail, b, -1.0),
    ].indexed) {
      final on = active == end + i, cap = rail * .35;
      final bar = Paint()
        ..color = on ? WindowTokens.accentInk : Grey.g63
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      c.drawLine(
        Offset(x, math.min(top, k.dy)),
        Offset(x, math.max(bottom, k.dy)),
        bar,
      );
      c.drawLine(Offset(x, top), Offset(x + inward * cap, top), bar);
      c.drawLine(Offset(x, bottom), Offset(x + inward * cap, bottom), bar);
      c.drawLine(
        Offset(x, k.dy),
        k,
        Paint()
          ..color = Grey.g63
          ..strokeWidth = 1,
      );
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(x, k.dy),
            width: on ? 11 : 9,
            height: on ? 18 : 14,
          ),
          const Radius.circular(3),
        ),
        Paint()..color = WindowTokens.accentInk,
      );
    }
  }

  void _paintSpeedGraph(Canvas c, Size s, Rect g) {
    final curve = evaluateEaseSpeed(ease, steps: 256);
    var maxY = speedMaxY ?? curve.maxY;
    for (final sib in siblings) {
      maxY = math.max(maxY, sib.peakSpeed * 1.18);
    }
    maxY = math.max(2.0, maxY);
    Offset spx(double u, double v) => Offset(
      g.left + u.clamp(0.0, 1.0) * g.width,
      g.bottom - (v / maxY).clamp(0.0, 1.05) * g.height,
    );
    final grid = Paint()
      ..strokeWidth = 1
      ..color = Grey.g20;
    for (var i = 0; i <= 8; i++) {
      final x = (g.left + i * g.width / 8).floorToDouble() + .5;
      c.drawLine(Offset(x, g.top), Offset(x, g.bottom), grid);
    }
    for (final b in beats) {
      final x = g.left + g.width * b;
      c.drawLine(
        Offset(x, g.top),
        Offset(x, g.bottom),
        Paint()
          ..strokeWidth = 1
          ..color = Grey.g38,
      );
    }
    for (var i = 1; i < 4; i++) {
      final y = (g.top + i * g.height / 4).floorToDouble() + .5;
      c.drawLine(Offset(g.left, y), Offset(g.right, y), grid);
    }
    dashed(
      c,
      Offset(g.left, g.bottom),
      Offset(g.right, g.bottom),
      Grey.g56,
      1,
      4,
      3,
    );
    final refY = spx(0, 1.0).dy;
    dashed(c, Offset(g.left, refY), Offset(g.right, refY), Grey.g38, 1, 3, 3);
    if (g.width > Shape.z(80)) {
      toolText(
        c,
        '1×',
        Offset(g.right + 4, refY),
        TextStyles.micro(Grey.g56),
        ay: 0.5,
      );
    }

    // Sibling velocity ghost curves + peak dots & micro labels + peak alignment guide.
    for (final sib in siblings) {
      if (sib.points.length < 2) continue;
      final sp = Path();
      for (var i = 0; i < sib.points.length; i++) {
        final o = spx(sib.points[i].dx, sib.points[i].dy);
        if (i == 0) {
          sp.moveTo(o.dx, o.dy);
        } else {
          sp.lineTo(o.dx, o.dy);
        }
      }
      c.drawPath(
        sp,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.25
          ..strokeJoin = StrokeJoin.round
          ..color = sib.color.withValues(alpha: 0.48),
      );
      final pk = spx(sib.peakU, sib.peakSpeed);
      final aligned = (spx(curve.peakU, 0).dx - pk.dx).abs() <= 6.0;
      if (aligned) {
        dashed(
          c,
          Offset(pk.dx, g.top),
          Offset(pk.dx, g.bottom),
          sib.color.withValues(alpha: 0.75),
          1.2,
          3,
          3,
        );
      }
      c.drawCircle(pk, aligned ? 3.2 : 2.5, Paint()..color = sib.color);
      toolText(
        c,
        sib.shortLabel,
        pk + const Offset(0, -5),
        TextStyles.micro(sib.color).copyWith(fontSize: TextStyles.px(9)),
        ax: 0.5,
        ay: 1.0,
      );
    }

    // Main speed curve fill + stroke (warning tint on negative/reverse velocity).
    if (curve.samples.length >= 2) {
      final fill = Path()..moveTo(g.left, g.bottom);
      for (final pt in curve.samples) {
        final o = spx(pt.u, pt.speed);
        fill.lineTo(o.dx, o.dy);
      }
      fill
        ..lineTo(g.right, g.bottom)
        ..close();
      c.drawPath(
        fill,
        Paint()..color = WindowTokens.accentInk.withValues(alpha: 0.11),
      );

      final posStroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = WindowTokens.accentInk;
      final negStroke = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = Role.warning;
      for (var i = 1; i < curve.samples.length; i++) {
        final a = curve.samples[i - 1], b = curve.samples[i];
        c.drawLine(
          spx(a.u, a.speed),
          spx(b.u, b.speed),
          (a.negative || b.negative) ? negStroke : posStroke,
        );
      }
      final pk = spx(curve.peakU, curve.peakSpeed);
      c.drawCircle(pk, 3.2, Paint()..color = WindowTokens.accentInk);
    }

    // Top-right peak badge (`640 px/s @ 42%` or `2.4× @ 42%`).
    toolText(
      c,
      formatSpeedPeakBadge(curve.peakU, curve.peakSpeed, scale: speedScale),
      Offset(g.right, g.top - 6),
      TextStyles.micro(Grey.g76).bold,
      ax: 1.0,
      ay: 1.0,
    );

    // Playhead & frame numbers.
    final numbers = TextStyles.micro(Grey.g56);
    final now = moment?.value ?? frame;
    double speedAtU(double u) {
      for (var i = 1; i < curve.samples.length; i++) {
        if (curve.samples[i].u >= u) return curve.samples[i].speed;
      }
      return curve.samples.isEmpty ? 0.0 : curve.samples.last.speed;
    }

    if (from != null && to != null && to! > from!) {
      if (g.width > Shape.z(80)) {
        toolText(c, '$from', Offset(g.left, g.bottom + 6), numbers);
        toolText(c, '$to', Offset(g.right, g.bottom + 6), numbers, ax: 1);
      }
      if (now >= from! && now <= to!) {
        final u = (now - from!) / (to! - from!);
        final pt = spx(u, speedAtU(u));
        c.drawLine(
          Offset(pt.dx, g.top - 6),
          Offset(pt.dx, g.bottom + 4),
          Paint()
            ..color = WindowTokens.playhead
            ..strokeWidth = 1.5,
        );
        c.drawCircle(pt, 4.5, Paint()..color = WindowTokens.playhead);
        if (now != from && now != to) {
          toolText(
            c,
            '$now',
            Offset(pt.dx, g.bottom + 6),
            TextStyles.micro(WindowTokens.playhead).bold,
            ax: .5,
          );
        }
      }
    }
    if (trial case final u?) {
      final pt = spx(u, speedAtU(u));
      c.drawLine(
        Offset(pt.dx, g.top - 6),
        Offset(pt.dx, g.bottom + 4),
        Paint()
          ..color = WindowTokens.playhead
          ..strokeWidth = 1.5,
      );
      c.drawCircle(pt, 4.5, Paint()..color = WindowTokens.playhead);
    }

    // AE-style Speed/Influence handles (horizontal stems + white/accent knobs).
    if (speedHandlesFor(ease) case final sh?) {
      final hList = [
        (0, Offset(0.0, sh.outHandle.dy), sh.outHandle),
        (1, Offset(1.0, sh.inHandle.dy), sh.inHandle),
      ];
      for (final (idx, root, h) in hList) {
        final o0 = spx(root.dx, root.dy), o1 = spx(h.dx, h.dy);
        final on = active == idx;
        c.drawLine(
          o0,
          o1,
          Paint()
            ..color = on ? WindowTokens.accentInk : Grey.g95
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round,
        );
        c.drawCircle(
          o1,
          on ? 7 : 6,
          Paint()..color = on ? WindowTokens.accentInk : Grey.g95,
        );
        if (dragging && on) {
          final inf = idx == 0
              ? (h.dx * 100).round()
              : ((1.0 - h.dx) * 100).round();
          final spdTxt = speedScale != null
              ? speedScale!.format(h.dy)
              : '${h.dy.toStringAsFixed(2)}×';
          toolText(
            c,
            '$inf% · $spdTxt',
            o1 + Offset(idx == 0 ? 9 : -9, -9),
            TextStyles.value(Grey.g95).copyWith(fontSize: TextStyles.px(10)),
            ax: idx == 0 ? 0 : 1,
            ay: 1,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(EaseGraphPainter o) =>
      o.trial != trial ||
      !listEquals(o.beats, beats) ||
      o.reach != reach ||
      o.ease != ease ||
      o.onion != onion ||
      o.ends != ends ||
      o.overshoot != overshoot ||
      o.endAt != endAt ||
      o.jump != jump ||
      o.speedMode != speedMode ||
      o.speedScale?.factor != speedScale?.factor ||
      o.speedScale?.unit != speedScale?.unit ||
      o.speedMaxY != speedMaxY ||
      !listEquals(o.siblings, siblings) ||
      o.from != from ||
      o.to != to ||
      o.moment != moment ||
      (moment == null && o.frame != frame) ||
      o.active != active ||
      o.dragging != dragging;
}
