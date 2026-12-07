// Tactile vector path-morph primitives (Pucker & Bloat, Scallop, Wavy/Zigzag Rail) for active UI states.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

/// Geometric vector shape families used for subtle tactile path morphs.
enum PathMorphShape {
  /// Quiet resting dot.
  circle,

  /// Four-lobe Pucker & Bloat flower for live musical beat / wave modulation.
  bloatFlower,

  /// Eight-scallop soft-burst seal for discrete `@` cyclers and solved telemetry.
  scallopCookie,

  /// Superellipse squircle for active toggle/pill states.
  squircle,

  /// Double wavy field lines for shared GPU Field Bus / `Bus Only` glyphs.
  wavyBus,
}

/// Rail waveform contour drawn along the bottom edge of a signal-driven parameter tile.
enum WavyRailKind {
  /// Smooth sinusoidal curve (`wave`, `field`, `audio`).
  wave,

  /// Crisp angular zigzag (`solved` / `ref` telemetry).
  zigzag,

  /// Rounded pulse humps (`beat`).
  pulse,

  /// Stepped square-wave contour (discrete `@` tag cycler).
  step,
}

/// Builds a closed vector [Path] morphed from a circle (`morph = 0`) into [shape] (`morph = 1`).
Path buildPathMorph(
  Rect bounds, {
  required PathMorphShape shape,
  double morph = 1.0,
  double phase = 0.0,
}) {
  final t = morph.clamp(0.0, 1.0);
  final cx = bounds.center.dx;
  final cy = bounds.center.dy;
  final rx = bounds.width * 0.5;
  final ry = bounds.height * 0.5;
  final r = math.min(rx, ry);
  final path = Path();
  if (r <= 0.0) return path;

  switch (shape) {
    case PathMorphShape.circle:
      path.addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r));
      return path;

    case PathMorphShape.bloatFlower:
      // 4-lobe Pucker & Bloat polar harmonic: crisp, cute, readable down to 8px.
      const lobes = 4;
      const samples = 48;
      final amp = 0.24 * t;
      final baseR = r / (1.0 + amp);
      for (var i = 0; i <= samples; i++) {
        final a = (i / samples) * math.pi * 2.0;
        final rad = baseR * (1.0 + amp * math.cos(lobes * a + phase));
        final x = cx + math.cos(a) * rad;
        final y = cy + math.sin(a) * rad;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      path.close();
      return path;

    case PathMorphShape.scallopCookie:
      // 8-lobe scalloped seal (gentler amplitude so tiny badges stay clean).
      const lobes = 8;
      const samples = 64;
      final amp = 0.14 * t;
      final baseR = r / (1.0 + amp);
      for (var i = 0; i <= samples; i++) {
        final a = (i / samples) * math.pi * 2.0;
        final rad = baseR * (1.0 + amp * math.cos(lobes * a + phase));
        final x = cx + math.cos(a) * rad;
        final y = cy + math.sin(a) * rad;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      path.close();
      return path;

    case PathMorphShape.squircle:
      // Continuous Lamé superellipse morphing circle (n=2) -> crisp squircle (n=4.2).
      const samples = 48;
      final n = 2.0 + 2.2 * t;
      final inv = 2.0 / n;
      for (var i = 0; i <= samples; i++) {
        final a = (i / samples) * math.pi * 2.0;
        final ca = math.cos(a);
        final sa = math.sin(a);
        final x = cx + ca.sign * math.pow(ca.abs(), inv) * rx;
        final y = cy + sa.sign * math.pow(sa.abs(), inv) * ry;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      path.close();
      return path;

    case PathMorphShape.wavyBus:
      // Outer circle fallback when used as a closed path; `PathMorphBadge` strokes double waves.
      path.addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r));
      return path;
  }
}

/// Tiny animated vector badge that stays a quiet dot at rest and morphs into a
/// Pucker & Bloat flower, scalloped seal, or wavy Field Bus glyph when active.
class PathMorphBadge extends StatelessWidget {
  const PathMorphBadge({
    super.key,
    required this.shape,
    required this.color,
    this.size = 10,
    this.active = true,
    this.hollow = false,
    this.phase = 0.0,
    this.duration = Motion.spatialFastDur,
  });

  final PathMorphShape shape;
  final Color color;
  final double size;
  final bool active;
  final bool hollow;
  final double phase;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final dim = Shape.z(size);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: active ? 1.0 : 0.0),
      duration: duration,
      curve: Motion.spatialCurve,
      builder: (_, morph, _) => SizedBox.square(
        dimension: dim,
        child: CustomPaint(
          painter: _PathMorphBadgePainter(
            shape: shape,
            color: color,
            morph: morph,
            hollow: hollow,
            phase: phase,
          ),
        ),
      ),
    );
  }
}

class _PathMorphBadgePainter extends CustomPainter {
  const _PathMorphBadgePainter({
    required this.shape,
    required this.color,
    required this.morph,
    required this.hollow,
    required this.phase,
  });

  final PathMorphShape shape;
  final Color color;
  final double morph;
  final bool hollow;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    if (shape == PathMorphShape.wavyBus) {
      final stroke = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.2, size.shortestSide * 0.13)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final amp = size.height * 0.14 * morph.clamp(0.15, 1.0);
      for (final row in const [0.34, 0.68]) {
        final y0 = size.height * row;
        final p = Path();
        const steps = 16;
        for (var i = 0; i <= steps; i++) {
          final u = i / steps;
          final x = size.width * (0.08 + 0.84 * u);
          final y = y0 + math.sin(u * math.pi * 2.0 + phase + row * 2.0) * amp;
          if (i == 0) {
            p.moveTo(x, y);
          } else {
            p.lineTo(x, y);
          }
        }
        canvas.drawPath(p, stroke);
      }
      return;
    }

    final inset = hollow ? 1.0 : 0.4;
    final p = buildPathMorph(
      rect.deflate(inset),
      shape: shape,
      morph: morph,
      phase: phase,
    );
    final paint = Paint()..color = color;
    if (hollow) {
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.15, size.shortestSide * 0.12)
        ..strokeJoin = StrokeJoin.round;
    }
    canvas.drawPath(p, paint);
  }

  @override
  bool shouldRepaint(_PathMorphBadgePainter o) =>
      o.shape != shape ||
      o.color != color ||
      (o.morph - morph).abs() > 1e-4 ||
      o.hollow != hollow ||
      (o.phase - phase).abs() > 1e-4;
}

/// Subtle 3px wavy/zigzag live signal rail drawn along the bottom of signal-driven tiles.
class WavySignalRail extends StatelessWidget {
  const WavySignalRail({
    super.key,
    required this.kind,
    required this.color,
    this.muted = false,
    this.phase = 0.0,
    this.height = 4.0,
  });

  final WavyRailKind kind;
  final Color color;
  final bool muted;
  final double phase;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: Shape.z(height),
      width: double.infinity,
      child: CustomPaint(
        painter: _WavySignalRailPainter(
          kind: kind,
          color: muted ? Grey.g44 : color,
          muted: muted,
          phase: phase,
        ),
      ),
    );
  }
}

class _WavySignalRailPainter extends CustomPainter {
  const _WavySignalRailPainter({
    required this.kind,
    required this.color,
    required this.muted,
    required this.phase,
  });

  final WavyRailKind kind;
  final Color color;
  final bool muted;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 4 || size.height <= 0) return;
    final cy = size.height * 0.5;
    final amp = muted ? 0.0 : math.max(0.9, size.height * 0.34);
    final p = Path();
    const padX = 2.0;
    final w = math.max(1.0, size.width - padX * 2);

    switch (kind) {
      case WavyRailKind.wave:
        final period = 12.0;
        final steps = math.max(16, (w / 1.5).round());
        for (var i = 0; i <= steps; i++) {
          final u = i / steps;
          final x = padX + u * w;
          final y = cy + math.sin((x / period) * math.pi * 2.0 + phase) * amp;
          if (i == 0) {
            p.moveTo(x, y);
          } else {
            p.lineTo(x, y);
          }
        }
      case WavyRailKind.zigzag:
        const period = 9.0;
        final steps = math.max(16, (w / 1.5).round());
        for (var i = 0; i <= steps; i++) {
          final x = padX + (i / steps) * w;
          final u = ((x / period) + phase / (math.pi * 2.0)) % 1.0;
          final tri = 1.0 - 4.0 * (u - 0.5).abs();
          final y = cy - tri * amp;
          if (i == 0) {
            p.moveTo(x, y);
          } else {
            p.lineTo(x, y);
          }
        }
      case WavyRailKind.pulse:
        // Beat-envelope contour: sharp fast attack + smooth decay to flat baseline.
        const period = 18.0;
        final steps = math.max(24, (w / 1.25).round());
        final baseY = cy + amp * 0.85;
        final peakH = amp * 1.95;
        for (var i = 0; i <= steps; i++) {
          final x = padX + (i / steps) * w;
          final u = ((x / period) + phase / (math.pi * 2.0)) % 1.0;
          final env = u < 0.14 ? (u / 0.14) : math.exp(-(u - 0.14) * 5.2);
          final y = baseY - env * peakH;
          if (i == 0) {
            p.moveTo(x, y);
          } else {
            p.lineTo(x, y);
          }
        }
      case WavyRailKind.step:
        const period = 18.0;
        final steps = math.max(24, (w / 1.5).round());
        var prevHi = false;
        for (var i = 0; i <= steps; i++) {
          final x = padX + (i / steps) * w;
          final u = ((x / period) + phase / (math.pi * 2.0)) % 1.0;
          final hi = u < 0.5;
          final y = cy + (hi ? -amp : amp);
          if (i == 0) {
            p.moveTo(x, y);
          } else {
            if (hi != prevHi) p.lineTo(x, cy + (prevHi ? -amp : amp));
            p.lineTo(x, y);
          }
          prevHi = hi;
        }
    }

    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = muted ? 1.0 : 1.35
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(p, stroke);
  }

  @override
  bool shouldRepaint(_WavySignalRailPainter o) =>
      o.kind != kind ||
      o.color != color ||
      o.muted != muted ||
      (o.phase - phase).abs() > 1e-4;
}

/// 1-stroke tactile vector icons for signal sources, waveforms, motion metrics,
/// audio bands, and routing modes. Drawn in a 20x13 (glyphOnly) or 15x13 box.
abstract final class SignalGlyphs {
  // --- Signal Sources (20x13) ---

  /// Beat source: rhythmic 4-lobe pulse flower.
  static void sourceBeat(Canvas c, Paint p) {
    final path = buildPathMorph(
      const Rect.fromLTWH(5, 1.5, 10, 10),
      shape: PathMorphShape.bloatFlower,
    );
    c.drawPath(path, p);
    c.drawCircle(const Offset(10, 6.5), 1.3, Paint()..color = p.color);
  }

  /// Layer motion source: bouncing arc with motion dot.
  static void sourceSolved(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(2, 10.5)
      ..quadraticBezierTo(6.5, 1.5, 11.5, 9.5)
      ..quadraticBezierTo(14.5, 4.5, 17, 7.5);
    c.drawPath(path, p);
    c.drawCircle(const Offset(17.2, 6.2), 1.8, Paint()..color = p.color);
  }

  /// Wave LFO source: smooth single sine cycle.
  static void sourceWave(Canvas c, Paint p) => waveSin(c, p);

  /// Audio source: 4 balanced EQ bars.
  static void sourceAudio(Canvas c, Paint p) {
    const heights = [4.0, 9.5, 6.5, 8.0];
    for (var i = 0; i < heights.length; i++) {
      final x = 4.0 + i * 4.0;
      c.drawLine(Offset(x, 11.0), Offset(x, 11.0 - heights[i]), p);
    }
  }

  /// Field Bus source: double wavy lines.
  static void sourceField(Canvas c, Paint p) {
    for (final y0 in const [4.2, 8.8]) {
      final path = Path();
      for (var i = 0; i <= 14; i++) {
        final u = i / 14;
        final x = 2.5 + u * 15.0;
        final y = y0 + math.sin(u * math.pi * 2.0) * 1.6;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      c.drawPath(path, p);
    }
  }

  // --- Beat Envelope Shapes (20x13) ---

  /// Pulse: sharp attack + exponential decay humps.
  static void beatPulse(Canvas c, Paint p) {
    final path = Path()..moveTo(1.5, 10.5);
    for (final x0 in const [1.5, 10.5]) {
      path
        ..lineTo(x0 + 1.5, 2.5)
        ..quadraticBezierTo(x0 + 3.5, 9.8, x0 + 8.0, 10.5);
    }
    c.drawPath(path, p);
  }

  /// Toggle: crisp 50% square wave flip.
  static void beatToggle(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(1.5, 10.5)
      ..lineTo(4.5, 10.5)
      ..lineTo(4.5, 2.5)
      ..lineTo(11.5, 2.5)
      ..lineTo(11.5, 10.5)
      ..lineTo(18.5, 10.5);
    c.drawPath(path, p);
  }

  /// Trigger: narrow rhythmic needle spikes.
  static void beatTrigger(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(1.5, 10.5)
      ..lineTo(4.5, 10.5)
      ..lineTo(5.5, 2.0)
      ..lineTo(6.5, 10.5)
      ..lineTo(12.5, 10.5)
      ..lineTo(13.5, 2.0)
      ..lineTo(14.5, 10.5)
      ..lineTo(18.5, 10.5);
    c.drawPath(path, p);
  }

  /// Step: ascending quantized staircase.
  static void beatStep(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(1.5, 10.5)
      ..lineTo(6.0, 10.5)
      ..lineTo(6.0, 6.5)
      ..lineTo(12.0, 6.5)
      ..lineTo(12.0, 2.5)
      ..lineTo(18.5, 2.5);
    c.drawPath(path, p);
  }

  /// Hash: deterministic stepped random bars.
  static void beatHash(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(1.5, 8.5)
      ..lineTo(4.8, 8.5)
      ..lineTo(4.8, 2.5)
      ..lineTo(8.6, 2.5)
      ..lineTo(8.6, 10.5)
      ..lineTo(12.6, 10.5)
      ..lineTo(12.6, 4.5)
      ..lineTo(15.8, 4.5)
      ..lineTo(15.8, 7.5)
      ..lineTo(18.5, 7.5);
    c.drawPath(path, p);
  }

  // --- Wave Shapes (20x13) ---

  /// Smooth sine wave.
  static void waveSin(Canvas c, Paint p) {
    final path = Path();
    for (var i = 0; i <= 20; i++) {
      final u = i / 20;
      final x = 1.5 + u * 17.0;
      final y = 6.5 - math.sin(u * math.pi * 2.0) * 4.2;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    c.drawPath(path, p);
  }

  /// Crisp triangle / zigzag wave.
  static void waveTri(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(1.5, 6.5)
      ..lineTo(5.8, 2.2)
      ..lineTo(14.2, 10.8)
      ..lineTo(18.5, 6.5);
    c.drawPath(path, p);
  }

  /// Sawtooth ramp wave.
  static void waveSaw(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(1.5, 10.5)
      ..lineTo(9.5, 2.5)
      ..lineTo(9.5, 10.5)
      ..lineTo(17.5, 2.5)
      ..lineTo(17.5, 10.5);
    c.drawPath(path, p);
  }

  /// Irregular noise contour.
  static void waveNoise(Canvas c, Paint p) {
    final path = Path()
      ..moveTo(1.5, 7.5)
      ..lineTo(4.2, 3.0)
      ..lineTo(6.8, 9.5)
      ..lineTo(9.8, 4.0)
      ..lineTo(12.2, 10.5)
      ..lineTo(15.4, 2.5)
      ..lineTo(18.5, 6.5);
    c.drawPath(path, p);
  }

  // --- Solved Motion Metrics (20x13) ---

  /// Speed: 3 trailing motion streaks + moving circle.
  static void metricSpeed(Canvas c, Paint p) {
    c.drawLine(const Offset(2.0, 4.0), const Offset(8.5, 4.0), p);
    c.drawLine(const Offset(3.5, 6.5), const Offset(8.5, 6.5), p);
    c.drawLine(const Offset(2.0, 9.0), const Offset(8.5, 9.0), p);
    c.drawCircle(const Offset(14.2, 6.5), 3.3, p);
  }

  /// Accel: expanding motion spacing dots `· ·  ·   ○` (unmistakable acceleration).
  static void metricAccel(Canvas c, Paint p) {
    final fill = Paint()..color = p.color;
    c.drawCircle(const Offset(2.2, 6.5), 0.9, fill);
    c.drawCircle(const Offset(5.2, 6.5), 1.15, fill);
    c.drawCircle(const Offset(9.4, 6.5), 1.5, fill);
    c.drawCircle(const Offset(15.5, 6.5), 2.8, p);
  }

  /// Impact: moving circle colliding with a vertical wall + 2 crisp diagonal impact sparks.
  static void metricImpact(Canvas c, Paint p) {
    c.drawLine(const Offset(16.2, 2.0), const Offset(16.2, 11.0), p);
    c.drawCircle(const Offset(6.2, 6.5), 2.8, p);
    c.drawLine(const Offset(11.4, 3.6), const Offset(13.8, 5.2), p);
    c.drawLine(const Offset(11.4, 9.4), const Offset(13.8, 7.8), p);
  }

  /// World X: horizontal double-headed arrow.
  static void metricWorldX(Canvas c, Paint p) {
    c.drawLine(const Offset(3.0, 6.5), const Offset(17.0, 6.5), p);
    c.drawPath(
      Path()
        ..moveTo(5.8, 3.7)
        ..lineTo(3.0, 6.5)
        ..lineTo(5.8, 9.3),
      p,
    );
    c.drawPath(
      Path()
        ..moveTo(14.2, 3.7)
        ..lineTo(17.0, 6.5)
        ..lineTo(14.2, 9.3),
      p,
    );
  }

  /// World Y: vertical double-headed arrow.
  static void metricWorldY(Canvas c, Paint p) {
    c.drawLine(const Offset(10.0, 1.8), const Offset(10.0, 11.2), p);
    c.drawPath(
      Path()
        ..moveTo(7.2, 4.4)
        ..lineTo(10.0, 1.8)
        ..lineTo(12.8, 4.4),
      p,
    );
    c.drawPath(
      Path()
        ..moveTo(7.2, 8.6)
        ..lineTo(10.0, 11.2)
        ..lineTo(12.8, 8.6),
      p,
    );
  }

  /// Box W: bounding brackets with horizontal measure.
  static void metricBoxW(Canvas c, Paint p) {
    c.drawLine(const Offset(3.5, 2.2), const Offset(3.5, 10.8), p);
    c.drawLine(const Offset(16.5, 2.2), const Offset(16.5, 10.8), p);
    c.drawLine(const Offset(6.0, 6.5), const Offset(14.0, 6.5), p);
    c.drawLine(const Offset(7.8, 4.7), const Offset(6.0, 6.5), p);
    c.drawLine(const Offset(7.8, 8.3), const Offset(6.0, 6.5), p);
    c.drawLine(const Offset(12.2, 4.7), const Offset(14.0, 6.5), p);
    c.drawLine(const Offset(12.2, 8.3), const Offset(14.0, 6.5), p);
  }

  // --- Audio Bands (20x13) ---

  static void _audioEq(Canvas c, Paint p, List<double> hs, Set<int> lit) {
    final dim = Paint()
      ..color = p.color.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = p.strokeWidth
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < hs.length; i++) {
      final x = 3.5 + i * 3.25;
      c.drawLine(
        Offset(x, 11.0),
        Offset(x, 11.0 - hs[i]),
        lit.contains(i) ? p : dim,
      );
    }
  }

  static void audioLevel(Canvas c, Paint p) =>
      _audioEq(c, p, const [6, 9, 8, 9, 6], const {0, 1, 2, 3, 4});

  static void audioBass(Canvas c, Paint p) =>
      _audioEq(c, p, const [9.5, 8.5, 4, 3, 2.5], const {0, 1});

  static void audioMid(Canvas c, Paint p) =>
      _audioEq(c, p, const [3.5, 6.5, 9.5, 6.5, 3.5], const {1, 2, 3});

  static void audioHigh(Canvas c, Paint p) =>
      _audioEq(c, p, const [2.5, 3, 4.5, 8.5, 9.5], const {3, 4});

  static void audioOnset(Canvas c, Paint p) => beatTrigger(c, p);

  // --- Routing & Mask Mode Diagrams (15x13) ---

  /// Stage + Bus: framed stage card with bottom wave.
  static void stageAndBus(Canvas c, Paint p) {
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2.0, 1.5, 11.0, 6.2),
        const Radius.circular(1.8),
      ),
      p,
    );
    final wave = Path()
      ..moveTo(2.0, 10.6)
      ..quadraticBezierTo(4.8, 8.8, 7.5, 10.6)
      ..quadraticBezierTo(10.2, 12.2, 13.0, 10.6);
    c.drawPath(wave, p);
  }

  /// Bus Only: pure double wave (stage omitted).
  static void busOnly(Canvas c, Paint p) {
    for (final y0 in const [4.2, 8.8]) {
      final path = Path()
        ..moveTo(1.8, y0)
        ..quadraticBezierTo(4.6, y0 - 2.0, 7.5, y0)
        ..quadraticBezierTo(10.4, y0 + 2.0, 13.2, y0);
      c.drawPath(path, p);
    }
  }

  /// Clip Result: crisp rounded mask frame cropping a contrasting circle.
  static void clipResult(Canvas c, Paint p) {
    final frame = RRect.fromRectAndRadius(
      const Rect.fromLTWH(1.5, 1.8, 9.2, 9.4),
      const Radius.circular(2.0),
    );
    c.drawRRect(frame, p);
    c.save();
    c.clipRRect(frame);
    c.drawCircle(const Offset(9.2, 6.5), 4.0, Paint()..color = p.color);
    c.restore();
    c.drawCircle(
      const Offset(9.2, 6.5),
      4.0,
      Paint()
        ..color = p.color.withValues(alpha: 0.42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
  }

  /// Vary Strength: progressive ascending strength ramp (`▁▃▅█`).
  static void varyStrength(Canvas c, Paint p) {
    const hs = [2.6, 5.0, 7.6, 10.0];
    const alphas = [0.35, 0.58, 0.8, 1.0];
    for (var i = 0; i < 4; i++) {
      final x = 2.0 + i * 3.1;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, 11.2 - hs[i], 2.1, hs[i]),
          const Radius.circular(0.8),
        ),
        Paint()..color = p.color.withValues(alpha: alphas[i]),
      );
    }
  }

  // --- Math Combine Operators (20x13, 1-stroke vector so Greeking keeps meaning) ---

  static void opAdd(Canvas c, Paint p) {
    c.drawLine(const Offset(6.5, 6.5), const Offset(13.5, 6.5), p);
    c.drawLine(const Offset(10.0, 3.0), const Offset(10.0, 10.0), p);
  }

  static void opMul(Canvas c, Paint p) {
    c.drawLine(const Offset(7.0, 3.5), const Offset(13.0, 9.5), p);
    c.drawLine(const Offset(13.0, 3.5), const Offset(7.0, 9.5), p);
  }

  static void opSet(Canvas c, Paint p) {
    c.drawLine(const Offset(6.5, 4.8), const Offset(13.5, 4.8), p);
    c.drawLine(const Offset(6.5, 8.2), const Offset(13.5, 8.2), p);
  }

  // --- Temporal & Field Bus Icons (15x13) ---

  static void tempOff(Canvas c, Paint p) {
    c.drawCircle(const Offset(7.5, 6.5), 4.2, p);
    c.drawLine(const Offset(4.6, 9.4), const Offset(10.4, 3.6), p);
  }

  static void tempFeedback(Canvas c, Paint p) {
    c.drawCircle(const Offset(7.5, 6.5), 4.5, p);
    c.drawCircle(const Offset(7.5, 6.5), 2.1, p);
  }

  static void tempSlitscan(Canvas c, Paint p) {
    c.drawLine(const Offset(3.5, 2.2), const Offset(3.5, 10.8), p);
    c.drawLine(const Offset(7.5, 2.2), const Offset(7.5, 10.8), p);
    c.drawLine(const Offset(11.5, 2.2), const Offset(11.5, 10.8), p);
  }

  static void tempDatamosh(Canvas c, Paint p) {
    c.drawRect(const Rect.fromLTWH(2.2, 2.2, 5.0, 4.2), p);
    c.drawRect(const Rect.fromLTWH(6.8, 6.4, 6.0, 4.2), p);
  }

  static void seekReset(Canvas c, Paint p) {
    const rect = Rect.fromLTWH(3.0, 2.0, 9.0, 9.0);
    c.drawArc(rect, -math.pi * 0.72, math.pi * 1.5, false, p);
    c.drawPath(
      Path()
        ..moveTo(3.2, 4.8)
        ..lineTo(3.4, 2.2)
        ..lineTo(6.0, 2.5),
      p,
    );
  }

  static void seekKeep(Canvas c, Paint p) {
    c.drawLine(const Offset(2.5, 6.5), const Offset(10.0, 6.5), p);
    c.drawPath(
      Path()
        ..moveTo(7.4, 4.0)
        ..lineTo(10.0, 6.5)
        ..lineTo(7.4, 9.0),
      p,
    );
    c.drawLine(const Offset(12.2, 2.5), const Offset(12.2, 10.5), p);
  }

  static void blendAdd(Canvas c, Paint p) {
    c.drawLine(const Offset(4.5, 6.5), const Offset(10.5, 6.5), p);
    c.drawLine(const Offset(7.5, 3.5), const Offset(7.5, 9.5), p);
  }

  static void blendMax(Canvas c, Paint p) {
    c.drawPath(
      Path()
        ..moveTo(3.2, 9.5)
        ..lineTo(7.5, 3.2)
        ..lineTo(11.8, 9.5),
      p,
    );
  }

  static void blendReplace(Canvas c, Paint p) {
    c.drawRect(const Rect.fromLTWH(2.5, 2.5, 6.0, 6.0), p);
    c.drawRect(
      const Rect.fromLTWH(6.5, 4.5, 6.0, 6.0),
      Paint()..color = p.color,
    );
  }

  static void blendAlpha(Canvas c, Paint p) {
    c.drawCircle(const Offset(5.8, 6.5), 3.6, p);
    c.drawCircle(
      const Offset(9.2, 6.5),
      3.6,
      Paint()
        ..color = p.color.withValues(alpha: 0.45)
        ..style = PaintingStyle.fill,
    );
  }

  // --- Utility Action Glyphs (14x14) ---

  /// Unplug / disconnect: unmistakably separated plug + open gap + diagonal break.
  static void unplug(Canvas c, Size s, Color color) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final w = s.width, h = s.height;
    // Left wire + flat plug head
    c.drawLine(Offset(w * 0.08, h * 0.5), Offset(w * 0.30, h * 0.5), p);
    c.drawLine(Offset(w * 0.30, h * 0.25), Offset(w * 0.30, h * 0.75), p);
    // Right socket + wire separated by a wide clear center gap
    c.drawLine(Offset(w * 0.70, h * 0.25), Offset(w * 0.70, h * 0.75), p);
    c.drawLine(Offset(w * 0.70, h * 0.5), Offset(w * 0.92, h * 0.5), p);
    // Bold diagonal break across the wide center gap
    c.drawLine(Offset(w * 0.42, h * 0.78), Offset(w * 0.58, h * 0.22), p);
  }

  /// Crisp 1-stroke vector close cross (`×`) so Greeking keeps close affordance clear.
  static void closeCross(Canvas c, Size s, Color color) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    final inset = s.shortestSide * 0.24;
    c.drawLine(
      Offset(inset, inset),
      Offset(s.width - inset, s.height - inset),
      p,
    );
    c.drawLine(
      Offset(s.width - inset, inset),
      Offset(inset, s.height - inset),
      p,
    );
  }

  /// Circular counter-clockwise reset arrow.
  static void resetArc(Canvas c, Size s, Color color) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final rect = (Offset.zero & s).deflate(2.0);
    c.drawArc(rect, -math.pi * 0.75, math.pi * 1.55, false, p);
    c.drawPath(
      Path()
        ..moveTo(rect.left + 0.5, rect.top + 3.2)
        ..lineTo(rect.left + 0.6, rect.top + 0.3)
        ..lineTo(rect.left + 3.4, rect.top + 0.7),
      p,
    );
  }

  /// Circular loop glyph for discrete option cycling.
  static void cycleLoop(Canvas c, Size s, Color color) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final rect = (Offset.zero & s).deflate(2.0);
    c.drawArc(rect, -math.pi * 0.85, math.pi * 0.75, false, p);
    c.drawArc(rect, math.pi * 0.15, math.pi * 0.75, false, p);
    c.drawPath(
      Path()
        ..moveTo(rect.right - 2.6, rect.top + 1.0)
        ..lineTo(rect.right - 0.2, rect.top + 2.2)
        ..lineTo(rect.right - 1.6, rect.top + 4.4),
      p,
    );
    c.drawPath(
      Path()
        ..moveTo(rect.left + 2.6, rect.bottom - 1.0)
        ..lineTo(rect.left + 0.2, rect.bottom - 2.2)
        ..lineTo(rect.left + 1.6, rect.bottom - 4.4),
      p,
    );
  }

  /// Draws a miniature geometric shape for discrete `@` choice tokens (circle, star, hexagon, diamond...).
  static void drawDiscreteTag(
    Canvas c,
    Size s,
    String tag,
    Color color, {
    bool filled = false,
  }) {
    final t = tag.toLowerCase();
    final rect = (Offset.zero & s).deflate(1.6);
    final cx = rect.center.dx, cy = rect.center.dy;
    final r = rect.shortestSide * 0.5;
    final paint = Paint()
      ..color = color
      ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeJoin = StrokeJoin.round;

    if (t.contains('circle') || t.contains('round') || t.contains('dot')) {
      c.drawCircle(Offset(cx, cy), r, paint);
      return;
    }
    if (t.contains('star')) {
      final path = Path();
      for (var i = 0; i < 10; i++) {
        final a = -math.pi * 0.5 + i * math.pi / 5.0;
        final rad = i.isEven ? r : r * 0.46;
        final x = cx + math.cos(a) * rad;
        final y = cy + math.sin(a) * rad;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      path.close();
      c.drawPath(path, paint);
      return;
    }
    if (t.contains('hex')) {
      final path = Path();
      for (var i = 0; i < 6; i++) {
        final a = i * math.pi / 3.0;
        final x = cx + math.cos(a) * r;
        final y = cy + math.sin(a) * r;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      path.close();
      c.drawPath(path, paint);
      return;
    }
    if (t.contains('diamond')) {
      final path = Path()
        ..moveTo(cx, cy - r)
        ..lineTo(cx + r * 0.85, cy)
        ..lineTo(cx, cy + r)
        ..lineTo(cx - r * 0.85, cy)
        ..close();
      c.drawPath(path, paint);
      return;
    }
    if (t.contains('tri')) {
      final path = Path()
        ..moveTo(cx, cy - r)
        ..lineTo(cx + r, cy + r * 0.8)
        ..lineTo(cx - r, cy + r * 0.8)
        ..close();
      c.drawPath(path, paint);
      return;
    }
    if (t.contains('square') || t.contains('rect') || t.contains('box')) {
      c.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(1.5)),
        paint,
      );
      return;
    }
    c.drawPath(buildPathMorph(rect, shape: PathMorphShape.squircle), paint);
  }

  /// Object-to-object morph mode glyphs (15x13).
  static void morphPath(Canvas c, Paint p) {
    // Circle morphing into star across a short continuous curve.
    c.drawCircle(const Offset(3.2, 6.5), 2.3, p);
    c.drawLine(const Offset(6.2, 6.5), const Offset(8.0, 6.5), p);
    c.save();
    c.translate(7.6, 2.5);
    drawDiscreteTag(c, const Size(8, 8), 'star', p.color);
    c.restore();
  }

  static void morphHero(Canvas c, Paint p) {
    // Small frame flying along an arc to a larger frame (Container Transform / Magic Move).
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(1.5, 6.8, 3.8, 3.8),
        const Radius.circular(1.0),
      ),
      p,
    );
    c.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(8.5, 2.2, 5.2, 5.2),
        const Radius.circular(1.4),
      ),
      p,
    );
    c.drawPath(
      Path()
        ..moveTo(3.4, 6.0)
        ..quadraticBezierTo(5.0, 2.0, 8.2, 3.8),
      p,
    );
  }

  static void morphShader(Canvas c, Paint p) {
    // Dual cross-dissolving wave curtain.
    for (final y0 in const [4.2, 8.8]) {
      final path = Path()
        ..moveTo(1.8, y0)
        ..quadraticBezierTo(4.6, y0 - 2.1, 7.5, y0)
        ..quadraticBezierTo(10.4, y0 + 2.1, 13.2, y0);
      c.drawPath(path, p);
    }
  }

  /// Samples a discrete shape token onto [n] uniform arc-length points aligned
  /// at 12 o'clock (`-pi/2`) so any two shapes morph cleanly without twisting.
  static List<Offset> sampleDiscreteContour(Size s, String tag, {int n = 60}) {
    final t = tag.toLowerCase();
    final rect = (Offset.zero & s).deflate(1.6);
    final cx = rect.center.dx, cy = rect.center.dy;
    final r = rect.shortestSide * 0.5;

    List<Offset> polygonVertices() {
      if (t.contains('star')) {
        return [
          for (var i = 0; i < 10; i++)
            Offset(
              cx +
                  math.cos(-math.pi * 0.5 + i * math.pi / 5.0) *
                      (i.isEven ? r : r * 0.46),
              cy +
                  math.sin(-math.pi * 0.5 + i * math.pi / 5.0) *
                      (i.isEven ? r : r * 0.46),
            ),
        ];
      }
      if (t.contains('hex')) {
        return [
          for (var i = 0; i < 6; i++)
            Offset(
              cx + math.cos(-math.pi * 0.5 + i * math.pi / 3.0) * r,
              cy + math.sin(-math.pi * 0.5 + i * math.pi / 3.0) * r,
            ),
        ];
      }
      if (t.contains('diamond')) {
        return [
          Offset(cx, cy - r),
          Offset(cx + r * 0.85, cy),
          Offset(cx, cy + r),
          Offset(cx - r * 0.85, cy),
        ];
      }
      if (t.contains('tri')) {
        return [
          Offset(cx, cy - r),
          Offset(cx + r, cy + r * 0.82),
          Offset(cx - r, cy + r * 0.82),
        ];
      }
      if (t.contains('square') || t.contains('rect') || t.contains('box')) {
        return [
          Offset(cx, cy - r),
          Offset(cx + r, cy - r),
          Offset(cx + r, cy + r),
          Offset(cx - r, cy + r),
          Offset(cx - r, cy - r),
        ];
      }
      return const [];
    }

    final verts = polygonVertices();
    if (verts.isEmpty) {
      return [
        for (var i = 0; i < n; i++)
          Offset(
            cx + math.cos(-math.pi * 0.5 + (i / n) * math.pi * 2.0) * r,
            cy + math.sin(-math.pi * 0.5 + (i / n) * math.pi * 2.0) * r,
          ),
      ];
    }

    final segLens = <double>[];
    var total = 0.0;
    for (var i = 0; i < verts.length; i++) {
      final d = (verts[(i + 1) % verts.length] - verts[i]).distance;
      segLens.add(d);
      total += d;
    }
    if (total <= 1e-6) return List.filled(n, Offset(cx, cy));
    final pts = <Offset>[];
    for (var i = 0; i < n; i++) {
      var target = (i / n) * total;
      var seg = 0;
      while (seg < verts.length - 1 && target > segLens[seg]) {
        target -= segLens[seg];
        seg++;
      }
      final a = verts[seg];
      final b = verts[(seg + 1) % verts.length];
      final u = segLens[seg] > 1e-6
          ? (target / segLens[seg]).clamp(0.0, 1.0)
          : 0.0;
      pts.add(Offset.lerp(a, b, u)!);
    }
    return pts;
  }

  /// Draws the continuous morphed contour at fractional [value] across [tags].
  static void drawMorphedDiscrete(
    Canvas c,
    Size s,
    List<String> tags,
    double value,
    Color color, {
    bool filled = false,
  }) {
    if (tags.isEmpty) return;
    final clamped = value.clamp(0.0, (tags.length - 1).toDouble());
    final i0 = clamped.floor().clamp(0, tags.length - 1);
    final i1 = clamped.ceil().clamp(0, tags.length - 1);
    final frac = clamped - i0;
    final p0 = sampleDiscreteContour(s, tags[i0]);
    final p1 = i0 == i1 ? p0 : sampleDiscreteContour(s, tags[i1]);
    final path = Path();
    for (var i = 0; i < p0.length; i++) {
      final pt = Offset.lerp(p0[i], p1[i], frac)!;
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    path.close();
    final paint = Paint()
      ..color = color
      ..style = filled ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeWidth = 1.35
      ..strokeJoin = StrokeJoin.round;
    c.drawPath(path, paint);
  }
}

/// Live vector contour showing the continuous morphed shape at fractional [value].
class MorphedShapeBadge extends StatelessWidget {
  const MorphedShapeBadge({
    super.key,
    required this.tags,
    required this.value,
    required this.color,
    this.size = 16,
    this.filled = false,
  });

  final List<String> tags;
  final double value;
  final Color color;
  final double size;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: Shape.z(size),
      child: CustomPaint(
        painter: _MorphedShapePainter(
          tags: tags,
          value: value,
          color: color,
          filled: filled,
        ),
      ),
    );
  }
}

class _MorphedShapePainter extends CustomPainter {
  const _MorphedShapePainter({
    required this.tags,
    required this.value,
    required this.color,
    required this.filled,
  });

  final List<String> tags;
  final double value;
  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) => SignalGlyphs.drawMorphedDiscrete(
    canvas,
    size,
    tags,
    value,
    color,
    filled: filled,
  );

  @override
  bool shouldRepaint(_MorphedShapePainter o) =>
      o.tags != tags ||
      (o.value - value).abs() > 1e-4 ||
      o.color != color ||
      o.filled != filled;
}

/// Miniature OP-1-style live oscilloscope strip drawn at the top of SignalPopoverCard.
/// Shows the real active contour + riding PathMorphBadge playhead without text clutter.
class SignalScopeStrip extends StatelessWidget {
  const SignalScopeStrip({
    super.key,
    required this.mode,
    this.variant = 'pulse',
    this.muted = false,
    this.discrete = false,
    this.readout,
    this.playhead = 0.62,
  });

  /// 'beat', 'solved', 'wave', 'audio', or 'field'.
  final String mode;
  final String variant;
  final bool muted;
  final bool discrete;
  final String? readout;
  final double playhead;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: Shape.z(38),
      decoration: BoxDecoration(
        color: Grey.light ? Grey.g15 : WindowTokens.well,
        borderRadius: Shape.round(6),
        border: Border.all(
          color: WindowTokens.hairline,
          width: 0.5,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _SignalScopePainter(
              mode: mode,
              variant: variant,
              muted: muted,
              discrete: discrete,
              playhead: playhead,
              gridColor: Grey.g26,
              ink: muted ? Grey.g56 : Accent.ink,
            ),
          ),
          if (readout != null && readout!.isNotEmpty)
            Positioned(
              top: Shape.s(3),
              right: Shape.s(4),
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(4.5),
                  vertical: Shape.s(1.5),
                ),
                decoration: BoxDecoration(
                  color: WindowTokens.card,
                  borderRadius: Shape.round(3.5),
                  border: Border.all(
                    color: WindowTokens.hairline,
                    width: 0.5,
                    strokeAlign: BorderSide.strokeAlignInside,
                  ),
                ),
                child: Text(
                  readout!,
                  style: TextStyles.micro(muted ? Grey.g56 : Grey.g91).copyWith(
                    fontSize: TextStyles.px(9),
                    fontWeight: FontWeight.w600,
                    height: 1.0,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SignalScopePainter extends CustomPainter {
  const _SignalScopePainter({
    required this.mode,
    required this.variant,
    required this.muted,
    required this.discrete,
    required this.playhead,
    required this.gridColor,
    required this.ink,
  });

  final String mode;
  final String variant;
  final bool muted;
  final bool discrete;
  final double playhead;
  final Color gridColor;
  final Color ink;

  double _sample(double u) {
    if (muted) return 0.5;
    switch (mode) {
      case 'beat':
        final cyc = (u * 3.0) % 1.0;
        switch (variant) {
          case 'toggle':
            return cyc < 0.5 ? 0.84 : 0.18;
          case 'trigger':
            return cyc < 0.08 ? 0.9 : 0.16;
          case 'step':
            const levels = [0.2, 0.52, 0.85, 0.36];
            return levels[(u * 4.0).floor().clamp(0, 3)];
          case 'hash':
            const vals = [0.72, 0.25, 0.88, 0.42, 0.65, 0.18];
            return vals[(u * 6.0).floor().clamp(0, 5)];
          default: // pulse
            return 0.16 +
                0.72 *
                    (cyc < 0.14 ? cyc / 0.14 : math.exp(-(cyc - 0.14) * 5.0));
        }
      case 'wave':
        final cyc = (u * 2.0) % 1.0;
        switch (variant) {
          case 'tri':
            return 0.16 + 0.68 * (1.0 - 2.0 * (cyc - 0.5).abs());
          case 'saw':
            return 0.16 + 0.68 * cyc;
          case 'noise':
            return 0.5 + 0.24 * math.sin(u * 17.0) + 0.14 * math.cos(u * 31.0);
          default:
            return 0.5 + 0.34 * math.sin(u * math.pi * 4.0);
        }
      case 'solved':
        // Expressive kinetic velocity / impact envelope with crisp zigzag peak.
        final p1 = math.exp(-math.pow((u - 0.28) * 7.0, 2));
        final p2 = math.exp(-math.pow((u - 0.66) * 5.5, 2));
        final zig = 0.06 * (1.0 - 4.0 * (((u * 8.0) % 1.0) - 0.5).abs());
        return (0.18 + 0.68 * math.max(p1 * 0.72, p2) + zig).clamp(0.14, 0.9);
      case 'field':
        return 0.5 + 0.28 * math.sin(u * math.pi * 4.0);
      default:
        return 0.5;
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final padX = 8.0;
    final padTop = 10.0;
    final padBot = 5.0;
    final w = math.max(1.0, size.width - padX * 2);
    final h = math.max(1.0, size.height - padTop - padBot);

    // Subtle 4-beat vertical ticks + center hairline.
    final grid = Paint()
      ..color = gridColor.withValues(alpha: 0.7)
      ..strokeWidth = 0.75;
    canvas.drawLine(
      Offset(padX, padTop + h * 0.5),
      Offset(padX + w, padTop + h * 0.5),
      grid,
    );
    for (var i = 1; i < 4; i++) {
      final gx = padX + w * (i / 4);
      canvas.drawLine(Offset(gx, padTop + 1), Offset(gx, padTop + h - 1), grid);
    }

    if (mode == 'audio') {
      // Miniature 12-bar spectrum highlighting the selected band.
      const bars = 12;
      const profile = [
        0.78,
        0.92,
        0.84,
        0.62,
        0.54,
        0.74,
        0.68,
        0.5,
        0.44,
        0.62,
        0.58,
        0.4,
      ];
      final bw = w / bars;
      for (var i = 0; i < bars; i++) {
        final active = switch (variant) {
          'bass' => i <= 3,
          'mid' => i >= 3 && i <= 7,
          'high' => i >= 8,
          'onset' => i == 2 || i == 7,
          _ => true,
        };
        final bh = (muted ? 0.14 : profile[i]) * h;
        final rect = RRect.fromRectAndRadius(
          Rect.fromLTWH(
            padX + i * bw + bw * 0.18,
            padTop + h - bh,
            bw * 0.64,
            bh,
          ),
          const Radius.circular(1.5),
        );
        canvas.drawRRect(rect, Paint()..color = active ? ink : gridColor);
      }
      return;
    }

    final stroke = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = muted ? 1.1 : 1.55
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    const steps = 64;
    for (var i = 0; i <= steps; i++) {
      final u = i / steps;
      final x = padX + u * w;
      final y = padTop + (1.0 - _sample(u)) * h;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, stroke);

    // Secondary companion wave for Field Bus.
    if (mode == 'field' && !muted) {
      final p2 = Path();
      for (var i = 0; i <= steps; i++) {
        final u = i / steps;
        final x = padX + u * w;
        final v = 0.5 + 0.24 * math.sin(u * math.pi * 4.0 + 1.4);
        final y = padTop + (1.0 - v) * h;
        if (i == 0) {
          p2.moveTo(x, y);
        } else {
          p2.lineTo(x, y);
        }
      }
      canvas.drawPath(
        p2,
        Paint()
          ..color = ink.withValues(alpha: 0.45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..strokeCap = StrokeCap.round,
      );
    }

    // Riding live PathMorph playhead marker on the curve.
    if (!muted) {
      final pu = playhead.clamp(0.05, 0.95);
      final px = padX + pu * w;
      final py = padTop + (1.0 - _sample(pu)) * h;
      final marker = buildPathMorph(
        Rect.fromCircle(center: Offset(px, py), radius: 3.6),
        shape: discrete
            ? PathMorphShape.scallopCookie
            : PathMorphShape.bloatFlower,
      );
      canvas.drawPath(marker, Paint()..color = ink);
    }
  }

  @override
  bool shouldRepaint(_SignalScopePainter o) =>
      o.mode != mode ||
      o.variant != variant ||
      o.muted != muted ||
      o.discrete != discrete ||
      o.playhead != playhead ||
      o.ink != ink;
}
