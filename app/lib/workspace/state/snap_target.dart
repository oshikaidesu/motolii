// Timeline snap target value types shared between ProjectReader and timeline UI.
import 'package:flutter/foundation.dart';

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
