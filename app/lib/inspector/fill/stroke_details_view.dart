// Interactive live stroke dash ruler + geometric Cap/Join silhouette strip for FillBody.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart'
    show parseFillColors;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/two_finger_gestures.dart' show pressingDevices;

/// Pure-visual stroke details panel: live draggable dash ruler + Cap/Join geometry icons + compact numeric row.
class StrokeDetailsView extends StatefulWidget {
  const StrokeDetailsView({
    super.key,
    required this.doc,
    required this.colorId,
    required this.details,
  });

  final InspectorValues doc;
  final String colorId;
  final List<Parameter> details;

  @override
  State<StrokeDetailsView> createState() => _StrokeDetailsViewState();
}

enum _DashGrab { dash, gap, offset }

class _StrokeDetailsViewState extends State<StrokeDetailsView> {
  _DashGrab? _grab;
  double _startX = 0;
  double _startVal = 0;

  Parameter? _find(String suffix) {
    for (final p in widget.details) {
      if (p.id == suffix || p.id.endsWith(':$suffix')) return p;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final capP = _find('cap');
    final joinP = _find('join');
    final dashP = _find('dash');
    final gapP = _find('dash_gap');
    final offsetP = _find('dash_offset');

    final listenables = <Listenable>[
      doc,
      if (capP != null) doc.watch('v_${capP.id}'),
      if (joinP != null) doc.watch('v_${joinP.id}'),
      if (dashP != null) doc.watch('v_${dashP.id}'),
      if (gapP != null) doc.watch('v_${gapP.id}'),
      if (offsetP != null) doc.watch('v_${offsetP.id}'),
    ];

    final numericParams = [?dashP, ?gapP, ?offsetP];

    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final colors = parseFillColors(doc.strings[widget.colorId]);
        final strokeColor = colors.isNotEmpty ? colors.first : Grey.g91;
        final cap = capP == null
            ? 0
            : (doc.get('v_${capP.id}') ?? capP.def).round().clamp(0, 2);
        final join = joinP == null
            ? 0
            : (doc.get('v_${joinP.id}') ?? joinP.def).round().clamp(0, 2);
        final dash = dashP == null
            ? 0.0
            : (doc.get('v_${dashP.id}') ?? dashP.def).clamp(0.0, 100.0);
        final gap = gapP == null
            ? dash
            : (doc.get('v_${gapP.id}') ?? gapP.def).clamp(0.0, 100.0);
        final offset = offsetP == null
            ? 0.0
            : (doc.get('v_${offsetP.id}') ?? offsetP.def).clamp(-100.0, 100.0);

        return Column(
          key: const ValueKey('inspector-stroke-details'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (dashP != null) ...[
              LayoutBuilder(
                builder: (context, box) {
                  final width = box.maxWidth;
                  const scale = 2.0; // px per dash unit on the ruler
                  final dashEndX = (14.0 + math.max(8.0, dash * scale))
                      .clamp(22.0, math.max(24.0, width - 24.0))
                      .toDouble();
                  final gapEndX = (dashEndX + math.max(8.0, gap * scale))
                      .clamp(
                        dashEndX + 12.0,
                        math.max(dashEndX + 12.0, width - 10.0),
                      )
                      .toDouble();
                  return MouseRegion(
                    cursor: SystemMouseCursors.resizeLeftRight,
                    child: GestureDetector(
                      key: const ValueKey('stroke-dash-ruler'),
                      supportedDevices: pressingDevices,
                      behavior: HitTestBehavior.opaque,
                      onHorizontalDragStart: (d) {
                        _startX = d.localPosition.dx;
                        if (dash <= 0.5 ||
                            (d.localPosition.dx - dashEndX).abs() <= 14.0) {
                          _grab = _DashGrab.dash;
                          _startVal = dash;
                        } else if (gapP != null &&
                            (d.localPosition.dx - gapEndX).abs() <= 14.0) {
                          _grab = _DashGrab.gap;
                          _startVal = gap;
                        } else if (offsetP != null) {
                          _grab = _DashGrab.offset;
                          _startVal = offset;
                        } else {
                          _grab = _DashGrab.dash;
                          _startVal = dash;
                        }
                        doc.beginGesture();
                      },
                      onHorizontalDragUpdate: (d) {
                        final dx = (d.localPosition.dx - _startX) / scale;
                        switch (_grab) {
                          case _DashGrab.dash:
                            final next = dashP.typed(
                              (_startVal + dx).clamp(0.0, dashP.max ?? 100.0),
                            );
                            doc.set('v_${dashP.id}', next);
                          case _DashGrab.gap:
                            if (gapP != null) {
                              final next = gapP.typed(
                                (_startVal + dx).clamp(0.0, gapP.max ?? 100.0),
                              );
                              doc.set('v_${gapP.id}', next);
                            }
                          case _DashGrab.offset:
                            if (offsetP != null) {
                              final next = offsetP.typed(
                                (_startVal + dx).clamp(
                                  offsetP.min ?? -100.0,
                                  offsetP.max ?? 100.0,
                                ),
                              );
                              doc.set('v_${offsetP.id}', next);
                            }
                          case null:
                            break;
                        }
                      },
                      onHorizontalDragEnd: (_) {
                        _grab = null;
                        doc.endGesture();
                      },
                      onHorizontalDragCancel: () {
                        _grab = null;
                        doc.endGesture();
                      },
                      child: Container(
                        height: Shape.z(32),
                        decoration: BoxDecoration(
                          color: Grey.g13,
                          borderRadius: Shape.round(6),
                          border: Border.all(color: Grey.g20, width: 0.5),
                        ),
                        child: ClipRRect(
                          borderRadius: Shape.round(5.5),
                          child: CustomPaint(
                            painter: _DashRulerPainter(
                              color: strokeColor,
                              cap: cap,
                              dash: dash,
                              gap: gap,
                              offset: offset,
                              hasGap: gapP != null,
                              scale: scale,
                              dashEndX: dashEndX,
                              gapEndX: gapEndX,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              SizedBox(height: Shape.s(5)),
            ],
            if (capP != null || joinP != null) ...[
              Row(
                children: [
                  if (capP != null)
                    Expanded(
                      child: Row(
                        children: [
                          for (var i = 0; i < 3; i++) ...[
                            if (i > 0) SizedBox(width: Shape.s(2)),
                            Expanded(
                              child: _GeometryIconBtn(
                                key: ValueKey('stroke-cap-$i'),
                                tip: const [
                                  'Butt Cap',
                                  'Round Cap',
                                  'Square Cap',
                                ][i],
                                selected: cap == i,
                                onTap: () =>
                                    doc.set('v_${capP.id}', i.toDouble()),
                                draw: (c, s, ink) => _drawCapIcon(c, s, ink, i),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  if (capP != null && joinP != null)
                    SizedBox(width: Shape.s(8)),
                  if (joinP != null)
                    Expanded(
                      child: Row(
                        children: [
                          for (var i = 0; i < 3; i++) ...[
                            if (i > 0) SizedBox(width: Shape.s(2)),
                            Expanded(
                              child: _GeometryIconBtn(
                                key: ValueKey('stroke-join-$i'),
                                tip: const [
                                  'Miter Join',
                                  'Round Join',
                                  'Bevel Join',
                                ][i],
                                selected: join == i,
                                onTap: () =>
                                    doc.set('v_${joinP.id}', i.toDouble()),
                                draw: (c, s, ink) =>
                                    _drawJoinIcon(c, s, ink, i),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
              SizedBox(height: Shape.s(4)),
            ],
            if (numericParams.isNotEmpty)
              Row(
                children: [
                  for (var i = 0; i < numericParams.length; i++) ...[
                    if (i > 0) SizedBox(width: Shape.s(4)),
                    Expanded(
                      child: InspectorNumberField(
                        numericParams[i],
                        id: 'v_${numericParams[i].id}',
                        caption: numericParams[i].label,
                        compact: true,
                      ),
                    ),
                  ],
                ],
              ),
          ],
        );
      },
    );
  }
}

class _GeometryIconBtn extends StatelessWidget {
  const _GeometryIconBtn({
    super.key,
    required this.tip,
    required this.selected,
    required this.onTap,
    required this.draw,
  });

  final String tip;
  final bool selected;
  final VoidCallback onTap;
  final void Function(Canvas c, Size s, Color ink) draw;

  @override
  Widget build(BuildContext context) => Pressable(
    tip: tip,
    onTap: onTap,
    builder: (_, hot) => AnimatedContainer(
      duration: Motion.effectsDur,
      height: Shape.z(22),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected
            ? Grey.g91
            : (hot ? WindowTokens.raised : WindowTokens.well),
        borderRadius: Shape.round(4),
      ),
      child: CustomPaint(
        size: Size(Shape.z(16), Shape.z(14)),
        painter: _IconDraw(
          draw,
          selected ? Grey.g07 : (hot ? Grey.g95 : Grey.g63),
        ),
      ),
    ),
  );
}

class _IconDraw extends CustomPainter {
  const _IconDraw(this.draw, this.ink);
  final void Function(Canvas, Size, Color) draw;
  final Color ink;
  @override
  void paint(Canvas canvas, Size size) => draw(canvas, size, ink);
  @override
  bool shouldRepaint(_IconDraw old) => old.ink != ink;
}

/// Draws geometric cross-section for Butt (0), Round (1), Square (2) stroke caps.
void _drawCapIcon(Canvas c, Size s, Color ink, int mode) {
  final cy = s.height / 2;
  final endX = s.width * 0.56;
  final stroke = Paint()
    ..color = ink
    ..style = PaintingStyle.stroke
    ..strokeWidth = 5.5
    ..strokeCap = switch (mode) {
      1 => StrokeCap.round,
      2 => StrokeCap.square,
      _ => StrokeCap.butt,
    };
  c.drawLine(Offset(1.5, cy), Offset(endX, cy), stroke);
  // Path endpoint marker contrasting against the stroke body.
  c.drawLine(
    Offset(1.5, cy),
    Offset(endX, cy),
    Paint()
      ..color = Grey.g13.withValues(alpha: 0.7)
      ..strokeWidth = 1.0,
  );
  c.drawCircle(Offset(endX, cy), 1.7, Paint()..color = WindowTokens.accent);
}

/// Draws geometric 90° corner for Miter (0), Round (1), Bevel (2) stroke joins.
void _drawJoinIcon(Canvas c, Size s, Color ink, int mode) {
  final p = Path()
    ..moveTo(3.5, s.height - 2.0)
    ..lineTo(3.5, 4.5)
    ..lineTo(s.width - 2.0, 4.5);
  c.drawPath(
    p,
    Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.6
      ..strokeCap = StrokeCap.butt
      ..strokeJoin = switch (mode) {
        1 => StrokeJoin.round,
        2 => StrokeJoin.bevel,
        _ => StrokeJoin.miter,
      },
  );
  c.drawCircle(
    const Offset(3.5, 4.5),
    1.5,
    Paint()..color = WindowTokens.accent,
  );
}

class _DashRulerPainter extends CustomPainter {
  const _DashRulerPainter({
    required this.color,
    required this.cap,
    required this.dash,
    required this.gap,
    required this.offset,
    required this.hasGap,
    required this.scale,
    required this.dashEndX,
    required this.gapEndX,
  });

  final Color color;
  final int cap;
  final double dash;
  final double gap;
  final double offset;
  final bool hasGap;
  final double scale;
  final double dashEndX;
  final double gapEndX;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height * 0.5;
    // Faint ruler tick marks along top edge.
    final tickPaint = Paint()
      ..color = Grey.g26
      ..strokeWidth = 0.8;
    for (var x = 14.0; x < size.width - 4; x += 12.0) {
      canvas.drawLine(Offset(x, 0), Offset(x, 4.0), tickPaint);
    }

    final strokePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.5
      ..strokeCap = switch (cap) {
        1 => StrokeCap.round,
        2 => StrokeCap.square,
        _ => StrokeCap.butt,
      };

    if (dash <= 0.5) {
      // Solid line with a quiet draggable notch on the left to pull out dashes.
      canvas.drawLine(Offset(10, cy), Offset(size.width - 10, cy), strokePaint);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(dashEndX, cy),
            width: 3.0,
            height: 14.0,
          ),
          const Radius.circular(1.5),
        ),
        Paint()..color = WindowTokens.accent,
      );
      return;
    }

    final dPx = math.max(3.0, dash * scale);
    final gPx = math.max(3.0, (gap <= 0.5 ? dash : gap) * scale);
    final period = dPx + gPx;
    final phase = ((offset * scale) % period + period) % period;
    var x = 14.0 - phase;
    while (x > 14.0) {
      x -= period;
    }
    while (x < size.width + period) {
      final a = x;
      final b = x + dPx;
      if (b > 0 && a < size.width) {
        canvas.drawLine(Offset(a, cy), Offset(b, cy), strokePaint);
      }
      x += period;
    }

    // Direct-drag handle ticks for dash length (accent) and gap length (neutral).
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(dashEndX, cy), width: 2.5, height: 15.0),
        const Radius.circular(1.2),
      ),
      Paint()..color = WindowTokens.accent,
    );
    if (hasGap && gapEndX < size.width - 6) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(gapEndX, cy),
            width: 2.0,
            height: 12.0,
          ),
          const Radius.circular(1.0),
        ),
        Paint()..color = Grey.g76,
      );
    }
  }

  @override
  bool shouldRepaint(_DashRulerPainter old) =>
      old.color != color ||
      old.cap != cap ||
      old.dash != dash ||
      old.gap != gap ||
      old.offset != offset ||
      old.dashEndX != dashEndX ||
      old.gapEndX != gapEndX;
}
