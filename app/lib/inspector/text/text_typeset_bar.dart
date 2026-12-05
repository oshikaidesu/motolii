// Collapsible Typesetting (`Slant`, `Split`, `Metrics`, `Kinsoku`, `Hanging`) and OpenType
// feature (`v_font_features`) folds for the Text card so secondary typography controls stay
// tucked behind quiet 1-line summaries until needed.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/inspector_disclosure.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/well_pill.dart' show maybeTip;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/text/text_meta.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;

/// Collapsible `Typesetting` fold holding secondary typography parameters (`Slant`, `Split`,
/// `Metrics`, `Kinsoku`, `Hanging`) so the primary Text card stays calm across all scripts.
class TextTypesetFold extends StatelessWidget {
  const TextTypesetFold({
    required this.doc,
    required this.layer,
    this.slantCell,
    super.key,
  });

  final InspectorValues doc;
  final Map<String, Parameter> layer;
  final Widget? slantCell;

  @override
  Widget build(BuildContext context) {
    final hasMetrics = layer.containsKey('metrics');
    final hasKinsoku = layer.containsKey('kinsoku');
    final hasHanging = layer.containsKey('hanging');
    final hasSplit = layer.containsKey('split');
    if (slantCell == null &&
        !hasMetrics &&
        !hasKinsoku &&
        !hasHanging &&
        !hasSplit) {
      return const SizedBox.shrink();
    }

    final slant = doc.get('v_italic') ?? 0.0;
    final metrics = (doc.get('v_metrics') ?? 0).round().clamp(0, 2);
    final kinsoku = (doc.get('v_kinsoku') ?? 0).round().clamp(0, 3);
    final hanging = (doc.get('v_hanging') ?? 0) > 0.5;
    final split = (doc.get('v_split') ?? 0).round().clamp(0, 3);

    final summary = <String>[
      if (slant.abs() >= 0.1)
        'Slant ${slant.toStringAsFixed(slant == slant.roundToDouble() ? 0 : 1)}°',
      if (hasSplit && split != 0)
        const ['', 'Letters', 'Words', 'Lines'][split],
      if (hasMetrics && metrics != 0) const ['', 'palt', 'halt'][metrics],
      if (hasKinsoku && kinsoku != 0)
        const ['', 'Strict', 'Loose', 'No kinsoku'][kinsoku],
      if (hasHanging && hanging) 'Hanging',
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
              onSelect: (i) => doc.set('v_split', i.toDouble()),
            ),
            if (split != 0 && doc.actions.onAddEffect != null)
              Padding(
                padding: EdgeInsets.only(top: Shape.s(3)),
                child: Pressable(
                  key: const ValueKey('text:split:add-effect'),
                  onTap: doc.actions.onAddEffect,
                  builder: (_, hot) => Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(4),
                      vertical: Shape.s(1),
                    ),
                    child: Text(
                      '+ Add motion effect for split ${const ['', 'letters', 'words', 'lines'][split]} ↗',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(hot ? Grey.g95 : Grey.g63),
                    ),
                  ),
                ),
              ),
            SizedBox(height: Shape.s(4)),
          ],
          if (hasMetrics || hasKinsoku || hasHanging)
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
                      onTap: () =>
                          doc.set('v_metrics', ((metrics + 1) % 3).toDouble()),
                    ),
                  ),
                if (hasMetrics && (hasKinsoku || hasHanging))
                  SizedBox(width: Shape.s(4)),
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
                      onTap: () =>
                          doc.set('v_kinsoku', ((kinsoku + 1) % 4).toDouble()),
                    ),
                  ),
                if (hasKinsoku && hasHanging) SizedBox(width: Shape.s(4)),
                if (hasHanging)
                  _FoldCyclePill(
                    key: const ValueKey('text:hanging'),
                    label: 'Hang',
                    value: hanging ? 'On' : 'Off',
                    active: hanging,
                    tip: hanging
                        ? 'Hanging punctuation ON (、。，． hang past margin)'
                        : 'Hanging punctuation OFF — click to hang 、。，． past margin',
                    onTap: () => doc.set('v_hanging', hanging ? 0 : 1),
                  ),
              ],
            ),
        ],
      ),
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
class TextFeaturesFold extends StatefulWidget {
  const TextFeaturesFold({
    required this.doc,
    required this.supported,
    required this.featureNames,
    required this.fontFamily,
    super.key,
  });

  final InspectorValues doc;
  final Set<String> supported;
  final Map<String, String> featureNames;
  final String? fontFamily;

  @override
  State<TextFeaturesFold> createState() => _TextFeaturesFoldState();
}

class _TextFeaturesFoldState extends State<TextFeaturesFold> {
  bool _adding = false;

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final raw = doc.strings['v_font_features'] ?? '';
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

    return InspectorFold(
      triggerKey: const ValueKey('text:ot:toggle'),
      label: 'OpenType',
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
                      onTap: () => doc.str(
                        'v_font_features',
                        toggleFeatureToken(raw, tag),
                      ),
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
                      onTap: () => doc.str(
                        'v_font_features',
                        toggleFeatureToken(raw, featureTagOf(tok)),
                      ),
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
                    doc.str('v_font_features', addFeatureToken(raw, said));
                  }
                  if (mounted) setState(() => _adding = false);
                },
              ),
            )
          else
            maybeTip(
              context,
              'Add any OpenType tag (e.g. ss05, -kern, cv01=2)',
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
    super.key,
  });

  final String tag;
  final String? token;
  final OtFeatureSpec spec;
  final String? fontFamily;
  final VoidCallback onTap;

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
