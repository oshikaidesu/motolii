// Timeline beat grid, snap target value types, and tolerant numeric parsing.
import 'package:flutter/foundation.dart' show immutable;

import 'package:motolii/skin/tokens.dart' show halfWidth;

/// Parses a typed number, ignoring full-width characters and surrounding spaces. Returns null if not a number.
double? parseNumber(String said) => double.tryParse(halfWidth(said).trim());

/// Explicit user-selected BPM grid subdivision.
enum BeatDivision {
  quarter(1, '1/4'),
  eighth(2, '1/8'),
  sixteenth(4, '1/16'),
  triplet(3, '1/3T');

  const BeatDivision(this.divisor, this.label);
  final int divisor;
  final String label;

  BeatDivision get next =>
      BeatDivision.values[(index + 1) % BeatDivision.values.length];
}

/// The beat grid of a document, in frames (four beats to a bar).
class Beats {
  const Beats(this.first, this.every, {this.subdivision = 1});

  /// The frame where a bar begins, and the number of frames from one beat to the next.
  final double first, every;

  /// Steps per quarter-note beat (1 = 1/4, 2 = 1/8, 4 = 1/16, 3 = 1/3T).
  final int subdivision;

  double get step => every / (subdivision > 0 ? subdivision : 1);

  int get stepsPerBar => 4 * (subdivision > 0 ? subdivision : 1);

  /// The subdivided beats from frame [a] to frame [b], each paired with whether a bar begins there.
  Iterable<(double, bool)> between(double a, double b) sync* {
    final s = step;
    final perBar = stepsPerBar;
    for (var n = ((a - first) / s).ceil(); first + n * s <= b; n++) {
      yield (first + n * s, n % perBar == 0);
    }
  }

  /// The frame of the subdivided beat nearest to [frame].
  int nearest(int frame) {
    final s = step;
    return (first + ((frame - first) / s).round() * s).round();
  }

  @override
  bool operator ==(Object other) =>
      other is Beats &&
      other.first == first &&
      other.every == every &&
      other.subdivision == subdivision;

  @override
  int get hashCode => Object.hash(first, every, subdivision);
}

enum SnapKind { layerIn, layerOut, keyframe, marker, playhead, workArea, beat }

@immutable
class SnapTarget {
  const SnapTarget(this.frame, this.kind);
  final int frame;
  final SnapKind kind;

  @override
  bool operator ==(Object other) =>
      other is SnapTarget && other.frame == frame && other.kind == kind;

  @override
  int get hashCode => Object.hash(frame, kind);
}
