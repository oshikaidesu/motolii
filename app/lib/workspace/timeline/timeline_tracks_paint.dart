// Painting for the timeline's tracks: each row's bar (fill, keyframes, easing curves, video frames, sound wave)
// and the value line of an open property lane.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show fineTickSpacing, majorTickSpacing;
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/ruler_marks.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart'
    show stretchHandlePositions, stretchHandleRowSpan;
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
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
  final n = way.length - 1, wide = xb - xa, absWide = wide.abs();
  if (n <= 0 || absWide <= 0) return;
  final every = math.max(1, (n * .7 / absWide).floor());
  if (wide > 0) {
    final from = ((-xa / wide * n).floor() - every).clamp(0, n),
        to = (((width - xa) / wide * n).ceil() + every).clamp(0, n);
    for (var i = from + every; i < to; i += every) {
      p.lineTo(xa + wide * i / n, y(way[i]));
    }
    p.lineTo(xa + wide * to / n, y(way[to]));
  } else {
    // Reverse-stretch preview: xa > xb, sample from xa back to xb cleanly.
    final from = (((width - xa) / wide * n).floor() - every).clamp(0, n),
        to = ((-xa / wide * n).ceil() + every).clamp(0, n);
    for (var i = from + every; i < to; i += every) {
      p.lineTo(xa + wide * i / n, y(way[i]));
    }
    p.lineTo(xa + wide * to / n, y(way[to]));
  }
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
    this.ruler,
    this.loopNotifier,
    this.timeSelectionNotifier,
    this.tempo,
  }) : view = viewport.view,
       vscroll = viewport.verticalScroll,
       restAt = drag.snappedAt,
       hoveredTrim = drag.hoveredTrim,
       super(
         repaint: Listenable.merge([
           viewport,
           drag,
           drag.hoveredTrimNotifier,
           ?rowsState,
           ?slip,
           ?ruler,
           ?loopNotifier,
           ?timeSelectionNotifier,
         ]),
       );
  final List<TimelineRow> rows;
  final TimelineViewport viewport;
  final TrackDrag drag;
  final TimelineRows? rowsState;
  final SlipEdit? slip;
  final RulerMarks? ruler;
  final ValueListenable<bool>? loopNotifier;
  final ValueListenable<(int, int)?>? timeSelectionNotifier;
  final Beats? tempo;
  final TimelineView view;
  final int fps;
  final double vscroll;

  /// What the drag snapped to: its frame and kind, or null.
  final SnapTarget? restAt;

  /// Hovered bar trim edge snapshot for [shouldRepaint].
  final ({int id, bool isHead})? hoveredTrim;

  @override
  void paint(Canvas c, Size s) {
    // Live data from the objects, not the snapshot fields.
    final view = viewport.view;
    final vscroll = viewport.verticalScroll;
    final restAt = drag.snappedAt;

    c.clipRect(Offset.zero & s);
    final duration =
        drag.workspace?.composition.duration ??
        CompositionSettings.defaultDuration;
    final p = Paint(), end = view.x(duration);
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
    // Quiet dashed hairline at the current auto-end so the canvas stays open (`0 → ∞`) without a dead wall.
    if (end >= 0 && end <= s.width) {
      final ex = end.roundToDouble();
      p.color = Grey.g38.withValues(alpha: 0.72);
      for (double y = 2; y < s.height; y += 8) {
        c.drawRect(Rect.fromLTWH(ex, y, 1, math.min(4, s.height - y)), p);
      }
    }
    // Ableton-style out-of-loop dimming veil when Loop is ON with a custom LoopRange.
    if (ruler case final r? when (loopNotifier?.value ?? false)) {
      final wIn = r.workIn, wOut = r.workOut;
      if (wOut > wIn && (wIn > 0 || wOut != duration)) {
        final veil = Grey.g00.withValues(alpha: Grey.light ? 0.08 : 0.28);
        final xIn = view.x(wIn);
        final xOut = view.x(wOut);
        if (xIn > 0) {
          c.drawRect(
            Rect.fromLTRB(0, 0, math.min(xIn, s.width), s.height),
            p..color = veil,
          );
        }
        if (xOut < s.width) {
          c.drawRect(
            Rect.fromLTRB(math.max(0.0, xOut), 0, s.width, s.height),
            p..color = veil,
          );
        }
        final lineColor = WindowTokens.accent.withValues(alpha: 0.38);
        if (xIn >= 0 && xIn <= s.width) {
          c.drawRect(
            Rect.fromLTWH(xIn.roundToDouble(), 0, 1, s.height),
            p..color = lineColor,
          );
        }
        if (xOut >= 0 && xOut <= s.width) {
          c.drawRect(
            Rect.fromLTWH(xOut.roundToDouble(), 0, 1, s.height),
            p..color = lineColor,
          );
        }
      }
    }
    // Ableton-style Time Selection highlight band across the tracks.
    if (timeSelectionNotifier?.value case (final selIn, final selOut)?
        when selOut > selIn) {
      final x0 = view.x(selIn);
      final x1 = view.x(selOut);
      if (x1 >= 0 && x0 <= s.width) {
        c.drawRect(
          Rect.fromLTRB(math.max(0.0, x0), 0, math.min(s.width, x1), s.height),
          p..color = WindowTokens.accent.withValues(alpha: 0.14),
        );
        final edge = WindowTokens.accent.withValues(alpha: 0.65);
        if (x0 >= 0 && x0 <= s.width) {
          c.drawRect(
            Rect.fromLTWH(x0.roundToDouble(), 0, 1, s.height),
            p..color = edge,
          );
        }
        if (x1 >= 0 && x1 <= s.width) {
          c.drawRect(
            Rect.fromLTWH(x1.roundToDouble(), 0, 1, s.height),
            p..color = edge,
          );
        }
      }
    }
    final reordering = rowsState?.isReordering == true;
    final rowStart = reordering ? 0 : firstRow.clamp(0, rows.length);
    final rowEnd = reordering
        ? rows.length
        : (lastRow + 1).clamp(0, rows.length);
    for (var i = rowStart; i < rowEnd; i++) {
      if (reordering && rowsState!.isDraggingRow(i)) continue;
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
      final pickedLayers = {
        for (final r in rows)
          if (r.picked.isNotEmpty) r.id,
      };
      if (stretchHandleRowSpan(
            rowLayerIds: [for (final r in rows) r.id],
            pickedLayers: pickedLayers,
            verticalScroll: vscroll,
          )
          case final span?) {
        final y0 = span.top.clamp(0.0, s.height);
        final y1 = span.bottom.clamp(0.0, s.height);
        final h = y1 - y0;
        if (h > 0) {
          // Outer `[` and `]` bracket grips aligned with hitTestTrack's stretchHandlePositions,
          // kept clear of keyframe diamonds so sliding a selected keyframe is never obstructed.
          final grips = stretchHandlePositions(view, lo, hi);
          final bracketPaint = Paint()
            ..color = WindowTokens.accent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..strokeCap = StrokeCap.square;
          const cap = 4.0;
          for (final (gx, dir) in [(grips.leftX, 1.0), (grips.rightX, -1.0)]) {
            final hx = gx.roundToDouble();
            c.drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromLTWH(hx - 2.5, y0, 5, h),
                const Radius.circular(2),
              ),
              p..color = WindowTokens.accent.withValues(alpha: .22),
            );
            final path = Path()
              ..moveTo(hx + dir * cap, y0 + 1)
              ..lineTo(hx, y0 + 1)
              ..lineTo(hx, y1 - 1)
              ..lineTo(hx + dir * cap, y1 - 1);
            c.drawPath(path, bracketPaint);
          }
        }
      }
    }
    if (drag.activeTrimHud case final hud?) {
      final rowIndex = rows.indexWhere((r) => r.lane == null && r.id == hud.id);
      if (rowIndex >= 0) {
        final top = rowIndex * TimelineMetrics.row - vscroll;
        _drawTrimHud(c, s, view.x(hud.frame), top, hud);
      }
    }
  }

  void _row(Canvas c, Size s, TimelineRow r, double cy, {double lift = 0}) {
    final view = viewport.view;
    final preview = drag.barRangePreview(r.id, r.inF, r.outF);
    final inF = preview?.inF ?? r.inF, outF = preview?.outF ?? r.outF;
    if (r.lane case final pts?) {
      // Quiet in/out range tint behind the property lane — no end ticks so the curve and selection stay primary.
      final x0 = view.x(inF), x1 = math.max(view.x(outF), x0 + 4);
      if (x1 >= 0 && x0 <= s.width) {
        final fill = trackBarFill(r);
        c.drawRect(
          Rect.fromLTRB(
            x0,
            cy - TimelineMetrics.row / 2 + 1,
            x1,
            cy + TimelineMetrics.row / 2 - 1,
          ),
          Paint()..color = fill.withValues(alpha: .05),
        );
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
    final isGroup = r.kind == LayerKind.group;
    final ghost = r.linkedGhost;
    if (isGroup && !ghost) {
      // Ableton-style Group Track overview: muted base filled with stacked child clip strips.
      _drawGroupBar(c, bar, rr, fill, r, view);
    } else if (ghost) {
      // Translucent linked-member reference bar under an expanded Group; edits the real layer in sync.
      c.drawRRect(
        rr,
        p..color = fill.withValues(alpha: r.selected ? 0.48 : 0.34),
      );
    } else {
      c.drawRRect(rr, p..color = fill);
    }
    c.save();
    c.clipRRect(rr);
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
          opacity: (r.dim ? .35 : .8) * (ghost ? .45 : 1.0),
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
          opacity: (r.dim ? .35 : .8) * (ghost ? .45 : 1.0),
          filterQuality: FilterQuality.low,
        );
      }
    }
    if (r.wave case final w? when w.isNotEmpty) {
      if (r.frames == null || r.frames!.isEmpty) {
        _wave(c, bar, ink, fill, inF, w, muted: r.audioMuted);
      } else {
        _videoWaveOverlay(c, bar, inF, w, dim: r.dim, muted: r.audioMuted);
      }
    }
    // Opacity fade-in / fade-out ramp overlay (cameras & all visible layers).
    final liveFadeIn = drag.previewFade(r.id, isHead: true, fallback: r.fadeIn);
    final liveFadeOut = drag.previewFade(
      r.id,
      isHead: false,
      fallback: r.fadeOut,
    );
    if (liveFadeIn > 0) {
      final fx = view.x(inF + liveFadeIn).clamp(bar.left, bar.right);
      final ramp = Path()
        ..moveTo(bar.left, bar.top)
        ..lineTo(fx, bar.top)
        ..lineTo(bar.left, bar.bottom)
        ..close();
      c.drawPath(ramp, Paint()..color = Grey.g00.withValues(alpha: 0.34));
      c.drawLine(
        Offset(bar.left, bar.bottom),
        Offset(fx, bar.top),
        Paint()
          ..color = Grey.g100.withValues(alpha: 0.78)
          ..strokeWidth = 1.25
          ..isAntiAlias = true,
      );
    }
    if (liveFadeOut > 0) {
      final fx = view.x(outF - liveFadeOut).clamp(bar.left, bar.right);
      final ramp = Path()
        ..moveTo(fx, bar.top)
        ..lineTo(bar.right, bar.top)
        ..lineTo(bar.right, bar.bottom)
        ..close();
      c.drawPath(ramp, Paint()..color = Grey.g00.withValues(alpha: 0.34));
      c.drawLine(
        Offset(fx, bar.top),
        Offset(bar.right, bar.bottom),
        Paint()
          ..color = Grey.g100.withValues(alpha: 0.78)
          ..strokeWidth = 1.25
          ..isAntiAlias = true,
      );
    }
    // Single unified trim grip per bar edge (drawn above thumbnails/waveforms so it stays legible
    // and aligns visually with the 10px hit reach); widens to 6px and highlights on hover or active trim.
    final limit = drag.limitEdge;
    final bulk = drag.bulkTrimEdge;
    final hover = drag.hoveredTrim;
    final activeTrim = drag.activeTrimHud;
    final headLimit = limit != null && limit.id == r.id && limit.isHead;
    final tailLimit = limit != null && limit.id == r.id && !limit.isHead;
    final headBulk = bulk != null && bulk.id == r.id && bulk.isHead;
    final tailBulk = bulk != null && bulk.id == r.id && !bulk.isHead;
    final headHot =
        !r.locked &&
        ((hover != null && hover.id == r.id && hover.isHead) ||
            (activeTrim != null && activeTrim.id == r.id && activeTrim.isHead));
    final tailHot =
        !r.locked &&
        ((hover != null && hover.id == r.id && !hover.isHead) ||
            (activeTrim != null &&
                activeTrim.id == r.id &&
                !activeTrim.isHead));
    final headW = headHot || headLimit || headBulk ? 6.0 : 5.0;
    final tailW = tailHot || tailLimit || tailBulk ? 6.0 : 5.0;
    final hotFill = Color.lerp(fill, WindowTokens.accent, 0.55)!;
    final ghostGrip = ghost ? grip.withValues(alpha: 0.50) : grip;
    c.drawRect(
      Rect.fromLTWH(x0, bar.top, headW, bar.height),
      p
        ..color = headLimit
            ? WindowTokens.alert
            : (headBulk
                  ? WindowTokens.accent
                  : (headHot ? hotFill : ghostGrip)),
    );
    c.drawRect(
      Rect.fromLTWH(x1 - tailW, bar.top, tailW, bar.height),
      p
        ..color = tailLimit
            ? WindowTokens.alert
            : (tailBulk
                  ? WindowTokens.accent
                  : (tailHot ? hotFill : ghostGrip)),
    );
    final gh = math.min(10.0, bar.height - 6.0);
    final gy = bar.center.dy - gh / 2;
    if (gh > 2) {
      final headNotchW = headHot ? 2.0 : 1.5;
      final tailNotchW = tailHot ? 2.0 : 1.5;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x0 + (headW - headNotchW) / 2, gy, headNotchW, gh),
          const Radius.circular(1),
        ),
        p..color = headHot ? Grey.g100 : ink.withAlpha(r.selected ? 215 : 130),
      );
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            x1 - tailW + (tailW - tailNotchW) / 2,
            gy,
            tailNotchW,
            gh,
          ),
          const Radius.circular(1),
        ),
        p..color = tailHot ? Grey.g100 : ink.withAlpha(r.selected ? 215 : 130),
      );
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
          ..color = ghost
              ? WindowTokens.accentHot.withValues(alpha: 0.80)
              : WindowTokens.accentHot,
      );
    } else if (ghost) {
      c.drawRRect(
        rr.deflate(.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0
          ..color = fill.withValues(alpha: 0.58),
      );
    }
    for (final st in r.stretches) {
      // Same-hue velocity heat strip between keyframes: calm at rest, crisp highlight at peak motion speed.
      final xa = view.x(drag.previewKeyFrame(r.id, st.from)),
          xb = view.x(drag.previewKeyFrame(r.id, st.to));
      if (xb - xa < 6 || xb < 0 || xa > s.width) continue;
      _drawMotionHeatLine(c, xa, xb, cy, fill, st.shape, dim: r.dim);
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
      if (isGroup && !ghost) {
        // Dark contrast halo so a Group's own keyframe diamonds stay unmistakable over stacked child strips.
        c.drawPath(
          d,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.0
            ..strokeJoin = StrokeJoin.miter
            ..color = Grey.g00.withValues(alpha: 0.72),
        );
      }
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
        final keyEdge = HSLColor.fromColor(fill)
            .withLightness(
              (HSLColor.fromColor(fill).lightness - 0.30).clamp(0.14, 0.45),
            )
            .toColor();
        c.drawPath(d, p..color = r.dim ? Grey.g56 : Grey.g100);
        c.drawPath(
          d,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.25
            ..color = r.dim ? Grey.g26 : keyEdge,
        );
      }
    }
    if (lift > 0) c.restore();
  }

  /// Paints an Ableton-style Group Track overview bar: calm muted base filled edge-to-edge with stacked child clips.
  void _drawGroupBar(
    Canvas c,
    Rect bar,
    RRect rr,
    Color fill,
    TimelineRow r,
    TimelineView view,
  ) {
    final p = Paint();
    final baseBg = Color.lerp(
      Grey.g20,
      fill,
      r.dim ? 0.14 : (r.selected ? 0.36 : 0.24),
    )!;
    c.drawRRect(rr, p..color = baseBg);

    final clips = r.groupClips;
    if (clips.isEmpty) return;

    c.save();
    c.clipRRect(rr);
    final inner = Rect.fromLTRB(
      bar.left + 5.0,
      bar.top + 1.0,
      bar.right - 5.0,
      bar.bottom - 1.0,
    );
    if (inner.width > 2 && inner.height > 2) {
      c.clipRect(inner);
      final n = clips.length;
      final gap = n <= 4 ? 1.0 : (n <= 8 ? 0.5 : 0.0);
      final laneH = math.max(1.0, (inner.height - gap * (n - 1)) / n);
      final alpha = r.dim ? 0.35 : (r.groupOpen ? 0.55 : 0.88);
      for (var k = 0; k < n; k++) {
        final clip = clips[k];
        final cp = drag.barRangePreview(clip.id, clip.inF, clip.outF);
        final cx0 = view.x(cp?.inF ?? clip.inF);
        final cx1 = math.max(view.x(cp?.outF ?? clip.outF), cx0 + 2.0);
        if (cx1 < inner.left || cx0 > inner.right) continue;
        final y = inner.top + k * (laneH + gap);
        final clipColor = clip.dim
            ? Grey.g44.withValues(alpha: 0.45)
            : Color.lerp(clip.color, Grey.g20, 0.12)!.withValues(alpha: alpha);
        c.drawRect(Rect.fromLTRB(cx0, y, cx1, y + laneH), p..color = clipColor);
      }
    }
    c.restore();
  }

  /// Draws a clean motion-velocity strip between two keyframes on a solid-colour layer bar.
  /// Uses a saturated same-hue deep rail plus pure white luminance for peak motion so bright warm bars never muddy.
  void _drawMotionHeatLine(
    Canvas c,
    double xa,
    double xb,
    double cy,
    Color barFill,
    List<double> shape, {
    required bool dim,
  }) {
    final n = shape.length - 1;
    if (n <= 0) return;
    final startX = xa + 4.5;
    final endX = xb - 4.5;
    if (endX - startX < 4) return;

    const samples = 16;
    final stops = <double>[];
    final colors = <Color>[];
    final hsl = HSLColor.fromColor(barFill);
    // Deep saturated same-hue tone keeps warm bars vivid instead of muddying with grey/black.
    final deepTone = hsl
        .withLightness((hsl.lightness - 0.24).clamp(0.16, 0.55))
        .withSaturation((hsl.saturation + 0.12).clamp(0.0, 1.0))
        .toColor();
    final quiet = deepTone.withValues(alpha: dim ? .16 : .28);
    final mid = deepTone.withValues(alpha: dim ? .26 : .52);
    final hot = Grey.g100.withValues(alpha: dim ? .45 : .95);

    // Subtle same-hue groove behind the highlight so pure white peaks stay readable even on pale bars.
    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(startX, cy - 2.0, endX, cy + 2.0),
        const Radius.circular(2.0),
      ),
      Paint()..color = deepTone.withValues(alpha: dim ? .14 : .28),
    );

    for (var i = 0; i <= samples; i++) {
      final t = i / samples;
      final idx = (t * n).round().clamp(0, n);
      final lo = math.max(0, idx - 1);
      final hi = math.min(n, idx + 1);
      final d = hi - lo;
      // Normalised velocity: 0 = rest, 1 = linear, >=2.0 = crisp ease peak.
      final raw = d > 0 ? ((shape[hi] - shape[lo]).abs() * n / d) : 0.0;
      final speed = (raw / 2.0).clamp(0.0, 1.0);
      final col = speed < 0.35
          ? Color.lerp(quiet, mid, speed / 0.35)!
          : Color.lerp(mid, hot, (speed - 0.35) / 0.65)!;
      colors.add(col);
      stops.add(t);
    }

    c.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(startX, cy - 1.5, endX, cy + 1.5),
        const Radius.circular(1.5),
      ),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(startX, cy),
          Offset(endX, cy),
          colors,
          stops,
        ),
    );
  }

  /// Draws a property lane, like an envelope in an Ableton Live lane.
  /// Every curve stays legible in its layer's own colour so full-pass motion is always readable;
  /// selected stretches lift cleanly with extra weight, a soft same-colour glow, a white core highlight, and crisp white-core boundary nodes.
  void _lane(
    Canvas c,
    Size s,
    TimelineRow r,
    List<(int, double)> pts,
    double cy,
  ) {
    final view = viewport.view;
    final top = cy - TimelineMetrics.row / 2 + 4.5,
        h = TimelineMetrics.row - 9.5,
        barFill = trackBarFill(r),
        baseHsl = HSLColor.fromColor(barFill);

    // Vivid object colour for selected stretches; for near-neutral layers (e.g. beige text) boost luminance cleanly
    // so selected stretches always separate sharply from desaturated grey unselected curves.
    final Color vivid;
    if (baseHsl.saturation < 0.25) {
      vivid = Grey.light ? Grey.g13 : Grey.g95;
    } else {
      vivid = baseHsl
          .withSaturation((baseHsl.saturation + 0.18).clamp(0.0, 1.0))
          .withLightness(
            Grey.light
                ? (baseHsl.lightness - 0.10).clamp(0.32, 0.56)
                : (baseHsl.lightness + 0.04).clamp(0.58, 0.76),
          )
          .toColor();
    }
    final idleCol = Color.lerp(barFill, Grey.g100, r.dim ? .20 : .42)!;

    Offset at((int, double) q) => Offset(
      view.x(drag.previewKeyFrame(r.id, q.$1, property: r.name)),
      top + (1 - q.$2) * h,
    );

    final selectedIndices = <int>{
      for (final idx in r.laneOn)
        if (idx >= 0 && idx + 1 < pts.length) idx,
    };

    // Identify outer boundary keys vs interior keys of each contiguous selected stretch run.
    final outerEnds = <int>{};
    final innerEnds = <int>{};
    if (selectedIndices.isNotEmpty) {
      final sorted = selectedIndices.toList()..sort();
      var k = 0;
      while (k < sorted.length) {
        final start = sorted[k];
        var end = start;
        while (k + 1 < sorted.length && sorted[k + 1] == end + 1) {
          k++;
          end = sorted[k];
        }
        outerEnds
          ..add(pts[start].$1)
          ..add(pts[end + 1].$1);
        for (var m = start + 1; m <= end; m++) {
          innerEnds.add(pts[m].$1);
        }
        k++;
      }
    }

    // 1. Curves: keep every lane legible in its own layer colour for full-pass motion reading;
    // lift selected stretches cleanly with extra weight, a soft same-colour halo, and a crisp white core highlight.
    final unselectedPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.45
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true
      ..color = idleCol.withValues(alpha: r.dim ? .38 : .82);
    final haloPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.5
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true
      ..color = vivid.withValues(alpha: Grey.light ? .22 : .28);
    final hotPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.8
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true
      ..color = vivid;
    final corePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true
      ..color = Grey.g100.withValues(alpha: Grey.light ? .70 : .88);

    Path segmentPath(int i) {
      final a = at(pts[i]), b = at(pts[i + 1]);
      final way = r.laneWays?.elementAtOrNull(i);
      final seg = Path()..moveTo(a.dx, a.dy);
      if (way != null) {
        _wayLine(
          seg,
          way,
          a.dx,
          b.dx,
          s.width,
          (v) => (a.dy + (b.dy - a.dy) * v).clamp(top - 2, top + h + 2),
        );
      } else {
        seg.lineTo(b.dx, b.dy);
      }
      return seg;
    }

    for (var i = 0; i + 1 < pts.length; i++) {
      if (!selectedIndices.contains(i)) {
        c.drawPath(segmentPath(i), unselectedPaint);
      }
    }
    for (var i = 0; i + 1 < pts.length; i++) {
      if (selectedIndices.contains(i)) {
        final seg = segmentPath(i);
        c.drawPath(seg, haloPaint);
        c.drawPath(seg, hotPaint);
        c.drawPath(seg, corePaint);
      }
    }

    // 2. Breakpoint nodes: clean white-core rings at selected stretch boundaries; warm object-colour dots elsewhere.
    for (final q in pts) {
      final center = at(q);
      final on = r.picked.contains(q.$1);
      if (on) {
        final radius = TimelineMetrics.keyPicked * .85;
        c.drawCircle(center, radius + 1.5, Paint()..color = WindowTokens.body);
        c.drawCircle(center, radius, Paint()..color = WindowTokens.accent);
      } else if (outerEnds.contains(q.$1)) {
        final radius = TimelineMetrics.key * .92;
        c.drawCircle(center, radius, Paint()..color = Grey.g100);
        c.drawCircle(
          center,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.65
            ..color = vivid,
        );
      } else if (innerEnds.contains(q.$1)) {
        c.drawCircle(
          center,
          TimelineMetrics.key * .78,
          Paint()..color = Grey.g100,
        );
        c.drawCircle(
          center,
          TimelineMetrics.key * .78,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2
            ..color = vivid,
        );
      } else {
        c.drawCircle(
          center,
          TimelineMetrics.key * .76,
          Paint()..color = idleCol.withValues(alpha: r.dim ? .42 : .92),
        );
      }
    }
  }

  /// Draws the layer's waveform from the engine's decibel values: -60 dB to full scale across the bar's height, using the loudest of each two points.
  void _wave(
    Canvas c,
    Rect bar,
    Color ink,
    Color fill,
    int inF,
    List<double> db, {
    bool muted = false,
  }) {
    final view = viewport.view;
    // Gapless 1px dark silhouette (Ableton Live style) avoids picket-fence stripes.
    final base = Color.lerp(fill, ink, .84)!;
    final p = Paint()..color = muted ? base.withValues(alpha: 0.45) : base;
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

  /// Draws a restrained bottom-edge waveform strip over a video clip's thumbnail frames.
  void _videoWaveOverlay(
    Canvas c,
    Rect bar,
    int inF,
    List<double> db, {
    required bool dim,
    required bool muted,
  }) {
    if (bar.height < 8 || bar.width <= 12) return;
    final view = viewport.view;
    final stripH = (bar.height * 0.36).clamp(6.5, 11.0);
    final strip = Rect.fromLTRB(
      bar.left + 5,
      bar.bottom - stripH,
      bar.right - 5,
      bar.bottom,
    );
    if (strip.width <= 0) return;

    c.drawRect(
      strip,
      Paint()
        ..color = DarkGrey.g00.withValues(alpha: muted || dim ? 0.35 : 0.45),
    );

    final wavePaint = Paint()
      ..color = WindowTokens.toneAudio.withValues(
        alpha: muted ? 0.25 : (dim ? 0.38 : 0.95),
      );
    final maxH = math.max(1.0, stripH - 1.5);
    final ampScale = muted ? 0.45 : 1.0;
    final baseY = strip.bottom - 0.5;
    final left = math.max(strip.left, 0.0).floorToDouble();
    final right = strip.right;
    for (var x = left; x < right; x += 1) {
      final a0 = view.frameAt(x).floor() - inF,
          a1 = view.frameAt(x + 1).ceil() - inF;
      var loud = -100.0;
      for (var k = math.max(a0, 0); k <= a1 && k < db.length; k++) {
        if (db[k] > loud) loud = db[k];
      }
      final norm = ((loud + 54) / 54).clamp(0.0, 1.0);
      if (norm > 0) {
        final a = math.pow(norm, 1.15).toDouble() * ampScale;
        final barH = (a * maxH).clamp(1.0, maxH);
        c.drawRect(Rect.fromLTWH(x, baseY - barH, 1, barH), wavePaint);
      }
    }

    if (muted) {
      c.save();
      c.clipRect(strip);
      final slash = Paint()
        ..color = DarkGrey.g91.withValues(alpha: 0.22)
        ..strokeWidth = 0.85;
      for (var x = strip.left - strip.height; x < strip.right; x += 6) {
        c.drawLine(
          Offset(x, strip.bottom),
          Offset(x + strip.height, strip.top),
          slash,
        );
      }
      c.restore();
    }
  }

  /// Draws a compact live time HUD pill beside the actively trimmed edge (e.g. `In 01.20s (+0.40s)`).
  void _drawTrimHud(
    Canvas c,
    Size s,
    double edgeX,
    double rowTop,
    ({int id, bool isHead, int frame, int delta}) hud,
  ) {
    final safeFps = math.max(1, fps);
    final sec = hud.frame / safeFps;
    final dSec = hud.delta / safeFps;
    final edgeTag = hud.isHead ? 'In' : 'Out';
    final sign = dSec > 0 ? '+' : '';
    final timeStr = '${sec.toStringAsFixed(2).padLeft(5, '0')}s';
    final deltaStr = ' ($sign${dSec.toStringAsFixed(2)}s)';
    final tp = TextPainter(
      text: TextSpan(
        children: [
          TextSpan(
            text: '$edgeTag ',
            style: TextStyles.micro(Grey.g63).copyWith(fontSize: 9.5),
          ),
          TextSpan(
            text: timeStr,
            style: TextStyles.value(Grey.g95).copyWith(fontSize: 9.5),
          ),
          TextSpan(
            text: deltaStr,
            style: TextStyles.value(Grey.g63).copyWith(fontSize: 9.5),
          ),
        ],
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    const padX = 6.0;
    const padY = 2.5;
    final pillW = tp.width + padX * 2;
    final pillH = tp.height + padY * 2;
    final left = (edgeX - pillW / 2)
        .clamp(4.0, math.max(4.0, s.width - pillW - 4.0))
        .toDouble();
    final preferTop = rowTop - pillH - 4.0;
    final top = preferTop >= 2.0
        ? preferTop
        : math.min(s.height - pillH - 2.0, rowTop + TimelineMetrics.row + 4.0);
    final rr = RRect.fromRectAndRadius(
      Rect.fromLTWH(left, top, pillW, pillH),
      const Radius.circular(4),
    );
    c.drawRRect(rr, Paint()..color = WindowTokens.card);
    c.drawRRect(
      rr,
      Paint()
        ..color = WindowTokens.line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    tp.paint(c, Offset(left + padX, top + padY));
  }

  @override
  bool shouldRepaint(TimelineTracksPainter o) =>
      o.view != view ||
      o.fps != fps ||
      o.vscroll != vscroll ||
      o.restAt != restAt ||
      o.hoveredTrim != hoveredTrim ||
      o.tempo?.first != tempo?.first ||
      o.tempo?.every != tempo?.every ||
      !listEquals(o.rows, rows);
}

// ---------------------------------------------------------------- playhead
