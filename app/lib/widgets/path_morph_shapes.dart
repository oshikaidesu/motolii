// Tactile vector path-morph primitives (Pucker & Bloat, Scallop, Wavy/Zigzag Rail) for active UI states.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';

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
