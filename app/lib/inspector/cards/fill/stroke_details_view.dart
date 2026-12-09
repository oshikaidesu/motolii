// Geometric Cap/Join silhouette strip + labeled Dash/Gap/Offset fields for FillBody.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

/// Stroke details panel: geometric Cap/Join icons + labeled Dash/Gap/Offset numeric row.
class StrokeDetailsView extends StatelessWidget {
  const StrokeDetailsView({
    super.key,
    required this.doc,
    required this.colorId,
    required this.details,
  });

  final InspectorValues doc;
  final String colorId;
  final List<Parameter> details;

  Parameter? _find(String suffix) {
    for (final p in details) {
      if (p.id == suffix || p.id.endsWith(':$suffix')) return p;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final capP = _find('cap');
    final joinP = _find('join');
    final dashP = _find('dash');
    final gapP = _find('dash_gap');
    final offsetP = _find('dash_offset');

    final listenables = <Listenable>[
      doc,
      if (capP != null) doc.watch(InspectorKey.value(capP.id)),
      if (joinP != null) doc.watch(InspectorKey.value(joinP.id)),
    ];

    final numericParams = [?dashP, ?gapP, ?offsetP];

    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final cap = capP == null
            ? 0
            : (doc.get(InspectorKey.value(capP.id)) ?? capP.def).round().clamp(
                0,
                2,
              );
        final join = joinP == null
            ? 0
            : (doc.get(InspectorKey.value(joinP.id)) ?? joinP.def)
                  .round()
                  .clamp(0, 2);

        return Column(
          key: const ValueKey('inspector-stroke-details'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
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
                                onTap: () => doc.set(
                                  InspectorKey.value(capP.id),
                                  i.toDouble(),
                                ),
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
                                onTap: () => doc.set(
                                  InspectorKey.value(joinP.id),
                                  i.toDouble(),
                                ),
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
                        id: InspectorKey.value(numericParams[i].id),
                        caption: numericParams[i].label,
                        compact: false,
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
