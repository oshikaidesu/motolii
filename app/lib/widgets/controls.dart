// Small interactive controls: press, icon button, badge, chip and segmented control.
import 'package:motolii/skin/window_tokens.dart';
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/tip.dart';

/// The app's basic press target.
class Pressable extends StatelessWidget {
  const Pressable({
    super.key,
    required this.builder,
    this.cursor = SystemMouseCursors.click,
    this.onTap,
    this.onPressChange,
    this.tip = '',
    this.keys = '',
  });

  /// Tooltip and keyboard shortcut.
  final String tip, keys;

  /// Builds the child. The bool is true while hovered or keyboard-focused.
  final Widget Function(BuildContext, bool) builder;
  final MouseCursor cursor;

  final VoidCallback? onTap;
  final ValueChanged<bool>? onPressChange;
  @override
  Widget build(BuildContext context) {
    final active = onTap != null || onPressChange != null;
    return Tip(
      tip,
      keys: keys,
      child: NakedButton(
        enabled: active,
        onPressed: onTap ?? (onPressChange != null ? () {} : null),
        onPressChange: onPressChange,
        mouseCursor: active ? cursor : MouseCursor.defer,
        enableFeedback: false,
        builder: (context, st, _) => builder(
          context,
          active && (st.isHovered || st.isFocused || st.isPressed),
        ),
      ),
    );
  }
}

/// A small square button holding one glyph.
class IconPress extends StatelessWidget {
  const IconPress(
    this.glyph, {
    super.key,
    this.onTap,
    this.on = false,
    this.lit = false,
    this.size,
    this.width,
    this.rest,
    this.ink,
    this.tip = '',
    this.keys = '',
  });

  /// Tooltip and keyboard shortcut.
  final String tip, keys;

  /// Builds the glyph in the ink for the current state.
  final Widget Function(Color ink) glyph;
  final VoidCallback? onTap;

  /// [on] shows the selected state. [lit] raises it in grey instead of the accent.
  final bool on, lit;

  /// Side length in design pixels (default 20, scaled).
  final double? size, width;
  final Color? rest, ink;

  @override
  Widget build(BuildContext context) {
    final tile = rest != null;
    final restInk = ink ?? Grey.g63;
    return Pressable(
      onTap: onTap,
      tip: tip,
      keys: keys,
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      builder: (context, h) => AnimatedContainer(
        duration: tile ? Duration.zero : Motion.dur,
        curve: Motion.ease,
        width: width ?? size ?? Shape.z(20),
        height: size ?? Shape.z(20),
        margin: tile ? null : EdgeInsets.only(left: Shape.s(2)),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tile
              ? (on
                    ? WindowTokens.accent
                    : (lit ? Grey.g26 : (h ? WindowTokens.raised : rest)))
              : (on ? WindowTokens.raised : (h ? WindowTokens.card : null)),
          borderRadius: Shape.round(
            tile ? WindowTokens.radius : WindowTokens.chipRadius,
          ),
        ),
        child: glyph(
          tile
              ? (on ? WindowTokens.onAccent : (h || lit ? Grey.g95 : restInk))
              : (on || h ? Grey.g95 : Grey.g63),
        ),
      ),
    );
  }
}

/// A small filled tile holding one mark. With [onTap] it is a button.
class Badge extends StatelessWidget {
  const Badge(
    this.color, {
    super.key,
    this.child,
    this.mark,
    this.size = 20,
    this.radius,
  }) : onTap = null,
       _round = false;

  /// Circle badge, 18 across.
  const Badge.round(
    this.color, {
    super.key,
    required CustomPainter this.mark,
    this.onTap,
  }) : child = null,
       size = 18,
       radius = null,
       _round = true;
  final Color color;
  final Widget? child;

  /// Paints the mark at the full size of the tile, instead of [child].
  final CustomPainter? mark;
  final double size;
  final Radius? radius;
  final VoidCallback? onTap;
  final bool _round;

  @override
  Widget build(BuildContext context) {
    final tile = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.all(
          radius ??
              (_round
                  ? Radius.circular(size / 2)
                  : Shape.r(WindowTokens.chipRadius)),
        ),
      ),
      child: child ?? CustomPaint(size: Size.square(size), painter: mark),
    );
    return onTap == null
        ? tile
        : Pressable(
            cursor: SystemMouseCursors.basic,
            onTap: onTap,
            builder: (_, _) => tile,
          );
  }
}

/// How a [Chip] looks. Heights, paddings and the dot are in design pixels, scaled by Shape.
class ChipLook {
  const ChipLook({
    required this.ink,
    required this.text,
    this.height,
    this.padX = 8,
    this.padY = 0,
    this.radius = 5,
    this.center = false,
    this.fill,
    this.hoverFill,
    this.onFill,
    this.hoverInk,
    this.onInk,
    this.edge,
    this.hoverEdge,
    this.onEdge,
    this.leadBar,
    this.onWeight,
    this.edgeWidth = 1,
    this.margin,
    this.cursor,
    this.press = true,
  });
  final Color ink;
  final Color? fill, hoverFill, onFill, hoverInk, onInk;
  final TextStyle Function(Color ink) text;
  final double? height;
  final double padX, padY, radius, edgeWidth;
  final bool center, press;

  /// Border colours for idle, hover, and selected states.
  final Color? edge, hoverEdge, onEdge;

  /// Optional 2px vertical bar on the leading edge for non-clickable subject labels.
  final Color? leadBar;

  /// Font weight override while [Chip.on] is true.
  final FontWeight? onWeight;
  final EdgeInsets? margin;

  final MouseCursor? cursor;

  /// Interactive tool/filter chip: monochrome bordered key, inverted when selected.
  static ChipLook get tool => ChipLook(
    height: 20,
    padX: 8,
    radius: 5,
    fill: WindowTokens.well,
    hoverFill: WindowTokens.raised,
    onFill: Grey.g91,
    ink: Grey.g76,
    hoverInk: Grey.g95,
    onInk: Grey.g07,
    edge: Grey.g26,
    hoverEdge: Grey.g38,
    onEdge: Grey.g91,
    onWeight: FontWeight.w700,
    text: (c) => TextStyles.micro(c).copyWith(fontWeight: FontWeight.w500),
  );

  /// Emphasized action chip: slightly brighter neutral key, paired with a small dot for primary actions.
  static ChipLook get action => ChipLook(
    height: 20,
    padX: 8,
    radius: 5,
    fill: WindowTokens.raised,
    hoverFill: Grey.g26,
    onFill: Grey.g91,
    ink: Grey.g95,
    hoverInk: Grey.g100,
    onInk: Grey.g07,
    edge: Grey.g38,
    hoverEdge: Grey.g56,
    onEdge: Grey.g91,
    onWeight: FontWeight.w700,
    text: (c) => TextStyles.micro(c).copyWith(fontWeight: FontWeight.w600),
  );

  /// Quiet borderless status readout (paired with a colored dot when needed).
  static ChipLook get status => ChipLook(
    height: 20,
    padX: 3,
    ink: Grey.g56,
    press: false,
    text: (c) => TextStyles.micro(c),
  );

  /// A non-pressable readout in a well, 20 high.
  static ChipLook readout({
    required Color ink,
    double size = 10,
    double radius = 5,
    bool mono = true,
  }) => ChipLook(
    height: 20,
    padX: 7,
    radius: radius,
    center: true,
    fill: WindowTokens.well,
    ink: ink,
    press: false,
    text: (c) => mono
        ? TextStyles.value(c).copyWith(fontSize: TextStyles.px(size))
        : TextStyles.micro(c).copyWith(fontWeight: FontWeight.w600),
  );

  /// Non-clickable subject indicator: a 2px vertical bar in [tone] beside clean text.
  static ChipLook flat(Color tone) => ChipLook(
    height: 20,
    padX: 2,
    leadBar: tone,
    ink: Grey.g91,
    press: false,
    text: (c) => TextStyles.micro(c).copyWith(fontWeight: FontWeight.w600),
  );

  /// The dock's tag: borderless colored text (with a subtle scrim when [edge] is set over thumbnails).
  static ChipLook tag(Color? hue, {bool edge = false}) => ChipLook(
    height: edge ? 18 : 16,
    padX: edge ? 6 : 2,
    radius: WindowTokens.chipRadius,
    center: true,
    fill: edge ? Grey.g00.withValues(alpha: 0.58) : null,
    ink: hue ?? WindowTokens.accent,
    press: false,
    text: (c) =>
        TextStyles.micro(c).bold.copyWith(letterSpacing: .5, height: 1.1),
  );

  /// A bare grey word that brightens on hover. No fill, no padding.
  static ChipLook get word => ChipLook(
    padX: 0,
    ink: Grey.g56,
    hoverInk: Grey.g95,
    text: (c) => TextStyles.label(c),
  );

  /// A word on the panel's background, not pressable.
  static ChipLook get said => ChipLook(
    padX: 8,
    padY: 5,
    radius: 12,
    fill: WindowTokens.body,
    ink: Grey.g91,
    margin: EdgeInsets.only(right: Shape.s(6)),
    press: false,
    text: (c) => TextStyles.label(c),
  );

  /// An operation for selected items. Outlined (not filled) when it only shows an existing relation.
  static ChipLook get relate => ChipLook(
    padX: 10,
    padY: 5,
    radius: 12,
    fill: WindowTokens.body,
    onFill: WindowTokens.accent,
    ink: WindowTokens.accent,
    onInk: WindowTokens.onAccent,
    edge: WindowTokens.accent,
    cursor: SystemMouseCursors.basic,
    margin: EdgeInsets.only(right: Shape.s(4)),
    text: (c) => TextStyles.label(c),
  );
}

/// A small chip with a label and an optional dot or glyph.
class Chip extends StatelessWidget {
  const Chip({
    super.key,
    required this.label,
    this.dot,
    this.glyph,
    this.onTap,
    this.on = false,
    this.look,
  });
  final String label;

  final Color? dot;

  final Widget Function(Color ink)? glyph;
  final VoidCallback? onTap;
  final bool on;
  final ChipLook? look;

  @override
  Widget build(BuildContext context) {
    final l = look ?? ChipLook.tool;
    Widget chip(bool h) {
      final lit = h && onTap != null;
      final ink = on ? l.onInk ?? l.ink : (lit ? l.hoverInk ?? l.ink : l.ink);
      final borderColor = on
          ? l.onEdge
          : (lit ? l.hoverEdge ?? l.edge : l.edge);
      final textStyle = on && l.onWeight != null
          ? l.text(ink).copyWith(fontWeight: l.onWeight)
          : l.text(ink);
      return AnimatedContainer(
        duration: Motion.dur,
        curve: Motion.ease,
        height: l.height == null ? null : Shape.z(l.height!),
        margin: l.margin,
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(l.padX),
          vertical: Shape.s(l.padY),
        ),
        alignment: l.center ? Alignment.center : null,
        decoration: BoxDecoration(
          color: on
              ? l.onFill ?? l.fill
              : (lit ? l.hoverFill ?? l.fill : l.fill),
          border: borderColor != null
              ? Border.all(
                  color: borderColor,
                  width: l.edgeWidth,
                  strokeAlign: BorderSide.strokeAlignInside,
                )
              : null,
          borderRadius: Shape.round(l.radius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (l.leadBar != null) ...[
              Container(
                width: Shape.z(2),
                height: Shape.z(12),
                decoration: BoxDecoration(
                  color: l.leadBar,
                  borderRadius: Shape.round(1),
                ),
              ),
              SizedBox(width: Shape.s(6)),
            ],
            if (dot != null) ...[
              Container(
                width: Shape.z(5),
                height: Shape.z(5),
                decoration: BoxDecoration(
                  color: on ? (l.onInk ?? WindowTokens.onAccent) : dot,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: Shape.s(5)),
            ],
            if (glyph != null)
              glyph!(ink)
            else
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: textStyle,
                ),
              ),
          ],
        ),
      );
    }

    if (!l.press && onTap == null) return chip(false);
    return Pressable(
      onTap: onTap,
      cursor:
          l.cursor ??
          (onTap == null ? MouseCursor.defer : SystemMouseCursors.click),
      builder: (_, h) => chip(h),
    );
  }
}

/// A row of mutually exclusive text options. The option at [index] is selected.
class Segmented extends StatelessWidget {
  const Segmented({
    super.key,
    required this.items,
    required this.index,
    required this.onChanged,
    this.glyphs,
  });
  final List<String> items;
  final int index;
  final ValueChanged<int> onChanged;

  /// A picture for each option, drawn in a 16 x 14 box before its word with the given stroke, so the option reads
  /// by its shape (Transform's flat square, tilted card and cube for 2D, 2.5D and 3D).
  final List<void Function(Canvas c, Paint stroke)>? glyphs;

  // Every selected state uses this one style: a g20 pill with g95 text and a 1 px underline in the selection colour.
  @override
  Widget build(BuildContext context) {
    Widget seg(int i) => NakedToggleOption<int>(
      value: i,
      enableFeedback: false,
      mouseCursor: SystemMouseCursors.click,
      semanticLabel: items[i],
      builder: (context, st, _) {
        final selected = i == index;
        final hot = !selected && (st.isHovered || st.isFocused);
        final fg = selected ? Accent.on : (hot ? Grey.g95 : Grey.g63);
        return AnimatedContainer(
          duration: Motion.dur,
          curve: Motion.ease,
          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? Accent.fill : (hot ? Grey.g15 : null),
            borderRadius: Shape.round(5),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (glyphs?.elementAtOrNull(i) case final g?) ...[
                  CustomPaint(
                    size: const Size(16, 14),
                    painter: _StrokeGlyph(g, fg),
                  ),
                  SizedBox(width: Shape.s(6)),
                ],
                Text(
                  items[i].toUpperCase(),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyles.micro(fg).copyWith(letterSpacing: .4),
                ),
              ],
            ),
          ),
        );
      },
    );
    return NakedToggleGroup<int>(
      selectedValue: index,
      onChanged: (v) => v == null ? null : onChanged(v),
      child: Container(
        height: Shape.z(26),
        padding: EdgeInsets.all(Shape.s(2)),
        decoration: BoxDecoration(
          color: Grey.g07,
          borderRadius: Shape.round(7),
        ),
        child: Flex(
          direction: Axis.horizontal,
          mainAxisSize: MainAxisSize.max,
          children: [
            for (var i = 0; i < items.length; i++) Expanded(child: seg(i)),
          ],
        ),
      ),
    );
  }
}

class _StrokeGlyph extends CustomPainter {
  const _StrokeGlyph(this.draw, this.ink);
  final void Function(Canvas c, Paint stroke) draw;
  final Color ink;
  @override
  void paint(Canvas c, Size s) => draw(
    c,
    Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round,
  );
  @override
  bool shouldRepaint(_StrokeGlyph o) => o.ink != ink || o.draw != draw;
}
