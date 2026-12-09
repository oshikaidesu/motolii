// Compact signal modulator popover shared by individual number fields and grouped Transform rows (Position / Scale / Rotation).
// Unifies Scatter (Speed = 0) and Wiggle/Evolution (Speed > 0 or keyframed Evolution) with keyframeable Amount and Evolution fields.
import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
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
import 'package:motolii/skin/window_tokens.dart' show WindowTokens;
import 'package:motolii/widgets/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/context_menu.dart' show PressOutside;
import 'package:motolii/widgets/controls.dart'
    show Chip, ChipLook, IconPress, Pressable, Segmented;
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
  return clean.endsWith(' Amount')
      ? clean.substring(0, clean.length - 7)
      : prop;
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
/// Uses [PressOutside] + measured [CustomSingleChildLayout] positioning + lifecycle auto-close.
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
    final tapGroup = Object();
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => InspectorScope(
        doc: scope.doc,
        tick: scope.tick,
        child: _SignalPopoverShell(
          anchor: globalAnchor,
          width: Shape.z(252),
          tapGroup: tapGroup,
          onClose: () {
            scope.doc.actions.onPreviewSignals?.call(null);
            close();
          },
          child: SignalPopoverCard(target: target, onClose: close),
        ),
      ),
    );
    _open = entry;
    overlay.insert(entry);
  }
}

class _SignalPopoverShell extends StatefulWidget {
  const _SignalPopoverShell({
    required this.anchor,
    required this.width,
    required this.tapGroup,
    required this.onClose,
    required this.child,
  });

  final Offset anchor;
  final double width;
  final Object tapGroup;
  final VoidCallback onClose;
  final Widget child;

  @override
  State<_SignalPopoverShell> createState() => _SignalPopoverShellState();
}

class _SignalPopoverShellState extends State<_SignalPopoverShell>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) widget.onClose();
  }

  @override
  Widget build(BuildContext context) => CustomSingleChildLayout(
    delegate: _AnchorPopoverDelegate(
      anchor: widget.anchor,
      width: widget.width,
    ),
    child: PressOutside(
      group: widget.tapGroup,
      shut: widget.onClose,
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, e) {
          if (e.logicalKey == LogicalKeyboardKey.escape) {
            widget.onClose();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: widget.child,
      ),
    ),
  );
}

class _AnchorPopoverDelegate extends SingleChildLayoutDelegate {
  const _AnchorPopoverDelegate({required this.anchor, required this.width});
  final Offset anchor;
  final double width;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: width,
        maxWidth: math.min(width, math.max(80.0, constraints.maxWidth - 16.0)),
        maxHeight: math.max(120.0, constraints.maxHeight - 16.0),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final left = (anchor.dx - childSize.width * 0.2)
        .clamp(8.0, math.max(8.0, size.width - childSize.width - 8.0))
        .toDouble();
    final fitsBelow = anchor.dy + childSize.height + 12 <= size.height;
    final top = fitsBelow
        ? anchor.dy + 4.0
        : (anchor.dy - childSize.height - 8.0)
              .clamp(8.0, math.max(8.0, size.height - childSize.height - 8.0))
              .toDouble();
    return Offset(left, top);
  }

  @override
  bool shouldRelayout(_AnchorPopoverDelegate old) =>
      old.anchor != anchor || old.width != width;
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
  double? _draftSpeed;
  double? _draftSeed;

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

  String _candidateNoise(
    InspectorValues doc, {
    required double speed,
    required double seed,
    List<String>? propsOverride,
    bool muted = false,
    bool remove = false,
  }) {
    final raw = doc.strings[_signalsKey] ?? '';
    final activeProps = propsOverride ?? _effectiveProps(raw);
    return upsertNoiseModPipes(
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
    final next = _candidateNoise(
      doc,
      speed: speed,
      seed: seed,
      propsOverride: propsOverride,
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
                      IconPress(
                        (ink) => Glyph(
                          muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
                          size: Shape.z(10),
                          color: muted ? Grey.g44 : ink,
                        ),
                        key: const ValueKey('signal-popover-mute'),
                        tip: muted ? 'Unmute Noise' : 'Mute Noise',
                        size: Shape.z(20),
                        onTap: () => _writeNoise(
                          doc,
                          speed: speed,
                          seed: seed,
                          muted: !muted,
                        ),
                      ),
                      IconPress(
                        (ink) => Glyph(
                          AppGlyphs.close,
                          size: Shape.z(9),
                          color: ink,
                        ),
                        key: const ValueKey('signal-popover-remove'),
                        tip: 'Remove Noise',
                        size: Shape.z(20),
                        onTap: () => _writeNoise(
                          doc,
                          speed: speed,
                          seed: seed,
                          remove: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              // Mode tabs: standard Segmented control (Noise vs Signals).
              Padding(
                padding: EdgeInsets.fromLTRB(
                  Shape.s(8),
                  Shape.s(6),
                  Shape.s(8),
                  Shape.s(4),
                ),
                child: Segmented(
                  items: [
                    speed > 0 ? 'Noise · Wiggle' : 'Noise · Scatter',
                    allLines.length >
                            (noise == null ? 0 : widget.target.props.length)
                        ? 'Signals (${allLines.length})'
                        : 'Signals',
                  ],
                  itemKeys: const [
                    ValueKey('signal-tab-noise'),
                    ValueKey('signal-tab-other'),
                  ],
                  index: _tab,
                  compact: true,
                  subtle: true,
                  onChanged: (i) => setState(() => _tab = i),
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
                      child: Chip(
                        key: ValueKey(
                          'signal-axis-${widget.target.axes[i].prop}',
                        ),
                        label: widget.target.axes[i].label,
                        on: activeSet.contains(widget.target.axes[i].prop),
                        look: ChipLook.tool,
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
            Chip(
              key: const ValueKey('signal-noise-enable'),
              label: '+ Enable Noise (Scatter / Wiggle)',
              look: ChipLook.action,
              onTap: () {
                _writeNoise(doc, speed: 0.0, seed: 1.25, ensureAmount: true);
                widget.onClose?.call();
              },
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
          // Scrub previews via onPreviewSignals and commits once on drop (zero mid-drag rebuilds).
          _LabeledField(
            label: 'Speed',
            child: NumberField(
              key: ValueKey('sig-speed:${widget.target.groupKey}'),
              inline: true,
              height: InspectorSkin.cell,
              caption: (_draftSpeed ?? speed) <= 1e-4 ? 'Scatter' : 'Wiggle',
              value: () => _draftSpeed ?? speed,
              text: (v, room) => room.isInfinite
                  ? v.toStringAsFixed(2)
                  : '${v.toStringAsFixed(2)} Hz',
              style: TextStyles.value(Grey.g95),
              accent: Accent.ink,
              onGrab: () => _draftSpeed = speed,
              onChange: (v) {
                final clamped = math.max(0.0, v);
                _draftSpeed = clamped;
                final cand = _candidateNoise(
                  doc,
                  speed: clamped,
                  seed: _draftSeed ?? seed,
                  muted: noise?.muted ?? false,
                );
                doc.actions.onPreviewSignals?.call(cand);
              },
              onDrop: () {
                final v = _draftSpeed;
                _draftSpeed = null;
                if (v != null) {
                  _writeNoise(
                    doc,
                    speed: v,
                    seed: seed,
                    muted: noise?.muted ?? false,
                    ensureAmount: !enabled,
                  );
                }
              },
              onType: (v) {
                _draftSpeed = null;
                _writeNoise(
                  doc,
                  speed: math.max(0.0, v),
                  seed: seed,
                  muted: noise?.muted ?? false,
                  ensureAmount: !enabled,
                );
              },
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
                        speed: _draftSpeed ?? speed,
                        seed: v,
                        muted: noise?.muted ?? false,
                      );
                      doc.actions.onPreviewSignals?.call(cand);
                    },
                    onDrop: () {
                      final v = _draftSeed;
                      _draftSeed = null;
                      if (v != null) {
                        _writeNoise(
                          doc,
                          speed: speed,
                          seed: v,
                          muted: noise?.muted ?? false,
                          ensureAmount: !enabled,
                        );
                      }
                    },
                    onType: (v) {
                      _draftSeed = null;
                      _writeNoise(
                        doc,
                        speed: speed,
                        seed: v,
                        muted: noise?.muted ?? false,
                        ensureAmount: !enabled,
                      );
                    },
                    perPx: 0.25,
                    step: 1.0,
                  ),
                ),
                SizedBox(width: Shape.s(4)),
                Chip(
                  key: const ValueKey('signal-noise-reseed'),
                  label: 'Shuffle',
                  look: ChipLook.tool,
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
          IconPress(
            (ink) => Glyph(
              pipe.muted ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
              size: Shape.z(9),
              color: pipe.muted ? Grey.g44 : ink,
            ),
            tip: pipe.muted ? 'Unmute' : 'Mute',
            size: Shape.z(18),
            onTap: onToggleMute,
          ),
          IconPress(
            (ink) => Glyph(AppGlyphs.close, size: Shape.z(8), color: ink),
            tip: 'Remove',
            size: Shape.z(18),
            onTap: onRemove,
          ),
        ],
      ),
    );
  }
}

/// Collapsible 1-property inline Noise modulator built on [NakedDisclosure] with a flat hairline rule.
/// Stays mounted while scrubbing the timeline so Amount & Evolution keyframes follow standard Inspector UX.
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
        final modeLabel = (_draftSpeed ?? speed) <= 1e-4 ? 'Scatter' : 'Wiggle';
        final headerTitle = widget.showTargetLabel
            ? widget.target.label
            : 'Noise';

        // Flat hairline row + standard NakedDisclosure (matches Section / InspectorFold, zero box-in-box).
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
                height: Shape.z(24),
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
                        color: muted ? Grey.g44 : WindowTokens.accent,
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
                Shape.s(4),
                Shape.s(2),
                Shape.s(2),
                Shape.s(6),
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
                              look: ChipLook.tool,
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
                  // Keyframeable ±Amount and Evolution side-by-side.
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
                  // Speed (Hz) + Seed + Shuffle; scrubs preview live and commit once on drop.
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
                        look: ChipLook.tool,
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
