// The colour bento of the Colors shelf: virtualized sections of organic bento chunks or uniform grids.
import 'dart:math' as math;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import 'package:material_color_utilities/material_color_utilities.dart'
    show Cam16, ViewingConditions;
import 'package:naked_ui/naked_ui.dart' show NakedFocusableDetector;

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

/// One titled section inside [BentoScrollView] (Saved, In Video, Palettes, Gradients).
class BentoSection {
  const BentoSection(this.title, this.boxes, {this.count});
  final String title;
  final List<BentoBox> boxes;
  final int? count;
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

/// Splits [boxes] into palette-preserving chunks of up to ~20 items so 500+ palettes
/// pack and scroll lazily in a [SliverList.builder] while preserving the organic toybox bento look.
List<List<BentoBox>> _chunkByGroup(List<BentoBox> boxes, {int target = 20}) {
  if (boxes.length <= target + 6) return [boxes];
  final chunks = <List<BentoBox>>[];
  var current = <BentoBox>[];
  String? lastGroup;
  for (final b in boxes) {
    if (current.length >= target && b.group != lastGroup) {
      chunks.add(current);
      current = <BentoBox>[];
    }
    current.add(b);
    lastGroup = b.group;
  }
  if (current.isNotEmpty) chunks.add(current);
  return chunks;
}

/// Virtualized scroll view of color sections with scrollbar, section headers, and stable positions
/// (clicking a swatch updates only the "In Video" section and never shifts Palettes or Saved Colors).
class BentoScrollView extends StatelessWidget {
  const BentoScrollView({
    super.key,
    required this.controller,
    required this.grid,
    required this.sections,
    required this.c,
    required this.colors,
    this.commands,
  });

  final ScrollController controller;
  final bool grid;
  final List<BentoSection> sections;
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
          final cols = math.max(1, innerW ~/ Shape.z(colors.saved.tile));
          final gap = Shape.s(3);
          final unit = innerW / cols;

          Widget tile(BentoBox b) => b.grad != null
              ? _GradientTile('grad-${b.i}', b.grad!, c, colors, cmds)
              : _ColorBox(b, c, colors, cmds);

          return RawScrollbar(
            controller: controller,
            child: CustomScrollView(
              controller: controller,
              primary: false,
              slivers: [
                for (final (si, sec) in sections.indexed) ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      pad.left,
                      si == 0 ? pad.top : Shape.s(10),
                      pad.right,
                      Shape.s(4),
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Text(
                            sec.title.toUpperCase(),
                            style: TextStyles.micro(Grey.g56).copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.5,
                            ),
                          ),
                          SizedBox(width: Shape.s(5)),
                          Text(
                            '${sec.count ?? sec.boxes.length}',
                            style: TextStyles.micro(Grey.g44),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (grid)
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: pad.left),
                      sliver: SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          crossAxisSpacing: gap,
                          mainAxisSpacing: gap,
                          childAspectRatio: 1,
                        ),
                        itemCount: sec.boxes.length,
                        itemBuilder: (_, i) => tile(sec.boxes[i]),
                      ),
                    )
                  else
                    () {
                      final chunks = _chunkByGroup(sec.boxes);
                      return SliverPadding(
                        padding: EdgeInsets.symmetric(horizontal: pad.left),
                        sliver: SliverList.builder(
                          itemCount: chunks.length,
                          itemBuilder: (_, ci) => _BentoChunk(
                            boxes: chunks[ci],
                            cols: cols,
                            unit: unit,
                            gap: gap,
                            seed: colors.dice + ci * 31,
                            colors: colors,
                            tile: tile,
                          ),
                        ),
                      );
                    }(),
                ],
                SliverToBoxAdapter(child: SizedBox(height: pad.bottom)),
              ],
            ),
          );
        },
      ),
    );
  }
}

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
  const _ColorBox(this.b, this.c, this.colors, this.commands);
  final BentoBox b;
  final ShelfContext c;
  final ColorsController colors;
  final ColorCommands commands;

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
                colors.saved.colors[b.i] = Color(
                  0xFF000000 | int.parse(whole, radix: 16),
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
            final box = Container(
              decoration: BoxDecoration(
                color: col,
                borderRadius: Shape.round(_groupHovered ? 3 : 5),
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
                      borderRadius: Shape.round(5),
                      gradient: const SweepGradient(colors: _rainbow),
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
