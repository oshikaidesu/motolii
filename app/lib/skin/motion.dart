// Material 3 Expressive & Apple Fluid Interfaces motion physics tokens (Spatial vs. Effects springs).
// Contract: DESIGN.md §4.
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// A [Curve] backed by Flutter's physical [SpringSimulation] over [settlingSeconds].
/// When [normalizeEnd] is true (used for critically damped Effects), endpoints map cleanly to [0, 1] with zero overshoot.
class SpringCurve extends Curve {
  const SpringCurve(
    this.spring, {
    required this.settlingSeconds,
    this.normalizeEnd = false,
  });

  final SpringDescription spring;
  final double settlingSeconds;
  final bool normalizeEnd;

  @override
  double transformInternal(double t) {
    final sim = SpringSimulation(spring, 0.0, 1.0, 0.0);
    final v = sim.x(t * settlingSeconds);
    if (!normalizeEnd) return v;
    final end = sim.x(settlingSeconds);
    if (end <= 0) return t;
    return (v / end).clamp(0.0, 1.0);
  }
}

/// Motion physics tokens split into Spatial (physical movement, slides, layout, press)
/// and Effects (color, opacity, border transitions — critically damped, zero bounce).
abstract final class Motion {
  // --- Spatial Springs (underdamped, tuned tight for dense pro desktop instruments) ---

  /// Quick tactile responses: press release, disclosure triangle, compact toggles.
  static final SpringDescription spatialFast =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 800,
        ratio: 0.72,
      );

  /// Standard physical motion: segmented pill slide, panel reveal, bento reflow, card transitions.
  static final SpringDescription spatialDefault =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 420,
        ratio: 0.80,
      );

  /// Larger spatial travel: 2D similarity map camera pan/zoom, full-pane slides.
  static final SpringDescription spatialSlow =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 240,
        ratio: 0.86,
      );

  // --- Effects Springs (critically damped ratio = 1.0, strictly zero overshoot) ---

  /// Fast hover/chip fill & ink shifts.
  static final SpringDescription effectsFast =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 1600,
        ratio: 1.0,
      );

  /// Standard opacity, switch track fill, and modal scrim fades.
  static final SpringDescription effectsDefault =
      SpringDescription.withDampingRatio(mass: 1.0, stiffness: 800, ratio: 1.0);

  // --- Settling Durations & Spring-Backed Curves (for Animated* widgets) ---

  static const effectsFastDur = Duration(milliseconds: 110);
  static const effectsDur = Duration(milliseconds: 160);
  static const spatialFastDur = Duration(milliseconds: 220);
  static const spatialDur = Duration(milliseconds: 300);
  static const spatialSlowDur = Duration(milliseconds: 400);

  static final Curve effectsFastCurve = SpringCurve(
    effectsFast,
    settlingSeconds: 0.16,
    normalizeEnd: true,
  );
  static final Curve effectsCurve = SpringCurve(
    effectsDefault,
    settlingSeconds: 0.22,
    normalizeEnd: true,
  );
  static final Curve spatialFastCurve = SpringCurve(
    spatialFast,
    settlingSeconds: 0.28,
  );
  static final Curve spatialCurve = SpringCurve(
    spatialDefault,
    settlingSeconds: 0.36,
  );
  static final Curve spatialSlowCurve = SpringCurve(
    spatialSlow,
    settlingSeconds: 0.46,
  );

  /// Tactile scale compression on pressed controls.
  static const pressScale = 0.97;

  /// Legacy default aliases pointing to effects timing.
  static const dur = effectsDur;
  static Curve get ease => effectsCurve;

  // --- Reduced Motion & Direct Simulation Helpers ---

  /// Whether the platform or user requests reduced motion.
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// Returns [Duration.zero] when Reduced Motion is active; otherwise [base].
  static Duration durOf(BuildContext context, Duration base) =>
      reduced(context) ? Duration.zero : base;

  /// Returns [Curves.linear] when Reduced Motion is active; otherwise [base].
  static Curve curveOf(BuildContext context, Curve base) =>
      reduced(context) ? Curves.linear : base;

  /// Builds a velocity-preserving [SpringSimulation] for [AnimationController.animateWith].
  static SpringSimulation simulation(
    SpringDescription spring, {
    double start = 0.0,
    double end = 1.0,
    double velocity = 0.0,
  }) => SpringSimulation(spring, start, end, velocity);
}
