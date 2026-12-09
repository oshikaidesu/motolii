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
import 'package:motolii/widgets/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook, IconPress;
import 'package:motolii/widgets/disclosure_triangle.dart'
    show DisclosureTriangle;
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/number_field.dart' show NumberField;
import 'package:motolii/widgets/timeline_painters.dart' show TimelineGlyphs;

/// Human-readable 1-property label for Transform axes and arbitrary effect/layer properties.
String propDisplayLabel(String prop, {String fallback = ''}) {
  switch (prop) {
    case 'x':
      return 'Position X';
    case 'y':
      return 'Position Y';
    case 'z':
      return 'Position Z';
    case 'scale_x':
      return 'Scale X';
    case 'scale_y':
      return 'Scale Y';
    case 'scale_z':
      return 'Scale Z';
    case 'rotate':
      return 'Rotation Z';
    case 'rotate_x':
      return 'Rotation X';
    case 'rotate_y':
      return 'Rotation Y';
    case 'opacity':
      return 'Opacity';
  }
  if (fallback.isNotEmpty) return fallback;
  final clean = formatModLaneLabel('${prop}_mod_amount');
  if (clean.endsWith(' Max')) return clean.substring(0, clean.length - 4);
  if (clean.endsWith(' Amount')) return clean.substring(0, clean.length - 7);
  return prop;
}

/// One selectable axis inside a multi-axis [SignalPopoverTarget] (e.g. X / Y / Z).
class SignalAxisOption {
  const SignalAxisOption({
    required this.prop,
    required this.label,
    this.defaultOn = true,
  });

  final String prop;
  final String label;
  final bool defaultOn;
}

/// Configuration describing what property (or grouped axes) an [InlineNoiseModulator] edits.
class SignalPopoverTarget {
  const SignalPopoverTarget({
    required this.label,
    required this.props,
    required this.groupKey,
    this.axes = const [],
    this.unit = '',
    this.min,
    this.max,
    this.independentSeeds = false,
  });

  final String label;
  final List<String> props;
  final String groupKey;
  final List<SignalAxisOption> axes;
  final String unit;
  final double? min;
  final double? max;
  final bool independentSeeds;

  /// All candidate property names managed by this target (all axes when grouped, else [props]).
  List<String> get allProps =>
      axes.isEmpty ? props : [for (final a in axes) a.prop];
}

/// Collapsible 1-property inline Noise modulator built on [NakedDisclosure] with a flat hairline rule.
/// All 4 parameter cells (± Amount, Evolution, Hz, Seed) and Shuffle share the same [InspectorSkin.cell] row height.
class InlineNoiseModulator extends StatefulWidget {
  const InlineNoiseModulator({
    super.key,
    required this.target,
    this.showTargetLabel = false,
  });

  final SignalPopoverTarget target;
  final bool showTargetLabel;

  @override
  State<InlineNoiseModulator> createState() => _InlineNoiseModulatorState();
}

class _InlineNoiseModulatorState extends State<InlineNoiseModulator> {
  int _seedBump = 0;
  double? _draftSpeed;
  double? _draftSeed;

  String get _signalsKey => InspectorKey.value('signals');
  String get _foldFlag => 'noise.fold.${widget.target.groupKey}';
  String get _symFlag => 'noise.sym.${widget.target.groupKey}';

  Parameter _boundParam(String propId, String label, String groupKey) {
    final range = modAmountRangeFor(
      groupKey,
      min: widget.target.min,
      max: widget.target.max,
      unit: widget.target.unit,
    );
    return Parameter(
      id: propId,
      label: label,
      look: ParameterLook.scrub,
      min: -range.max,
      max: range.max,
      def: 0,
      dec: range.dec,
      unit: widget.target.unit,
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

  List<SignalPipe> _noisePipes(String raw) {
    final set = widget.target.allProps.toSet();
    return [
      for (final l in parseSignalLines(raw))
        if (l.pipe != null &&
            set.contains(l.pipe!.prop) &&
            isNoiseModPipe(l.pipe!))
          l.pipe!,
    ];
  }

  String _candidateNoise(
    InspectorValues doc, {
    required List<String> props,
    required String groupKey,
    required double speed,
    required double seed,
    bool muted = false,
    bool remove = false,
  }) => upsertNoiseModPipes(
    rawSignals: doc.strings[_signalsKey] ?? '',
    props: props,
    clearProps: widget.target.allProps,
    groupKey: groupKey,
    speed: speed,
    seed: seed,
    independentSeeds: widget.target.independentSeeds,
    muted: muted,
    remove: remove,
  );

  void _writeNoise(
    InspectorValues doc, {
    required List<String> props,
    required String groupKey,
    required double speed,
    required double seed,
    bool muted = false,
    bool remove = false,
  }) {
    final next = _candidateNoise(
      doc,
      props: props,
      groupKey: groupKey,
      speed: speed,
      seed: seed,
      muted: muted,
      remove: remove,
    );
    doc.actions.onPreviewSignals?.call(null);
    doc.str(_signalsKey, next);
  }

  // Matches InspectorSkin.cell height so Shuffle and axis chips align cleanly with NumberField rows.
  static ChipLook _cellChipLook({bool center = false}) => ChipLook(
    height: 24,
    padX: 7,
    radius: 5,
    center: center,
    fill: Grey.light ? Grey.g13 : Grey.g20,
    hoverFill: Grey.light ? Grey.g10 : Grey.g26,
    pressedFill: Grey.light ? Grey.g20 : Grey.g15,
    onFill: Grey.g91,
    ink: Grey.g91,
    hoverInk: Grey.g100,
    onInk: Grey.g07,
    bezel: true,
    onWeight: FontWeight.w600,
    text: (c) => TextStyles.micro(c).copyWith(fontWeight: FontWeight.w500),
  );

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final defaultMinId = InspectorKey.value(modMinProp(widget.target.groupKey));
    final defaultAmtId = InspectorKey.value(
      modAmountProp(widget.target.groupKey),
    );
    final defaultPhaseId = InspectorKey.value(
      modPhaseProp(widget.target.groupKey),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([
        doc,
        doc.watch(_signalsKey),
        doc.watch(defaultMinId),
        doc.watch(defaultAmtId),
        doc.watch(defaultPhaseId),
        doc.watch(InspectorKey.keyed(defaultMinId)),
        doc.watch(InspectorKey.keyed(defaultAmtId)),
        doc.watch(InspectorKey.keyed(defaultPhaseId)),
      ]),
      builder: (context, _) {
        final raw = doc.strings[_signalsKey] ?? '';
        final pipes = _noisePipes(raw);
        if (pipes.isEmpty) return const SizedBox.shrink();

        final first = pipes.first;
        final amtProp = first.amtProp ?? modAmountProp(widget.target.groupKey);
        final groupKey = amtProp.endsWith('_mod_amount')
            ? amtProp.substring(0, amtProp.length - 11)
            : widget.target.groupKey;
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
        final muted = pipes.every((p) => p.muted);
        final activeProps = [for (final p in pipes) p.prop];
        final activeSet = activeProps.toSet();
        final open = !(doc.flags[_foldFlag] ?? false);
        final curMax = doc.get(amtId) ?? 0.0;
        final curMin = first.minProp != null
            ? (doc.get(minId) ?? 0.0)
            : -curMax;
        final sym = doc.flags[_symFlag] ?? ((curMin + curMax).abs() < 1e-3);
        final minParam = _boundParam(minProp, 'Min', groupKey);
        final maxParam = _boundParam(amtProp, 'Max', groupKey);
        final phaseParam = _phaseParam(phaseProp);
        final modeLabel = (_draftSpeed ?? speed) <= 1e-4 ? 'Scatter' : 'Wiggle';
        final headerTitle = widget.showTargetLabel
            ? widget.target.label
            : 'Noise';
        final cellChip = _cellChipLook();
        final axisChip = _cellChipLook(center: true);

        void ensureMinPipe() {
          if (first.minProp != null) return;
          _writeNoise(
            doc,
            props: activeProps,
            groupKey: groupKey,
            speed: speed,
            seed: seed,
            muted: muted,
          );
        }

        return Container(
          key: ValueKey('inline-noise:${widget.target.groupKey}'),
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
                key: ValueKey('inline-noise-fold:${widget.target.groupKey}'),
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
                          SizedBox(width: Shape.s(5)),
                          Text(
                            modeLabel,
                            style: TextStyles.micro(muted ? Grey.g44 : Grey.g56)
                                .copyWith(fontSize: TextStyles.px(9)),
                          ),
                        ],
                      ),
                    ),
                    IconPress(
                      (ink) => Glyph(
                        muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                        size: Shape.z(10),
                        color: muted ? Grey.g44 : ink,
                      ),
                      key: ValueKey(
                        'inline-noise-mute:${widget.target.groupKey}',
                      ),
                      tip: muted ? 'Unmute Noise' : 'Mute Noise',
                      size: Shape.z(18),
                      onTap: () => _writeNoise(
                        doc,
                        props: activeProps,
                        groupKey: groupKey,
                        speed: speed,
                        seed: seed,
                        muted: !muted,
                      ),
                    ),
                    IconPress(
                      (ink) =>
                          Glyph(AppGlyphs.close, size: Shape.z(8), color: ink),
                      key: ValueKey(
                        'inline-noise-remove:${widget.target.groupKey}',
                      ),
                      tip: 'Remove Noise',
                      size: Shape.z(18),
                      onTap: () => _writeNoise(
                        doc,
                        props: activeProps,
                        groupKey: groupKey,
                        speed: speed,
                        seed: seed,
                        remove: true,
                      ),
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
                  if (widget.target.axes.length > 1) ...[
                    Row(
                      children: [
                        for (var i = 0; i < widget.target.axes.length; i++) ...[
                          if (i > 0) SizedBox(width: Shape.s(4)),
                          Expanded(
                            child: Chip(
                              key: ValueKey(
                                'inline-axis:${widget.target.groupKey}:${widget.target.axes[i].prop}',
                              ),
                              label: widget.target.axes[i].label,
                              on: activeSet.contains(
                                widget.target.axes[i].prop,
                              ),
                              look: axisChip,
                              onTap: () {
                                final prop = widget.target.axes[i].prop;
                                final nextSet = {...activeSet};
                                if (nextSet.contains(prop)) {
                                  if (nextSet.length <= 1) return;
                                  nextSet.remove(prop);
                                } else {
                                  nextSet.add(prop);
                                }
                                final nextOrdered = [
                                  for (final a in widget.target.axes)
                                    if (nextSet.contains(a.prop)) a.prop,
                                ];
                                _writeNoise(
                                  doc,
                                  props: nextOrdered,
                                  groupKey: groupKey,
                                  speed: speed,
                                  seed: seed,
                                  muted: muted,
                                );
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: Shape.s(4)),
                  ],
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
                              ensureMinPipe();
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
                        key: ValueKey('inline-sym:${widget.target.groupKey}'),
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
                            ensureMinPipe();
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
                              ensureMinPipe();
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
                          key: ValueKey(
                            'inline-speed:${widget.target.groupKey}',
                          ),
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
                              props: activeProps,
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
                                props: activeProps,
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
                              props: activeProps,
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
                          key: ValueKey(
                            'inline-seed:${widget.target.groupKey}',
                          ),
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
                              props: activeProps,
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
                                props: activeProps,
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
                              props: activeProps,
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
                        key: ValueKey(
                          'inline-reseed:${widget.target.groupKey}',
                        ),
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
                            props: activeProps,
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
              ),
            ),
          ),
        );
      },
    );
  }
}
