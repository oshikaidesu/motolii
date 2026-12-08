// On-skin signal pill, whisper-thin bidirectional link strip (single entry point, zero Macro form),
// and single-object WireInspector cards (sole owners of morphing & wire parameters).
import 'dart:math' as math;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/signal_pipe_parser.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable, Segmented;
import 'package:motolii/widgets/path_morph_shapes.dart'
    show
        MorphedShapeBadge,
        PathMorphBadge,
        PathMorphShape,
        SignalGlyphs,
        SignalScopeStrip;

/// Compact pill drawn inside a wired ParameterTile — the single obvious entry point
/// to mute, inspect, or disconnect that wire (zero hidden border gestures).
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
          tip: 'Drag to wire from any source',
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
          ? 'Wire muted ($caption) · Click to inspect or resume'
          : 'Wired: $caption · Click to inspect, mute, or disconnect',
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

/// One bidirectional link entry shown inside [WireLinksStrip].
class WireLinkEntry {
  const WireLinkEntry({
    required this.label,
    required this.shape,
    this.amountLabel,
    this.muted = false,
    this.onJump,
    this.onToggleMute,
    this.onUnplug,
  });

  final String label;
  final PathMorphShape shape;
  final String? amountLabel;
  final bool muted;
  final VoidCallback? onJump;
  final VoidCallback? onToggleMute;
  final VoidCallback? onUnplug;
}

/// Whisper-thin bidirectional link jump strip (zero Macro tabs, zero source forms).
/// Clicking any parameter's wire pill opens this strip to mute, inspect (`↗`), or disconnect (`×`).
class WireLinksStrip extends StatelessWidget {
  const WireLinksStrip({super.key, required this.links});

  final List<WireLinkEntry> links;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: Shape.z(236),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(6),
        vertical: Shape.s(5),
      ),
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
          for (var i = 0; i < links.length; i++) ...[
            if (i > 0)
              Padding(
                padding: EdgeInsets.symmetric(vertical: Shape.s(3)),
                child: Container(height: 1, color: Grey.g15),
              ),
            _WireLinkRow(links[i]),
          ],
        ],
      ),
    );
  }
}

class _WireLinkRow extends StatelessWidget {
  const _WireLinkRow(this.entry);
  final WireLinkEntry entry;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // Explicit mini toggle matching the Wire Inspector header so Mute is obvious.
        Pressable(
          tip: entry.muted ? 'Resume wire' : 'Mute wire',
          tactile: true,
          onTap: entry.onToggleMute,
          builder: (_, h) => AnimatedContainer(
            duration: Motion.spatialFastDur,
            curve: Motion.spatialCurve,
            width: Shape.z(22),
            height: Shape.z(14),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(2)),
            alignment: entry.muted
                ? Alignment.centerLeft
                : Alignment.centerRight,
            decoration: BoxDecoration(
              color: entry.muted
                  ? (h ? Grey.g26 : WindowTokens.well)
                  : Accent.fill,
              borderRadius: Shape.round(7),
              border: entry.muted
                  ? Border.all(
                      color: Grey.g44,
                      width: 0.75,
                      strokeAlign: BorderSide.strokeAlignInside,
                    )
                  : null,
            ),
            child: PathMorphBadge(
              shape: entry.shape,
              color: entry.muted ? Grey.g63 : Accent.on,
              size: 8.0,
              active: !entry.muted,
              hollow: entry.muted,
            ),
          ),
        ),
        SizedBox(width: Shape.s(5)),
        Expanded(
          child: Pressable(
            tip: 'Inspect wire / jump to source',
            onTap: entry.onJump,
            builder: (_, h) => Container(
              height: Shape.z(20),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: h ? Grey.g20 : null,
                borderRadius: Shape.round(4),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      entry.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(entry.muted ? Grey.g56 : Grey.g91)
                          .copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                  if (entry.amountLabel != null) ...[
                    SizedBox(width: Shape.s(4)),
                    Text(
                      entry.amountLabel!,
                      style: TextStyles.micro(
                        entry.muted ? Grey.g56 : Accent.ink,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                  SizedBox(width: Shape.s(5)),
                  CustomPaint(
                    size: Size.square(Shape.z(10)),
                    painter: _ActionGlyphPainter(
                      _drawJumpArrow,
                      h ? Accent.ink : Grey.g63,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SizedBox(width: Shape.s(2)),
        Pressable(
          tip: 'Remove wire',
          tactile: true,
          onTap: entry.onUnplug,
          builder: (_, h) => Container(
            width: Shape.z(20),
            height: Shape.z(20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: h ? WindowTokens.alert.withValues(alpha: 0.14) : null,
              borderRadius: Shape.round(4),
            ),
            child: CustomPaint(
              size: Size.square(Shape.z(11.5)),
              painter: _ActionGlyphPainter(
                _drawTrashBin,
                h ? WindowTokens.alert : Grey.g63,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Single-object Inspector card for ONE selected Property Wire (`Ball -> Rotation`).
/// Uses clear labels & units for abstract metrics (no mystery-meat cryptography).
class PropertyWireCard extends StatefulWidget {
  const PropertyWireCard({
    super.key,
    required this.sourceName,
    required this.targetName,
    required this.initial,
    required this.onApply,
    required this.onUnplug,
    this.liveReadout,
    this.inUnit = 'u/s',
    this.outUnit = '°',
  });

  final String sourceName;
  final String targetName;
  final SignalPipeSpec initial;
  final ValueChanged<SignalPipeSpec> onApply;
  final VoidCallback onUnplug;
  final String? liveReadout;
  final String inUnit;
  final String outUnit;

  @override
  State<PropertyWireCard> createState() => _PropertyWireCardState();
}

class _PropertyWireCardState extends State<PropertyWireCard> {
  late SignalPipeSpec _spec;

  static const _solvedMetrics = [
    ('Speed', 'speed', '0', '10'),
    ('Accel', 'accel', '-20', '20'),
    ('Impact', 'impact', '0', '10'),
    ('X', 'world_x', '-6', '6'),
    ('Y', 'world_y', '-4', '4'),
    ('Size', 'box_w', '0', '6'),
  ];

  static const _ops = [
    ('+', 'Add (Base + Depth)', SignalGlyphs.opAdd),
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

  String _arg(int i, String fallback) =>
      i < _spec.args.length && _spec.args[i].isNotEmpty
      ? _spec.args[i]
      : fallback;

  @override
  Widget build(BuildContext context) {
    final isSolved = _spec.source == SignalSourceKind.solved;
    final metric = isSolved ? _arg(1, 'speed') : '';
    final inLo = isSolved ? _arg(2, '0') : '0';
    final inHi = isSolved ? _arg(3, '12') : '1';
    final loNum = double.tryParse(inLo) ?? 0.0;
    final hiNum = double.tryParse(inHi) ?? 12.0;
    final liveNum = widget.liveReadout != null
        ? double.tryParse(widget.liveReadout!.split(RegExp(r'\s+')).first)
        : null;
    final liveFrac = (liveNum != null && (hiNum - loNum).abs() > 1e-6)
        ? ((liveNum - loNum) / (hiNum - loNum)).clamp(0.05, 0.95)
        : 0.42;

    return Container(
      padding: EdgeInsets.all(Shape.s(10)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(
          color: WindowTokens.hairline,
          width: 0.75,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _WireCardHeader(
            shape: _spec.badgeShape,
            from: widget.sourceName,
            to: widget.targetName,
            muted: _spec.muted,
            onToggleMute: () => _commit(_spec.copyWith(muted: !_spec.muted)),
            onUnplug: widget.onUnplug,
          ),
          SizedBox(height: Shape.s(7)),
          SignalScopeStrip(
            mode: isSolved ? 'solved' : 'beat',
            variant: isSolved ? metric : _arg(0, 'pulse'),
            muted: _spec.muted,
            readout: widget.liveReadout,
            playhead: 0.66,
          ),
          if (isSolved) ...[
            SizedBox(height: Shape.s(7)),
            // Clear 1-word metric selector — zero mystery-meat cryptography.
            Segmented(
              items: [for (final m in _solvedMetrics) m.$1],
              index: _solvedMetrics
                  .indexWhere((m) => m.$2 == metric)
                  .clamp(0, _solvedMetrics.length - 1),
              compact: true,
              subtle: true,
              onChanged: (i) {
                final m = _solvedMetrics[i];
                _commit(_spec.copyWith(args: [_arg(0, '2'), m.$2, m.$3, m.$4]));
              },
            ),
            SizedBox(height: Shape.s(6)),
            _LiveInputMeterBar(
              loLabel: inLo,
              hiLabel: '$inHi ${widget.inUnit}',
              liveFrac: liveFrac,
              muted: _spec.muted,
            ),
          ],
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              SizedBox(
                width: Shape.z(74),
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
              SizedBox(width: Shape.s(6)),
              Expanded(
                child: _OutputRangeSpan(
                  lo: '${_fmt(_spec.outLo)}${widget.outUnit}',
                  hi: '${_fmt(_spec.outHi)}${widget.outUnit}',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _fmt(double v) => v == v.roundToDouble()
      ? v.toInt().toString()
      : v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}

/// Single-object Inspector card for ONE selected Object-to-Object Morph Wire (`Title A -> Logo B`).
/// Sole owner of morphing controls: pull the morphed shape directly on the flight stage
/// (up/down = Arc height, left/right = Swap timing) — zero cryptic icon sliders.
class ObjectMorphWireCard extends StatefulWidget {
  const ObjectMorphWireCard({
    super.key,
    required this.fromLabel,
    required this.toLabel,
    this.initialMode = 0,
    this.initialArc = 0.48,
    this.initialSwap = 0.52,
    this.muted = false,
    this.onUnplug,
  });

  final String fromLabel;
  final String toLabel;
  final int initialMode;
  final double initialArc;
  final double initialSwap;
  final bool muted;
  final VoidCallback? onUnplug;

  @override
  State<ObjectMorphWireCard> createState() => _ObjectMorphWireCardState();
}

class _ObjectMorphWireCardState extends State<ObjectMorphWireCard> {
  late int _mode;
  late double _arc;
  late double _swap;
  late bool _muted;

  static const _modes = [
    ('Morph', SignalGlyphs.morphPath),
    ('Hero', SignalGlyphs.morphHero),
    ('Shader', SignalGlyphs.morphShader),
  ];

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    _arc = widget.initialArc;
    _swap = widget.initialSwap;
    _muted = widget.muted;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.all(Shape.s(10)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(
          color: WindowTokens.hairline,
          width: 0.75,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _WireCardHeader(
            shape: PathMorphShape.scallopCookie,
            from: widget.fromLabel,
            to: widget.toLabel,
            muted: _muted,
            onToggleMute: () => setState(() => _muted = !_muted),
            onUnplug: widget.onUnplug ?? () {},
          ),
          SizedBox(height: Shape.s(7)),
          // Direct-manipulation flight stage: drag the glowing morphed shape directly
          // (vertical = Arc height, horizontal = Swap point).
          _DirectSpatialMorphStage(
            arc: _arc,
            swap: _swap,
            muted: _muted,
            onDrag: (nextArc, nextSwap) => setState(() {
              _arc = nextArc;
              _swap = nextSwap;
            }),
          ),
          SizedBox(height: Shape.s(7)),
          Segmented(
            items: [for (final m in _modes) m.$1],
            glyphs: [for (final m in _modes) m.$2],
            index: _mode.clamp(0, _modes.length - 1),
            onChanged: (i) => setState(() => _mode = i),
            compact: true,
            subtle: true,
          ),
        ],
      ),
    );
  }
}

class _WireCardHeader extends StatelessWidget {
  const _WireCardHeader({
    required this.shape,
    required this.from,
    required this.to,
    required this.muted,
    required this.onToggleMute,
    required this.onUnplug,
  });

  final PathMorphShape shape;
  final String from;
  final String to;
  final bool muted;
  final VoidCallback onToggleMute;
  final VoidCallback onUnplug;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        PathMorphBadge(
          shape: shape,
          color: muted ? Grey.g56 : Accent.ink,
          size: 11,
          active: !muted,
          hollow: muted,
        ),
        SizedBox(width: Shape.s(6)),
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  from,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(Grey.g95),
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                child: CustomPaint(
                  size: Size(Shape.z(11), Shape.z(8)),
                  painter: _ActionGlyphPainter(_drawWireArrow, Grey.g63),
                ),
              ),
              Flexible(
                child: Text(
                  to,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.name(Grey.g95),
                ),
              ),
            ],
          ),
        ),
        Pressable(
          tip: muted ? 'Resume wire' : 'Mute wire',
          tactile: true,
          onTap: onToggleMute,
          builder: (_, h) => AnimatedContainer(
            duration: Motion.spatialFastDur,
            curve: Motion.spatialCurve,
            width: Shape.z(26),
            height: Shape.z(17),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(2.5)),
            alignment: muted ? Alignment.centerLeft : Alignment.centerRight,
            decoration: BoxDecoration(
              color: muted ? (h ? Grey.g26 : WindowTokens.well) : Accent.fill,
              borderRadius: Shape.round(8.5),
              border: muted
                  ? Border.all(
                      color: Grey.g44,
                      width: 0.75,
                      strokeAlign: BorderSide.strokeAlignInside,
                    )
                  : null,
            ),
            child: PathMorphBadge(
              shape: PathMorphShape.bloatFlower,
              color: muted ? Grey.g63 : Accent.on,
              size: 9.5,
              active: !muted,
              hollow: muted,
            ),
          ),
        ),
        SizedBox(width: Shape.s(4)),
        Pressable(
          tip: 'Remove wire',
          tactile: true,
          onTap: onUnplug,
          builder: (_, h) => Container(
            width: Shape.z(20),
            height: Shape.z(18),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: h
                  ? WindowTokens.alert.withValues(alpha: 0.14)
                  : (Grey.light ? Grey.g15 : WindowTokens.well),
              borderRadius: Shape.round(4),
            ),
            child: CustomPaint(
              size: Size.square(Shape.z(11.5)),
              painter: _ActionGlyphPainter(
                _drawTrashBin,
                h ? WindowTokens.alert : Grey.g63,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Interactive picture-that-is-pulled-to-edit for Object Morph wires:
/// drag the glowing morphed shape vertically for Arc height and horizontally for Swap timing.
class _DirectSpatialMorphStage extends StatelessWidget {
  const _DirectSpatialMorphStage({
    required this.arc,
    required this.swap,
    required this.muted,
    required this.onDrag,
  });

  final double arc;
  final double swap;
  final bool muted;
  final void Function(double nextArc, double nextSwap) onDrag;

  @override
  Widget build(BuildContext context) {
    final arcPct = (arc * 100).round();
    final swapPct = (swap * 100).round();
    return Container(
      height: Shape.z(74),
      decoration: BoxDecoration(
        color: Grey.light ? Grey.g15 : WindowTokens.well,
        borderRadius: Shape.round(6),
        border: Border.all(
          color: WindowTokens.hairline,
          width: 0.5,
          strokeAlign: BorderSide.strokeAlignInside,
        ),
      ),
      child: LayoutBuilder(
        builder: (_, box) {
          final w = box.maxWidth;
          final h = box.maxHeight;
          final p0 = Offset(w * 0.14, h * 0.62);
          final p2 = Offset(w * 0.86, h * 0.34);
          final ctrl = Offset(
            (p0.dx + p2.dx) * 0.5,
            math.min(p0.dy, p2.dy) - arc * h * 0.44,
          );
          final u = swap.clamp(0.15, 0.85);
          final mid = Offset(
            (1 - u) * (1 - u) * p0.dx +
                2 * (1 - u) * u * ctrl.dx +
                u * u * p2.dx,
            (1 - u) * (1 - u) * p0.dy +
                2 * (1 - u) * u * ctrl.dy +
                u * u * p2.dy,
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) {
              final nextSwap = (swap + d.delta.dx / math.max(40.0, w * 0.72))
                  .clamp(0.15, 0.85);
              final nextArc = (arc - d.delta.dy / math.max(30.0, h * 0.6))
                  .clamp(0.0, 1.0);
              onDrag(nextArc, nextSwap);
            },
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _SpatialArcPainter(
                        p0: p0,
                        ctrl: ctrl,
                        p2: p2,
                        mid: mid,
                        ink: muted ? Grey.g56 : Accent.ink,
                        dim: Grey.light ? Grey.g63 : Grey.g56,
                      ),
                    ),
                  ),
                  // Draggable glowing midpoint handle (visual cue: subtle drag ring + morphed shape)
                  Positioned(
                    left: mid.dx - Shape.z(12),
                    top: mid.dy - Shape.z(12),
                    child: Container(
                      width: Shape.z(24),
                      height: Shape.z(24),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: (muted ? Grey.g56 : Accent.ink).withValues(
                            alpha: 0.42,
                          ),
                          width: 1.0,
                        ),
                      ),
                      child: MorphedShapeBadge(
                        tags: const ['circle', 'star'],
                        value: u,
                        color: muted ? Grey.g56 : Accent.ink,
                        size: 16,
                        filled: true,
                      ),
                    ),
                  ),
                  // Quiet bottom-right readout showing what dragging the handle controls
                  Positioned(
                    right: Shape.s(6),
                    bottom: Shape.s(4),
                    child: Text(
                      'Arc $arcPct% · Swap $swapPct%',
                      style: TextStyles.micro(Grey.g63)
                          .copyWith(fontSize: TextStyles.px(9), height: 1.0),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SpatialArcPainter extends CustomPainter {
  const _SpatialArcPainter({
    required this.p0,
    required this.ctrl,
    required this.p2,
    required this.mid,
    required this.ink,
    required this.dim,
  });

  final Offset p0;
  final Offset ctrl;
  final Offset p2;
  final Offset mid;
  final Color ink;
  final Color dim;

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle straight baseline showing how far the Arc lifts from a straight line.
    final baseLine = Paint()
      ..color = dim.withValues(alpha: 0.35)
      ..strokeWidth = 0.8;
    canvas.drawLine(p0, p2, baseLine);

    final arcPath = Path()
      ..moveTo(p0.dx, p0.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, p2.dx, p2.dy);
    canvas.drawPath(
      arcPath,
      Paint()
        ..color = ink.withValues(alpha: 0.78)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.45
        ..strokeCap = StrokeCap.round,
    );

    // Vertical dashed swap-timing guide passing through the draggable handle.
    final swapGuide = Paint()
      ..color = ink.withValues(alpha: 0.32)
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round;
    for (var y = 6.0; y < size.height - 6.0; y += 5.0) {
      if ((y - mid.dy).abs() < 13.0) continue;
      canvas.drawLine(Offset(mid.dx, y), Offset(mid.dx, y + 2.2), swapGuide);
    }

    // Subtle 4-way micro-ticks around the draggable midpoint signaling direct grab.
    final tick = Paint()
      ..color = ink.withValues(alpha: 0.55)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(mid.dx, mid.dy - 14.5),
      Offset(mid.dx, mid.dy - 12.5),
      tick,
    );
    canvas.drawLine(
      Offset(mid.dx, mid.dy + 12.5),
      Offset(mid.dx, mid.dy + 14.5),
      tick,
    );

    // Endpoint A (small circle box) & Endpoint B (larger star box)
    final boxPaint = Paint()
      ..color = dim
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: p0, width: 17, height: 15),
        const Radius.circular(3),
      ),
      boxPaint,
    );
    canvas.save();
    canvas.translate(p0.dx - 4.5, p0.dy - 4.5);
    SignalGlyphs.drawDiscreteTag(canvas, const Size(9, 9), 'circle', dim);
    canvas.restore();

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: p2, width: 22, height: 18),
        const Radius.circular(3.5),
      ),
      boxPaint,
    );
    canvas.save();
    canvas.translate(p2.dx - 6, p2.dy - 6);
    SignalGlyphs.drawDiscreteTag(canvas, const Size(12, 12), 'star', dim);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SpatialArcPainter o) =>
      o.p0 != p0 ||
      o.ctrl != ctrl ||
      o.p2 != p2 ||
      o.mid != mid ||
      o.ink != ink;
}

/// Read-only live input gauge (`In  0 ━━━|━━━━ 12 u/s`) clearly distinct from output range handles.
class _LiveInputMeterBar extends StatelessWidget {
  const _LiveInputMeterBar({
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
          Text(
            'In',
            style: TextStyles.micro(Grey.g63)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          SizedBox(width: Shape.s(5)),
          Text(loLabel, style: TextStyles.micro(Grey.g63)),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                final w = box.maxWidth;
                final pos = (w * liveFrac).clamp(3.0, (w - 3.0).clamp(3.0, w));
                return SizedBox(
                  height: Shape.z(8),
                  child: Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        height: 3.0,
                        decoration: BoxDecoration(
                          color: Grey.g26,
                          borderRadius: Shape.round(1.5),
                        ),
                      ),
                      Container(
                        width: pos,
                        height: 3.0,
                        decoration: BoxDecoration(
                          color: muted ? Grey.g56 : Accent.ink,
                          borderRadius: Shape.round(1.5),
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

/// Interactive output range (`Out  -45° ●━━━━● 45°`) matching the `In` row above.
class _OutputRangeSpan extends StatelessWidget {
  const _OutputRangeSpan({required this.lo, required this.hi});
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
          Text(
            'Out',
            style: TextStyles.micro(Grey.g63)
                .copyWith(fontWeight: FontWeight.w600),
          ),
          SizedBox(width: Shape.s(5)),
          Text(lo, style: TextStyles.micro(Grey.g91)),
          SizedBox(width: Shape.s(5)),
          Expanded(
            child: SizedBox(
              height: Shape.z(10),
              child: LayoutBuilder(
                builder: (_, box) {
                  final w = box.maxWidth;
                  return Stack(
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        height: 2.0,
                        decoration: BoxDecoration(
                          color: Grey.g63,
                          borderRadius: Shape.round(1),
                        ),
                      ),
                      for (final x in [2.5, math.max(2.5, w - 2.5)])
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
          Text(hi, style: TextStyles.micro(Grey.g91)),
        ],
      ),
    );
  }
}

/// Standard Motolii bin icon (unmistakable Remove/Disconnect, never confused with Close `×`).
void _drawTrashBin(Canvas c, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.25
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final w = s.width, h = s.height;
  c.drawLine(Offset(w * 0.16, h * 0.26), Offset(w * 0.84, h * 0.26), p);
  c.drawLine(Offset(w * 0.38, h * 0.12), Offset(w * 0.62, h * 0.12), p);
  c.drawPath(
    Path()
      ..moveTo(w * 0.26, h * 0.30)
      ..lineTo(w * 0.32, h * 0.88)
      ..lineTo(w * 0.68, h * 0.88)
      ..lineTo(w * 0.74, h * 0.30),
    p,
  );
}

void _drawJumpArrow(Canvas c, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  c.drawLine(
    Offset(s.width * 0.2, s.height * 0.8),
    Offset(s.width * 0.8, s.height * 0.2),
    p,
  );
  c.drawPath(
    Path()
      ..moveTo(s.width * 0.38, s.height * 0.2)
      ..lineTo(s.width * 0.8, s.height * 0.2)
      ..lineTo(s.width * 0.8, s.height * 0.62),
    p,
  );
}

void _drawWireArrow(Canvas c, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.25
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final y = s.height * 0.5;
  c.drawLine(Offset(1, y), Offset(s.width - 1.5, y), p);
  c.drawPath(
    Path()
      ..moveTo(s.width - 4.2, y - 2.6)
      ..lineTo(s.width - 1.5, y)
      ..lineTo(s.width - 4.2, y + 2.6),
    p,
  );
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

/// Opens the whisper-thin bidirectional [WireLinksStrip] anchored to a parameter pill.
void showWireLinksMenu({
  required BuildContext anchorContext,
  required List<WireLinkEntry> links,
}) {
  final overlay = Overlay.maybeOf(anchorContext);
  final box = anchorContext.findRenderObject() as RenderBox?;
  if (overlay == null || box == null || !box.hasSize || links.isEmpty) return;

  final origin = box.localToGlobal(Offset.zero);
  final overlayBox = overlay.context.findRenderObject() as RenderBox?;
  final screen = overlayBox?.size ?? const Size(1280, 800);
  final popW = Shape.z(236);
  final left = (origin.dx - popW + box.size.width).clamp(
    8.0,
    screen.width - popW - 8.0,
  );
  final top = (origin.dy + box.size.height + 5.0).clamp(
    8.0,
    screen.height - 140.0,
  );

  late OverlayEntry entry;
  void close() {
    if (entry.mounted) entry.remove();
  }

  final wrapped = [
    for (final l in links)
      WireLinkEntry(
        label: l.label,
        shape: l.shape,
        amountLabel: l.amountLabel,
        muted: l.muted,
        onJump: () {
          close();
          l.onJump?.call();
        },
        onToggleMute: () {
          close();
          l.onToggleMute?.call();
        },
        onUnplug: () {
          close();
          l.onUnplug?.call();
        },
      ),
  ];

  entry = OverlayEntry(
    builder: (_) => Stack(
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
            child: WireLinksStrip(links: wrapped),
          ),
        ),
      ],
    ),
  );
  overlay.insert(entry);
}
