// The header of a section inside a shelf.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

/// A section header inside a shelf body: a hue swatch, the title, an optional count, and an optional fold chevron.
class ShelfSection extends StatelessWidget {
  const ShelfSection(
    this.title, {
    super.key,
    this.count,
    this.hue,
    this.folded,
    this.onTap,
    this.trailing,
  });
  final String title;
  final int? count;
  final Color? hue;
  final bool? folded;
  final VoidCallback? onTap;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
    builder: (context, h) => Container(
      height: Shape.z(22),
      color: h && onTap != null ? WindowTokens.card : null,
      padding: EdgeInsets.symmetric(horizontal: WindowTokens.inset),
      child: Row(
        children: [
          if (folded != null) ...[
            AnimatedRotation(
              turns: folded! ? 0 : .25,
              duration: Motion.dur,
              curve: Motion.ease,
              child: Glyph(
                AppGlyphs.chevron,
                size: Shape.z(8),
                color: Grey.g63,
              ),
            ),
            SizedBox(width: Shape.s(6)),
          ],
          Container(
            width: Shape.z(6),
            height: Shape.z(6),
            decoration: BoxDecoration(
              color: hue ?? Grey.g56,
              borderRadius: Shape.round(2),
            ),
          ),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.label(Grey.g76)
                  .copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          // The trailing widget is scaled down in a narrow shelf, never clipped.
          if (trailing case final w?)
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: w,
                ),
              ),
            ),
          if (count != null)
            Text(
              '$count',
              style: TextStyles.value(Grey.g56)
                  .copyWith(fontSize: TextStyles.px(10)),
            ),
        ],
      ),
    ),
  );
}
