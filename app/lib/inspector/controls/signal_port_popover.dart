// On-skin signal knot, whisper-thin bidirectional jump strip (no Macro Popover),
// and single-object WireInspectorCard for inspecting 1 selected Property or Object-Morph wire.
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

/// Compact on-skin knot pill drawn inside a wired ParameterTile (or quiet hover dot when unwired).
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
          ? 'Wire muted ($caption) · Click for links'
          : 'Wired: $caption · Click for links',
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
    this.muted = false,
    this.onJump,
    this.onToggleMute,
    this.onUnplug,
  });

  final String label;
  final PathMorphShape shape;
  final bool muted;
  final VoidCallback? onJump;
  final VoidCallback? onToggleMute;
  final VoidCallback? onUnplug;
}

/// Whisper-thin bidirectional link jump strip (NOT a Macro Card: zero tabs, zero source forms).
/// Shows only active wires on a knot so users can jump to the wire/source, mute, or unplug.
class WireLinksStrip extends StatelessWidget {
  const WireLinksStrip({super.key, required this.links});

  final List<WireLinkEntry> links;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: Shape.z(216),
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
        Pressable(
          tip: entry.muted ? 'Resume wire' : 'Mute wire',
          tactile: true,
          onTap: entry.onToggleMute,
          builder: (_, h) => SizedBox.square(
            dimension: Shape.z(18),
            child: Center(
              child: PathMorphBadge(
                shape: entry.shape,
                color: entry.muted ? Grey.g56 : Accent.ink,
                size: 9.5,
                active: !entry.muted,
                hollow: entry.muted,
              ),
            ),
          ),
        ),
        SizedBox(width: Shape.s(4)),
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
                  SizedBox(width: Shape.s(4)),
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
          tip: 'Unplug wire',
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
              size: Size.square(Shape.z(13)),
              painter: _ActionGlyphPainter(
                SignalGlyphs.unplug,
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
/// Lives directly inside the Inspector when a wire is selected — zero source-creation tabs.
class PropertyWireCard extends StatefulWidget {
  const PropertyWireCard({
    super.key,
    required this.sourceName,
    required this.targetName,
    required this.initial,
    required this.onApply,
    required this.onUnplug,
    this.liveReadout,
  });

  final String sourceName;
  final String targetName;
  final SignalPipeSpec initial;
  final ValueChanged<SignalPipeSpec> onApply;
  final VoidCallback onUnplug;
  final String? liveReadout;

  @override
  State<PropertyWireCard> createState() => _PropertyWireCardState();
}

class _PropertyWireCardState extends State<PropertyWireCard> {
  late SignalPipeSpec _spec;

  static const _solvedMetrics = [
    ('Speed', 'speed', '0', '10', SignalGlyphs.metricSpeed),
    ('Acceleration', 'accel', '-20', '20', SignalGlyphs.metricAccel),
    ('Impact', 'impact', '0', '10', SignalGlyphs.metricImpact),
    ('World X', 'world_x', '-6', '6', SignalGlyphs.metricWorldX),
    ('World Y', 'world_y', '-4', '4', SignalGlyphs.metricWorldY),
    ('Box Width', 'box_w', '0', '6', SignalGlyphs.metricBoxW),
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
                _commit(_spec.copyWith(args: [_arg(0, '2'), m.$2, m.$3, m.$4]));
              },
            ),
            SizedBox(height: Shape.s(6)),
            _TactileRangeBar(
              loLabel: inLo,
              hiLabel: inHi,
              liveFrac: liveFrac,
              muted: _spec.muted,
            ),
          ],
          SizedBox(height: Shape.s(7)),
          Row(
            children: [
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
              SizedBox(width: Shape.s(6)),
              Expanded(
                child: _MiniRangeSpan(
                  lo: _fmt(_spec.outLo),
                  hi: _fmt(_spec.outHi),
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

/// Single-object Inspector card for ONE selected Object-to-Object Spatial Morph Wire
/// (`Title A -> Logo B`), obeying the exact same single-rule Detent grammar.
class ObjectMorphWireCard extends StatefulWidget {
  const ObjectMorphWireCard({
    super.key,
    required this.fromLabel,
    required this.toLabel,
    this.initialMode = 0.0,
    this.initialArc = 0.45,
    this.initialSwap = 0.52,
    this.progress = 0.46,
    this.muted = false,
    this.onUnplug,
  });

  final String fromLabel;
  final String toLabel;

  /// Continuous detent value across `0: Morph`, `1: Hero`, `2: Shader`.
  final double initialMode;
  final double initialArc;
  final double initialSwap;
  final double progress;
  final bool muted;
  final VoidCallback? onUnplug;

  @override
  State<ObjectMorphWireCard> createState() => _ObjectMorphWireCardState();
}

class _ObjectMorphWireCardState extends State<ObjectMorphWireCard> {
  late double _mode;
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
          // Live spatial flight preview: Box A -> Arc flight + mid-morph contour -> Box B
          _SpatialMorphPreview(
            arc: _arc,
            swap: _swap,
            progress: widget.progress,
            muted: _muted,
          ),
          SizedBox(height: Shape.s(7)),
          // Continuous detent blend mode strip: click snaps, drag blends between modes.
          Segmented(
            items: [for (final m in _modes) m.$1],
            glyphs: [for (final m in _modes) m.$2],
            index: _mode.round().clamp(0, _modes.length - 1),
            continuousValue: _mode,
            onContinuousChanged: (v) => setState(() => _mode = v),
            onChanged: (i) => setState(() => _mode = i.toDouble()),
            compact: true,
            subtle: true,
          ),
          SizedBox(height: Shape.s(6)),
          Row(
            children: [
              Expanded(
                child: _IconRangeBar(
                  drawIcon: _drawArcGlyph,
                  frac: _arc,
                  muted: _muted,
                ),
              ),
              SizedBox(width: Shape.s(6)),
              Expanded(
                child: _IconRangeBar(
                  drawIcon: _drawSwapGlyph,
                  frac: _swap,
                  muted: _muted,
                ),
              ),
            ],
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
          tip: 'Unplug wire',
          tactile: true,
          onTap: onUnplug,
          builder: (_, h) => Container(
            width: Shape.z(20),
            height: Shape.z(18),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: h ? WindowTokens.alert.withValues(alpha: 0.14) : null,
              borderRadius: Shape.round(4),
            ),
            child: CustomPaint(
              size: Size.square(Shape.z(13)),
              painter: _ActionGlyphPainter(
                SignalGlyphs.unplug,
                h ? WindowTokens.alert : Grey.g63,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Visual stage preview of two spatial objects morphing across an Arc trajectory.
class _SpatialMorphPreview extends StatelessWidget {
  const _SpatialMorphPreview({
    required this.arc,
    required this.swap,
    required this.progress,
    required this.muted,
  });

  final double arc;
  final double swap;
  final double progress;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: Shape.z(52),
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
          final p0 = Offset(w * 0.16, h * 0.68);
          final p2 = Offset(w * 0.84, h * 0.34);
          final ctrl = Offset(
            (p0.dx + p2.dx) * 0.5,
            math.min(p0.dy, p2.dy) - arc * h * 0.48,
          );
          final u = progress.clamp(0.0, 1.0);
          final mid = Offset(
            (1 - u) * (1 - u) * p0.dx +
                2 * (1 - u) * u * ctrl.dx +
                u * u * p2.dx,
            (1 - u) * (1 - u) * p0.dy +
                2 * (1 - u) * u * ctrl.dy +
                u * u * p2.dy,
          );
          return Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _SpatialArcPainter(
                    p0: p0,
                    ctrl: ctrl,
                    p2: p2,
                    swap: swap,
                    ink: muted ? Grey.g56 : Accent.ink,
                    dim: Grey.light ? Grey.g63 : Grey.g56,
                  ),
                ),
              ),
              Positioned(
                left: mid.dx - Shape.z(10),
                top: mid.dy - Shape.z(10),
                child: MorphedShapeBadge(
                  tags: const ['circle', 'star'],
                  value: u,
                  color: muted ? Grey.g56 : Accent.ink,
                  size: 20,
                  filled: true,
                ),
              ),
            ],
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
    required this.swap,
    required this.ink,
    required this.dim,
  });

  final Offset p0;
  final Offset ctrl;
  final Offset p2;
  final double swap;
  final Color ink;
  final Color dim;

  @override
  void paint(Canvas canvas, Size size) {
    final arcPath = Path()
      ..moveTo(p0.dx, p0.dy)
      ..quadraticBezierTo(ctrl.dx, ctrl.dy, p2.dx, p2.dy);
    canvas.drawPath(
      arcPath,
      Paint()
        ..color = ink.withValues(alpha: 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round,
    );

    // Endpoint A (small circle frame) & Endpoint B (larger star frame)
    final boxPaint = Paint()
      ..color = dim
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: p0, width: 16, height: 14),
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
      o.p0 != p0 || o.ctrl != ctrl || o.p2 != p2 || o.ink != ink;
}

class _IconRangeBar extends StatelessWidget {
  const _IconRangeBar({
    required this.drawIcon,
    required this.frac,
    required this.muted,
  });

  final void Function(Canvas c, Size s, Color color) drawIcon;
  final double frac;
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
          CustomPaint(
            size: Size.square(Shape.z(11)),
            painter: _ActionGlyphPainter(drawIcon, Grey.g63),
          ),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: LayoutBuilder(
              builder: (_, box) {
                final w = box.maxWidth;
                final pos = (w * frac.clamp(0.08, 0.92)).clamp(3.0, w - 3.0);
                return SizedBox(
                  height: Shape.z(10),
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
                        left: pos - 3.5,
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: muted ? Grey.g56 : Accent.ink,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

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

class _MiniRangeSpan extends StatelessWidget {
  const _MiniRangeSpan({required this.lo, required this.hi});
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

void _drawArcGlyph(Canvas c, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.3
    ..strokeCap = StrokeCap.round;
  c.drawPath(
    Path()
      ..moveTo(1.5, s.height * 0.78)
      ..quadraticBezierTo(
        s.width * 0.5,
        s.height * 0.08,
        s.width - 1.5,
        s.height * 0.78,
      ),
    p,
  );
}

void _drawSwapGlyph(Canvas c, Size s, Color color) {
  // Crossfade X-curve (`A↘` crossing `↗B`) indicating swap/blend timing.
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.25
    ..strokeCap = StrokeCap.round;
  c.drawPath(
    Path()
      ..moveTo(1.5, s.height * 0.22)
      ..cubicTo(
        s.width * 0.48,
        s.height * 0.22,
        s.width * 0.52,
        s.height * 0.78,
        s.width - 1.5,
        s.height * 0.78,
      ),
    p,
  );
  c.drawPath(
    Path()
      ..moveTo(1.5, s.height * 0.78)
      ..cubicTo(
        s.width * 0.48,
        s.height * 0.78,
        s.width * 0.52,
        s.height * 0.22,
        s.width - 1.5,
        s.height * 0.22,
      ),
    Paint()
      ..color = color.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round,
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

/// Opens the whisper-thin bidirectional [WireLinksStrip] anchored to a parameter knot.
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
  final popW = Shape.z(216);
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
