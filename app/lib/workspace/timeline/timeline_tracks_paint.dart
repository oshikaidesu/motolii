// Painting for the timeline's tracks: each row's bar (fill, keyframes, easing curves, video frames, sound wave)
// and the value line of an open property lane.
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/timeline_painters.dart'
    show fineTickSpacing, majorTickSpacing;
import 'package:motolii/workspace/state/beats.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/frame_snap.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

/// The bar's fill: the layer kind's hue, a step quieter when not selected. A hidden or soloed-out layer is grey.
Color trackBarFill(TimelineRow r) => Forms.worn.trackFill(
  r.tone ?? layerKindColor(r.kind),
  dim: r.dim,
  selected: r.selected,
);

/// Adds an easing curve to [p] from x [xa] to [xb], sampled finely enough for the pixels on screen.
/// Sampling at 192 steps is more than a short stretch has pixels for, and a long one still looks like a curve.
/// Skia flattens curves into line segments as well.
void _wayLine(
  Path p,
  List<double> way,
  double xa,
  double xb,
  double width,
  double Function(double) y,
) {
  final n = way.length - 1, wide = xb - xa;
  if (wide <= 0) return;
  final every = math.max(1, (n * .7 / wide).floor());
  final from = ((-xa / wide * n).floor() - every).clamp(0, n),
      to = (((width - xa) / wide * n).ceil() + every).clamp(0, n);
  for (var i = from + every; i < to; i += every) {
    p.lineTo(xa + wide * i / n, y(way[i]));
  }
  p.lineTo(xa + wide * to / n, y(way[to]));
}

void _vLines(
  Canvas c,
  TimelineView v,
  int fps,
  double w,
  double top,
  double bottom, {
  required Color major,
  required Color fine,
  Beats? beats,
}) {
  if (w <= 0) return;
  final mj = majorTickSpacing(v.pixelsPerFrame, fps),
      fn = fineTickSpacing(v.pixelsPerFrame, fps, mj),
      p = Paint(),
      zebra = (Grey.light ? Grey.g00 : Grey.g100).withValues(
        alpha: Grey.light ? 0.04 : 0.036,
      );
  if (beats != null) {
    final barLen = beats.every * 4;
    if (barLen > 0) {
      final firstBar = ((v.scroll - beats.first) / barLen).floor();
      final lastBar = ((v.scroll + w / v.pixelsPerFrame - beats.first) / barLen)
          .ceil();
      p.color = zebra;
      for (var k = firstBar; k <= lastBar; k++) {
        if (k.isEven) continue;
        final x0 = v.x(beats.first + k * barLen).clamp(0.0, w);
        final x1 = v.x(beats.first + (k + 1) * barLen).clamp(0.0, w);
        if (x1 > x0) c.drawRect(Rect.fromLTRB(x0, top, x1, bottom), p);
      }
    }
    // Draw the grid by beat rather than by second while the lines can be told apart.
    for (final (f, bar) in beats.between(
      v.scroll,
      v.scroll + w / v.pixelsPerFrame,
    )) {
      if (bar || beats.every * v.pixelsPerFrame >= 8) {
        c.drawRect(
          Rect.fromLTWH(v.x(f).roundToDouble(), top, 1, bottom - top),
          p..color = bar ? major : fine,
        );
      }
    }
    return;
  }
  final firstBlock = (v.scroll / mj).floor();
  final lastBlock = ((v.scroll + w / v.pixelsPerFrame) / mj).ceil();
  p.color = zebra;
  for (var k = firstBlock; k <= lastBlock; k++) {
    if (k.isEven) continue;
    final x0 = v.x(k * mj).clamp(0.0, w);
    final x1 = v.x((k + 1) * mj).clamp(0.0, w);
    if (x1 > x0) c.drawRect(Rect.fromLTRB(x0, top, x1, bottom), p);
  }
  final f0 = (v.scroll / fn).floor() * fn;
  final fEnd = v.frameAt(w).ceil();
  for (var f = math.max(0.0, f0); f <= fEnd; f += fn) {
    final x = v.x(f).roundToDouble();
    if (x > w) break;
    if (x < 0) continue;
    c.drawRect(
      Rect.fromLTWH(x, top, 1, bottom - top),
      p..color = f % mj == 0 ? major : fine,
    );
  }
}

/// Repaints from [viewport] and [drag] via [repaint], so a scroll or a drag does not rebuild the timeline's widgets.
/// Snapshot fields are set at construction for [shouldRepaint]; [paint] reads live data from the objects.
class TimelineTracksPainter extends CustomPainter {
  TimelineTracksPainter({
    required this.rows,
    required this.viewport,
    required this.fps,
    required this.drag,
    this.rowsState,
    this.slip,
    this.tempo,
  }) : view = viewport.view,
       vscroll = viewport.verticalScroll,
       restAt = drag.snappedAt,
       super(repaint: Listenable.merge([viewport, drag, ?rowsState, ?slip]));
  final List<TimelineRow> rows;
  final TimelineViewport viewport;
  final TrackDrag drag;
  final TimelineRows? rowsState;
  final SlipEdit? slip;
  final Beats? tempo;
  final TimelineView view;
  final int fps;
  final double vscroll;

  /// What the drag snapped to: its frame and kind, or null.
  final SnapTarget? restAt;

  @override
  void paint(Canvas c, Size s) {
    // Live data from the objects, not the snapshot fields.
    final view = viewport.view;
    final vscroll = viewport.verticalScroll;
    final restAt = drag.snappedAt;

    c.clipRect(Offset.zero & s);
    final p = Paint(), end = view.x(WorkspaceController.duration);
    c.drawRect(Offset.zero & s, p..color = WindowTokens.body);
    // Extend the subtle horizontal row bands across the full canvas height so the vertical/horizontal zebra stays balanced.
    final firstRow = math.max(0, (vscroll / TimelineMetrics.row).floor());
    final lastRow = ((vscroll + s.height) / TimelineMetrics.row).ceil();
    for (var i = firstRow; i <= lastRow; i++) {
      final top = i * TimelineMetrics.row - vscroll;
      if (top > s.height || top + TimelineMetrics.row < 0) continue;
      final selected = i < rows.length && rows[i].selected;
      c.drawRect(
        Rect.fromLTWH(0, top, s.width, TimelineMetrics.row - 1),
        p..color = Forms.worn.trackBand(i, selected),
      );
      c.drawRect(
        Rect.fromLTWH(0, top + TimelineMetrics.row - 1, s.width, 1),
        p..color = Grey.rowLine,
      );
    }
    _vLines(
      c,
      view,
      fps,
      s.width,
      0,
      s.height,
      major: Grey.g20.withValues(alpha: 0.65),
      fine: Grey.g15.withValues(alpha: 0.45),
      beats: tempo,
    );
    // Dim the headroom past the current project duration lightly while keeping rows and grid visible.
    if (end < s.width) {
      c.drawRect(
        Rect.fromLTRB(math.max(0.0, end), 0, s.width, s.height),
        p..color = Grey.g00.withValues(alpha: 0.22),
      );
      if (end >= 0) {
        c.drawRect(
          Rect.fromLTWH(end.roundToDouble(), 0, 1, s.height),
          p..color = Grey.g38,
        );
      }
    }
    for (var i = 0; i < rows.length; i++) {
      if (rowsState?.isDraggingRow(i) == true) continue;
      final offset = rowsState?.animatedRowOffset(i) ?? 0;
      final top = i * TimelineMetrics.row - vscroll + offset;
      if (top > s.height || top + TimelineMetrics.row < 0) continue;
      _row(c, s, rows[i], top + TimelineMetrics.row / 2 - .5);
    }
    if (rowsState case final rs? when rs.isReordering) {
      final lift = rs.liftAmount;
      if (lift > 0) {
        c.drawRect(
          Offset.zero & s,
          p..color = WindowTokens.body.withValues(alpha: 0.36 * lift),
        );
      }
      for (var i = 0; i < rows.length; i++) {
        if (!rs.isDraggingRow(i)) continue;
        final top = i * TimelineMetrics.row - vscroll + rs.dragOffsetY;
        _row(c, s, rows[i], top + TimelineMetrics.row / 2 - .5, lift: lift);
      }
    }
    if (restAt case final t?) {
      final sx = view.x(t.frame).roundToDouble();
      final ink = switch (t.kind) {
        SnapKind.marker => WindowTokens.toneText,
        SnapKind.playhead => WindowTokens.playhead,
        SnapKind.workArea => Grey.g76,
        SnapKind.beat => WindowTokens.toneAudio,
        _ => WindowTokens.accent,
      };
      c.drawRect(Rect.fromLTWH(sx, 0, 1, s.height), p..color = ink);
    }
    if (drag.stretchHandles case (final lo, final hi)?) {
      // Bound stretch handle lines vertically to the rows carrying selected keyframes (including their property lanes).
      double topY = double.infinity, botY = -double.infinity;
      final pickedLayers = {
        for (final r in rows)
          if (r.picked.isNotEmpty) r.id,
      };
      for (var i = 0; i < rows.length; i++) {
        if (pickedLayers.contains(rows[i].id)) {
          final y0 = i * TimelineMetrics.row - vscroll;
          final y1 = y0 + TimelineMetrics.row;
          if (y0 < topY) topY = y0;
          if (y1 > botY) botY = y1;
        }
      }
      if (topY < botY) {
        final y0 = topY.clamp(0.0, s.height);
        final y1 = botY.clamp(0.0, s.height);
        final h = y1 - y0;
        if (h > 0) {
          for (final f in [lo, hi]) {
            final hx = view.x(f).roundToDouble();
            c.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(hx - 2.5, y0, 5, h),
                const Radius.circular(2),
              ),
              p..color = WindowTokens.accent.withValues(alpha: .5),
            );
            c.drawRect(
              Rect.fromLTWH(hx - .5, y0, 1, h),
              p..color = WindowTokens.accent,
            );
          }
        }
      }
    }
  }

  void _row(Canvas c, Size s, TimelineRow r, double cy, {double lift = 0}) {
    final view = viewport.view;
    final preview = drag.barRangePreview(r.id, r.inF, r.outF);
    final inF = preview?.inF ?? r.inF, outF = preview?.outF ?? r.outF;
    if (r.lane case final pts?) {
      // Draw the bar's extent behind the lane, so the lane has a visible in/out range.
      final x0 = view.x(inF), x1 = math.max(view.x(outF), x0 + 4);
      if (x1 >= 0 && x0 <= s.width) {
        final fill = trackBarFill(r);
        final h = TimelineMetrics.row - 9;
        final top = cy - TimelineMetrics.row / 2 + 4;
        c.drawRect(
          Rect.fromLTWH(x0, top, x1 - x0, h),
          Paint()..color = fill.withValues(alpha: .10),
        );
        // Trim marks at both ends.
        final grip = Color.lerp(fill, Grey.g00, .28)!.withValues(alpha: .4);
        c.drawRect(Rect.fromLTWH(x0, top, 2, h), Paint()..color = grip);
        c.drawRect(Rect.fromLTWH(x1 - 2, top, 2, h), Paint()..color = grip);
      }
      return pts.isEmpty ? null : _lane(c, s, r, pts, cy);
    }
    final p = Paint(),
        x0 = view.x(inF),
        x1 = math.max(view.x(outF), x0 + 4),
        h = Forms.worn.trackBar(selected: r.selected);
    if (r.whole case (final a, final b)?) {
      c.drawRect(
        Rect.fromLTRB(view.x(a), cy - h / 2, view.x(b), cy + h / 2),
        p..color = trackBarFill(r).withValues(alpha: .18),
      );
    }
    if (x1 < 0 || x0 > s.width) return;
    final bar = Rect.fromLTRB(x0, cy - h / 2, x1, cy + h / 2),
        rr = RRect.fromRectAndRadius(
          bar,
          Radius.circular(Forms.worn.trackRadius),
        );
    if (lift > 0) {
      // Lift only the clip object itself (scale + rounded shadow hugging the bar), leaving the grid intact.
      final grow = 1.0 + 0.025 * lift;
      final bc = bar.center;
      c.save();
      c.translate(bc.dx, bc.dy);
      c.scale(grow, grow);
      c.translate(-bc.dx, -bc.dy);
      c.drawRRect(
        rr.shift(Offset(0, 4 * lift)).inflate(1.5 * lift),
        Paint()
          ..color = Grey.g00.withValues(alpha: 0.55 * lift)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, 7 * lift),
      );
    }
    final fill = trackBarFill(r),
        ink = r.dim ? Grey.g56 : WindowTokens.onAccent,
        grip = Color.lerp(fill, Grey.g00, .28)!;
    final mix = r.mix;
    if (mix != null && mix.length > 1 && !r.dim) {
      // A behaviour bar blends the colours of the layers it affects.
      c.drawRRect(
        rr,
        Paint()
          ..shader = LinearGradient(
            colors: [
              for (final m in mix)
                r.selected ? Color.lerp(m, const Color(0xFFFFFFFF), .18)! : m,
            ],
          ).createShader(bar),
      );
    } else {
      c.drawRRect(rr, p..color = fill);
    }
    c.save();
    c.clipRRect(rr);
    // The trim handles at both ends are wide and have a light notch; turn alert when hitting media bounds.
    final limit = drag.limitEdge;
    final headLimit = limit != null && limit.id == r.id && limit.isHead;
    final tailLimit = limit != null && limit.id == r.id && !limit.isHead;
    c.drawRect(
      Rect.fromLTWH(x0, bar.top, 5, bar.height),
      p..color = headLimit ? WindowTokens.alert : grip,
    );
    c.drawRect(
      Rect.fromLTWH(x1 - 5, bar.top, 5, bar.height),
      p..color = tailLimit ? WindowTokens.alert : grip,
    );
    final notch = ink.withAlpha(r.selected ? 200 : 120);
    c.drawRect(
      Rect.fromLTWH(x0 + 2, bar.top + 4, 1.5, bar.height - 8),
      p..color = notch,
    );
    c.drawRect(
      Rect.fromLTWH(x1 - 3.5, bar.top + 4, 1.5, bar.height - 8),
      p..color = notch,
    );
    if (r.frames case final f? when f.length == 1) {
      // A single image is repeated along the bar at its own aspect ratio
      final im = f.single,
          step = math.max(4.0, bar.height * im.width / math.max(1, im.height));
      for (var x = bar.left + 5; x < bar.right - 5; x += step) {
        paintImage(
          canvas: c,
          rect: Rect.fromLTWH(x, bar.top, step, bar.height),
          image: im,
          fit: BoxFit.cover,
          opacity: r.dim ? .35 : .8,
          filterQuality: FilterQuality.low,
        );
      }
    } else if (r.frames case final f? when f.isNotEmpty) {
      // A video shows a strip of frames, each filling its part of the bar with its centre kept
      final step = (bar.width - 10) / f.length;
      for (final (i, im) in f.indexed) {
        final at = Rect.fromLTWH(
          bar.left + 5 + i * step,
          bar.top,
          step,
          bar.height,
        );
        paintImage(
          canvas: c,
          rect: at,
          image: im,
          fit: BoxFit.cover,
          opacity: r.dim ? .35 : .8,
          filterQuality: FilterQuality.low,
        );
      }
    }
    if (r.wave case final w? when r.frames == null || r.frames!.isEmpty) {
      _wave(c, bar, ink, fill, inF, w);
    }
    if (r.hasAudio && bar.width >= 22) {
      final preview = drag.fadePreview;
      final fi = preview != null && preview.id == r.id
          ? preview.fadeInF
          : r.fadeInF;
      final fo = preview != null && preview.id == r.id
          ? preview.fadeOutF
          : r.fadeOutF;
      _audioFades(c, bar, view, inF, outF, fi, fo, ink, selected: r.selected);
    }
    if (r.clipped) {
      // The arrow marks a layer clipped to the layer below.
      final at = Offset(math.max(x0 + 8, 6.0), cy - 4),
          arrow = Paint()
            ..color = ink
            ..strokeWidth = 1.4
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round;
      c.drawLine(at, at + const Offset(7, 7), arrow);
      c.drawPath(
        Path()
          ..moveTo(at.dx + 7, at.dy + 3)
          ..lineTo(at.dx + 7, at.dy + 7)
          ..lineTo(at.dx + 3, at.dy + 7),
        arrow,
      );
    }
    if (r.locked) {
      for (var x = x0 - bar.height; x < x1; x += 6) {
        c.drawLine(
          Offset(x, bar.bottom),
          Offset(x + bar.height, bar.top),
          Paint()
            ..color = grip
            ..strokeWidth = 1,
        );
      }
    }
    c.restore();
    if (r.selected && !r.dim) {
      c.drawRRect(
        rr.deflate(.75),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = WindowTokens.accentHot,
      );
    }
    for (final st in r.stretches) {
      // The easing between each keyframe and the next, drawn as a thin line inside the bar
      final xa = view.x(drag.previewKeyFrame(r.id, st.from)),
          xb = view.x(drag.previewKeyFrame(r.id, st.to));
      if (xb - xa < 6 || xb < 0 || xa > s.width) continue;
      final h = bar.height * .72, base = cy + h / 2;
      final line = Path()
        ..moveTo(xa, base - st.shape.first.clamp(-.5, 1.5) * h);
      _wayLine(
        line,
        st.shape,
        xa,
        xb,
        s.width,
        (v) => base - v.clamp(-.5, 1.5) * h,
      );
      c.drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..strokeJoin = StrokeJoin.round
          ..isAntiAlias = true
          ..color = Color.lerp(fill, Grey.g100, r.dim ? .25 : .6)!,
      );
    }
    for (final k in r.keys) {
      final x = view.x(drag.previewKeyFrame(r.id, k));
      if (x < -8 || x > s.width + 8) continue;
      final on = r.picked.contains(k);
      final rad = on ? TimelineMetrics.keyPicked : TimelineMetrics.key;
      final d = Path()
        ..moveTo(x, cy - rad)
        ..lineTo(x + rad, cy)
        ..lineTo(x, cy + rad)
        ..lineTo(x - rad, cy)
        ..close();
      if (on) {
        c.drawPath(d, p..color = WindowTokens.keyDot);
        c.drawPath(
          d,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..strokeJoin = StrokeJoin.miter
            ..color = WindowTokens.onAccent,
        );
      } else {
        c.drawPath(d, p..color = r.dim ? Grey.g44 : WindowTokens.onAccent);
        c.drawPath(
          d,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = r.dim ? Grey.g26 : Color.lerp(fill, Grey.g100, .55)!,
        );
      }
    }
    if (lift > 0) c.restore();
  }

  /// Draws a property lane, like an envelope in an Ableton Live lane.
  /// Keyframes are breakpoints at their values, lowest at the bottom, joined by each keyframe's easing curve.
  /// Nothing is drawn before the first or after the last keyframe, because with many lanes a full-width line says nothing.
  /// The line is a lighter shade of the bar's colour, like the bar's own easing lines.
  void _lane(
    Canvas c,
    Size s,
    TimelineRow r,
    List<(int, double)> pts,
    double cy,
  ) {
    final view = viewport.view;
    final top = cy - TimelineMetrics.row / 2 + 4,
        h = TimelineMetrics.row - 9,
        col = Color.lerp(trackBarFill(r), Grey.g100, r.dim ? .25 : .6)!;
    Offset at((int, double) q) => Offset(
      view.x(drag.previewKeyFrame(r.id, q.$1, property: r.name)),
      top + (1 - q.$2) * h,
    );
    final line = Path()..moveTo(at(pts.first).dx, at(pts.first).dy);
    for (var i = 0; i < pts.length; i++) {
      final a = at(pts[i]),
          way = i + 1 < pts.length ? r.laneWays?.elementAtOrNull(i) : null;
      line.lineTo(a.dx, a.dy);
      if (way == null) continue;
      final b = at(pts[i + 1]);
      // Overshoot is clamped to stay within the lane.
      _wayLine(
        line,
        way,
        a.dx,
        b.dx,
        s.width,
        (v) => (a.dy + (b.dy - a.dy) * v).clamp(top - 3, top + h + 3),
      );
    }
    for (final i in r.laneOn) {
      if (i < 0 || i + 1 >= pts.length) continue;
      final la = at(pts[i]).dx, lb = at(pts[i + 1]).dx;
      final band = Rect.fromLTRB(
        la,
        cy - TimelineMetrics.row / 2,
        lb,
        cy + TimelineMetrics.row / 2,
      );
      c.drawRect(
        band,
        Paint()..color = WindowTokens.accent.withValues(alpha: .10),
      );
      for (final ex in [la, lb]) {
        c.drawRect(
          Rect.fromLTWH(ex, band.top, 1.5, band.height),
          Paint()..color = WindowTokens.accent,
        );
      }
    }
    c.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true
        ..color = col,
    );
    for (final q in pts) {
      final center = at(q);
      final on = r.picked.contains(q.$1);
      final radius =
          (on ? TimelineMetrics.keyPicked : TimelineMetrics.key) * .85;
      if (on) {
        c.drawCircle(center, radius + 1.5, Paint()..color = Grey.g00);
        c.drawCircle(center, radius, Paint()..color = WindowTokens.accent);
      } else {
        c.drawCircle(center, radius, Paint()..color = col);
      }
    }
  }

  /// Draws the layer's waveform from the engine's decibel values: -60 dB to full scale across the bar's height, using the loudest of each two points.
  void _audioFades(
    Canvas c,
    Rect bar,
    TimelineView view,
    int inF,
    int outF,
    int fadeInF,
    int fadeOutF,
    Color ink, {
    required bool selected,
  }) {
    final shade = Paint()..color = Grey.g00.withValues(alpha: .36);
    final line = Paint()
      ..color = ink.withValues(alpha: .8)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    final handleCol = ink.withValues(alpha: selected || fadeInF > 0 ? .9 : .45);
    final handleOutCol = ink.withValues(
      alpha: selected || fadeOutF > 0 ? .9 : .45,
    );

    if (fadeInF > 0) {
      final fx = view.x(inF + fadeInF).clamp(bar.left, bar.right);
      final tri = Path()
        ..moveTo(bar.left, bar.top)
        ..lineTo(fx, bar.top)
        ..lineTo(bar.left, bar.bottom)
        ..close();
      c.drawPath(tri, shade);
      c.drawLine(Offset(bar.left, bar.bottom), Offset(fx, bar.top), line);
      c.drawCircle(Offset(fx, bar.top + 3.5), 2.5, Paint()..color = handleCol);
    } else if (selected) {
      final tab = Path()
        ..moveTo(bar.left + 5, bar.top)
        ..lineTo(bar.left + 11, bar.top)
        ..lineTo(bar.left + 5, bar.top + 6)
        ..close();
      c.drawPath(tab, Paint()..color = handleCol);
    }

    if (fadeOutF > 0) {
      final fx = view.x(outF - fadeOutF).clamp(bar.left, bar.right);
      final tri = Path()
        ..moveTo(fx, bar.top)
        ..lineTo(bar.right, bar.top)
        ..lineTo(bar.right, bar.bottom)
        ..close();
      c.drawPath(tri, shade);
      c.drawLine(Offset(fx, bar.top), Offset(bar.right, bar.bottom), line);
      c.drawCircle(
        Offset(fx, bar.top + 3.5),
        2.5,
        Paint()..color = handleOutCol,
      );
    } else if (selected) {
      final tab = Path()
        ..moveTo(bar.right - 5, bar.top)
        ..lineTo(bar.right - 11, bar.top)
        ..lineTo(bar.right - 5, bar.top + 6)
        ..close();
      c.drawPath(tab, Paint()..color = handleOutCol);
    }
  }

  void _wave(
    Canvas c,
    Rect bar,
    Color ink,
    Color fill,
    int inF,
    List<double> db,
  ) {
    final view = viewport.view;
    // Gapless 1px dark silhouette (Ableton Live style) avoids picket-fence stripes.
    final p = Paint()..color = Color.lerp(fill, ink, .84)!;
    final h = bar.height - 3, cy = bar.center.dy;
    final left = math.max(bar.left + 5, 0.0).floorToDouble();
    final right = bar.right - 5;
    for (var x = left; x < right; x += 1) {
      final a0 = view.frameAt(x).floor() - inF,
          a1 = view.frameAt(x + 1).ceil() - inF;
      var loud = -100.0;
      for (var k = math.max(a0, 0); k <= a1 && k < db.length; k++) {
        if (db[k] > loud) loud = db[k];
      }
      final norm = ((loud + 54) / 54).clamp(0.0, 1.0);
      if (norm > 0) {
        final a = math.pow(norm, 1.2).toDouble();
        c.drawRect(
          Rect.fromCenter(
            center: Offset(x + 0.5, cy),
            width: 1,
            height: (a * h).clamp(1.0, h),
          ),
          p,
        );
      }
    }
  }

  @override
  bool shouldRepaint(TimelineTracksPainter o) =>
      o.view != view ||
      o.fps != fps ||
      o.vscroll != vscroll ||
      o.restAt != restAt ||
      o.tempo?.first != tempo?.first ||
      o.tempo?.every != tempo?.every ||
      !listEquals(o.rows, rows);
}

// ---------------------------------------------------------------- playhead
