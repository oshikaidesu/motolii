import 'package:flutter/widgets.dart';

import 'package:motolii/skin/theme.dart';

final _chosenLabelColors = <int, int>{};

/// The colours the user chose on the Note card, by layer id. Each value is an index into Ableton Live's 16 colours.
/// Read together with the document.
Map<int, int> get chosenLabelColors => Map.unmodifiable(_chosenLabelColors);

/// Updates one layer's chosen label colour (or clears it when [colorIndex] is null).
/// Returns true if the stored mapping changed.
bool setChosenLabelColor(int id, int? colorIndex) {
  if (_chosenLabelColors[id] == colorIndex) return false;
  if (colorIndex == null) {
    _chosenLabelColors.remove(id);
  } else {
    _chosenLabelColors[id] = colorIndex;
  }
  return true;
}

/// Replaces all chosen label colours with [colors]. Returns true if the mapping changed.
bool replaceChosenLabelColors(Map<int, int> colors) {
  if (colors.length == _chosenLabelColors.length &&
      colors.entries.every((e) => _chosenLabelColors[e.key] == e.value)) {
    return false;
  }
  _chosenLabelColors
    ..clear()
    ..addAll(colors);
  return true;
}

/// Clears all chosen label colours when a project detaches.
void resetChosenLabelColors() => _chosenLabelColors.clear();

/// A layer's label colour
/// Without a chosen colour it is one of sixteen, five apart from the previous layer so that neighbours differ.
/// It is the same every time the document is opened. The layer's row, its dot on the Relations map, its frame in the
/// preview and its name in lists all use it. A skin can override each colour (Label1 to Label16).
Color layerLabelColor(int id) =>
    labelColor(_chosenLabelColors[id] ?? (id * 5) % _live.length);

/// The label colour [k], from 0 to 15. Marks use these colours too.
Color labelColor(int k) => ColorTheme.of('Label${k + 1}', Color(_live[k]));
const _live = [
  0xFFFF94A6,
  0xFFFFA529,
  0xFFF7F47C,
  0xFFBFFB00,
  0xFF1AFF2F,
  0xFF25FFA8,
  0xFF5CFFE8,
  0xFF8BC5FF,
  0xFF5480E4,
  0xFF92A7FF,
  0xFFD86CE4,
  0xFFE553A0,
  0xFFFF3636,
  0xFFF66C03,
  0xFF10A4EE,
  0xFF00BFAF,
]; // Ableton Live's clip colours.
