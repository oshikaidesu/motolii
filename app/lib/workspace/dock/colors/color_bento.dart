// The colour bento of the Colors shelf: boxes of colours and gradients.
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import 'package:material_color_utilities/material_color_utilities.dart'
    show Cam16, ViewingConditions;
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:naked_ui/naked_ui.dart' show NakedFocusableDetector;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/context_menu.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/grid_columns.dart' show BentoItem, bentoPack;
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';

/// One box of the color bento: a color or a gradient.
/// It belongs to a group: the project's colors, the user's own, a palette or the gradients.
/// [weight] is how much of the picture the box covers compared with the others of its group, where 1 is the same as each.
class BentoBox {
  const BentoBox(this.group, this.i, this.weight, {this.colour, this.grad});
  final String group;
  final int i;
  final double weight;
  final Color? colour;
  final ShelfGradient? grad;

  BentoItem get _item => BentoItem(group, i, weight, wide: grad != null);
}

const _rainbow = [
  Color(0xFFFF3B30),
  Color(0xFFFF9500),
  Color(0xFFFFCC00),
  Color(0xFF34C759),
  Color(0xFF00C7BE),
  Color(0xFF007AFF),
  Color(0xFFAF52DE),
  Color(0xFFFF3B30),
];

/// Where each box lies, in grid cells, as (x, y, width, height).
/// Delegates to the shared [bentoPack] in grid_columns.dart.
List<(int, int, int, int)> _packed(List<BentoBox> boxes, int cols, int seed) =>
    bentoPack([for (final b in boxes) b._item], cols, seed);

/// The colors as a bento of boxes of many sizes, wide and tall, packed with no holes.
/// As many boxes fit in a row as the shelf is wide. A poster's colors take the space they cover, so the boxes are not all squares.
/// The dice throws the shapes again. Boxes move to their new place quickly and without overshooting
/// (AnimatedPositioned with easeOutCubic).
class Bento extends StatelessWidget {
  const Bento(
    this.boxes,
    this.c,
    this.colors, {
    super.key,
    this.grid = false,
    this.commands,
  });

  /// Whether to show a uniform grid instead of mixed-size bento.
  final bool grid;

  /// The boxes, in the order they are packed.
  final List<BentoBox> boxes;
  final ShelfContext c;

  /// What the shelf keeps between builds: the box size, the dice, the last layout and the boxes' menu.
  final ColorsController colors;

  /// Shared command instance held by [ColorsShelf] state.
  final ColorCommands? commands;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final cols = math.max(1, box.maxWidth ~/ Shape.z(colors.saved.tile)),
          unit = box.maxWidth / cols,
          all = boxes;
      final gap = Shape.s(3);
      final cmds = commands ?? ColorCommands(c, colors);

      Widget tile(BentoBox b) => b.grad != null
          ? _GradientTile('grad-${b.i}', b.grad!, c, colors, cmds)
          : _ColorBox(b, c, colors, cmds);

      if (grid) {
        return ContextMenu(
          key: colors.boxMenu,
          child: Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (final b in all)
                SizedBox(width: unit - gap, height: unit - gap, child: tile(b)),
            ],
          ),
        );
      }

      final key =
          '$cols/${colors.dice}/${[for (final b in all) '${b.group}.${b.i}.${b.weight.toStringAsFixed(2)}'].join(',')}';
      final laid = colors.laid?.$1 == key
              ? colors.laid!.$2
              : _packed(all, cols, colors.dice),
          moved = colors.laid?.$1 != key;
      colors.laid = (key, laid);
      final rows = laid.fold(0, (a, l) => math.max(a, l.$2 + l.$4));
      return ContextMenu(
        key: colors.boxMenu,
        child: SizedBox(
          height: rows * unit,
          child: Stack(
            children: [
              for (final (k, b) in all.indexed)
                AnimatedPositioned(
                  key: ValueKey('${b.group}-${b.i}'),
                  duration: moved
                      ? const Duration(milliseconds: 200)
                      : Duration.zero,
                  curve: Curves.easeOutCubic,
                  left: laid[k].$1 * unit,
                  top: laid[k].$2 * unit,
                  width: laid[k].$3 * unit - gap,
                  height: laid[k].$4 * unit - gap,
                  child: tile(b),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// A color's box. Pressing it applies the color, or sets the selected stop while a gradient is the target.
/// Hovering it draws a rim around its group and shows the group in the shelf footer.
/// For the user's own colors, the right-click menu replaces or deletes it.
class _ColorBox extends StatelessWidget {
  const _ColorBox(this.b, this.c, this.colors, this.commands);
  final BentoBox b;
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands commands;
  @override
  Widget build(BuildContext context) {
    final col = b.colour!,
        own = b.group == 'mine',
        pal = colors.saved.allPalettes
            .where((p) => p.id == b.group)
            .firstOrNull;
    final hasExtra = own || (pal != null && pal.saved);
    return GestureDetector(
      key: ValueKey('colour-box-${b.group}-${b.i}'),
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: (d) {
        final items = [
          ContextMenuItem(
            'Copy ${hexOfColor(col)}',
            () => Clipboard.setData(ClipboardData(text: hexOfColor(col))),
          ),
          if (own)
            ContextMenuItem('Paste', () async {
              final data = await Clipboard.getData(Clipboard.kTextPlain);
              final hex = (data?.text ?? '').trim().replaceFirst('#', '');
              final whole = hex.length == 3
                  ? [for (final k in hex.split('')) '$k$k'].join()
                  : hex;
              if (whole.length != 6 || int.tryParse(whole, radix: 16) == null) {
                return;
              }
              if (b.i < 0 || b.i >= colors.saved.colors.length) return;
              c.set(() {
                colors.saved.colors[b.i] = Color(
                  0xFF000000 | int.parse(whole, radix: 16),
                );
                colors.saved.keep();
              });
            }),
          if (hasExtra) const ContextMenuItem.rule(),
          if (own) ...[
            ContextMenuItem(
              'Replace with ${hexOfColor(colors.wheelColor.toColor())}',
              () => c.set(() {
                if (b.i >= 0 && b.i < colors.saved.colors.length) {
                  colors.saved.colors[b.i] = colors.wheelColor.toColor();
                  colors.saved.keep();
                }
              }),
            ),
            ContextMenuItem(
              'Delete',
              () => c.set(() {
                if (b.i >= 0 && b.i < colors.saved.colors.length) {
                  colors.saved.colors.removeAt(b.i);
                  colors.saved.keep();
                }
              }),
            ),
          ],
          if (pal != null && pal.saved)
            ContextMenuItem(
              'Delete this palette',
              () => c.set(() {
                colors.saved.palettes.remove(pal);
                colors.paletteShown.value = colors.palettePressed = null;
                colors.hovered.value = null;
                colors.saved.keep();
              }),
            ),
        ];
        if (items.isEmpty) return;
        final box =
            colors.boxMenu.currentContext?.findRenderObject() as RenderBox?;
        colors.boxMenu.currentState?.show(
          box?.globalToLocal(d.globalPosition) ?? Offset.zero,
          items,
        );
      },
      child: NakedFocusableDetector(
        canRequestFocus: false,
        onHoverChange: (on) {
          colors.paletteShown.value = on ? b.group : colors.palettePressed;
          colors.hovered.value = on ? b.group : null;
        },
        child: Pressable(
          onTap: () {
            colors.paletteShown.value = colors.palettePressed = b.group;
            commands.takeColor(col);
          },
          builder: (context, _) => ValueListenableBuilder<String?>(
            valueListenable: colors.hovered,
            builder: (context, over, _) {
              // Hovering a box puts a rainbow rim around each box of its palette, so the palette is seen whole. The other boxes are not darkened.
              final box = Container(
                decoration: BoxDecoration(
                  color: col,
                  borderRadius: Shape.round(over == b.group ? 3 : 5),
                  border:
                      colors.wheelFrom ==
                          hexOfColor(col).substring(1).toLowerCase()
                      ? Border.all(color: Grey.g95, width: 2)
                      : null,
                ),
              );
              return over != b.group
                  ? box
                  : Container(
                      key: const ValueKey('colour-rim'),
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        borderRadius: Shape.round(5),
                        gradient: const SweepGradient(colors: _rainbow),
                      ),
                      child: box,
                    );
            },
          ),
        ),
      ),
    );
  }
}

/// A gradient as a small tile. Its name shows only on hover, like a swatch's,
/// because the user looks for the colors and the tiles stay a compact block however many are saved.
class _GradientTile extends StatelessWidget {
  const _GradientTile(this.id, this.g, this.c, this.colors, this.commands);
  final String id;
  final ShelfGradient g;
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands commands;
  @override
  Widget build(BuildContext context) {
    final word = [
      for (final k in g.colors) hexOfColor(k).substring(1).toLowerCase(),
    ].join(' ');
    final (look, at) = _previewOf(g.colors, g.blend, g.at);
    return Semantics(
      label: g.name,
      child: GestureDetector(
        key: ValueKey('colour-$id'),
        behavior: HitTestBehavior.opaque,
        onSecondaryTapDown: !g.saved
            ? null
            : (d) {
                // The menu of the user's own gradient, which can be deleted like the user's own colors.
                final box =
                    colors.boxMenu.currentContext?.findRenderObject()
                        as RenderBox?;
                colors.boxMenu.currentState?.show(
                  box?.globalToLocal(d.globalPosition) ?? Offset.zero,
                  [
                    ContextMenuItem(
                      'Delete this gradient',
                      () => c.set(() {
                        colors.saved.gradients.remove(g);
                        colors.saved.keep();
                      }),
                    ),
                  ],
                );
              },
        child: Pressable(
          onTap: () => commands.putGradient(
            g.colors,
            g.blend,
            g.at,
          ), // Applies it with the stop positions and blend it was saved with.
          builder: (context, h) => Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: look, stops: at),
              borderRadius: Shape.round(5),
              border: colors.wheelFrom == word
                  ? Border.all(color: Grey.g95, width: 2)
                  : (h ? Border.all(color: Grey.g76) : null),
            ),
          ),
        ),
      ),
    );
  }
}

/// The stops for a gradient's preview on the shelf, mixed as the engine will mix it. OKLab is drawn with CAM16, the nearest perceptual mix Flutter has.
(List<Color>, List<double>?) _previewOf(
  List<Color> cs,
  String blend, [
  List<double>? at,
]) => at != null && blend == 'rgb'
    ? (cs, at)
    : switch (blend) {
        'steps' => (
          [
            for (final c in cs) ...[c, c],
          ],
          [
            for (var i = 0; i < cs.length; i++) ...[
              i / cs.length,
              (i + 1) / cs.length,
            ],
          ],
        ),
        'hue' => (
          [
            for (var i = 0; i < cs.length - 1; i++)
              for (var k = 0; k < 6; k++)
                HSVColor.lerp(
                  HSVColor.fromColor(cs[i]),
                  HSVColor.fromColor(cs[i + 1]),
                  k / 6,
                )!.toColor(),
            cs.last,
          ],
          null,
        ),
        'oklab' => (_stopsOf(cs, true), null),
        _ => (cs, null),
      };

// ---- Gradient mixing in CAM16-UCS (from Google's material_color_utilities). This color space is close to how an eye mixes
// colors, so the middle of two colors looks as expected. The ramp the engine draws mixes plainly, so the middle is
// supplied as extra stops laid in that space, a few between each pair.
List<Color> _stopsOf(List<Color> cs, bool smooth) {
  if (!smooth || cs.length < 2) return cs;
  final out = <Color>[];
  for (var i = 0; i < cs.length - 1; i++) {
    final a = Cam16.fromInt(cs[i].toARGB32()),
        b = Cam16.fromInt(cs[i + 1].toARGB32());
    for (var k = 0; k < 5; k++) {
      final t = k / 5;
      out.add(
        k == 0
            ? cs[i]
            : Color(
                Cam16.fromUcs(
                  a.jstar + (b.jstar - a.jstar) * t,
                  a.astar + (b.astar - a.astar) * t,
                  a.bstar + (b.bstar - a.bstar) * t,
                ).viewed(ViewingConditions.sRgb),
              ),
      );
    }
  }
  return out..add(cs.last);
}
