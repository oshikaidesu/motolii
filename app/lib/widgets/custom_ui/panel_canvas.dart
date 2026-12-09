// Interactive surface widgets, XY pad, and declarative 2D canvas draw-op painter for custom panels.
import 'package:motolii/skin/panel_style.dart';

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/custom_ui/panel_audio_widgets.dart';
import 'package:motolii/widgets/custom_ui/panel_framed_surface.dart';
import 'package:motolii/widgets/custom_ui/panel_interactive_widgets.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart';
import 'package:motolii/widgets/custom_ui/panel_shader.dart';
import 'package:motolii/widgets/painting/media.dart' show Draw;
import 'package:motolii/widgets/primitives/number_format.dart';
import 'package:motolii/widgets/gestures/two_finger_gestures.dart'
    show pressingDevices;

BoxFit _parseBoxFit(String fit) => switch (fit) {
  'fill' => BoxFit.fill,
  'cover' => BoxFit.cover,
  _ => BoxFit.contain,
};

void Function(double x, double y, String phase, {bool live}) _pointerAction(
  String id,
  PanelActionCallback onAction,
) =>
    (x, y, phase, {bool live = false}) => onAction(id, {
      'x': x,
      'y': y,
      'phase': phase,
      'shift': HardwareKeyboard.instance.isShiftPressed,
    }, live: live);

/// Builds visual/interactive surface nodes (`canvas`, `svg`, `image`, `shader`,
/// `waveform`, `sequencer`, `fader`, `vu`, `curve`, `gradient`, `picker`).
Widget? buildPanelSurfaceNode(
  PanelNode n,
  PanelStyle? st, {
  required String baseFile,
  required PanelActionCallback onAction,
}) {
  switch (n.type) {
    case 'canvas':
      return PanelInteractiveSurface(
        surfaceKey: n.id.isEmpty ? null : ValueKey('panel:canvas:${n.id}'),
        label: n.label,
        height: (n.height ?? 96.0).clamp(32.0, 360.0),
        interactive: n.id.isNotEmpty,
        framed: n.framed ?? st?.framed ?? true,
        style: st,
        onPointer: _pointerAction(n.id, onAction),
        builder: (size) => CustomPaint(
          size: size,
          painter: Draw((c, s) => drawPanelCanvasOps(c, s, n.draw), n.draw),
        ),
      );

    case 'svg':
      final resolved = resolveSvgThemeVars(n.svg);
      final fit = _parseBoxFit(n.fit);
      return PanelInteractiveSurface(
        surfaceKey: n.id.isEmpty ? null : ValueKey('panel:svg:${n.id}'),
        label: n.label,
        height: (n.height ?? 96.0).clamp(20.0, 360.0),
        interactive: n.id.isNotEmpty,
        framed: n.framed ?? st?.framed ?? true,
        style: st,
        onPointer: _pointerAction(n.id, onAction),
        builder: (size) => resolved.contains('<svg')
            ? SvgPicture.string(
                resolved,
                width: size.width,
                height: size.height,
                fit: fit,
              )
            : const SizedBox.shrink(),
      );

    case 'image':
      final image = resolvePanelImageProvider(n.src, baseFile);
      final fit = _parseBoxFit(n.fit);
      return PanelInteractiveSurface(
        surfaceKey: n.id.isEmpty ? null : ValueKey('panel:img:${n.id}'),
        label: n.label,
        height: (n.height ?? 96.0).clamp(24.0, 360.0),
        interactive: n.id.isNotEmpty,
        framed: n.framed ?? st?.framed ?? false,
        style: st,
        onPointer: _pointerAction(n.id, onAction),
        builder: (size) => image != null
            ? Image(
                image: image,
                width: size.width,
                height: size.height,
                fit: fit,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              )
            : const SizedBox.shrink(),
      );

    case 'shader':
      return PanelShaderView(
        surfaceKey: n.id.isEmpty ? null : ValueKey('panel:shader:${n.id}'),
        spec: n.shader ?? const PanelShaderSpec(),
        height: (n.height ?? 100.0).clamp(32.0, 360.0),
        interactive: n.id.isNotEmpty,
        label: n.label,
        framed: n.framed ?? st?.framed ?? true,
        style: st,
        onPointer: n.id.isEmpty ? null : _pointerAction(n.id, onAction),
      );

    case 'waveform':
      return PanelWaveform(
        surfaceKey: n.id.isEmpty ? null : ValueKey('panel:wave:${n.id}'),
        samples: n.samples,
        height: (n.height ?? 72.0).clamp(28.0, 240.0),
        label: n.label,
        playhead: n.playhead,
        threshold: n.threshold,
        strikes: n.strikes,
        look: n.look.isEmpty ? 'bars' : n.look,
        color: n.color,
        peakColor: n.peakColor,
        framed: n.framed ?? st?.framed ?? true,
        style: st,
        onInteract: n.id.isEmpty
            ? null
            : (x, y, threshold, phase, {bool live = false}) => onAction(n.id, {
                'x': x,
                'y': y,
                'threshold': threshold,
                'phase': phase,
                'shift': HardwareKeyboard.instance.isShiftPressed,
              }, live: live),
      );

    case 'sequencer':
      return PanelSequencer(
        seqKey: n.id.isEmpty ? null : ValueKey('panel:seq:${n.id}'),
        steps: n.steps,
        label: n.label,
        activeStep: n.activeStep,
        cols: n.cols,
        color: n.color,
        style: st,
        onChange: (index, value, nextSteps, {bool live = false}) => onAction(
          n.id,
          {'index': index, 'value': value, 'steps': nextSteps},
          live: live,
        ),
      );

    case 'fader':
      final rawMin = n.min ?? 0.0;
      final rawMax = n.max ?? 1.0;
      final (fMin, fMax) = rawMin <= rawMax
          ? (rawMin, rawMax)
          : (rawMax, rawMin);
      return PanelFader(
        faderKey: n.id.isEmpty ? null : ValueKey('panel:fader:${n.id}'),
        label: n.label,
        value: n.numValue ?? 0.0,
        min: fMin,
        max: fMax,
        def: n.def,
        step: n.step,
        dec: n.dec,
        unit: n.unit,
        height: n.height ?? 96.0,
        color: n.color,
        look: n.look.isEmpty ? 'studio' : n.look,
        style: st,
        onChanged: (v, {bool live = false}) => onAction(n.id, v, live: live),
      );

    case 'vu':
      return PanelVuMeter(
        value: n.numValue ?? 0.0,
        rightValue: n.rightValue,
        peak: n.peak,
        label: n.label,
        segments: n.segments,
        horizontal: n.horizontal,
        height: n.height ?? 14.0,
        style: st,
      );

    case 'curve':
      return PanelCurveEditor(
        curveKey: n.id.isEmpty ? null : ValueKey('panel:curve:${n.id}'),
        points: n.curvePoints,
        height: (n.height ?? 92.0).clamp(48.0, 260.0),
        label: n.label,
        color: n.color,
        grid: n.grid,
        framed: n.framed ?? st?.framed ?? true,
        style: st,
        onChanged: (idx, x, y, nextPoints, phase, {bool live = false}) =>
            onAction(n.id, {
              'index': idx,
              'x': x,
              'y': y,
              'points': nextPoints,
              'phase': phase,
            }, live: live),
      );

    case 'gradient':
      return PanelGradientBar(
        gradKey: n.id.isEmpty ? null : ValueKey('panel:grad:${n.id}'),
        stops: n.gradientStops,
        label: n.label,
        height: n.height ?? 26.0,
        style: st,
        onChanged: (idx, pos, col, nextStops, phase, {bool live = false}) =>
            onAction(n.id, {
              'index': idx,
              'pos': pos,
              'color': col,
              'stops': nextStops,
              'phase': phase,
            }, live: live),
      );

    case 'picker':
      return PanelRigPicker(
        pickerKey: n.id.isEmpty ? null : ValueKey('panel:picker:${n.id}'),
        pins: n.pins,
        height: (n.height ?? 140.0).clamp(64.0, 360.0),
        label: n.label,
        svg: resolveSvgThemeVars(n.svg),
        src: n.src,
        baseFile: baseFile,
        framed: n.framed ?? st?.framed ?? true,
        style: st,
        onPin: (pinId, x, y, phase, {bool live = false}) => onAction(n.id, {
          'pin': pinId,
          'x': x,
          'y': y,
          'phase': phase,
          'shift': HardwareKeyboard.instance.isShiftPressed,
        }, live: live),
      );

    default:
      return null;
  }
}

/// Interactive 2D XY pad (`ui.xy`) with optional 9-point grid snapping.
class PanelXyPad extends StatefulWidget {
  const PanelXyPad({
    this.padKey,
    required this.label,
    required this.x,
    required this.y,
    required this.min,
    required this.max,
    required this.snap9,
    required this.onPick,
    this.style,
    super.key,
  });

  final Key? padKey;
  final String label;
  final double x;
  final double y;
  final double min;
  final double max;
  final bool snap9;
  final PanelStyle? style;
  final void Function(double x, double y, {bool live}) onPick;

  @override
  State<PanelXyPad> createState() => _PanelXyPadState();
}

class _PanelXyPadState extends State<PanelXyPad> {
  double? _dragX;
  double? _dragY;

  (double, double) get _bounds {
    final rawMin = widget.min.isFinite ? widget.min : -1.0;
    final rawMax = widget.max.isFinite ? widget.max : 1.0;
    return rawMin <= rawMax ? (rawMin, rawMax) : (rawMax, rawMin);
  }

  (double, double) _toValue(Offset local, Size size) {
    final (lo, hi) = _bounds;
    const pad = 10.0;
    final innerW = math.max(1.0, size.width - pad * 2);
    final innerH = math.max(1.0, size.height - pad * 2);
    final u = ((local.dx - pad) / innerW).clamp(0.0, 1.0);
    final v = ((local.dy - pad) / innerH).clamp(0.0, 1.0);
    var nx = lo + (hi - lo) * u;
    var ny = lo + (hi - lo) * v;
    if (widget.snap9) {
      final mid = (lo + hi) * 0.5;
      final stops = [lo, mid, hi];
      double nearest(double val) {
        var best = stops.first;
        for (final s in stops) {
          if ((val - s).abs() < (val - best).abs()) best = s;
        }
        return best;
      }

      nx = nearest(nx);
      ny = nearest(ny);
    }
    return (nx, ny);
  }

  void _finishPan() {
    if (_dragX == null || _dragY == null) return;
    final fx = _dragX!;
    final fy = _dragY!;
    setState(() {
      _dragX = null;
      _dragY = null;
    });
    widget.onPick(fx, fy);
  }

  @override
  Widget build(BuildContext context) {
    final theme = effectivePanelTheme(context);
    final st = effectivePanelStyle(widget.style);
    final (lo, hi) = _bounds;
    final curX = _dragX ?? (widget.x.isFinite ? widget.x : lo);
    final curY = _dragY ?? (widget.y.isFinite ? widget.y : lo);
    final span = math.max(1e-6, hi - lo);
    final u = ((curX - lo) / span).clamp(0.0, 1.0);
    final v = ((curY - lo) / span).clamp(0.0, 1.0);
    final accentCol =
        resolvePanelColor(st?.accent ?? '') ?? theme.accent ?? Accent.fill;
    final bgCol =
        resolvePanelColor(st?.bg ?? '') ??
        theme.controlBg ??
        InspectorSkin.well;
    final borderCol =
        resolvePanelColor(st?.border ?? '') ?? theme.controlBorder ?? Grey.g26;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.label.isNotEmpty) ...[
          Row(
            children: [
              Text(
                widget.label,
                style: TextStyles.micro(theme.muted ?? Grey.g56),
              ),
              const Spacer(),
              Text(
                '${formatNumber(curX, 2)}, ${formatNumber(curY, 2)}',
                style: TextStyles.micro(theme.fg ?? Grey.g76),
              ),
            ],
          ),
          SizedBox(height: Shape.s(3)),
        ],
        LayoutBuilder(
          builder: (context, box) {
            final size = Size(box.maxWidth, st?.height ?? Shape.z(64));
            return GestureDetector(
              key: widget.padKey,
              supportedDevices: pressingDevices,
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) {
                final (nx, ny) = _toValue(d.localPosition, size);
                widget.onPick(nx, ny);
              },
              onPanStart: (d) {
                final (nx, ny) = _toValue(d.localPosition, size);
                setState(() {
                  _dragX = nx;
                  _dragY = ny;
                });
                widget.onPick(nx, ny, live: true);
              },
              onPanUpdate: (d) {
                final (nx, ny) = _toValue(d.localPosition, size);
                setState(() {
                  _dragX = nx;
                  _dragY = ny;
                });
                widget.onPick(nx, ny, live: true);
              },
              onPanEnd: (_) => _finishPan(),
              onPanCancel: _finishPan,
              child: PanelFramedSurface(
                height: size.height,
                style: st,
                useThemeFrame: false,
                backgroundColor: bgCol,
                borderColor: borderCol,
                clipFramed: false,
                child: CustomPaint(
                  size: size,
                  painter: Draw(
                    (c, s) => _drawXyPad(
                      c,
                      s,
                      u,
                      v,
                      snap9: widget.snap9,
                      accent: accentCol,
                      gridLine: borderCol,
                    ),
                    (u, v, widget.snap9, accentCol, borderCol),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

void _drawXyPad(
  Canvas c,
  Size s,
  double u,
  double v, {
  required bool snap9,
  required Color accent,
  required Color gridLine,
}) {
  const pad = 10.0;
  final w = math.max(1.0, s.width - pad * 2);
  final h = math.max(1.0, s.height - pad * 2);

  final line = Paint()
    ..color = gridLine
    ..strokeWidth = 1;
  c.drawLine(Offset(pad + w * 0.5, pad), Offset(pad + w * 0.5, pad + h), line);
  c.drawLine(Offset(pad, pad + h * 0.5), Offset(pad + w, pad + h * 0.5), line);

  if (snap9) {
    final dot = Paint()..color = Grey.g44;
    for (final gx in const [0.0, 0.5, 1.0]) {
      for (final gy in const [0.0, 0.5, 1.0]) {
        c.drawCircle(Offset(pad + w * gx, pad + h * gy), 2.5, dot);
      }
    }
  }

  final px = pad + w * u;
  final py = pad + h * v;
  // Vector ray from center when free-form (non-snap9) so direction/length reads instantly.
  if (!snap9) {
    c.drawLine(
      Offset(pad + w * 0.5, pad + h * 0.5),
      Offset(px, py),
      Paint()
        ..color = accent.withValues(alpha: 0.70)
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );
  }
  c.drawCircle(
    Offset(px, py),
    5.5,
    Paint()..color = accent.withValues(alpha: 0.25),
  );
  c.drawCircle(Offset(px, py), 3.5, Paint()..color = accent);
}

/// Shared interactive vector/image surface for `ui.canvas`, `ui.svg`, and `ui.image`.
class PanelInteractiveSurface extends StatefulWidget {
  const PanelInteractiveSurface({
    this.surfaceKey,
    required this.label,
    required this.height,
    required this.interactive,
    required this.framed,
    required this.onPointer,
    required this.builder,
    this.style,
    super.key,
  });

  final Key? surfaceKey;
  final String label;
  final double height;
  final bool interactive;
  final bool framed;
  final PanelStyle? style;
  final void Function(double x, double y, String phase, {bool live}) onPointer;
  final Widget Function(Size size) builder;

  @override
  State<PanelInteractiveSurface> createState() =>
      _PanelInteractiveSurfaceState();
}

class _PanelInteractiveSurfaceState extends State<PanelInteractiveSurface> {
  double _lastX = 0.5;
  double _lastY = 0.5;
  bool _panning = false;

  void _finishPan() {
    if (!_panning) return;
    _panning = false;
    widget.onPointer(_lastX, _lastY, 'up');
  }

  (double, double) _norm(Offset local, Size size) {
    final nx = (local.dx / math.max(1.0, size.width)).clamp(0.0, 1.0);
    final ny = (local.dy / math.max(1.0, size.height)).clamp(0.0, 1.0);
    _lastX = nx;
    _lastY = ny;
    return (nx, ny);
  }

  @override
  Widget build(BuildContext context) {
    final st = effectivePanelStyle(widget.style);
    final h = Shape.z(widget.height);

    return PanelFieldLabel(
      label: widget.label,
      child: LayoutBuilder(
        builder: (context, box) {
          final size = Size(box.maxWidth, h);
          final surface = PanelFramedSurface(
            height: h,
            framed: widget.framed,
            style: st,
            useThemeFrame: false,
            unframedRadius: st?.radius ?? 0,
            child: widget.builder(size),
          );
          if (!widget.interactive) return surface;
          return GestureDetector(
            key: widget.surfaceKey,
            supportedDevices: pressingDevices,
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) {
              final (x, y) = _norm(d.localPosition, size);
              widget.onPointer(x, y, 'down');
            },
            onPanStart: (d) {
              _panning = true;
              final (x, y) = _norm(d.localPosition, size);
              widget.onPointer(x, y, 'down', live: true);
            },
            onPanUpdate: (d) {
              final (x, y) = _norm(d.localPosition, size);
              widget.onPointer(x, y, 'drag', live: true);
            },
            onPanEnd: (_) => _finishPan(),
            onPanCancel: _finishPan,
            child: surface,
          );
        },
      ),
    );
  }
}

/// Paints declarative 2D `ui.canvas` draw operations onto [c].
void drawPanelCanvasOps(Canvas c, Size s, List<CanvasDrawOp> ops) {
  final w = s.width;
  final h = s.height;
  final minSide = math.min(w, h);

  for (final o in ops) {
    final fillCol = resolveCanvasColor(o.fill)?.withValues(alpha: o.alpha);
    final strokeCol = resolveCanvasColor(o.stroke)?.withValues(alpha: o.alpha);

    void paintPath(Path path) {
      if (fillCol != null) c.drawPath(path, Paint()..color = fillCol);
      if (strokeCol != null) {
        c.drawPath(
          path,
          Paint()
            ..color = strokeCol
            ..style = PaintingStyle.stroke
            ..strokeWidth = o.strokeWidth
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
    }

    switch (o.op) {
      case 'line':
        if (strokeCol != null) {
          c.drawLine(
            Offset(o.x * w, o.y * h),
            Offset(o.x2 * w, o.y2 * h),
            Paint()
              ..color = strokeCol
              ..strokeWidth = o.strokeWidth
              ..strokeCap = StrokeCap.round,
          );
        }
      case 'rect':
        final rect = Rect.fromLTWH(o.x * w, o.y * h, o.w * w, o.h * h);
        final rrect = RRect.fromRectAndRadius(rect, Radius.circular(o.radius));
        if (fillCol != null) c.drawRRect(rrect, Paint()..color = fillCol);
        if (strokeCol != null) {
          c.drawRRect(
            rrect,
            Paint()
              ..color = strokeCol
              ..style = PaintingStyle.stroke
              ..strokeWidth = o.strokeWidth,
          );
        }
      case 'circle':
        final center = Offset(o.x * w, o.y * h);
        final rad = o.r * minSide;
        if (fillCol != null) {
          c.drawCircle(center, rad, Paint()..color = fillCol);
        }
        if (strokeCol != null) {
          c.drawCircle(
            center,
            rad,
            Paint()
              ..color = strokeCol
              ..style = PaintingStyle.stroke
              ..strokeWidth = o.strokeWidth,
          );
        }
      case 'arc':
        final rect = Rect.fromCircle(
          center: Offset(o.x * w, o.y * h),
          radius: o.r * minSide,
        );
        if (strokeCol != null) {
          c.drawArc(
            rect,
            o.start,
            o.sweep,
            false,
            Paint()
              ..color = strokeCol
              ..style = PaintingStyle.stroke
              ..strokeWidth = o.strokeWidth
              ..strokeCap = StrokeCap.round,
          );
        }
      case 'polyline':
        if (o.points.length >= 2) {
          final path = Path()
            ..moveTo(o.points.first.$1 * w, o.points.first.$2 * h);
          for (final pt in o.points.skip(1)) {
            path.lineTo(pt.$1 * w, pt.$2 * h);
          }
          paintPath(path);
        }
      case 'bezier':
        final path = Path()
          ..moveTo(o.x * w, o.y * h)
          ..cubicTo(
            o.cx1 * w,
            o.cy1 * h,
            o.cx2 * w,
            o.cy2 * h,
            o.x2 * w,
            o.y2 * h,
          );
        paintPath(path);
      case 'text':
        if (o.text.isNotEmpty) {
          final tp = TextPainter(
            text: TextSpan(
              text: o.text,
              style: TextStyles.micro(fillCol ?? Grey.g76),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          try {
            final dx = switch (o.align) {
              'center' => o.x * w - tp.width * 0.5,
              'right' => o.x * w - tp.width,
              _ => o.x * w,
            };
            tp.paint(c, Offset(dx, o.y * h - tp.height * 0.5));
          } finally {
            tp.dispose();
          }
        }
    }
  }
}
