// The Colors shelf (pop palettes, a swatch field, saved gradients).
import 'package:motolii/storage/host_platform.dart' show isRooted;
import 'package:motolii/workspace/dock/colors/color_saved_bar.dart';

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/hex_color.dart' show colorOfHex;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Chip;
import 'package:motolii/widgets/text_gestures.dart' show wordsPicked;
import 'package:motolii/workspace/dock/colors/color_bento.dart';
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/color_wheel.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/gradient_stops.dart';
import 'package:motolii/workspace/dock/colors/hex_field.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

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
    return (t ?? (aim == 'fill' || aim == 'stroke' ? null : 0), aim);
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
        : wordOf(c.ws, t, name);
    final stops = stopsIn(word),
        gradient = stops.length > 1,
        isStroke = name == 'stroke' || name.endsWith(':stroke'),
        allowsGradient = name == 'fill' || isStroke,
        none = isStroke ? word.isEmpty : word == 'none';
    if (colors.stop >= stops.length) colors.stop = 0;
    // The picker follows the target (or selected stop) when it changes externally, not mid-drag.
    if (!colors.wheelHeld && word != colors.wheelFrom) {
      colors.wheelFrom = word;
      if (gradient) {
        colors.wheelColor.value = HSVColor.fromColor(
          stops[colors.stop].$1.withValues(alpha: 1),
        );
      } else if (colorOfHex(word.split(' ').first.split('@').first)
          case final col?) {
        colors.wheelColor.value = HSVColor.fromColor(col);
      }
    }
    String hexOf(Color col) => hexOfColor(col).substring(1).toLowerCase();
    final whom = t == null
        ? 'the next thing drawn'
        : t == 0
        ? 'the stage'
        : (c.ws.layer?.name ?? 'the picked thing');
    final q = c.query.toLowerCase();
    final pals = [
      for (final p in colors.saved.allPalettes)
        if (q.isEmpty || p.name.toLowerCase().contains(q)) p,
    ];
    final grads = [
      for (final (i, g) in colors.saved.allGradients.indexed)
        if (q.isEmpty || g.name.toLowerCase().contains(q)) (i, g),
    ];
    final photo = _pickedPhoto(c);
    void to(HSVColor v) {
      // The square or the hue moved: update the color, or the selected stop's color.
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
                child: ValueListenableBuilder(
                  // When letters are selected in the text, only those are colored.
                  valueListenable: wordsPicked,
                  builder: (context, _, _) {
                    final at = name == 'fill'
                        ? commands.lettersPicked(t)
                        : null;
                    final who = at == null
                        ? whom
                        : '“${String.fromCharCodes(wordOf(c.ws, t!, 'text').runes.toList().sublist(at.start, at.start + at.count))}” in $whom';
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
              SizedBox(width: Shape.s(6)),
              Chip(
                key: const ValueKey('colour-sample'),
                label: 'Sample',
                onTap: () => commands.sample(),
              ), // Samples a color from anywhere on the screen with the Mac's eyedropper.
            ],
          ),
          if (c.mem.trouble['fill'] case final why?)
            Padding(
              padding: EdgeInsets.only(top: Shape.s(4)),
              child: Text(why, style: TextStyles.label(WindowTokens.alert)),
            ),
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              kind(
                'Solid',
                !gradient && !none,
                () => commands.fill(
                  hexOf(
                    gradient
                        ? stops[colors.stop].$1
                        : colors.wheelColor.value.toColor(),
                  ),
                ),
              ),
              if (allowsGradient) ...[
                SizedBox(width: Shape.s(4)),
                kind(
                  'Gradient',
                  gradient,
                  () => commands.fill(
                    wordOfStops([
                      (colors.wheelColor.value.toColor(), 0),
                      (
                        colors.wheelColor.value.toColor().withValues(alpha: 0),
                        1,
                      ),
                    ]),
                  ),
                ),
              ],
              SizedBox(width: Shape.s(4)),
              kind('None', none, () => commands.fill(isStroke ? '' : 'none')),
              const Spacer(),
              if (gradient && stops.length > 2)
                Chip(
                  key: const ValueKey('colour-stop-remove'),
                  label: 'Remove stop',
                  onTap: () => commands.fill(
                    wordOfStops([...stops]..removeAt(colors.stop)),
                  ),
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
                      (next) => commands.fill(wordOfStops(next)),
                      (i) => c.set(() {
                        colors.stop = i;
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
                        child: ColorWheel(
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
                        ),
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
          ColorSamples(commands),
          SizedBox(height: Shape.s(10)),
          ColorSavedBar(
            c: c,
            colors: colors,
            commands: commands,
            used: used,
            photo: photo,
          ),
        ],
      ),
    );
    final myBoxes = <BentoBox>[
      if (q.isEmpty)
        for (final (i, col) in colors.saved.colors.indexed)
          BentoBox('mine', i, 1, colour: col),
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
      for (final p in pals)
        for (final (i, col) in p.colors.indexed)
          BentoBox(
            p.id,
            i,
            (p.shares?[i] ?? 1 / p.colors.length) * p.colors.length,
            colour: col,
          ),
    ];
    final gradBoxes = <BentoBox>[
      for (final (i, g) in grads)
        if (!g.saved) BentoBox('grads', i, 1, grad: g),
    ];
    // Separate sections keep clicking a color (which updates "In Video") from shifting
    // or re-packing Saved Colors, Palettes, or Gradients, and let 500+ items virtualize cleanly.
    final sections = <BentoSection>[
      if (myBoxes.isNotEmpty) BentoSection('Saved', myBoxes),
      if (usedBoxes.isNotEmpty) BentoSection('In Video', usedBoxes),
      if (paletteBoxes.isNotEmpty)
        BentoSection('Palettes', paletteBoxes, count: pals.length),
      if (gradBoxes.isNotEmpty) BentoSection('Gradients', gradBoxes),
    ];
    final list = BentoScrollView(
      controller: _scroll,
      grid: c.mem.colorGrid,
      sections: sections,
      c: c,
      colors: colors,
      commands: commands,
    );
    return Column(
      children: [
        top,
        Container(height: 1, color: WindowTokens.line),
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

/// The photo picked on the Media shelf, if it is an image file on disk that Flutter can read.
/// It reads Media's own selection, because each shelf keeps its selection apart (the pane's memory in shelf_pane.dart).
String? _pickedPhoto(ShelfContext c) {
  final id = (c.ws.view['dock.Media'] as ShelfMemory?)?.sel['Media'];
  return id != null &&
          isRooted(id) &&
          RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false).hasMatch(id)
      ? id
      : null;
}
