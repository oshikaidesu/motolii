// An easing: a kind, two bezier handles and the presets that have a tile.
import 'package:flutter/widgets.dart';

enum EaseKind { bezier, hold }

/// One easing: a kind and two bezier handles.
/// The handles are kept even when another kind is shown, so dragging a handle switches back to bezier.
class Ease {
  const Ease(this.kind, this.p1, this.p2, [this.name, this.drawn, this.live]);
  final EaseKind kind;
  final Offset p1, p2;
  final String? name;

  /// Samples of an easing that has no tile in the tool panel, as the document evaluates it, at even steps along the span.
  final List<double>? drawn;

  /// An exact evaluator, for an easing whose shape is computed rather than fixed, so a stacked curve is drawn as steeply as it
  /// really is and not frozen into [drawn]'s even samples. When set it is used over [drawn]; [drawn] is kept only to fit the view.
  final double Function(double)? live;

  double at(double x) {
    if (!x.isFinite) return 0.0;
    if (live != null) return live!(x);
    if (drawn != null) return easeAlong(drawn!, x);
    return switch (kind) {
      EaseKind.bezier =>
        !p1.dx.isFinite || !p1.dy.isFinite || !p2.dx.isFinite || !p2.dy.isFinite
            ? x.clamp(0.0, 1.0)
            : cubicBezierAt(
                p1.dx.clamp(0.0, 1.0),
                p1.dy,
                p2.dx.clamp(0.0, 1.0),
                p2.dy,
                x.clamp(0.0, 1.0),
              ),
      // Jumps to 1 at u == 1.0 for graph step drawing (matching doc_keys_at switching at the right keyframe).
      EaseKind.hold => x < 1 ? 0 : 1,
    };
  }

  Ease withHandles(Offset a, Offset b) => Ease(EaseKind.bezier, a, b);
  Ease reversed() => Ease(
    kind,
    Offset(1 - p2.dx, 1 - p2.dy),
    Offset(1 - p1.dx, 1 - p1.dy),
    name,
  );

  @override
  bool operator ==(Object other) =>
      other is Ease &&
      other.kind == kind &&
      other.p1 == p1 &&
      other.p2 == p2 &&
      identical(other.drawn, drawn) &&
      ((easeOther(this) || easeOther(other)) ? other.name == name : true);
  @override
  int get hashCode => Object.hash(kind, p1, p2, easeOther(this) ? name : null);
}

/// Evaluates a cubic Bezier curve from (0,0) to (1,1) at x using Newton-Raphson
/// + bisection to 1e-11 parameter precision (matching engine/motion/easing_curves.cpp,
/// avoiding Flutter Cubic's 0.001 error bound that causes visible jitter on steep/stacked curves).
double cubicBezierAt(double x1, double y1, double x2, double y2, double x) {
  if (!x.isFinite || x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  final cx1 = x1.clamp(0.0, 1.0), cx2 = x2.clamp(0.0, 1.0);
  double sample(double p1, double p2, double s) {
    final inv = 1.0 - s;
    return 3.0 * inv * inv * s * p1 + 3.0 * inv * s * s * p2 + s * s * s;
  }

  var s = x;
  for (var i = 0; i < 8; i++) {
    final err = sample(cx1, cx2, s) - x;
    final inv = 1.0 - s;
    final d =
        3.0 * inv * inv * cx1 +
        6.0 * inv * s * (cx2 - cx1) +
        3.0 * s * s * (1.0 - cx2);
    if (d.abs() < 1e-6) break;
    if (err.abs() < 1e-11) return sample(y1, y2, s);
    s = (s - err / d).clamp(0.0, 1.0);
  }
  var lo = 0.0, hi = 1.0;
  s = x;
  for (var i = 0; i < 52 && hi - lo > 1e-11; i++) {
    if (sample(cx1, cx2, s) < x) {
      lo = s;
    } else {
      hi = s;
    }
    s = 0.5 * (lo + hi);
  }
  return sample(y1, y2, s);
}

/// Interpolates the evenly spaced samples [ys] at [x], which is clamped to 0 to 1.
double easeAlong(List<double> ys, double x) {
  if (ys.isEmpty) return 0.0;
  if (ys.length == 1 || !x.isFinite) return ys.first;
  final at = x.clamp(0.0, 1.0) * (ys.length - 1),
      i = at.floor().clamp(0, ys.length - 2);
  return ys[i] + (ys[i + 1] - ys[i]) * (at - i);
}

const easingPresets = [
  Ease(EaseKind.bezier, Offset(0, 0), Offset(1, 1), 'Linear'),
  Ease(EaseKind.bezier, Offset(.25, .1), Offset(.25, 1), 'Ease'),
  Ease(EaseKind.bezier, Offset(.42, 0), Offset(1, 1), 'In'),
  Ease(EaseKind.bezier, Offset(0, 0), Offset(.58, 1), 'Out'),
  Ease(EaseKind.bezier, Offset(.42, 0), Offset(.58, 1), 'In-out'),
  Ease(EaseKind.bezier, Offset(.34, 1.56), Offset(.64, 1), 'Back'),
  Ease(EaseKind.hold, Offset(.25, .1), Offset(.25, 1), 'Hold'),
];

/// Finds a preset by its name, not by its position, so adding a tile never changes the others.
Ease easingPreset(String name) =>
    easingPresets.firstWhere((p) => p.name == name);

/// Whether [e] is an easing of the document that has no tile in the tool panel yet (Elastic, Random, Steps...).
/// Such an easing is identified by its name alone.
bool easeOther(Ease e) =>
    e.name != null && easingPresets.every((p) => p.name != e.name);
String? easeName(Ease e) => easeOther(e)
    ? e.name
    : easingPresets.where((p) => p == e).firstOrNull?.name;
