// How a number field looks, kept out of the field's own file to avoid an import cycle.
// The field's file is imported by the inspector, and the inspector is imported by the forms, so the field cannot import
// the forms. Instead the forms call [bindNumber] when they load.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';

/// Everything a form needs to draw one number field.
class NumberSpec {
  const NumberSpec({
    required this.value,
    required this.width,
    required this.height,
    required this.fillColor,
    required this.borderColor,
    required this.rangeColor,
    this.editor,
    this.lead,
    this.glyph,
    this.caption,
    this.fill,
    this.baseFill,
    this.modColor,
    this.zeroAt = 0,
    this.bipolar = false,
    this.editing = false,
    this.glyphTall = false,
    this.hot = false,
    this.live = false,
    this.keyDot,
    this.keyEmpty = false,
    this.pad = 8,
    this.glyphBox = 22,
    this.inline = false,
  });

  /// The number as text, when it is not being typed.
  final Widget value;

  /// The text field shown while the user types. The field owns it; a form only places it.
  final Widget? editor;
  final Widget? lead, glyph;
  final String? caption;
  final double width, height, pad, glyphBox, zeroAt;

  /// Position of the range mark from 0 to 1 along a bounded field. Null means the field has no range, so no mark is drawn.
  final double? fill;

  /// Pre-signal Base(t) position from 0 to 1 when a signal pipe modulates this field.
  final double? baseFill;
  final bool bipolar, editing, glyphTall, hot, live;
  final Color fillColor, borderColor, rangeColor;
  final Color? keyDot, modColor;

  /// Draws the keyframe mark hollow: the property can be keyframed but has no keyframe here.
  /// This follows Alight Motion's empty diamond beside a value.
  final bool keyEmpty;

  /// Lays out the caption and the number in one row with no frame: the caption first, the number at the right.
  /// Used for the small numbers in a tool panel.
  final bool inline;
}

/// A keyframe mark for a value: a diamond
/// Filled means a keyframe at this time, faint means keyframes at other times, and [empty] means none yet.
/// When the user presses it, the field adds a keyframe there (see lib/widgets/primitives/number_field_state.dart).
Widget keyDiamond(Color colour, {bool empty = false}) => Transform.rotate(
  angle: math.pi / 4,
  child: Container(
    width: Shape.z(6.5),
    height: Shape.z(6.5),
    decoration: BoxDecoration(
      color: empty ? null : colour,
      border: empty ? Border.all(color: colour, width: 1.1) : null,
    ),
  ),
);

typedef NumberPaint = Widget Function(BuildContext context, NumberSpec spec);

NumberPaint _paint = usualNumber;

/// Installs a form's [Forms.number] when the forms library loads.
void bindNumber(NumberPaint paint) => _paint = paint;

Widget paintNumber(BuildContext context, NumberSpec spec) =>
    _paint(context, spec);

/// The app's default number field: a filled well with the range mark along the bottom.
Widget usualNumber(BuildContext context, NumberSpec n) {
  final shown = n.editing && n.editor != null ? n.editor! : n.value;
  return Container(
    height: n.height,
    decoration: BoxDecoration(
      color: n.fillColor,
      borderRadius: Shape.round(6),
      border: n.inline ? null : Border.all(color: n.borderColor),
    ),
    child: ClipRRect(
      borderRadius: Shape.round(5),
      child: Stack(
        children: [
          if (n.fill != null && n.baseFill != null) ...[
            // Quiet two-layer track: steady Base(t) fill + live ΣMod excursion + 4px Base tick.
            Positioned(
              left: n.bipolar
                  ? (n.width - 2) *
                        (n.baseFill! < n.zeroAt ? n.baseFill! : n.zeroAt)
                  : 0,
              bottom: 0,
              height: Shape.z(2),
              width: n.bipolar
                  ? math.max(1, (n.width - 2) * (n.baseFill! - n.zeroAt).abs())
                  : (n.width - 2) * n.baseFill!,
              child: ColoredBox(color: n.rangeColor),
            ),
            if ((n.fill! - n.baseFill!).abs() > 1e-4)
              Positioned(
                left: (n.width - 2) * math.min(n.baseFill!, n.fill!),
                bottom: 0,
                height: Shape.z(2),
                width: math.max(
                  1.5,
                  (n.width - 2) * (n.fill! - n.baseFill!).abs(),
                ),
                child: ColoredBox(color: n.modColor ?? Accent.fill),
              ),
            Positioned(
              left: ((n.width - 2) * n.baseFill! - 0.75).clamp(
                0.0,
                math.max(0.0, n.width - 3.5),
              ),
              bottom: 0,
              width: 1.5,
              height: Shape.z(4),
              child: ColoredBox(color: Grey.g95),
            ),
          ] else if (n.fill != null && n.bipolar)
            Positioned(
              left: (n.width - 2) * (n.fill! < n.zeroAt ? n.fill! : n.zeroAt),
              bottom: 0,
              height: Shape.z(2),
              width: math.max(1, (n.width - 2) * (n.fill! - n.zeroAt).abs()),
              child: ColoredBox(color: n.rangeColor),
            )
          else if (n.fill != null)
            Positioned(
              left: 0,
              bottom: 0,
              height: Shape.z(2),
              width: (n.width - 2) * n.fill!,
              child: ColoredBox(color: n.rangeColor),
            ),
          if (n.keyDot != null)
            Positioned(
              bottom: Shape.z(7),
              right: n.pad,
              child: AnimatedOpacity(
                opacity: (!n.keyEmpty || n.hot || n.live || n.editing)
                    ? 1.0
                    : 0.0,
                duration: Motion.durOf(context, Motion.effectsFastDur),
                curve: Motion.curveOf(context, Motion.effectsFastCurve),
                child: keyDiamond(n.keyDot!, empty: n.keyEmpty),
              ),
            ),
          if (n.glyph != null)
            Positioned(
              right: n.glyphTall ? 4 : n.pad - 3,
              top: 4,
              width: n.glyphBox,
              height: n.glyphTall ? null : n.glyphBox,
              bottom: n.glyphTall ? 4 : null,
              child: Center(child: n.glyph),
            ),
          Positioned.fill(
            child: Padding(
              padding: n.inline
                  // An inline field keeps the key mark's room at its right end, so the number never covers it.
                  ? EdgeInsets.fromLTRB(
                      n.pad,
                      0,
                      n.keyDot != null ? n.pad + Shape.z(9) : n.pad,
                      0,
                    )
                  : EdgeInsets.fromLTRB(
                      n.pad,
                      Shape.s(4),
                      n.glyph != null ? n.glyphBox + n.pad : n.pad,
                      Shape.s(5),
                    ),
              child: Flex(
                // A tile is a column, with the caption above the number.
                direction: n.inline ? Axis.horizontal : Axis.vertical,
                crossAxisAlignment: n.inline
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (n.caption != null)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        n.caption!,
                        maxLines: 1,
                        style: n.inline
                            ? TextStyles.label(Grey.g63)
                            : TextStyles.micro(Grey.g63).copyWith(height: 1.1),
                      ),
                    ),
                  if (n.inline)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: shown,
                      ),
                    )
                  else
                    SizedBox(
                      height: Shape.z(18),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: shown,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
