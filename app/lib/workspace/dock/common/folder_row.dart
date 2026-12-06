// A row of a shelf's list: a folder in Media, a place in Effects.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/controls.dart' show Pressable;

/// A list row for the shelves, such as a folder in Media or a place in Effects.
/// [depth] indents the row. [open] shows a chevron (null shows none) and [onToggle] is called when the chevron is clicked.
/// A [glyph] or a [cover] image leads the row, and a [cover] makes the row taller with [sub] under the name.
/// [name] builds the name from the ink and weight the row chooses. [field] replaces the name, and [count] is shown at the end.
Widget folderRow({
  Key? key,
  required bool here,
  required AppGlyphs glyph,
  required Widget Function(TextStyle) name,
  VoidCallback? onTap,
  ValueChanged<Offset>? onMenu,
  int depth = 0,
  bool? open,
  VoidCallback? onToggle,
  Color? glyphInk,
  Color? rest,
  bool bold = false,
  int? count,
  Widget? cover,
  String? sub,
  Widget? field,
}) => GestureDetector(
  key: key,
  behavior: HitTestBehavior.opaque,
  onSecondaryTapDown: onMenu == null ? null : (d) => onMenu(d.globalPosition),
  child: Pressable(
    onTap: onTap,
    cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
    builder: (context, h) {
      final ink = here ? Grey.g95 : (rest ?? Grey.g91);
      final mutedInk = here ? Grey.g76 : Grey.g56;
      final style = TextStyles.name(
        ink,
      ).copyWith(fontWeight: bold || here ? FontWeight.w600 : FontWeight.w400);
      final slot = SizedBox(
        width: Shape.z(14),
        height: Shape.z(22),
        child: open == null
            ? null
            : Center(
                child: AnimatedRotation(
                  turns: open ? .25 : 0,
                  duration: Motion.spatialFastDur,
                  curve: Motion.spatialCurve,
                  child: Glyph(
                    AppGlyphs.chevron,
                    size: Shape.z(7),
                    color: here ? Grey.g91 : Grey.g63,
                  ),
                ),
              ),
      );
      return AnimatedContainer(
        duration: Motion.effectsDur,
        curve: Motion.effectsCurve,
        height: Shape.z(cover == null ? 24 : 36),
        padding: EdgeInsets.only(
          left: Shape.s(4) + depth * Shape.s(12.0),
          right: WindowTokens.inset,
        ),
        decoration: BoxDecoration(
          color: here
              ? WindowTokens.raised
              : (h ? WindowTokens.card : WindowTokens.body),
          border: here
              ? Border(left: BorderSide(color: WindowTokens.accent, width: 2))
              : null,
        ),
        child: Row(
          children: [
            onToggle == null
                ? slot
                : Pressable(
                    cursor: MouseCursor.defer,
                    onTap: onToggle,
                    builder: (_, _) => slot,
                  ),
            if (cover != null)
              SizedBox.square(dimension: Shape.z(28), child: cover)
            else
              Glyph(
                glyph,
                size: Shape.z(12),
                color: here ? WindowTokens.accentInk : glyphInk ?? Grey.g63,
              ),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child:
                  field ??
                  (cover == null
                      ? name(style)
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            name(style),
                            Text(
                              sub ?? '',
                              maxLines: 1,
                              style: TextStyles.micro(mutedInk),
                            ),
                          ],
                        )),
            ),
            if (count != null && cover == null)
              Text(
                '$count',
                style: TextStyles.value(mutedInk)
                    .copyWith(fontSize: TextStyles.px(10)),
              ),
          ],
        ),
      );
    },
  ),
);
