// Motion previews for the recipe tiles on the Create shelf.
// The engine creates each recipe on a project of its own, in another isolate so the window never waits (state/recipe_motions.dart).
// It reports where every layer and copy is at each time step, in 3D (motolii_path3). The tile draws those positions as points, seen a
// little from above and turning, and loops them. Nothing is cached on disk: the motion is recomputed whenever the shelf
// is shown.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PointMode;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:vector_math/vector_math_64.dart' show Matrix4, Vector3;

import 'package:motolii/workspace/state/extensions/tiles/recipe_motions.dart';

/// Ref-counted VSync-aligned 24 fps clock that stops completely when no animated recipe tile is visible.
abstract final class _MotionClock {
  static const _fps = 24;
  static const subStepsPerMoment = 3;
  static final tick = ValueNotifier<int>(0);
  static int _users = 0;
  static Ticker? _ticker;

  static void join() {
    if (_users++ == 0) {
      tick.value = 0;
      _ticker = Ticker((elapsed) {
        final step = (elapsed.inMicroseconds * _fps) ~/ 1000000;
        if (step != tick.value) tick.value = step;
      })..start();
    }
  }

  static void leave() {
    if (--_users <= 0) {
      _users = 0;
      _ticker?.stop();
      _ticker?.dispose();
      _ticker = null;
    }
  }
}

/// A recipe's motion drawn in its tile, looping by itself while mounted and awake.
class RecipeMotionView extends StatelessWidget {
  const RecipeMotionView(this.recipe, {super.key, this.fallback});

  /// The recipe whose motion is shown.
  final String recipe;

  /// Shown while the motion is being computed or when the recipe produces no points.
  final Widget? fallback;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: RecipeMotions.ready,
    builder: (context, _, _) {
      final motion = RecipeMotions.of(recipe);
      if (motion == null || motion.isEmpty) {
        return fallback ?? const SizedBox.shrink();
      }
      // A single path shape that does not move is drawn as its outline.
      if (motion case [final one]
          when one.outline.isNotEmpty && one.copies.length <= 1) {
        return _Outline(one);
      }
      // A single stationary non-path layer (e.g. a full-stage flash or sketch)
      // has no meaningful point-cloud motion; show the centered tile mark instead.
      if (motion case [final one]
          when one.outline.isEmpty &&
              one.copies.length <= 1 &&
              _isStaticPoint(one.copies)) {
        return fallback ?? const SizedBox.shrink();
      }
      return _LiveMotion(motion);
    },
  );
}

class _LiveMotion extends StatefulWidget {
  const _LiveMotion(this.motion);
  final RecipeMotion motion;
  @override
  State<_LiveMotion> createState() => _LiveMotionState();
}

class _LiveMotionState extends State<_LiveMotion> {
  bool _joined = false;

  void _sync(bool active) {
    if (active == _joined) return;
    _joined = active;
    if (active) {
      _MotionClock.join();
    } else {
      _MotionClock.leave();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(TickerMode.valuesOf(context).enabled);
  }

  @override
  void dispose() {
    _sync(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: _MotionClock.tick,
    builder: (context, k, _) => CustomPaint(
      painter: _MotionPainter(
        widget.motion,
        (k / _MotionClock.subStepsPerMoment) % recipeMoments,
        k,
      ),
    ),
  );
}

class _MotionPainter extends CustomPainter {
  _MotionPainter(this.motion, this.at, this.tick);
  final RecipeMotion motion;
  final double at;
  final int tick;

  @override
  void paint(Canvas canvas, Size s) {
    // View from slightly above, turning slowly, so depth reads as depth.
    final look = Matrix4.identity()
      ..rotateX(-0.35)
      ..rotateY(tick * (0.01 / _MotionClock.subStepsPerMoment));
    final points = <(Offset, double, int)>[];
    var lo = const Offset(double.infinity, double.infinity),
        hi = const Offset(-double.infinity, -double.infinity);
    for (final part in motion) {
      for (final c in part.copies) {
        final count = c.length ~/ 4;
        if (count == 0) continue;
        for (var i = 0; i < count; i++) {
          // The bounding box covers every time step, so the picture stays fitted while the points move.
          final v = look.transform3(
            Vector3(c[4 * i], c[4 * i + 1], c[4 * i + 2]),
          );
          final o = Offset(v.x, -v.y);
          lo = Offset(math.min(lo.dx, o.dx), math.min(lo.dy, o.dy));
          hi = Offset(math.max(hi.dx, o.dx), math.max(hi.dy, o.dy));
        }
        final i0 = at.floor() % count;
        final i1 = (i0 + 1) % count;
        final frac = at - at.floor();
        final x = c[4 * i0] + (c[4 * i1] - c[4 * i0]) * frac;
        final y = c[4 * i0 + 1] + (c[4 * i1 + 1] - c[4 * i0 + 1]) * frac;
        final z = c[4 * i0 + 2] + (c[4 * i1 + 2] - c[4 * i0 + 2]) * frac;
        final sz = c[4 * i0 + 3] + (c[4 * i1 + 3] - c[4 * i0 + 3]) * frac;
        final v = look.transform3(Vector3(x, y, z));
        points.add((Offset(v.x, -v.y), sz, part.colour));
      }
    }
    if (points.isEmpty) return;
    final span = math.max(hi.dx - lo.dx, hi.dy - lo.dy), pad = 6.0;
    final k = span <= 0 ? 1.0 : (math.min(s.width, s.height) - 2 * pad) / span;
    final mid = (lo + hi) / 2, centre = Offset(s.width / 2, s.height / 2);
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (final (o, size, colour) in points) {
      paint
        ..color = Color(colour)
        ..strokeWidth = (1.6 + size.abs() * 1.2).clamp(1.2, 5.0);
      canvas.drawPoints(PointMode.points, [centre + (o - mid) * k], paint);
    }
  }

  @override
  bool shouldRepaint(_MotionPainter o) =>
      o.at != at || o.tick != tick || !identical(o.motion, motion);
}

/// A path shape's outline in its tile, in its own colour and fitted to the tile, drawn by flutter_svg.
/// The path uses M, L, C and Z commands, so its numbers alternate x and y.
class _Outline extends StatelessWidget {
  const _Outline(this.part);
  final ({
    int colour,
    List<Float32List> copies,
    String outline,
    bool evenOdd,
    bool edge,
  })
  part;
  @override
  Widget build(BuildContext context) {
    final n = [
      for (final m in RegExp(
        r'-?[0-9.]+(?:e-?[0-9]+)?',
      ).allMatches(part.outline))
        double.parse(m.group(0)!),
    ];
    if (n.length < 2) return const SizedBox.shrink();
    final xs = [for (var i = 0; i + 1 < n.length; i += 2) n[i]],
        ys = [for (var i = 1; i < n.length; i += 2) n[i]];
    final lo = (xs.reduce(math.min), ys.reduce(math.min)),
        side = math.max(
          xs.reduce(math.max) - lo.$1,
          ys.reduce(math.max) - lo.$2,
        ),
        pad = side * .12 + .05;
    final hex = (part.colour & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
    final paint = part.edge
        ? 'fill="none" stroke="#$hex" stroke-width="${side * .08}" stroke-linecap="round"'
        : 'fill="#$hex"${part.evenOdd ? ' fill-rule="evenodd"' : ''}';
    return Padding(
      padding: const EdgeInsets.all(6),
      child: SvgPicture.string(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="${lo.$1 - pad} ${lo.$2 - pad} ${side + 2 * pad} ${side + 2 * pad}"><path d="${part.outline}" $paint/></svg>',
      ),
    );
  }
}

bool _isStaticPoint(List<Float32List> copies) {
  if (copies.isEmpty) return true;
  final c = copies.first;
  if (c.length < 4) return true;
  final x0 = c[0], y0 = c[1], z0 = c[2], s0 = c[3];
  for (var i = 4; i + 3 < c.length; i += 4) {
    if ((c[i] - x0).abs() > 1e-4 ||
        (c[i + 1] - y0).abs() > 1e-4 ||
        (c[i + 2] - z0).abs() > 1e-4 ||
        (c[i + 3] - s0).abs() > 1e-4) {
      return false;
    }
  }
  return true;
}
