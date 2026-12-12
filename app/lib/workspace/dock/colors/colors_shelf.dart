// The Colors shelf (pop palettes, a swatch field, saved gradients).
import 'package:motolii/workspace/dock/colors/color_saved_bar.dart';

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/cards/text/text_ranges.dart'
    show labelForClass;
import 'package:motolii/skin/hex_color.dart' show colorOfHex, hexOfColor;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/host_platform.dart' show hostIsMacOS;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, IconPress, Segmented;
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/colors/color_bento.dart';
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/color_wheel.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/gradient_stops.dart';
import 'package:motolii/workspace/dock/colors/hex_field.dart';
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show drawnTime;
import 'package:motolii/workspace/state/layers/layer_edits.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';

/// The Colors shelf. It stays small however many colors are saved, and one press applies a color. From the top it shows:
/// - the target in one line;
/// - the current color with its square, a full-width hue bar and its hex code picker;
/// - every palette as a small card of stripes, side by side in rows, where a press on a stripe takes that color
///   (as the palette cards of Coolors, Adobe Color and Canva);
/// - the gradients as small tiles.
class ColorsShelf extends StatefulWidget {
  const ColorsShelf(this.c, this.colors, {super.key});
  final ShelfContext c;

  /// What the shelf keeps between builds: the color on the picker, the stop it edits, the user's saved colors.
  final ColorsController colors;

  @override
  State<ColorsShelf> createState() => _ColorsShelfState();
}

class _ColorsShelfState extends State<ColorsShelf> {
  late final ColorCommands _commands = ColorCommands(widget.c, widget.colors);
  final _scroll = ScrollController();

  ShelfContext get c => widget.c;
  ColorsController get colors => widget.colors;

  @override
  void didUpdateWidget(ColorsShelf oldWidget) {
    super.didUpdateWidget(oldWidget);
    _commands.sync(widget.c, widget.colors);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _commands.dispose();
    super.dispose();
  }

  /// The layer a color goes to and the name of the property. The layer is null for the next layer drawn.
  (int?, String) _target(ColorCommands commands) {
    final t = commands.colored, aim = c.ws.aim ?? 'fill';
    return (
      t ?? (ColorCommands.acceptsColorProp('stage', aim) ? 0 : null),
      aim,
    );
  }

  @override
  Widget build(BuildContext context) {
    // A colour is a word of its layer: built again when a word or the selection changes, not for a number.
    WorkspaceScope.of(context, {
      WorkspaceAspect.picked,
      WorkspaceAspect.structure,
    });
    colors.saved.read();
    final commands = _commands;
    final usedCount = <Color, int>{};
    for (final col in usedColors(c.ws).values) {
      usedCount[col] = (usedCount[col] ?? 0) + 1; // Layers using this color: roughly how much of the picture it covers.
    }
    final used = usedCount.keys.toList();
    final (t, name) = _target(commands);
    final word = t == null
        ? (name == 'stroke' ? c.ws.edge : c.ws.ink)
        : layerWord(c.ws, t, name);
    final stops = stopsIn(word),
        gradient = stops.length > 1,
        isStroke = name == 'stroke' || name.endsWith(':stroke'),
        allowsGradient = commands.allowsGradient,
        none = isStroke ? word.isEmpty : word == 'none';
    final targetKey = '$t:${c.ws.selected}:$name';
    if (targetKey != colors.stopTarget) {
      final switched = colors.stopTarget.isNotEmpty;
      colors.stopTarget = targetKey;
      colors.stopPicked = false;
      c.mem.trouble.remove('fill');
      if (switched && colors.pickedBox.value != null) {
        final prevBox = colors.pickedBox.value;
        final ctrl = colors;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ctrl != widget.colors || ctrl.isDisposed) return;
          if (ctrl.stopTarget == targetKey && ctrl.pickedBox.value == prevBox) {
            ctrl.pickedBox.value = null;
          }
        });
      }
    } else if (!gradient) {
      colors.stopPicked = false;
    }
    if (colors.stop >= stops.length) colors.stop = 0;
    // The picker follows the target (or selected stop) when it changes externally, not mid-drag.
    // Defer the ValueNotifier write past build() so descendant ValueListenableBuilders never throw markNeedsBuild during build.
    if (!colors.wheelHeld && word != colors.wheelFrom) {
      colors.wheelFrom = word;
      HSVColor? nextHsv;
      if (gradient) {
        nextHsv = HSVColor.fromColor(
          stops[colors.stop].$1.withValues(alpha: 1),
        );
      } else if (colorOfHex(word.split(' ').first.split('@').first)
          case final col?) {
        nextHsv = HSVColor.fromColor(col);
      }
      if (nextHsv case final hsv?) {
        final ctrl = colors;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || ctrl != widget.colors || ctrl.isDisposed) return;
          if (!ctrl.wheelHeld && ctrl.wheelFrom == word) {
            ctrl.wheelColor.value = hsv;
          }
        });
      }
    }
    String hexOf(Color col) => hexOfColor(col, hash: false, upper: false);
    final whom = t == null
        ? 'new layers'
        : t == 0
        ? 'the stage'
        : (c.ws.layer?.name ?? 'selected layer');
    final q = c.query.trim().toLowerCase();
    final asciiQ = q.runes.every((r) => r < 128);
    bool matchColorWords(String name, String moods) {
      if (q.isEmpty) return true;
      final hay = '${name.toLowerCase()} $moods';
      for (final w in q.split(RegExp(r'\s+'))) {
        if (w.isEmpty) continue;
        final bare = w.startsWith('#') ? w.substring(1) : w;
        if (bare.isNotEmpty && !hay.contains(bare)) return false;
      }
      return true;
    }

    var pals = colors.saved.allPalettes.toList();
    if (q.isNotEmpty) {
      final palMoods = {
        for (final p in colors.saved.allPalettes) p.id: _colorMoods(p.colors),
      };
      pals = [
        for (final p in colors.saved.allPalettes)
          if (matchColorWords(p.name, palMoods[p.id]!)) p,
      ];
      if (pals.isEmpty || (q.length >= 2 && pals.length < 4)) {
        final seenIds = {for (final p in pals) p.id};
        final near = c.near(
          [
            for (final p in colors.saved.allPalettes)
              if (!seenIds.contains(p.id)) (p.id, p.name, palMoods[p.id]!),
          ],
          least: asciiQ ? (pals.isEmpty ? 55 : 70) : 0,
          limit: 16,
        );
        pals = [
          ...pals,
          for (final id in near)
            ...colors.saved.allPalettes.where((p) => p.id == id).take(1),
        ];
      }
    }
    var grads = [
      for (final (i, g) in colors.saved.allGradients.indexed) (i, g),
    ];
    if (q.isNotEmpty) {
      final gradMoods = [
        for (final g in colors.saved.allGradients) _colorMoods(g.colors),
      ];
      grads = [
        for (final (i, g) in colors.saved.allGradients.indexed)
          if (matchColorWords(g.name, gradMoods[i])) (i, g),
      ];
      if (grads.isEmpty || (q.length >= 2 && grads.length < 4)) {
        final seenIdx = {for (final (i, _) in grads) i};
        final near = c.near(
          [
            for (final (i, g) in colors.saved.allGradients.indexed)
              if (!seenIdx.contains(i)) ('$i', g.name, gradMoods[i]),
          ],
          least: asciiQ ? (grads.isEmpty ? 55 : 70) : 0,
          limit: 12,
        );
        grads = [
          ...grads,
          for (final id in near)
            if (int.tryParse(id) case final i?
                when i >= 0 && i < colors.saved.allGradients.length)
              (i, colors.saved.allGradients[i]),
        ];
      }
    }
    final fallbackLayer = t == null && c.ws.selected != null
        ? (c.ws.layer?.name ?? 'Selected layer')
        : null;
    final selId = c.ws.selected;
    final selKind = selId != null && !soundLayer(c.ws, selId)
        ? layerWord(c.ws, selId, 'kind')
        : '';
    final canToggleFillStroke =
        selId != null &&
        ColorCommands.acceptsColorProp(selKind, 'fill') &&
        ColorCommands.acceptsColorProp(selKind, 'stroke') &&
        (name == 'fill' || name == 'stroke');
    final strokeWidthZero =
        name == 'stroke' &&
        t != null &&
        (layerValue(c.ws, t, 'stroke_width', drawnTime(c.ws)) ?? 0) <= 0;
    final propLabel = name == 'fill'
        ? 'fill'
        : isStroke
        ? 'stroke'
        : name.replaceAll('_', ' ');
    void to(HSVColor v) {
      // The square or the hue moved: update the color, or the selected stop's color.
      colors.pickedBox.value = null;
      colors.wheelColor.value = v;
      if (!gradient) return commands.fill(hexOf(v.toColor()));
      final next = [...stops];
      next[colors.stop] = (
        v.toColor().withValues(alpha: stops[colors.stop].$1.a),
        stops[colors.stop].$2,
      );
      commands.fill(wordOfStops(next));
    }

    // The paint type tabs and Figma. Switching a color to a gradient fades it to clear
    // Switching a gradient to a color keeps the selected stop's color.
    Widget kind(String label, bool on, VoidCallback go) => Chip(
      key: ValueKey('colour-kind-$label'),
      label: label,
      on: on,
      onTap: on ? null : go,
    );
    // Two blocks. The top stays in place: the target, the paint type and the wheel. Only the saved colors below scroll,
    // so + and the dice stay within reach. Saved colors sit under the picker, as in Procreate's Color Panel and in Figma.
    final top = Padding(
      padding: EdgeInsets.fromLTRB(
        WindowTokens.inset,
        Shape.s(6),
        WindowTokens.inset,
        Shape.s(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: ListenableBuilder(
                  // When letters or a composite character class are scoped in text, only those are colored.
                  listenable: Listenable.merge([wordsPicked, textClassPicked]),
                  builder: (context, _) {
                    final at = name == 'fill'
                        ? commands.lettersPicked(t)
                        : null;
                    final cls = name == 'fill' ? commands.classPicked(t) : null;
                    final runes = at == null || t == null
                        ? const <int>[]
                        : layerWord(c.ws, t, 'text').runes.toList();
                    final start = at == null
                        ? 0
                        : at.start.clamp(0, runes.length);
                    final end = at == null
                        ? 0
                        : (at.start + at.count).clamp(start, runes.length);
                    final who = at != null && end > start
                        ? '“${String.fromCharCodes(runes.sublist(start, end))}” in $whom'
                        : (cls != null
                              ? '${labelForClass(cls)} in $whom'
                              : whom);
                    return Text(
                      '${name == 'fill'
                          ? 'Fill'
                          : isStroke
                          ? 'Stroke'
                          : name[0].toUpperCase() + name.substring(1)} of $who',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.name(Grey.g91)
                          .copyWith(fontWeight: FontWeight.w600),
                    );
                  },
                ),
              ),
              if (canToggleFillStroke) ...[
                SizedBox(width: Shape.s(6)),
                Segmented(
                  key: const ValueKey('colour-aim-toggle'),
                  items: const ['Fill', 'Stroke'],
                  itemKeys: const [
                    ValueKey('colour-aim-fill'),
                    ValueKey('colour-aim-stroke'),
                  ],
                  index: isStroke ? 1 : 0,
                  subtle: true,
                  compact: true,
                  expand: false,
                  onChanged: (i) => c.ws.aim = i == 1 ? 'stroke' : 'fill',
                ),
              ],
              if (hostIsMacOS) ...[
                SizedBox(width: Shape.s(6)),
                IconPress(
                  (col) =>
                      glyph(13, (cv, s) => _drawEyedropper(cv, s, col), col),
                  key: const ValueKey('colour-sample'),
                  tip: 'Eyedropper',
                  onTap: () => commands.sample(),
                  size: Shape.z(22),
                  rest: WindowTokens.well,
                  ink: Grey.g76,
                ),
              ],
            ],
          ),
          if (strokeWidthZero)
            Padding(
              padding: EdgeInsets.only(top: Shape.s(2)),
              child: Text(
                'Stroke width is 0 — picking a color sets width to 6',
                key: const ValueKey('colour-stroke-width-hint'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(Grey.g63),
              ),
            ),
          if (fallbackLayer != null)
            Padding(
              padding: EdgeInsets.only(top: Shape.s(2)),
              child: Text(
                '$fallbackLayer has no $propLabel — editing new layers',
                key: const ValueKey('colour-fallback-hint'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(Grey.g63),
              ),
            ),
          if (c.mem.trouble['fill'] case final why?)
            Padding(
              padding: EdgeInsets.only(top: Shape.s(4)),
              child: Text(
                why.split(':').first,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.label(WindowTokens.alert),
              ),
            ),
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              kind('Solid', !gradient && !none, () {
                colors.stopPicked = false;
                colors.pickedBox.value = null;
                commands.fill(
                  hexOf(
                    gradient
                        ? stops[colors.stop].$1
                        : colors.wheelColor.value.toColor(),
                  ),
                );
              }),
              if (allowsGradient) ...[
                SizedBox(width: Shape.s(4)),
                kind('Gradient', gradient, () {
                  colors.stopPicked = false;
                  colors.pickedBox.value = null;
                  commands.fill(
                    wordOfStops([
                      (colors.wheelColor.value.toColor(), 0),
                      (
                        colors.wheelColor.value.toColor().withValues(alpha: 0),
                        1,
                      ),
                    ]),
                  );
                }),
              ],
              const Spacer(),
              if (gradient && stops.length > 2)
                Chip(
                  key: const ValueKey('colour-stop-remove'),
                  label: 'Remove stop',
                  onTap: () {
                    colors.pickedBox.value = null;
                    commands.fill(
                      wordOfStops([...stops]..removeAt(colors.stop)),
                    );
                  },
                ),
            ],
          ),
          SizedBox(height: Shape.s(8)),
          ValueListenableBuilder<HSVColor>(
            valueListenable: colors.wheelColor,
            builder: (context, wheel, _) {
              final wheelRgb = wheel.toColor();
              final liveStops = gradient && colors.wheelHeld
                  ? [
                      for (var i = 0; i < stops.length; i++)
                        i == colors.stop
                            ? (
                                wheelRgb.withValues(alpha: stops[i].$1.a),
                                stops[i].$2,
                              )
                            : stops[i],
                    ]
                  : stops;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (gradient) ...[
                    GradientStops(
                      colors,
                      liveStops,
                      (next) {
                        colors.pickedBox.value = null;
                        commands.fill(wordOfStops(next));
                      },
                      (i) => c.set(() {
                        colors.stop = i;
                        colors.stopPicked = true;
                        colors.pickedBox.value = null;
                        colors.wheelFrom = '';
                      }),
                      onDrag: (down) => down
                          ? commands.beginUndoStep()
                          : commands.endUndoStep(),
                      onCancel: commands.cancelUndoStep,
                    ),
                    SizedBox(height: Shape.s(6)),
                    Wrap(
                      spacing: Shape.s(4),
                      children: [
                        for (final MapEntry(key: b, value: label)
                            in _blends.entries)
                          Chip(
                            key: ValueKey('colour-blend-$b'),
                            label: label,
                            on: commands.blendNow == b,
                            onTap: () => commands.setBlend(name, b),
                          ),
                      ],
                    ),
                    SizedBox(height: Shape.s(8)),
                  ],
                  Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: Shape.z(170)),
                      child: AspectRatio(
                        aspectRatio: 1,
                        child:
                            ColorWheel(
                              key: const ValueKey('colour-square'),
                              color: wheel,
                              onChanged: to,
                              onStart: () {
                                colors.wheelHeld = true;
                                commands.beginUndoStep();
                              },
                              onEnd: () {
                                colors.wheelHeld = false;
                                commands.endUndoStep();
                              },
                              onCancel: () {
                                colors.wheelHeld = false;
                                commands.cancelUndoStep();
                              },
                            ).withHints(const [
                              ActionHint.drag('pickcolor'),
                              ActionHint.esc('cancel'),
                            ]),
                      ),
                    ),
                  ),
                  SizedBox(height: Shape.s(6)),
                  Row(
                    children: [
                      Container(
                        width: Shape.z(22),
                        height: Shape.z(22),
                        decoration: BoxDecoration(
                          color: wheelRgb,
                          borderRadius: Shape.round(4),
                          border: Border.all(color: Grey.g26),
                        ),
                      ),
                      SizedBox(width: Shape.s(8)),
                      Expanded(
                        child: HexField(
                          hexOfColor(wheelRgb),
                          (col) => to(HSVColor.fromColor(col)),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
          SizedBox(height: Shape.s(6)),
          ColorSamples(commands, recent: colors.recent, used: used),
          SizedBox(height: Shape.s(10)),
          ColorSavedBar(
            c: c,
            colors: colors,
            commands: commands,
            used: used,
            onPaletteAdded: (p) {
              if (c.chip == 'In Video' || c.chip == 'Gradients') {
                c.pickChip('All');
              }
              colors.paletteShown.value = colors.palettePressed = p.id;
              if (_scroll.hasClients) {
                _scroll.animateTo(
                  0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                );
              }
            },
          ),
        ],
      ),
    );
    final savedPaletteBoxes = <BentoBox>[
      for (final p in pals)
        if (p.saved)
          for (final (i, col) in p.colors.indexed)
            BentoBox(
              p.id,
              i,
              (p.shares?[i] ?? 1 / p.colors.length) * p.colors.length,
              colour: col,
            ),
    ];
    final starterPaletteBoxes = <BentoBox>[
      for (final p in pals)
        if (!p.saved)
          for (final (i, col) in p.colors.indexed)
            BentoBox(
              p.id,
              i,
              (p.shares?[i] ?? 1 / p.colors.length) * p.colors.length,
              colour: col,
            ),
    ];
    final savedBoxes = <BentoBox>[
      if (q.isEmpty)
        for (final (i, col) in colors.saved.colors.indexed)
          BentoBox('mine', i, 1, colour: col),
      ...savedPaletteBoxes,
      for (final (i, g) in grads)
        if (g.saved) BentoBox('grads', i, 1, grad: g),
    ];
    final usedTotal = usedCount.values.fold(0, (a, b) => a + b);
    final usedBoxes = <BentoBox>[
      if (q.isEmpty)
        for (final (i, col) in used.indexed)
          BentoBox(
            'used',
            i,
            usedTotal > 0 ? usedCount[col]! * used.length / usedTotal : 1,
            colour: col,
          ),
    ];
    final paletteBoxes = <BentoBox>[
      ...savedPaletteBoxes,
      ...starterPaletteBoxes,
    ];
    final gradBoxes = <BentoBox>[
      for (final (i, g) in grads)
        if (!g.saved) BentoBox('grads', i, 1, grad: g),
    ];

    // Original order: newest user additions first, then video colors, palettes, and gradients — one continuous bento.
    final allBoxes = <BentoBox>[
      ...savedBoxes,
      ...usedBoxes,
      ...starterPaletteBoxes,
      ...gradBoxes,
    ];
    final activeFilter =
        const {
          'All',
          'Palettes',
          'In Video',
          'Gradients',
          'Saved',
        }.contains(c.chip)
        ? c.chip
        : 'All';
    final visibleBoxes = switch (activeFilter) {
      'Palettes' => paletteBoxes,
      'In Video' => usedBoxes,
      'Gradients' => [
        for (final (i, g) in grads) BentoBox('grads', i, 1, grad: g),
      ],
      'Saved' => savedBoxes,
      _ => allBoxes,
    };

    final filters = FilterChips(
      [
        ('All', allBoxes.length),
        ('Palettes', pals.length),
        if (usedBoxes.isNotEmpty) ('In Video', usedBoxes.length),
        if (grads.isNotEmpty) ('Gradients', grads.length),
        if (savedBoxes.isNotEmpty) ('Saved', savedBoxes.length),
      ],
      active: activeFilter,
      onPick: c.pickChip,
    );

    final Widget list = visibleBoxes.isEmpty
        ? Center(
            child: EmptyShelf(
              c.query,
              said: c.query.isEmpty ? 'No colors in this view' : null,
              actionLabel: c.query.isNotEmpty
                  ? 'Clear search'
                  : (activeFilter != 'All' ? 'Show all' : null),
              onAction: c.query.isNotEmpty
                  ? c.clearSearch
                  : (activeFilter != 'All' ? () => c.pickChip('All') : null),
            ),
          )
        : BentoScrollView(
            controller: _scroll,
            grid: c.mem.colorGrid,
            boxes: visibleBoxes,
            c: c,
            colors: colors,
            commands: commands,
          );
    return Column(
      children: [
        top,
        Container(height: 1, color: WindowTokens.line),
        filters,
        Expanded(child: list),
        PaletteDetails(c, colors),
      ],
    );
  }
}

/// The ways a gradient's colors are mixed between stops, and the label of each on its chip.
const _blends = {
  'rgb': 'RGB',
  'oklab': 'OKLab',
  'hue': 'Hue',
  'steps': 'Steps',
};

/// Derives searchable hue/temperature/tone keywords from a palette or gradient's actual colors
/// so rough & Japanese queries (e.g. "パステル", "暖色", "ネオン", "夜", "青") find matching palettes.
String _colorMoods(List<Color> swatch) {
  if (swatch.isEmpty) return '';
  final tags = <String>{};
  var warm = 0, cool = 0, dark = 0, light = 0, pastel = 0, vivid = 0, mono = 0;
  for (final col in swatch) {
    final hsl = HSLColor.fromColor(col);
    final h = hsl.hue, s = hsl.saturation, l = hsl.lightness;
    if (l < 0.24) {
      dark++;
      tags.addAll(const ['dark', 'black', 'night', 'deep']);
    } else if (l > 0.84) {
      light++;
      tags.addAll(const ['light', 'white', 'bright']);
    }
    if (s < 0.14) {
      mono++;
      if (l >= 0.24 && l <= 0.84) {
        tags.addAll(const ['gray', 'grey', 'neutral']);
      }
      continue;
    }
    if (s >= 0.72 && l >= 0.42 && l <= 0.68) {
      vivid++;
      tags.addAll(const ['vivid', 'bright', 'pop', 'neon', 'saturated']);
    } else if (l >= 0.68 && s >= 0.25 && s <= 0.75) {
      pastel++;
      tags.addAll(const ['pastel', 'soft', 'cute', 'dreamy']);
    } else if (s < 0.42 && l >= 0.3 && l <= 0.75) {
      tags.addAll(const ['muted', 'matte', 'dusty', 'vintage']);
    }
    if (h < 22 || h >= 342) {
      warm++;
      tags.addAll(l > 0.68 ? const ['pink', 'rose'] : const ['red', 'crimson']);
    } else if (h < 46) {
      warm++;
      tags.addAll(
        l < 0.38
            ? const ['brown', 'earth']
            : const ['orange', 'amber', 'sunset'],
      );
    } else if (h < 72) {
      warm++;
      tags.addAll(const ['yellow', 'gold', 'sun']);
    } else if (h < 162) {
      tags.addAll(const ['green', 'mint', 'forest', 'nature']);
    } else if (h < 205) {
      cool++;
      tags.addAll(const ['cyan', 'teal', 'sea', 'ocean']);
    } else if (h < 258) {
      cool++;
      tags.addAll(const ['blue', 'sky', 'navy', 'sea']);
    } else if (h < 306) {
      cool++;
      tags.addAll(const ['purple', 'violet', 'lavender']);
    } else {
      warm++;
      tags.addAll(const ['pink', 'magenta', 'rose']);
    }
  }
  final n = swatch.length;
  if (mono == n) tags.addAll(const ['monochrome', 'bw', 'minimal']);
  if (warm > cool && warm >= n / 2) tags.add('warm');
  if (cool > warm && cool >= n / 2) tags.add('cool');
  if (dark >= n / 2) tags.addAll(const ['noir', 'moody', 'cyber']);
  if (light >= n / 2) tags.add('clean');
  if (pastel >= n / 2) tags.add('candy');
  if (vivid >= n / 2) tags.add('colorful');
  return tags.join(' ');
}

void _drawEyedropper(Canvas c, Size s, Color col) {
  final w = s.width, h = s.height;
  final stroke = Paint()
    ..color = col
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.35
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final fill = Paint()..color = col;
  // Tip to barrel diagonal
  final barrel = Path()
    ..moveTo(w * 0.16, h * 0.84)
    ..lineTo(w * 0.24, h * 0.62)
    ..lineTo(w * 0.60, h * 0.26)
    ..lineTo(w * 0.74, h * 0.40)
    ..lineTo(w * 0.38, h * 0.76)
    ..close();
  c.drawPath(barrel, stroke);
  // Collar crossbar
  c.drawLine(Offset(w * 0.52, h * 0.18), Offset(w * 0.82, h * 0.48), stroke);
  // Top-right squeeze bulb
  final bulb = Path()
    ..moveTo(w * 0.61, h * 0.25)
    ..lineTo(w * 0.73, h * 0.13)
    ..arcToPoint(Offset(w * 0.87, h * 0.27), radius: Radius.circular(w * 0.12))
    ..lineTo(w * 0.75, h * 0.39)
    ..close();
  c.drawPath(bulb, fill);
}
