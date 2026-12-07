// Inline signal port pill and floating nodeless Signal Popover for ParameterTile.
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart' show MacroLayerChoice;
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show Parameter, ParameterLook;
import 'package:motolii/inspector/controls/signal_pipe_parser.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart'
    show Chip, ChipLook, Pressable, Segmented;
import 'package:motolii/widgets/path_morph_shapes.dart'
    show PathMorphBadge, PathMorphShape;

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
          tip: 'Connect Signal (Beat / Layer / Wave / Field)',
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
          color: hot ? Grey.g26 : (Grey.light ? Grey.g13 : Grey.g13),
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

/// Floating nodeless Signal editor card — works live via [showSignalPopover] and directly in Golden tests.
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
  static const _sourceLabels = ['Beat', 'Layer', 'Wave', 'Audio', 'Field'];
  static const _beatShapes = ['pulse', 'toggle', 'trigger', 'step', 'hash'];
  static const _beatDivs = [
    ('1/16', '0.25'),
    ('1/8', '0.5'),
    ('1/4', '1'),
    ('1/2', '2'),
    ('1 Bar', '4'),
  ];
  static const _solvedMetrics = [
    ('Speed', 'speed', '0', '10'),
    ('Accel', 'accel', '-20', '20'),
    ('Impact', 'impact', '0', '10'),
    ('World X', 'world_x', '-6', '6'),
    ('World Y', 'world_y', '-4', '4'),
    ('Box W', 'box_w', '0', '6'),
  ];
  static const _waveShapes = ['sin', 'tri', 'saw', 'noise'];
  static const _waveFreqs = ['0.5', '1', '2', '4'];
  static const _audioBands = ['level', 'bass', 'mid', 'high', 'onset'];
  static const _fieldPresets = ['matte', 'mask', 'glow', 'depth'];
  static const _ops = [('+', '+ Add'), ('*', '× Mul'), ('=', '= Set')];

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

  @override
  Widget build(BuildContext context) {
    final srcIdx = _sources.indexOf(_spec.source).clamp(0, _sources.length - 1);
    final isChoice =
        widget.param.look == ParameterLook.choice &&
        widget.param.options.length >= 2;
    return Container(
      width: Shape.z(272),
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
          // Header: PathMorphBadge + target name + quiet Live/Muted dot toggle + non-destructive Close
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
                  '${widget.param.label} · Signal',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(Grey.g95),
                ),
              ),
              Pressable(
                tip: _spec.muted ? 'Resume signal' : 'Mute signal',
                onTap: () => _commit(_spec.copyWith(muted: !_spec.muted)),
                builder: (_, h) => Container(
                  height: Shape.z(20),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                  decoration: BoxDecoration(
                    color: h ? Grey.g20 : WindowTokens.well,
                    borderRadius: Shape.round(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: Shape.z(5.5),
                        height: Shape.z(5.5),
                        decoration: BoxDecoration(
                          color: _spec.muted ? Grey.g56 : Accent.ink,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: Shape.s(4)),
                      Text(
                        _spec.muted ? 'Muted' : 'Live',
                        style: TextStyles.micro(
                          _spec.muted ? Grey.g63 : Grey.g91,
                        ).copyWith(fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(width: Shape.s(4)),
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
                  child: Text(
                    '×',
                    style: TextStyles.label(h ? Grey.g95 : Grey.g63),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: Shape.s(8)),

          // Source selector (Connected Segmented with neighbor-squeeze & corner morph)
          Segmented(
            items: _sourceLabels,
            index: srcIdx,
            compact: true,
            subtle: true,
            previewPressedIndex: widget.previewPressedSource,
            onChanged: _switchSource,
          ),
          SizedBox(height: Shape.s(8)),

          // Source-specific dense controls
          _buildSourceControls(isChoice),

          SizedBox(height: Shape.s(8)),
          Container(height: 1, color: Grey.g15),
          SizedBox(height: Shape.s(7)),

          // Footer: Combine mode / Cycle preview + dedicated non-accidental Disconnect button
          Row(
            children: [
              if (_spec.isDiscrete)
                Expanded(
                  child: Text(
                    _spec.discreteTags.join(' → '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(Grey.g76),
                  ),
                )
              else ...[
                SizedBox(
                  width: Shape.z(118),
                  child: Segmented(
                    items: [for (final o in _ops) o.$2],
                    index: _ops
                        .indexWhere((o) => o.$1 == _spec.op)
                        .clamp(0, _ops.length - 1),
                    compact: true,
                    subtle: true,
                    onChanged: (i) => _commit(_spec.copyWith(op: _ops[i].$1)),
                  ),
                ),
                SizedBox(width: Shape.s(6)),
                Expanded(
                  child: Text(
                    '${_fmt(_spec.outLo)} → ${_fmt(_spec.outHi)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(Grey.g76),
                  ),
                ),
              ],
              SizedBox(width: Shape.s(4)),
              Pressable(
                tip: 'Disconnect Signal',
                onTap: () {
                  widget.onRemove();
                  widget.onClose();
                },
                builder: (_, h) => Container(
                  height: Shape.z(20),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: h
                        ? WindowTokens.alert.withValues(alpha: 0.14)
                        : null,
                    borderRadius: Shape.round(4),
                  ),
                  child: Text(
                    'Remove',
                    style: TextStyles.micro(h ? WindowTokens.alert : Grey.g63)
                        .copyWith(fontWeight: FontWeight.w500),
                  ),
                ),
              ),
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
            _rowLabel('Shape'),
            Segmented(
              items: [
                for (final s in _beatShapes)
                  '${s[0].toUpperCase()}${s.substring(1)}',
              ],
              index: _beatShapes
                  .indexOf(shape)
                  .clamp(0, _beatShapes.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [_beatShapes[i], div])),
            ),
            SizedBox(height: Shape.s(6)),
            _rowLabel('Rate'),
            Segmented(
              items: [for (final d in _beatDivs) d.$1],
              index: _beatDivs
                  .indexWhere((d) => d.$2 == div)
                  .clamp(0, _beatDivs.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [shape, _beatDivs[i].$2])),
            ),
            if (isChoice) ...[
              SizedBox(height: Shape.s(6)),
              Row(
                children: [
                  Text('Cycle Options', style: TextStyles.micro(Grey.g63)),
                  const Spacer(),
                  Chip(
                    label: _spec.isDiscrete ? '↻ Cycling' : 'Cycle List',
                    on: _spec.isDiscrete,
                    look: ChipLook.tool,
                    onTap: () => _commit(
                      _spec.copyWith(
                        op: _spec.isDiscrete ? '=' : '@',
                        discreteTags: widget.param.options
                            .map((e) => e.toLowerCase().replaceAll(' ', '_'))
                            .toList(),
                      ),
                    ),
                  ),
                ],
              ),
            ],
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
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.layers.isNotEmpty) ...[
              _rowLabel('Target Layer'),
              Wrap(
                spacing: Shape.s(4),
                runSpacing: Shape.s(4),
                children: [
                  for (final l in widget.layers.take(5))
                    Chip(
                      label: l.name,
                      on: layerId == '${l.id}',
                      look: ChipLook.tool,
                      onTap: () => _commit(
                        _spec.copyWith(args: ['${l.id}', metric, inLo, inHi]),
                      ),
                    ),
                ],
              ),
              SizedBox(height: Shape.s(6)),
            ],
            Row(
              children: [
                Text('Motion Metric', style: TextStyles.micro(Grey.g63)),
                const Spacer(),
                if (widget.liveReadout != null)
                  Text(
                    widget.liveReadout!,
                    style: TextStyles.micro(Accent.ink)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
              ],
            ),
            SizedBox(height: Shape.s(4)),
            Wrap(
              spacing: Shape.s(4),
              runSpacing: Shape.s(4),
              children: [
                for (final m in _solvedMetrics)
                  Chip(
                    label: m.$1,
                    on: metric == m.$2,
                    look: ChipLook.tool,
                    onTap: () => _commit(
                      _spec.copyWith(args: [layerId, m.$2, m.$3, m.$4]),
                    ),
                  ),
              ],
            ),
            SizedBox(height: Shape.s(6)),
            Row(
              children: [
                Text('Input $inLo .. $inHi', style: TextStyles.micro(Grey.g63)),
                const Spacer(),
                Chip(
                  label: 'Reset Range',
                  look: ChipLook.tool,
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
            _rowLabel('Waveform'),
            Segmented(
              items: [
                for (final s in _waveShapes)
                  '${s[0].toUpperCase()}${s.substring(1)}',
              ],
              index: _waveShapes
                  .indexOf(shape)
                  .clamp(0, _waveShapes.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [_waveShapes[i], freq])),
            ),
            SizedBox(height: Shape.s(6)),
            _rowLabel('Frequency'),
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
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _rowLabel('Audio Band'),
            Segmented(
              items: [
                for (final b in _audioBands)
                  '${b[0].toUpperCase()}${b.substring(1)}',
              ],
              index: _audioBands.indexOf(band).clamp(0, _audioBands.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [layerId, _audioBands[i]])),
            ),
          ],
        );

      case SignalSourceKind.field:
        final name = _arg(0, 'matte');
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _rowLabel('Field Bus'),
            Segmented(
              items: _fieldPresets,
              index: _fieldPresets
                  .indexOf(name)
                  .clamp(0, _fieldPresets.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) =>
                  _commit(_spec.copyWith(args: [_fieldPresets[i]])),
            ),
          ],
        );
    }
  }

  Widget _rowLabel(String text) => Padding(
    padding: EdgeInsets.only(bottom: Shape.s(4)),
    child: Text(text, style: TextStyles.micro(Grey.g63)),
  );

  String _fmt(double v) => v == v.roundToDouble()
      ? v.toInt().toString()
      : v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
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
  final popW = Shape.z(272);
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
