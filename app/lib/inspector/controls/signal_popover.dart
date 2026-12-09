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

/// Configuration describing what property (or grouped axes like Position X+Y) a [SignalPopover] edits.
class SignalPopoverTarget {
  const SignalPopoverTarget({
    required this.label,
    required this.props,
    required this.groupKey,
    this.unit = '',
    this.min,
    this.max,
    this.independentSeeds = false,
  });

  final String label;
  final List<String> props;
  final String groupKey;
  final String unit;
  final double? min;
  final double? max;
  final bool independentSeeds;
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

  String get _signalsKey => InspectorKey.value('signals');
  String get _amtProp => modAmountProp(widget.target.groupKey);
  String get _phaseProp => modPhaseProp(widget.target.groupKey);
  String get _amtId => InspectorKey.value(_amtProp);
  String get _phaseId => InspectorKey.value(_phaseProp);

  Parameter _amountParam() {
    final def = defaultModAmountFor(
      widget.target.groupKey,
      min: widget.target.min,
      max: widget.target.max,
    );
    return Parameter(
      id: _amtProp,
      label: 'Amount',
      look: ParameterLook.scrub,
      min: 0,
      max: math.max(def * 4, 100),
      def: 0,
      dec: widget.target.unit == 'px' || widget.target.unit == '%' ? 0 : 1,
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
    final set = widget.target.props.toSet();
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
    bool muted = false,
    bool ensureAmount = false,
    bool remove = false,
  }) {
    final raw = doc.strings[_signalsKey] ?? '';
    final next = upsertNoiseModPipes(
      rawSignals: raw,
      props: widget.target.props,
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
                _buildNoiseTab(doc, noise: noise, speed: speed, seed: seed)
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
    required SignalPipe? noise,
    required double speed,
    required double seed,
  }) {
    final amtParam = _amountParam();
    final phaseParam = _phaseParam();
    final enabled = noise != null;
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
          if (!enabled) ...[
            Pressable(
              key: const ValueKey('signal-noise-enable'),
              tip: 'Enable Noise (Scatter at Speed 0, Wiggle at Speed > 0)',
              onTap: () =>
                  _writeNoise(doc, speed: 0.0, seed: 1.25, ensureAmount: true),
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
    final primaryProp = widget.target.props.first;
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
                        for (final p in widget.target.props) {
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
                    for (final p in widget.target.props) {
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
