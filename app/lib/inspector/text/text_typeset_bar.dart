// Collapsible Typesetting (`Slant`, `Split`, `Metrics`, `Kinsoku`, `Hanging`) and OpenType
// feature (`v_font_features`) folds for the Text card so secondary typography controls stay
// tucked behind quiet 1-line summaries until needed.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/well_pill.dart' show maybeTip;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/text/text_meta.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable, Segmented;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;

/// Collapsible `Typesetting` fold holding secondary typography parameters (`Slant`, `Split`,
/// `Metrics`, `Kinsoku`, `Hanging`, `Hyphen`, and color-font `Palette`) so the primary Text
/// card stays calm across all scripts.
class TextTypesetFold extends StatelessWidget {
  const TextTypesetFold({
    required this.doc,
    required this.layer,
    this.slantCell,
    this.palettes = 0,
    this.colorKind = '',
    super.key,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final Widget? slantCell;
  final int palettes;
  final String colorKind;

  @override
  Widget build(BuildContext context) {
    final hasMetrics = layer.containsKey('metrics');
    final hasKinsoku = layer.containsKey('kinsoku');
    final hasHanging = layer.containsKey('hanging');
    final hasHyphens = layer.containsKey('hyphens');
    final hasPalette = palettes > 1 && layer.containsKey('font_palette');
    final hasSplit = layer.containsKey('split');
    if (slantCell == null &&
        !hasMetrics &&
        !hasKinsoku &&
        !hasHanging &&
        !hasHyphens &&
        !hasPalette &&
        !hasSplit) {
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
    final palette = (doc.get(InspectorKey.value('font_palette')) ?? 0)
        .round()
        .clamp(0, palettes > 0 ? palettes - 1 : 0);
    final split = (doc.get(InspectorKey.value('split')) ?? 0).round().clamp(
      0,
      3,
    );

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
          if (slantCell != null) ...[slantCell!, SizedBox(height: Shape.s(4))],
          if (hasSplit) ...[
            _OptionStrip(
              label: 'Split',
              keysPrefix: 'text:split',
              options: const ['None', 'Letters', 'Words', 'Lines'],
              selected: split,
              onSelect: (i) =>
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
          if (hasPalette) ...[
            SizedBox(height: Shape.s(4)),
            Row(
              children: [
                Text(
                  colorKind.isEmpty
                      ? 'Palette'
                      : 'Palette (${colorKind.toUpperCase()})',
                  style: TextStyles.micro(Grey.g56),
                ),
                SizedBox(width: Shape.s(6)),
                Expanded(
                  child: palettes <= 5
                      ? Segmented(
                          key: const ValueKey('text:palette'),
                          items: [
                            for (var i = 0; i < palettes; i++) '${i + 1}',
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
                          value: '${palette + 1} / $palettes',
                          active: palette != 0,
                          tip: 'Cycle OpenType CPAL color palette',
                          onTap: () => doc.set(
                            InspectorKey.value('font_palette'),
                            ((palette + 1) % palettes).toDouble(),
                          ),
                        ),
                ),
              ],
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
            Pressable(
              key: const ValueKey('text:tabs:add'),
              onTap: () {
                final nextPos = stops.isEmpty
                    ? 8.0
                    : (stops.last.posEm + 4.0).clamp(1.0, 60.0);
                writeStops([
                  ...stops,
                  (posEm: nextPos, align: 'R', leader: '.'),
                ]);
              },
              builder: (_, hot) => Container(
                height: Shape.z(22),
                alignment: Alignment.centerLeft,
                padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                decoration: BoxDecoration(
                  color: hot ? Grey.g20 : null,
                  borderRadius: Shape.round(4),
                  border: Border.all(
                    color: Grey.g20.withValues(alpha: hot ? 0.9 : 0.55),
                  ),
                ),
                child: Text(
                  '+ Add tab stop',
                  style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
                ),
              ),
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
  });

  final String label;
  final Key segmentKey;
  final List<String> items;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(
        width: Shape.z(36),
        child: Text(label, style: TextStyles.micro(Grey.g56)),
      ),
      Expanded(
        child: Segmented(
          key: segmentKey,
          items: items,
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
    return Row(
      children: [
        maybeTip(
          context,
          'Tab position in em — click to step (+2×)',
          Pressable(
            key: ValueKey('text:tab:$index:pos'),
            onTap: () {
              final next = stop.posEm >= 24 ? 4.0 : stop.posEm + 2.0;
              onPosChanged(next);
            },
            builder: (_, hot) => Container(
              width: Shape.z(36),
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
            builder: (_, hot) => Container(
              width: Shape.z(44),
              height: Shape.z(20),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: stop.leader != null
                    ? Color.alphaBlend(
                        Accent.fill.withValues(alpha: hot ? 0.16 : 0.10),
                        InspectorSkin.well,
                      )
                    : (hot ? Grey.g20 : InspectorSkin.well),
                borderRadius: Shape.round(4),
                border: Border.all(
                  color: stop.leader != null
                      ? Accent.fill.withValues(alpha: 0.45)
                      : Grey.g20.withValues(alpha: 0.5),
                ),
              ),
              child: Text(
                leaderLabel,
                maxLines: 1,
                overflow: TextOverflow.clip,
                style: TextStyles.micro(
                  stop.leader != null ? Accent.fill : Grey.g63,
                ),
              ),
            ),
          ),
        ),
        SizedBox(width: Shape.s(3)),
        Pressable(
          key: ValueKey('text:tab:$index:remove'),
          onTap: onRemove,
          builder: (_, hot) => Padding(
            padding: EdgeInsets.symmetric(horizontal: Shape.s(2)),
            child: Text(
              '×',
              style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
            ),
          ),
        ),
      ],
    );
  }
}

class _OptionStrip extends StatelessWidget {
  const _OptionStrip({
    required this.label,
    required this.keysPrefix,
    required this.options,
    required this.selected,
    required this.onSelect,
  });

  final String label;
  final String keysPrefix;
  final List<String> options;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) => Container(
    height: Shape.z(24),
    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
    decoration: BoxDecoration(
      color: InspectorSkin.well,
      borderRadius: Shape.round(6),
    ),
    child: Row(
      children: [
        Text(label, style: TextStyles.micro(Grey.g56)),
        SizedBox(width: Shape.s(6)),
        for (var i = 0; i < options.length; i++)
          Expanded(
            child: Pressable(
              key: ValueKey('$keysPrefix:$i'),
              onTap: () => onSelect(i),
              builder: (_, hot) {
                final on = i == selected;
                return Container(
                  height: Shape.z(18),
                  margin: EdgeInsets.only(left: i == 0 ? 0 : Shape.s(2)),
                  decoration: BoxDecoration(
                    color: on
                        ? Accent.fill.withValues(alpha: 0.18)
                        : (hot ? Grey.g20 : null),
                    borderRadius: Shape.round(4),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    options[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(
                      on ? Accent.fill : (hot ? Grey.g95 : Grey.g63),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    ),
  );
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
      builder: (_, hot) => Container(
        height: Shape.z(24),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        decoration: BoxDecoration(
          color: active
              ? Color.alphaBlend(
                  Accent.fill.withValues(alpha: hot ? 0.16 : 0.10),
                  InspectorSkin.well,
                )
              : (hot ? Grey.g20 : InspectorSkin.well),
          borderRadius: Shape.round(6),
          border: Border.all(
            color: active
                ? Accent.fill.withValues(alpha: 0.45)
                : Grey.g20.withValues(alpha: 0.6),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: TextStyles.micro(Grey.g56)),
            SizedBox(width: Shape.s(4)),
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.micro(
                  active ? Accent.fill : (hot ? Grey.g95 : Grey.g76),
                ),
              ),
            ),
          ],
        ),
      ),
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
                border: Border.all(color: Accent.fill.withValues(alpha: 0.6)),
              ),
              alignment: Alignment.centerLeft,
              child: TypedField(
                key: const ValueKey('text:ot:input'),
                text: '',
                standing: true,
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
              Pressable(
                key: const ValueKey('text:ot:add'),
                onTap: () => setState(() => _adding = true),
                builder: (_, h) => Padding(
                  padding: EdgeInsets.symmetric(vertical: Shape.s(2)),
                  child: Text(
                    '+ Add tag',
                    style: TextStyles.micro(h ? Grey.g95 : Grey.g56),
                  ),
                ),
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
    final onFeatures = [
      FontFeature.enable(tag),
      if (spec.contrastOff case final c?) FontFeature.disable(c),
    ];
    final base = TextStyles.name(Grey.g95).copyWith(
      fontFamily: fontFamily,
      fontSize: 12,
      fontWeight: FontWeight.w400,
      height: 1.1,
    );

    return Pressable(
      onTap: onTap,
      builder: (_, hot) => Container(
        height: Shape.z(22),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
        margin: EdgeInsets.only(top: Shape.s(2)),
        decoration: BoxDecoration(
          color: active
              ? Color.alphaBlend(
                  Accent.fill.withValues(alpha: hot ? 0.16 : 0.10),
                  InspectorSkin.well,
                )
              : (hot ? Grey.g20 : InspectorSkin.well),
          borderRadius: Shape.round(4),
          border: Border.all(
            color: active
                ? Accent.fill.withValues(alpha: 0.45)
                : Grey.g20.withValues(alpha: 0.6),
          ),
        ),
        child: Row(
          children: [
            // Direct before -> after specimen in the real font.
            SizedBox(
              width: Shape.z(64),
              child: Row(
                children: [
                  Text(
                    spec.sample,
                    style: base.copyWith(
                      color: Grey.g56,
                      fontFeatures: offFeatures,
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                    child: Text('→', style: TextStyles.micro(Grey.g44)),
                  ),
                  Text(
                    spec.sample,
                    style: base.copyWith(
                      color: active ? Accent.fill : Grey.g95,
                      fontFeatures: onFeatures,
                    ),
                  ),
                ],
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
                ),
              ),
            ),
            if (active && onCycleVariant != null) ...[
              maybeTip(
                context,
                'Step alternate variant index (1 → 2 → 3…)',
                Pressable(
                  key: ValueKey('text:ot:$tag:step'),
                  onTap: onCycleVariant,
                  builder: (_, h) => Padding(
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                    child: Text(
                      token ?? tag,
                      style: TextStyles.micro(h ? Grey.g95 : Accent.fill),
                    ),
                  ),
                ),
              ),
            ] else
              Text(
                token ?? tag,
                style: TextStyles.micro(active ? Accent.fill : Grey.g44),
              ),
          ],
        ),
      ),
    );
  }
}
