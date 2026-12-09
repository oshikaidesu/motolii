// Compact signal modulator popover shared by individual number fields and grouped Transform rows (Position / Scale / Rotation).
// Unifies Scatter (Speed = 0) and Wiggle/Evolution (Speed > 0 or keyframed Evolution) with keyframeable Amount and Evolution fields.
import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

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
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/number_field.dart' show NumberField;
import 'package:motolii/widgets/timeline_painters.dart' show TimelineGlyphs;

/// Drag payload created when long-pressing any numeric property block in a Group
/// layer inspector to drop it onto the pinned Group card as a 1-property modulator row.
class InspectorPropDrag {
  const InspectorPropDrag({
    required this.prop,
    required this.label,
    this.unit = '',
    this.min,
    this.max,
    this.valueText = '',
  });

  final String prop;
  final String label;
  final String unit;
  final double? min;
  final double? max;
  final String valueText;
}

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
  return clean.endsWith(' Amount')
      ? clean.substring(0, clean.length - 7)
      : prop;
}

/// Floating elevated visual shown under the cursor when a number block is lifted by long-press.
class FloatingPropBlock extends StatelessWidget {
  const FloatingPropBlock({super.key, required this.drag});
  final InspectorPropDrag drag;

  @override
  Widget build(BuildContext context) {
    final bg = Grey.light ? Grey.g00 : Grey.g15;
    final shadow = Grey.light
        ? Grey.g100.withValues(alpha: 0.18)
        : Grey.g00.withValues(alpha: 0.6);
    return DefaultTextStyle(
      style: TextStyles.value(Grey.g95),
      child: Transform.scale(
        scale: 1.04,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(10),
            vertical: Shape.s(6),
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: Shape.round(6),
            border: Border.all(
              color: Accent.ink.withValues(alpha: 0.75),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: shadow,
                blurRadius: 16,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: Shape.z(6),
                height: Shape.z(6),
                decoration: BoxDecoration(
                  color: Accent.ink,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: Shape.s(6)),
              Text(
                drag.label,
                style: TextStyles.micro(Grey.g95)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
              if (drag.valueText.isNotEmpty) ...[
                SizedBox(width: Shape.s(8)),
                Text(drag.valueText, style: TextStyles.value(Accent.ink)),
              ],
            ],
          ),
        ),
      ),
    );
  }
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

/// Configuration describing what property (or grouped axes like Position X+Y+Z) a [SignalPopover] edits.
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

/// Overlay controller that presents [SignalPopoverCard] anchored near a socket dot or Transform row icon.
abstract final class SignalPopover {
  static OverlayEntry? _open;

  static void close() {
    _open?.remove();
    _open = null;
  }

  static void show({
    required BuildContext context,
    required Offset globalAnchor,
    required SignalPopoverTarget target,
  }) {
    close();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final scope = InspectorScope.of(context);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayContext) {
        final screen = MediaQuery.sizeOf(overlayContext);
        final cardW = Shape.z(252);
        const estH = 236.0;
        final left = (globalAnchor.dx - cardW * 0.2)
            .clamp(8.0, math.max(8.0, screen.width - cardW - 8.0))
            .toDouble();
        final top = globalAnchor.dy + estH + 12 <= screen.height
            ? globalAnchor.dy + 4.0
            : math.max(8.0, globalAnchor.dy - estH - 8.0);
        return InspectorScope(
          doc: scope.doc,
          tick: scope.tick,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () {
                    scope.doc.actions.onPreviewSignals?.call(null);
                    close();
                  },
                ),
              ),
              Positioned(
                left: left,
                top: top,
                width: cardW,
                child: Focus(
                  autofocus: true,
                  onKeyEvent: (_, e) {
                    if (e.logicalKey == LogicalKeyboardKey.escape) {
                      scope.doc.actions.onPreviewSignals?.call(null);
                      close();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: SignalPopoverCard(target: target, onClose: close),
                ),
              ),
            ],
          ),
        );
      },
    );
    _open = entry;
    overlay.insert(entry);
  }
}

/// Standalone popover body (also directly testable/renderable in goldens without Overlay).
class SignalPopoverCard extends StatefulWidget {
  const SignalPopoverCard({super.key, required this.target, this.onClose});

  final SignalPopoverTarget target;
  final VoidCallback? onClose;

  @override
  State<SignalPopoverCard> createState() => _SignalPopoverCardState();
}

class _SignalPopoverCardState extends State<SignalPopoverCard> {
  int _tab = 0; // 0 = Noise (Scatter/Wiggle), 1 = Signals (Wave/Beat/Audio/Stagger/Ref)
  int _seedBump = 0;
  late Set<String> _pickedAxes;

  @override
  void initState() {
    super.initState();
    _pickedAxes = _defaultAxes();
  }

  Set<String> _defaultAxes() => widget.target.axes.isEmpty
      ? widget.target.props.toSet()
      : {
          for (final a in widget.target.axes)
            if (a.defaultOn) a.prop,
        };

  List<String> _effectiveProps(String raw) {
    if (widget.target.axes.isEmpty) return widget.target.props;
    final activeInDoc = {
      for (final l in _matchingLines(raw))
        if (isNoiseModPipe(l.pipe!)) l.pipe!.prop,
    };
    final chosen = activeInDoc.isNotEmpty ? activeInDoc : _pickedAxes;
    return [
      for (final a in widget.target.axes)
        if (chosen.contains(a.prop)) a.prop,
    ];
  }

  String get _signalsKey => InspectorKey.value('signals');
  String get _amtProp => modAmountProp(widget.target.groupKey);
  String get _phaseProp => modPhaseProp(widget.target.groupKey);
  String get _amtId => InspectorKey.value(_amtProp);
  String get _phaseId => InspectorKey.value(_phaseProp);

  Parameter _amountParam() {
    final range = modAmountRangeFor(
      widget.target.groupKey,
      min: widget.target.min,
      max: widget.target.max,
      unit: widget.target.unit,
    );
    return Parameter(
      id: _amtProp,
      label: 'Amount',
      look: ParameterLook.scrub,
      min: 0,
      max: range.max,
      def: 0,
      dec: range.dec,
      unit: widget.target.unit,
      open: true,
    );
  }

  Parameter _phaseParam() => Parameter(
    id: _phaseProp,
    label: 'Evolution',
    look: ParameterLook.scrub,
    min: -100,
    max: 100,
    def: 0,
    dec: 2,
    open: true,
  );

  List<SignalLine> _matchingLines(String raw) {
    final set = widget.target.allProps.toSet();
    return [
      for (final l in parseSignalLines(raw))
        if (l.pipe != null && set.contains(l.pipe!.prop)) l,
    ];
  }

  SignalPipe? _activeNoise(String raw) {
    for (final l in _matchingLines(raw)) {
      if (isNoiseModPipe(l.pipe!)) return l.pipe;
    }
    return null;
  }

  double _noiseSpeed(SignalPipe? p) => p != null && p.args.length >= 2
      ? (double.tryParse(p.args[1]) ?? 0.0)
      : 0.0;

  double _noiseSeed(SignalPipe? p) => p != null && p.args.length >= 3
      ? (double.tryParse(p.args[2]) ?? 1.25)
      : 1.25;

  void _commitSignals(InspectorValues doc, String next) {
    doc.actions.onPreviewSignals?.call(null);
    doc.str(_signalsKey, next);
  }

  void _writeNoise(
    InspectorValues doc, {
    required double speed,
    required double seed,
    List<String>? propsOverride,
    bool muted = false,
    bool ensureAmount = false,
    bool remove = false,
  }) {
    final raw = doc.strings[_signalsKey] ?? '';
    final activeProps = propsOverride ?? _effectiveProps(raw);
    final next = upsertNoiseModPipes(
      rawSignals: raw,
      props: activeProps,
      clearProps: widget.target.allProps,
      groupKey: widget.target.groupKey,
      speed: speed,
      seed: seed,
      independentSeeds: widget.target.independentSeeds,
      muted: muted,
      remove: remove,
    );
    _commitSignals(doc, next);
    if (!remove && ensureAmount) {
      final cur = doc.get(_amtId) ?? 0.0;
      if (cur.abs() < 1e-6) {
        doc.set(
          _amtId,
          defaultModAmountFor(
            widget.target.groupKey,
            min: widget.target.min,
            max: widget.target.max,
          ),
        );
      }
      if (doc.get(_phaseId) == null) {
        doc.set(_phaseId, 0.0);
      }
    }
  }

  void _ensureNoiseEnabled(InspectorValues doc) {
    final raw = doc.strings[_signalsKey] ?? '';
    if (_activeNoise(raw) != null) return;
    _writeNoise(doc, speed: 0.0, seed: 1.25);
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final bg = Grey.light ? Grey.g07 : Grey.g13;
    final panelShadow = Grey.light
        ? Grey.g100.withValues(alpha: 0.14)
        : Grey.g00.withValues(alpha: 0.55);
    return ListenableBuilder(
      listenable: Listenable.merge([
        doc,
        doc.watch(_signalsKey),
        doc.watch(_amtId),
        doc.watch(_phaseId),
        doc.watch(InspectorKey.keyed(_amtId)),
        doc.watch(InspectorKey.keyed(_phaseId)),
      ]),
      builder: (context, _) {
        final raw = doc.strings[_signalsKey] ?? '';
        final noise = _activeNoise(raw);
        final allLines = _matchingLines(raw);
        final speed = _noiseSpeed(noise);
        final seed = _noiseSeed(noise);
        final muted = noise?.muted ?? false;
        final isActive = noise != null && !muted;

        return Container(
          key: ValueKey('signal-popover-${widget.target.groupKey}'),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: Shape.round(6),
            border: Border.all(color: Grey.g26),
            boxShadow: [
              BoxShadow(
                color: panelShadow,
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header: target label + Scatter/Wiggle badge + Mute / Remove actions.
              Container(
                height: Shape.z(28),
                padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
                decoration: BoxDecoration(
                  color: Grey.g10,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(5),
                  ),
                  border: Border(bottom: BorderSide(color: Grey.g20)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: Shape.z(6),
                      height: Shape.z(6),
                      decoration: BoxDecoration(
                        color: isActive ? Accent.ink : Grey.g44,
                        shape: BoxShape.circle,
                      ),
                    ),
                    SizedBox(width: Shape.s(6)),
                    Expanded(
                      child: Text(
                        widget.target.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(Grey.g95)
                            .copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (noise != null) ...[
                      Pressable(
                        key: const ValueKey('signal-popover-mute'),
                        tip: muted ? 'Unmute Noise' : 'Mute Noise',
                        onTap: () => _writeNoise(
                          doc,
                          speed: speed,
                          seed: seed,
                          muted: !muted,
                        ),
                        builder: (_, hot) => Container(
                          width: Shape.z(20),
                          height: Shape.z(20),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: hot ? Grey.g20 : null,
                            borderRadius: Shape.round(3),
                          ),
                          child: Glyph(
                            muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                            size: Shape.z(10),
                            color: muted
                                ? Grey.g44
                                : (hot ? Grey.g100 : Grey.g76),
                          ),
                        ),
                      ),
                      Pressable(
                        key: const ValueKey('signal-popover-remove'),
                        tip: 'Remove Noise',
                        onTap: () => _writeNoise(
                          doc,
                          speed: speed,
                          seed: seed,
                          remove: true,
                        ),
                        builder: (_, hot) => Container(
                          width: Shape.z(20),
                          height: Shape.z(20),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: hot ? Grey.g20 : null,
                            borderRadius: Shape.round(3),
                          ),
                          child: Glyph(
                            AppGlyphs.close,
                            size: Shape.z(9),
                            color: hot ? Grey.g100 : Grey.g56,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // Mode tabs: Noise (Scatter / Wiggle) vs Other signals.
              Padding(
                padding: EdgeInsets.fromLTRB(
                  Shape.s(8),
                  Shape.s(6),
                  Shape.s(8),
                  Shape.s(4),
                ),
                child: Row(
                  children: [
                    _PopoverTab(
                      key: const ValueKey('signal-tab-noise'),
                      label: 'Noise',
                      hint: speed > 0 ? 'Wiggle' : 'Scatter',
                      selected: _tab == 0,
                      onTap: () => setState(() => _tab = 0),
                    ),
                    SizedBox(width: Shape.s(4)),
                    _PopoverTab(
                      key: const ValueKey('signal-tab-other'),
                      label: 'Signals',
                      hint:
                          allLines.length >
                              (noise == null ? 0 : widget.target.props.length)
                          ? '${allLines.length}'
                          : '',
                      selected: _tab == 1,
                      onTap: () => setState(() => _tab = 1),
                    ),
                  ],
                ),
              ),
              if (_tab == 0)
                _buildNoiseTab(
                  doc,
                  raw: raw,
                  noise: noise,
                  speed: speed,
                  seed: seed,
                )
              else
                _buildOtherTab(doc, raw: raw, lines: allLines),
            ],
          ),
        );
      },
    );
  }

  Widget _buildNoiseTab(
    InspectorValues doc, {
    required String raw,
    required SignalPipe? noise,
    required double speed,
    required double seed,
  }) {
    final amtParam = _amountParam();
    final phaseParam = _phaseParam();
    final enabled = noise != null;
    final activeProps = _effectiveProps(raw);
    final activeSet = activeProps.toSet();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Shape.s(8),
        Shape.s(2),
        Shape.s(8),
        Shape.s(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.target.axes.length > 1) ...[
            _LabeledField(
              label: 'Axes',
              child: Row(
                children: [
                  for (var i = 0; i < widget.target.axes.length; i++) ...[
                    if (i > 0) SizedBox(width: Shape.s(4)),
                    Expanded(
                      child: _AxisToggleChip(
                        key: ValueKey(
                          'signal-axis-${widget.target.axes[i].prop}',
                        ),
                        label: widget.target.axes[i].label,
                        selected: activeSet.contains(
                          widget.target.axes[i].prop,
                        ),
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
                          setState(() => _pickedAxes = nextSet);
                          if (enabled) {
                            _writeNoise(
                              doc,
                              speed: speed,
                              seed: seed,
                              propsOverride: nextOrdered,
                              muted: noise.muted,
                            );
                          }
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(height: Shape.s(5)),
          ],
          if (!enabled) ...[
            Pressable(
              key: const ValueKey('signal-noise-enable'),
              tip: 'Enable Noise (Scatter at Speed 0, Wiggle at Speed > 0)',
              onTap: () {
                _writeNoise(doc, speed: 0.0, seed: 1.25, ensureAmount: true);
                widget.onClose?.call();
              },
              builder: (_, hot) => Container(
                height: Shape.z(24),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hot
                      ? Accent.ink.withValues(alpha: 0.22)
                      : Accent.ink.withValues(alpha: 0.14),
                  borderRadius: Shape.round(4),
                  border: Border.all(color: Accent.ink.withValues(alpha: 0.35)),
                ),
                child: Text(
                  '+ Enable Noise (Scatter / Wiggle)',
                  style: TextStyles.micro(Accent.ink)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            SizedBox(height: Shape.s(6)),
          ],
          // Amount (±): keyframeable spread radius / amplitude.
          _LabeledField(
            label: '± Amount',
            child: RowInfo(
              keys: doc.keys[_amtId] ?? KeyframeState.off,
              child: InspectorNumberField(
                amtParam,
                key: ValueKey('sig-amt:$_amtId'),
                id: _amtId,
                caption: '',
                compact: true,
                onSet: (v) {
                  _ensureNoiseEnabled(doc);
                  doc.set(_amtId, v);
                },
              ),
            ),
          ),
          SizedBox(height: Shape.s(5)),
          // Evolution (Phase): keyframeable drift/motion inside the current Amount.
          _LabeledField(
            label: 'Evolution',
            child: RowInfo(
              keys: doc.keys[_phaseId] ?? KeyframeState.off,
              child: InspectorNumberField(
                phaseParam,
                key: ValueKey('sig-phase:$_phaseId'),
                id: _phaseId,
                caption: '',
                compact: true,
                onSet: (v) {
                  _ensureNoiseEnabled(doc);
                  doc.set(_phaseId, v);
                },
              ),
            ),
          ),
          SizedBox(height: Shape.s(5)),
          // Speed (Hz): 0 = static Scatter, > 0 = continuous Wiggle.
          _LabeledField(
            label: 'Speed',
            child: NumberField(
              key: ValueKey('sig-speed:${widget.target.groupKey}'),
              inline: true,
              height: InspectorSkin.cell,
              caption: speed <= 1e-4 ? 'Scatter' : 'Wiggle',
              value: () => speed,
              text: (v, room) => room.isInfinite
                  ? v.toStringAsFixed(2)
                  : '${v.toStringAsFixed(2)} Hz',
              style: TextStyles.value(Grey.g95),
              accent: Accent.ink,
              onChange: (v) => _writeNoise(
                doc,
                speed: math.max(0.0, v),
                seed: seed,
                muted: noise?.muted ?? false,
                ensureAmount: !enabled,
              ),
              onType: (v) => _writeNoise(
                doc,
                speed: math.max(0.0, v),
                seed: seed,
                muted: noise?.muted ?? false,
                ensureAmount: !enabled,
              ),
              perPx: 0.02,
              step: 0.05,
            ),
          ),
          SizedBox(height: Shape.s(5)),
          // Seed: deterministic layout shuffle.
          _LabeledField(
            label: 'Seed',
            child: Row(
              children: [
                Expanded(
                  child: NumberField(
                    key: ValueKey('sig-seed:${widget.target.groupKey}'),
                    inline: true,
                    height: InspectorSkin.cell,
                    value: () => seed,
                    text: (v, room) => room.isInfinite
                        ? v.toStringAsFixed(2)
                        : v.toStringAsFixed(1),
                    style: TextStyles.value(Grey.g91),
                    accent: Accent.ink,
                    onChange: (v) => _writeNoise(
                      doc,
                      speed: speed,
                      seed: v,
                      muted: noise?.muted ?? false,
                      ensureAmount: !enabled,
                    ),
                    onType: (v) => _writeNoise(
                      doc,
                      speed: speed,
                      seed: v,
                      muted: noise?.muted ?? false,
                      ensureAmount: !enabled,
                    ),
                    perPx: 0.25,
                    step: 1.0,
                  ),
                ),
                SizedBox(width: Shape.s(4)),
                Pressable(
                  key: const ValueKey('signal-noise-reseed'),
                  tip: 'Pick a new random seed',
                  onTap: () {
                    _seedBump++;
                    final nextSeed =
                        ((DateTime.now().microsecondsSinceEpoch ^
                                (_seedBump * 7919)) %
                            997) +
                        0.25;
                    _writeNoise(
                      doc,
                      speed: speed,
                      seed: nextSeed,
                      muted: noise?.muted ?? false,
                      ensureAmount: !enabled,
                    );
                  },
                  builder: (_, hot) => Container(
                    height: InspectorSkin.cell,
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: hot ? Grey.g20 : Grey.g15,
                      borderRadius: Shape.round(4),
                      border: Border.all(color: Grey.g20),
                    ),
                    child: Text(
                      'Shuffle',
                      style: TextStyles.micro(hot ? Grey.g100 : Grey.g76),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOtherTab(
    InspectorValues doc, {
    required String raw,
    required List<SignalLine> lines,
  }) {
    final layers = doc.actions.layerChoices?.call() ?? const [];
    final layerNames = {for (final l in layers) l.id: l.name};
    final preview = doc.actions.onPreviewSignals;
    final activeProps = _effectiveProps(raw);
    final primaryProp = activeProps.isNotEmpty
        ? activeProps.first
        : widget.target.allProps.first;
    final presets = signalPresetsFor(
      min: widget.target.min,
      max: widget.target.max,
      current: doc.get(InspectorKey.value(primaryProp)),
      layers: layers,
    ).where((p) => p.id != 'wave-random').toList();

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 210),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          Shape.s(8),
          Shape.s(2),
          Shape.s(8),
          Shape.s(8),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final line in lines) ...[
              _ExistingSignalRow(
                line: line,
                layerNames: layerNames,
                onToggleMute: () => _commitSignals(
                  doc,
                  updateSignalLine(
                    raw,
                    line.index,
                    line.pipe!.copyWith(muted: !line.pipe!.muted),
                  ),
                ),
                onRemove: () => _commitSignals(
                  doc,
                  updateSignalLine(raw, line.index, null),
                ),
              ),
              SizedBox(height: Shape.s(3)),
            ],
            if (lines.isNotEmpty) ...[
              Container(
                height: 1,
                color: Grey.g20,
                margin: EdgeInsets.symmetric(vertical: Shape.s(4)),
              ),
            ],
            for (final preset in presets)
              MouseRegion(
                onEnter: preview == null
                    ? null
                    : (_) {
                        var cand = raw;
                        for (final p in activeProps) {
                          cand = appendSignalPipe(
                            cand,
                            SignalPipe(
                              prop: p,
                              muted: false,
                              op: preset.op,
                              lo: preset.lo,
                              hi: preset.hi,
                              source: preset.source,
                              args: preset.args,
                            ),
                          );
                        }
                        preview(cand);
                      },
                onExit: preview == null ? null : (_) => preview(null),
                child: Pressable(
                  key: ValueKey('signal-preset-${preset.id}'),
                  onTap: () {
                    var next = raw;
                    SignalPipe? remembered;
                    for (final p in activeProps) {
                      final pipe = SignalPipe(
                        prop: p,
                        muted: false,
                        op: preset.op,
                        lo: preset.lo,
                        hi: preset.hi,
                        source: preset.source,
                        args: preset.args,
                      );
                      remembered ??= pipe;
                      next = appendSignalPipe(next, pipe);
                    }
                    if (remembered != null) {
                      SignalPipeMemory.remember(preset.label, remembered);
                    }
                    _commitSignals(doc, next);
                  },
                  builder: (_, hot) => Container(
                    height: Shape.z(22),
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                    alignment: Alignment.centerLeft,
                    decoration: BoxDecoration(
                      color: hot ? Grey.g20 : null,
                      borderRadius: Shape.round(3),
                    ),
                    child: Text(
                      '+ ${preset.label}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(hot ? Grey.g100 : Grey.g76),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PopoverTab extends StatelessWidget {
  const _PopoverTab({
    super.key,
    required this.label,
    required this.hint,
    required this.selected,
    required this.onTap,
  });
  final String label, hint;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final activeBg = Grey.light ? Grey.g00 : Grey.g20;
    return Expanded(
      child: Pressable(
        onTap: onTap,
        builder: (_, hot) => Container(
          height: Shape.z(20),
          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? activeBg : (hot ? Grey.g15 : Grey.g10),
            borderRadius: Shape.round(4),
            border: Border.all(color: selected ? Grey.g26 : Grey.g20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style:
                    TextStyles.micro(
                      selected ? Accent.ink : (hot ? Grey.g95 : Grey.g63),
                    ).copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
              ),
              if (hint.isNotEmpty) ...[
                SizedBox(width: Shape.s(4)),
                Text(
                  hint,
                  style: TextStyles.micro(Grey.g56)
                      .copyWith(fontSize: TextStyles.px(9)),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _AxisToggleChip extends StatelessWidget {
  const _AxisToggleChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final activeBg = Accent.ink.withValues(alpha: Grey.light ? 0.16 : 0.22);
    return Pressable(
      onTap: onTap,
      builder: (_, hot) => Container(
        height: Shape.z(19),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? activeBg : (hot ? Grey.g15 : Grey.g10),
          borderRadius: Shape.round(4),
          border: Border.all(
            color: selected
                ? Accent.ink.withValues(alpha: 0.55)
                : (hot ? Grey.g38 : Grey.g20),
          ),
        ),
        child: Text(
          label,
          style: TextStyles.micro(
            selected ? Accent.ink : (hot ? Grey.g91 : Grey.g56),
          ).copyWith(fontWeight: selected ? FontWeight.w600 : FontWeight.w500),
        ),
      ),
    );
  }
}

class _LabeledField extends StatelessWidget {
  const _LabeledField({required this.label, required this.child});
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      SizedBox(
        width: Shape.z(62),
        child: Text(label, style: TextStyles.micro(Grey.g63)),
      ),
      Expanded(child: child),
    ],
  );
}

class _ExistingSignalRow extends StatelessWidget {
  const _ExistingSignalRow({
    required this.line,
    required this.layerNames,
    required this.onToggleMute,
    required this.onRemove,
  });

  final SignalLine line;
  final Map<int, String> layerNames;
  final VoidCallback onToggleMute;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final pipe = line.pipe!;
    return Container(
      height: Shape.z(22),
      padding: EdgeInsets.only(left: Shape.s(6), right: Shape.s(2)),
      decoration: BoxDecoration(
        color: Grey.g10,
        borderRadius: Shape.round(3),
        border: Border.all(color: Grey.g20),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${pipe.prop} ${pipe.op} ${pipe.shortSource(layerNames)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.micro(pipe.muted ? Grey.g44 : Grey.g91),
            ),
          ),
          Pressable(
            tip: pipe.muted ? 'Unmute' : 'Mute',
            onTap: onToggleMute,
            builder: (_, hot) => SizedBox(
              width: Shape.z(18),
              height: Shape.z(18),
              child: Center(
                child: Glyph(
                  pipe.muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                  size: Shape.z(9),
                  color: pipe.muted ? Grey.g44 : (hot ? Grey.g100 : Grey.g63),
                ),
              ),
            ),
          ),
          Pressable(
            tip: 'Remove',
            onTap: onRemove,
            builder: (_, hot) => SizedBox(
              width: Shape.z(18),
              height: Shape.z(18),
              child: Center(
                child: Glyph(
                  AppGlyphs.close,
                  size: Shape.z(8),
                  color: hot ? Grey.g100 : Grey.g56,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Permanent, collapsible inline Noise modulator embedded directly beneath its owning
/// Transform row or inside its owning ValuesCard whenever Noise is active on [target].
/// Stays mounted while scrubbing the timeline so Amount & Evolution keyframes follow
/// the standard Inspector muscle memory.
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

  String get _signalsKey => InspectorKey.value('signals');
  String get _foldFlag => 'noise.fold.${widget.target.groupKey}';

  Parameter _amountParam(String amtProp, String groupKey) {
    final range = modAmountRangeFor(
      groupKey,
      min: widget.target.min,
      max: widget.target.max,
      unit: widget.target.unit,
    );
    return Parameter(
      id: amtProp,
      label: 'Amount',
      look: ParameterLook.scrub,
      min: 0,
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

  void _writeNoise(
    InspectorValues doc, {
    required List<String> props,
    required String groupKey,
    required double speed,
    required double seed,
    bool muted = false,
    bool remove = false,
  }) {
    final raw = doc.strings[_signalsKey] ?? '';
    final next = upsertNoiseModPipes(
      rawSignals: raw,
      props: props,
      clearProps: widget.target.allProps,
      groupKey: groupKey,
      speed: speed,
      seed: seed,
      independentSeeds: widget.target.independentSeeds,
      muted: muted,
      remove: remove,
    );
    doc.actions.onPreviewSignals?.call(null);
    doc.str(_signalsKey, next);
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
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
        doc.watch(defaultAmtId),
        doc.watch(defaultPhaseId),
        doc.watch(InspectorKey.keyed(defaultAmtId)),
        doc.watch(InspectorKey.keyed(defaultPhaseId)),
      ]),
      builder: (context, _) {
        final raw = doc.strings[_signalsKey] ?? '';
        final pipes = _noisePipes(raw);
        if (pipes.isEmpty) return const SizedBox.shrink();

        final first = pipes.first;
        final amtProp = first.amtProp ?? modAmountProp(widget.target.groupKey);
        final phaseProp =
            first.phaseProp ?? modPhaseProp(widget.target.groupKey);
        final amtId = InspectorKey.value(amtProp);
        final phaseId = InspectorKey.value(phaseProp);
        final groupKey = amtProp.endsWith('_mod_amount')
            ? amtProp.substring(0, amtProp.length - 11)
            : widget.target.groupKey;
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
        final amtParam = _amountParam(amtProp, groupKey);
        final phaseParam = _phaseParam(phaseProp);
        final modeLabel = speed <= 1e-4 ? 'Scatter' : 'Wiggle';
        final headerTitle = widget.showTargetLabel
            ? '${widget.target.label} · Noise'
            : 'Noise';
        final bg = Grey.light ? Grey.g07 : Grey.g10;

        return Container(
          key: ValueKey('inline-noise:${widget.target.groupKey}'),
          margin: EdgeInsets.only(top: Shape.s(3), bottom: Shape.s(5)),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: Shape.round(5),
            border: Border.all(
              color: muted ? Grey.g20 : Accent.ink.withValues(alpha: 0.28),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Compact header: fold toggle + active dot + mode badge + Mute / Remove.
              Container(
                height: Shape.z(22),
                padding: EdgeInsets.only(left: Shape.s(6), right: Shape.s(4)),
                decoration: BoxDecoration(
                  color: Grey.light
                      ? Grey.g10.withValues(alpha: 0.6)
                      : Grey.g13,
                  borderRadius: BorderRadius.vertical(
                    top: const Radius.circular(4),
                    bottom: open ? Radius.zero : const Radius.circular(4),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Pressable(
                        key: ValueKey(
                          'inline-noise-fold:${widget.target.groupKey}',
                        ),
                        tip: open
                            ? 'Collapse Noise controls'
                            : 'Expand Noise controls',
                        onTap: () => doc.flag(_foldFlag, open),
                        builder: (_, hot) => Row(
                          children: [
                            Glyph(
                              open
                                  ? TimelineGlyphs.caretD
                                  : TimelineGlyphs.caretR,
                              size: Shape.z(7),
                              color: hot ? Grey.g95 : Grey.g56,
                            ),
                            SizedBox(width: Shape.s(4)),
                            Container(
                              width: Shape.z(5),
                              height: Shape.z(5),
                              decoration: BoxDecoration(
                                color: muted ? Grey.g44 : Accent.ink,
                                shape: BoxShape.circle,
                              ),
                            ),
                            SizedBox(width: Shape.s(5)),
                            Flexible(
                              child: Text(
                                headerTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style:
                                    TextStyles.micro(
                                      muted ? Grey.g56 : Grey.g91,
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
                              style: TextStyles.micro(
                                muted ? Grey.g44 : Accent.ink,
                              ).copyWith(fontSize: TextStyles.px(9)),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Pressable(
                      key: ValueKey(
                        'inline-noise-mute:${widget.target.groupKey}',
                      ),
                      tip: muted ? 'Unmute Noise' : 'Mute Noise',
                      onTap: () => _writeNoise(
                        doc,
                        props: activeProps,
                        groupKey: groupKey,
                        speed: speed,
                        seed: seed,
                        muted: !muted,
                      ),
                      builder: (_, hot) => SizedBox(
                        width: Shape.z(18),
                        height: Shape.z(18),
                        child: Center(
                          child: Glyph(
                            muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                            size: Shape.z(10),
                            color: muted
                                ? Grey.g44
                                : (hot ? Grey.g100 : Grey.g63),
                          ),
                        ),
                      ),
                    ),
                    Pressable(
                      key: ValueKey(
                        'inline-noise-remove:${widget.target.groupKey}',
                      ),
                      tip: 'Remove Noise',
                      onTap: () => _writeNoise(
                        doc,
                        props: activeProps,
                        groupKey: groupKey,
                        speed: speed,
                        seed: seed,
                        remove: true,
                      ),
                      builder: (_, hot) => SizedBox(
                        width: Shape.z(18),
                        height: Shape.z(18),
                        child: Center(
                          child: Glyph(
                            AppGlyphs.close,
                            size: Shape.z(8),
                            color: hot ? Grey.g100 : Grey.g56,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (open)
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    Shape.s(6),
                    Shape.s(5),
                    Shape.s(6),
                    Shape.s(6),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.target.axes.length > 1) ...[
                        Row(
                          children: [
                            for (
                              var i = 0;
                              i < widget.target.axes.length;
                              i++
                            ) ...[
                              if (i > 0) SizedBox(width: Shape.s(4)),
                              Expanded(
                                child: _AxisToggleChip(
                                  key: ValueKey(
                                    'inline-axis:${widget.target.groupKey}:${widget.target.axes[i].prop}',
                                  ),
                                  label: widget.target.axes[i].label,
                                  selected: activeSet.contains(
                                    widget.target.axes[i].prop,
                                  ),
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
                      // Keyframeable ±Amount and Evolution side-by-side for permanent timeline scrubbing.
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: EdgeInsets.only(
                                    left: Shape.s(2),
                                    bottom: Shape.s(2),
                                  ),
                                  child: Text(
                                    '± Amount',
                                    style: TextStyles.micro(Grey.g56)
                                        .copyWith(fontSize: TextStyles.px(9)),
                                  ),
                                ),
                                RowInfo(
                                  keys: doc.keys[amtId] ?? KeyframeState.off,
                                  child: InspectorNumberField(
                                    amtParam,
                                    key: ValueKey('inline-amt:$amtId'),
                                    id: amtId,
                                    caption: '',
                                    compact: true,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: EdgeInsets.only(
                                    left: Shape.s(2),
                                    bottom: Shape.s(2),
                                  ),
                                  child: Text(
                                    'Evolution',
                                    style: TextStyles.micro(Grey.g56)
                                        .copyWith(fontSize: TextStyles.px(9)),
                                  ),
                                ),
                                RowInfo(
                                  keys: doc.keys[phaseId] ?? KeyframeState.off,
                                  child: InspectorNumberField(
                                    phaseParam,
                                    key: ValueKey('inline-phase:$phaseId'),
                                    id: phaseId,
                                    caption: '',
                                    compact: true,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: Shape.s(4)),
                      // Speed (Hz) + Seed + Shuffle in one compact utility row.
                      Row(
                        children: [
                          Expanded(
                            flex: 5,
                            child: NumberField(
                              key: ValueKey(
                                'inline-speed:${widget.target.groupKey}',
                              ),
                              inline: true,
                              height: InspectorSkin.cell,
                              caption: 'Hz',
                              value: () => speed,
                              text: (v, room) => v.toStringAsFixed(2),
                              style: TextStyles.value(Grey.g95),
                              accent: Accent.ink,
                              onChange: (v) => _writeNoise(
                                doc,
                                props: activeProps,
                                groupKey: groupKey,
                                speed: math.max(0.0, v),
                                seed: seed,
                                muted: muted,
                              ),
                              onType: (v) => _writeNoise(
                                doc,
                                props: activeProps,
                                groupKey: groupKey,
                                speed: math.max(0.0, v),
                                seed: seed,
                                muted: muted,
                              ),
                              perPx: 0.02,
                              step: 0.05,
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Expanded(
                            flex: 4,
                            child: NumberField(
                              key: ValueKey(
                                'inline-seed:${widget.target.groupKey}',
                              ),
                              inline: true,
                              height: InspectorSkin.cell,
                              caption: 'Seed',
                              value: () => seed,
                              text: (v, room) => room.isInfinite
                                  ? v.toStringAsFixed(2)
                                  : v.toStringAsFixed(1),
                              style: TextStyles.value(Grey.g91),
                              accent: Accent.ink,
                              onChange: (v) => _writeNoise(
                                doc,
                                props: activeProps,
                                groupKey: groupKey,
                                speed: speed,
                                seed: v,
                                muted: muted,
                              ),
                              onType: (v) => _writeNoise(
                                doc,
                                props: activeProps,
                                groupKey: groupKey,
                                speed: speed,
                                seed: v,
                                muted: muted,
                              ),
                              perPx: 0.25,
                              step: 1.0,
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Pressable(
                            key: ValueKey(
                              'inline-reseed:${widget.target.groupKey}',
                            ),
                            tip: 'Pick a new random seed',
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
                            builder: (_, hot) => Container(
                              height: InspectorSkin.cell,
                              padding: EdgeInsets.symmetric(
                                horizontal: Shape.s(6),
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: hot ? Grey.g20 : Grey.g13,
                                borderRadius: Shape.round(4),
                                border: Border.all(
                                  color: hot ? Grey.g38 : Grey.g20,
                                ),
                              ),
                              child: Text(
                                'Shuffle',
                                style: TextStyles.micro(
                                  hot ? Grey.g100 : Grey.g76,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
