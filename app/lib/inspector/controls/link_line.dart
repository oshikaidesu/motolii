import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/parameter_grid.dart'
    show Swatch, parseColorTokens;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/hex_color.dart' show colorOfHex;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/primitives/number_field.dart' show blockValue;

/// Routes the inspector to [to]'s shelf aimed at parameter [id].
void openPanelLink(InspectorValues doc, String id, LinkTo to) {
  doc.strings[InspectorRoute.aimKey] = id;
  doc.str(InspectorRoute.pathKey, to.route);
}

/// The panels that own lists of choices, such as fonts and colours.
/// The Inspector shows the current choice and links to the panel. It never holds the list itself.
enum LinkTo {
  fonts('Browser', 'Fonts'),
  colors('Browser', 'Colors'),
  media('Browser', 'Media'),
  depth('Depth', 'Depth');

  const LinkTo(this.panel, this.shelf);
  final String panel, shelf;
  String get route => panel == shelf ? panel : '$panel › $shelf';
}

/// The value line of a block tile whose value is chosen in another panel: the value, then where to choose it.
class LinkLine extends StatelessWidget {
  const LinkLine({
    super.key,
    required this.to,
    required this.value,
    required this.id,
  });
  final LinkTo to;
  final String value, id;
  @override
  Widget build(BuildContext context) {
    final x = InspectorScope.of(context);
    return Pressable(
      key: ValueKey('link:${to.name}:$id'),
      onTap: () => openPanelLink(x.doc, id, to),
      builder: (_, h) => SizedBox(
        height: Shape.z(20),
        child: LayoutBuilder(
          builder: (_, box) {
            // In a narrow tile with a full value (like #FF4880), drop the shelf word so the value is not truncated.
            final showShelf = value.length <= 3 || box.maxWidth >= Shape.z(130);
            return Row(
              children: [
                Expanded(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: blockValue(Grey.g95),
                  ),
                ),
                if (h && showShelf) ...[
                  SizedBox(width: Shape.s(4)),
                  Text(
                    to.shelf,
                    maxLines: 1,
                    style: TextStyles.micro(Grey.g95),
                  ),
                ],
                SizedBox(width: Shape.s(3)),
                glyph(
                  7,
                  (c, s) => _drawLinkArrow(c, s, h ? Grey.g95 : Grey.g44),
                  h,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

void _drawLinkArrow(Canvas canvas, Size s, Color c) {
  final p = Paint()
    ..color = c
    ..strokeWidth = 1.3
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  canvas
    ..drawLine(Offset(1, s.height - 1), Offset(s.width - 1, 1), p)
    ..drawPath(
      Path()
        ..moveTo(s.width * .35, 1)
        ..lineTo(s.width - 1, 1)
        ..lineTo(s.width - 1, s.height * .65),
      p,
    );
}

/// Compact swatch + hex/ramp summary button that opens the Colors shelf aimed at [id].
/// Used by Fill and Stroke rows so swatch, summary, key, and routing live in one place.
class ColorLink extends StatelessWidget {
  const ColorLink({
    super.key,
    required this.doc,
    required this.id,
    required this.raw,
    this.label,
    this.emptyText,
    this.trailingHint = false,
    this.showSwatch = true,
    this.fillBar = false,
  });

  final InspectorValues doc;
  final String id;
  final String raw;
  final String? label;
  final String? emptyText;
  final bool trailingHint;
  final bool showSwatch;
  final bool fillBar;

  @override
  Widget build(BuildContext context) {
    final isMixed = doc.layer.mixed.contains(id);
    final lower = raw.trim().toLowerCase();
    final isNone = !isMixed && lower == 'none';
    final isBehind = !isMixed && lower == 'behind';
    final rampHex = (isMixed || isNone || isBehind)
        ? const <String>[]
        : parseColorTokens(raw);
    final hasColor = rampHex.isNotEmpty;
    final summary = isMixed
        ? 'Mixed'
        : (isBehind
              ? 'Copy BG'
              : (isNone
                    ? 'Transparent'
                    : (rampHex.length > 1
                          ? '${rampHex.length} colors'
                          : (hasColor
                                ? rampHex.first.toUpperCase()
                                : (emptyText ?? '—')))));
    final swatch = Swatch(
      hasColor ? rampHex.first : null,
      ramp: rampHex.length > 1 ? rampHex : null,
    );
    return Pressable(
      key: ValueKey('link:colors:$id'),
      onTap: () => openPanelLink(doc, id, LinkTo.colors),
      builder: (_, hot) {
        if (trailingHint) {
          return Container(
            height: Shape.z(32),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
            decoration: BoxDecoration(
              color: hot ? Grey.g15 : Grey.g10,
              borderRadius: Shape.round(6),
            ),
            child: Row(
              children: [
                if (showSwatch) swatch,
                if (label != null) ...[
                  if (showSwatch) SizedBox(width: Shape.s(8)),
                  Text(label!, style: TextStyles.label(Grey.g56)),
                ],
                if (showSwatch || label != null) SizedBox(width: Shape.s(8)),
                if (fillBar) ...[
                  Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.value(
                      (isMixed || isNone)
                          ? Grey.g56
                          : (hot ? Grey.g95 : Grey.g91),
                    ).copyWith(fontStyle: isMixed ? FontStyle.italic : null),
                  ),
                  SizedBox(width: Shape.s(8)),
                  Expanded(
                    child: _InlineFillSwatchBar(
                      raw: isMixed ? '' : raw,
                      isNone: isNone,
                      isBehind: isBehind,
                      hot: hot,
                    ),
                  ),
                  SizedBox(width: Shape.s(8)),
                ] else
                  Expanded(
                    child: Text(
                      summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.value(
                        (isMixed || isNone)
                            ? Grey.g56
                            : (hot ? Grey.g95 : Grey.g91),
                      ).copyWith(fontStyle: isMixed ? FontStyle.italic : null),
                    ),
                  ),
                AnimatedSize(
                  duration: Motion.durOf(context, Motion.spatialFastDur),
                  curve: Motion.curveOf(context, Motion.spatialFastCurve),
                  alignment: Alignment.centerRight,
                  child: hot
                      ? Padding(
                          padding: EdgeInsets.only(right: Shape.s(4)),
                          child: Text(
                            'Colors',
                            maxLines: 1,
                            style: TextStyles.micro(Grey.g91),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                glyph(
                  7,
                  (c, s) => _drawLinkArrow(c, s, hot ? Grey.g95 : Grey.g44),
                  hot,
                ),
              ],
            ),
          );
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            swatch,
            SizedBox(width: Shape.s(6)),
            SizedBox(
              width: Shape.z(60),
              child: Text(
                summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: isMixed
                    ? TextStyles.label(Grey.g56)
                          .copyWith(fontStyle: FontStyle.italic)
                    : (hasColor
                          ? TextStyles.value(hot ? Grey.g95 : Grey.g76)
                          : TextStyles.label(hot ? Grey.g91 : Grey.g56)),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Live color/gradient/transparent bar filling the inline space inside a Fill row.
class _InlineFillSwatchBar extends StatelessWidget {
  const _InlineFillSwatchBar({
    required this.raw,
    required this.isNone,
    this.isBehind = false,
    required this.hot,
  });

  final String raw;
  final bool isNone;
  final bool isBehind;
  final bool hot;

  @override
  Widget build(BuildContext context) {
    final ramp = (isNone || isBehind)
        ? const <String>[]
        : parseColorTokens(raw);
    final colors = [for (final h in ramp) ?colorOfHex(h)];
    return ClipRRect(
      borderRadius: Shape.round(4),
      child: SizedBox(
        height: Shape.z(18),
        child: CustomPaint(
          painter: _FillBarPainter(
            colors: colors,
            isNone: isNone,
            isBehind: isBehind,
            borderColor: hot ? Grey.g56 : Grey.g26,
          ),
        ),
      ),
    );
  }
}

class _FillBarPainter extends CustomPainter {
  const _FillBarPainter({
    required this.colors,
    required this.isNone,
    this.isBehind = false,
    required this.borderColor,
  });

  final List<Color> colors;
  final bool isNone;
  final bool isBehind;
  final Color borderColor;

  @override
  void paint(Canvas c, Size s) {
    final rect = Offset.zero & s;
    const cell = 5.0;
    c.drawRect(rect, Paint()..color = Grey.g10);
    final light = Paint()..color = Grey.g20;
    for (var y = 0.0, r = 0; y < s.height; y += cell, r++) {
      for (var x = 0.0, col = 0; x < s.width; x += cell, col++) {
        if ((r + col).isEven) {
          c.drawRect(Rect.fromLTWH(x, y, cell, cell), light);
        }
      }
    }
    if (!isNone && !isBehind && colors.length >= 2) {
      c.drawRect(
        rect,
        Paint()..shader = LinearGradient(colors: colors).createShader(rect),
      );
    } else if (!isNone && !isBehind && colors.isNotEmpty) {
      c.drawRect(rect, Paint()..color = colors.first);
    } else if (isBehind) {
      // Subtle translucent glass sheen + inner sample frame indicating live backdrop sampling.
      final sheen = Paint()
        ..color = Grey.g95.withValues(alpha: 0.14)
        ..style = PaintingStyle.fill;
      c.drawRect(rect, sheen);
      final line = Paint()
        ..color = Grey.g76.withValues(alpha: 0.55)
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round;
      final cx = s.width * 0.5;
      c
        ..drawLine(Offset(cx - 7, s.height - 4), Offset(cx - 1, 4), line)
        ..drawLine(Offset(cx + 1, s.height - 4), Offset(cx + 7, 4), line);
    } else if (isNone) {
      c.drawLine(
        Offset(2, s.height - 2),
        Offset(s.width - 2, 2),
        Paint()
          ..color = Grey.g56
          ..strokeWidth = 1.2,
      );
    }
    c.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(0.5), const Radius.circular(4)),
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_FillBarPainter o) =>
      o.isNone != isNone ||
      o.isBehind != isBehind ||
      o.borderColor != borderColor ||
      o.colors.length != colors.length ||
      [for (var i = 0; i < colors.length; i++) o.colors[i] == colors[i]]
          .any((same) => !same);
}
