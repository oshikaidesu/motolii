// Collapsible Typesetting (`Slant`, `Split`, `Metrics`, `Kinsoku`, `Hanging`) and OpenType
// feature (`v_font_features`) folds for the Text card so secondary typography controls stay
// tucked behind quiet 1-line summaries until needed.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/well_pill.dart' show maybeTip;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/text/text_craft.dart';
import 'package:motolii/inspector/text/text_meta.dart';
import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart'
    show Chip, ChipLook, IconPress, Pressable, Segmented;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;

/// Unified left label column width across all segmented / swatch rows in Text folds.
double get _foldLabelWidth => Shape.z(44);

/// Collapsible `Typesetting` fold holding secondary typography parameters (`Slant`, `Split`,
/// `Metrics`, `Kinsoku`, `Hanging`, `Hyphen`, `Auto-fit`, `Locale`, color-font `Palette`,
/// and 1-click optical Balance / playful Jitter / Specimen polish) so the primary Text card
/// stays calm across all scripts.
class TextTypesetFold extends StatefulWidget {
  const TextTypesetFold({
    required this.doc,
    required this.layer,
    this.slantCell,
    this.palettes = 0,
    this.colorKind = '',
    this.onApplyBalance,
    this.onRollJitter,
    super.key,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final Widget? slantCell;
  final int palettes;
  final String colorKind;
  final ValueChanged<BalanceRecipe>? onApplyBalance;
  final ValueChanged<int>? onRollJitter;

  @override
  State<TextTypesetFold> createState() => _TextTypesetFoldState();
}

class _TextTypesetFoldState extends State<TextTypesetFold> {
  int _jitterSeed = 5;

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final layer = widget.layer;
    final hasMetrics = layer.containsKey('metrics');
    final hasKinsoku = layer.containsKey('kinsoku');
    final hasHanging = layer.containsKey('hanging');
    final hasHyphens = layer.containsKey('hyphens');
    final hasAutoFit = layer.containsKey('auto_fit');
    final hasLocale = layer.containsKey('text_locale');
    final hasPalette = widget.palettes > 1 && layer.containsKey('font_palette');
    final hasSplit = layer.containsKey('split');
    final hasPolish =
        widget.onApplyBalance != null || widget.onRollJitter != null;
    if (widget.slantCell == null &&
        !hasMetrics &&
        !hasKinsoku &&
        !hasHanging &&
        !hasHyphens &&
        !hasAutoFit &&
        !hasLocale &&
        !hasPalette &&
        !hasSplit &&
        !hasPolish) {
      return const SizedBox.shrink();
    }

    final slant = doc.get(InspectorKey.value('italic')) ?? 0.0;
    final metrics = (doc.get(InspectorKey.value('metrics')) ?? 0).round().clamp(
      0,
      2,
    );
    final kinsoku = (doc.get(InspectorKey.value('kinsoku')) ?? 0).round().clamp(
      0,
      3,
    );
    final hanging = (doc.get(InspectorKey.value('hanging')) ?? 0) > 0.5;
    final hyphens = (doc.get(InspectorKey.value('hyphens')) ?? 0) > 0.5;
    final autoFit = (doc.get(InspectorKey.value('auto_fit')) ?? 0) > 0.5;
    final smartType = doc.flags['text.smart'] ?? false;
    final locale = (doc.get(InspectorKey.value('text_locale')) ?? 0)
        .round()
        .clamp(0, 5);
    final palette = (doc.get(InspectorKey.value('font_palette')) ?? 0)
        .round()
        .clamp(0, widget.palettes > 0 ? widget.palettes - 1 : 0);
    final split = (doc.get(InspectorKey.value('split')) ?? 0).round().clamp(
      0,
      3,
    );

    const localeLabels = ['Auto', 'JP', 'SC', 'TC', 'KR', 'EN'];
    final summary = <String>[
      if (slant.abs() >= 0.1)
        'Slant ${slant.toStringAsFixed(slant == slant.roundToDouble() ? 0 : 1)}°',
      if (hasSplit && split != 0)
        const ['', 'Letters', 'Words', 'Lines'][split],
      if (hasMetrics && metrics != 0) const ['', 'palt', 'halt'][metrics],
      if (hasKinsoku && kinsoku != 0)
        const ['', 'Strict', 'Loose', 'No kinsoku'][kinsoku],
      if (hasHanging && hanging) 'Hanging',
      if (hasHyphens && hyphens) 'Hyphen',
      if (hasAutoFit && autoFit) 'Auto-fit',
      if (smartType) 'Smart',
      if (hasLocale && locale != 0) localeLabels[locale],
      if (hasPalette && palette > 0) 'Palette ${palette + 1}',
    ];

    final open = doc.flags['text.typeset'] ?? false;

    return InspectorFold(
      triggerKey: const ValueKey('text:typesetting:toggle'),
      label: 'Typesetting',
      summary: summary.isNotEmpty ? summary.join(' · ') : null,
      open: open,
      onChanged: (v) => doc.flag('text.typeset', v),
      panel: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.slantCell != null) ...[
            widget.slantCell!,
            SizedBox(height: Shape.s(4)),
          ],
          if (hasSplit) ...[
            _LabeledSegmentRow(
              label: 'Split',
              segmentKey: const ValueKey('text:split'),
              itemKeys: const [
                ValueKey('text:split:0'),
                ValueKey('text:split:1'),
                ValueKey('text:split:2'),
                ValueKey('text:split:3'),
              ],
              items: const ['None', 'Letters', 'Words', 'Lines'],
              index: split,
              onChanged: (i) =>
                  doc.set(InspectorKey.value('split'), i.toDouble()),
            ),
            SizedBox(height: Shape.s(4)),
          ],
          if (hasMetrics || hasKinsoku)
            Row(
              children: [
                if (hasMetrics)
                  Expanded(
                    child: _FoldCyclePill(
                      key: const ValueKey('text:metrics'),
                      label: 'Metrics',
                      value: const ['Fixed', 'palt', 'halt'][metrics],
                      active: metrics != 0,
                      tip: const [
                        'Fixed width (full-width monospace grid)',
                        'Proportional metrics (palt + kern)',
                        'Half-width punctuation (halt)',
                      ][metrics],
                      onTap: () => doc.set(
                        InspectorKey.value('metrics'),
                        ((metrics + 1) % 3).toDouble(),
                      ),
                    ),
                  ),
                if (hasMetrics && hasKinsoku) SizedBox(width: Shape.s(4)),
                if (hasKinsoku)
                  Expanded(
                    child: _FoldCyclePill(
                      key: const ValueKey('text:kinsoku'),
                      label: 'Break',
                      value: const ['Auto', 'Strict', 'Loose', 'Off'][kinsoku],
                      active: kinsoku != 0,
                      tip: const [
                        'Line break (kinsoku): Normal',
                        'Line break (kinsoku): Strict',
                        'Line break (kinsoku): Loose',
                        'Line break (kinsoku): Off',
                      ][kinsoku],
                      onTap: () => doc.set(
                        InspectorKey.value('kinsoku'),
                        ((kinsoku + 1) % 4).toDouble(),
                      ),
                    ),
                  ),
              ],
            ),
          if (hasHanging || hasHyphens) ...[
            SizedBox(height: Shape.s(4)),
            Row(
              children: [
                if (hasHanging)
                  Expanded(
                    child: _FoldCyclePill(
                      key: const ValueKey('text:hanging'),
                      label: 'Hang',
                      value: hanging ? 'On' : 'Off',
                      active: hanging,
                      tip: hanging
                          ? 'Hanging punctuation ON (、。，． hang past margin)'
                          : 'Hanging punctuation OFF — click to hang 、。，． past margin',
                      onTap: () => doc.set(
                        InspectorKey.value('hanging'),
                        hanging ? 0 : 1,
                      ),
                    ),
                  ),
                if (hasHanging && hasHyphens) SizedBox(width: Shape.s(4)),
                if (hasHyphens)
                  Expanded(
                    child: _FoldCyclePill(
                      key: const ValueKey('text:hyphens'),
                      label: 'Hyphen',
                      value: hyphens ? 'On' : 'Off',
                      active: hyphens,
                      tip: hyphens
                          ? 'Auto hyphenation ON (breaks long Latin words with -)'
                          : 'Auto hyphenation OFF — click to enable hyphenation',
                      onTap: () => doc.set(
                        InspectorKey.value('hyphens'),
                        hyphens ? 0 : 1,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          SizedBox(height: Shape.s(4)),
          Row(
            children: [
              if (hasAutoFit)
                Expanded(
                  child: _FoldCyclePill(
                    key: const ValueKey('text:auto_fit'),
                    label: 'Fit',
                    value: autoFit ? 'Shrink' : 'Off',
                    active: autoFit,
                    tip: autoFit
                        ? 'Auto-fit ON — shrinks font size to stay inside box'
                        : 'Auto-fit OFF — click to shrink overflowing text into box',
                    onTap: () => doc.set(
                      InspectorKey.value('auto_fit'),
                      autoFit ? 0 : 1,
                    ),
                  ),
                ),
              if (hasAutoFit) SizedBox(width: Shape.s(4)),
              Expanded(
                child: _FoldCyclePill(
                  key: const ValueKey('text:smart_type'),
                  label: 'Smart',
                  value: smartType ? '→ —' : 'Off',
                  active: smartType,
                  tip: smartType
                      ? 'Smart typography ON (-> →, -- —, --> ⟶, ... …, 1/2 ½)'
                      : 'Smart typography OFF — click to convert ->, --, ..., 1/2 while typing',
                  onTap: () => doc.flag('text.smart', !smartType),
                ),
              ),
            ],
          ),
          if (hasLocale) ...[
            SizedBox(height: Shape.s(4)),
            _LabeledSegmentRow(
              label: 'Locale',
              segmentKey: const ValueKey('text:locale'),
              items: localeLabels,
              index: locale,
              onChanged: (i) =>
                  doc.set(InspectorKey.value('text_locale'), i.toDouble()),
            ),
          ],
          if (hasPalette) ...[
            SizedBox(height: Shape.s(4)),
            maybeTip(
              context,
              widget.colorKind.isEmpty
                  ? 'Color font palette (CPAL)'
                  : 'Color font palette (${widget.colorKind.toUpperCase()} CPAL)',
              Row(
                children: [
                  SizedBox(
                    width: _foldLabelWidth,
                    child: Text('Palette', style: TextStyles.micro(Grey.g63)),
                  ),
                  Expanded(
                    child: widget.palettes <= 5
                        ? Segmented(
                            key: const ValueKey('text:palette'),
                            items: [
                              for (var i = 0; i < widget.palettes; i++)
                                '${i + 1}',
                            ],
                            index: palette,
                            subtle: true,
                            compact: true,
                            onChanged: (i) => doc.set(
                              InspectorKey.value('font_palette'),
                              i.toDouble(),
                            ),
                          )
                        : _FoldCyclePill(
                            key: const ValueKey('text:palette'),
                            label: 'CPAL',
                            value: '${palette + 1} / ${widget.palettes}',
                            active: palette != 0,
                            tip: 'Cycle OpenType CPAL color palette',
                            onTap: () => doc.set(
                              InspectorKey.value('font_palette'),
                              ((palette + 1) % widget.palettes).toDouble(),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ],
          if (hasPolish) ...[
            SizedBox(height: Shape.s(6)),
            Wrap(
              spacing: Shape.s(4),
              runSpacing: Shape.s(4),
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.onApplyBalance case final onBal?)
                  for (final r in balanceRecipes)
                    maybeTip(
                      context,
                      r.tip,
                      Chip(
                        key: ValueKey('text:balance:${r.id}'),
                        label: r.label,
                        look: ChipLook.tool,
                        onTap: () => onBal(r),
                      ),
                    ),
                if (widget.onRollJitter case final onJit?)
                  JitterDiceButton(
                    face: ((_jitterSeed - 1) % 6) + 1,
                    onRoll: () {
                      final next = _jitterSeed + 1;
                      setState(() => _jitterSeed = next);
                      onJit(next);
                    },
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Collapsible `Backdrop` fold providing non-destructive auto-sizing text boxes
/// (座布団: unified block or per-line, with independent Pad X / Pad Y and corner Radius).
class TextBackdropFold extends StatelessWidget {
  const TextBackdropFold({required this.doc, required this.layer, super.key});

  final InspectorValues doc;
  final Map<String, Parameter> layer;

  static const _swatches = <(String label, String hex)>[
    ('Off', ''),
    ('Ink', '#16181DE6'),
    ('Paper', '#F5F6F8F2'),
    ('Crimson', '#C9364AE6'),
    ('Lime', '#B8E600E6'),
  ];
  static const _padXSteps = [0.15, 0.35, 0.6, 1.0];
  static const _padYSteps = [0.08, 0.18, 0.35, 0.6];
  static const _radSteps = [0.0, 0.15, 0.3, 0.8];

  static int _closest(double v, List<double> steps) {
    var best = 0;
    var dist = (v - steps[0]).abs();
    for (var i = 1; i < steps.length; i++) {
      final d = (v - steps[i]).abs();
      if (d < dist) {
        best = i;
        dist = d;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    if (!layer.containsKey('text_bg')) return const SizedBox.shrink();
    final bgKey = InspectorKey.value('text_bg');
    final modeKey = InspectorKey.value('text_bg_mode');
    final padXKey = InspectorKey.value('text_bg_pad_x');
    final padYKey = InspectorKey.value('text_bg_pad_y');
    final radKey = InspectorKey.value('text_bg_radius');

    final bgRaw = (doc.strings[bgKey] ?? '').trim();
    final enabled = bgRaw.isNotEmpty && bgRaw != 'none';
    final mode = (doc.get(modeKey) ?? 0).round().clamp(0, 1);
    final padX = (doc.get(padXKey) ?? 0.35).clamp(0.0, 3.0);
    final padY = (doc.get(padYKey) ?? 0.18).clamp(0.0, 3.0);
    final rad = (doc.get(radKey) ?? 0.20).clamp(0.0, 2.0);
    final open = doc.flags['text.backdrop'] ?? false;

    final summary = enabled
        ? '${mode == 1 ? 'Line' : 'Block'} · ${bgRaw.toUpperCase()}'
        : null;

    return InspectorFold(
      triggerKey: const ValueKey('text:backdrop:toggle'),
      label: 'Backdrop',
      summary: summary,
      open: open,
      onChanged: (v) => doc.flag('text.backdrop', v),
      panel: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              SizedBox(
                width: _foldLabelWidth,
                child: Text('Fill', style: TextStyles.micro(Grey.g63)),
              ),
              for (var i = 0; i < _swatches.length; i++) ...[
                if (i > 0) SizedBox(width: Shape.s(4)),
                Expanded(
                  child: () {
                    final (label, hex) = _swatches[i];
                    final selected = hex.isEmpty
                        ? !enabled
                        : bgRaw.toUpperCase() == hex.toUpperCase();
                    final parsed = hex.isEmpty ? null : colorOfHex(hex);
                    return maybeTip(
                      context,
                      hex.isEmpty ? 'No backdrop' : '$label ($hex)',
                      Pressable(
                        key: ValueKey('text:backdrop:swatch:$i'),
                        onTap: () => doc.str(bgKey, hex),
                        tactile: true,
                        builder: (_, hot) => Container(
                          height: Shape.z(20),
                          padding: selected
                              ? const EdgeInsets.all(1.5)
                              : EdgeInsets.zero,
                          decoration: BoxDecoration(
                            color: selected ? WindowTokens.card : null,
                            borderRadius: Shape.round(4),
                            border: Border.all(
                              color: selected
                                  ? Grey.g95
                                  : (hot ? Grey.g44 : Grey.g26),
                              width: selected ? 1.5 : 1,
                            ),
                          ),
                          child: Container(
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color:
                                  parsed ??
                                  (hot ? Grey.g20 : InspectorSkin.well),
                              borderRadius: Shape.round(selected ? 2.5 : 3),
                            ),
                            child: hex.isEmpty
                                ? Text(
                                    'Off',
                                    style:
                                        TextStyles.micro(
                                          selected ? Grey.g95 : Grey.g63,
                                        ).copyWith(
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : null,
                                        ),
                                  )
                                : null,
                          ),
                        ),
                      ),
                    );
                  }(),
                ),
              ],
            ],
          ),
          if (enabled) ...[
            SizedBox(height: Shape.s(4)),
            Row(
              children: [
                SizedBox(
                  width: _foldLabelWidth,
                  child: Text('Hex', style: TextStyles.micro(Grey.g63)),
                ),
                Expanded(
                  child: _InlinePathField(
                    fieldKey: const ValueKey('text:backdrop:hex'),
                    value: bgRaw,
                    hint: '#RRGGBBAA',
                    onDone: (v) => doc.str(bgKey, v),
                  ),
                ),
              ],
            ),
            SizedBox(height: Shape.s(4)),
            _LabeledSegmentRow(
              label: 'Mode',
              segmentKey: const ValueKey('text:backdrop:mode'),
              items: const ['Block', 'Line'],
              index: mode,
              onChanged: (i) => doc.set(modeKey, i.toDouble()),
            ),
            SizedBox(height: Shape.s(4)),
            _LabeledSegmentRow(
              label: 'Pad X',
              segmentKey: const ValueKey('text:backdrop:padx'),
              items: const ['0.15×', '0.35×', '0.6×', '1×'],
              index: _closest(padX, _padXSteps),
              onChanged: (i) => doc.set(padXKey, _padXSteps[i]),
            ),
            SizedBox(height: Shape.s(4)),
            _LabeledSegmentRow(
              label: 'Pad Y',
              segmentKey: const ValueKey('text:backdrop:pady'),
              items: const ['0.08×', '0.18×', '0.35×', '0.6×'],
              index: _closest(padY, _padYSteps),
              onChanged: (i) => doc.set(padYKey, _padYSteps[i]),
            ),
            SizedBox(height: Shape.s(4)),
            _LabeledSegmentRow(
              label: 'Round',
              segmentKey: const ValueKey('text:backdrop:radius'),
              items: const ['0', '0.15×', '0.3×', 'Pill'],
              index: _closest(rad, _radSteps),
              onChanged: (i) => doc.set(radKey, _radSteps[i]),
            ),
          ],
        ],
      ),
    );
  }
}

/// Collapsible `Flow & Tabs` fold for freeform text box shapes (`box_shape`),
/// wrap-around obstacles (`avoid_shape` + `avoid_pad`), and tab stops + leaders (`tab_stops`).
class TextFlowFold extends StatelessWidget {
  const TextFlowFold({required this.doc, required this.layer, super.key});

  final InspectorValues doc;
  final Map<String, Parameter> layer;

  static const _boxPresets = ['', 'circle', 'diamond', 'arch'];
  static const _boxLabels = ['Rect', 'Circle', 'Diamond', 'Arch', 'Path'];
  static const _avoidPresets = ['', 'circle', 'left', 'right'];
  static const _avoidLabels = ['Off', 'Circle', 'Left', 'Right', 'Path'];
  static const _leaderCycle = <String?>[null, '.', '-', '_', '・'];

  static int _presetIndex(String raw, List<String> presets) {
    final s = raw.trim();
    if (s.isEmpty || s.toLowerCase() == 'rect' || s.toLowerCase() == 'none') {
      return 0;
    }
    final hit = presets.indexOf(s.toLowerCase());
    return hit >= 0 ? hit : presets.length;
  }

  static String _leaderDisplay(String? ch) => switch (ch) {
    null || '' => 'None',
    '.' => '···',
    '-' => '---',
    '_' => '___',
    '・' => '・・・',
    final c => '$c$c$c',
  };

  @override
  Widget build(BuildContext context) {
    final hasBox = layer.containsKey('box_shape');
    final hasAvoid = layer.containsKey('avoid_shape');
    final hasTabs = layer.containsKey('tab_stops');
    if (!hasBox && !hasAvoid && !hasTabs) return const SizedBox.shrink();

    final boxKey = InspectorKey.value('box_shape');
    final avoidKey = InspectorKey.value('avoid_shape');
    final padKey = InspectorKey.value('avoid_pad');
    final tabsKey = InspectorKey.value('tab_stops');

    final boxRaw = doc.strings[boxKey] ?? '';
    final avoidRaw = doc.strings[avoidKey] ?? '';
    final padVal = (doc.get(padKey) ?? 0.3).clamp(0.0, 4.0);
    final tabsRaw = doc.strings[tabsKey] ?? '';
    final stops = parseTabStops(tabsRaw);

    final boxIdx = _presetIndex(boxRaw, _boxPresets);
    final avoidIdx = _presetIndex(avoidRaw, _avoidPresets);

    final summary = <String>[
      if (hasBox && boxIdx != 0) _boxLabels[boxIdx],
      if (hasAvoid && avoidIdx != 0) 'Avoid ${_avoidLabels[avoidIdx]}',
      if (hasTabs && stops.isNotEmpty)
        '${stops.length} ${stops.length == 1 ? 'tab' : 'tabs'}',
    ];
    final open = doc.flags['text.flow'] ?? false;

    void writeStops(List<TabStopSpec> next) =>
        doc.str(tabsKey, formatTabStops(next));

    return InspectorFold(
      triggerKey: const ValueKey('text:flow:toggle'),
      label: 'Flow & Tabs',
      summary: summary.isNotEmpty ? summary.join(' · ') : null,
      open: open,
      onChanged: (v) => doc.flag('text.flow', v),
      panel: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasBox) ...[
            _LabeledSegmentRow(
              label: 'Box',
              segmentKey: const ValueKey('text:box_shape'),
              items: _boxLabels,
              index: boxIdx,
              onChanged: (i) {
                if (i < _boxPresets.length) {
                  doc.str(boxKey, _boxPresets[i]);
                } else if (boxIdx < _boxPresets.length) {
                  doc.str(boxKey, 'M 50 0 L 100 50 L 50 100 L 0 50 Z');
                }
              },
            ),
            if (boxIdx == _boxPresets.length) ...[
              SizedBox(height: Shape.s(3)),
              _InlinePathField(
                fieldKey: const ValueKey('text:box_shape:path'),
                value: boxRaw,
                hint: 'SVG path (M... Z)',
                onDone: (v) => doc.str(boxKey, v),
              ),
            ],
            SizedBox(height: Shape.s(4)),
          ],
          if (hasAvoid) ...[
            _LabeledSegmentRow(
              label: 'Avoid',
              segmentKey: const ValueKey('text:avoid_shape'),
              items: _avoidLabels,
              index: avoidIdx,
              onChanged: (i) {
                if (i < _avoidPresets.length) {
                  doc.str(avoidKey, _avoidPresets[i]);
                } else if (avoidIdx < _avoidPresets.length) {
                  doc.str(avoidKey, 'M 30 20 L 70 20 L 70 60 L 30 60 Z');
                }
              },
            ),
            if (avoidIdx == _avoidPresets.length) ...[
              SizedBox(height: Shape.s(3)),
              _InlinePathField(
                fieldKey: const ValueKey('text:avoid_shape:path'),
                value: avoidRaw,
                hint: 'Exclusion SVG path (M... Z)',
                onDone: (v) => doc.str(avoidKey, v),
              ),
            ],
            if (avoidIdx != 0 && layer.containsKey('avoid_pad')) ...[
              SizedBox(height: Shape.s(4)),
              () {
                const steps = [0.0, 0.15, 0.3, 0.6, 1.0];
                var best = 0;
                var bestDist = (padVal - steps[0]).abs();
                for (var i = 1; i < steps.length; i++) {
                  final d = (padVal - steps[i]).abs();
                  if (d < bestDist) {
                    best = i;
                    bestDist = d;
                  }
                }
                return _LabeledSegmentRow(
                  label: 'Pad',
                  segmentKey: const ValueKey('text:avoid_pad'),
                  items: const ['0', '0.15×', '0.3×', '0.6×', '1×'],
                  index: best,
                  onChanged: (i) => doc.set(padKey, steps[i]),
                );
              }(),
            ],
            if (hasTabs) SizedBox(height: Shape.s(6)),
          ],
          if (hasTabs) ...[
            for (var i = 0; i < stops.length; i++) ...[
              if (i > 0) SizedBox(height: Shape.s(3)),
              _TabStopRow(
                index: i,
                stop: stops[i],
                leaderLabel: _leaderDisplay(stops[i].leader),
                onPosChanged: (pos) {
                  final next = List<TabStopSpec>.of(stops);
                  next[i] = (
                    posEm: pos,
                    align: stops[i].align,
                    leader: stops[i].leader,
                  );
                  writeStops(next);
                },
                onAlignChanged: (align) {
                  final next = List<TabStopSpec>.of(stops);
                  next[i] = (
                    posEm: stops[i].posEm,
                    align: align,
                    leader: stops[i].leader,
                  );
                  writeStops(next);
                },
                onCycleLeader: () {
                  final cur = _leaderCycle.indexOf(stops[i].leader);
                  final nextLeader =
                      _leaderCycle[(cur + 1) % _leaderCycle.length];
                  final next = List<TabStopSpec>.of(stops);
                  next[i] = (
                    posEm: stops[i].posEm,
                    align: stops[i].align,
                    leader: nextLeader,
                  );
                  writeStops(next);
                },
                onRemove: () {
                  final next = List<TabStopSpec>.of(stops)..removeAt(i);
                  writeStops(next);
                },
              ),
            ],
            SizedBox(height: Shape.s(3)),
            _QuietAddRow(
              key: const ValueKey('text:tabs:add'),
              label: '+ Add tab stop',
              onTap: () {
                final nextPos = stops.isEmpty
                    ? 8.0
                    : (stops.last.posEm + 4.0).clamp(1.0, 60.0);
                writeStops([
                  ...stops,
                  (posEm: nextPos, align: 'R', leader: '.'),
                ]);
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _LabeledSegmentRow extends StatelessWidget {
  const _LabeledSegmentRow({
    required this.label,
    required this.segmentKey,
    required this.items,
    required this.index,
    required this.onChanged,
    this.itemKeys,
  });

  final String label;
  final Key segmentKey;
  final List<String> items;
  final List<Key>? itemKeys;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(
        width: _foldLabelWidth,
        child: Text(label, style: TextStyles.micro(Grey.g63)),
      ),
      Expanded(
        child: Segmented(
          key: segmentKey,
          items: items,
          itemKeys: itemKeys,
          index: index,
          subtle: true,
          compact: true,
          onChanged: onChanged,
        ),
      ),
    ],
  );
}

class _InlinePathField extends StatelessWidget {
  const _InlinePathField({
    required this.fieldKey,
    required this.value,
    required this.hint,
    required this.onDone,
  });

  final Key fieldKey;
  final String value;
  final String hint;
  final ValueChanged<String> onDone;

  @override
  Widget build(BuildContext context) => Container(
    height: Shape.z(22),
    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
    decoration: BoxDecoration(
      color: InspectorSkin.well,
      borderRadius: Shape.round(4),
      border: Border.all(color: Grey.g26),
    ),
    alignment: Alignment.centerLeft,
    child: TypedField(
      key: fieldKey,
      text: value,
      standing: true,
      placeholder: hint,
      placeholderStyle: TextStyles.micro(Grey.g63),
      style: TextStyles.micro(Grey.g91),
      cursor: Grey.g95,
      backgroundCursor: Grey.g20,
      selection: Role.selected.withValues(alpha: 0.4),
      onDone: (said) {
        if (said != null) onDone(said.trim());
      },
    ),
  );
}

class _QuietAddRow extends StatelessWidget {
  const _QuietAddRow({required this.label, required this.onTap, super.key});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    tactile: true,
    builder: (_, hot) => Container(
      height: Shape.z(22),
      alignment: Alignment.centerLeft,
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: hot ? Grey.g20 : null,
        borderRadius: Shape.round(4),
        border: Border.all(color: hot ? Grey.g38 : Grey.g20),
      ),
      child: Text(label, style: TextStyles.micro(hot ? Grey.g95 : Grey.g63)),
    ),
  );
}

class _TabStopRow extends StatelessWidget {
  const _TabStopRow({
    required this.index,
    required this.stop,
    required this.leaderLabel,
    required this.onPosChanged,
    required this.onAlignChanged,
    required this.onCycleLeader,
    required this.onRemove,
  });

  final int index;
  final TabStopSpec stop;
  final String leaderLabel;
  final ValueChanged<double> onPosChanged;
  final ValueChanged<String> onAlignChanged;
  final VoidCallback onCycleLeader;
  final VoidCallback onRemove;

  static const _alignCodes = ['L', 'C', 'R', 'D'];
  static const _alignLabels = ['L', 'C', 'R', '.'];

  @override
  Widget build(BuildContext context) {
    final alignIdx = _alignCodes.indexOf(stop.align).clamp(0, 3);
    final posLabel = stop.posEm == stop.posEm.roundToDouble()
        ? '${stop.posEm.round()}×'
        : '${stop.posEm.toStringAsFixed(1)}×';
    final hasLeader = stop.leader != null;
    return Row(
      children: [
        maybeTip(
          context,
          'Tab position in em — click to step (+2×)',
          Pressable(
            key: ValueKey('text:tab:$index:pos'),
            tactile: true,
            onTap: () {
              final next = stop.posEm >= 48 ? 4.0 : stop.posEm + 2.0;
              onPosChanged(next);
            },
            builder: (_, hot) => Container(
              width: _foldLabelWidth - Shape.s(4),
              height: Shape.z(20),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hot ? Grey.g20 : InspectorSkin.well,
                borderRadius: Shape.round(4),
              ),
              child: Text(
                posLabel,
                style: TextStyles.micro(hot ? Grey.g95 : Grey.g91),
              ),
            ),
          ),
        ),
        SizedBox(width: Shape.s(4)),
        Expanded(
          child: Segmented(
            key: ValueKey('text:tab:$index:align'),
            items: _alignLabels,
            index: alignIdx,
            subtle: true,
            compact: true,
            onChanged: (i) => onAlignChanged(_alignCodes[i]),
          ),
        ),
        SizedBox(width: Shape.s(4)),
        maybeTip(
          context,
          'Tab leader — click to cycle (None / ··· / --- / ___ / ・・・)',
          Pressable(
            key: ValueKey('text:tab:$index:leader'),
            onTap: onCycleLeader,
            tactile: true,
            builder: (_, hot) => Container(
              width: Shape.z(44),
              height: Shape.z(20),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hasLeader
                    ? (Grey.light
                          ? (hot ? Grey.g10 : Grey.g13)
                          : (hot ? Grey.g26 : WindowTokens.raised))
                    : (hot ? Grey.g20 : InspectorSkin.well),
                borderRadius: Shape.round(4),
                border: hasLeader
                    ? Border.all(
                        color: WindowTokens.segmentEdge,
                        width: 0.5,
                        strokeAlign: BorderSide.strokeAlignInside,
                      )
                    : null,
                boxShadow: hasLeader && Grey.light
                    ? [
                        BoxShadow(
                          color: WindowTokens.segmentShadow,
                          offset: const Offset(0, 1),
                          blurRadius: 2,
                        ),
                      ]
                    : null,
              ),
              child: Text(
                leaderLabel,
                maxLines: 1,
                overflow: TextOverflow.clip,
                style: TextStyles.micro(
                  hasLeader ? Grey.g95 : (hot ? Grey.g95 : Grey.g63),
                ).copyWith(fontWeight: hasLeader ? FontWeight.w600 : null),
              ),
            ),
          ),
        ),
        SizedBox(width: Shape.s(2)),
        IconPress(
          (ink) => Text('×', style: TextStyles.micro(ink)),
          key: ValueKey('text:tab:$index:remove'),
          onTap: onRemove,
          tip: 'Remove tab stop',
        ),
      ],
    );
  }
}

class _FoldCyclePill extends StatelessWidget {
  const _FoldCyclePill({
    required this.label,
    required this.value,
    required this.active,
    required this.tip,
    required this.onTap,
    super.key,
  });

  final String label;
  final String value;
  final bool active;
  final String tip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => maybeTip(
    context,
    tip,
    Pressable(
      onTap: onTap,
      tactile: true,
      builder: (_, hot) {
        final activeBg = Grey.light
            ? (hot ? Grey.g10 : Grey.g13)
            : (hot ? Grey.g26 : WindowTokens.raised);
        return Container(
          height: Shape.z(24),
          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
          decoration: BoxDecoration(
            color: active ? activeBg : (hot ? Grey.g20 : InspectorSkin.well),
            borderRadius: Shape.round(6),
            border: active
                ? Border.all(
                    color: WindowTokens.segmentEdge,
                    width: 0.5,
                    strokeAlign: BorderSide.strokeAlignInside,
                  )
                : null,
            boxShadow: active && Grey.light
                ? [
                    BoxShadow(
                      color: WindowTokens.segmentShadow,
                      offset: const Offset(0, 1),
                      blurRadius: 2,
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: TextStyles.micro(Grey.g63)),
              SizedBox(width: Shape.s(4)),
              Flexible(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(
                    active ? Grey.g95 : (hot ? Grey.g95 : Grey.g76),
                  ).copyWith(fontWeight: active ? FontWeight.w600 : null),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

/// Collapsible `OpenType` section showing live before/after glyph comparisons
/// for every user-facing feature in the active font, plus arbitrary tag entry.
/// Works for both whole-layer `font_features` and scoped selection/`@class` CSS rules.
class TextFeaturesFold extends StatefulWidget {
  const TextFeaturesFold({
    required this.doc,
    required this.supported,
    required this.featureNames,
    required this.fontFamily,
    this.rawFeatures,
    this.onWriteFeatures,
    this.scopeLabel,
    super.key,
  });

  final InspectorValues doc;
  final Set<String> supported;
  final Map<String, String> featureNames;
  final String? fontFamily;
  final String? rawFeatures;
  final ValueChanged<String>? onWriteFeatures;
  final String? scopeLabel;

  @override
  State<TextFeaturesFold> createState() => _TextFeaturesFoldState();
}

class _TextFeaturesFoldState extends State<TextFeaturesFold> {
  bool _adding = false;

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final fontFeaturesKey = InspectorKey.value('font_features');
    final raw = widget.rawFeatures ?? doc.strings[fontFeaturesKey] ?? '';
    void write(String next) {
      if (widget.onWriteFeatures case final cb?) {
        cb(next);
      } else {
        doc.str(fontFeaturesKey, next);
      }
    }

    final activeTokens = parseFeatureTokens(raw);
    final activeByTag = {for (final t in activeTokens) featureTagOf(t): t};
    final exposed = exposedOpenTypeTags(widget.supported);
    final custom = [
      for (final t in activeTokens)
        if (!exposed.contains(featureTagOf(t))) t,
    ];
    if (exposed.isEmpty && custom.isEmpty && !_adding) {
      return const SizedBox.shrink();
    }
    final open = doc.flags['text.ot'] ?? false;
    final label = widget.scopeLabel == null
        ? 'OpenType'
        : 'OpenType · ${widget.scopeLabel}';

    return InspectorFold(
      triggerKey: const ValueKey('text:ot:toggle'),
      label: label,
      summary: activeTokens.isNotEmpty ? activeTokens.join('  ') : null,
      open: open,
      onChanged: (v) => doc.flag('text.ot', v),
      panel: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: Shape.z(240)),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final tag in exposed)
                    _FeatureCompareRow(
                      key: ValueKey('text:ot:$tag'),
                      tag: tag,
                      token: activeByTag[tag],
                      spec: resolveOtFeatureSpec(tag, widget.featureNames),
                      fontFamily: widget.fontFamily,
                      onTap: () => write(toggleFeatureToken(raw, tag)),
                      onCycleVariant: isMultiVariantFeature(tag)
                          ? () => write(cycleFeatureVariant(raw, tag))
                          : null,
                    ),
                  for (final tok in custom)
                    _FeatureCompareRow(
                      key: ValueKey('text:ot:${featureTagOf(tok)}'),
                      tag: featureTagOf(tok),
                      token: tok,
                      spec: resolveOtFeatureSpec(
                        featureTagOf(tok),
                        widget.featureNames,
                      ),
                      fontFamily: widget.fontFamily,
                      onTap: () =>
                          write(toggleFeatureToken(raw, featureTagOf(tok))),
                      onCycleVariant: isMultiVariantFeature(featureTagOf(tok))
                          ? () => write(
                              cycleFeatureVariant(raw, featureTagOf(tok)),
                            )
                          : null,
                    ),
                ],
              ),
            ),
          ),
          SizedBox(height: Shape.s(3)),
          if (_adding)
            Container(
              height: Shape.z(22),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
              decoration: BoxDecoration(
                color: InspectorSkin.well,
                borderRadius: Shape.round(4),
                border: Border.all(color: Accent.ink),
              ),
              alignment: Alignment.centerLeft,
              child: TypedField(
                key: const ValueKey('text:ot:input'),
                text: '',
                take: true,
                standing: true,
                placeholder: 'ss05, -kern, salt=2',
                placeholderStyle: TextStyles.micro(Grey.g63),
                style: TextStyles.micro(Grey.g95),
                cursor: Grey.g95,
                backgroundCursor: Grey.g20,
                selection: Role.selected.withValues(alpha: 0.4),
                onDone: (said) {
                  if (said != null && said.trim().isNotEmpty) {
                    write(addFeatureToken(raw, said));
                  }
                  if (mounted) setState(() => _adding = false);
                },
              ),
            )
          else
            maybeTip(
              context,
              'Add any OpenType tag (e.g. ss05, -kern, cv01=2, salt=3)',
              _QuietAddRow(
                key: const ValueKey('text:ot:add'),
                label: '+ Add tag',
                onTap: () => setState(() => _adding = true),
              ),
            ),
        ],
      ),
    );
  }
}

/// One OpenType feature row showing a live `OFF → ON` specimen rendered in the
/// active font so the glyph change is visible by direct comparison.
class _FeatureCompareRow extends StatelessWidget {
  const _FeatureCompareRow({
    required this.tag,
    required this.token,
    required this.spec,
    required this.fontFamily,
    required this.onTap,
    this.onCycleVariant,
    super.key,
  });

  final String tag;
  final String? token;
  final OtFeatureSpec spec;
  final String? fontFamily;
  final VoidCallback onTap;
  final VoidCallback? onCycleVariant;

  @override
  Widget build(BuildContext context) {
    final active = token != null;
    final offFeatures = [
      FontFeature.disable(tag),
      if (spec.contrastOff case final c?) FontFeature.enable(c),
    ];
    final activeIdx = token != null && token!.contains('=')
        ? (int.tryParse(token!.substring(token!.indexOf('=') + 1)) ?? 1)
        : 1;
    final onFeatures = [
      FontFeature(tag, active ? activeIdx : 1),
      if (spec.contrastOff case final c?) FontFeature.disable(c),
    ];
    final base = TextStyles.name(Grey.g95).copyWith(
      fontFamily: fontFamily,
      fontSize: TextStyles.px(12),
      fontWeight: FontWeight.w400,
      height: 1.1,
    );

    return Pressable(
      onTap: onTap,
      tactile: true,
      builder: (_, hot) => Container(
        height: Shape.z(22),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        margin: EdgeInsets.only(top: Shape.s(1)),
        decoration: BoxDecoration(
          color: active
              ? (Grey.light
                    ? (hot ? Grey.g10 : InspectorSkin.well)
                    : (hot ? Grey.g26 : WindowTokens.raised))
              : (hot ? Grey.g20 : null),
          borderRadius: Shape.round(4),
        ),
        child: Row(
          children: [
            // Direct before -> after specimen in the real font (scale-clamped against overflow).
            SizedBox(
              width: Shape.z(64),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      spec.sample,
                      style: base.copyWith(
                        color: Grey.g63,
                        fontFeatures: offFeatures,
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                      child: Text('→', style: TextStyles.micro(Grey.g63)),
                    ),
                    Text(
                      spec.sample,
                      style: base.copyWith(
                        color: active ? Grey.g100 : Grey.g76,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        fontFeatures: onFeatures,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: Text(
                spec.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(
                  active ? Grey.g95 : (hot ? Grey.g91 : Grey.g63),
                ).copyWith(fontWeight: active ? FontWeight.w600 : null),
              ),
            ),
            if (active && onCycleVariant != null) ...[
              maybeTip(
                context,
                'Step alternate variant index (1 → 2 → 3…)',
                Pressable(
                  key: ValueKey('text:ot:$tag:step'),
                  tactile: true,
                  onTap: onCycleVariant,
                  builder: (_, h) => Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(5),
                      vertical: Shape.s(1),
                    ),
                    decoration: BoxDecoration(
                      color: Grey.light
                          ? (h ? Grey.g20 : Grey.g13)
                          : (h ? Grey.g38 : InspectorSkin.well),
                      borderRadius: Shape.round(3),
                      border: Border.all(
                        color: WindowTokens.segmentEdge,
                        width: 0.5,
                      ),
                    ),
                    child: Text(
                      token ?? tag,
                      style: TextStyles.micro(h ? Grey.g100 : Accent.ink),
                    ),
                  ),
                ),
              ),
            ] else
              Text(
                token ?? tag,
                style: TextStyles.micro(active ? Accent.ink : Grey.g63),
              ),
          ],
        ),
      ),
    );
  }
}
