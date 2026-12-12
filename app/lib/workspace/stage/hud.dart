// The stage's readout pill: the zoom and the pointer's position.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/stage/stage_tokens.dart';

/// The pill at the bottom-left of the viewport: the zoom and the pointer position in composition pixels.
class Hud extends StatelessWidget {
  const Hud({super.key, required this.scale, required this.cursor});
  final double scale;
  final ValueNotifier<Offset?> cursor;
  @override
  Widget build(BuildContext context) => Container(
    height: StageTokens.hud,
    padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
    decoration: BoxDecoration(
      color: WindowTokens.card,
      borderRadius: Shape.round(WindowTokens.radius),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('${(scale * 100).round()}%', style: TextStyles.value(Grey.g95)),
        ValueListenableBuilder<Offset?>(
          valueListenable: cursor,
          builder: (_, p, _) {
            if (p == null) return const SizedBox.shrink();
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 1,
                  height: Shape.z(10),
                  margin: EdgeInsets.symmetric(horizontal: Shape.s(8)),
                  color: WindowTokens.line,
                ),
                for (final (l, n) in [('X ', p.dx), ('Y ', p.dy)]) ...[
                  Text(l, style: TextStyles.micro(Grey.g56)),
                  ConstrainedBox(
                    constraints: BoxConstraints(minWidth: Shape.z(36)),
                    child: Text(
                      '${n.round()}',
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyles.value(Grey.g91).copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ],
    ),
  );
}
