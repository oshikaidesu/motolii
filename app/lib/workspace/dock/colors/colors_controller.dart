// What the Colors shelf keeps while the window is open.
import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/workspace/dock/colors/saved_colors.dart';

/// What the Colors shelf keeps while the window is open: the color on the picker, the gradient stop it edits, the
/// palette whose details show, the throw of the dice, and the user's saved colors.
class ColorsController {
  /// The color shown on the picker.
  final wheelColor = ValueNotifier<HSVColor>(
    const HSVColor.fromAHSV(1, 0, .8, .9),
  );

  /// The property value the picker last followed. The picker takes the target's color again when this differs from it.
  String wheelFrom = '';

  /// True while the user drags the wheel; it then follows the pointer.
  bool wheelHeld = false;

  /// The stop the picker edits.
  int stop = 0;

  /// True after the user explicitly clicks/adds a stop in GradientStops so
  /// clicking a solid preset edits that stop instead of replacing the gradient.
  bool stopPicked = false;

  /// Target layer+property key (`$layer:$prop`) used to reset [stopPicked] on target switch.
  String stopTarget = '';

  /// The palette whose details the shelf footer shows: the one under the pointer, else the one pressed last.
  final paletteShown = ValueNotifier<String?>(null);

  /// The palette of the box pressed last.
  String? palettePressed;

  /// The exact Bento swatch (`$group-$i` or `grad-$i`) clicked last so only that tile shows the active ring.
  final pickedBox = ValueNotifier<String?>(null);

  /// Runs out a moment after the box size slider stops; the size is saved then, not on every frame of the drag.
  Timer? tileKept;

  /// The dice's last throw, which sets the boxes' shapes.
  int dice = 0;

  /// The right-click menu of the boxes.
  final boxMenu = GlobalKey<ContextMenuState>();

  /// Cached bento layouts keyed by chunk/section signature (supports 500+ palettes lazily).
  final laidChunks = <String, List<(int, int, int, int)>>{};

  /// The colors, palettes and gradients the user has saved.
  final saved = SavedColors();

  /// Most recently applied colors (newest first, deduplicated, up to 9 squares).
  final List<Color> recent = [];

  void rememberRecent(Color col) {
    final argb = col.toARGB32();
    recent.removeWhere((c) => c.toARGB32() == argb);
    recent.insert(0, col);
    if (recent.length > 9) recent.removeRange(9, recent.length);
  }

  bool _disposed = false;
  bool get isDisposed => _disposed;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    tileKept?.cancel();
    tileKept = null;
    wheelColor.dispose();
    paletteShown.dispose();
    pickedBox.dispose();
  }
}
