// Dedicated Text host card without duplicating Stage rendering:
// 1. Clipped horizontal text editor with in-well discrete typesetting pills
//    (Direction, Align, Metrics | Wrap, Kinsoku, Hanging)
// 2. Slim Font row + Transform-style 24px compact numeric rows for continuous
//    keyframeable typography parameters (Size, Slant, Baseline / Track, Line, Wrap at)
// 3. OpenType feature chip strip + variable-font axes
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart' show CardActions;
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/link_line.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart' show Swatch;
import 'package:motolii/inspector/controls/parameter_inference.dart';

import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/inspector/cards/text/text_craft.dart';
import 'package:motolii/inspector/cards/text/text_glyph_picker.dart';
import 'package:motolii/inspector/cards/text/text_marks.dart';
import 'package:motolii/inspector/cards/text/text_meta.dart';
import 'package:motolii/inspector/cards/text/text_notebook.dart';
import 'package:motolii/inspector/cards/text/text_ranges.dart';
import 'package:motolii/inspector/cards/text/text_transform_strip.dart';
import 'package:motolii/inspector/cards/text/text_typeset_bar.dart';
import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/painting/font_files.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;

/// The Text card's inside (see host_cards.dart).
class TextBody extends StatefulWidget {
  const TextBody(this.card, {super.key});
  final CardDeclaration card;

  /// Parameters drawn directly by TextBody (primary rows + Typesetting fold).
  static const drawn = {
    'text',
    'text_styles',
    'file',
    'size',
    'letter_spacing',
    'line_spacing',
    'italic',
    'align',
    'writing',
    'metrics',
    'kinsoku',
    'hanging',
    'hyphens',
    'auto_fit',
    'text_locale',
    'font_features',
    'font_palette',
    'tab_stops',
    'box_shape',
    'avoid_shape',
    'avoid_pad',
    'text_bg',
    'text_bg_mode',
    'text_bg_pad_x',
    'text_bg_pad_y',
    'text_bg_radius',
    'wrap',
    'wrap_at',
    'split',
  };

  @override
  State<TextBody> createState() => _TextBodyState();
}

/// The characters selected in the box, counted in Unicode characters as text_styles counts them.
typedef _Letters = ({int start, int count});

class _TextBodyState extends State<TextBody> {
  _RangeValues? _range;
  final _staleRanges = <_RangeValues>[];
  String? _made;
  final _axesBy = <String, List<FontAxis>>{};
  final _metaBy = <String, FontMeta>{};

  void _retireRange(_RangeValues old) {
    _staleRanges.add(old);
    // Defer disposal until after child widgets detach from the old range's watchers this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _flushStaleRanges());
  }

  void _flushStaleRanges() {
    if (_staleRanges.isEmpty) return;
    for (final r in _staleRanges) {
      r.dispose();
    }
    _staleRanges.clear();
  }

  FontMeta _metaOf(InspectorValues doc, String file) {
    if (file.isEmpty) return emptyFontMeta;
    if (_metaBy[file] case final m?) return m;
    final raw = doc.actions.fontMeta?.call(file) ?? '';
    if (raw.isNotEmpty) {
      return _metaBy[file] = parseFontMeta(raw);
    }
    if (_axesBy[file] case final a?) {
      return (
        features: const {},
        featureNames: const {},
        axes: a,
        palettes: 0,
        colorKind: '',
      );
    }
    _axesBy[file] = const [];
    fontFileAxes(file).then((a) {
      if (mounted) setState(() => _axesBy[file] = a);
    });
    return emptyFontMeta;
  }

  @override
  void initState() {
    super.initState();
    fontFilesReady.addListener(_onFontReady);
  }

  void _onFontReady() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    fontFilesReady.removeListener(_onFontReady);
    _flushStaleRanges();
    _range?.dispose();
    _range = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final x = InspectorScope.of(context), doc = x.doc;
    final textKey = InspectorKey.value('text');
    final stylesKey = InspectorKey.value('text_styles');
    final fileKey = InspectorKey.value('file');
    final letterSpacingKey = InspectorKey.value('letter_spacing');
    final text = doc.strings[textKey] ?? '',
        styles = doc.strings[stylesKey] ?? '',
        file = doc.strings[fileKey] ?? '';
    final wrapping = (doc.get(InspectorKey.value('wrap')) ?? 0).round() != 0;
    final loadedFamily = file.isEmpty ? null : fontFileFamily(file);
    final base = TextStyles.name(Grey.g95).copyWith(
      fontWeight: FontWeight.w400,
      fontFamily: loadedFamily,
      fontSize: notebookFontSize,
      height: notebookLineHeight,
    );
    final layer = {for (final p in widget.card.params) p.id: p};

    return ListenableBuilder(
      listenable: Listenable.merge([wordsPicked, textClassPicked]),
      builder: (context, _) {
        final p = wordsPicked.value;
        final picked = pickedLetters(text, p);
        final activeClass = picked != null ? null : textClassPicked.value;
        final scoped = picked != null || activeClass != null;
        final all = (start: 0, count: text.runes.length);
        final letters = picked ?? all;
        final font = activeClass != null
            ? fontFileOf(
                classValue(
                  styles,
                  activeClass,
                  'font-family',
                  otherwise: "'$file'",
                ),
              )
            : fontFileOf(
                rangeValue(
                  styles,
                  letters.start,
                  letters.count,
                  'font-family',
                  otherwise: "'$file'",
                ),
              );
        final shownFont = scoped ? font : file;
        final meta = _metaOf(doc, shownFont ?? '');
        final axes = meta.axes;
        final range = _values(
          doc,
          styles,
          letters,
          activeClass,
          scoped,
          axes,
          font,
        );

        Widget numCell(
          InspectorValues target,
          Parameter param, {
          String? label,
          String? tip,
          void Function(Canvas, Size, Color, double)? mark,
        }) {
          final cell = _CompactNumberCell(
            doc: target,
            tick: x.tick,
            param: param,
            label: label ?? param.label,
            mark: mark,
          );
          return tip == null ? cell : Tip(tip, child: cell);
        }

        // Compact 24px rows: 1 primary row (Size / Track / Line) for whole layer;
        // same slot switches to scoped overrides (Size % / Color / Track + Base) when range/class active.
        const trackTip =
            'Letter spacing (drag to scrub; Cmd+Opt+←/→ in box for pair kerning)';
        final glyphRow = !scoped
            ? <Widget>[
                if (layer['size'] case final s?)
                  numCell(doc, s, mark: drawTextSize),
                if (layer['letter_spacing'] case final t?)
                  numCell(
                    doc,
                    t,
                    label: 'Track',
                    tip: trackTip,
                    mark: drawTextTracking,
                  ),
                if (layer['line_spacing'] case final l?)
                  numCell(doc, l, label: 'Line', mark: drawTextLineHeight),
              ]
            : <Widget>[
                numCell(
                  range,
                  textSizeParam,
                  mark: (c, s, col, v) => drawTextSize(c, s, col, v / 1000),
                ),
                _CompactColorCell(doc: range, tick: x.tick),
                if (layer['letter_spacing'] case final t?)
                  numCell(
                    range,
                    textLikeParam(t, def: doc.get(letterSpacingKey) ?? 0),
                    label: 'Track',
                    tip: trackTip,
                    mark: drawTextTracking,
                  ),
              ];

        final flowRow = !scoped
            ? <Widget>[
                if (wrapping && layer['wrap_at'] != null)
                  numCell(doc, layer['wrap_at']!, mark: drawTextWrapWidth),
              ]
            : <Widget>[
                numCell(
                  range,
                  textBaselineParam,
                  label: 'Base',
                  mark: drawTextBaseline,
                ),
              ];

        final slantCell = !scoped && layer['italic'] != null
            ? numCell(doc, layer['italic']!, mark: drawTextSlant)
            : null;
        final avoidPadCell = !scoped && layer['avoid_pad'] != null
            ? numCell(doc, layer['avoid_pad']!, label: 'Pad')
            : null;
        final padXCell = !scoped && layer['text_bg_pad_x'] != null
            ? numCell(
                doc,
                layer['text_bg_pad_x']!,
                label: '',
                tip: 'Horizontal backdrop padding (× em)',
                mark: drawPadXMark,
              )
            : null;
        final padYCell = !scoped && layer['text_bg_pad_y'] != null
            ? numCell(
                doc,
                layer['text_bg_pad_y']!,
                label: '',
                tip: 'Vertical backdrop padding (× em)',
                mark: drawPadYMark,
              )
            : null;
        final radiusCell = !scoped && layer['text_bg_radius'] != null
            ? numCell(
                doc,
                layer['text_bg_radius']!,
                label: '',
                tip: 'Backdrop corner radius (× em)',
                mark: drawRadiusMark,
              )
            : null;

        final axisCells = <Widget>[
          for (final a in axes)
            numCell(
              range,
              _axis(a),
              mark: (c, s, col, v) =>
                  drawTextAxis(c, s, col, a.tag, v, a.min, a.max),
            ),
        ];

        final detected = detectedCharClasses(
          text,
          styles,
          detect: doc.actions.textClasses,
        );
        final fontLabel = picked != null
            ? 'Range font'
            : (activeClass != null
                  ? '${labelForClass(activeClass, detected)} font'
                  : 'Font');
        final canClearScope = picked != null
            ? hasRangeStyle(styles, picked.start, picked.count)
            : (activeClass != null &&
                  styledClasses(styles).contains(activeClass));

        void clearScope() {
          final next = picked != null
              ? clearRange(styles, picked.start, picked.count)
              : (activeClass != null
                    ? clearClassRule(styles, activeClass)
                    : styles);
          if (next != styles) doc.str(stylesKey, next);
        }

        void nudgeScope(String prop, double deltaEm, int caretUtf16) {
          final int s, cnt;
          if (picked != null) {
            s = picked.start;
            cnt = picked.count;
          } else {
            final safeCaret = caretUtf16.clamp(0, text.length);
            final before = text.substring(0, safeCaret).runes.length;
            if (before <= 0) return;
            s = before - 1;
            cnt = 1;
          }
          final next = nudgeRangeStyle(
            styles,
            s,
            cnt,
            prop,
            deltaEm,
            fallback: prop == 'letter-spacing'
                ? (doc.get(letterSpacingKey) ?? 0) / 1000.0
                : 0.0,
          );
          if (next != styles) doc.str(stylesKey, next);
        }

        final lacksMsg = !scoped ? (doc.strings['lacks'] ?? '') : '';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 1. Minimal ruled notebook editor with scope badge/Reset and pro Cmd+Opt+Arrow kerning.
            TextNotebook(
              doc: doc,
              layer: layer,
              text: text,
              styles: styles,
              base: base,
              pickedCount: picked?.count,
              activeClass: activeClass,
              canClearScope: canClearScope,
              onClearScope: clearScope,
              onExitScope: () {
                wordsPicked.value = null;
                textClassPicked.value = null;
              },
              onSelectClass: (cls) => textClassPicked.value = cls,
              hasStyleExpr: doc.actions.hasTextStyleExpr,
              onStyleExpr: doc.actions.onTextStyleExpr == null
                  ? null
                  : () => doc.actions.onTextStyleExpr!(activeClass),
              onNudgeKerning: (d, c) => nudgeScope('letter-spacing', d, c),
              onNudgeBaseline: (d, c) => nudgeScope('baseline-shift', d, c),
              styled: (t, style) =>
                  _spans(t, styles, style, highlightClass: activeClass),
              onDone: (said) => _typed(doc, text, said),
              onPick: (v) {
                _typing(doc, text, v.text);
                final hasSel = v.selection.isValid && !v.selection.isCollapsed;
                if (hasSel && textClassPicked.value != null) {
                  textClassPicked.value = null;
                }
                wordsPicked.value = hasSel
                    ? (
                        text: v.text,
                        start: v.selection.start,
                        end: v.selection.end,
                      )
                    : null;
              },
            ),

            // 2. Slim Font row (+ quiet Glyph Palette trigger, alternate glyph strip, and missing-glyph notice).
            if (layer.containsKey('file')) ...[
              SizedBox(height: Shape.s(5)),
              InspectorScope(
                doc: scoped ? range : doc,
                tick: x.tick,
                child: _FontRow(
                  label: fontLabel,
                  value: shownFont == null
                      ? 'Mixed'
                      : cleanFontDisplayName(shownFont),
                  scoped: scoped,
                ),
              ),
              if (picked != null &&
                  picked.count >= 1 &&
                  picked.count <= 4 &&
                  doc.actions.fontAlternates != null &&
                  (shownFont ?? '').isNotEmpty) ...[
                () {
                  final slice = String.fromCharCodes(
                    text.runes.skip(picked.start).take(picked.count),
                  );
                  final alts = parseFontAlternates(
                    doc.actions.fontAlternates!(shownFont!, slice),
                  );
                  if (alts.length < 2) return const SizedBox.shrink();
                  final curCss = rangeValue(
                    styles,
                    picked.start,
                    picked.count,
                    'font-feature-settings',
                  );
                  return Padding(
                    padding: EdgeInsets.only(top: Shape.s(3)),
                    child: TextAlternatesStrip(
                      alternates: alts,
                      activeCss: curCss,
                      onPick: (alt) {
                        // Default clears alternate tags while keeping unrelated OpenType features;
                        // picking a specific alternate replaces only its own tag so multiple
                        // orthogonal alternates (e.g. `jp90` + `salt=2`) compose cleanly.
                        final tokens = parseFeatureTokens(curCss ?? '');
                        final List<String> kept;
                        if (alt.tag == 'default') {
                          final altTags = {
                            for (final a in alts)
                              if (a.tag != 'default') a.tag,
                          };
                          kept = tokens
                              .where((t) => !altTags.contains(featureTagOf(t)))
                              .toList();
                        } else {
                          kept = tokens
                              .where((t) => featureTagOf(t) != alt.tag)
                              .toList();
                          kept.add(
                            alt.index <= 1
                                ? alt.tag
                                : '${alt.tag}=${alt.index}',
                          );
                        }
                        doc.str(
                          stylesKey,
                          styleRange(
                            styles,
                            picked.start,
                            picked.count,
                            'font-feature-settings',
                            formatFeatureCss(kept.join(' ')),
                          ),
                        );
                      },
                    ),
                  );
                }(),
              ],
              if (lacksMsg.isNotEmpty) ...[
                SizedBox(height: Shape.s(3)),
                _MissingGlyphRow(
                  message: lacksMsg,
                  onOpenFonts: () => openPanelLink(doc, fileKey, LinkTo.fonts),
                ),
              ],
            ],
            if (glyphRow.isNotEmpty) ...[
              SizedBox(height: InspectorSkin.tileGap),
              _CompactRow(glyphRow),
            ],
            if (flowRow.isNotEmpty) ...[
              SizedBox(height: InspectorSkin.tileGap),
              _CompactRow(flowRow),
            ],
            if (scoped) ...[
              SizedBox(height: InspectorSkin.tileGap),
              TextTransformStrip(
                value: parseGlyphTransform(
                  styles,
                  letters.start,
                  letters.count,
                  activeClass: activeClass,
                ),
                onGrab: doc.beginGesture,
                onDrop: doc.endGesture,
                onCancel: doc.cancelGesture,
                onChanged: (tf) => doc.str(
                  stylesKey,
                  applyGlyphTransformToStyles(
                    doc.strings[stylesKey] ?? styles,
                    letters.start,
                    letters.count,
                    tf,
                    activeClass: activeClass,
                  ),
                ),
              ),
            ],
            if (picked != null) ...[
              SizedBox(height: Shape.s(4)),
              TextSelectionDecorStrip(
                ruby: rangeValue(styles, picked.start, picked.count, 'ruby'),
                emphasis: rangeValue(
                  styles,
                  picked.start,
                  picked.count,
                  'emphasis',
                ),
                tatechuyoko:
                    (rangeValue(
                              styles,
                              picked.start,
                              picked.count,
                              'tatechuyoko',
                            ) ??
                            '')
                        .trim() ==
                    '1',
                vertical:
                    (doc.get(InspectorKey.value('writing')) ?? 0).round() == 1,
                onRuby: (reading) => doc.str(
                  stylesKey,
                  styleRange(
                    styles,
                    picked.start,
                    picked.count,
                    'ruby',
                    reading,
                  ),
                ),
                onEmphasis: (kind) => doc.str(
                  stylesKey,
                  styleRange(
                    styles,
                    picked.start,
                    picked.count,
                    'emphasis',
                    kind,
                  ),
                ),
                onTatechuyoko: (on) => doc.str(
                  stylesKey,
                  styleRange(
                    styles,
                    picked.start,
                    picked.count,
                    'tatechuyoko',
                    on ? '1' : null,
                  ),
                ),
              ),
            ],
            if (axisCells.isNotEmpty)
              for (var i = 0; i < axisCells.length; i += 3) ...[
                SizedBox(height: InspectorSkin.tileGap),
                _CompactRow(
                  axisCells.sublist(i, math.min(i + 3, axisCells.length)),
                ),
              ],
            TextDetailsFooter(
              doc: doc,
              layer: layer,
              scoped: scoped,
              supportedFeatures: meta.features,
              featureNames: meta.featureNames,
              fontFamily: loadedFamily,
              fontFile: shownFont ?? '',
              slantCell: slantCell,
              avoidPadCell: avoidPadCell,
              palettes: meta.palettes,
              colorKind: meta.colorKind,
              rawFeatures: scoped
                  ? (activeClass != null
                            ? classValue(
                                styles,
                                activeClass,
                                'font-feature-settings',
                              )
                            : rangeValue(
                                styles,
                                letters.start,
                                letters.count,
                                'font-feature-settings',
                              )) ??
                        ''
                  : null,
              scopeLabel: scoped
                  ? (activeClass != null
                        ? labelForClass(activeClass)
                        : 'Selection')
                  : null,
              onWriteFeatures: scoped
                  ? (nextTokens) {
                      final cssVal = formatFeatureCss(nextTokens);
                      final nextStyles = activeClass != null
                          ? styleClass(
                              styles,
                              activeClass,
                              'font-feature-settings',
                              cssVal,
                            )
                          : styleRange(
                              styles,
                              letters.start,
                              letters.count,
                              'font-feature-settings',
                              cssVal,
                            );
                      doc.str(stylesKey, nextStyles);
                    }
                  : null,
              onApplyBalance: (recipe) =>
                  doc.str(stylesKey, applyBalanceRecipe(styles, recipe)),
              onRollJitter: (seed) =>
                  doc.str(stylesKey, applyPlayfulJitter(text, styles, seed)),
              loadGlyphs: doc.actions.fontGlyphs,
              onInsertGlyph: doc.actions.fontGlyphs == null
                  ? null
                  : (gid) => _insertGlyph(doc, text, styles, gid, picked),
            ),
            if (!scoped &&
                (doc.strings[InspectorKey.value('text_bg')] ?? '')
                    .trim()
                    .isNotEmpty &&
                (doc.strings[InspectorKey.value('text_bg')] ?? '').trim() !=
                    'none') ...[
              SizedBox(height: Shape.s(5)),
              TextBackdropStrip(
                doc: doc,
                layer: layer,
                padXCell: padXCell,
                padYCell: padYCell,
                radiusCell: radiusCell,
              ),
            ],
          ],
        );
      },
    );
  }

  InspectorValues _values(
    InspectorValues doc,
    String styles,
    _Letters letters,
    String? activeClass,
    bool scoped,
    List<FontAxis> axes,
    String? font,
  ) {
    final made =
        '$styles|${letters.start}|${letters.count}|$activeClass|$scoped|$font|${axes.length}';
    if (_range != null && made == _made && identical(_range!.whole, doc)) {
      return _range!;
    }
    if (_range case final old?) _retireRange(old);
    _made = made;
    String? at(String property, String? otherwise) => activeClass != null
        ? classValue(styles, activeClass, property, otherwise: otherwise)
        : rangeValue(
            styles,
            letters.start,
            letters.count,
            property,
            otherwise: otherwise,
          );
    double? number(String? css, double Function(double) scale) =>
        _number(css).let(scale);
    final axesOf = activeClass != null
        ? [
            _variations(
              classValue(
                    styles,
                    activeClass,
                    'font-variation-settings',
                    otherwise: '',
                  ) ??
                  '',
            ),
          ]
        : [
            for (var i = letters.start; i < letters.start + letters.count; i++)
              _variations(
                rangeValue(
                      styles,
                      i,
                      1,
                      'font-variation-settings',
                      otherwise: '',
                    ) ??
                    '',
              ),
          ];
    final sizeKey = InspectorKey.value('size');
    final letterSpacingKey = InspectorKey.value('letter_spacing');
    final baselineKey = InspectorKey.value('baseline');
    final fileKey = InspectorKey.value('file');
    final fillKey = InspectorKey.value('fill');
    final stylesKey = InspectorKey.value('text_styles');
    final range = _RangeValues(doc)
      ..actions = CardActions(onSum: doc.actions.onSum);
    range.numberDefaults
      ..[sizeKey] = 100
      ..[letterSpacingKey] = doc.get(letterSpacingKey) ?? 0
      ..[baselineKey] = 0;
    for (final a in axes) {
      range.numberDefaults[InspectorKey.value('axis_${a.tag}')] = a.def;
    }
    range.numbers
      ..[sizeKey] = number(at('font-size', '100%'), (v) => v) ?? double.nan
      ..[letterSpacingKey] =
          number(at('letter-spacing', null), (v) => v * 1000) ??
          (doc.get(letterSpacingKey) ?? 0)
      ..[baselineKey] =
          number(at('baseline-shift', '0em'), (v) => v) ?? double.nan;
    for (final a in axes) {
      final each = {for (final m in axesOf) m[a.tag] ?? a.def};
      range.numbers[InspectorKey.value('axis_${a.tag}')] = each.length == 1
          ? each.first
          : double.nan;
    }
    range.numbers.removeWhere((_, v) => v.isNaN);
    if (font != null) range.strings[fileKey] = font;
    switch (at('color', 'fill')) {
      case 'fill':
        if (doc.strings[fillKey] case final f?) {
          range.strings[fillKey] = f.startsWith('#') ? f : '#$f';
        }
      case final c?:
        range.strings[fillKey] = c;
    }
    final shown = Map.of(range.numbers);
    final shownFont = range.strings[fileKey];
    final shownFill = range.strings[fillKey];
    String writeProp(String current, String property, String? value) =>
        activeClass != null
        ? styleClass(current, activeClass, property, value)
        : styleRange(current, letters.start, letters.count, property, value);

    range.addListener(() {
      if (!identical(_range, range)) return;
      var next = styles;
      if (range.strings[fileKey] != shownFont &&
          range.strings[fileKey] != null) {
        final f = range.strings[fileKey]!;
        next = writeProp(next, 'font-family', f.isEmpty ? null : "'$f'");
      }
      if (range.strings[fillKey] != shownFill &&
          range.strings[fillKey] != null) {
        next = writeProp(next, 'color', range.strings[fillKey]);
      }
      for (final e in range.numbers.entries) {
        if (shown[e.key] == e.value) continue;
        final v = e.value;
        if (e.key == sizeKey) {
          next = writeProp(next, 'font-size', '${_css(v)}%');
        } else if (e.key == letterSpacingKey) {
          next = writeProp(next, 'letter-spacing', '${_css(v / 1000)}em');
        } else if (e.key == baselineKey) {
          next = writeProp(next, 'baseline-shift', '${_css(v)}em');
        }
      }
      final changed = {
        for (final a in axes)
          if (range.numbers[InspectorKey.value('axis_${a.tag}')] case final v?
              when v != shown[InspectorKey.value('axis_${a.tag}')])
            a.tag: v,
      };
      if (changed.isNotEmpty) {
        if (activeClass != null) {
          final merged = {...axesOf.first, ...changed};
          next = styleClass(
            next,
            activeClass,
            'font-variation-settings',
            [for (final e in merged.entries) "'${e.key}' ${_css(e.value)}"]
                .join(', '),
          );
        } else {
          final each = [
            for (final m in axesOf) {...m, ...changed},
          ];
          next = styleRange(
            next,
            letters.start,
            letters.count,
            'font-variation-settings',
            null,
          );
          for (var from = 0, i = 1; i <= each.length; i++) {
            if (i < each.length && _same(each[i], each[from])) continue;
            next = styleRange(
              next,
              letters.start + from,
              i - from,
              'font-variation-settings',
              [
                for (final e in each[from].entries)
                  "'${e.key}' ${_css(e.value)}",
              ].join(', '),
            );
            from = i;
          }
        }
      }
      if (next != styles) doc.str(stylesKey, next);
    });
    return _range = range;
  }

  String? _before;
  String _sent = '';

  void _typing(InspectorValues doc, String text, String now) {
    final was = _before == null ? text : _sent;
    if (now == was) return;
    if (_before == null) {
      _before = text;
      doc.beginGesture();
    }
    _retype(doc, was, now);
    _sent = now;
  }

  void _typed(InspectorValues doc, String text, String? said) {
    final before = _before;
    if (before == null) {
      if (said != null) _retype(doc, text, said);
      return;
    }
    _before = null;
    final last = said ?? before;
    if (last != _sent) _retype(doc, _sent, last);
    doc.endGesture();
  }

  void _insertGlyph(
    InspectorValues doc,
    String text,
    String styles,
    int gid,
    _Letters? picked,
  ) {
    final runes = text.runes.toList();
    final start = picked != null ? picked.start : runes.length;
    final removeCount = picked != null ? picked.count : 0;
    const placeholder =
        0x25CC; // ◌ (Dotted Circle) placeholder carrying `glyph-id: <gid>`
    final nextRunes = <int>[
      ...runes.take(start),
      placeholder,
      ...runes.skip(start + removeCount),
    ];
    final nextText = String.fromCharCodes(nextRunes);
    final shifted = shiftRanges(styles, start, removeCount, 1);
    final nextStyles = styleRange(shifted, start, 1, 'glyph-id', '$gid');
    doc.beginGesture();
    doc.str(InspectorKey.value('text'), nextText);
    doc.str(InspectorKey.value('text_styles'), nextStyles);
    doc.endGesture();
  }

  void _retype(InspectorValues doc, String was, String said) {
    final a = was.runes.toList(), b = said.runes.toList();
    var head = 0;
    while (head < a.length && head < b.length && a[head] == b[head]) {
      head++;
    }
    var tail = 0;
    while (tail < a.length - head &&
        tail < b.length - head &&
        a[a.length - 1 - tail] == b[b.length - 1 - tail]) {
      tail++;
    }
    final stylesKey = InspectorKey.value('text_styles');
    final styles = doc.strings[stylesKey] ?? '';
    if (styles.isNotEmpty) {
      doc.strings[stylesKey] = shiftRanges(
        styles,
        head,
        a.length - head - tail,
        b.length - head - tail,
      );
    }
    doc.str(InspectorKey.value('text'), said);
  }
}

/// 24px compact scrubbable number cell matching Transform's compact rows, with
/// left-aligned micro label over the right-aligned number field so dragging
/// anywhere on the cell (including its label) scrubs the value.
class _CompactNumberCell extends StatelessWidget {
  const _CompactNumberCell({
    required this.doc,
    required this.tick,
    required this.param,
    required this.label,
    this.mark,
  });

  final InspectorValues doc;
  final int tick;
  final Parameter param;
  final String label;
  final void Function(Canvas, Size, Color, double)? mark;

  @override
  Widget build(BuildContext context) {
    final id = InspectorKey.value(param.id);
    return InspectorScope(
      doc: doc,
      tick: tick,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          RowInfo(
            keys: doc.keys[id] ?? KeyframeState.off,
            child: InspectorNumberField(
              param,
              id: id,
              caption: '',
              compact: true,
            ),
          ),
          IgnorePointer(
            child: Padding(
              padding: EdgeInsets.only(left: Shape.s(5)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (mark != null) ...[
                    ListenableBuilder(
                      listenable: doc.watch(id),
                      builder: (_, _) {
                        final v = doc.get(id) ?? param.def;
                        return CustomPaint(
                          size: const Size(10, 10),
                          painter: Draw((c, s) => mark!(c, s, Grey.g63, v), (
                            v,
                            label,
                          )),
                        );
                      },
                    ),
                    if (label.isNotEmpty) SizedBox(width: Shape.s(3)),
                  ],
                  if (label.isNotEmpty)
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(Grey.g63),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact 24px range color cell shown when letters are selected in the text box.
class _CompactColorCell extends StatelessWidget {
  const _CompactColorCell({required this.doc, required this.tick});

  final InspectorValues doc;
  final int tick;

  @override
  Widget build(BuildContext context) {
    final fillKey = InspectorKey.value('fill');
    final hex = doc.strings[fillKey] ?? '—';
    return InspectorScope(
      doc: doc,
      tick: tick,
      child: Container(
        height: InspectorSkin.cell,
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        decoration: BoxDecoration(
          color: InspectorSkin.well,
          borderRadius: Shape.round(6),
        ),
        child: Row(
          children: [
            Swatch(hex),
            SizedBox(width: Shape.s(5)),
            Expanded(
              child: LinkLine(to: LinkTo.colors, value: hex, id: fillKey),
            ),
          ],
        ),
      ),
    );
  }
}

/// 3-column aligned row of 24px compact cells.
class _CompactRow extends StatelessWidget {
  const _CompactRow(this.cells);
  final List<Widget> cells;

  @override
  Widget build(BuildContext context) {
    final g = InspectorSkin.tileGap;
    return Row(
      children: [
        for (var i = 0; i < cells.length; i++) ...[
          if (i > 0) SizedBox(width: g),
          Expanded(child: cells[i]),
        ],
        if (cells.length < 3) ...[
          SizedBox(width: g),
          Spacer(flex: 3 - cells.length),
        ],
      ],
    );
  }
}

/// Slim 28px Font link row.
class _FontRow extends StatelessWidget {
  const _FontRow({
    required this.label,
    required this.value,
    required this.scoped,
  });

  final String label;
  final String value;
  final bool scoped;

  @override
  Widget build(BuildContext context) => Container(
    height: Shape.z(28),
    padding: EdgeInsets.symmetric(horizontal: InspectorSkin.tilePad),
    decoration: BoxDecoration(
      color: InspectorSkin.well,
      borderRadius: Shape.round(6),
    ),
    child: Row(
      children: [
        Text(label, style: TextStyles.micro(scoped ? Accent.ink : Grey.g63)),
        SizedBox(width: Shape.s(8)),
        Expanded(
          child: LinkLine(
            to: LinkTo.fonts,
            value: value,
            id: InspectorKey.value('file'),
          ),
        ),
      ],
    ),
  );
}

/// Quiet clickable notice shown only when the active font is missing glyphs in the layer's text.
class _MissingGlyphRow extends StatelessWidget {
  const _MissingGlyphRow({required this.message, required this.onOpenFonts});

  final String message;
  final VoidCallback onOpenFonts;

  @override
  Widget build(BuildContext context) => Pressable(
    key: const ValueKey('text:lacks'),
    onTap: onOpenFonts,
    builder: (_, hot) => Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(7),
        vertical: Shape.s(4),
      ),
      decoration: BoxDecoration(
        color: hot ? Grey.g20 : InspectorSkin.well,
        borderRadius: Shape.round(5),
      ),
      child: Row(
        children: [
          Container(
            width: Shape.z(5),
            height: Shape.z(5),
            decoration: const BoxDecoration(
              color: Role.warning,
              shape: BoxShape.circle,
            ),
          ),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: Text(
              message,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.micro(Grey.g91),
            ),
          ),
          SizedBox(width: Shape.s(4)),
          Text('Fonts ↗', style: TextStyles.micro(hot ? Grey.g95 : Grey.g63)),
        ],
      ),
    ),
  );
}

class _RangeValues extends InspectorValues {
  _RangeValues(this.whole) : super(whole.kind);
  final InspectorValues whole;

  @override
  void str(String id, String x) {
    // Panel links (Font/Color) write route.at + route on the scoped InspectorScope; forward to the host doc.
    if (id == InspectorRoute.pathKey) {
      final at = strings.remove(InspectorRoute.aimKey);
      if (at != null) {
        whole.strings[InspectorRoute.aimKey] = at;
      } else {
        whole.strings.remove(InspectorRoute.aimKey);
      }
      whole.str(InspectorRoute.pathKey, x);
      return;
    }
    super.str(id, x);
  }

  @override
  void beginGesture() {
    whole.beginGesture();
    super.beginGesture();
  }

  @override
  void endGesture() {
    super.endGesture();
    whole.endGesture();
  }
}

InlineSpan _spans(
  String text,
  String styles,
  TextStyle base, {
  String? highlightClass,
}) {
  final allRules = readClassRules(styles);
  final charRules = <TextClassRule>[
    for (final c in allRules)
      if (!isRegexRule(c.name)) c,
  ];
  final regexRules = <(TextClassRule, Set<int>)>[
    for (final c in allRules)
      if (isRegexRule(c.name)) (c, regexMatchRunes(text, c.name)),
  ];
  final ranges = readRanges(styles);
  if (allRules.isEmpty && ranges.isEmpty && highlightClass == null) {
    return TextSpan(text: text, style: base);
  }
  final highlightRunes = highlightClass != null && isRegexRule(highlightClass)
      ? regexMatchRunes(text, highlightClass)
      : null;
  final runes = text.runes.toList(), runs = <TextSpan>[];
  (Map<String, String>, bool, bool) styleAt(int i) {
    final sets = <String, String>{};
    for (final c in charRules) {
      if (charMatchesClassAt(runes, i, c.name)) sets.addAll(c.sets);
    }
    for (final (r, hits) in regexRules) {
      if (hits.contains(i)) sets.addAll(r.sets);
    }
    var hasPos = false;
    for (final r in ranges) {
      if (i >= r.start && i < r.start + r.count && r.sets.isNotEmpty) {
        sets.addAll(r.sets);
        hasPos = true;
      }
    }
    final lit = highlightClass == null
        ? false
        : (highlightRunes != null
              ? highlightRunes.contains(i)
              : charMatchesClassAt(runes, i, highlightClass));
    return (sets, lit, hasPos);
  }

  var from = 0;
  for (var i = 1; i <= runes.length; i++) {
    final (sets, lit, hasPos) = styleAt(from);
    if (i < runes.length) {
      final (nextSets, nextLit, nextPos) = styleAt(i);
      if (nextLit == lit && nextPos == hasPos && _same(nextSets, sets)) {
        continue;
      }
    }
    final s = _style(base, sets);
    runs.add(
      TextSpan(
        text: String.fromCharCodes(runes, from, i),
        style: lit
            ? s.copyWith(backgroundColor: Accent.fill.withValues(alpha: 0.18))
            : (hasPos
                  ? s.copyWith(
                      decoration: TextDecoration.underline,
                      decorationStyle: TextDecorationStyle.dotted,
                      decorationColor: Accent.fill.withValues(alpha: 0.55),
                    )
                  : s),
      ),
    );
    from = i;
  }
  return TextSpan(style: base, children: runs);
}

double? _number(String? css) => css == null
    ? null
    : double.tryParse(css.replaceAll(RegExp(r'[^-0-9.]'), ''));

bool _same<V>(Map<String, V> a, Map<String, V> b) =>
    a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

/// Preview-safe bounds so extreme per-range font sizes or tracking never
/// overflow the inspector's text box into surrounding cards.
const double _previewMinSize = 9.0;
const double _previewMaxSize = 26.0;

TextStyle _style(TextStyle base, Map<String, String> sets) {
  final rawSize =
      (base.fontSize ?? 15) * ((_number(sets['font-size']) ?? 100) / 100);
  final size = rawSize.clamp(_previewMinSize, _previewMaxSize);
  final font = fontFileOf(sets['font-family']);
  return base.copyWith(
    fontFamily: font == null ? null : fontFileFamily(font),
    fontFamilyFallback: font == null || base.fontFamily == null
        ? null
        : [base.fontFamily!],
    fontSize: size,
    color: colorOfHex(sets['color'] ?? ''),
    letterSpacing: _number(sets['letter-spacing'])
        .let((em) => (em * size).clamp(-4.0, 12.0)),
    fontVariations: [
      for (final e in _variations(
        sets['font-variation-settings'] ?? '',
      ).entries)
        FontVariation(e.key, e.value),
    ],
  );
}

Map<String, double> _variations(String css) => {
  for (final m in RegExp(r"""['"](\w{4})['"]\s+(-?[0-9.]+)""").allMatches(css))
    m[1]!: double.parse(m[2]!),
};

String _css(double v) => formatCssNumber(v);

Parameter _axis(FontAxis a) => Parameter(
  id: 'axis_${a.tag}',
  label: a.name,
  look: ParameterLook.bar,
  min: a.min,
  max: a.max,
  def: a.def,
  dec: a.max - a.min > 10 ? 0 : 2,
);

extension<T extends Object> on T? {
  R? let<R>(R Function(T) f) => this == null ? null : f(this as T);
}
