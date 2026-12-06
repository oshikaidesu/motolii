// Universal Signal Macros card: 4–8 signal channels (Knob / Audio / MIDI / Layer / Wave).
// 詳細: docs/design/macros.md
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/well_pill.dart' show maybeTip;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/macros/macro_knob.dart';
import 'package:motolii/inspector/macros/macro_model.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/text_gestures.dart' show TypedField;

/// Dedicated host card for layer Macros (`hostCards['Macros']`).
class MacrosBody extends StatefulWidget {
  const MacrosBody(this.card, {super.key});
  final CardDeclaration card;

  static const drawn = <String>{
    'macro_1',
    'macro_2',
    'macro_3',
    'macro_4',
    'macro_5',
    'macro_6',
    'macro_7',
    'macro_8',
    'macro_map',
    'macro_sources',
    'macro_names',
    'macro_vars',
  };

  @override
  State<MacrosBody> createState() => _MacrosBodyState();
}

class _MacrosBodyState extends State<MacrosBody> {
  final _rng = math.Random();
  bool _showAllEight = false;
  int? _configSlot;

  static final _macroMapKey = InspectorKey.value('macro_map');
  static final _macroSourcesKey = InspectorKey.value('macro_sources');
  static final _macroNamesKey = InspectorKey.value('macro_names');
  static final _macroVarsKey = InspectorKey.value('macro_vars');

  void _randomize(
    InspectorValues doc,
    List<MacroBinding> bindings,
    Map<int, MacroSource> sources,
  ) {
    bool isKnob(int s) =>
        (sources[s]?.kind ?? MacroSourceKind.knob) == MacroSourceKind.knob;
    final mappedKnobs = {
      for (final b in bindings)
        if (isKnob(b.slot)) b.slot,
    };
    final targets = mappedKnobs.isNotEmpty
        ? mappedKnobs
        : {
            for (var s = 1; s <= 4; s++)
              if (isKnob(s)) s,
          };
    if (targets.isEmpty) return;
    doc.setMany({
      for (final s in targets)
        InspectorKey.macro(s): () {
          final prev = (doc.get(InspectorKey.macro(s)) ?? 0.0).round();
          var v = _rng.nextInt(101);
          if (v == prev) v = (v + 37) % 101;
          return v.toDouble();
        }(),
    });
  }

  void _saveVariation(InspectorValues doc) {
    final vars = parseMacroVars(doc.strings[_macroVarsKey] ?? '');
    final name = 'Var ${vars.length + 1}';
    final vals = [
      for (var s = 1; s <= macroSlotCount; s++)
        (doc.get(InspectorKey.macro(s)) ?? 0.0).clamp(0.0, 100.0),
    ];
    doc.str(
      _macroVarsKey,
      writeMacroVars([...vars, (name: name, values: vals)]),
    );
  }

  void _recallVariation(InspectorValues doc, MacroVariation v) {
    doc.setMany({
      for (var s = 1; s <= macroSlotCount; s++)
        InspectorKey.macro(s): v.values[s - 1].clamp(0.0, 100.0),
    });
  }

  void _deleteVariation(InspectorValues doc, int index) {
    final vars = parseMacroVars(doc.strings[_macroVarsKey] ?? '');
    if (index < 0 || index >= vars.length) return;
    vars.removeAt(index);
    doc.str(_macroVarsKey, writeMacroVars(vars));
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final rawMap = doc.strings[_macroMapKey] ?? '';
    final rawSources = doc.strings[_macroSourcesKey] ?? '';
    final bindings = parseMacroMap(rawMap);
    final sources = parseMacroSources(rawSources);
    final names = parseMacroNames(doc.strings[_macroNamesKey] ?? '');
    final vars = parseMacroVars(doc.strings[_macroVarsKey] ?? '');
    final layers =
        doc.actions.layerChoices?.call() ?? const <MacroLayerChoice>[];
    final mapMode = doc.flags['macros.map'] ?? false;
    final showVars = doc.flags['macros.vars'] ?? vars.isNotEmpty;
    final showRanges = doc.flags['macros.ranges'] ?? false;

    final usesUpperHalf =
        bindings.any((b) => b.slot > 4) ||
        sources.keys.any((s) => s > 4) ||
        names.keys.any((s) => s > 4) ||
        List.generate(
          4,
          (i) => doc.get(InspectorKey.macro(i + 5)) ?? 0.0,
        ).any((v) => v > 0.01);
    final count = (_showAllEight || usesUpperHalf) ? 8 : 4;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top action strip: Map | Rand | Vars | Ranges (N) | + 8.
        Row(
          children: [
            _ActionPill(
              key: const ValueKey('macros:map'),
              label: 'Map',
              tip: mapMode ? 'Exit Map mode' : 'Enter Map mode — scroll through stacked effects and click parameters to bind',
              active: mapMode,
              onTap: () {
                if (mapMode) {
                  doc.macroDrag.value = null;
                  doc.flag('macros.map', false);
                } else {
                  doc.macroDrag.value ??= nextFreeMacroSlot(rawMap);
                  doc.flag('macros.map', true);
                }
              },
            ),
            SizedBox(width: Shape.s(4)),
            _ActionPill(
              key: const ValueKey('macros:rand'),
              label: 'Rand',
              tip: 'Randomize knob macros (one undo step)',
              active: false,
              onTap: () => _randomize(doc, bindings, sources),
            ),
            SizedBox(width: Shape.s(4)),
            _ActionPill(
              key: const ValueKey('macros:vars'),
              label: vars.isEmpty ? 'Vars' : 'Vars (${vars.length})',
              tip: 'Macro Variations — save and recall knob snapshots',
              active: showVars && vars.isNotEmpty,
              onTap: () => doc.flag('macros.vars', !showVars),
            ),
            if (bindings.isNotEmpty && !mapMode) ...[
              SizedBox(width: Shape.s(4)),
              _ActionPill(
                key: const ValueKey('macros:ranges'),
                label: 'Ranges (${bindings.length})',
                tip: 'Edit exact Min / Max / Invert for mapped parameters',
                active: showRanges,
                onTap: () => doc.flag('macros.ranges', !showRanges),
              ),
            ],
            if (mapMode) ...[
              SizedBox(width: Shape.s(6)),
              Expanded(
                child: ValueListenableBuilder<int?>(
                  valueListenable: doc.macroDrag,
                  builder: (context, active, _) {
                    final slot = active ?? 1;
                    final tone = macroSlotColor(slot);
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        key: const ValueKey('macros:map-banner'),
                        padding: EdgeInsets.symmetric(
                          horizontal: Shape.s(5),
                          vertical: Shape.s(2),
                        ),
                        decoration: BoxDecoration(
                          color: InspectorSkin.well,
                          borderRadius: Shape.round(3),
                          border: Border.all(color: tone),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 5,
                              height: 5,
                              decoration: BoxDecoration(
                                color: tone,
                                shape: BoxShape.circle,
                              ),
                            ),
                            SizedBox(width: Shape.s(4)),
                            Flexible(
                              child: Text(
                                'M$slot → click param',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyles.micro(Grey.g91),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ] else
              const Spacer(),
            maybeTip(
              context,
              count == 4 ? 'Show 8 channels' : 'Show 4 channels',
              Pressable(
                key: const ValueKey('macros:count'),
                onTap: () => setState(() => _showAllEight = count == 4),
                builder: (_, hot) => Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(4),
                    vertical: Shape.s(2),
                  ),
                  child: Text(
                    count == 4 ? '+ 8' : '− 4',
                    style: TextStyles.micro(hot ? Grey.g95 : Grey.g56),
                  ),
                ),
              ),
            ),
          ],
        ),

        // Signal channel grid (4 across, 1 or 2 rows).
        SizedBox(height: Shape.s(5)),
        for (var rowStart = 1; rowStart <= count; rowStart += 4) ...[
          if (rowStart > 1) SizedBox(height: InspectorSkin.tileGap),
          Row(
            children: [
              for (var s = rowStart; s < rowStart + 4; s++) ...[
                if (s > rowStart) SizedBox(width: InspectorSkin.tileGap),
                Expanded(
                  child: MacroKnob(
                    doc: doc,
                    slot: s,
                    label: names[s] ?? 'Macro $s',
                    source: sources[s] ?? const MacroSource.knob(),
                    layers: layers,
                    mappedCount: bindings.where((b) => b.slot == s).length,
                    configOpen: _configSlot == s,
                    onToggleConfig: () => setState(
                      () => _configSlot = _configSlot == s ? null : s,
                    ),
                    onRename: (newName) {
                      final next = Map.of(names);
                      if (newName.isEmpty || newName == 'Macro $s') {
                        next.remove(s);
                      } else {
                        next[s] = newName;
                      }
                      doc.str(_macroNamesKey, writeMacroNames(next));
                    },
                  ),
                ),
              ],
            ],
          ),
        ],

        // Inline signal source configuration tray for the selected channel.
        if (_configSlot case final slot?) ...[
          SizedBox(height: Shape.s(5)),
          _SourceConfigTray(
            slot: slot,
            label: names[slot] ?? 'Macro $slot',
            source: sources[slot] ?? const MacroSource.knob(),
            layers: layers,
            onChange: (next) => doc.str(
              _macroSourcesKey,
              setMacroSource(rawSources, slot, next),
            ),
            onClose: () => setState(() => _configSlot = null),
          ),
        ],

        // Macro Variations strip (snapshots).
        if (showVars) ...[
          SizedBox(height: Shape.s(5)),
          _VariationsStrip(
            vars: vars,
            onNew: () => _saveVariation(doc),
            onRecall: (v) => _recallVariation(doc, v),
            onDelete: (i) => _deleteVariation(doc, i),
          ),
        ],

        // Min / Max / Invert / Remove table (auto-shown in Map mode, or toggled via Ranges).
        if (bindings.isNotEmpty && (mapMode || showRanges)) ...[
          SizedBox(height: Shape.s(5)),
          _MappingsTable(
            doc: doc,
            bindings: bindings,
            rawMap: rawMap,
            labelOf: (prop) => _labelOf(doc, prop),
          ),
        ],
      ],
    );
  }

  String _labelOf(InspectorValues doc, String prop) {
    final found = findCardParam(doc, prop);
    if (found == null) return prop;
    return '${found.card.name} · ${found.param.label}';
  }
}

class _SourceConfigTray extends StatelessWidget {
  const _SourceConfigTray({
    required this.slot,
    required this.label,
    required this.source,
    required this.layers,
    required this.onChange,
    required this.onClose,
  });

  final int slot;
  final String label;
  final MacroSource source;
  final List<MacroLayerChoice> layers;
  final ValueChanged<MacroSource> onChange;
  final VoidCallback onClose;

  static const _kinds = [
    (MacroSourceKind.knob, 'Knob'),
    (MacroSourceKind.audio, 'Audio'),
    (MacroSourceKind.lipsync, 'Lip'),
    (MacroSourceKind.midi, 'MIDI'),
    (MacroSourceKind.osc, 'OSC'),
    (MacroSourceKind.layer, 'Layer'),
    (MacroSourceKind.wave, 'Wave'),
  ];

  static const _vowels = [
    ('open', 'Open'),
    ('a', 'A'),
    ('i', 'I'),
    ('u', 'U'),
    ('e', 'E'),
    ('o', 'O'),
  ];

  static const _waves = [
    ('sine', 'Sine'),
    ('tri', 'Tri'),
    ('saw', 'Saw'),
    ('square', 'Sq'),
    ('noise', 'Noise'),
  ];

  static const _midiModes = [
    ('vel', 'Vel'),
    ('pitch', 'Pitch'),
    ('gate', 'Gate'),
  ];

  static const _layerProps = [
    ('x', 'X'),
    ('y', 'Y'),
    ('rotate', 'Rot'),
    ('scale_x', 'Scale'),
    ('opacity', 'Opac'),
  ];

  void _selectKind(MacroSourceKind kind) {
    if (kind == source.kind) return;
    final firstAudio = layers.where((l) => l.hasAudio).firstOrNull?.id ?? 0;
    final firstLayer = layers.firstOrNull?.id ?? 0;
    onChange(switch (kind) {
      MacroSourceKind.knob => const MacroSource.knob(),
      MacroSourceKind.wave => const MacroSource.wave(),
      MacroSourceKind.audio => MacroSource.audio(layerId: firstAudio),
      MacroSourceKind.lipsync => MacroSource.lipsync(layerId: firstAudio),
      MacroSourceKind.midi => const MacroSource.midi(),
      MacroSourceKind.osc => const MacroSource.osc(),
      MacroSourceKind.layer => MacroSource.layer(layerId: firstLayer),
    });
  }

  @override
  Widget build(BuildContext context) {
    final tone = macroSlotColor(slot);
    final audioLayers = layers.where((l) => l.hasAudio).toList();

    return Container(
      key: ValueKey('macros:tray:$slot'),
      padding: EdgeInsets.all(Shape.s(6)),
      decoration: BoxDecoration(
        color: InspectorSkin.well,
        borderRadius: Shape.round(6),
        border: Border.all(color: Grey.g26),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
              ),
              SizedBox(width: Shape.s(5)),
              Text('$label · Source', style: TextStyles.micro(Grey.g91)),
              const Spacer(),
              Pressable(
                key: ValueKey('macros:tray:close:$slot'),
                onTap: onClose,
                builder: (_, hot) => Text(
                  '×',
                  style: TextStyles.micro(hot ? Grey.g95 : Grey.g44),
                ),
              ),
            ],
          ),
          SizedBox(height: Shape.s(5)),
          // Source kind segmented chips (wraps cleanly on narrow panels).
          Wrap(
            spacing: Shape.s(3),
            runSpacing: Shape.s(3),
            children: [
              for (final (k, name) in _kinds)
                Pressable(
                  key: ValueKey('macros:kind:${k.name}'),
                  onTap: () => _selectKind(k),
                  builder: (_, hot) => Container(
                    height: Shape.z(19),
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                    decoration: BoxDecoration(
                      color: source.kind == k
                          ? Grey.g20
                          : (hot ? Grey.g26 : Grey.g15),
                      borderRadius: Shape.round(4),
                      border: Border.all(
                        color: source.kind == k ? tone : Grey.g26,
                      ),
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: Text(
                        name,
                        style: TextStyles.micro(
                          source.kind == k
                              ? Grey.g95
                              : (hot ? Grey.g95 : Grey.g76),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          SizedBox(height: Shape.s(5)),
          // Source-specific parameters.
          switch (source.kind) {
            MacroSourceKind.knob => Text(
              'Drag the dial or keyframe it. Drag ○ onto any parameter below to connect.',
              style: TextStyles.micro(Grey.g56),
            ),
            MacroSourceKind.wave => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    for (final (i, (id, name)) in _waves.indexed) ...[
                      if (i > 0) SizedBox(width: Shape.s(3)),
                      Expanded(
                        child: _TinyToggle(
                          key: ValueKey('macros:wave:$id'),
                          label: name,
                          active:
                              (source.sub.isEmpty ? 'sine' : source.sub) == id,
                          tone: tone,
                          onTap: () => onChange(source.copyWith(sub: id)),
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    Text('Rate (Hz)', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(5)),
                    _RangeBox(
                      key: const ValueKey('macros:wave:hz'),
                      value: source.a,
                      min: 0.01,
                      max: 60.0,
                      def: 1.0,
                      onDone: (v) =>
                          onChange(source.copyWith(a: v.clamp(0.01, 60.0))),
                    ),
                    const Spacer(),
                    Text('Phase', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(5)),
                    _RangeBox(
                      key: const ValueKey('macros:wave:phase'),
                      value: source.b,
                      onDone: (v) => onChange(source.copyWith(b: v)),
                    ),
                  ],
                ),
              ],
            ),
            MacroSourceKind.audio => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _TinyToggle(
                        key: const ValueKey('macros:audio:layer:0'),
                        label: 'Mix (All)',
                        active: source.ref <= 0,
                        tone: tone,
                        onTap: () => onChange(source.copyWith(ref: 0)),
                      ),
                      for (final l in audioLayers) ...[
                        SizedBox(width: Shape.s(3)),
                        _TinyToggle(
                          key: ValueKey('macros:audio:layer:${l.id}'),
                          label: l.name,
                          active: source.ref == l.id,
                          tone: tone,
                          onTap: () => onChange(source.copyWith(ref: l.id)),
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    Text('Gain', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(5)),
                    _RangeBox(
                      key: const ValueKey('macros:audio:gain'),
                      value: source.a,
                      min: 0.0,
                      max: 20.0,
                      def: 1.5,
                      onDone: (v) =>
                          onChange(source.copyWith(a: v.clamp(0.0, 20.0))),
                    ),
                    const Spacer(),
                    Text('Smooth (s)', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(5)),
                    _RangeBox(
                      key: const ValueKey('macros:audio:smooth'),
                      value: source.b,
                      min: 0.01,
                      max: 0.5,
                      def: 0.05,
                      onDone: (v) =>
                          onChange(source.copyWith(b: v.clamp(0.01, 0.5))),
                    ),
                  ],
                ),
              ],
            ),
            MacroSourceKind.lipsync => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _TinyToggle(
                        key: const ValueKey('macros:lipsync:layer:0'),
                        label: 'Mix (All)',
                        active: source.ref <= 0,
                        tone: tone,
                        onTap: () => onChange(source.copyWith(ref: 0)),
                      ),
                      for (final l in audioLayers) ...[
                        SizedBox(width: Shape.s(3)),
                        _TinyToggle(
                          key: ValueKey('macros:lipsync:layer:${l.id}'),
                          label: l.name,
                          active: source.ref == l.id,
                          tone: tone,
                          onTap: () => onChange(source.copyWith(ref: l.id)),
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    for (final (i, (id, name)) in _vowels.indexed) ...[
                      if (i > 0) SizedBox(width: Shape.s(3)),
                      Expanded(
                        child: _TinyToggle(
                          key: ValueKey('macros:lipsync:vowel:$id'),
                          label: name,
                          active:
                              (source.sub.isEmpty ? 'open' : source.sub) == id,
                          tone: tone,
                          onTap: () => onChange(source.copyWith(sub: id)),
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    Text('Gain', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(5)),
                    _RangeBox(
                      key: const ValueKey('macros:lipsync:gain'),
                      value: source.a,
                      min: 0.0,
                      max: 20.0,
                      def: 1.5,
                      onDone: (v) =>
                          onChange(source.copyWith(a: v.clamp(0.0, 20.0))),
                    ),
                  ],
                ),
              ],
            ),
            MacroSourceKind.midi => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    for (final (i, (id, name)) in _midiModes.indexed) ...[
                      if (i > 0) SizedBox(width: Shape.s(3)),
                      Expanded(
                        child: _TinyToggle(
                          key: ValueKey('macros:midi:$id'),
                          label: name,
                          active:
                              (source.sub.isEmpty ? 'vel' : source.sub) == id,
                          tone: tone,
                          onTap: () => onChange(source.copyWith(sub: id)),
                        ),
                      ),
                    ],
                    SizedBox(width: Shape.s(3)),
                    _TinyToggle(
                      key: const ValueKey('macros:midi:live'),
                      label: 'Live',
                      active: source.path == 'live',
                      tone: tone,
                      onTap: () => onChange(
                        source.copyWith(
                          path: source.path == 'live' ? '' : 'live',
                        ),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    Text(
                      source.path == 'live' ? 'Live' : 'File',
                      style: TextStyles.micro(Grey.g56),
                    ),
                    SizedBox(width: Shape.s(5)),
                    Expanded(
                      child: source.path == 'live'
                          ? Text(
                              'Listening to MIDI live input (all devices)',
                              style: TextStyles.micro(Grey.g76),
                            )
                          : Container(
                              height: Shape.z(18),
                              padding: EdgeInsets.symmetric(
                                horizontal: Shape.s(4),
                              ),
                              alignment: Alignment.centerLeft,
                              decoration: BoxDecoration(
                                color: Grey.g15,
                                borderRadius: Shape.round(3),
                                border: Border.all(color: Grey.g26),
                              ),
                              child: TypedField(
                                key: const ValueKey('macros:midi:path'),
                                text: source.path,
                                standing: true,
                                escapes: true,
                                style: TextStyles.micro(Grey.g91),
                                cursor: Grey.g95,
                                backgroundCursor: Grey.g20,
                                selection: Role.selected.withValues(alpha: 0.4),
                                onDone: (said) {
                                  if (said != null) {
                                    onChange(
                                      source.copyWith(path: said.trim()),
                                    );
                                  }
                                },
                              ),
                            ),
                    ),
                  ],
                ),
              ],
            ),
            MacroSourceKind.osc => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text('Addr', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(5)),
                    Expanded(
                      child: Container(
                        height: Shape.z(18),
                        padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                        alignment: Alignment.centerLeft,
                        decoration: BoxDecoration(
                          color: Grey.g15,
                          borderRadius: Shape.round(3),
                          border: Border.all(color: Grey.g26),
                        ),
                        child: TypedField(
                          key: const ValueKey('macros:osc:addr'),
                          text: source.path.isEmpty ? '/slider/1' : source.path,
                          standing: true,
                          escapes: true,
                          style: TextStyles.micro(Grey.g91),
                          cursor: Grey.g95,
                          backgroundCursor: Grey.g20,
                          selection: Role.selected.withValues(alpha: 0.4),
                          onDone: (said) {
                            if (said != null) {
                              final clean = said.trim();
                              onChange(
                                source.copyWith(
                                  path: clean.isEmpty ? '/slider/1' : clean,
                                ),
                              );
                            }
                          },
                        ),
                      ),
                    ),
                    SizedBox(width: Shape.s(5)),
                    Text('UDP :9000', style: TextStyles.micro(Grey.g44)),
                  ],
                ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    Text('In Min', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(4)),
                    _RangeBox(
                      key: const ValueKey('macros:osc:min'),
                      value: source.a,
                      onDone: (v) => onChange(source.copyWith(a: v)),
                    ),
                    const Spacer(),
                    Text('In Max', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(4)),
                    _RangeBox(
                      key: const ValueKey('macros:osc:max'),
                      value: source.b,
                      onDone: (v) => onChange(source.copyWith(b: v)),
                    ),
                  ],
                ),
              ],
            ),
            MacroSourceKind.layer => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (layers.isEmpty)
                  Text(
                    'Add another layer to read its value.',
                    style: TextStyles.micro(Grey.g56),
                  )
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final (i, l) in layers.indexed) ...[
                          if (i > 0) SizedBox(width: Shape.s(3)),
                          _TinyToggle(
                            key: ValueKey('macros:layer:${l.id}'),
                            label: l.name,
                            active: source.ref == l.id,
                            tone: tone,
                            onTap: () => onChange(source.copyWith(ref: l.id)),
                          ),
                        ],
                      ],
                    ),
                  ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    for (final (i, (prop, name)) in _layerProps.indexed) ...[
                      if (i > 0) SizedBox(width: Shape.s(3)),
                      Expanded(
                        child: _TinyToggle(
                          key: ValueKey('macros:lprop:$prop'),
                          label: name,
                          active: source.sub == prop,
                          tone: tone,
                          onTap: () => onChange(source.copyWith(sub: prop)),
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: Shape.s(4)),
                Row(
                  children: [
                    Text('In Min', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(4)),
                    _RangeBox(
                      key: const ValueKey('macros:layer:min'),
                      value: source.a,
                      onDone: (v) => onChange(source.copyWith(a: v)),
                    ),
                    const Spacer(),
                    Text('In Max', style: TextStyles.micro(Grey.g56)),
                    SizedBox(width: Shape.s(4)),
                    _RangeBox(
                      key: const ValueKey('macros:layer:max'),
                      value: source.b,
                      onDone: (v) => onChange(source.copyWith(b: v)),
                    ),
                  ],
                ),
              ],
            ),
          },
        ],
      ),
    );
  }
}

class _TinyToggle extends StatelessWidget {
  const _TinyToggle({
    required this.label,
    required this.active,
    required this.tone,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool active;
  final Color tone;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, hot) => Container(
      height: Shape.z(18),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: active ? Grey.g20 : (hot ? Grey.g26 : Grey.g15),
        borderRadius: Shape.round(3),
        border: Border.all(color: active ? tone : Grey.g26),
      ),
      child: Center(
        widthFactor: 1,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyles.micro(
            active ? Grey.g95 : (hot ? Grey.g95 : Grey.g76),
          ),
        ),
      ),
    ),
  );
}

class _ActionPill extends StatelessWidget {
  const _ActionPill({
    required this.label,
    required this.tip,
    required this.active,
    required this.onTap,
    super.key,
  });

  final String label;
  final String tip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => maybeTip(
    context,
    tip,
    Pressable(
      onTap: onTap,
      builder: (_, hot) => Container(
        height: Shape.z(20),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? Accent.fill : (hot ? Grey.g26 : InspectorSkin.well),
          borderRadius: Shape.round(4),
          border: Border.all(color: active ? Accent.fill : Grey.g26),
        ),
        child: Text(
          label,
          style: TextStyles.micro(
            active ? Accent.on : (hot ? Grey.g95 : Grey.g76),
          ),
        ),
      ),
    ),
  );
}

class _VariationsStrip extends StatelessWidget {
  const _VariationsStrip({
    required this.vars,
    required this.onNew,
    required this.onRecall,
    required this.onDelete,
  });

  final List<MacroVariation> vars;
  final VoidCallback onNew;
  final ValueChanged<MacroVariation> onRecall;
  final ValueChanged<int> onDelete;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.symmetric(horizontal: Shape.s(6), vertical: Shape.s(4)),
    decoration: BoxDecoration(
      color: InspectorSkin.well,
      borderRadius: Shape.round(5),
      border: Border.all(color: Grey.g20),
    ),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          Pressable(
            key: const ValueKey('macros:var:new'),
            onTap: onNew,
            builder: (_, hot) => Container(
              padding: EdgeInsets.symmetric(
                horizontal: Shape.s(6),
                vertical: Shape.s(2),
              ),
              decoration: BoxDecoration(
                color: hot ? Grey.g26 : Grey.g20,
                borderRadius: Shape.round(3),
              ),
              child: Text(
                '+ New',
                style: TextStyles.micro(hot ? Grey.g95 : Grey.g76),
              ),
            ),
          ),
          for (var i = 0; i < vars.length; i++) ...[
            SizedBox(width: Shape.s(4)),
            Container(
              padding: EdgeInsets.only(left: Shape.s(6), right: Shape.s(3)),
              height: Shape.z(18),
              decoration: BoxDecoration(
                color: Grey.g15,
                borderRadius: Shape.round(3),
                border: Border.all(color: Grey.g26),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Pressable(
                    key: ValueKey('macros:var:$i'),
                    onTap: () => onRecall(vars[i]),
                    builder: (_, hot) => Text(
                      vars[i].name,
                      style: TextStyles.micro(hot ? Accent.fill : Grey.g91),
                    ),
                  ),
                  SizedBox(width: Shape.s(4)),
                  Pressable(
                    key: ValueKey('macros:var:del:$i'),
                    onTap: () => onDelete(i),
                    builder: (_, hot) => Text(
                      '×',
                      style: TextStyles.micro(hot ? Grey.g95 : Grey.g44),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _MappingsTable extends StatelessWidget {
  const _MappingsTable({
    required this.doc,
    required this.bindings,
    required this.rawMap,
    required this.labelOf,
  });

  final InspectorValues doc;
  final List<MacroBinding> bindings;
  final String rawMap;
  final String Function(String prop) labelOf;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(Shape.s(6)),
    decoration: BoxDecoration(
      color: InspectorSkin.well,
      borderRadius: Shape.round(6),
      border: Border.all(color: Grey.g20),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Mappings', style: TextStyles.micro(Grey.g56)),
            ),
            SizedBox(
              width: Shape.z(52),
              child: Text(
                'Min',
                textAlign: TextAlign.right,
                style: TextStyles.micro(Grey.g56),
              ),
            ),
            SizedBox(width: Shape.z(18)),
            SizedBox(
              width: Shape.z(52),
              child: Text(
                'Max',
                textAlign: TextAlign.right,
                style: TextStyles.micro(Grey.g56),
              ),
            ),
            SizedBox(width: Shape.z(16)),
          ],
        ),
        SizedBox(height: Shape.s(3)),
        for (final b in bindings)
          _MappingRow(
            doc: doc,
            binding: b,
            label: labelOf(b.prop),
            onRange: (lo, hi) => doc.str(
              InspectorKey.value('macro_map'),
              updateMacroRange(rawMap, b.prop, lo, hi),
            ),
            onInvert: () => doc.str(
              InspectorKey.value('macro_map'),
              invertMacroBinding(rawMap, b.prop),
            ),
            onRemove: () => doc.str(
              InspectorKey.value('macro_map'),
              removeMacroBinding(rawMap, b.prop),
            ),
          ),
      ],
    ),
  );
}

class _MappingRow extends StatelessWidget {
  const _MappingRow({
    required this.doc,
    required this.binding,
    required this.label,
    required this.onRange,
    required this.onInvert,
    required this.onRemove,
  });

  final InspectorValues doc;
  final MacroBinding binding;
  final String label;
  final void Function(double docMin, double docMax) onRange;
  final VoidCallback onInvert;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final tone = macroSlotColor(binding.slot);
    final shownMin = macroToShown(doc, binding.prop, binding.min);
    final shownMax = macroToShown(doc, binding.prop, binding.max);
    final dec = findCardParam(doc, binding.prop)?.param.dec ?? 2;

    return Padding(
      padding: EdgeInsets.only(top: Shape.s(3)),
      child: Row(
        children: [
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: Shape.s(4),
              vertical: Shape.s(1),
            ),
            decoration: BoxDecoration(
              color: tone.withValues(alpha: 0.18),
              borderRadius: Shape.round(3),
            ),
            child: Text('M${binding.slot}', style: TextStyles.micro(tone)),
          ),
          SizedBox(width: Shape.s(5)),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.micro(Grey.g91),
            ),
          ),
          _RangeBox(
            key: ValueKey('macros:min:${binding.prop}'),
            value: shownMin,
            dec: dec,
            onDone: (v) =>
                onRange(macroToDoc(doc, binding.prop, v), binding.max),
          ),
          SizedBox(
            width: Shape.z(18),
            child: Center(
              child: maybeTip(
                context,
                'Invert range (swap Min / Max)',
                Pressable(
                  key: ValueKey('macros:invert:${binding.prop}'),
                  onTap: onInvert,
                  builder: (_, hot) => Text(
                    '⇄',
                    style: TextStyles.micro(hot ? Accent.fill : Grey.g56),
                  ),
                ),
              ),
            ),
          ),
          _RangeBox(
            key: ValueKey('macros:max:${binding.prop}'),
            value: shownMax,
            dec: dec,
            onDone: (v) =>
                onRange(binding.min, macroToDoc(doc, binding.prop, v)),
          ),
          SizedBox(
            width: Shape.z(16),
            child: Center(
              child: Pressable(
                key: ValueKey('macros:unmap:${binding.prop}'),
                onTap: onRemove,
                builder: (_, hot) => Text(
                  '×',
                  style: TextStyles.micro(hot ? Grey.g95 : Grey.g44),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Single-value [InspectorValues] backing a compact [InspectorNumberField]
/// whose value is persisted inside `v_macro_map` / `v_macro_sources`.
class _MacroNumberDoc extends InspectorValues {
  _MacroNumberDoc(this.parent) : super(parent.kind) {
    actions = parent.actions;
  }

  InspectorValues parent;
  ValueChanged<double>? onResetValue;

  @override
  void beginGesture() {
    parent.beginGesture();
    super.beginGesture();
  }

  @override
  void endGesture() {
    super.endGesture();
    parent.endGesture();
  }

  @override
  void resetIds(Iterable<String> ids) {
    super.resetIds(ids);
    for (final id in ids) {
      if (numbers[id] case final v?) onResetValue?.call(v);
    }
  }
}

class _RangeBox extends StatefulWidget {
  const _RangeBox({
    required this.value,
    required this.onDone,
    this.min,
    this.max,
    this.dec = 2,
    this.def = 0,
    super.key,
  });

  final double value;
  final ValueChanged<double> onDone;
  final double? min;
  final double? max;
  final int dec;
  final double def;

  @override
  State<_RangeBox> createState() => _RangeBoxState();
}

class _RangeBoxState extends State<_RangeBox> {
  static const _fieldId = 'range';
  _MacroNumberDoc? _local;

  _MacroNumberDoc _docOf(InspectorValues parent) {
    final local = _local;
    if (local == null) {
      return _local = _MacroNumberDoc(parent)
        ..numbers[_fieldId] = widget.value
        ..numberDefaults[_fieldId] = widget.def
        ..onResetValue = widget.onDone;
    }
    local
      ..parent = parent
      ..actions = parent.actions
      ..numberDefaults[_fieldId] = widget.def
      ..onResetValue = widget.onDone;
    if (!local.inGesture && local.numbers[_fieldId] != widget.value) {
      local.showAt({_fieldId: widget.value}, const {});
    }
    return local;
  }

  @override
  void dispose() {
    _local?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = InspectorScope.of(context);
    final local = _docOf(scope.doc);
    final param = Parameter(
      id: _fieldId,
      label: '',
      look: widget.min != null && widget.max != null
          ? ParameterLook.bar
          : ParameterLook.scrub,
      min: widget.min,
      max: widget.max,
      def: widget.def,
      dec: widget.dec,
    );
    return SizedBox(
      width: Shape.z(52),
      child: InspectorScope(
        doc: local,
        tick: scope.tick,
        child: RowInfo(
          keys: KeyframeState.off,
          child: InspectorNumberField(
            param,
            id: _fieldId,
            caption: '',
            compact: true,
            onSet: (v) {
              local.setMany({_fieldId: v});
              widget.onDone(v);
            },
          ),
        ),
      ),
    );
  }
}
