// Live swatch instrument for the Fill card: previews solid/gradient/media fill
// and every stacked stroke together. Discrete gradient modes (Linear/Radial and
// Pad/Reflect/Repeat) live inside the well as compact glass pills, while the
// handle edits angle (linear) or stretch (radial) directly.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/link_line.dart'
    show LinkTo, openPanelLink;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/well_pill.dart'
    show WellPill, maybeTip;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/gestures.dart' show Gestures;
import 'package:motolii/widgets/paint_helpers.dart' show drawWell;

/// One rendered stroke layer in the preview.
/// `align`: -1 inside, 0 center (both), 1 outside.
typedef FillPreviewStroke = ({List<Color> colors, double width, int align});

class FillPreview extends StatefulWidget {
  const FillPreview({
    required this.colors,
    required this.media,
    required this.hasGradient,
    required this.gradIndex,
    required this.gradOptions,
    required this.radial,
    required this.angle,
    required this.scale,
    required this.spreadIndex,
    required this.spreadOptions,
    required this.strokes,
    required this.angleParam,
    required this.scaleParam,
    this.width,
    this.height,
    this.showPills = false,
    super.key,
  });

  final List<Color> colors;
  final String media;
  final bool hasGradient;
  final int gradIndex;
  final List<String> gradOptions;
  final bool radial;
  final double angle;
  final double scale;
  final int spreadIndex;
  final List<String> spreadOptions;
  final List<FillPreviewStroke> strokes;
  final Parameter? angleParam;
  final Parameter? scaleParam;
  final double? width;
  final double? height;
  final bool showPills;

  static double get compactWidth => Shape.z(40);
  static double get compactHeight => Shape.z(32);
  static double get gradientSize => Shape.z(64);

  @override
  State<FillPreview> createState() => _FillPreviewState();
}

class _FillPreviewState extends State<FillPreview> {
  final _focus = FocusNode(debugLabel: 'fill-preview');
  bool _hoverHandle = false;
  bool _dragging = false;
  Offset? _down;
  double? _startAngle;
  double? _startScale;
  InspectorValues? _dragDoc;

  void _finishDrag({required bool cancel}) {
    if (!_dragging) return;
    final doc = _dragDoc;
    final sa = _startAngle, ss = _startScale;
    _dragDoc = null;
    _startAngle = null;
    _startScale = null;
    if (cancel && doc != null) {
      if (sa != null) doc.set(InspectorKey.value('gradient_angle'), sa);
      if (ss != null) doc.set(InspectorKey.value('gradient_scale'), ss);
    }
    if (doc != null && !doc.isDisposed) doc.endGesture();
    if (mounted) setState(() => _dragging = false);
  }

  @override
  void dispose() {
    if (_dragging) _finishDrag(cancel: false);
    _focus.dispose();
    super.dispose();
  }

  bool get _canDragAngle =>
      widget.hasGradient && !widget.radial && widget.angleParam != null;
  bool get _canDragRadius =>
      widget.hasGradient && widget.radial && widget.scaleParam != null;
  bool get _canDragHandle => _canDragAngle || _canDragRadius;

  static Rect _plateRect(Size s) {
    final inset = math.min(10.0, math.min(s.width, s.height) * 0.16);
    return Rect.fromLTWH(
      inset,
      inset,
      math.max(4.0, s.width - inset * 2),
      math.max(4.0, s.height - inset * 2),
    );
  }

  (Offset center, Offset handle) _handlePoints(Size s) {
    final rect = _plateRect(s);
    final c = rect.center;
    if (widget.radial) {
      final maxR = rect.width * 0.34;
      final r = (widget.scale.clamp(0.1, 4.0) / 4.0) * maxR;
      return (c, c + Offset(math.max(10.0, r), 0));
    }
    final r = math.min(rect.width, rect.height) * 0.36;
    // Match engine convention (kinds.h): 0 deg = top to bottom, clockwise.
    final rad = widget.angle * math.pi / 180;
    final dir = Offset(-math.sin(rad), math.cos(rad));
    return (c, c + dir * r);
  }

  void _dragTo(InspectorValues doc, Size s, Offset pos) {
    final (c, _) = _handlePoints(s);
    final d = pos - c;
    if (_canDragAngle) {
      if (d.distance < 3) return;
      final deg = (math.atan2(-d.dx, d.dy) * 180 / math.pi).roundToDouble();
      doc.set(
        InspectorKey.value('gradient_angle'),
        widget.angleParam!.typed(deg),
      );
    } else if (_canDragRadius) {
      final rect = _plateRect(s);
      final maxR = rect.width * 0.34;
      final next = (d.distance / maxR * 4.0).clamp(0.1, 4.0);
      doc.set(
        InspectorKey.value('gradient_scale'),
        widget.scaleParam!.typed(next),
      );
    }
  }

  void _cycleGradientMode(InspectorValues doc) {
    final opts = widget.gradOptions;
    if (opts.length < 2) return;
    // Include every mode (including "none") so users can always return to a solid fill.
    final next = (widget.gradIndex + 1) % opts.length;
    doc.set(InspectorKey.value('gradient'), next.toDouble());
  }

  void _cycleSpread(InspectorValues doc) {
    final opts = widget.spreadOptions;
    if (opts.length < 2) return;
    final next = (widget.spreadIndex + 1) % opts.length;
    doc.set(InspectorKey.value('gradient_spread'), next.toDouble());
  }

  void _openColors(InspectorValues doc) =>
      openPanelLink(doc, InspectorKey.value('fill'), LinkTo.colors);

  static String _cap(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final modeLabel = _cap(
      widget.gradOptions.elementAtOrNull(widget.gradIndex) ??
          (widget.radial ? 'radial' : 'linear'),
    );
    final spreadLabel = _cap(
      widget.spreadOptions.elementAtOrNull(widget.spreadIndex) ?? 'pad',
    );

    return Focus(
      focusNode: _focus,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent &&
            e.logicalKey == LogicalKeyboardKey.escape &&
            _dragging) {
          _finishDrag(cancel: true);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: SizedBox(
        width: widget.width,
        height: widget.height ?? FillPreview.gradientSize,
        child: LayoutBuilder(
          builder: (context, box) {
            final h = widget.height ?? FillPreview.gradientSize;
            final size = Size(widget.width ?? box.maxWidth, h);
            final (_, handle) = _handlePoints(size);
            return Stack(
              children: [
                MouseRegion(
                  cursor: _dragging
                      ? SystemMouseCursors.grabbing
                      : (_hoverHandle
                            ? SystemMouseCursors.grab
                            : SystemMouseCursors.click),
                  onHover: (e) {
                    final near =
                        _canDragHandle &&
                        (e.localPosition - handle).distance <= 14;
                    if (near != _hoverHandle) {
                      setState(() => _hoverHandle = near);
                    }
                  },
                  onExit: (_) {
                    if (_hoverHandle) setState(() => _hoverHandle = false);
                  },
                  child: Listener(
                    onPointerDown: (e) {
                      if (e.buttons != kPrimaryButton) return;
                      _down = e.localPosition;
                      if (_canDragHandle &&
                          (e.localPosition - handle).distance <= 16) {
                        _focus.requestFocus();
                        _dragDoc = doc;
                        _startAngle = _canDragAngle ? widget.angle : null;
                        _startScale = _canDragRadius ? widget.scale : null;
                        doc.beginGesture();
                        setState(() => _dragging = true);
                      }
                    },
                    onPointerMove: (e) {
                      if (!_dragging) return;
                      _dragTo(doc, size, e.localPosition);
                    },
                    onPointerUp: (e) {
                      final d = _down;
                      _down = null;
                      if (_dragging) {
                        _finishDrag(cancel: false);
                        return;
                      }
                      if (d != null &&
                          (e.localPosition - d).distance < Gestures.dragSlop) {
                        _openColors(doc);
                      }
                    },
                    onPointerCancel: (_) {
                      _down = null;
                      _finishDrag(cancel: true);
                    },
                    child: CustomPaint(
                      key: const ValueKey('fill-preview'),
                      size: size,
                      painter: _FillPreviewPainter(
                        colors: widget.colors,
                        media: widget.media,
                        hasGradient: widget.hasGradient,
                        radial: widget.radial,
                        angle: widget.angle,
                        scale: widget.scale,
                        spread: widget.spreadIndex,
                        strokes: widget.strokes,
                        showHandle: _canDragHandle,
                        lit: _hoverHandle || _dragging,
                        handlePoints: _handlePoints(size),
                      ),
                    ),
                  ),
                ),
                if (widget.showPills &&
                    widget.hasGradient &&
                    widget.gradOptions.length >= 2)
                  Positioned(
                    left: 16,
                    bottom: 15,
                    child: maybeTip(
                      context,
                      'Gradient type ($modeLabel)',
                      WellPill(
                        key: const ValueKey('fill-mode-pill'),
                        label: modeLabel,
                        icon: (c, s, col) =>
                            _drawModeGlyph(c, s, col, radial: widget.radial),
                        onTap: () => _cycleGradientMode(doc),
                      ),
                    ),
                  ),
                if (widget.showPills &&
                    widget.hasGradient &&
                    widget.spreadOptions.length >= 2)
                  Positioned(
                    right: 16,
                    bottom: 15,
                    child: maybeTip(
                      context,
                      'Past end ($spreadLabel)',
                      WellPill(
                        key: const ValueKey('fill-spread-pill'),
                        label: spreadLabel,
                        icon: (c, s, col) => _drawSpreadGlyph(
                          c,
                          s,
                          col,
                          spread: widget.spreadIndex,
                        ),
                        onTap: () => _cycleSpread(doc),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Compact inline pills for Gradient mode (Linear/Radial) and Past end (Pad/Reflect/Repeat),
/// placed beside the square gradient preview instead of covering it.
class FillGradientPills extends StatelessWidget {
  const FillGradientPills({
    super.key,
    required this.doc,
    required this.gradIndex,
    required this.gradOptions,
    required this.radial,
    required this.spreadIndex,
    required this.spreadOptions,
  });

  final InspectorValues doc;
  final int gradIndex;
  final List<String> gradOptions;
  final bool radial;
  final int spreadIndex;
  final List<String> spreadOptions;

  static String _cap(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  @override
  Widget build(BuildContext context) {
    final modeLabel = _cap(
      gradOptions.elementAtOrNull(gradIndex) ?? (radial ? 'radial' : 'linear'),
    );
    final spreadLabel = _cap(
      spreadOptions.elementAtOrNull(spreadIndex) ?? 'pad',
    );
    return Row(
      children: [
        if (gradOptions.length >= 2)
          maybeTip(
            context,
            'Gradient type ($modeLabel)',
            WellPill(
              key: const ValueKey('fill-mode-pill'),
              label: modeLabel,
              icon: (c, s, col) => _drawModeGlyph(c, s, col, radial: radial),
              onTap: () => doc.set(
                InspectorKey.value('gradient'),
                ((gradIndex + 1) % gradOptions.length).toDouble(),
              ),
            ),
          ),
        if (gradOptions.length >= 2 && spreadOptions.length >= 2)
          SizedBox(width: Shape.s(6)),
        if (spreadOptions.length >= 2)
          maybeTip(
            context,
            'Past end ($spreadLabel)',
            WellPill(
              key: const ValueKey('fill-spread-pill'),
              label: spreadLabel,
              icon: (c, s, col) =>
                  _drawSpreadGlyph(c, s, col, spread: spreadIndex),
              onTap: () => doc.set(
                InspectorKey.value('gradient_spread'),
                ((spreadIndex + 1) % spreadOptions.length).toDouble(),
              ),
            ),
          ),
      ],
    );
  }
}

void _drawModeGlyph(Canvas c, Size s, Color col, {required bool radial}) {
  final p = Paint()
    ..color = col
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round;
  if (radial) {
    final center = s.center(Offset.zero);
    c
      ..drawCircle(center, s.width * 0.4, p)
      ..drawCircle(center, 1.5, Paint()..color = col);
  } else {
    c
      ..drawLine(Offset(1.5, s.height - 1.5), Offset(s.width - 1.5, 1.5), p)
      ..drawCircle(Offset(1.5, s.height - 1.5), 1.3, Paint()..color = col)
      ..drawCircle(Offset(s.width - 1.5, 1.5), 1.3, Paint()..color = col);
  }
}

void _drawSpreadGlyph(Canvas c, Size s, Color col, {required int spread}) {
  final p = Paint()
    ..color = col
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  final yMid = s.height * 0.5;
  switch (spread) {
    case 1: // Reflect: mirrored chevron
      c.drawPath(
        Path()
          ..moveTo(1, s.height - 2)
          ..lineTo(s.width * 0.5, 2)
          ..lineTo(s.width - 1, s.height - 2),
        p,
      );
    case 2: // Repeat: tiled parallel strokes
      c
        ..drawLine(Offset(2, s.height - 2), Offset(4.5, 2), p)
        ..drawLine(Offset(5.5, s.height - 2), Offset(8, 2), p);
    default: // Pad: clamped ends
      c
        ..drawLine(Offset(1.5, 2), Offset(1.5, s.height - 2), p)
        ..drawLine(Offset(1.5, yMid), Offset(s.width - 1.5, yMid), p)
        ..drawLine(
          Offset(s.width - 1.5, 2),
          Offset(s.width - 1.5, s.height - 2),
          p,
        );
  }
}

class _FillPreviewPainter extends CustomPainter {
  const _FillPreviewPainter({
    required this.colors,
    required this.media,
    required this.hasGradient,
    required this.radial,
    required this.angle,
    required this.scale,
    required this.spread,
    required this.strokes,
    required this.showHandle,
    required this.lit,
    required this.handlePoints,
  });

  final List<Color> colors;
  final String media;
  final bool hasGradient;
  final bool radial;
  final double angle;
  final double scale;
  final int spread;
  final List<FillPreviewStroke> strokes;
  final bool showHandle;
  final bool lit;
  final (Offset, Offset) handlePoints;

  TileMode get _tileMode => switch (spread) {
    1 => TileMode.mirror,
    2 => TileMode.repeated,
    _ => TileMode.clamp,
  };

  Shader _buildShader(Rect bounds, List<Color> cols) {
    final stretch = scale.clamp(0.15, 4.0);
    // ui.Gradient requires explicit stops whenever there are more than 2 colors.
    final stops = [for (var i = 0; i < cols.length; i++) i / (cols.length - 1)];
    if (radial) {
      final radius = math.max(bounds.width, bounds.height) * 0.45 * stretch;
      return ui.Gradient.radial(bounds.center, radius, cols, stops, _tileMode);
    }
    // True pixel-space direction matching the angle handle.
    final rad = angle * math.pi / 180;
    final dir = Offset(-math.sin(rad), math.cos(rad));
    final halfSpan =
        (dir.dx.abs() * bounds.width + dir.dy.abs() * bounds.height) *
        0.5 *
        stretch;
    return ui.Gradient.linear(
      bounds.center - dir * halfSpan,
      bounds.center + dir * halfSpan,
      cols,
      stops,
      _tileMode,
    );
  }

  Paint _strokePaint(Rect rect, double sw, List<Color> cols) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = sw;
    if (cols.length >= 2) {
      p.shader = _buildShader(rect.inflate(sw / 2), cols);
    } else {
      p.color = cols.firstOrNull ?? Grey.g91;
    }
    return p;
  }

  @override
  void paint(Canvas c, Size s) {
    drawWell(c, s);
    final plate = _FillPreviewState._plateRect(s);
    final baseRadius = math.min(5.0, plate.shortestSide * 0.22);
    final rrect = RRect.fromRectAndRadius(plate, Radius.circular(baseRadius));

    // Checkerboard under transparent / empty fills.
    c.save();
    c.clipRRect(rrect);
    const cell = 6.0;
    final dark = Paint()..color = Grey.g10;
    final light = Paint()..color = Grey.g15;
    c.drawRect(plate, dark);
    for (var y = plate.top, row = 0; y < plate.bottom; y += cell, row++) {
      for (var x = plate.left, col = 0; x < plate.right; x += cell, col++) {
        if ((row + col).isEven) {
          c.drawRect(Rect.fromLTWH(x, y, cell, cell), light);
        }
      }
    }

    // Fill body: media, gradient, or solid.
    if (media.isNotEmpty) {
      c.drawRect(plate, Paint()..color = Grey.g20);
      if (plate.width >= 36) {
        final name = media.split('/').last;
        final tp = TextPainter(
          text: TextSpan(text: name, style: TextStyles.micro(Grey.g91)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: plate.width - 8);
        tp.paint(c, plate.center - Offset(tp.width / 2, tp.height / 2));
      }
    } else if (colors.length >= 2 && hasGradient) {
      c.drawRect(plate, Paint()..shader = _buildShader(plate, colors));
    } else if (colors.isNotEmpty) {
      c.drawRect(plate, Paint()..color = colors.first);
    }
    c.restore();

    // Stacked strokes drawn at their true alignment (outside / center / inside)
    // with solid or gradient stroke paint.
    final active = [
      for (final st in strokes)
        if (st.width > 0) st,
    ];
    if (active.isEmpty) {
      c.drawRRect(
        rrect,
        Paint()
          ..color = lit ? Accent.fill : Grey.g26
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    } else {
      var outOffset = 0.0;
      var inOffset = 0.0;
      for (final st in active) {
        final sw = (st.width * 0.45).clamp(1.4, 4.5);
        final Rect rect;
        final double radius;
        if (st.align > 0) {
          final reach = outOffset + sw / 2;
          if (reach > 8.5) continue;
          rect = plate.inflate(reach);
          radius = baseRadius + reach;
          outOffset += sw;
        } else if (st.align < 0) {
          final inset = inOffset + sw / 2;
          rect = plate.deflate(inset);
          if (rect.width <= 4 || rect.height <= 4) continue;
          radius = math.max(1.5, baseRadius - inset);
          inOffset += sw;
        } else {
          rect = plate;
          radius = baseRadius;
        }
        c.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(radius)),
          _strokePaint(rect, sw, st.colors),
        );
      }
    }

    // Direct-manipulation angle (linear) or radius (radial) handle.
    if (showHandle) {
      final (center, handle) = handlePoints;
      final ink = lit ? Accent.fill : Grey.g95;
      c.drawLine(
        center,
        handle,
        Paint()
          ..color = Grey.g07.withValues(alpha: 0.55)
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
      c.drawLine(
        center,
        handle,
        Paint()
          ..color = ink
          ..strokeWidth = 1.5
          ..strokeCap = StrokeCap.round,
      );
      c.drawCircle(
        center,
        2.6,
        Paint()..color = Grey.g07.withValues(alpha: 0.7),
      );
      c.drawCircle(center, 1.8, Paint()..color = ink);
      c.drawCircle(
        handle,
        lit ? 5.5 : 4.5,
        Paint()..color = Grey.g07.withValues(alpha: 0.75),
      );
      c.drawCircle(handle, lit ? 4.2 : 3.2, Paint()..color = ink);
    }
  }

  @override
  bool shouldRepaint(_FillPreviewPainter o) =>
      o.media != media ||
      o.hasGradient != hasGradient ||
      o.radial != radial ||
      o.angle != angle ||
      o.scale != scale ||
      o.spread != spread ||
      o.showHandle != showHandle ||
      o.lit != lit ||
      o.colors.length != colors.length ||
      o.strokes.length != strokes.length ||
      !_sameColors(o.colors, colors) ||
      !_sameStrokes(o.strokes, strokes);
}

bool _sameColors(List<Color> a, List<Color> b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _sameStrokes(List<FillPreviewStroke> a, List<FillPreviewStroke> b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i].width != b[i].width ||
        a[i].align != b[i].align ||
        a[i].colors.length != b[i].colors.length ||
        !_sameColors(a[i].colors, b[i].colors)) {
      return false;
    }
  }
  return true;
}
