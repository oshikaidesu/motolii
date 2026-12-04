// Pure geometric Alt-hold distance measurements between a selected layer and a hovered layer or composition bounds.
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:motolii/workspace/state/art_scene.dart';

/// A single axis-aligned measurement segment in composition coordinates.
typedef MeasureLine = ({
  bool horizontal,
  double from,
  double to,
  double at,
  double px,
});

/// Axis-aligned bounding rectangle of [b] in composition coordinates.
Rect artBoxBounds(ArtBox b) {
  final c = b.corners;
  return c
      .skip(1)
      .fold(
        Rect.fromPoints(c[0], c[0]),
        (acc, p) => acc.expandToInclude(Rect.fromPoints(p, p)),
      );
}

/// Computes quick-measure segments (inspired by Graphite select_tool.rs / Figma Alt-measure)
/// between [selected] and [target] (another hovered layer, or null for the composition frame).
List<MeasureLine> computeAltMeasurements({
  required Rect selected,
  Rect? target,
  required Rect comp,
}) {
  final out = <MeasureLine>[];
  void addH(double a, double b, double y) {
    final lo = math.min(a, b), hi = math.max(a, b), d = hi - lo;
    if (d >= 1.0) {
      out.add((horizontal: true, from: lo, to: hi, at: y, px: d));
    }
  }

  void addV(double a, double b, double x) {
    final lo = math.min(a, b), hi = math.max(a, b), d = hi - lo;
    if (d >= 1.0) {
      out.add((horizontal: false, from: lo, to: hi, at: x, px: d));
    }
  }

  final ref = target ?? comp;
  // Containment case (e.g., selected inside composition or inside a larger container): show all 4 edge insets.
  final contained =
      selected.left >= ref.left - 0.5 &&
      selected.right <= ref.right + 0.5 &&
      selected.top >= ref.top - 0.5 &&
      selected.bottom <= ref.bottom + 0.5;
  if (contained || target == null) {
    addH(ref.left, selected.left, selected.center.dy);
    addH(selected.right, ref.right, selected.center.dy);
    addV(ref.top, selected.top, selected.center.dx);
    addV(selected.bottom, ref.bottom, selected.center.dx);
    return out;
  }

  // Target fully inside selected: measure from target outward to selected edges.
  final wraps =
      ref.left >= selected.left - 0.5 &&
      ref.right <= selected.right + 0.5 &&
      ref.top >= selected.top - 0.5 &&
      ref.bottom <= selected.bottom + 0.5;
  if (wraps) {
    addH(selected.left, ref.left, ref.center.dy);
    addH(ref.right, selected.right, ref.center.dy);
    addV(selected.top, ref.top, ref.center.dx);
    addV(ref.bottom, selected.bottom, ref.center.dx);
    return out;
  }

  // Disjoint or partially overlapping peer layer: show shortest horizontal & vertical clearances.
  final midY = _overlapMid(selected.top, selected.bottom, ref.top, ref.bottom);
  final midX = _overlapMid(selected.left, selected.right, ref.left, ref.right);

  if (selected.right < ref.left) {
    addH(selected.right, ref.left, midY);
  } else if (ref.right < selected.left) {
    addH(ref.right, selected.left, midY);
  } else {
    // Horizontal overlap: measure left-edge offset.
    addH(
      selected.left,
      ref.left,
      selected.top < ref.top ? selected.top : ref.top,
    );
  }

  if (selected.bottom < ref.top) {
    addV(selected.bottom, ref.top, midX);
  } else if (ref.bottom < selected.top) {
    addV(ref.bottom, selected.top, midX);
  } else {
    // Vertical overlap: measure top-edge offset.
    addV(
      selected.top,
      ref.top,
      selected.left < ref.left ? selected.left : ref.left,
    );
  }
  return out;
}

double _overlapMid(double a0, double a1, double b0, double b1) {
  final lo = math.max(a0, b0), hi = math.min(a1, b1);
  return hi >= lo ? (lo + hi) / 2 : (a0 + a1) / 2;
}
