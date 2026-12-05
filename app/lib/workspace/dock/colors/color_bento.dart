// The colour bento of the Colors shelf: virtualized sections of organic bento chunks or uniform grids.
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import 'package:material_color_utilities/material_color_utilities.dart'
    show Cam16, ViewingConditions;
import 'package:naked_ui/naked_ui.dart' show NakedFocusableDetector;

import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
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

/// One gapless Bento card inside [BentoScrollView]: a single palette (60-30-10 area ratio),
/// a gradient, or a cohesive group of swatches (In Video / Saved).
class BentoCard {
  const BentoCard(this.id, this.boxes, {this.fullWidth = false});
  final String id;
  final List<BentoBox> boxes;
  final bool fullWidth;
}

/// Squarified Treemap layout (Bruls–Huizing–van Wijk): partitions [bounds] into
/// exact, gapless rectangles whose areas match [weights] with balanced aspect ratios.
List<Rect> treemapRects(List<double> weights, Rect bounds, {int seed = 0}) {
  final n = weights.length;
  if (n == 0 || bounds.width <= 0 || bounds.height <= 0) return const [];
  if (n == 1) return [bounds];

  // Rotate item order gently on dice roll while preserving exact area ratios and zero holes.
  final order = [for (var i = 0; i < n; i++) i];
  if (seed != 0) {
    final shift = seed % n;
    order
      ..clear()
      ..addAll([for (var i = 0; i < n; i++) (i + shift) % n]);
  }

  final totalWeight = weights.fold(0.0, (a, w) => a + math.max(0.05, w));
  final totalArea = bounds.width * bounds.height;
  final areas = [
    for (final idx in order)
      math.max(0.05, weights[idx]) / totalWeight * totalArea,
  ];

  double worst(List<double> row, double side) {
    if (row.isEmpty || side <= 0) return double.infinity;
    final s = row.fold(0.0, (a, b) => a + b);
    if (s <= 0) return double.infinity;
    var hi = 0.0;
    for (final a in row) {
      if (a <= 0) continue;
      final r1 = (side * side * a) / (s * s);
      final r2 = (s * s) / (side * side * a);
      final ratio = math.max(r1, r2);
      if (ratio > hi) hi = ratio;
    }
    return hi;
  }

  final placed = List<Rect>.filled(n, Rect.zero);
  var rem = bounds;
  var i = 0;
  var flipFirst = (seed & 1) == 1;

  while (i < n && rem.width > 0.5 && rem.height > 0.5) {
    final horizontalStrip = flipFirst
        ? rem.height >= rem.width
        : rem.width >= rem.height;
    flipFirst = false;
    final side = horizontalStrip ? rem.height : rem.width;
    final rowIdx = <int>[order[i]];
    final rowArea = <double>[areas[i]];
    i++;
    while (i < n) {
      final cand = [...rowArea, areas[i]];
      if (worst(cand, side) <= worst(rowArea, side)) {
        rowIdx.add(order[i]);
        rowArea.add(areas[i]);
        i++;
      } else {
        break;
      }
    }
    final stripArea = rowArea.fold(0.0, (a, b) => a + b);
    final thickness = side > 0 ? stripArea / side : 0.0;
    if (horizontalStrip) {
      final w = i >= n ? rem.width : thickness.clamp(0.0, rem.width);
      var y = rem.top;
      for (var k = 0; k < rowIdx.length; k++) {
        final h = k == rowIdx.length - 1
            ? (rem.bottom - y)
            : (w > 0 ? rowArea[k] / w : 0.0).clamp(0.0, rem.bottom - y);
        placed[rowIdx[k]] = Rect.fromLTWH(rem.left, y, w, h);
        y += h;
      }
      rem = Rect.fromLTRB(rem.left + w, rem.top, rem.right, rem.bottom);
    } else {
      final h = i >= n ? rem.height : thickness.clamp(0.0, rem.height);
      var x = rem.left;
      for (var k = 0; k < rowIdx.length; k++) {
        final w = k == rowIdx.length - 1
            ? (rem.right - x)
            : (h > 0 ? rowArea[k] / h : 0.0).clamp(0.0, rem.right - x);
        placed[rowIdx[k]] = Rect.fromLTWH(x, rem.top, w, h);
        x += w;
      }
      rem = Rect.fromLTRB(rem.left, rem.top + h, rem.right, rem.bottom);
    }
  }
  return placed;
}

/// Virtualized scroll view of gapless Color Bento cards (default) or uniform swatch tiles.
class BentoScrollView extends StatelessWidget {
  const BentoScrollView({
    super.key,
    required this.controller,
    required this.grid,
    required this.cards,
    required this.c,
    required this.colors,
    this.commands,
  });

  final ScrollController controller;
  final bool grid;
  final List<BentoCard> cards;
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands? commands;

  @override
  Widget build(BuildContext context) {
    final cmds = commands ?? ColorCommands(c, colors);
    final pad = EdgeInsets.fromLTRB(
      WindowTokens.inset,
      Shape.s(6),
      WindowTokens.inset,
      WindowTokens.inset,
    );
    return ContextMenu(
      key: colors.boxMenu,
      child: LayoutBuilder(
        builder: (context, box) {
          final innerW = math.max(40.0, box.maxWidth - pad.horizontal);
          final gap = Shape.s(5);

          Widget tile(BentoBox b, {double radius = 3}) => b.grad != null
              ? _GradientTile(
                  'grad-${b.i}',
                  b.grad!,
                  c,
                  colors,
                  cmds,
                  radius: radius,
                )
              : _ColorBox(b, c, colors, cmds, radius: radius);

          if (grid) {
            final flat = [for (final card in cards) ...card.boxes];
            final cols = math.max(1, innerW ~/ Shape.z(colors.saved.tile));
            final g = Shape.s(3);
            return RawScrollbar(
              controller: controller,
              child: CustomScrollView(
                controller: controller,
                primary: false,
                slivers: [
                  SliverPadding(
                    padding: pad,
                    sliver: SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        crossAxisSpacing: g,
                        mainAxisSpacing: g,
                        childAspectRatio: 1,
                      ),
                      itemCount: flat.length,
                      itemBuilder: (_, i) => tile(flat[i], radius: 4),
                    ),
                  ),
                ],
              ),
            );
          }

          // Bento mode: full-width cards (e.g. In Video / Saved swatch tray) sit cleanly
          // above a crisp multi-column grid of gapless 60-30-10 Bento cards (Palettes & Gradients).
          final fullCards = [
            for (final card in cards)
              if (card.fullWidth) card,
          ];
          final gridCards = [
            for (final card in cards)
              if (!card.fullWidth) card,
          ];
          // Tile slider scales Bento card width cleanly (default tile=32 -> ~102px -> 2 cols at 230px).
          final targetCardW = Shape.z((colors.saved.tile * 3.1).clamp(78, 170));
          final cols = math.max(
            1,
            ((innerW + gap) / (targetCardW + gap)).floor().clamp(1, 5),
          );

          return RawScrollbar(
            controller: controller,
            child: CustomScrollView(
              controller: controller,
              primary: false,
              slivers: [
                if (fullCards.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      pad.left,
                      pad.top,
                      pad.right,
                      gridCards.isEmpty ? pad.bottom : gap,
                    ),
                    sliver: SliverList.separated(
                      itemCount: fullCards.length,
                      separatorBuilder: (_, _) => SizedBox(height: gap),
                      itemBuilder: (_, i) {
                        final card = fullCards[i];
                        final count = card.boxes.length;
                        final h = Shape.z(
                          count <= 4 ? 54 : (count <= 10 ? 74 : 104),
                        );
                        return SizedBox(
                          height: h,
                          child: _TreemapBentoCard(
                            card: card,
                            seed: colors.dice + i * 17,
                            tile: tile,
                          ),
                        );
                      },
                    ),
                  ),
                if (gridCards.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      pad.left,
                      fullCards.isEmpty ? pad.top : 0,
                      pad.right,
                      pad.bottom,
                    ),
                    sliver: SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: cols,
                        crossAxisSpacing: gap,
                        mainAxisSpacing: gap,
                        childAspectRatio: 1.48,
                      ),
                      itemCount: gridCards.length,
                      itemBuilder: (_, i) => _TreemapBentoCard(
                        card: gridCards[i],
                        seed: colors.dice + i * 13,
                        tile: tile,
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// One gapless Bento rectangle: outer 8px rounded frame, crisp 2px inner slits, 3px inner corners.
class _TreemapBentoCard extends StatelessWidget {
  const _TreemapBentoCard({
    required this.card,
    required this.seed,
    required this.tile,
  });

  final BentoCard card;
  final int seed;
  final Widget Function(BentoBox, {double radius}) tile;

  @override
  Widget build(BuildContext context) {
    final boxes = card.boxes;
    if (boxes.isEmpty) return const SizedBox.shrink();
    if (boxes.length == 1) {
      return ClipRRect(
        borderRadius: Shape.round(8),
        child: tile(boxes.first, radius: 8),
      );
    }
    return ClipRRect(
      borderRadius: Shape.round(8),
      child: LayoutBuilder(
        builder: (_, box) {
          final w = box.maxWidth, h = box.maxHeight;
          final rects = treemapRects(
            [for (final b in boxes) b.weight],
            Rect.fromLTWH(0, 0, w, h),
            seed: seed,
          );
          final slit = Shape.s(2);
          final half = slit * 0.5;
          return Stack(
            children: [
              for (var i = 0; i < boxes.length; i++)
                () {
                  final r = rects[i];
                  final l = r.left > 0.5 ? r.left + half : 0.0;
                  final t = r.top > 0.5 ? r.top + half : 0.0;
                  final rr = r.right < w - 0.5 ? r.right - half : w;
                  final b = r.bottom < h - 0.5 ? r.bottom - half : h;
                  return Positioned(
                    key: ValueKey('${boxes[i].group}-${boxes[i].i}'),
                    left: l,
                    top: t,
                    width: math.max(1.0, rr - l),
                    height: math.max(1.0, b - t),
                    child: tile(boxes[i], radius: 3),
                  );
                }(),
            ],
          );
        },
      ),
    );
  }
}

/// Where each box lies, in grid cells, as (x, y, width, height).
/// Delegates to the shared [bentoPack] in grid_columns.dart.
List<(int, int, int, int)> _packed(List<BentoBox> boxes, int cols, int seed) =>
    bentoPack([for (final b in boxes) b._item], cols, seed);

class _BentoChunk extends StatelessWidget {
  const _BentoChunk({
    required this.boxes,
    required this.cols,
    required this.unit,
    required this.gap,
    required this.seed,
    required this.colors,
    required this.tile,
  });
  final List<BentoBox> boxes;
  final int cols, seed;
  final double unit, gap;
  final ColorsController colors;
  final Widget Function(BentoBox) tile;

  @override
  Widget build(BuildContext context) {
    final key =
        '$cols/$seed/${[for (final b in boxes) '${b.group}.${b.i}.${b.weight.toStringAsFixed(2)}'].join(',')}';
    final cached = colors.laidChunks[key];
    final laid = cached ?? _packed(boxes, cols, seed);
    if (cached == null) {
      if (colors.laidChunks.length > 256) colors.laidChunks.clear();
      colors.laidChunks[key] = laid;
    }
    final rows = laid.fold(0, (a, l) => math.max(a, l.$2 + l.$4));
    return SizedBox(
      height: rows * unit,
      child: Stack(
        children: [
          for (final (k, b) in boxes.indexed)
            Positioned(
              key: ValueKey('${b.group}-${b.i}'),
              left: laid[k].$1 * unit,
              top: laid[k].$2 * unit,
              width: math.max(1.0, laid[k].$3 * unit - gap),
              height: math.max(1.0, laid[k].$4 * unit - gap),
              child: tile(b),
            ),
        ],
      ),
    );
  }
}

/// Standalone bento widget kept for direct callers/tests.
class Bento extends StatelessWidget {
  const Bento(
    this.boxes,
    this.c,
    this.colors, {
    super.key,
    this.grid = false,
    this.commands,
  });

  final bool grid;
  final List<BentoBox> boxes;
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands? commands;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final cols = math.max(1, box.maxWidth ~/ Shape.z(colors.saved.tile)),
          unit = box.maxWidth / cols,
          gap = Shape.s(3),
          cmds = commands ?? ColorCommands(c, colors);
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
              for (final b in boxes)
                SizedBox(width: unit - gap, height: unit - gap, child: tile(b)),
            ],
          ),
        );
      }
      return ContextMenu(
        key: colors.boxMenu,
        child: _BentoChunk(
          boxes: boxes,
          cols: cols,
          unit: unit,
          gap: gap,
          seed: colors.dice,
          colors: colors,
          tile: tile,
        ),
      );
    },
  );
}

/// A color's box. Listens selectively to [colors.hovered] so moving the pointer only rebuilds
/// the previous and next hovered palette group (never all 2,500 boxes at once).
class _ColorBox extends StatefulWidget {
  const _ColorBox(
    this.b,
    this.c,
    this.colors,
    this.commands, {
    this.radius = 5,
  });
  final BentoBox b;
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands commands;
  final double radius;

  @override
  State<_ColorBox> createState() => _ColorBoxState();
}

class _ColorBoxState extends State<_ColorBox> {
  late bool _groupHovered = widget.colors.hovered.value == widget.b.group;

  void _syncHover() {
    final next = widget.colors.hovered.value == widget.b.group;
    if (next != _groupHovered && mounted) {
      setState(() => _groupHovered = next);
    }
  }

  @override
  void initState() {
    super.initState();
    widget.colors.hovered.addListener(_syncHover);
  }

  @override
  void didUpdateWidget(_ColorBox old) {
    super.didUpdateWidget(old);
    if (old.colors != widget.colors) {
      old.colors.hovered.removeListener(_syncHover);
      widget.colors.hovered.addListener(_syncHover);
    }
    _groupHovered = widget.colors.hovered.value == widget.b.group;
  }

  @override
  void dispose() {
    widget.colors.hovered.removeListener(_syncHover);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.b, c = widget.c, colors = widget.colors;
    final commands = widget.commands;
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
                colors.saved.colors[b.i] = colorOfRgb(
                  int.parse(whole, radix: 16),
                );
                colors.saved.keep();
              });
            }),
          if (hasExtra) const ContextMenuItem.rule(),
          if (own) ...[
            ContextMenuItem(
              'Replace with ${hexOfColor(colors.wheelColor.value.toColor())}',
              () => c.set(() {
                if (b.i >= 0 && b.i < colors.saved.colors.length) {
                  colors.saved.colors[b.i] = colors.wheelColor.value.toColor();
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
          builder: (context, _) {
            final r = widget.radius;
            final box = Container(
              decoration: BoxDecoration(
                color: col,
                borderRadius: Shape.round(
                  _groupHovered ? math.max(2, r - 1) : r,
                ),
                border:
                    colors.wheelFrom ==
                        hexOfColor(col).substring(1).toLowerCase()
                    ? Border.all(color: Grey.g95, width: 2)
                    : null,
              ),
            );
            return !_groupHovered
                ? box
                : Container(
                    key: const ValueKey('colour-rim'),
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      borderRadius: Shape.round(r),
                      gradient: const SweepGradient(
                        colors: WindowTokens.spectrum,
                      ),
                    ),
                    child: box,
                  );
          },
        ),
      ),
    );
  }
}

/// A gradient as a small tile. Its name shows only on hover, like a swatch's,
/// because the user looks for the colors and the tiles stay a compact block however many are saved.
class _GradientTile extends StatelessWidget {
  const _GradientTile(
    this.id,
    this.g,
    this.c,
    this.colors,
    this.commands, {
    this.radius = 5,
  });
  final String id;
  final ShelfGradient g;
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands commands;
  final double radius;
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
          onTap: () => commands.putGradient(g.colors, g.blend, g.at),
          builder: (context, h) => Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: look, stops: at),
              borderRadius: Shape.round(radius),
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

/// The stops for a gradient's preview on the shelf, mixed as the engine will mix it.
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
