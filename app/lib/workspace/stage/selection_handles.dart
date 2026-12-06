// The selected layer's handles on the stage: where each one is drawn.
import 'dart:ui' show Offset;

import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';

/// The selected layer's handles where the stage draws them now, by name, in the stage's own coordinates.
/// The user, or a test as in tldraw and Excalidraw, presses a handle to take hold of it.
abstract interface class StageHandles {
  Map<String, Offset> get handles;

  /// The layer under a screen point, as a click there would select it, or null when there is none.
  int? hitAt(Offset global);
}

/// The selection's handles where they are drawn, by name.
/// They are the four corners, the rotation knob, the anchor point and the middle (the body).
/// The painter draws them from here and [StageHandles] hands them out from here.
/// While an image is being cropped (after a double click), [crop] holds the left, top, right and bottom amounts cut
/// away, as shares of its width or height. A bar is shown on each side where it is cut, in place of the side handles.
Map<String, Offset> selectionHandles(
  Offset Function(Offset doc) scr,
  ArtBox b, {
  required bool knob,
  List<double> crop = const [],
}) {
  final top = scr(b.top),
      dir = top - scr(b.c),
      n = dir.distance < 1 ? const Offset(0, -1) : dir / dir.distance;
  final c = [for (final p in b.corners) scr(p)];
  final boxW = (c[1] - c[0]).distance;
  final boxH = (c[3] - c[0]).distance;
  return {
    for (final (i, p) in c.indexed) 'corner $i': p,
    if (knob && crop.length != 4) ...{
      // Omit side handles on narrow edges so corner and body grabs stay unobstructed.
      if (boxH >= 28) 'side 0': (c[0] + c[3]) / 2,
      if (boxW >= 28) 'side 1': (c[0] + c[1]) / 2,
      if (boxH >= 28) 'side 2': (c[1] + c[2]) / 2,
      if (boxW >= 28) 'side 3': (c[3] + c[2]) / 2,
    },
    if (knob) 'turn': top + n * StageTokens.stem,
    'anchor': scr(b.anchor),
    'body': scr(b.c),
    if (crop.length == 4)
      ...() {
        // Corners of the kept rectangle, then side bars centered along the kept edges.
        final c0 = c[0] + (c[1] - c[0]) * crop[0] + (c[3] - c[0]) * crop[1];
        final c1 =
            c[0] + (c[1] - c[0]) * (1 - crop[2]) + (c[3] - c[0]) * crop[1];
        final c2 =
            c[0] +
            (c[1] - c[0]) * (1 - crop[2]) +
            (c[3] - c[0]) * (1 - crop[3]);
        final c3 =
            c[0] + (c[1] - c[0]) * crop[0] + (c[3] - c[0]) * (1 - crop[3]);
        return {
          'crop 0': (c0 + c3) / 2,
          'crop 1': (c0 + c1) / 2,
          'crop 2': (c1 + c2) / 2,
          'crop 3': (c3 + c2) / 2,
          'crop c0': c0,
          'crop c1': c1,
          'crop c2': c2,
          'crop c3': c3,
        };
      }(),
  };
}

/// The engine's value name for the crop of each side of an image, in the order of the crop handles: left, top,
/// right, bottom.
const cropSides = ['crop_left', 'crop_top', 'crop_right', 'crop_bottom'];
