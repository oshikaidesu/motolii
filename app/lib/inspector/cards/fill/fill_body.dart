// The Fill card's inside: live fill & stacked-stroke preview instrument,
// compact fill/gradient controls, and a slim unified stroke stack.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/link_line.dart' show ColorLink;
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/parameter_tile.dart';

import 'package:motolii/inspector/cards/fill/fill_preview.dart';
import 'package:motolii/inspector/cards/fill/stroke_details_view.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

/// The Fill card's inside (see host_cards.dart).
/// Gradient sub-settings come from the engine's fold (`Parameter.fold ==
/// gradient.label`) and show inline whenever a gradient is active. Both the
/// primary stroke and absorbed extra Stroke cards render as one slim list.
class FillBody extends StatelessWidget {
  const FillBody(this.card, {super.key});
  final CardDeclaration card;

  static const Set<String> drawn = {
    'fill',
    'gradient',
    'gradient_angle',
    'gradient_scale',
    'gradient_spread',
    'gradient_blend',
    'stroke',
    'stroke_width',
    'stroke_align',
    'cap',
    'join',
    'dash',
    'dash_gap',
    'dash_offset',
  };

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final byId = {for (final p in card.params) p.id: p};
    final fillP = byId['fill'];
    final gradP = byId['gradient'];
    final strokeP = byId['stroke'];
    final strokeWidthP = byId['stroke_width'];
    final strokeAlignP = byId['stroke_align'];
    final primaryDetails = <Parameter>[
      for (final id in const ['cap', 'join', 'dash', 'dash_gap', 'dash_offset'])
        ?byId[id],
    ];

    // Engine's fold is the source of truth for gradient sub-parameters.
    // Discrete choices (gradient type / spread) live inside FillPreview's
    // pills; only continuous, keyframeable sliders stay below as tiles.
    final gradLabel = gradP?.label;
    final gradContinuous = [
      for (final p in card.params)
        if (gradLabel != null &&
            p.fold == gradLabel &&
            p.look != ParameterLook.choice)
          p,
    ];
    final spreadP = byId['gradient_spread'];
    final blendP = byId['gradient_blend'];

    final extraStrokes = [
      for (final c in doc.cards)
        if (c.name == 'Stroke') c,
    ];

    final fillId = InspectorKey.value('fill');
    final fillMediaId = InspectorKey.value('fill_media');
    final gradientId = InspectorKey.value('gradient');
    final gradientAngleId = InspectorKey.value('gradient_angle');
    final gradientScaleId = InspectorKey.value('gradient_scale');
    final gradientSpreadId = InspectorKey.value('gradient_spread');
    final strokeId = InspectorKey.value('stroke');
    final strokeWidthId = InspectorKey.value('stroke_width');
    final strokeAlignId = InspectorKey.value('stroke_align');

    final listenables = <Listenable>[
      doc,
      doc.watch(gradientId),
      doc.watch(gradientAngleId),
      doc.watch(gradientScaleId),
      doc.watch(gradientSpreadId),
      doc.watch(strokeWidthId),
      doc.watch(strokeAlignId),
      for (final sc in extraStrokes)
        for (final p in sc.params)
          if (p.id.endsWith(':stroke_width') || p.id.endsWith(':stroke_align'))
            doc.watch(InspectorKey.value(p.id)),
    ];

    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final fillWord = doc.strings[fillId] ?? '';
        final rawMedia = doc.strings[fillMediaId] ?? '';
        final mediaWord = rawMedia == '—' ? '' : rawMedia;
        final colors = parseFillColors(fillWord);
        final gradVal = (doc.get(gradientId) ?? 0).round();
        final gradWord = gradP?.options.elementAtOrNull(gradVal)?.toLowerCase();
        final isRadial = gradWord == 'radial';

        final primaryStrokeColors = parseFillColors(doc.strings[strokeId]);
        final previewStrokes = <FillPreviewStroke>[
          if (strokeWidthP != null)
            (
              colors: primaryStrokeColors.isNotEmpty
                  ? primaryStrokeColors
                  : [Grey.g91],
              width: doc.get(strokeWidthId) ?? strokeWidthP.def,
              align: _alignOf(strokeAlignP, doc),
            ),
          for (final sc in extraStrokes) ?_extraStrokeOf(sc, doc),
        ];

        final hasStrokeGradient = previewStrokes.any(
          (s) => s.colors.length > 1,
        );
        final hasGradient =
            gradVal > 0 || colors.length > 1 || hasStrokeGradient;

        final spreadVal = (doc.get(gradientSpreadId) ?? 0).round();

        final hasAlignControl =
            strokeAlignP != null ||
            extraStrokes.any(
              (sc) => sc.params.any((p) => p.id.endsWith(':stroke_align')),
            );
        final hasExtraDetails =
            primaryDetails.isNotEmpty ||
            extraStrokes.any(
              (sc) => sc.params.any(
                (p) =>
                    !p.id.endsWith(':stroke') &&
                    !p.id.endsWith(':stroke_width') &&
                    !p.id.endsWith(':stroke_align'),
              ),
            );
        final hasRemovable =
            extraStrokes.isNotEmpty && doc.actions.onCardRemove != null;
        final showAddStroke = _shouldShowAddStroke(
          doc: doc,
          strokeP: strokeP,
          strokeWidthP: strokeWidthP,
          strokeId: strokeId,
          strokeWidthId: strokeWidthId,
          extraStrokes: extraStrokes,
        );

        return Padding(
          padding: EdgeInsets.only(bottom: Shape.s(6)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (hasGradient) ...[
                    FillPreview(
                      colors: colors,
                      media: mediaWord,
                      hasGradient: hasGradient,
                      gradIndex: gradVal,
                      gradOptions: gradP?.options ?? const [],
                      radial: isRadial,
                      angle: doc.get(gradientAngleId) ?? 0,
                      scale: doc.get(gradientScaleId) ?? 1,
                      spreadIndex: spreadVal,
                      spreadOptions: spreadP?.options ?? const [],
                      strokes: previewStrokes,
                      angleParam: byId['gradient_angle'],
                      scaleParam: byId['gradient_scale'],
                      width: FillPreview.gradientSize,
                      height: FillPreview.gradientSize,
                    ),
                    SizedBox(width: Shape.s(6)),
                  ],
                  if (fillP != null || hasGradient)
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (fillP != null)
                            _FillRow(
                              doc: doc,
                              fillRaw: fillWord,
                              inlineBar: !hasGradient,
                            ),
                          if (hasGradient &&
                              ((gradP?.options.length ?? 0) >= 2 ||
                                  (spreadP?.options.length ?? 0) >= 2)) ...[
                            SizedBox(height: Shape.s(5)),
                            FillGradientPills(
                              doc: doc,
                              gradIndex: gradVal,
                              gradOptions: gradP?.options ?? const [],
                              radial: isRadial,
                              spreadIndex: spreadVal,
                              spreadOptions: spreadP?.options ?? const [],
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
              if (hasGradient &&
                  (gradContinuous.isNotEmpty || blendP != null)) ...[
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    for (var i = 0; i < gradContinuous.length; i++) ...[
                      if (i > 0) SizedBox(width: InspectorSkin.tileGap),
                      Expanded(child: ParameterTile(gradContinuous[i])),
                    ],
                    if (blendP != null) ...[
                      if (gradContinuous.isNotEmpty)
                        SizedBox(width: InspectorSkin.tileGap),
                      Expanded(child: ParameterTile(blendP)),
                    ],
                  ],
                ),
              ],
              if (strokeP != null ||
                  strokeWidthP != null ||
                  extraStrokes.isNotEmpty ||
                  doc.actions.onAddStroke != null) ...[
                SizedBox(height: Shape.s(6)),
                if (strokeP != null && strokeWidthP != null)
                  _StrokeLine(
                    doc: doc,
                    colorId: strokeId,
                    widthId: strokeWidthId,
                    widthParam: strokeWidthP,
                    alignId: strokeAlignP == null ? null : strokeAlignId,
                    alignParam: strokeAlignP,
                    label: 'Stroke',
                    details: primaryDetails,
                    reserveAlignSlot: hasAlignControl,
                    reserveDetailsSlot: hasExtraDetails,
                    reserveRemoveSlot: hasRemovable,
                    onRemove: null,
                  ),
                for (final sc in extraStrokes)
                  _ExtraStrokeLine(
                    sc,
                    key: ValueKey('extra-stroke:${sc.name}'),
                    doc: doc,
                    reserveAlignSlot: hasAlignControl,
                    reserveDetailsSlot: hasExtraDetails,
                    reserveRemoveSlot: hasRemovable,
                  ),
                if (showAddStroke)
                  _AddStrokeButton(onTap: doc.actions.onAddStroke!),
              ],
            ],
          ),
        );
      },
    );
  }

  static bool _shouldShowAddStroke({
    required InspectorValues doc,
    required Parameter? strokeP,
    required Parameter? strokeWidthP,
    required String strokeId,
    required String strokeWidthId,
    required List<CardDeclaration> extraStrokes,
  }) {
    if (doc.actions.onAddStroke == null) return false;
    if (strokeP == null || extraStrokes.isNotEmpty) return true;
    return strokeWidthP != null &&
        _isStrokeActive(doc, strokeId, strokeWidthId, strokeWidthP.def);
  }

  static int _alignOf(Parameter? alignP, InspectorValues doc) {
    if (alignP == null || alignP.options.isEmpty) return 0;
    final idx = (doc.get(InspectorKey.value(alignP.id)) ?? alignP.def).round();
    final word = alignP.options.elementAtOrNull(idx)?.toLowerCase();
    return switch (word) {
      'inside' => -1,
      'outside' => 1,
      _ => 0,
    };
  }

  static FillPreviewStroke? _extraStrokeOf(
    CardDeclaration sc,
    InspectorValues doc,
  ) {
    Parameter? colorP, widthP, alignP;
    for (final p in sc.params) {
      if (p.id.endsWith(':stroke')) colorP = p;
      if (p.id.endsWith(':stroke_width')) widthP = p;
      if (p.id.endsWith(':stroke_align')) alignP = p;
    }
    if (widthP == null) return null;
    final parsed = colorP == null
        ? const <Color>[]
        : parseFillColors(doc.strings[InspectorKey.value(colorP.id)]);
    return (
      colors: parsed.isNotEmpty ? parsed : [Grey.g91],
      width: doc.get(InspectorKey.value(widthP.id)) ?? widthP.def,
      align: _alignOf(alignP, doc),
    );
  }
}

/// Compact 32px row for the Fill color/ramp (with inline color swatch bar when
/// solid) plus a quiet transparent/no-fill toggle.
class _FillRow extends StatefulWidget {
  const _FillRow({
    required this.doc,
    required this.fillRaw,
    required this.inlineBar,
  });

  final InspectorValues doc;
  final String fillRaw;
  final bool inlineBar;

  @override
  State<_FillRow> createState() => _FillRowState();
}

class _FillRowState extends State<_FillRow> {
  String _lastFilled = 'ffffff';
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final trimmed = widget.fillRaw.trim();
    final lower = trimmed.toLowerCase();
    final isNone = lower == 'none';
    final isBehind = lower == 'behind';
    if (!isNone && !isBehind && trimmed.isNotEmpty) _lastFilled = trimmed;
    final showBehind = _hovered || isBehind;
    final showNone = _hovered || isNone;
    final spatialDur = Motion.durOf(context, Motion.spatialFastDur);
    final spatialCurve = Motion.curveOf(context, Motion.spatialFastCurve);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Row(
        children: [
          Expanded(
            child: ColorLink(
              doc: widget.doc,
              id: InspectorKey.value('fill'),
              raw: widget.fillRaw,
              label: 'Fill',
              trailingHint: true,
              showSwatch: false,
              fillBar: widget.inlineBar,
            ),
          ),
          AnimatedSize(
            duration: spatialDur,
            curve: spatialCurve,
            alignment: Alignment.centerRight,
            child: (showBehind || showNone)
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showBehind) ...[
                        SizedBox(width: Shape.s(4)),
                        Tip(
                          isBehind
                              ? 'Restore fill color'
                              : 'Copy Background (sample layers behind)',
                          child: Pressable(
                            key: const ValueKey('fill:behind'),
                            onTap: () => widget.doc.str(
                              InspectorKey.value('fill'),
                              isBehind ? _lastFilled : 'behind',
                            ),
                            builder: (_, hot) => Container(
                              width: Shape.z(28),
                              height: Shape.z(32),
                              decoration: BoxDecoration(
                                color: isBehind
                                    ? Grey.g20
                                    : (hot ? Grey.g15 : Grey.g10),
                                border: isBehind
                                    ? Border.all(color: Grey.g38)
                                    : null,
                                borderRadius: Shape.round(6),
                              ),
                              alignment: Alignment.center,
                              child: CustomPaint(
                                size: const Size(12, 12),
                                painter: Draw(
                                  (c, s) => _drawCopyBehindGlyph(
                                    c,
                                    s,
                                    isBehind
                                        ? Grey.g95
                                        : (hot ? Grey.g91 : Grey.g56),
                                  ),
                                  (isBehind, hot),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (showNone) ...[
                        SizedBox(width: Shape.s(4)),
                        Tip(
                          isNone
                              ? 'Restore fill color'
                              : 'Transparent (no fill)',
                          child: Pressable(
                            key: const ValueKey('fill:transparent'),
                            onTap: () => widget.doc.str(
                              InspectorKey.value('fill'),
                              isNone ? _lastFilled : 'none',
                            ),
                            builder: (_, hot) => Container(
                              width: Shape.z(28),
                              height: Shape.z(32),
                              decoration: BoxDecoration(
                                color: isNone
                                    ? Grey.g20
                                    : (hot ? Grey.g15 : Grey.g10),
                                border: isNone
                                    ? Border.all(color: Grey.g38)
                                    : null,
                                borderRadius: Shape.round(6),
                              ),
                              alignment: Alignment.center,
                              child: CustomPaint(
                                size: const Size(12, 12),
                                painter: Draw(
                                  (c, s) => _drawTransparentGlyph(
                                    c,
                                    s,
                                    isNone
                                        ? Grey.g95
                                        : (hot ? Grey.g91 : Grey.g56),
                                  ),
                                  (isNone, hot),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

void _drawCopyBehindGlyph(Canvas c, Size s, Color col) {
  final back = Paint()
    ..color = col.withValues(alpha: 0.55)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.15;
  final front = Paint()
    ..color = col
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3;
  c
    ..drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(1.2, 1.2, s.width * 0.56, s.height * 0.56),
        const Radius.circular(1.8),
      ),
      back,
    )
    ..drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          s.width * 0.34,
          s.height * 0.34,
          s.width * 0.56,
          s.height * 0.56,
        ),
        const Radius.circular(1.8),
      ),
      front,
    );
}

void _drawTransparentGlyph(Canvas c, Size s, Color col) {
  final p = Paint()
    ..color = col
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3
    ..strokeCap = StrokeCap.round;
  c
    ..drawCircle(s.center(Offset.zero), s.width * 0.42, p)
    ..drawLine(Offset(2.2, s.height - 2.2), Offset(s.width - 2.2, 2.2), p);
}

/// Wrapper that maps an absorbed `Stroke` CardDeclaration onto [_StrokeLine].
class _ExtraStrokeLine extends StatelessWidget {
  const _ExtraStrokeLine(
    this.card, {
    super.key,
    required this.doc,
    required this.reserveAlignSlot,
    required this.reserveDetailsSlot,
    required this.reserveRemoveSlot,
  });
  final CardDeclaration card;
  final InspectorValues doc;
  final bool reserveAlignSlot;
  final bool reserveDetailsSlot;
  final bool reserveRemoveSlot;

  @override
  Widget build(BuildContext context) {
    Parameter? colorP, widthP, alignP;
    final details = <Parameter>[];
    for (final p in card.params) {
      if (p.id.endsWith(':stroke')) {
        colorP = p;
      } else if (p.id.endsWith(':stroke_width')) {
        widthP = p;
      } else if (p.id.endsWith(':stroke_align')) {
        alignP = p;
      } else {
        details.add(p);
      }
    }
    if (colorP == null || widthP == null) {
      return ParameterGrid(card.params);
    }
    final remove = doc.actions.onCardRemove;
    return _StrokeLine(
      doc: doc,
      colorId: InspectorKey.value(colorP.id),
      widthId: InspectorKey.value(widthP.id),
      widthParam: widthP,
      alignId: alignP == null ? null : InspectorKey.value(alignP.id),
      alignParam: alignP,
      label: 'Stroke',
      details: details,
      reserveAlignSlot: reserveAlignSlot,
      reserveDetailsSlot: reserveDetailsSlot,
      reserveRemoveSlot: reserveRemoveSlot,
      onRemove: remove == null
          ? null
          : () => remove(card.name, [for (final p in card.params) p.id]),
    );
  }
}

/// Slim 32px stroke row matching PathsStackItem's density: color/gradient
/// swatch + summary + compact width field + inline align toggle (center /
/// inside / outside) + optional expandable detail grid + thin vector ×.
class _StrokeLine extends StatefulWidget {
  const _StrokeLine({
    required this.doc,
    required this.colorId,
    required this.widthId,
    required this.widthParam,
    required this.alignId,
    required this.alignParam,
    required this.label,
    required this.details,
    required this.reserveAlignSlot,
    required this.reserveDetailsSlot,
    required this.reserveRemoveSlot,
    required this.onRemove,
  });

  final InspectorValues doc;
  final String colorId;
  final String widthId;
  final Parameter widthParam;
  final String? alignId;
  final Parameter? alignParam;
  final String label;
  final List<Parameter> details;
  final bool reserveAlignSlot;
  final bool reserveDetailsSlot;
  final bool reserveRemoveSlot;
  final VoidCallback? onRemove;

  @override
  State<_StrokeLine> createState() => _StrokeLineState();
}

bool _isStrokeActive(
  InspectorValues doc,
  String colorId,
  String widthId,
  double defWidth,
) {
  final width = doc.get(widthId) ?? defWidth;
  if (width.abs() > 1e-4) return true;
  if ((doc.keys[widthId] ?? KeyframeState.off) != KeyframeState.off) {
    return true;
  }
  return doc.layer.mixed.contains(widthId) || doc.layer.mixed.contains(colorId);
}

class _StrokeLineState extends State<_StrokeLine> {
  bool _open = false;
  bool _hovered = false;

  void _cycleAlign(int currentIdx, int count) {
    final id = widget.alignId;
    if (id == null || count < 2) return;
    final next = (currentIdx + 1) % count;
    widget.doc.set(id, next.toDouble());
  }

  List<Widget> _buildTrailingActions(
    Parameter? alignP,
    List<String> alignOpts,
    int alignIdx,
    int alignCode,
    String alignTip,
  ) => [
    if (alignP != null && alignOpts.length >= 2)
      Tip(
        alignTip,
        child: Pressable(
          key: ValueKey('stroke-align:${widget.alignId}'),
          onTap: () => _cycleAlign(alignIdx, alignOpts.length),
          builder: (_, hot) => SizedBox(
            width: Shape.z(24),
            height: Shape.z(24),
            child: Center(
              child: CustomPaint(
                size: const Size(14, 14),
                painter: Draw(
                  (c, s) => _drawStrokeAlignGlyph(
                    c,
                    s,
                    hot ? Grey.g95 : (alignCode == 0 ? Grey.g56 : Grey.g91),
                    alignCode,
                  ),
                  (hot, alignCode),
                ),
              ),
            ),
          ),
        ),
      )
    else if (widget.reserveAlignSlot)
      SizedBox(width: Shape.z(24)),
    if (widget.details.isNotEmpty)
      Pressable(
        key: ValueKey('stroke-more:${widget.widthId}'),
        tip: 'Stroke details',
        onTap: () => setState(() => _open = !_open),
        builder: (_, hot) => SizedBox(
          width: Shape.z(22),
          height: Shape.z(24),
          child: Center(
            child: Glyph(
              AppGlyphs.more,
              size: Shape.z(12),
              color: _open || hot ? Grey.g91 : Grey.g44,
            ),
          ),
        ),
      )
    else if (widget.reserveDetailsSlot)
      SizedBox(width: Shape.z(22)),
    if (widget.onRemove case final remove?)
      Pressable(
        key: ValueKey('stroke-remove:${widget.widthId}'),
        tip: 'Remove stroke',
        onTap: remove,
        builder: (_, hot) => SizedBox(
          width: Shape.z(22),
          height: Shape.z(24),
          child: Center(
            child: Glyph(
              AppGlyphs.close,
              size: Shape.z(10),
              color: hot ? Grey.g91 : Grey.g44,
            ),
          ),
        ),
      )
    else if (widget.reserveRemoveSlot)
      SizedBox(width: Shape.z(22)),
  ];

  @override
  Widget build(BuildContext context) {
    final raw = widget.doc.strings[widget.colorId] ?? '';
    final active = _isStrokeActive(
      widget.doc,
      widget.colorId,
      widget.widthId,
      widget.widthParam.def,
    );
    // Keep zero-width primary strokes calm at rest (no bright #FFFFFF swatch or
    // secondary buttons); hovering or raising width reveals them immediately.
    final showChrome = active || _hovered || _open || widget.onRemove != null;

    final alignP = widget.alignParam;
    final alignOpts = alignP?.options ?? const <String>[];
    final alignIdx = alignP != null && alignOpts.isNotEmpty
        ? (widget.doc.get(widget.alignId!) ?? alignP.def).round().clamp(
            0,
            alignOpts.length - 1,
          )
        : 0;
    final alignWord = alignOpts.elementAtOrNull(alignIdx)?.toLowerCase() ?? '';
    final alignCode = switch (alignWord) {
      'inside' => -1,
      'outside' => 1,
      _ => 0,
    };
    final alignTip = switch (alignCode) {
      -1 => 'Stroke align: Inside',
      1 => 'Stroke align: Outside',
      _ => 'Stroke align: Center (both)',
    };

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: showChrome ? Shape.z(32) : InspectorSkin.cell,
            margin: EdgeInsets.only(bottom: Shape.s(2)),
            padding: showChrome
                ? EdgeInsets.only(left: Shape.s(8), right: Shape.s(4))
                : EdgeInsets.zero,
            decoration: showChrome
                ? BoxDecoration(color: Grey.g10, borderRadius: Shape.round(6))
                : null,
            child: Row(
              children: [
                if (showChrome) ...[
                  ColorLink(
                    doc: widget.doc,
                    id: widget.colorId,
                    raw: raw,
                    emptyText: widget.label,
                  ),
                  SizedBox(width: Shape.s(4)),
                ],
                Expanded(
                  child: RowInfo(
                    keys: widget.doc.keys[widget.widthId] ?? KeyframeState.off,
                    child: InspectorNumberField(
                      widget.widthParam,
                      key: ValueKey('fill:${widget.widthId}'),
                      id: widget.widthId,
                      caption: widget.label,
                      compact: true,
                      showUnitWhenCompact: !showChrome,
                    ),
                  ),
                ),
                if (showChrome)
                  ..._buildTrailingActions(
                    alignP,
                    alignOpts,
                    alignIdx,
                    alignCode,
                    alignTip,
                  ),
              ],
            ),
          ),
          if (_open && widget.details.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(
                left: Shape.s(8),
                top: Shape.s(4),
                bottom: Shape.s(6),
              ),
              child: StrokeDetailsView(
                doc: widget.doc,
                colorId: widget.colorId,
                details: widget.details,
              ),
            ),
        ],
      ),
    );
  }
}

void _drawStrokeAlignGlyph(Canvas c, Size s, Color color, int align) {
  // Reference shape body (subtle filled square) so inside / center / outside
  // read unmistakably at 14px.
  final body = Rect.fromLTWH(3.5, 3.5, s.width - 7, s.height - 7);
  final fillPaint = Paint()..color = color.withValues(alpha: 0.22);
  final refStroke = Paint()
    ..color = color.withValues(alpha: 0.45)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.9;
  final strokePaint = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.8;

  if (align > 0) {
    // Outside: bright stroke outside the shaded shape body with a clear gap.
    c
      ..drawRect(body, fillPaint)
      ..drawRect(body.inflate(2.2), strokePaint);
  } else if (align < 0) {
    // Inside: outer boundary is thin; bright stroke sits inside the body.
    c
      ..drawRect(body.inflate(1.8), refStroke)
      ..drawRect(body.deflate(0.3), strokePaint);
  } else {
    // Center (both): bright stroke straddles the boundary with a center hairline.
    final mid = body.inflate(0.8);
    c
      ..drawRect(mid, fillPaint)
      ..drawRect(
        mid,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4,
      )
      ..drawRect(
        mid,
        Paint()
          ..color = Grey.g10
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );
  }
}

class _AddStrokeButton extends StatelessWidget {
  const _AddStrokeButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: Shape.s(2)),
    child: Pressable(
      key: const ValueKey('add-stroke'),
      onTap: onTap,
      builder: (_, hot) => Container(
        height: Shape.z(28),
        decoration: BoxDecoration(
          color: hot ? Grey.g15 : null,
          borderRadius: Shape.round(6),
          border: Border.all(
            color: Grey.g20,
            strokeAlign: BorderSide.strokeAlignInside,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          '+ Stroke',
          style: TextStyles.label(hot ? Grey.g76 : Grey.g44),
        ),
      ),
    ),
  );
}
