// Collapsible 1-property inline Noise (Scatter / Wiggle) modulator row embedded inside the Group card.
// Unifies Scatter (Speed = 0) and Wiggle/Evolution (Speed > 0 or keyframed Evolution) with keyframeable Amount and Evolution fields.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedDisclosure;

import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenu, ContextMenuItem, ContextMenuState;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, IconPress, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart'
    show DisclosureTriangle;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/number_field.dart' show NumberField;
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;

/// Collapsible 1-property inline Noise (Scatter / Wiggle) modulator built on [NakedDisclosure].
/// All parameter cells (Min, Max, Evol, Hz, Seed) and Shuffle share [InspectorSkin.cell] row height.
class InlineNoiseModulator extends StatefulWidget {
  const InlineNoiseModulator({
    super.key,
    required this.prop,
    required this.label,
    this.unit = '',
    this.min,
    this.max,
  });

  final String prop;
  final String label;
  final String unit;
  final double? min;
  final double? max;

  @override
  State<InlineNoiseModulator> createState() => _InlineNoiseModulatorState();
}

class _InlineNoiseModulatorState extends State<InlineNoiseModulator> {
  final _sourceMenu = GlobalKey<ContextMenuState>();
  int _seedBump = 0;
  double? _draftSpeed;
  double? _draftSeed;

  String get _signalsKey => InspectorKey.value('signals');
  String get _foldFlag => 'noise.fold.${widget.prop}';
  String get _symFlag => 'noise.sym.${widget.prop}';

  Parameter _boundParam(String propId, String label, String groupKey) {
    final range = modAmountRangeFor(
      groupKey,
      min: widget.min,
      max: widget.max,
      unit: widget.unit,
    );
    return Parameter(
      id: propId,
      label: label,
      look: ParameterLook.scrub,
      min: -range.max,
      max: range.max,
      def: 0,
      dec: range.dec,
      unit: widget.unit,
      open: true,
    );
  }

  Parameter _phaseParam(String phaseProp) => Parameter(
    id: phaseProp,
    label: 'Evolution',
    look: ParameterLook.scrub,
    min: -100,
    max: 100,
    def: 0,
    dec: 2,
    open: true,
  );

  SignalPipe? _noisePipe(String raw) {
    for (final l in parseSignalLines(raw)) {
      final p = l.pipe;
      if (p != null && p.prop == widget.prop && isGroupModPipe(p)) return p;
    }
    return null;
  }

  void _replaceModPipe(InspectorValues doc, SignalPipe? nextPipe) {
    final raw = doc.strings[_signalsKey] ?? '';
    final lines = parseSignalLines(raw);
    final out = <SignalLine>[];
    var replaced = false;
    for (final l in lines) {
      final p = l.pipe;
      if (p != null && p.prop == widget.prop && isGroupModPipe(p)) {
        if (nextPipe != null && !replaced) {
          out.add(
            SignalLine(
              index: l.index,
              raw: nextPipe.serialize(),
              pipe: nextPipe,
            ),
          );
          replaced = true;
        }
      } else {
        out.add(l);
      }
    }
    if (nextPipe != null && !replaced) {
      out.add(
        SignalLine(
          index: out.length,
          raw: nextPipe.serialize(),
          pipe: nextPipe,
        ),
      );
    }
    doc.actions.onPreviewSignals?.call(null);
    doc.str(_signalsKey, serializeSignalLines(out));
  }

  void _openSourceMenu(
    InspectorValues doc,
    SignalPipe current,
    String minProp,
    String amtProp,
    String phaseProp,
  ) {
    final choices = doc.actions.layerChoices?.call() ?? const [];
    final audioLayer = choices.where((c) => c.hasAudio).firstOrNull;
    final audioId = '${audioLayer?.id ?? 0}';
    void pick(
      String source,
      List<String> args, {
      double lo = 0,
      double hi = 1,
    }) {
      _replaceModPipe(
        doc,
        SignalPipe(
          prop: widget.prop,
          muted: current.muted,
          op: '+',
          lo: lo,
          hi: hi,
          source: source,
          args: args,
          minProp: minProp,
          amtProp: amtProp,
          phaseProp: source == 'wave' ? phaseProp : null,
        ),
      );
    }

    _sourceMenu.currentState?.show(Offset(Shape.z(60), Shape.z(24)), [
      ContextMenuItem(
        'Noise · Scatter / Wiggle',
        () => pick('wave', const ['noise', '0', '1.25', '13.7'], lo: -1, hi: 1),
        id: 'mod-src-noise:${widget.prop}',
      ),
      ContextMenuItem(
        'Audio · Bass (Kick)',
        () => pick('audio', ['bass', audioId, '1.5', '0.05']),
        id: 'mod-src-bass:${widget.prop}',
      ),
      ContextMenuItem(
        'Audio · Onset (Hit)',
        () => pick('audio', ['onset', audioId, '1.5', '0.04']),
        id: 'mod-src-onset:${widget.prop}',
      ),
      ContextMenuItem(
        'Audio · Treble (Hi-Hat)',
        () => pick('audio', ['treble', audioId, '1.5', '0.05']),
        id: 'mod-src-treble:${widget.prop}',
      ),
      ContextMenuItem(
        'Beat · Pulse',
        () => pick('beat', const ['pulse', '1', '0', '4']),
        id: 'mod-src-beat:${widget.prop}',
      ),
      ContextMenuItem(
        'Index · Stagger',
        () => pick('index', const ['stagger', '0.1', '1']),
        id: 'mod-src-index:${widget.prop}',
      ),
      ContextMenuItem(
        'Field · Radial',
        () => pick('field', const ['radial', '0', '0', '1']),
        id: 'mod-src-field:${widget.prop}',
      ),
      for (final other in choices.take(3))
        ContextMenuItem(
          'Field · Follow ${other.name}',
          () => pick('field', ['radial', 'layer:${other.id}', '1.5']),
          id: 'mod-src-field-layer-${other.id}:${widget.prop}',
        ),
    ]);
  }

  String _candidateNoise(
    InspectorValues doc, {
    required String groupKey,
    required double speed,
    required double seed,
    bool muted = false,
    bool remove = false,
  }) => upsertNoiseModPipes(
    rawSignals: doc.strings[_signalsKey] ?? '',
    props: [widget.prop],
    groupKey: groupKey,
    speed: speed,
    seed: seed,
    muted: muted,
    remove: remove,
  );

  void _writeNoise(
    InspectorValues doc, {
    required String groupKey,
    required double speed,
    required double seed,
    bool muted = false,
    bool remove = false,
  }) {
    final next = _candidateNoise(
      doc,
      groupKey: groupKey,
      speed: speed,
      seed: seed,
      muted: muted,
      remove: remove,
    );
    doc.actions.onPreviewSignals?.call(null);
    doc.str(_signalsKey, next);
  }

  // Matches InspectorSkin.cell height so Shuffle aligns cleanly with NumberField rows.
  static ChipLook _cellChipLook() =>
      ChipLook.tool.copyWith(height: 24, padX: 7);

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final defaultMinId = InspectorKey.value(modMinProp(widget.prop));
    final defaultAmtId = InspectorKey.value(modAmountProp(widget.prop));
    final defaultPhaseId = InspectorKey.value(modPhaseProp(widget.prop));
    return ListenableBuilder(
      listenable: Listenable.merge([
        doc.watch(_signalsKey),
        doc.watch(_foldFlag),
        doc.watch(_symFlag),
        doc.watch(defaultMinId),
        doc.watch(defaultAmtId),
        doc.watch(defaultPhaseId),
        doc.watch(InspectorKey.keyed(defaultMinId)),
        doc.watch(InspectorKey.keyed(defaultAmtId)),
        doc.watch(InspectorKey.keyed(defaultPhaseId)),
      ]),
      builder: (context, _) {
        final raw = doc.strings[_signalsKey] ?? '';
        final first = _noisePipe(raw);
        if (first == null) return const SizedBox.shrink();

        final amtProp = first.amtProp ?? modAmountProp(widget.prop);
        final groupKey = amtProp.endsWith('_mod_amount')
            ? amtProp.substring(0, amtProp.length - 11)
            : widget.prop;
        final minProp = first.minProp ?? modMinProp(groupKey);
        final phaseProp = first.phaseProp ?? modPhaseProp(groupKey);
        final minId = InspectorKey.value(minProp);
        final amtId = InspectorKey.value(amtProp);
        final phaseId = InspectorKey.value(phaseProp);
        final speed = first.args.length >= 2
            ? (double.tryParse(first.args[1]) ?? 0.0)
            : 0.0;
        final seed = first.args.length >= 3
            ? (double.tryParse(first.args[2]) ?? 1.25)
            : 1.25;
        final muted = first.muted;
        final open = !(doc.flags[_foldFlag] ?? false);
        final curMax = doc.get(amtId) ?? 0.0;
        final curMin = doc.get(minId) ?? 0.0;
        final sym = doc.flags[_symFlag] ?? ((curMin + curMax).abs() < 1e-3);
        final minParam = _boundParam(minProp, 'Min', groupKey);
        final maxParam = _boundParam(amtProp, 'Max', groupKey);
        final phaseParam = _phaseParam(phaseProp);
        final isNoise = isNoiseModPipe(first);
        final modeLabel = isNoise
            ? ((_draftSpeed ?? speed) <= 1e-4 ? 'Scatter' : 'Wiggle')
            : first.shortSource({
                for (final c in doc.actions.layerChoices?.call() ?? const [])
                  c.id: c.name,
              });
        final headerTitle = widget.label;
        final cellChip = _cellChipLook();

        return ContextMenu(
          key: _sourceMenu,
          child: Container(
            key: ValueKey('inline-noise:${widget.prop}'),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: Grey.g20)),
            ),
            child: NakedDisclosure(
              expanded: open,
              onExpandedChanged: (v) => doc.flag(_foldFlag, !v),
              enableFeedback: false,
              semanticLabel: headerTitle,
              animationStyle: AnimationStyle(
                curve: Motion.spatialCurve,
                duration: Motion.spatialFastDur,
                reverseDuration: Motion.spatialFastDur,
              ),
              builder: (_, st, _) {
                final hot = st.isHovered || st.isFocused;
                return Container(
                  key: ValueKey('inline-noise-fold:${widget.prop}'),
                  height: Shape.z(26),
                  color: DarkGrey.transparent,
                  padding: EdgeInsets.only(left: Shape.s(2)),
                  child: Row(
                    children: [
                      DisclosureTriangle(open: open, hot: hot || open),
                      SizedBox(width: Shape.s(5)),
                      Container(
                        width: Shape.z(5),
                        height: Shape.z(5),
                        decoration: BoxDecoration(
                          color: muted ? Grey.g44 : Accent.ink,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: Shape.s(5)),
                      Expanded(
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                headerTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style:
                                    TextStyles.micro(
                                      muted
                                          ? Grey.g56
                                          : (hot ? Grey.g100 : Grey.g91),
                                    ).copyWith(
                                      fontWeight: FontWeight.w600,
                                      decoration: muted
                                          ? TextDecoration.lineThrough
                                          : null,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(width: Shape.s(4)),
                      Pressable(
                        key: ValueKey('inline-noise-source:${widget.prop}'),
                        tip: 'Change modulator source',
                        onTap: () => _openSourceMenu(
                          doc,
                          first,
                          minProp,
                          amtProp,
                          phaseProp,
                        ),
                        builder: (_, h) => Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: Shape.s(5),
                            vertical: Shape.s(2),
                          ),
                          decoration: BoxDecoration(
                            color: h ? WindowTokens.raised : WindowTokens.well,
                            borderRadius: Shape.round(WindowTokens.chipRadius),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                modeLabel,
                                style: TextStyles.micro(
                                  muted ? Grey.g44 : (h ? Grey.g95 : Grey.g76),
                                ).copyWith(fontSize: TextStyles.px(9)),
                              ),
                              SizedBox(width: Shape.s(3)),
                              DisclosureTriangle(
                                open: true,
                                size: Shape.z(6),
                                color: muted
                                    ? Grey.g44
                                    : (h ? Grey.g95 : Grey.g56),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(width: Shape.s(2)),
                      IconPress(
                        (ink) => Glyph(
                          muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                          size: Shape.z(10),
                          color: muted ? Grey.g44 : ink,
                        ),
                        key: ValueKey('inline-noise-mute:${widget.prop}'),
                        tip: muted
                            ? 'Unmute ${isNoise ? 'Noise' : modeLabel}'
                            : 'Mute ${isNoise ? 'Noise' : modeLabel}',
                        size: Shape.z(20),
                        onTap: () => isNoise
                            ? _writeNoise(
                                doc,
                                groupKey: groupKey,
                                speed: speed,
                                seed: seed,
                                muted: !muted,
                              )
                            : _replaceModPipe(
                                doc,
                                first.copyWith(muted: !muted),
                              ),
                      ),
                      IconPress(
                        (ink) => Glyph(
                          AppGlyphs.close,
                          size: Shape.z(8),
                          color: ink,
                        ),
                        key: ValueKey('inline-noise-remove:${widget.prop}'),
                        tip: 'Remove Modulator',
                        size: Shape.z(20),
                        onTap: () => _replaceModPipe(doc, null),
                      ),
                    ],
                  ),
                );
              },
              panel: Padding(
                padding: EdgeInsets.fromLTRB(
                  Shape.s(2),
                  Shape.s(2),
                  Shape.s(2),
                  Shape.s(8),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Row 1: Keyframeable Min & Max bounds (negative/asymmetric allowed, with optional ± mirror link).
                    Row(
                      children: [
                        Expanded(
                          child: RowInfo(
                            keys: doc.keys[minId] ?? KeyframeState.off,
                            child: InspectorNumberField(
                              minParam,
                              key: ValueKey('inline-min:$minId'),
                              id: minId,
                              caption: 'Min',
                              compact: true,
                              onSet: (v) {
                                if (sym) {
                                  doc.setMany({minId: v, amtId: -v});
                                } else {
                                  doc.set(minId, v);
                                }
                              },
                            ),
                          ),
                        ),
                        SizedBox(width: Shape.s(3)),
                        IconPress(
                          (ink) => Glyph(
                            TimelineGlyphs.link,
                            size: Shape.z(10),
                            color: sym ? Accent.ink : ink,
                          ),
                          key: ValueKey('inline-sym:${widget.prop}'),
                          tip: sym
                              ? 'Unlink Min / Max for asymmetric range'
                              : 'Mirror Min / Max symmetrically (±)',
                          on: sym,
                          size: InspectorSkin.cell,
                          width: Shape.z(20),
                          onTap: () {
                            final nextSym = !sym;
                            doc.flag(_symFlag, nextSym);
                            if (nextSym) {
                              final v = (doc.get(amtId) ?? 0.0).abs();
                              doc.setMany({minId: -v, amtId: v});
                            }
                          },
                        ),
                        SizedBox(width: Shape.s(3)),
                        Expanded(
                          child: RowInfo(
                            keys: doc.keys[amtId] ?? KeyframeState.off,
                            child: InspectorNumberField(
                              maxParam,
                              key: ValueKey('inline-amt:$amtId'),
                              id: amtId,
                              caption: 'Max',
                              compact: true,
                              onSet: (v) {
                                if (sym) {
                                  doc.setMany({minId: -v, amtId: v});
                                } else {
                                  doc.set(amtId, v);
                                }
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (isNoise) ...[
                      SizedBox(height: Shape.s(4)),
                      // Row 2: Keyframeable Evolution & Speed (Hz).
                      Row(
                        children: [
                          Expanded(
                            child: RowInfo(
                              keys: doc.keys[phaseId] ?? KeyframeState.off,
                              child: InspectorNumberField(
                                phaseParam,
                                key: ValueKey('inline-phase:$phaseId'),
                                id: phaseId,
                                caption: 'Evol',
                                compact: true,
                              ),
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Expanded(
                            child: NumberField(
                              key: ValueKey('inline-speed:${widget.prop}'),
                              inline: true,
                              height: InspectorSkin.cell,
                              caption: 'Hz',
                              value: () => _draftSpeed ?? speed,
                              text: (v, room) => v.toStringAsFixed(2),
                              style: TextStyles.value(Grey.g95),
                              accent: Accent.ink,
                              onGrab: () => _draftSpeed = speed,
                              onChange: (v) {
                                final clamped = math.max(0.0, v);
                                _draftSpeed = clamped;
                                final cand = _candidateNoise(
                                  doc,
                                  groupKey: groupKey,
                                  speed: clamped,
                                  seed: _draftSeed ?? seed,
                                  muted: muted,
                                );
                                doc.actions.onPreviewSignals?.call(cand);
                              },
                              onDrop: () {
                                final v = _draftSpeed;
                                _draftSpeed = null;
                                if (v != null) {
                                  _writeNoise(
                                    doc,
                                    groupKey: groupKey,
                                    speed: v,
                                    seed: seed,
                                    muted: muted,
                                  );
                                }
                              },
                              onType: (v) {
                                _draftSpeed = null;
                                _writeNoise(
                                  doc,
                                  groupKey: groupKey,
                                  speed: math.max(0.0, v),
                                  seed: seed,
                                  muted: muted,
                                );
                              },
                              perPx: 0.02,
                              step: 0.05,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: Shape.s(4)),
                      // Row 3: Seed + Shuffle.
                      Row(
                        children: [
                          Expanded(
                            child: NumberField(
                              key: ValueKey('inline-seed:${widget.prop}'),
                              inline: true,
                              height: InspectorSkin.cell,
                              caption: 'Seed',
                              value: () => _draftSeed ?? seed,
                              text: (v, room) => room.isInfinite
                                  ? v.toStringAsFixed(2)
                                  : v.toStringAsFixed(1),
                              style: TextStyles.value(Grey.g91),
                              accent: Accent.ink,
                              onGrab: () => _draftSeed = seed,
                              onChange: (v) {
                                _draftSeed = v;
                                final cand = _candidateNoise(
                                  doc,
                                  groupKey: groupKey,
                                  speed: _draftSpeed ?? speed,
                                  seed: v,
                                  muted: muted,
                                );
                                doc.actions.onPreviewSignals?.call(cand);
                              },
                              onDrop: () {
                                final v = _draftSeed;
                                _draftSeed = null;
                                if (v != null) {
                                  _writeNoise(
                                    doc,
                                    groupKey: groupKey,
                                    speed: speed,
                                    seed: v,
                                    muted: muted,
                                  );
                                }
                              },
                              onType: (v) {
                                _draftSeed = null;
                                _writeNoise(
                                  doc,
                                  groupKey: groupKey,
                                  speed: speed,
                                  seed: v,
                                  muted: muted,
                                );
                              },
                              perPx: 0.25,
                              step: 1.0,
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Chip(
                            key: ValueKey('inline-reseed:${widget.prop}'),
                            label: 'Shuffle',
                            look: cellChip,
                            onTap: () {
                              _seedBump++;
                              final nextSeed =
                                  ((DateTime.now().microsecondsSinceEpoch ^
                                          (_seedBump * 7919)) %
                                      997) +
                                  0.25;
                              _writeNoise(
                                doc,
                                groupKey: groupKey,
                                speed: speed,
                                seed: nextSeed,
                                muted: muted,
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
