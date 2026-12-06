// Timeline beat grid, snap target value types, and tolerant numeric parsing.
import 'package:flutter/foundation.dart' show immutable;

import 'package:motolii/skin/tokens.dart' show halfWidth;

/// Parses a typed number, ignoring full-width characters and surrounding spaces. Returns null if not a number.
double? parseNumber(String said) => double.tryParse(halfWidth(said).trim());

/// The beat grid of a document, in frames (four beats to a bar).
class Beats {
  const Beats(this.first, this.every);

  /// The frame where a bar begins, and the number of frames from one beat to the next.
  final double first, every;

  /// The beats from frame [a] to frame [b], each paired with whether a bar begins there.
  Iterable<(double, bool)> between(double a, double b) sync* {
    for (var n = ((a - first) / every).ceil(); first + n * every <= b; n++) {
      yield (first + n * every, n % 4 == 0);
    }
  }

  /// The frame of the beat nearest to [frame].
  int nearest(int frame) =>
      (first + ((frame - first) / every).round() * every).round();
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
