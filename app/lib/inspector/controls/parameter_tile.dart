// One parameter as a block: the name on top, the number large under it, a picture of the value in the top-right corner.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/chooser.dart';
import 'package:motolii/inspector/controls/angle_dial.dart';
import 'package:motolii/inspector/controls/gauge.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/link_line.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/parameter_words.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart';
import 'package:motolii/widgets/forms/forms.dart' show Forms, SwitchSpec;
import 'package:motolii/widgets/gestures/two_finger_gestures.dart';

/// One parameter as a block: the name on top, the number large under it, a picture of the value in the top-right corner.
/// Every block still shows the number and takes typing, scrubbing and the sideways slide. The picture is added, never a replacement.
/// Numbers always scrub sideways. A picture may handle the pointer its own way: a dial turns, a pad moves both ways.
class ParameterTile extends StatelessWidget {
  const ParameterTile(this.p, {super.key});
  final Parameter p;

  String get id => InspectorKey.value(p.id);

  Widget _num(
    BuildContext context, {
    String? sub,
    String? caption,
    Widget? glyph,
    bool owns = false,
    bool tall = false,
  }) {
    final fid = sub == null ? id : '$id.$sub';
    return RowInfo(
      keys: InspectorScope.of(context).doc.keys[id] ?? KeyframeState.off,
      child: InspectorNumberField(
        p,
        id: fid,
        caption: caption ?? p.label,
        glyph: glyph,
        glyphOwnsPointer: owns,
        glyphTall: tall,
      ),
    );
  }

  /// How strongly the parameter changes the result (`Parameter.weight`, 0 to 10), as a step from 0 to 3.
  /// Each step above 0 tints the block with its own colour, so strength reads as a gradation of colour, not as yes or no,
  /// and the block stays quiet enough that the rest is still read. The tint follows GitHub's dark-page labels (Primer):
  /// the background is the colour at 0.18 alpha and the text is the colour itself.
  static int step(double? w) =>
      w == null || w < 4 ? 0 : (w < 6 ? 1 : (w < 8 ? 2 : 3));

  /// The tint of each step above 0: 青磁 (seiji), 撫子 (nadeshiko) and 浅黄 (usuki) from nipponcolors.com.
  /// Each has a contrast of at least 6:1 against `InspectorSkin.well`.
  static List<Color> get steps => InspectorSkin.weightSteps;

  /// A filter that draws the block as a duotone: `InspectorSkin.well` maps to the tinted background, `Grey.g95` to [to], and greys between.
  static ColorFilter duotone(Color to) {
    final lo = InspectorSkin.well,
        hi = Grey.g95,
        ground = Color.alphaBlend(to.withValues(alpha: .18), lo);
    List<double> row(
      int k,
      double low,
      double high,
      double under,
      double word,
    ) {
      final a = (word - under) / (high - low);
      return [
        for (var j = 0; j < 5; j++)
          j == k ? a : (j == 4 ? (under - a * low) * 255 : 0),
      ];
    }

    return ColorFilter.matrix([
      ...row(0, lo.r, hi.r, ground.r, to.r),
      ...row(1, lo.g, hi.g, ground.g, to.g),
      ...row(2, lo.b, hi.b, ground.b, to.b),
      0,
      0,
      0,
      1,
      0,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = step(p.weight);
    // Keep true color swatches untinted so weighted color tiles never misrepresent their chosen color.
    if (s == 0 ||
        (p.look == ParameterLook.color &&
            p.unit != 'words' &&
            p.unit != 'file' &&
            p.unit != 'numbers')) {
      return _body(context, tintStep: s);
    }
    return ColorFiltered(
      colorFilter: duotone(steps[s - 1]),
      child: _body(context),
    );
  }

  Widget _body(BuildContext context, {int tintStep = 0}) {
    final x = InspectorScope.of(context), doc = x.doc, v = doc.get(id);
    final gauge = SizedBox.square(
      dimension: InspectorSkin.glyph,
      child: ValueListenableBuilder<int>(
        valueListenable: doc.watch(id),
        builder: (_, _, _) => FittedBox(child: Gauge(doc.get(id), p)),
      ),
    );
    // Same layout as a number block: name at the top left, the control along the bottom, the picture at the top right.
    Widget shell(
      Widget bottom, {
      VoidCallback? onTap,
      Widget? glyph,
      bool tall = false,
      bool untintedGlyph = false,
    }) {
      Widget wrapTint(Widget child) => tintStep > 0
          ? ColorFiltered(
              colorFilter: duotone(steps[tintStep - 1]),
              child: child,
            )
          : child;
      return Pressable(
        onTap: onTap,
        builder: (_, h) {
          final base = Container(
            height: tall
                ? InspectorSkin.tile * 2 + InspectorSkin.tileGap
                : InspectorSkin.tile,
            decoration: BoxDecoration(
              color: h && onTap != null ? Grey.g20 : InspectorSkin.well,
              borderRadius: Shape.round(6),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                InspectorSkin.tilePad,
                Shape.s(4),
                InspectorSkin.tilePad,
                Shape.s(3),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Padding(
                    // Reserve top-right room for the swatch without narrowing the value row below.
                    padding: EdgeInsets.only(
                      right: glyph != null ? InspectorSkin.glyph : 0,
                    ),
                    child: Text(
                      p.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(Grey.g63).copyWith(height: 1.1),
                    ),
                  ),
                  bottom,
                ],
              ),
            ),
          );
          if (glyph == null) return wrapTint(base);
          final positionedGlyph = Positioned(
            right: InspectorSkin.tilePad - 3,
            top: 4,
            width: InspectorSkin.glyph,
            height: Shape.z(16),
            child: Center(child: glyph),
          );
          if (untintedGlyph) {
            return Stack(children: [wrapTint(base), positionedGlyph]);
          }
          return wrapTint(Stack(children: [base, positionedGlyph]));
        },
      );
    }

    final isMixed = doc.layer.mixed.contains(id);
    switch (p.look) {
      case ParameterLook.toggle:
        final b = !isMixed && (v ?? 0) > 0;
        return shell(
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(3)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                KeyedSubtree(
                  // Tests find it by the parameter id.
                  key: ValueKey('toggle:$id'),
                  child: Forms.worn.onOff(
                    context,
                    SwitchSpec(
                      on: b,
                      onChanged: (next) => doc.set(id, next ? 1 : 0),
                    ),
                  ),
                ),
                if (isMixed) ...[
                  SizedBox(width: Shape.s(6)),
                  Text(
                    'Mixed',
                    style: TextStyles.micro(Grey.g56)
                        .copyWith(fontStyle: FontStyle.italic),
                  ),
                ],
              ],
            ),
          ),
        );
      case ParameterLook.choice:
        return shell(
          SizedBox(
            height: Shape.z(22),
            child: p.options.length <= 4
                ? Segmented(
                    // Tests find it by the parameter id, as they do the menu used for more options.
                    key: ValueKey('choice:$id'),
                    items: p.options,
                    index: isMixed
                        ? -1
                        : (v ?? 0).round().clamp(0, p.options.length - 1),
                    onChanged: (i) => doc.set(id, i.toDouble()),
                  )
                : Chooser(id: id, options: p.options),
          ),
        );
      case ParameterLook.color when p.unit == 'words':
        // Free text, possibly several lines. It is committed when the field loses focus and Esc restores it.
        return shell(ParameterWords(id: id), tall: true);
      case ParameterLook.color when p.unit == 'file':
        // A file chosen from a shelf: media files link to Media, fonts link to Fonts.
        final isMedia =
            id == InspectorKey.value('hdr_file') ||
            id == InspectorKey.value('background_media') ||
            id == InspectorKey.value('fill_media');
        final raw = doc.strings[id] ?? '—';
        final shown = isMixed
            ? 'Mixed'
            : (raw.contains('/') ? raw.split('/').last : raw);
        return shell(
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(3)),
            child: LinkLine(
              to: isMedia ? LinkTo.media : LinkTo.fonts,
              value: shown.isEmpty ? '—' : shown,
              id: id,
            ),
          ),
        );
      case ParameterLook.color when p.unit == 'numbers':
        // A list of numbers, such as a bar chart's heights, edited as bars the user drags up and down. Committed on release.
        return shell(_Heights(id: id));
      case ParameterLook.color:
        final all = isMixed
            ? const <String>[]
            : parseColorTokens(doc.strings[id]);
        return shell(
          glyph: Swatch(
            isMixed ? null : doc.strings[id],
            ramp: all.length > 1 ? all : null,
          ),
          untintedGlyph: true,
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(3)),
            // With several colours, the line shows how many and the swatch strip shows which.
            child: LinkLine(
              to: LinkTo.colors,
              value: isMixed
                  ? 'Mixed'
                  : (all.length > 1 ? '${all.length}' : doc.strings[id] ?? '—'),
              id: id,
            ),
          ),
        );
      case ParameterLook.angle:
        return _num(
          context,
          glyph: AngleDial(id: id, p: p),
          owns: true,
        );
      case ParameterLook.percent ||
          ParameterLook.bipolar ||
          ParameterLook.bar ||
          ParameterLook.scrub:
        return _num(context, glyph: gauge);
      case ParameterLook.seed:
        return _num(
          context,
          glyph: SizedBox.square(
            dimension: InspectorSkin.glyph,
            child: FittedBox(
              child: Dice(id: id, p: p),
            ),
          ),
          owns: true,
        );
      case ParameterLook.stepper:
        return _num(
          context,
          glyph: Steps(id: id, p: p),
          owns: true,
          tall: true,
        );
    }
  }
}

/// A list of numbers drawn as bars. The user drags a bar up or down, and the new list is committed when the drag ends.
class _Heights extends StatefulWidget {
  const _Heights({required this.id});
  final String id;
  @override
  State<_Heights> createState() => _HeightsState();
}

class _HeightsState extends State<_Heights> {
  /// The numbers as edited during a drag. Null when no drag is in progress.
  List<double>? _held;
  double _top = 1;

  List<double> _said(InspectorValues doc) {
    final w = [
      for (final s in (doc.strings[widget.id] ?? '').split(' '))
        ?double.tryParse(s),
    ];
    // With no value yet, start from eight equal bars to drag.
    return w.isEmpty ? List.filled(8, 1) : w;
  }

  void _at(Offset p, Size box) {
    final v = [..._held!],
        i = (p.dx / box.width * v.length).floor().clamp(0, v.length - 1);
    v[i] =
        (((1 - p.dy / box.height) * _top) * 10).roundToDouble().clamp(
          0,
          _top * 10,
        ) /
        10;
    setState(() => _held = v);
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc, v = _held ?? _said(doc);
    return SizedBox(
      height: Shape.z(24),
      child: LayoutBuilder(
        builder: (_, box) {
          final size = Size(box.maxWidth, 24);
          void start(Offset at) {
            _held = [..._said(doc)];
            _top = math.max(1, _held!.reduce(math.max) * 1.25);
            _at(at, size);
          }

          void end() {
            doc.str(
              widget.id,
              [
                for (final x in _held!)
                  x == x.roundToDouble() ? '${x.round()}' : '$x',
              ].join(' '),
            );
            setState(() => _held = null);
          }

          // Only vertical drags are claimed, so the panel can still scroll. A tap also sets a bar.
          return GestureDetector(
            supportedDevices: pressingDevices,
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (d) => start(d.localPosition),
            onVerticalDragUpdate: (d) => _at(d.localPosition, size),
            onVerticalDragEnd: (_) => end(),
            onVerticalDragCancel: () => setState(() => _held = null),
            onTapUp: (d) {
              start(d.localPosition);
              end();
            },
            child: CustomPaint(
              size: size,
              painter: _BarsPainter(
                v,
                _held == null ? math.max(1, v.reduce(math.max) * 1.25) : _top,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.v, this.top);
  final List<double> v;
  final double top;
  @override
  void paint(Canvas c, Size s) {
    final w = s.width / v.length, paint = Paint()..color = Grey.g76;
    for (var i = 0; i < v.length; i++) {
      final h = (v[i] / top).clamp(0.0, 1.0) * s.height;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * w + w * .15, s.height - h, w * .7, h),
          Shape.r(1.5),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter o) => o.v != v || o.top != top;
}
