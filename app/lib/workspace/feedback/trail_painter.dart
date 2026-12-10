// Custom painters for (1) live/exported UX pointer trail & friction hotspots
// (circling, hesitation, dead/rage click, cross-screen ping-pong) and
// (2) red-pen annotations (circle, box, arrow, freehand, numbered pins, notes).
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/feedback/feedback_controller.dart';
import 'package:motolii/workspace/feedback/ux_telemetry.dart';

/// Paints recent pointer trails and automatically detected UX friction markers.
class UxTrailPainter extends CustomPainter {
  const UxTrailPainter({
    required this.trail,
    required this.frictions,
    this.windowMs = UxTelemetry.defaultWindowMs,
  });

  final List<TrailPoint> trail;
  final List<UxFriction> frictions;
  final int windowMs;

  @override
  void paint(Canvas canvas, Size size) {
    if (trail.length >= 2) {
      final latestMs = trail.last.atMs;
      final cutoff = latestMs - windowMs;
      final pts = [
        for (final p in trail)
          if (p.atMs >= cutoff) p,
      ];
      if (pts.length >= 2) {
        for (var i = 1; i < pts.length; i++) {
          final a = pts[i - 1], b = pts[i];
          final dt = b.atMs - a.atMs;
          // Break segments across idle gaps (>1.5s) so jumps stay readable.
          if (dt > 1500) continue;
          final ageT = ((b.atMs - cutoff) / math.max(1, windowMs)).clamp(
            0.0,
            1.0,
          );
          final alpha = 0.04 + ageT * ageT * 0.44;
          final speed = (b.pos - a.pos).distance / math.max(16, dt);
          final color = b.down
              ? WindowTokens.accent
              : (speed > 1.1 ? WindowTokens.seiji : WindowTokens.effectInk);
          canvas.drawLine(
            a.pos,
            b.pos,
            Paint()
              ..color = color.withValues(alpha: alpha)
              ..strokeWidth = b.down ? 1.8 : 1.1
              ..strokeCap = StrokeCap.round,
          );
        }
      }
    }

    // Cluster nearby identical frictions so tags never pile on top of each other.
    final clusters = <({UxFriction lead, int count})>[];
    for (final f in frictions) {
      var merged = false;
      for (var i = 0; i < clusters.length; i++) {
        final c = clusters[i];
        if (c.lead.kind == f.kind &&
            (c.lead.center - f.center).distance <= 36) {
          clusters[i] = (lead: f, count: c.count + 1);
          merged = true;
          break;
        }
      }
      if (!merged) clusters.add((lead: f, count: 1));
    }

    for (final (:lead, :count) in clusters) {
      final f = lead;
      final mult = count > 1 ? ' ×$count' : '';
      switch (f.kind) {
        case FrictionKind.circling:
        case FrictionKind.hesitation:
          final col = f.kind == FrictionKind.circling
              ? WindowTokens.alert
              : WindowTokens.effectInk;
          canvas.drawCircle(
            f.center,
            f.radius,
            Paint()..color = col.withValues(alpha: 0.10),
          );
          _drawDashedCircle(
            canvas,
            f.center,
            f.radius,
            Paint()
              ..color = col.withValues(alpha: 0.72)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4,
          );
          _drawTag(
            canvas,
            f.center + Offset(0, -f.radius - 10),
            (f.kind == FrictionKind.circling
                    ? 'Circling ×${f.metric.toStringAsFixed(1)}'
                    : 'Wait ${f.metric.toStringAsFixed(1)}s') +
                mult,
            col,
            size,
          );
        case FrictionKind.pingPong:
          final p2 = f.secondaryPoint;
          if (p2 != null) {
            final mid = Offset(
              (f.center.dx + p2.dx) * 0.5,
              math.min(f.center.dy, p2.dy) - 36,
            );
            final path = Path()
              ..moveTo(f.center.dx, f.center.dy)
              ..quadraticBezierTo(mid.dx, mid.dy, p2.dx, p2.dy);
            canvas.drawPath(
              path,
              Paint()
                ..color = WindowTokens.usuki.withValues(alpha: 0.72)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.6,
            );
            canvas.drawCircle(
              f.center,
              4.0,
              Paint()..color = WindowTokens.usuki,
            );
            canvas.drawCircle(p2, 4.0, Paint()..color = WindowTokens.usuki);
            _drawTag(
              canvas,
              mid,
              'Ping-Pong ${(f.metric / 1000).toStringAsFixed(1)}k px$mult',
              WindowTokens.usuki,
              size,
            );
          }
        case FrictionKind.deadClick:
        case FrictionKind.rageClick:
          final col = WindowTokens.alert;
          const r = 6.0;
          final p = Paint()
            ..color = col
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round;
          canvas
            ..drawLine(
              f.center + const Offset(-r, -r),
              f.center + const Offset(r, r),
              p,
            )
            ..drawLine(
              f.center + const Offset(r, -r),
              f.center + const Offset(-r, r),
              p,
            );
          _drawTag(
            canvas,
            f.center + const Offset(0, -15),
            (f.kind == FrictionKind.rageClick
                    ? 'Rage ×${f.metric.round()}'
                    : 'Dead click') +
                mult,
            col,
            size,
          );
        case FrictionKind.undoBounce:
          final col = WindowTokens.seiji;
          canvas.drawCircle(
            f.center,
            9,
            Paint()
              ..color = col.withValues(alpha: 0.8)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.6,
          );
          _drawTag(
            canvas,
            f.center + const Offset(0, -17),
            'Undo ${f.metric.toStringAsFixed(1)}s$mult',
            col,
            size,
          );
      }
    }
  }

  void _drawDashedCircle(Canvas canvas, Offset c, double r, Paint paint) {
    const segs = 20;
    const sweep = (math.pi * 2) / segs;
    final rect = Rect.fromCircle(center: c, radius: r);
    for (var i = 0; i < segs; i += 2) {
      canvas.drawArc(rect, i * sweep, sweep * 0.65, false, paint);
    }
  }

  void _drawTag(
    Canvas canvas,
    Offset center,
    String text,
    Color accent,
    Size bounds,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyles.micro(Grey.g95).copyWith(fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final w = tp.width + 10;
    final h = tp.height + 5;
    final left = (center.dx - w / 2)
        .clamp(6.0, math.max(6.0, bounds.width - w - 6))
        .toDouble();
    final top = (center.dy - h / 2)
        .clamp(6.0, math.max(6.0, bounds.height - h - 6))
        .toDouble();
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(left, top, w, h),
      const Radius.circular(4),
    );
    canvas.drawRRect(
      rrect,
      Paint()..color = DarkGrey.black.withValues(alpha: 0.84),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = accent.withValues(alpha: 0.75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    tp.paint(canvas, Offset(left + 5, top + 2.5));
  }

  @override
  bool shouldRepaint(UxTrailPainter old) =>
      old.windowMs != windowMs ||
      old.trail.length != trail.length ||
      old.frictions.length != frictions.length ||
      (trail.isNotEmpty &&
          old.trail.isNotEmpty &&
          old.trail.last.atMs != trail.last.atMs);
}

/// Paints committed red-pen marks, an optional in-progress stroke, numbered
/// pin badges, and rendered note labels (for both live overlay and PNG export).
class FeedbackMarksPainter extends CustomPainter {
  const FeedbackMarksPainter({
    required this.marks,
    this.draftTool,
    this.draftPoints = const [],
    this.hoveredMarkId,
    this.paintNoteLabels = true,
  });

  final List<FeedbackMark> marks;
  final FeedbackTool? draftTool;
  final List<Offset> draftPoints;
  final int? hoveredMarkId;
  final bool paintNoteLabels;

  @override
  void paint(Canvas canvas, Size size) {
    final red = WindowTokens.alert;
    for (final m in marks) {
      final hot = m.id == hoveredMarkId;
      _paintShape(canvas, m.tool, m.points, red, hot: hot);
      _paintPinBadge(canvas, m.badgeAnchor, '${m.id}', red, hot: hot);
      if (paintNoteLabels && m.note.trim().isNotEmpty) {
        _paintNoteChip(
          canvas,
          m.badgeAnchor + const Offset(16, -8),
          m.note.trim(),
          red,
          size,
        );
      }
    }
    if (draftTool != null && draftPoints.length >= 2) {
      _paintShape(canvas, draftTool!, draftPoints, red, hot: true);
    }
  }

  void _paintShape(
    Canvas canvas,
    FeedbackTool tool,
    List<Offset> pts,
    Color color, {
    required bool hot,
  }) {
    if (pts.isEmpty) return;
    final shadow = Paint()
      ..color = DarkGrey.black.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = hot ? 5.5 : 4.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = hot ? 3.2 : 2.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (tool) {
      case FeedbackTool.circle:
        final rect = _rectFromEndpoints(pts);
        final fill = Paint()
          ..color = color.withValues(alpha: hot ? 0.14 : 0.08);
        canvas
          ..drawOval(rect, fill)
          ..drawOval(rect, shadow)
          ..drawOval(rect, stroke);
      case FeedbackTool.box:
        final rect = _rectFromEndpoints(pts);
        final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(6));
        final fill = Paint()
          ..color = color.withValues(alpha: hot ? 0.14 : 0.08);
        canvas
          ..drawRRect(rrect, fill)
          ..drawRRect(rrect, shadow)
          ..drawRRect(rrect, stroke);
      case FeedbackTool.arrow:
        final a = pts.first;
        final b = pts.last;
        final head = _arrowHeadPath(a, b);
        canvas
          ..drawLine(a, b, shadow)
          ..drawPath(head, shadow)
          ..drawLine(a, b, stroke)
          ..drawPath(head, stroke);
      case FeedbackTool.pen:
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (var i = 1; i < pts.length; i++) {
          path.lineTo(pts[i].dx, pts[i].dy);
        }
        canvas
          ..drawPath(path, shadow)
          ..drawPath(path, stroke);
    }
  }

  Rect _rectFromEndpoints(List<Offset> pts) {
    final a = pts.first;
    final b = pts.last;
    final rect = Rect.fromPoints(a, b);
    if (rect.width < 12 && rect.height < 12) {
      return Rect.fromCircle(center: a, radius: 18);
    }
    return rect;
  }

  Path _arrowHeadPath(Offset a, Offset b) {
    final angle = math.atan2(b.dy - a.dy, b.dx - a.dx);
    const len = 13.0;
    const spread = 0.45;
    final p1 =
        b -
        Offset(math.cos(angle - spread) * len, math.sin(angle - spread) * len);
    final p2 =
        b -
        Offset(math.cos(angle + spread) * len, math.sin(angle + spread) * len);
    return Path()
      ..moveTo(p1.dx, p1.dy)
      ..lineTo(b.dx, b.dy)
      ..lineTo(p2.dx, p2.dy);
  }

  void _paintPinBadge(
    Canvas canvas,
    Offset pos,
    String numText,
    Color color, {
    required bool hot,
  }) {
    final r = hot ? 11.0 : 9.5;
    canvas.drawCircle(
      pos + const Offset(0, 1),
      r + 1.5,
      Paint()..color = DarkGrey.black.withValues(alpha: 0.65),
    );
    canvas.drawCircle(pos, r, Paint()..color = color);
    canvas.drawCircle(
      pos,
      r,
      Paint()
        ..color = DarkGrey.g100.withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    final tp = TextPainter(
      text: TextSpan(
        text: numText,
        style: TextStyles.micro(DarkGrey.g100)
            .copyWith(fontWeight: FontWeight.w700, fontSize: 10.5),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, pos - Offset(tp.width / 2, tp.height / 2));
  }

  void _paintNoteChip(
    Canvas canvas,
    Offset anchor,
    String text,
    Color color,
    Size bounds,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyles.micro(DarkGrey.g100)
            .copyWith(fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: 220);
    final w = tp.width + 12;
    final h = tp.height + 8;
    final left = anchor.dx
        .clamp(6.0, math.max(6.0, bounds.width - w - 6))
        .toDouble();
    final top = anchor.dy
        .clamp(6.0, math.max(6.0, bounds.height - h - 6))
        .toDouble();
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(left, top, w, h),
      const Radius.circular(5),
    );
    canvas.drawRRect(
      rrect,
      Paint()..color = DarkGrey.black.withValues(alpha: 0.88),
    );
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = color.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1,
    );
    tp.paint(canvas, Offset(left + 6, top + 4));
  }

  @override
  bool shouldRepaint(FeedbackMarksPainter old) => true;
}
