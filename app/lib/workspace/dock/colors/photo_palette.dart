// A palette taken from a photo.
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'package:material_color_utilities/material_color_utilities.dart'
    show QuantizerCelebi;

import 'package:motolii/skin/hex_color.dart' show argbOfRgb;
import 'package:motolii/storage/project/saved_colors_file.dart'
    show keepReference;
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/saved_colors.dart';
import 'package:motolii/storage/io/disk.dart' show readBytesAsync;

/// Generates a unique ID that never collides after delete-then-add cycles.
String nextPaletteId(SavedColors saved, {int? stamp}) {
  final used = {for (final p in saved.palettes) p.id};
  final base = 'mine_${stamp ?? DateTime.now().microsecondsSinceEpoch}';
  if (!used.contains(base)) return base;
  var n = 2;
  while (used.contains('${base}_$n')) {
    n++;
  }
  return '${base}_$n';
}

/// Builds a palette from a photo. The image is shrunk and its pixels are grouped into colors by Google's quantizer
/// (material_color_utilities, as Material You takes a palette from a wallpaper). Each color records how many pixels it has.
/// The photo is copied beside the palette and stays there. [saved] is the user's palettes, checked for ID uniqueness.
Future<ColorPalette?> paletteFromPhoto(String path, SavedColors saved) async {
  ui.Codec? codec;
  ui.Image? img;
  try {
    codec = await ui.instantiateImageCodec(
      await readBytesAsync(path),
      targetWidth: 96,
    );
    img = (await codec.getNextFrame()).image;
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return null;
    final pixels = <int>[
      for (var i = 0; i + 3 < data.lengthInBytes; i += 4)
        if (data.getUint8(i + 3) > 200)
          argbOfRgb(
            (data.getUint8(i) << 16) |
                (data.getUint8(i + 1) << 8) |
                data.getUint8(i + 2),
          ),
    ];
    if (pixels.isEmpty) return null;
    final found =
        (await QuantizerCelebi().quantize(
            pixels,
            6,
          )).colorToCount.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
    final total = found.fold<int>(0, (s, e) => s + e.value);
    final name = path.split(RegExp(r'[/\\]')).last,
        copy = keepReference(path, name);
    return ColorPalette(
      nextPaletteId(saved),
      name.replaceFirst(RegExp(r'\.[A-Za-z0-9]+$'), ''),
      [for (final e in found) Color(e.key)],
      saved: true,
      reference: copy,
      shares: [for (final e in found) e.value / total],
    );
  } catch (_) {
    return null;
  } finally {
    img?.dispose();
    codec?.dispose();
  }
}
