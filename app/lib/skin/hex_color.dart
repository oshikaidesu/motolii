import 'package:flutter/widgets.dart' show Color;

/// Packs a 24-bit `0xRRGGBB` integer into an opaque `0xFFRRGGBB` ARGB integer.
int argbOfRgb(int rgb) => 0xFF000000 | (rgb & 0xFFFFFF);

/// Builds an opaque [Color] from a 24-bit `0xRRGGBB` integer.
Color colorOfRgb(int rgb) => Color(argbOfRgb(rgb));

/// Builds opaque [Color]s from 24-bit `0xRRGGBB` integers.
List<Color> colorsOfRgb(List<int> rgbs) => [
  for (final rgb in rgbs) colorOfRgb(rgb),
];

final _hexDigits = RegExp(r'^[0-9A-Fa-f]+$');

/// Parses a hex colour as the project and theme files write it: `rrggbb`,
/// `rrggbbaa` (alpha last), or (when [allowShort] is true) 3-digit `rgb`,
/// with or without a `#`. Returns null if [word] is not such a hex colour.
/// flutter_colorpicker's colorFromHex is not used because it reads `aarrggbb`.
Color? colorOfHex(String word, {bool allowShort = false}) {
  final raw = word.startsWith('#') ? word.substring(1) : word;
  final hex = allowShort && raw.length == 3
      ? '${raw[0]}${raw[0]}${raw[1]}${raw[1]}${raw[2]}${raw[2]}'
      : raw;
  if ((hex.length != 6 && hex.length != 8) || !_hexDigits.hasMatch(hex)) {
    return null;
  }
  final v = int.tryParse(hex, radix: 16);
  if (v == null) return null;
  return hex.length == 8
      ? Color(((v & 0xFF) << 24) | (v >> 8))
      : Color(0xFF000000 | v);
}

String _hexByte(double unit) =>
    (unit.clamp(0.0, 1.0) * 255).round().toRadixString(16).padLeft(2, '0');

/// Formats [c] as `#RRGGBB` (or `#RRGGBBAA` when [includeAlpha] is true and alpha < 1).
String hexOfColor(
  Color c, {
  bool hash = true,
  bool upper = true,
  bool includeAlpha = false,
}) {
  final rgb = '${_hexByte(c.r)}${_hexByte(c.g)}${_hexByte(c.b)}';
  final body = includeAlpha && c.a < 1.0 ? '$rgb${_hexByte(c.a)}' : rgb;
  final out = upper ? body.toUpperCase() : body;
  return hash ? '#$out' : out;
}

/// Formats normalized `0..1` RGB channels as `#RRGGBB` (or bare/lowercase per flags).
String hexOfRgbFloats(
  double r,
  double g,
  double b, {
  bool hash = true,
  bool upper = true,
}) {
  final body = '${_hexByte(r)}${_hexByte(g)}${_hexByte(b)}';
  final out = upper ? body.toUpperCase() : body;
  return hash ? '#$out' : out;
}
