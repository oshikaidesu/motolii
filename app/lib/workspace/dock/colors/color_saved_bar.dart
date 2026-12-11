// The small parts of the Colors shelf's picker that are not the wheel: fourteen sample colors, one press each, and the bar under them with
// the box size and the buttons that save the color, the project's colors, a photo's palette, and throw the box shapes again.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:motolii/skin/hex_color.dart' show colorOfRgb, hexOfColor;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/storage/io/open_in_host.dart' show pickFile;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, IconPress, Pressable;
import 'package:motolii/widgets/painting/dice_painter.dart';
import 'package:motolii/widgets/overlays/tip.dart';
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/photo_palette.dart';
import 'package:motolii/workspace/dock/colors/saved_colors.dart';
import 'package:motolii/workspace/dock/common/shelf_footer.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/widgets/primitives/mini_slider.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/storage/media/picture_files.dart' show imageFile;

/// Recent colors row (1:1 squares): starts with recently picked colors, then
/// falls back to colors currently used in the video and basic neutrals.
class ColorSamples extends StatelessWidget {
  const ColorSamples(
    this.commands, {
    super.key,
    this.recent = const [],
    this.used = const [],
  });
  final ColorCommands commands;
  final List<Color> recent;
  final List<Color> used;

  static const _fallbackRgb = [
    0xFFFFFF,
    0x000000,
    0xFF4444,
    0xF4B446,
    0xFAE965,
    0x1ED91E,
    0x17E1E1,
    0x3D4CF5,
    0xDD44DD,
  ];

  @override
  Widget build(BuildContext context) {
    const slots = 9;
    final shown = <Color>[];
    final seen = <int>{};
    void add(Color col) {
      if (shown.length >= slots) return;
      final k = col.toARGB32();
      if (seen.add(k)) shown.add(col);
    }

    for (final c in recent) {
      add(c);
    }
    for (final c in used) {
      add(c);
    }
    for (final rgb in _fallbackRgb) {
      add(colorOfRgb(rgb));
    }

    return Row(
      children: [
        for (final (i, col) in shown.indexed) ...[
          if (i > 0) SizedBox(width: Shape.s(4)),
          Expanded(
            child: AspectRatio(
              aspectRatio: 1,
              child: Pressable(
                key: ValueKey(
                  'colour-recent-${col.toARGB32().toRadixString(16)}',
                ),
                tip: hexOfColor(col, includeAlpha: true),
                onTap: () {
                  commands.colors.pickedBox.value = null;
                  commands.takeColor(col, solid: true);
                },
                builder: (context, h) => Container(
                  decoration: BoxDecoration(
                    color: col,
                    borderRadius: Shape.round(4),
                    border: Border.all(color: h ? Grey.g95 : Grey.g26),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The bar under the picker: the size of the boxes and the buttons that add to what is saved.
class ColorSavedBar extends StatelessWidget {
  const ColorSavedBar({
    super.key,
    required this.c,
    required this.colors,
    required this.commands,
    required this.used,
    this.onPaletteAdded,
    this.pickPhoto,
  });
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands commands;

  /// The colors the project uses.
  final List<Color> used;
  final ValueChanged<ColorPalette>? onPaletteAdded;
  final Future<String?> Function()? pickPhoto;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            'Colors',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyles.label(Grey.g76)
                .copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        Text('size', style: TextStyles.label(Grey.g76)),
        SizedBox(width: Shape.s(4)),
        Flexible(
          // Shrinks in a narrow shelf so it never pushes the row out.
          child: LayoutBuilder(
            builder: (context, b) => MiniSlider(
              // The box size can be any value. It is saved once the user stops dragging, not on every frame.
              key: const ValueKey('colour-size'),
              values: [colors.saved.tile],
              min: bentoTileLeast,
              max: bentoTileMost,
              width: math.min(Shape.z(64), b.maxWidth),
              onChanged: (v) {
                c.set(() => colors.saved.tile = v.first);
                colors.tileKept?.cancel();
                colors.tileKept = Timer(
                  const Duration(milliseconds: 400),
                  colors.saved.keep,
                );
              },
            ),
          ),
        ),
        SizedBox(width: Shape.s(6)),
        Tip(
          colors.wheelFrom.contains(' ')
              ? 'Save current gradient'
              : 'Save current color',
          child: Chip(
            key: const ValueKey('colour-add'),
            label: '+',
            onTap: () => c.set(commands.keepNow),
          ),
        ),
        SizedBox(width: Shape.s(4)),
        Tip(
          'Choose an image file to extract a palette',
          child: Chip(
            key: const ValueKey('colour-photo'),
            label: 'Photo',
            onTap: () async {
              final src = await (pickPhoto != null
                  ? pickPhoto!()
                  : pickFile(
                      prompt: 'Choose an image for palette',
                      extensions: const ['png', 'jpg', 'jpeg', 'webp'],
                    ));
              if (src == null || !existsFile(src)) return;
              final p = await paletteFromPhoto(src, colors.saved);
              if (p != null) {
                c.set(() {
                  colors.saved.palettes.insert(0, p);
                  colors.saved.keep();
                });
                colors.paletteShown.value = colors.palettePressed = p.id;
                onPaletteAdded?.call(p);
                c.ws.notice = 'Palette added: ${p.name}';
              } else {
                c.ws.notice = 'Could not extract colors from that image';
              }
            },
          ),
        ),
        if (!c.mem.colorGrid) ...[
          SizedBox(width: Shape.s(6)),
          _colourDice(() => c.set(() => colors.dice++)),
        ],
      ],
    );
  }
}

/// The palette under the pointer or pressed last: its photo, name and owner, with a way to remove the user's own.
class PaletteDetails extends StatelessWidget {
  const PaletteDetails(this.c, this.colors, {super.key});
  final ShelfContext c;
  final ColorsController colors;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String?>(
    // Details of the palette under the pointer or pressed last: its photo, name and owner.
    valueListenable: colors.paletteShown,
    builder: (context, id, _) {
      final p = colors.saved.allPalettes.where((p) => p.id == id).firstOrNull;
      if (p == null) return const SizedBox.shrink();
      final photo = p.reference != null && existsFile(p.reference!)
          ? p.reference
          : null;
      final whose = photo != null
          ? 'From ${photo.split('/').last.replaceFirst(RegExp(r'^[0-9]+_'), '')}'
          : p.saved
          ? 'Yours'
          : 'Starter';
      return ShelfFooter(
        key: const ValueKey('colour-details'),
        preview: photo != null
            ? Image(image: imageFile(photo, cacheWidth: 96), fit: BoxFit.cover)
            : Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final col in p.colors)
                    Expanded(child: ColoredBox(color: col)),
                ],
              ),
        title: p.name,
        meta: '$whose · ${p.colors.length} colors',
        action: 'Remove',
        allowDoubleTapAction: false,
        showActionButton: p.saved,
        showTarget: false,
        done: !p.saved,
        doneLabel: 'Starter',
        onAction: () {
          final list = colors.saved.palettes;
          final at = list.indexOf(p);
          if (at < 0) return;
          c.set(() {
            // Removes the user's palette from the shelf and updates its saved file.
            list.removeAt(at);
            colors.paletteShown.value = colors.palettePressed = null;
            colors.saved.keep();
          });
          c.ws.notice = 'Removed palette "${p.name}" · Undo';
          c.ws.noticeGo = () {
            c.set(() {
              list.insert(at.clamp(0, list.length), p);
              colors.saved.keep();
            });
            c.ws.notice = 'Restored palette "${p.name}"';
          };
        },
      );
    },
  );
}

/// The dice button, showing a face of five. Pressing it throws the box shapes again.
Widget _colourDice(VoidCallback onTap) => IconPress(
  (k) => glyph(Shape.z(22), DicePainter(k, 5, filled: false).paint, k),
  key: const ValueKey('colour-dice'),
  tip: 'Shuffle layout',
  onTap: onTap,
  size: Shape.z(22),
  rest: WindowTokens.well,
  ink: Grey.g76,
);
