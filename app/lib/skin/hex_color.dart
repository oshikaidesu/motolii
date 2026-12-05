import 'package:flutter/widgets.dart' show Color;

/// Packs a 24-bit `0xRRGGBB` integer into an opaque `0xFFRRGGBB` ARGB integer.
int argbOfRgb(int rgb) => 0xFF000000 | (rgb & 0xFFFFFF);

/// Builds an opaque [Color] from a 24-bit `0xRRGGBB` integer.
Color colorOfRgb(int rgb) => Color(argbOfRgb(rgb));

/// Builds opaque [Color]s from 24-bit `0xRRGGBB` integers.
List<Color> colorsOfRgb(List<int> rgbs) => [
  for (final rgb in rgbs) colorOfRgb(rgb),
];

/// Parses a hex colour as the project and the theme file write it: `rrggbb` or `rrggbbaa` (alpha last), with or without a `#`.
/// Returns null if [word] is not such a hex colour.
/// flutter_colorpicker's colorFromHex is not used because it reads `aarrggbb`.
Color? colorOfHex(String word) {
  final hex = word.startsWith('#') ? word.substring(1) : word,
      v = int.tryParse(hex, radix: 16);
  if (v == null || hex.length != 6 && hex.length != 8) return null;
  return hex.length == 8
      ? Color(((v & 0xFF) << 24) | (v >> 8))
      : Color(0xFF000000 | v);
}
