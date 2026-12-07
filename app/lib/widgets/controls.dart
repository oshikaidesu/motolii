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
    this.tactile = false,
    this.tip = '',
    this.keys = '',
  });

  /// Tooltip and keyboard shortcut.
  final String tip, keys;

  /// Builds the child. The bool is true while hovered or keyboard-focused.
  final Widget Function(BuildContext, bool) builder;
  final MouseCursor cursor;

  /// When true, applies a subtle `Motion.pressScale` compression while pressed.
  final bool tactile;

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
        builder: (context, st, _) {
          final body = builder(
            context,
            active && (st.isHovered || st.isFocused || st.isPressed),
          );
          if (!tactile || !active) return body;
          return AnimatedScale(
            scale: st.isPressed ? Motion.pressScale : 1.0,
            duration: Motion.spatialFastDur,
            curve: Motion.spatialCurve,
            child: body,
          );
        },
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
    final active = onTap != null;
    return Tip(
      tip,
      keys: keys,
      child: NakedButton(
        enabled: active,
        onPressed: onTap,
        mouseCursor: active ? SystemMouseCursors.click : MouseCursor.defer,
        enableFeedback: false,
        builder: (context, st, _) {
          final h = active && (st.isHovered || st.isFocused);
          final down = active && st.isPressed;
          final body = AnimatedContainer(
            duration: tile || down ? Duration.zero : Motion.dur,
            curve: Motion.ease,
            width: width ?? size ?? Shape.z(20),
            height: size ?? Shape.z(20),
            margin: tile ? null : EdgeInsets.only(left: Shape.s(2)),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tile
                  ? (on
                        ? WindowTokens.accent
                        : down
                        ? WindowTokens.well
                        : (lit ? Grey.g26 : (h ? WindowTokens.raised : rest)))
                  : (on
                        ? WindowTokens.raised
                        : down
                        ? WindowTokens.well
                        : (h ? WindowTokens.card : null)),
              borderRadius: Shape.round(
                tile ? WindowTokens.radius : WindowTokens.chipRadius,
              ),
            ),
            child: glyph(
              tile
                  ? (on
                        ? WindowTokens.onAccent
                        : (h || lit ? Grey.g95 : restInk))
                  : (on || h ? Grey.g95 : Grey.g63),
            ),
          );
          if (!active) return body;
          return AnimatedScale(
            scale: down ? Motion.pressScale : 1.0,
            duration: Motion.spatialFastDur,
            curve: Motion.spatialCurve,
            child: body,
          );
        },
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
    this.pressedFill,
    this.onFill,
    this.hoverInk,
    this.onInk,
    this.edge,
    this.hoverEdge,
    this.onEdge,
    this.bezel = false,
    this.leadBar,
    this.onWeight,
    this.edgeWidth = 1,
    this.margin,
    this.cursor,
    this.press = true,
  });
  final Color ink;
  final Color? fill, hoverFill, pressedFill, onFill, hoverInk, onInk;
  final TextStyle Function(Color ink) text;
  final double? height;
  final double padX, padY, radius, edgeWidth;
  final bool center, press;

  /// Border colours for idle, hover, and selected states.
  final Color? edge, hoverEdge, onEdge;

  /// Subtle macOS push-control optics (0.5px light hairline + grounding micro-shadow) when not selected.
  final bool bezel;

  /// Optional 2px vertical bar on the leading edge for non-clickable subject labels.
  final Color? leadBar;

  /// Font weight override while [Chip.on] is true.
  final FontWeight? onWeight;
  final EdgeInsets? margin;

  final MouseCursor? cursor;

  /// Interactive tool/filter chip: macOS Pro App push bezel, monochrome inverted when selected.
  static ChipLook get tool => ChipLook(
    height: 20,
    padX: 8,
    radius: 5,
    fill: Grey.light ? Grey.g13 : Grey.g20,
    hoverFill: Grey.light ? Grey.g10 : Grey.g26,
    pressedFill: Grey.light ? Grey.g20 : Grey.g15,
    onFill: Grey.g91,
    ink: Grey.g91,
    hoverInk: Grey.g100,
    onInk: Grey.g07,
    bezel: true,
    onWeight: FontWeight.w600,
    text: (c) => TextStyles.micro(c).copyWith(fontWeight: FontWeight.w500),
  );

  /// Emphasized push button for card/toolbar actions (pill geometry separates actions from readouts).
  static ChipLook get action => ChipLook(
    height: 20,
    padX: 11,
    radius: WindowTokens.pillRadius,
    fill: Grey.light ? Grey.g13 : Grey.g26,
    hoverFill: Grey.light ? Grey.g10 : Grey.g38,
    pressedFill: Grey.light ? Grey.g20 : Grey.g20,
    onFill: Grey.g91,
    ink: Grey.g95,
    hoverInk: Grey.g100,
    onInk: Grey.g07,
    bezel: true,
    onWeight: FontWeight.w600,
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

  /// A non-pressable readout in a recessed well, 20 high.
  static ChipLook readout({
    required Color ink,
    double size = 10.5,
    double radius = WindowTokens.wellRadius,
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

  /// An operation for selected items. Full pill geometry; outlined when showing an existing relation.
  static ChipLook get relate => ChipLook(
    padX: 11,
    padY: 5,
    radius: WindowTokens.pillRadius,
    fill: WindowTokens.body,
    onFill: WindowTokens.accent,
    ink: WindowTokens.accentInk,
    onInk: WindowTokens.onAccent,
    edge: Grey.light
        ? WindowTokens.accentInk.withValues(alpha: 0.55)
        : WindowTokens.accent,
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
    Widget chip(bool h, bool pressed) {
      final lit = h && onTap != null;
      final down = pressed && onTap != null;
      final ink = on ? l.onInk ?? l.ink : (lit ? l.hoverInk ?? l.ink : l.ink);
      final useBezel = l.bezel && !on;
      final borderColor = on
          ? l.onEdge
          : (lit ? l.hoverEdge ?? l.edge : l.edge) ??
                (useBezel ? WindowTokens.bezelEdge : null);
      final borderWidth = l.edge == null && useBezel ? 0.5 : l.edgeWidth;
      final bg = on
          ? l.onFill ?? l.fill
          : down
          ? l.pressedFill ?? l.fill
          : (lit ? l.hoverFill ?? l.fill : l.fill);
      final textStyle = on && l.onWeight != null
          ? l.text(ink).copyWith(fontWeight: l.onWeight)
          : l.text(ink);
      final body = AnimatedContainer(
        duration: down ? Duration.zero : Motion.effectsDur,
        curve: Motion.effectsCurve,
        height: l.height == null ? null : Shape.z(l.height!),
        margin: l.margin,
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(l.padX),
          vertical: Shape.s(l.padY),
        ),
        alignment: l.center ? Alignment.center : null,
        decoration: BoxDecoration(
          color: bg,
          border: borderColor != null
              ? Border.all(
                  color: borderColor,
                  width: borderWidth,
                  strokeAlign: BorderSide.strokeAlignInside,
                )
              : null,
          boxShadow: useBezel && !down
              ? [
                  BoxShadow(
                    color: WindowTokens.bezelShadow,
                    offset: const Offset(0, 0.5),
                    blurRadius: Grey.light ? 1.0 : 0.5,
                  ),
                ]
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
      if (onTap == null) return body;
      return AnimatedScale(
        scale: down ? Motion.pressScale : 1.0,
        duration: Motion.spatialFastDur,
        curve: Motion.spatialCurve,
        child: body,
      );
    }

    if (!l.press && onTap == null) return chip(false, false);
    final active = onTap != null;
    return NakedButton(
      enabled: active,
      onPressed: onTap,
      mouseCursor:
          l.cursor ?? (active ? SystemMouseCursors.click : MouseCursor.defer),
      enableFeedback: false,
      builder: (_, st, _) => chip(
        active && (st.isHovered || st.isFocused),
        active && st.isPressed,
      ),
    );
  }
}

/// A row of detent options on a continuous rail.
/// Click snaps to an integer detent; horizontal drag (when [onContinuousChanged]
/// is supplied) slides smoothly between detents (`0.42`) while morphing corners.
class Segmented extends StatefulWidget {
  const Segmented({
    super.key,
    required this.items,
    required this.index,
    required this.onChanged,
    this.continuousValue,
    this.onContinuousChanged,
    this.depth,
    this.glyphs,
    this.glyphOnly = false,
    this.itemKeys,
    this.subtle = false,
    this.compact = false,
    this.expand = true,
    this.previewPressedIndex,
  });
  final List<String> items;
  final int index;
  final ValueChanged<int>? onChanged;

  /// Optional continuous position in `[0, items.length - 1]`. When non-integer,
  /// the sliding pill rests smoothly between detents (`Press = Point, Drag = Line`).
  final double? continuousValue;

  /// Enables horizontal drag scrubbing across detents on the continuous rail.
  final ValueChanged<double>? onContinuousChanged;

  /// Optional on-skin modulation depth span (in detent units, e.g. `+0.65`)
  /// drawn directly along the bottom rail without opening any popup.
  final double? depth;

  /// A picture for each option, drawn in a 16 x 14 box before its word with the given stroke, so the option reads
  /// by its shape (Transform's flat square, tilted card and cube for 2D, 2.5D and 3D).
  final List<void Function(Canvas c, Paint stroke)>? glyphs;

  /// Draw only [glyphs] inside each segment and move [items] into tooltips and semantics.
  final bool glyphOnly;

  /// Optional per-segment keys (for widget tests targeting individual choices).
  final List<Key?>? itemKeys;

  /// Neutral monochrome active segment instead of lime accent fill, for secondary choices.
  final bool subtle;

  /// Tighter 20px height and padding, e.g. inline language switches inside popovers.
  final bool compact;

  /// Whether segments stretch equally across the available width.
  final bool expand;

  /// Optional deterministic pressed-segment index for Golden tests and previews.
  final int? previewPressedIndex;

  @override
  State<Segmented> createState() => _SegmentedState();
}

class _SegmentedState extends State<Segmented> {
  int? _pressed;
  double? _dragValue;

  int? get _activePress => widget.previewPressedIndex ?? _pressed;

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final active =
        widget.onChanged != null || widget.onContinuousChanged != null;
    final outerR = widget.compact ? 6.0 : WindowTokens.controlRadius;
    final innerR = widget.compact ? 4.0 : WindowTokens.innerRadius;
    final barH = Shape.z(widget.compact ? 20 : (widget.subtle ? 24 : 26));
    final pillR = (barH - Shape.s(4)) * 0.5;
    final sliding = widget.expand && items.length > 1;
    final maxIdx = items.isEmpty ? 0 : items.length - 1;
    final safeIdx = items.isEmpty ? 0 : widget.index.clamp(0, maxIdx);
    final rawContinuous =
        (_dragValue ?? widget.continuousValue ?? safeIdx.toDouble()).clamp(
          0.0,
          maxIdx.toDouble(),
        );
    final nearestIdx = rawContinuous.round().clamp(0, maxIdx);
    final betweenFrac = (rawContinuous - nearestIdx).abs();
    final isMorphing = betweenFrac > 0.03;
    final pressedIdx = isMorphing ? null : _activePress;

    // Subtle Pro-App neighbor-squeeze weights: quiet equal split at rest, gentle
    // 1.16× expansion on the pressed segment while neighbors compress symmetrically.
    final weights = <double>[
      for (var i = 0; i < items.length; i++)
        if (pressedIdx == null || items.length < 2)
          1.0
        else if (i == pressedIdx)
          1.16
        else
          1.0 - (0.16 / (items.length - 1)),
    ];
    final totalW = weights.fold<double>(0.0, (a, b) => a + b);
    double centerFracOf(int idx) {
      final start = [for (var i = 0; i < idx; i++) weights[i]]
          .fold<double>(0.0, (a, b) => a + b);
      return totalW > 0 ? (start + weights[idx] * 0.5) / totalW : 0.5;
    }

    final i0 = rawContinuous.floor().clamp(0, maxIdx);
    final i1 = rawContinuous.ceil().clamp(0, maxIdx);
    final tFrac = rawContinuous - i0;
    final selWidthFrac = totalW > 0
        ? (weights[i0] * (1.0 - tFrac) + weights[i1] * tFrac) / totalW
        : 1.0;
    final selCenterFrac =
        centerFracOf(i0) * (1.0 - tFrac) + centerFracOf(i1) * tFrac;
    final selPressed = pressedIdx == nearestIdx;
    // Pill corners soften continuously while pressed or gliding between detents.
    final selRadius = (selPressed || isMorphing) ? pillR : innerR;

    BoxDecoration pillDecor(double radius) => BoxDecoration(
      color: widget.subtle ? (Grey.light ? Grey.g13 : Grey.g26) : Accent.fill,
      border: widget.subtle
          ? Border.all(
              color: Grey.light ? WindowTokens.segmentEdge : Grey.g38,
              width: 0.5,
              strokeAlign: BorderSide.strokeAlignInside,
            )
          : null,
      boxShadow: widget.subtle
          ? [
              BoxShadow(
                color: WindowTokens.segmentShadow,
                offset: const Offset(0, 1),
                blurRadius: 2,
              ),
            ]
          : null,
      borderRadius: Shape.round(radius),
    );

    Widget seg(int i) => Listener(
      onPointerDown: active
          ? (_) {
              if (_pressed != i) setState(() => _pressed = i);
            }
          : null,
      onPointerUp: active
          ? (_) {
              if (_pressed != null) setState(() => _pressed = null);
            }
          : null,
      onPointerCancel: active
          ? (_) {
              if (_pressed != null) setState(() => _pressed = null);
            }
          : null,
      child: NakedToggleOption<int>(
        key: widget.itemKeys?.elementAtOrNull(i),
        value: i,
        enabled: active,
        enableFeedback: false,
        mouseCursor: active ? SystemMouseCursors.click : MouseCursor.defer,
        semanticLabel: items[i],
        builder: (context, st, _) {
          final proximity = (1.0 - (rawContinuous - i).abs()).clamp(0.0, 1.0);
          final selected = !isMorphing && i == nearestIdx;
          final down =
              (active && st.isPressed) || widget.previewPressedIndex == i;
          final hot = active && !selected && (st.isHovered || st.isFocused);
          final baseFg = hot || down
              ? Grey.g95
              : (Grey.light ? Grey.g76 : Grey.g63);
          final selFg = widget.subtle ? Grey.g95 : Accent.on;
          final fg = isMorphing
              ? Color.lerp(baseFg, selFg, proximity)!
              : (selected ? selFg : baseFg);
          final segR = (selected && down)
              ? pillR
              : (down ? innerR + 2.0 : innerR);
          final keepCase = widget.subtle || widget.compact || items.length >= 4;
          final padH = items.length >= 4
              ? Shape.s(4)
              : Shape.s(widget.compact ? 6 : 8);
          final g = widget.glyphs?.elementAtOrNull(i);
          final showText =
              !(widget.glyphOnly && g != null) && items[i].isNotEmpty;
          final tile = AnimatedContainer(
            duration: Motion.spatialFastDur,
            curve: Motion.spatialCurve,
            padding: EdgeInsets.symmetric(horizontal: padH),
            alignment: Alignment.center,
            decoration: (!sliding && selected)
                ? pillDecor(segR)
                : BoxDecoration(
                    color: (!selected && down)
                        ? Grey.g26
                        : (hot ? (Grey.light ? Grey.g20 : Grey.g15) : null),
                    borderRadius: Shape.round(segR),
                  ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (g != null) ...[
                    CustomPaint(
                      size: widget.glyphOnly
                          ? const Size(20, 13)
                          : const Size(15, 13),
                      painter: _StrokeGlyph(g, fg),
                    ),
                    if (showText) SizedBox(width: Shape.s(5)),
                  ],
                  if (showText)
                    Text(
                      keepCase ? items[i] : items[i].toUpperCase(),
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyles.micro(fg).copyWith(
                        letterSpacing: keepCase ? 0 : .35,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                ],
              ),
            ),
          );
          return (widget.glyphOnly && g != null && items[i].isNotEmpty)
              ? Tip(items[i], child: tile)
              : tile;
        },
      ),
    );

    final row = Flex(
      direction: Axis.horizontal,
      mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
      children: [
        for (var i = 0; i < items.length; i++)
          widget.expand
              ? Expanded(flex: (weights[i] * 100).round(), child: seg(i))
              : seg(i),
      ],
    );

    return NakedToggleGroup<int>(
      selectedValue: nearestIdx,
      onChanged:
          (widget.onChanged == null && widget.onContinuousChanged == null)
          ? null
          : (v) {
              if (v == null) return;
              widget.onChanged?.call(v);
              widget.onContinuousChanged?.call(v.toDouble());
            },
      child: Container(
        height: barH,
        padding: EdgeInsets.all(Shape.s(2)),
        decoration: BoxDecoration(
          color: Grey.light ? Grey.g15 : WindowTokens.well,
          borderRadius: Shape.round(outerR),
          border:
              (widget.compact &&
                  widget.subtle &&
                  widget.continuousValue != null)
              ? Border.all(
                  color: WindowTokens.hairline,
                  width: 0.5,
                  strokeAlign: BorderSide.strokeAlignInside,
                )
              : null,
        ),
        child: sliding
            ? LayoutBuilder(
                builder: (_, box) {
                  final pillW = box.maxWidth * selWidthFrac;
                  double valueAtDx(double dx) {
                    if (items.length < 2 || box.maxWidth <= 0) return 0.0;
                    final segW = box.maxWidth / items.length;
                    return ((dx - segW * 0.5) / (box.maxWidth - segW)).clamp(
                          0.0,
                          1.0,
                        ) *
                        (items.length - 1);
                  }

                  final depth = widget.depth;
                  final textMorph = isMorphing && !widget.glyphOnly;
                  final glyphPillW = isMorphing && widget.glyphOnly
                      ? pillW * 0.76
                      : pillW;
                  final glyphPillLeft =
                      (box.maxWidth * selCenterFrac - glyphPillW * 0.5).clamp(
                        0.0,
                        (box.maxWidth - glyphPillW).clamp(0.0, double.infinity),
                      );
                  Widget content = Stack(
                    fit: StackFit.expand,
                    children: [
                      if (textMorph)
                        // For text/paired detents, never slice a box across icon+label:
                        // blend adjacent segments proportionally + draw a continuous bottom scrub dot.
                        Positioned.fill(
                          child: CustomPaint(
                            painter: _TextMorphBlendPainter(
                              count: items.length,
                              value: rawContinuous,
                              centerFrac: selCenterFrac,
                              pillColor: widget.subtle
                                  ? (Grey.light ? Grey.g13 : Grey.g26)
                                  : Accent.fill,
                              accent: Accent.ink,
                              radius: innerR,
                            ),
                          ),
                        )
                      else
                        // Spatial sliding selection pill tracks continuous detent & neighbor-squeeze.
                        AnimatedPositioned(
                          left: glyphPillLeft,
                          top: 0,
                          bottom: 0,
                          width: glyphPillW,
                          duration: _dragValue != null
                              ? Duration.zero
                              : Motion.spatialDur,
                          curve: Motion.spatialCurve,
                          child: AnimatedContainer(
                            duration: Motion.spatialFastDur,
                            curve: Motion.spatialCurve,
                            decoration: pillDecor(selRadius),
                          ),
                        ),
                      if (depth != null && depth.abs() > 1e-3)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 2.0,
                          child: CustomPaint(
                            painter: _DetentDepthPainter(
                              baseFrac: selCenterFrac,
                              depthFrac:
                                  (depth / maxIdx.clamp(1, 999)) *
                                  ((items.length - 1) / items.length),
                              color: Accent.ink,
                            ),
                          ),
                        ),
                      row,
                    ],
                  );

                  if (widget.onContinuousChanged != null) {
                    content = GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragStart: (d) {
                        final v = valueAtDx(d.localPosition.dx);
                        setState(() {
                          _pressed = null;
                          _dragValue = v;
                        });
                        widget.onContinuousChanged!(v);
                      },
                      onHorizontalDragUpdate: (d) {
                        final v = valueAtDx(d.localPosition.dx);
                        setState(() => _dragValue = v);
                        widget.onContinuousChanged!(v);
                      },
                      onHorizontalDragEnd: (_) {
                        final v = _dragValue;
                        setState(() => _dragValue = null);
                        if (v != null) {
                          // Gentle magnetic detent within 8% of an integer stop.
                          final snapped = (v - v.round()).abs() < 0.08
                              ? v.roundToDouble()
                              : v;
                          widget.onContinuousChanged!(snapped);
                          widget.onChanged?.call(snapped.round());
                        }
                      },
                      onHorizontalDragCancel: () =>
                          setState(() => _dragValue = null),
                      child: content,
                    );
                  }
                  return content;
                },
              )
            : row,
      ),
    );
  }
}

class _DetentDepthPainter extends CustomPainter {
  const _DetentDepthPainter({
    required this.baseFrac,
    required this.depthFrac,
    required this.color,
  });
  final double baseFrac;
  final double depthFrac;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final x0 = (baseFrac * size.width).clamp(2.0, size.width - 2.0);
    final x1 = ((baseFrac + depthFrac) * size.width).clamp(
      2.0,
      size.width - 2.0,
    );
    final left = x0 < x1 ? x0 : x1;
    final right = x0 < x1 ? x1 : x0;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(left, 0, right, size.height),
        const Radius.circular(1),
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_DetentDepthPainter o) =>
      o.baseFrac != baseFrac || o.depthFrac != depthFrac || o.color != color;
}

class _TextMorphBlendPainter extends CustomPainter {
  const _TextMorphBlendPainter({
    required this.count,
    required this.value,
    required this.centerFrac,
    required this.pillColor,
    required this.accent,
    required this.radius,
  });

  final int count;
  final double value;
  final double centerFrac;
  final Color pillColor;
  final Color accent;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (count < 2 || size.width <= 0) return;
    final segW = size.width / count;
    for (var i = 0; i < count; i++) {
      final weight = (1.0 - (value - i).abs()).clamp(0.0, 1.0);
      if (weight <= 0.02) continue;
      final rect = Rect.fromLTWH(i * segW + 1, 0, segW - 2, size.height);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(radius)),
        Paint()..color = pillColor.withValues(alpha: weight),
      );
    }
    // Crisp continuous blend cursor riding along the bottom track.
    final cx = (centerFrac * size.width).clamp(4.0, size.width - 4.0);
    canvas.drawCircle(
      Offset(cx, size.height - 1.5),
      2.2,
      Paint()..color = accent,
    );
  }

  @override
  bool shouldRepaint(_TextMorphBlendPainter o) =>
      o.count != count ||
      (o.value - value).abs() > 1e-4 ||
      o.pillColor != pillColor ||
      o.accent != accent;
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
