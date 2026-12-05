import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/parameter_grid.dart'
    show Swatch, parseColorTokens;
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/media.dart' show glyph;
import 'package:motolii/widgets/number_field.dart' show blockValue;

/// Routes the inspector to [to]'s shelf aimed at parameter [id].
void openPanelLink(InspectorValues doc, String id, LinkTo to) {
  doc.strings['route.at'] = id;
  doc.str('route', to.route);
}

/// The panels that own lists of choices, such as fonts and colours.
/// The Inspector shows the current choice and links to the panel. It never holds the list itself.
enum LinkTo {
  fonts('Browser', 'Fonts'),
  colors('Browser', 'Colors'),
  media('Browser', 'Media');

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
        height: Shape.z(18),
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
                if (showShelf) ...[
                  SizedBox(width: Shape.s(4)),
                  Text(
                    to.shelf,
                    maxLines: 1,
                    style: TextStyles.micro(h ? Grey.g95 : Grey.g56),
                  ),
                ],
                SizedBox(width: Shape.s(3)),
                glyph(
                  7,
                  (c, s) => _drawLinkArrow(c, s, h ? Grey.g95 : Grey.g56),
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
    this.trailingHint = false,
    this.showSwatch = true,
    this.summaryWidth,
  });

  final InspectorValues doc;
  final String id;
  final String raw;
  final String? label;
  final bool trailingHint;
  final bool showSwatch;
  final double? summaryWidth;

  @override
  Widget build(BuildContext context) {
    final rampHex = parseColorTokens(raw);
    final summary = rampHex.length > 1
        ? '${rampHex.length} colors'
        : (rampHex.isNotEmpty ? rampHex.first.toUpperCase() : '—');
    final swatch = Swatch(
      rampHex.isNotEmpty ? rampHex.first : null,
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
                Expanded(
                  child: Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.value(hot ? Grey.g95 : Grey.g91),
                  ),
                ),
                Text(
                  'Colors ↗',
                  style: TextStyles.micro(hot ? Grey.g91 : Grey.g44),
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
              width: summaryWidth ?? Shape.z(60),
              child: Text(
                summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.value(hot ? Grey.g95 : Grey.g76),
              ),
            ),
          ],
        );
      },
    );
  }
}
