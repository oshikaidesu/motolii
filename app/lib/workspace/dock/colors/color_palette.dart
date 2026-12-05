// The Colors shelf's palettes and gradients: what each is, the starters, and the colors a project uses.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// A color palette: the starters, the user's saved ones, or one taken from a photo.
class ColorPalette {
  const ColorPalette(
    this.id,
    this.name,
    this.colors, {
    this.saved = false,
    this.reference,
    this.shares,
  });
  final String id, name;
  final List<Color> colors;
  final bool saved;

  /// The photo the colors were taken from. A copy is kept beside the palette, so it is there whenever the palette is shown.
  final String? reference;

  /// How much of the image each color covers. The palette strip is drawn in these proportions.
  final List<double>? shares;
}

/// A gradient: its colors run down the layer as a straight linear ramp. Linear or radial is chosen in the inspector.
/// [blend] is how the colors are mixed between stops, and it is saved with the gradient:
/// - rgb
/// - oklab: the way an eye mixes, with no muddy middle between blue and yellow
/// - hue: around the hue circle
/// - steps: each color is held until the next
/// The engine does the mixing (gradient_blend, CSS Color 4's color-interpolation-method).
class ShelfGradient {
  const ShelfGradient(
    this.name,
    this.colors, {
    this.blend = 'oklab',
    this.saved = false,
    this.at,
  });
  final String name;
  final List<Color> colors;

  /// Where each color sits, as a fraction of the way along the ramp. Null spreads them evenly.
  final List<double>? at;
  final String blend;
  final bool saved;
}

/// The palettes the shelf shows before the user has saved any.
final starterPalettes = <ColorPalette>[
  ColorPalette(
    'pop',
    'Pop Poster',
    colorsOfRgb(const [
      0xB3C66B,
      0x4781E5,
      0xF08A5D,
      0xE974AB,
      0xEFCB4E,
      0x15170D,
    ]),
  ),
  ColorPalette(
    'riso',
    'Riso Print',
    colorsOfRgb(const [
      0xFF48B0,
      0x0078BF,
      0xFFE800,
      0x00A95C,
      0xF15060,
      0xF2EDE4,
    ]),
  ),
  ColorPalette(
    'coda',
    'Coda Title',
    colorsOfRgb(const [0xD9D2C3, 0xF08A5D, 0x7FB8B0, 0x3B3631, 0xF2C94C]),
  ),
  ColorPalette(
    'market',
    'Night Market',
    colorsOfRgb(const [0x1B1F3B, 0x53354A, 0xE84545, 0xFFB740, 0x2B9EB3]),
  ),
  ColorPalette(
    'candy',
    'Candy Shop',
    colorsOfRgb(const [
      0xFFB5C2,
      0xB5EAD7,
      0xC7CEEA,
      0xFFDAC1,
      0xE2F0CB,
      0x9ADCFF,
    ]),
  ),
  ColorPalette(
    'signal',
    'Signal',
    colorsOfRgb(const [
      0xFF3B30,
      0xFF9500,
      0xFFCC00,
      0x34C759,
      0x007AFF,
      0xAF52DE,
    ]),
  ),
];

/// The gradients the shelf shows before the user has saved any.
final starterGradients = <ShelfGradient>[
  ShelfGradient('Lime dusk', colorsOfRgb(const [0xB3C66B, 0x4781E5])),
  ShelfGradient('Hot pink', colorsOfRgb(const [0xE974AB, 0xF08A5D, 0xEFCB4E])),
  ShelfGradient('Deep sea', colorsOfRgb(const [0x15170D, 0x2B9EB3, 0x7DD5B1])),
];

/// The color [c] as #RRGGBB.
String hexOfColor(Color c) {
  String h(double v) =>
      (v * 255).round().toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${h(c.r)}${h(c.g)}${h(c.b)}';
}

/// The colors that layers are filled with, keyed by layer name. A gradient counts as its first color.
Map<String, Color> usedColors(WorkspaceController ws) {
  return {
    for (final l in ws.layers)
      if (wordOf(ws, l.id, 'fill').split(' ').first.split('@').first
          case final f when f.length == 6)
        if (int.tryParse(f, radix: 16) case final v?) l.name: colorOfRgb(v),
  };
}
