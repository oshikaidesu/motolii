// Inline signal port pill and floating tactile Signal Popover for ParameterTile.
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart' show MacroLayerChoice;
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter, ParameterLook;
import 'package:motolii/inspector/controls/signal_pipe_parser.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable, Segmented;
import 'package:motolii/widgets/path_morph_shapes.dart'
    show PathMorphBadge, PathMorphShape, SignalGlyphs, SignalScopeStrip;

/// Compact inline pill drawn inside a signal-driven ParameterTile (or quiet hover dot when unconnected).
class SignalPortPill extends StatefulWidget {
  const SignalPortPill({
    super.key,
    required this.pipe,
    required this.onTap,
    this.layerNames = const {},
    this.showWhenUnconnected = false,
  });

  final SignalPipeSpec? pipe;
  final VoidCallback onTap;
  final Map<int, String> layerNames;
  final bool showWhenUnconnected;

  @override
  State<SignalPortPill> createState() => _SignalPortPillState();
}

class _SignalPortPillState extends State<SignalPortPill> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.pipe;
    if (p == null) {
      if (!widget.showWhenUnconnected) return const SizedBox.shrink();
      return MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Pressable(
          tip: 'Connect Signal (Beat / Layer / Wave / Audio / Field)',
          onTap: widget.onTap,
          builder: (_, hot) => SizedBox.square(
            dimension: Shape.z(18),
            child: Center(
              child: PathMorphBadge(
                shape: PathMorphShape.bloatFlower,
                color: hot || _hover ? Accent.ink : Grey.g63,
                size: hot || _hover ? 9 : 6,
                active: hot || _hover,
                hollow: !(hot || _hover),
              ),
            ),
          ),
        ),
      );
    }

    final muted = p.muted;
    final caption = p.pillLabel(layerNames: widget.layerNames);
    return Pressable(
      tip: muted
          ? 'Signal muted ($caption) · Click to edit'
          : 'Signal: $caption · Click to edit',
      onTap: widget.onTap,
      builder: (_, hot) => AnimatedContainer(
        duration: Motion.effectsDur,
        curve: Motion.effectsCurve,
        height: Shape.z(17),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(5.5)),
        decoration: BoxDecoration(
          color: hot ? Grey.g26 : Grey.g13,
          borderRadius: Shape.round(8.5),
          border: Border.all(
            color: muted
                ? Grey.g38
                : (hot ? Accent.ink : WindowTokens.segmentEdge),
            width: 0.75,
            strokeAlign: BorderSide.strokeAlignInside,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PathMorphBadge(
              shape: p.badgeShape,
              color: muted ? Grey.g56 : Accent.ink,
              size: 8.5,
              active: !muted,
              hollow: muted,
            ),
            SizedBox(width: Shape.s(3.5)),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: Shape.z(88)),
              child: Text(
                caption,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.ellipsis,
                style:
                    TextStyles.micro(
                      muted ? Grey.g56 : (hot ? Grey.g100 : Grey.g91),
                    ).copyWith(
                      fontSize: TextStyles.px(9.5),
                      fontWeight: FontWeight.w500,
                      height: 1.0,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Floating tactile Signal instrument — prioritizes live curves and 1-stroke glyphs over text walls.
class SignalPopoverCard extends StatefulWidget {
  const SignalPopoverCard({
    super.key,
    required this.param,
    required this.initial,
    required this.onApply,
    required this.onRemove,
    required this.onClose,
    this.layers = const [],
    this.liveReadout,
    this.previewPressedSource,
  });

  final Parameter param;
  final SignalPipeSpec initial;
  final ValueChanged<SignalPipeSpec> onApply;
  final VoidCallback onRemove;
  final VoidCallback onClose;
  final List<MacroLayerChoice> layers;
  final String? liveReadout;
  final int? previewPressedSource;

  @override
  State<SignalPopoverCard> createState() => _SignalPopoverCardState();
}

class _SignalPopoverCardState extends State<SignalPopoverCard> {
  late SignalPipeSpec _spec;

  static const _sources = SignalSourceKind.values;
  static const _sourceNames = [
    'Beat',
    'Layer Motion',
    'Wave LFO',
    'Audio',
    'Field Bus',
  ];
  static const _sourceGlyphs = [
    SignalGlyphs.sourceBeat,
    SignalGlyphs.sourceSolved,
    SignalGlyphs.sourceWave,
    SignalGlyphs.sourceAudio,
    SignalGlyphs.sourceField,
  ];

  static const _beatShapes = [
    ('pulse', 'Pulse', SignalGlyphs.beatPulse),
    ('toggle', 'Toggle', SignalGlyphs.beatToggle),
    ('trigger', 'Trigger', SignalGlyphs.beatTrigger),
    ('step', 'Step', SignalGlyphs.beatStep),
    ('hash', 'Hash', SignalGlyphs.beatHash),
  ];
  static const _beatDivs = [
    ('1/16', '0.25'),
    ('1/8', '0.5'),
    ('1/4', '1'),
    ('1/2', '2'),
    ('1B', '4'),
  ];

  static const _solvedMetrics = [
    ('Speed', 'speed', '0', '10', SignalGlyphs.metricSpeed),
    ('Acceleration', 'accel', '-20', '20', SignalGlyphs.metricAccel),
    ('Impact', 'impact', '0', '10', SignalGlyphs.metricImpact),
    ('World X', 'world_x', '-6', '6', SignalGlyphs.metricWorldX),
    ('World Y', 'world_y', '-4', '4', SignalGlyphs.metricWorldY),
    ('Box Width', 'box_w', '0', '6', SignalGlyphs.metricBoxW),
  ];

  static const _waveShapes = [
    ('sin', 'Sine', SignalGlyphs.waveSin),
    ('tri', 'Triangle / Zigzag', SignalGlyphs.waveTri),
    ('saw', 'Sawtooth', SignalGlyphs.waveSaw),
    ('noise', 'Noise', SignalGlyphs.waveNoise),
  ];
  static const _waveFreqs = ['0.5', '1', '2', '4'];

  static const _audioBands = [
    ('level', 'Level', SignalGlyphs.audioLevel),
    ('bass', 'Bass', SignalGlyphs.audioBass),
    ('mid', 'Mid', SignalGlyphs.audioMid),
    ('high', 'High', SignalGlyphs.audioHigh),
    ('onset', 'Onset', SignalGlyphs.audioOnset),
  ];

  static const _fieldPresets = ['matte', 'mask', 'glow', 'depth'];
  static const _ops = [
    ('+', 'Add', SignalGlyphs.opAdd),
    ('*', 'Multiply', SignalGlyphs.opMul),
    ('=', 'Replace', SignalGlyphs.opSet),
  ];

  @override
  void initState() {
    super.initState();
    _spec = widget.initial;
  }

  void _commit(SignalPipeSpec next) {
    setState(() => _spec = next);
    widget.onApply(next);
  }

  void _switchSource(int idx) {
    final kind = _sources[idx.clamp(0, _sources.length - 1)];
    if (kind == _spec.source) return;
    final defaultLayer = widget.layers.isNotEmpty
        ? widget.layers.first.id.toString()
        : '1';
    final nextArgs = switch (kind) {
      SignalSourceKind.beat => ['pulse', '0.5'],
      SignalSourceKind.solved => [defaultLayer, 'speed', '0', '10'],
      SignalSourceKind.wave => ['sin', '1'],
      SignalSourceKind.audio => [defaultLayer, 'bass'],
      SignalSourceKind.field => ['matte'],
    };
    _commit(_spec.copyWith(source: kind, args: nextArgs));
  }

  String _arg(int i, String fallback) =>
      i < _spec.args.length && _spec.args[i].isNotEmpty
      ? _spec.args[i]
      : fallback;

  String get _scopeMode => switch (_spec.source) {
    SignalSourceKind.beat => 'beat',
    SignalSourceKind.solved => 'solved',
    SignalSourceKind.wave => 'wave',
    SignalSourceKind.audio => 'audio',
    SignalSourceKind.field => 'field',
  };

  String get _scopeVariant => switch (_spec.source) {
    SignalSourceKind.beat => _arg(0, 'pulse'),
    SignalSourceKind.wave => _arg(0, 'sin'),
    SignalSourceKind.audio => _arg(1, 'bass'),
    SignalSourceKind.solved => _arg(1, 'speed'),
    SignalSourceKind.field => _arg(0, 'matte'),
  };

  String? get _scopeReadout {
    if (widget.liveReadout != null) return widget.liveReadout;
    if (_spec.source == SignalSourceKind.beat) {
      final div = _arg(1, '0.5');
      return _beatDivs.where((d) => d.$2 == div).firstOrNull?.$1 ?? div;
    }
    if (_spec.source == SignalSourceKind.wave) return '${_arg(1, '1')}Hz';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final srcIdx = _sources.indexOf(_spec.source).clamp(0, _sources.length - 1);
    final isChoice =
        widget.param.look == ParameterLook.choice &&
        widget.param.options.length >= 2;
    return Container(
      width: Shape.z(264),
      padding: EdgeInsets.all(Shape.s(10)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.modalRadius),
        border: Border.all(
          color: WindowTokens.hairline,
          width: 0.75,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
        boxShadow: WindowTokens.lift,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: PathMorphBadge + target name + solid Live/Mute toggle + Unplug + vector Close
          Row(
            children: [
              PathMorphBadge(
                shape: _spec.badgeShape,
                color: _spec.muted ? Grey.g56 : Accent.ink,
                size: 11,
                active: !_spec.muted,
                hollow: _spec.muted,
              ),
              SizedBox(width: Shape.s(6)),
              Expanded(
                child: Text(
                  widget.param.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(Grey.g95),
                ),
              ),
              Pressable(
                tip: _spec.muted ? 'Resume signal' : 'Mute signal',
                tactile: true,
                onTap: () => _commit(_spec.copyWith(muted: !_spec.muted)),
                builder: (_, h) => AnimatedContainer(
                  duration: Motion.spatialFastDur,
                  curve: Motion.spatialCurve,
                  width: Shape.z(28),
                  height: Shape.z(18),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                  alignment: _spec.muted
                      ? Alignment.centerLeft
                      : Alignment.centerRight,
                  decoration: BoxDecoration(
                    color: _spec.muted
                        ? (h ? Grey.g26 : WindowTokens.well)
                        : Accent.fill,
                    borderRadius: Shape.round(9),
                    border: _spec.muted
                        ? Border.all(
                            color: Grey.g44,
                            width: 0.75,
                            strokeAlign: BorderSide.strokeAlignInside,
                          )
                        : null,
                  ),
                  child: PathMorphBadge(
                    shape: PathMorphShape.bloatFlower,
                    color: _spec.muted ? Grey.g63 : Accent.on,
                    size: 10,
                    active: !_spec.muted,
                    hollow: _spec.muted,
                  ),
                ),
              ),
              SizedBox(width: Shape.s(4)),
              Pressable(
                tip: 'Disconnect Signal',
                tactile: true,
                onTap: () {
                  widget.onRemove();
                  widget.onClose();
                },
                builder: (_, h) => Container(
                  width: Shape.z(22),
                  height: Shape.z(20),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: h
                        ? WindowTokens.alert.withValues(alpha: 0.14)
                        : null,
                    borderRadius: Shape.round(4),
                  ),
                  child: CustomPaint(
                    size: Size.square(Shape.z(14)),
                    painter: _ActionGlyphPainter(
                      SignalGlyphs.unplug,
                      h ? WindowTokens.alert : Grey.g63,
                    ),
                  ),
                ),
              ),
              SizedBox(width: Shape.s(2)),
              Pressable(
                tip: 'Close',
                onTap: widget.onClose,
                builder: (_, h) => Container(
                  width: Shape.z(20),
                  height: Shape.z(20),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: h ? Grey.g20 : null,
                    borderRadius: Shape.round(4),
                  ),
                  child: CustomPaint(
                    size: Size.square(Shape.z(11)),
                    painter: _ActionGlyphPainter(
                      SignalGlyphs.closeCross,
                      h ? Grey.g95 : Grey.g63,
                    ),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: Shape.s(7)),

          // Live miniature oscilloscope preview (OP-1 style geometric feedback)
          SignalScopeStrip(
            mode: _scopeMode,
            variant: _scopeVariant,
            muted: _spec.muted,
            discrete: _spec.isDiscrete,
            readout: _scopeReadout,
            playhead: _spec.source == SignalSourceKind.solved ? 0.66 : 0.58,
          ),
          SizedBox(height: Shape.s(7)),

          // Source selector: 5 iconic 1-stroke glyphs with neighbor-squeeze & corner morph
          Segmented(
            items: _sourceNames,
            glyphs: _sourceGlyphs,
            glyphOnly: true,
            index: srcIdx,
            compact: true,
            subtle: true,
            previewPressedIndex: widget.previewPressedSource,
            onChanged: _switchSource,
          ),
          SizedBox(height: Shape.s(7)),

          // Source-specific geometric controls (zero prose micro-headers)
          _buildSourceControls(isChoice),

          SizedBox(height: Shape.s(8)),
          Container(height: 1, color: Grey.g15),
          SizedBox(height: Shape.s(6)),

          // Footer: vector math ops + 2-handle output range span (or discrete shape sequence)
          Row(
            children: [
              if (_spec.isDiscrete)
                Expanded(
                  child: _DiscreteChainStrip(
                    tags: _spec.discreteTags,
                    activeIndex: 1,
                  ),
                )
              else ...[
                SizedBox(
                  width: Shape.z(78),
                  child: Segmented(
                    items: [for (final o in _ops) o.$2],
                    glyphs: [for (final o in _ops) o.$3],
                    glyphOnly: true,
                    index: _ops
                        .indexWhere((o) => o.$1 == _spec.op)
                        .clamp(0, _ops.length - 1),
                    compact: true,
                    subtle: true,
                    onChanged: (i) => _commit(_spec.copyWith(op: _ops[i].$1)),
                  ),
                ),
                SizedBox(width: Shape.s(8)),
                Expanded(
                  child: _MiniRangeReadout(
                    lo: _fmt(_spec.outLo),
                    hi: _fmt(_spec.outHi),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSourceControls(bool isChoice) {
    switch (_spec.source) {
      case SignalSourceKind.beat:
        final shape = _arg(0, 'pulse');
        final div = _arg(1, '0.5');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 5 beat envelope waveforms as pure clickable vector glyphs
            Segmented(
              items: [for (final s in _beatShapes) s.$2],
              glyphs: [for (final s in _beatShapes) s.$3],
              glyphOnly: true,
              index: _beatShapes
                  .indexWhere((s) => s.$1 == shape)
                  .clamp(0, _beatShapes.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [_beatShapes[i].$1, div])),
            ),
            SizedBox(height: Shape.s(6)),
            Row(
              children: [
                Expanded(
                  child: Segmented(
                    items: [for (final d in _beatDivs) d.$1],
                    index: _beatDivs
                        .indexWhere((d) => d.$2 == div)
                        .clamp(0, _beatDivs.length - 1),
                    compact: true,
                    subtle: true,
                    onChanged: (i) =>
                        _commit(_spec.copyWith(args: [shape, _beatDivs[i].$2])),
                  ),
                ),
                if (isChoice) ...[
                  SizedBox(width: Shape.s(5)),
                  Pressable(
                    tip: _spec.isDiscrete
                        ? 'Cycling options on beat'
                        : 'Cycle options on beat',
                    tactile: true,
                    onTap: () => _commit(
                      _spec.copyWith(
                        op: _spec.isDiscrete ? '=' : '@',
                        discreteTags: widget.param.options
                            .map((e) => e.toLowerCase().replaceAll(' ', '_'))
                            .toList(),
                      ),
                    ),
                    builder: (_, h) => AnimatedContainer(
                      duration: Motion.spatialFastDur,
                      curve: Motion.spatialCurve,
                      width: Shape.z(22),
                      height: Shape.z(20),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _spec.isDiscrete
                            ? (Grey.light ? Grey.g13 : Grey.g26)
                            : (h ? Grey.g20 : WindowTokens.well),
                        borderRadius: Shape.round(_spec.isDiscrete ? 7 : 5),
                        border: _spec.isDiscrete
                            ? Border.all(
                                color: Accent.ink,
                                width: 0.85,
                                strokeAlign: BorderSide.strokeAlignInside,
                              )
                            : null,
                      ),
                      child: CustomPaint(
                        size: Size.square(Shape.z(12)),
                        painter: _ActionGlyphPainter(
                          SignalGlyphs.cycleLoop,
                          _spec.isDiscrete
                              ? Accent.ink
                              : (h ? Grey.g95 : Grey.g63),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        );

      case SignalSourceKind.solved:
        final layerId = _arg(
          0,
          widget.layers.isNotEmpty ? '${widget.layers.first.id}' : '1',
        );
        final metric = _arg(1, 'speed');
        final inLo = _arg(2, '0');
        final inHi = _arg(3, '10');
        final loNum = double.tryParse(inLo) ?? 0.0;
        final hiNum = double.tryParse(inHi) ?? 10.0;
        final liveNum = widget.liveReadout != null
            ? double.tryParse(widget.liveReadout!.split(RegExp(r'\s+')).first)
            : null;
        final liveFrac = (liveNum != null && (hiNum - loNum).abs() > 1e-6)
            ? ((liveNum - loNum) / (hiNum - loNum)).clamp(0.05, 0.95)
            : 0.42;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.layers.isNotEmpty) ...[
              Wrap(
                spacing: Shape.s(4),
                runSpacing: Shape.s(4),
                children: [
                  for (final l in widget.layers.take(5))
                    _CalmLayerPill(
                      name: l.name,
                      selected: layerId == '${l.id}',
                      onTap: () => _commit(
                        _spec.copyWith(args: ['${l.id}', metric, inLo, inHi]),
                      ),
                    ),
                ],
              ),
              SizedBox(height: Shape.s(6)),
            ],
            // 6 motion metrics as a single connected 1-stroke icon bar
            Segmented(
              items: [for (final m in _solvedMetrics) m.$1],
              glyphs: [for (final m in _solvedMetrics) m.$5],
              glyphOnly: true,
              index: _solvedMetrics
                  .indexWhere((m) => m.$2 == metric)
                  .clamp(0, _solvedMetrics.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) {
                final m = _solvedMetrics[i];
                _commit(_spec.copyWith(args: [layerId, m.$2, m.$3, m.$4]));
              },
            ),
            SizedBox(height: Shape.s(6)),
            // Visual input range bar + icon-only reset button
            Row(
              children: [
                Expanded(
                  child: _TactileRangeBar(
                    loLabel: inLo,
                    hiLabel: inHi,
                    liveFrac: liveFrac,
                    muted: _spec.muted,
                  ),
                ),
                SizedBox(width: Shape.s(5)),
                Pressable(
                  tip: 'Reset input range',
                  tactile: true,
                  onTap: () {
                    final preset = _solvedMetrics
                        .where((m) => m.$2 == metric)
                        .firstOrNull;
                    if (preset != null) {
                      _commit(
                        _spec.copyWith(
                          args: [layerId, metric, preset.$3, preset.$4],
                        ),
                      );
                    }
                  },
                  builder: (_, h) => Container(
                    width: Shape.z(20),
                    height: Shape.z(20),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: h ? Grey.g20 : WindowTokens.well,
                      borderRadius: Shape.round(5),
                    ),
                    child: CustomPaint(
                      size: Size.square(Shape.z(12)),
                      painter: _ActionGlyphPainter(
                        SignalGlyphs.resetArc,
                        h ? Grey.g95 : Grey.g63,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

      case SignalSourceKind.wave:
        final shape = _arg(0, 'sin');
        final freq = _arg(1, '1');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Segmented(
              items: [for (final s in _waveShapes) s.$2],
              glyphs: [for (final s in _waveShapes) s.$3],
              glyphOnly: true,
              index: _waveShapes
                  .indexWhere((s) => s.$1 == shape)
                  .clamp(0, _waveShapes.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [_waveShapes[i].$1, freq])),
            ),
            SizedBox(height: Shape.s(6)),
            Segmented(
              items: [for (final f in _waveFreqs) '${f}Hz'],
              index: _waveFreqs.indexOf(freq).clamp(0, _waveFreqs.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [shape, _waveFreqs[i]])),
            ),
          ],
        );

      case SignalSourceKind.audio:
        final layerId = _arg(
          0,
          widget.layers.isNotEmpty ? '${widget.layers.first.id}' : '1',
        );
        final band = _arg(1, 'bass');
        return Segmented(
          items: [for (final b in _audioBands) b.$2],
          glyphs: [for (final b in _audioBands) b.$3],
          glyphOnly: true,
          index: _audioBands
              .indexWhere((b) => b.$1 == band)
              .clamp(0, _audioBands.length - 1),
          compact: true,
          subtle: true,
          onChanged: (i) =>
              _commit(_spec.copyWith(args: [layerId, _audioBands[i].$1])),
        );

      case SignalSourceKind.field:
        final name = _arg(0, 'matte');
        return Segmented(
          items: _fieldPresets,
          index: _fieldPresets.indexOf(name).clamp(0, _fieldPresets.length - 1),
          compact: true,
          subtle: true,
          onChanged: (i) => _commit(_spec.copyWith(args: [_fieldPresets[i]])),
        );
    }
  }

  String _fmt(double v) => v == v.roundToDouble()
      ? v.toInt().toString()
      : v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}

/// Visual sequence of miniature drawn shapes (`○ · ★ · ⬡ · ◇`) for discrete `@` cyclers.
class _DiscreteChainStrip extends StatelessWidget {
  const _DiscreteChainStrip({required this.tags, required this.activeIndex});

  final List<String> tags;
  final int activeIndex;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < tags.length && i < 6; i++) ...[
          if (i > 0)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: Shape.s(2.5)),
              child: Container(width: Shape.z(4), height: 1.0, color: Grey.g44),
            ),
          Container(
            width: Shape.z(20),
            height: Shape.z(20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: i == activeIndex
                  ? (Grey.light ? Grey.g13 : Grey.g20)
                  : WindowTokens.well,
              borderRadius: Shape.round(i == activeIndex ? 7 : 5),
              border: Border.all(
                color: i == activeIndex ? Accent.ink : WindowTokens.hairline,
                width: i == activeIndex ? 0.9 : 0.5,
                strokeAlign: BorderSide.strokeAlignInside,
              ),
            ),
            child: CustomPaint(
              size: Size.square(Shape.z(11)),
              painter: _DiscreteTagPainter(
                tags[i],
                i == activeIndex ? Accent.ink : Grey.g76,
                filled: i == activeIndex,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Visual horizontal input-range gauge showing min/max caps + live proportional marker.
class _TactileRangeBar extends StatelessWidget {
  const _TactileRangeBar({
    required this.loLabel,
    required this.hiLabel,
    required this.liveFrac,
    required this.muted,
  });

  final String loLabel;
  final String hiLabel;
  final double liveFrac;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: Shape.z(20),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: Grey.light ? Grey.g15 : WindowTokens.well,
        borderRadius: Shape.round(5),
      ),
      child: Row(
        children: [
          Text(loLabel, style: TextStyles.micro(Grey.g63)),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                final w = box.maxWidth;
                final pos = (w * liveFrac).clamp(4.0, (w - 4.0).clamp(4.0, w));
                return SizedBox(
                  height: Shape.z(12),
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        height: 2.0,
                        decoration: BoxDecoration(
                          color: Grey.g26,
                          borderRadius: Shape.round(1),
                        ),
                      ),
                      Container(
                        width: pos,
                        height: 2.0,
                        decoration: BoxDecoration(
                          color: muted ? Grey.g56 : Accent.ink,
                          borderRadius: Shape.round(1),
                        ),
                      ),
                      Positioned(
                        left: pos - Shape.z(4),
                        child: PathMorphBadge(
                          shape: PathMorphShape.scallopCookie,
                          color: muted ? Grey.g56 : Accent.ink,
                          size: 8,
                          active: !muted,
                          hollow: muted,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          SizedBox(width: Shape.s(6)),
          Text(hiLabel, style: TextStyles.micro(Grey.g63)),
        ],
      ),
    );
  }
}

/// Calm elevated layer-selector pill aligned with Segmented's surface language
/// (no stark white/black inversion, dot shown only on active target).
class _CalmLayerPill extends StatelessWidget {
  const _CalmLayerPill({
    required this.name,
    required this.selected,
    required this.onTap,
  });

  final String name;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      tactile: true,
      onTap: onTap,
      builder: (_, h) => AnimatedContainer(
        duration: Motion.effectsDur,
        curve: Motion.effectsCurve,
        height: Shape.z(20),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
        decoration: BoxDecoration(
          color: selected
              ? (Grey.light ? Grey.g13 : Grey.g26)
              : (h ? Grey.g20 : (Grey.light ? Grey.g15 : WindowTokens.well)),
          borderRadius: Shape.round(5),
          border: selected
              ? Border.all(
                  color: Grey.light ? WindowTokens.segmentEdge : Grey.g38,
                  width: 0.6,
                  strokeAlign: BorderSide.strokeAlignInside,
                )
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              Container(
                width: Shape.z(5),
                height: Shape.z(5),
                decoration: BoxDecoration(
                  color: Accent.ink,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: Shape.s(4.5)),
            ],
            Text(
              name,
              style: TextStyles.micro(selected ? Grey.g95 : Grey.g76).copyWith(
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact 2-handle output range span (`-45 [●━━━●] 45`) for popover footer.
class _MiniRangeReadout extends StatelessWidget {
  const _MiniRangeReadout({required this.lo, required this.hi});
  final String lo;
  final String hi;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: Shape.z(20),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: Grey.light ? Grey.g15 : WindowTokens.well,
        borderRadius: Shape.round(5),
      ),
      child: Row(
        children: [
          Text(lo, style: TextStyles.micro(Grey.g76)),
          SizedBox(width: Shape.s(5)),
          Expanded(
            child: SizedBox(
              height: Shape.z(10),
              child: LayoutBuilder(
                builder: (_, box) {
                  final w = box.maxWidth;
                  final x0 = w * 0.14;
                  final x1 = w * 0.86;
                  return Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        height: 2.0,
                        decoration: BoxDecoration(
                          color: Grey.g26,
                          borderRadius: Shape.round(1),
                        ),
                      ),
                      Positioned(
                        left: x0,
                        width: (x1 - x0).clamp(4.0, w),
                        child: Container(height: 2.0, color: Grey.g63),
                      ),
                      for (final x in [x0, x1])
                        Positioned(
                          left: x - 2.5,
                          child: Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Grey.g91,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
          SizedBox(width: Shape.s(5)),
          Text(hi, style: TextStyles.micro(Grey.g76)),
        ],
      ),
    );
  }
}

class _ActionGlyphPainter extends CustomPainter {
  const _ActionGlyphPainter(this.draw, this.color);
  final void Function(Canvas c, Size s, Color color) draw;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => draw(canvas, size, color);

  @override
  bool shouldRepaint(_ActionGlyphPainter o) =>
      o.draw != draw || o.color != color;
}

class _DiscreteTagPainter extends CustomPainter {
  const _DiscreteTagPainter(this.tag, this.color, {required this.filled});
  final String tag;
  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) =>
      SignalGlyphs.drawDiscreteTag(canvas, size, tag, color, filled: filled);

  @override
  bool shouldRepaint(_DiscreteTagPainter o) =>
      o.tag != tag || o.color != color || o.filled != filled;
}

/// Shows [SignalPopoverCard] in the nearest [Overlay] anchored near [anchorContext].
void showSignalPopover({
  required BuildContext anchorContext,
  required Parameter param,
  required SignalPipeSpec? current,
  required ValueChanged<SignalPipeSpec> onApply,
  required VoidCallback onRemove,
  List<MacroLayerChoice> layers = const [],
}) {
  final overlay = Overlay.maybeOf(anchorContext);
  final box = anchorContext.findRenderObject() as RenderBox?;
  if (overlay == null || box == null || !box.hasSize) return;

  final origin = box.localToGlobal(Offset.zero);
  final overlayBox = overlay.context.findRenderObject() as RenderBox?;
  final screen = overlayBox?.size ?? const Size(1280, 800);
  final popW = Shape.z(264);
  final left = (origin.dx - popW + box.size.width).clamp(
    8.0,
    screen.width - popW - 8.0,
  );
  final top = (origin.dy + box.size.height + 6.0).clamp(
    8.0,
    screen.height - 260.0,
  );

  final lo = param.min ?? 0.0;
  final hi = param.max ?? (lo + 1.0);
  final isChoice =
      param.look == ParameterLook.choice && param.options.length >= 2;
  final initial =
      current ??
      SignalPipeSpec(
        prop: param.id,
        op: isChoice ? '@' : '+',
        outLo: lo,
        outHi: hi,
        source: SignalSourceKind.beat,
        args: const ['pulse', '0.5'],
        discreteTags: isChoice
            ? param.options
                  .map((e) => e.toLowerCase().replaceAll(' ', '_'))
                  .toList()
            : const [],
      );
  if (current == null) onApply(initial);

  late OverlayEntry entry;
  void close() {
    if (entry.mounted) entry.remove();
  }

  entry = OverlayEntry(
    builder: (ctx) => Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: close,
          ),
        ),
        Positioned(
          left: left,
          top: top,
          child: Focus(
            autofocus: true,
            onKeyEvent: (_, e) {
              if (e is KeyDownEvent &&
                  e.logicalKey == LogicalKeyboardKey.escape) {
                close();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: SignalPopoverCard(
              param: param,
              initial: initial,
              layers: layers,
              onApply: onApply,
              onRemove: onRemove,
              onClose: close,
            ),
          ),
        ),
      ],
    ),
  );
  overlay.insert(entry);
}
