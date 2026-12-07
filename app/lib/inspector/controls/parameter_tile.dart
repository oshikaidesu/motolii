// One parameter as a block: the name on top, the number large under it, a picture of the value in the top-right corner.
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/chooser.dart';
import 'package:motolii/inspector/controls/angle_dial.dart';
import 'package:motolii/inspector/controls/gauge.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/link_line.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/parameter_words.dart';
import 'package:motolii/inspector/controls/signal_pipe_parser.dart';
import 'package:motolii/inspector/controls/signal_port_popover.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/controls.dart';
import 'package:motolii/widgets/forms/forms.dart' show Forms, SwitchSpec;
import 'package:motolii/widgets/number_field_state.dart' show dragRate;
import 'package:motolii/widgets/path_morph_shapes.dart'
    show SignalGlyphs, WavySignalRail;
import 'package:motolii/widgets/two_finger_gestures.dart';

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
    bool suppressBar = false,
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
        suppressBar: suppressBar,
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
    final supportsSignal =
        p.look != ParameterLook.point &&
        p.look != ParameterLook.size &&
        p.look != ParameterLook.color;
    Widget wrapSignal(Widget child) =>
        supportsSignal ? _SignalTileOverlay(param: p, child: child) : child;
    // Keep true color swatches untinted so weighted color tiles never misrepresent their chosen color.
    if (s == 0 ||
        (p.look == ParameterLook.color &&
            p.unit != 'words' &&
            p.unit != 'file' &&
            p.unit != 'numbers')) {
      return wrapSignal(_body(context, tintStep: s));
    }
    return wrapSignal(
      ColorFiltered(colorFilter: duotone(steps[s - 1]), child: _body(context)),
    );
  }

  Widget _body(BuildContext context, {int tintStep = 0}) {
    final x = InspectorScope.of(context), doc = x.doc, v = doc.get(id);
    final activePipe = signalPipeFor(
      doc.strings[InspectorKey.value('signals')] ?? '',
      p.id,
    );
    final hasSignal = activePipe != null;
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

    switch (p.look) {
      case ParameterLook.toggle:
        final rawToggle = (v ?? 0).clamp(0.0, 1.0);
        final b = rawToggle >= 0.5;
        final isBusOnly = p.id == 'deposit_hide';
        return shell(
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(3)),
            child: KeyedSubtree(
              // Tests find it by the parameter id.
              key: ValueKey('toggle:$id'),
              child: isBusOnly
                  ? Segmented(
                      items: const ['Stage', 'Bus'],
                      glyphs: const [
                        SignalGlyphs.stageAndBus,
                        SignalGlyphs.busOnly,
                      ],
                      index: b ? 1 : 0,
                      continuousValue: rawToggle,
                      onContinuousChanged: (next) => doc.set(id, next),
                      compact: true,
                      subtle: true,
                      onChanged: (i) => doc.set(id, i.toDouble()),
                    )
                  : Forms.worn.onOff(
                      context,
                      SwitchSpec(
                        on: b,
                        onChanged: (next) => doc.set(id, next ? 1 : 0),
                      ),
                    ),
            ),
          ),
        );
      case ParameterLook.choice:
        final choiceGlyphs = _choiceGlyphsFor(p);
        final glyphOnlyChoice =
            choiceGlyphs != null &&
            p.id != 'effect_mask_apply' &&
            p.id != 'temporal_mode' &&
            p.id != 'temporal_seek' &&
            p.id != 'deposit_mode';
        final rawChoice = (v ?? 0).clamp(
          0.0,
          math.max(0, p.options.length - 1).toDouble(),
        );
        return shell(
          Padding(
            padding: EdgeInsets.only(bottom: hasSignal ? Shape.s(6.5) : 0),
            child: SizedBox(
              height: Shape.z(hasSignal ? 17 : 22),
              child: p.options.length <= 4
                  ? Segmented(
                      // Tests find it by the parameter id, as they do the menu used for more options.
                      key: ValueKey('choice:$id'),
                      items: p.options,
                      glyphs: choiceGlyphs,
                      glyphOnly: glyphOnlyChoice,
                      index: rawChoice.round().clamp(0, p.options.length - 1),
                      continuousValue: rawChoice,
                      onContinuousChanged: (next) => doc.set(id, next),
                      compact: hasSignal,
                      subtle: true,
                      onChanged: (i) => doc.set(id, i.toDouble()),
                    )
                  : Chooser(id: id, options: p.options),
            ),
          ),
        );
      case ParameterLook.color when p.unit == 'words':
        final singleLine =
            p.id == 'deposit_field' ||
            p.id == 'effect_mask_field' ||
            p.id.endsWith(':effect_mask_field');
        // Free text, possibly several lines. Short identifier words stay 1x tile height.
        return shell(
          ParameterWords(id: id, lines: singleLine ? 1 : 2),
          tall: !singleLine,
        );
      case ParameterLook.color when p.unit == 'file':
        // A file chosen from a shelf: media files link to Media, fonts link to Fonts.
        final isMedia =
            id == InspectorKey.value('hdr_file') ||
            id == InspectorKey.value('background_media') ||
            id == InspectorKey.value('fill_media');
        final raw = doc.strings[id] ?? '—';
        final shown = raw.contains('/') ? raw.split('/').last : raw;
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
        final all = parseColorTokens(doc.strings[id]);
        return shell(
          glyph: Swatch(doc.strings[id], ramp: all.length > 1 ? all : null),
          untintedGlyph: true,
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(3)),
            // With several colours, the line shows how many and the swatch strip shows which.
            child: LinkLine(
              to: LinkTo.colors,
              value: all.length > 1 ? '${all.length}' : doc.strings[id] ?? '—',
              id: id,
            ),
          ),
        );
      case ParameterLook.angle:
        return _num(
          context,
          glyph: hasSignal ? null : AngleDial(id: id, p: p),
          owns: !hasSignal,
          suppressBar: hasSignal,
        );
      case ParameterLook.percent ||
          ParameterLook.vertical ||
          ParameterLook.horizontal ||
          ParameterLook.bipolar ||
          ParameterLook.bar ||
          ParameterLook.scrub:
        return _num(
          context,
          glyph: hasSignal ? null : gauge,
          suppressBar: hasSignal,
        );
      case ParameterLook.seed:
        return _num(
          context,
          glyph: hasSignal
              ? null
              : SizedBox.square(
                  dimension: InspectorSkin.glyph,
                  child: FittedBox(
                    child: Dice(id: id, p: p),
                  ),
                ),
          owns: !hasSignal,
          suppressBar: hasSignal,
        );
      case ParameterLook.stepper:
        return _num(
          context,
          glyph: hasSignal ? null : Steps(id: id, p: p),
          owns: !hasSignal,
          tall: true,
          suppressBar: hasSignal,
        );
      case ParameterLook.point || ParameterLook.size:
        final point = p.look == ParameterLook.point;
        return Row(
          children: [
            _PadGlyph(id: id, p: p, size: !point),
            SizedBox(width: InspectorSkin.tileGap),
            Expanded(
              child: _num(
                context,
                sub: 'x',
                caption: '${p.label} ${point ? 'X' : 'W'}',
              ),
            ),
            SizedBox(width: InspectorSkin.tileGap),
            Expanded(
              child: _num(context, sub: 'y', caption: point ? 'Y' : 'H'),
            ),
          ],
        );
    }
  }
}

/// A handle for a 2D value that the user drags like a trackpad. Sideways changes X (or width), up and down changes Y (or height).
/// The picture shows the current value. One drag is one undo step. For a point, Y follows the canvas (down increases it);
/// for a size, up increases the height.
class _PadGlyph extends StatefulWidget {
  const _PadGlyph({required this.id, required this.p, required this.size});
  final String id;
  final Parameter p;
  final bool size;
  @override
  State<_PadGlyph> createState() => _PadGlyphState();
}

class _PadGlyphState extends State<_PadGlyph> {
  final _focus = FocusNode(debugLabel: 'pad-glyph');
  bool _drag = false, _hot = false;
  double? _startX, _startY;
  InspectorValues? _dragDoc;

  void _finish({required bool cancel}) {
    if (!_drag) return;
    final doc = _dragDoc;
    final sx = _startX, sy = _startY;
    _drag = false;
    _dragDoc = null;
    _startX = null;
    _startY = null;
    if (cancel && doc != null) {
      final restore = <String, double>{
        '${widget.id}.x': ?sx,
        '${widget.id}.y': ?sy,
      };
      if (restore.isNotEmpty) doc.setMany(restore);
    }
    if (doc != null && !doc.isDisposed) doc.endGesture();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (_drag) _finish(cancel: true);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final x = InspectorScope.of(context), doc = x.doc, p = widget.p;
    final ix = '${widget.id}.x', iy = '${widget.id}.y';
    double step(double v, double d) => double.parse(
      p
          .scrubbed(
            v + d * p.perPx * dragRate(),
            v,
            past: goingPast(context, doc),
          )
          .toStringAsFixed(math.max(p.dec, 2)),
    );
    return Focus(
      focusNode: _focus,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent &&
            e.logicalKey == LogicalKeyboardKey.escape &&
            _drag) {
          _finish(cancel: true);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.move,
        onEnter: (_) => setState(() => _hot = true),
        onExit: (_) => setState(() => _hot = false),
        child: Listener(
          onPointerDown: (e) {
            if (e.buttons != kPrimaryButton) return;
            _focus.requestFocus();
            _startX = doc.get(ix);
            _startY = doc.get(iy);
            _dragDoc = doc;
            doc.beginGesture();
            setState(() => _drag = true);
          },
          onPointerMove: (e) {
            if (!_drag) return;
            doc.setMany({
              ix: step(doc.get(ix) ?? 0, e.delta.dx),
              iy: step(
                doc.get(iy) ?? 0,
                widget.size ? -e.delta.dy : e.delta.dy,
              ),
            });
          },
          onPointerUp: (_) => _finish(cancel: false),
          onPointerCancel: (_) => _finish(cancel: true),
          child: Container(
            width: InspectorSkin.tile,
            height: InspectorSkin.tile,
            decoration: BoxDecoration(
              color: _drag || _hot ? Grey.g20 : InspectorSkin.well,
              borderRadius: Shape.round(6),
            ),
            child: ListenableBuilder(
              listenable: Listenable.merge([doc.watch(ix), doc.watch(iy)]),
              builder: (_, _) => FittedBox(
                child: Gauge(null, p, x: doc.get(ix), y: doc.get(iy)),
              ),
            ),
          ),
        ),
      ),
    );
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

const _canonicalShapeTokens = {
  'circle',
  'star',
  'hexagon',
  'diamond',
  'square',
  'triangle',
};

/// True when [p] is a 2–4 option choice whose options are canonical geometric shapes
/// rendered as glyph-only icons (`○ ★ ⬡ ◇`) rather than wide text pills.
bool isGlyphOnlyShapeChoice(Parameter p) =>
    p.options.length >= 2 &&
    p.options.length <= 4 &&
    p.options.every((o) => _canonicalShapeTokens.contains(o.toLowerCase()));

/// Returns 1-stroke vector glyphs for choices whose options have canonical geometry
/// (mask apply, temporal modes, field bus blend, or geometric shape selectors).
List<void Function(Canvas c, Paint stroke)>? _choiceGlyphsFor(Parameter p) {
  if (p.id == 'effect_mask_apply' && p.options.length == 2) {
    return const [SignalGlyphs.clipResult, SignalGlyphs.varyStrength];
  }
  if (p.id == 'temporal_mode' && p.options.length == 4) {
    return const [
      SignalGlyphs.tempOff,
      SignalGlyphs.tempFeedback,
      SignalGlyphs.tempSlitscan,
      SignalGlyphs.tempDatamosh,
    ];
  }
  if (p.id == 'temporal_seek' && p.options.length == 2) {
    return const [SignalGlyphs.seekReset, SignalGlyphs.seekKeep];
  }
  if (p.id == 'deposit_mode' && p.options.length == 4) {
    return const [
      SignalGlyphs.blendAdd,
      SignalGlyphs.blendMax,
      SignalGlyphs.blendReplace,
      SignalGlyphs.blendAlpha,
    ];
  }
  if (isGlyphOnlyShapeChoice(p)) {
    return [
      for (final o in p.options)
        (Canvas c, Paint stroke) => SignalGlyphs.drawDiscreteTag(
          c,
          const Size(20, 13),
          o,
          stroke.color,
        ),
    ];
  }
  return null;
}

/// Attaches a quiet hover signal port and, when signal-driven, an inline pill + wavy rail
/// to any numeric or choice [ParameterTile]. Renders with zero extra pixels at rest.
class _SignalTileOverlay extends StatefulWidget {
  const _SignalTileOverlay({required this.param, required this.child});
  final Parameter param;
  final Widget child;

  @override
  State<_SignalTileOverlay> createState() => _SignalTileOverlayState();
}

class _SignalTileOverlayState extends State<_SignalTileOverlay> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final sigKey = InspectorKey.value('signals');
    final raw = doc.strings[sigKey] ?? '';
    final pipe = signalPipeFor(raw, widget.param.id);
    final choices = doc.actions.layerChoices?.call() ?? const [];
    final layerNames = {for (final c in choices) c.id: c.name};

    void openLinks(BuildContext anchorCtx) {
      if (pipe == null) return;
      showWireLinksMenu(
        anchorContext: anchorCtx,
        links: [
          WireLinkEntry(
            label: pipe.pillLabel(layerNames: layerNames),
            shape: pipe.badgeShape,
            muted: pipe.muted,
            onToggleMute: () {
              final latest = doc.strings[sigKey] ?? '';
              doc.str(
                sigKey,
                upsertSignalPipe(latest, pipe.copyWith(muted: !pipe.muted)),
              );
            },
            onUnplug: () {
              final latest = doc.strings[sigKey] ?? '';
              doc.str(sigKey, removeSignalPipe(latest, widget.param.id));
            },
          ),
        ],
      );
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (pipe != null)
            Positioned(
              left: Shape.s(6),
              right: Shape.s(6),
              bottom: Shape.s(1.0),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                // Direct On-Skin Depth drag: pulling the wave rail adjusts modulation span.
                onHorizontalDragUpdate: (d) {
                  final span =
                      ((widget.param.max ?? 100.0) - (widget.param.min ?? 0.0))
                          .abs();
                  final delta = d.delta.dx * (span * 0.005);
                  final latest = doc.strings[sigKey] ?? '';
                  doc.str(
                    sigKey,
                    upsertSignalPipe(
                      latest,
                      pipe.copyWith(outHi: pipe.outHi + delta),
                    ),
                  );
                },
                child: WavySignalRail(
                  key: ValueKey('signal-rail:${widget.param.id}'),
                  kind: pipe.railKind,
                  color: Accent.ink,
                  muted: pipe.muted,
                  height: 3.5,
                ),
              ),
            ),
          if (pipe != null || _hover)
            Positioned(
              top: Shape.s(3),
              right: pipe != null
                  ? Shape.s(4)
                  : (widget.param.look == ParameterLook.choice ||
                            widget.param.look == ParameterLook.toggle
                        ? Shape.s(4)
                        : InspectorSkin.glyph + Shape.s(6)),
              child: Builder(
                builder: (anchorCtx) => SignalPortPill(
                  key: ValueKey('signal-port:${widget.param.id}'),
                  pipe: pipe,
                  layerNames: layerNames,
                  showWhenUnconnected: _hover,
                  onTap: () => openLinks(anchorCtx),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
