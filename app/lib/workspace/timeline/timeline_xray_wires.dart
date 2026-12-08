// Number-free Timeline X-Ray overlay & Last-Touched continuous curve strip:
// visualizes cross-layer morph/driver wires jumping over unrelated middle layers.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/path_morph_shapes.dart'
    show PathMorphBadge, PathMorphShape, SignalGlyphs;

/// One row displayed in [TimelineXRayPanel]. Zero numeric fields live here.
class TimelineXRayTrack {
  const TimelineXRayTrack({
    required this.name,
    required this.tone,
    required this.startFrac,
    required this.endFrac,
    this.selected = false,
    this.showShapeCurve = false,
    this.knotStart = false,
    this.knotEnd = false,
  });

  final String name;
  final Color tone;
  final double startFrac;
  final double endFrac;
  final bool selected;
  final bool showShapeCurve;
  final bool knotStart;
  final bool knotEnd;
}

/// One cross-layer wire drawn on demand when Timeline X-Ray is enabled.
class TimelineXRayWire {
  const TimelineXRayWire({
    required this.fromTrack,
    required this.fromFrac,
    required this.toTrack,
    required this.toFrac,
    this.selected = false,
    this.dashed = false,
  });

  final int fromTrack;
  final double fromFrac;
  final int toTrack;
  final double toFrac;
  final bool selected;
  final bool dashed;
}

/// Compact number-free Timeline panel illustrating Last-Touched continuous curves
/// (Base core + Depth wave envelope) and cross-layer X-Ray wires over unrelated rows.
class TimelineXRayPanel extends StatelessWidget {
  const TimelineXRayPanel({
    super.key,
    required this.tracks,
    required this.wires,
    this.xrayOn = true,
  });

  final List<TimelineXRayTrack> tracks;
  final List<TimelineXRayWire> wires;
  final bool xrayOn;

  static const double _labelW = 78.0;
  static const double _rowH = 24.0;
  static const double _curveRowH = 50.0;

  @override
  Widget build(BuildContext context) {
    final rowHeights = [
      for (final t in tracks) t.showShapeCurve ? _curveRowH : _rowH,
    ];
    final rowTops = <double>[];
    var y = 0.0;
    for (final h in rowHeights) {
      rowTops.add(y);
      y += h + 3.0;
    }
    final bodyH = math.max(0.0, y - 3.0);

    return Container(
      padding: EdgeInsets.all(Shape.s(8)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(
          color: WindowTokens.hairline,
          width: 0.75,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Quiet header: playhead ruler ticks + X-Ray icon toggle (zero numeric clutter)
          Row(
            children: [
              SizedBox(
                width: _labelW,
                child: Row(
                  children: [
                    Container(
                      height: Shape.z(17),
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
                      decoration: BoxDecoration(
                        color: xrayOn
                            ? (Grey.light ? Grey.g13 : Grey.g26)
                            : WindowTokens.well,
                        borderRadius: Shape.round(4.5),
                        border: xrayOn
                            ? Border.all(
                                color: Accent.ink,
                                width: 0.8,
                                strokeAlign: BorderSide.strokeAlignInside,
                              )
                            : null,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          PathMorphBadge(
                            shape: PathMorphShape.wavyBus,
                            color: xrayOn ? Accent.ink : Grey.g63,
                            size: 9,
                            active: xrayOn,
                          ),
                          SizedBox(width: Shape.s(3.5)),
                          Text(
                            'X-Ray',
                            style: TextStyles.micro(
                              xrayOn ? Grey.g95 : Grey.g63,
                            ).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SizedBox(
                  height: Shape.z(12),
                  child: CustomPaint(
                    painter: _MiniRulerPainter(Grey.g38, Accent.ink),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: Shape.s(6)),
          SizedBox(
            height: bodyH,
            child: LayoutBuilder(
              builder: (_, box) {
                final laneW = math.max(1.0, box.maxWidth - _labelW);
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (var i = 0; i < tracks.length; i++)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: rowTops[i],
                        height: rowHeights[i],
                        child: _TrackRow(
                          track: tracks[i],
                          labelW: _labelW,
                          laneW: laneW,
                        ),
                      ),
                    if (xrayOn)
                      Positioned(
                        left: _labelW,
                        top: 0,
                        width: laneW,
                        height: bodyH,
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _TimelineWiresPainter(
                              wires: wires,
                              rowTops: rowTops,
                              rowHeights: rowHeights,
                              accent: Accent.ink,
                              secondary: Grey.g63,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _TrackRow extends StatelessWidget {
  const _TrackRow({
    required this.track,
    required this.labelW,
    required this.laneW,
  });

  final TimelineXRayTrack track;
  final double labelW;
  final double laneW;

  @override
  Widget build(BuildContext context) {
    final left = (track.startFrac * laneW).clamp(0.0, laneW);
    final right = (track.endFrac * laneW).clamp(left + 8.0, laneW);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: labelW,
          child: Row(
            children: [
              Container(
                width: Shape.z(6),
                height: Shape.z(6),
                decoration: BoxDecoration(
                  color: track.tone,
                  borderRadius: Shape.round(2),
                ),
              ),
              SizedBox(width: Shape.s(5)),
              Expanded(
                child: Text(
                  track.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(track.selected ? Grey.g95 : Grey.g76)
                      .copyWith(
                        fontWeight: track.selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Grey.light ? Grey.g15 : WindowTokens.well,
              borderRadius: Shape.round(4),
            ),
            child: Stack(
              children: [
                Positioned(
                  left: left,
                  width: right - left,
                  top: 2,
                  bottom: 2,
                  child: Container(
                    decoration: BoxDecoration(
                      color: track.selected
                          ? (Grey.light ? Grey.g13 : Grey.g20)
                          : (Grey.light ? Grey.g20 : Grey.g15),
                      borderRadius: Shape.round(4),
                      border: Border.all(
                        color: track.selected
                            ? track.tone.withValues(alpha: 0.75)
                            : WindowTokens.hairline,
                        width: track.selected ? 0.9 : 0.5,
                        strokeAlign: BorderSide.strokeAlignInside,
                      ),
                    ),
                    child: track.showShapeCurve
                        ? CustomPaint(
                            painter: _LastTouchedShapeCurvePainter(
                              ink: Accent.ink,
                              core: Grey.g91,
                              dim: Grey.light ? Grey.g76 : Grey.g63,
                            ),
                          )
                        : null,
                  ),
                ),
                if (track.knotStart)
                  Positioned(
                    left: left - 3.5,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: PathMorphBadge(
                        shape: PathMorphShape.scallopCookie,
                        color: Accent.ink,
                        size: 7.5,
                      ),
                    ),
                  ),
                if (track.knotEnd)
                  Positioned(
                    left: right - 3.5,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: PathMorphBadge(
                        shape: PathMorphShape.scallopCookie,
                        color: Accent.ink,
                        size: 7.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Number-free Last-Touched continuous curve inside a timeline bar:
/// left edge shows tiny shape detents (`○ ★ ◇`), core line = Base, wave band = Depth.
class _LastTouchedShapeCurvePainter extends CustomPainter {
  const _LastTouchedShapeCurvePainter({
    required this.ink,
    required this.core,
    required this.dim,
  });

  final Color ink;
  final Color core;
  final Color dim;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 28 || size.height < 16) return;
    // Left detent guide icons (`◇` top, `★` mid, `○` bottom) — zero numbers!
    const tags = ['diamond', 'star', 'circle'];
    for (var i = 0; i < tags.length; i++) {
      final y = size.height * (0.2 + i * 0.3);
      canvas.save();
      canvas.translate(7.5, y - 4.25);
      SignalGlyphs.drawDiscreteTag(canvas, const Size(8.5, 8.5), tags[i], dim);
      canvas.restore();
    }

    final x0 = 20.0;
    final w = size.width - x0 - 5.0;
    if (w <= 4) return;
    double baseY(double u) {
      // Smooth continuous S-curve rising from Circle (bottom) to Star/Diamond (upper)
      final s = u * u * (3 - 2 * u);
      return size.height * (0.76 - 0.5 * s);
    }

    // Driven Depth wave riding along the Base curve.
    final wave = Path();
    const steps = 40;
    for (var i = 0; i <= steps; i++) {
      final u = i / steps;
      final x = x0 + u * w;
      final env = math.sin(u * math.pi * 6.0) * (size.height * 0.14);
      final y = (baseY(u) + env).clamp(3.0, size.height - 3.0);
      if (i == 0) {
        wave.moveTo(x, y);
      } else {
        wave.lineTo(x, y);
      }
    }
    canvas.drawPath(
      wave,
      Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.25
        ..strokeCap = StrokeCap.round,
    );

    // Core Base curve + 2 keyframe dots.
    final base = Path();
    for (var i = 0; i <= steps; i++) {
      final u = i / steps;
      final x = x0 + u * w;
      final y = baseY(u);
      if (i == 0) {
        base.moveTo(x, y);
      } else {
        base.lineTo(x, y);
      }
    }
    canvas.drawPath(
      base,
      Paint()
        ..color = core.withValues(alpha: 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    for (final u in const [0.1, 0.88]) {
      canvas.drawCircle(
        Offset(x0 + u * w, baseY(u)),
        2.2,
        Paint()..color = core,
      );
    }
  }

  @override
  bool shouldRepaint(_LastTouchedShapeCurvePainter o) =>
      o.ink != ink || o.core != core;
}

class _TimelineWiresPainter extends CustomPainter {
  const _TimelineWiresPainter({
    required this.wires,
    required this.rowTops,
    required this.rowHeights,
    required this.accent,
    required this.secondary,
  });

  final List<TimelineXRayWire> wires;
  final List<double> rowTops;
  final List<double> rowHeights;
  final Color accent;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    for (final w in wires) {
      if (w.fromTrack >= rowTops.length || w.toTrack >= rowTops.length) {
        continue;
      }
      final p0 = Offset(
        w.fromFrac * size.width,
        rowTops[w.fromTrack] + rowHeights[w.fromTrack] * 0.5,
      );
      final goingDown = w.toTrack >= w.fromTrack;
      // Land upward secondary wires cleanly on the destination bar's bottom edge
      // so the arrowhead never collides with interior curves.
      final p1 = Offset(
        w.toFrac * size.width,
        w.dashed && !goingDown
            ? rowTops[w.toTrack] + rowHeights[w.toTrack] - 2.0
            : rowTops[w.toTrack] + rowHeights[w.toTrack] * 0.5,
      );
      final bend = math.max(20.0, (p1.dy - p0.dy).abs() * 0.28);
      final c1 = Offset(p0.dx + bend, p0.dy);
      final c2 = w.dashed && !goingDown
          ? Offset(p1.dx, p1.dy + 12.0)
          : Offset(p1.dx - bend, p1.dy);
      final path = Path()
        ..moveTo(p0.dx, p0.dy)
        ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p1.dx, p1.dy);

      final color = w.selected ? accent : (Grey.light ? Grey.g76 : Grey.g91);
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = w.selected ? 1.85 : 1.4
        ..strokeCap = StrokeCap.round;

      if (w.dashed) {
        for (final m in path.computeMetrics()) {
          var d = 0.0;
          while (d < m.length - 5.0) {
            final end = math.min(d + 4.0, m.length - 5.0);
            canvas.drawPath(m.extractPath(d, end), paint);
            d += 7.0;
          }
        }
        // Source anchor dot so origin is unmistakable.
        canvas.drawCircle(p0, 2.5, Paint()..color = color);
      } else {
        canvas.drawPath(path, paint);
        canvas.drawCircle(p0, 2.8, Paint()..color = color);
      }

      // Directional arrowhead at destination (`p1`) so flow direction is never ambiguous.
      final metrics = path.computeMetrics().toList();
      if (metrics.isNotEmpty) {
        final m = metrics.last;
        final tangent = m.getTangentForOffset(math.max(0.0, m.length - 1.5));
        final angle = tangent != null
            ? math.atan2(tangent.vector.dy, tangent.vector.dx)
            : (goingDown ? math.pi * 0.5 : -math.pi * 0.5);
        const headLen = 6.2;
        const spread = 0.48;
        final tip = p1;
        final left = Offset(
          tip.dx - headLen * math.cos(angle - spread),
          tip.dy - headLen * math.sin(angle - spread),
        );
        final right = Offset(
          tip.dx - headLen * math.cos(angle + spread),
          tip.dy - headLen * math.sin(angle + spread),
        );
        canvas.drawPath(
          Path()
            ..moveTo(tip.dx, tip.dy)
            ..lineTo(left.dx, left.dy)
            ..lineTo(right.dx, right.dy)
            ..close(),
          Paint()..color = color,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_TimelineWiresPainter o) =>
      o.wires != wires || o.accent != accent;
}

class _MiniRulerPainter extends CustomPainter {
  const _MiniRulerPainter(this.tickColor, this.playheadColor);
  final Color tickColor;
  final Color playheadColor;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = tickColor
      ..strokeWidth = 1.0;
    const ticks = 16;
    for (var i = 0; i <= ticks; i++) {
      final x = (i / ticks) * size.width;
      final tall = i % 4 == 0;
      canvas.drawLine(Offset(x, tall ? 2 : 6), Offset(x, size.height), p);
    }
    final px = size.width * 0.44;
    canvas.drawCircle(
      Offset(px, size.height * 0.5),
      2.6,
      Paint()..color = playheadColor,
    );
  }

  @override
  bool shouldRepaint(_MiniRulerPainter o) =>
      o.tickColor != tickColor || o.playheadColor != playheadColor;
}
