// Swiss Punk forms: strict 0px grid rules disrupted by silk-screen misregistration shadows,
// registration crosshairs, diagonal slash marks, and high-contrast inverted index blocks.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:naked_ui/naked_ui.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/forms/base_controls.dart';
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/media.dart' show Draw;
import 'package:motolii/widgets/number_field_look.dart';
import 'package:motolii/widgets/timeline_painters.dart' show TimelineGlyphs;

TextStyle _grotesk(
  Color c,
  double size, {
  FontWeight weight = FontWeight.w700,
  double tracking = -0.25,
}) => TextStyles.name(c).copyWith(
  fontSize: TextStyles.px(size),
  fontWeight: weight,
  letterSpacing: tracking,
  height: 1.05,
);

TextStyle _tabular(
  Color c,
  double size, {
  FontWeight weight = FontWeight.w600,
}) => TextStyles.value(c).copyWith(
  fontSize: TextStyles.px(size),
  fontWeight: weight,
  height: 1.0,
  fontFeatures: const [FontFeature.tabularFigures()],
);

/// Sharp diagonal slash mark used on primary buttons and active pane tabs.
class _SlashPainter extends CustomPainter {
  const _SlashPainter(this.ink, {this.ground, this.doubleSlash = false});
  final Color ink;
  final Color? ground;
  final bool doubleSlash;

  @override
  void paint(Canvas c, Size s) {
    if (ground != null) c.drawRect(Offset.zero & s, Paint()..color = ground!);
    final p = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = doubleSlash ? 2.0 : 1.75
      ..strokeCap = StrokeCap.square;
    if (doubleSlash) {
      final dx = s.width * 0.24;
      c.drawLine(
        Offset(s.width * 0.22, s.height * 0.78),
        Offset(s.width * 0.22 + dx * 1.4, s.height * 0.22),
        p,
      );
      c.drawLine(
        Offset(s.width * 0.48, s.height * 0.78),
        Offset(s.width * 0.48 + dx * 1.4, s.height * 0.22),
        p,
      );
    } else {
      c.drawLine(
        Offset(s.width * 0.26, s.height * 0.82),
        Offset(s.width * 0.74, s.height * 0.18),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_SlashPainter o) =>
      o.ink != ink || o.ground != ground || o.doubleSlash != doubleSlash;
}

/// Swiss registration crosshair (+) marking a card's category tone.
class _CrosshairPainter extends CustomPainter {
  const _CrosshairPainter(this.ink);
  final Color ink;

  @override
  void paint(Canvas c, Size s) {
    final p = Paint()
      ..color = ink
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    final cx = s.width / 2, cy = s.height / 2;
    c.drawLine(Offset(cx, 1), Offset(cx, s.height - 1), p);
    c.drawLine(Offset(1, cy), Offset(s.width - 1, cy), p);
    c.drawCircle(Offset(cx, cy), s.shortestSide * 0.28, p..strokeWidth = 1.0);
  }

  @override
  bool shouldRepaint(_CrosshairPainter o) => o.ink != ink;
}

/// Fine technical ruler ticks + value bar along the bottom edge of a number field.
class _RulerBarPainter extends CustomPainter {
  const _RulerBarPainter({
    required this.fill,
    required this.zeroAt,
    required this.bipolar,
    required this.barColor,
    required this.tickColor,
  });

  final double? fill;
  final double zeroAt;
  final bool bipolar;
  final Color barColor;
  final Color tickColor;

  @override
  void paint(Canvas c, Size s) {
    final tickPaint = Paint()
      ..color = tickColor
      ..strokeWidth = 1.0;
    const divisions = 8;
    for (var i = 1; i < divisions; i++) {
      final x = (s.width * i / divisions).roundToDouble() + 0.5;
      final tall = i == divisions ~/ 2;
      c.drawLine(
        Offset(x, s.height - (tall ? 5.0 : 3.0)),
        Offset(x, s.height),
        tickPaint,
      );
    }
    if (fill == null) return;
    final f = fill!.clamp(0.0, 1.0);
    final barPaint = Paint()..color = barColor;
    if (bipolar) {
      final z = zeroAt.clamp(0.0, 1.0);
      final left = s.width * math.min(f, z);
      final width = math.max(2.0, s.width * (f - z).abs());
      c.drawRect(Rect.fromLTWH(left, s.height - 2.5, width, 2.5), barPaint);
    } else {
      c.drawRect(
        Rect.fromLTWH(0, s.height - 2.5, math.max(2.0, s.width * f), 2.5),
        barPaint,
      );
    }
  }

  @override
  bool shouldRepaint(_RulerBarPainter o) =>
      o.fill != fill ||
      o.zeroAt != zeroAt ||
      o.bipolar != bipolar ||
      o.barColor != barColor ||
      o.tickColor != tickColor;
}

/// Diagonal hatch pattern for the inactive half of an industrial rocker switch.
class _HatchPainter extends CustomPainter {
  const _HatchPainter(this.ink);
  final Color ink;

  @override
  void paint(Canvas c, Size s) {
    c.save();
    c.clipRect(Offset.zero & s);
    final p = Paint()
      ..color = ink
      ..strokeWidth = 1.0;
    for (var x = -s.height; x < s.width + s.height; x += 5) {
      c.drawLine(Offset(x, s.height), Offset(x + s.height, 0), p);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_HatchPainter o) => o.ink != ink;
}

class PunkForms extends Forms {
  const PunkForms();

  /// Primary action button with silk-screen misregistration shadow and a double-slash endcap.
  @override
  Widget action(BuildContext context, ActionSpec a) {
    final enabled = a.onPressed != null;
    return NakedButton(
      enabled: enabled,
      onPressed: a.onPressed,
      enableFeedback: false,
      mouseCursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (context, st, _) {
        final hot = enabled && (st.isHovered || st.isFocused);
        final pressed = enabled && st.isPressed;
        final bg = !enabled ? Grey.g20 : (hot ? Grey.g95 : WindowTokens.accent);
        final fg = !enabled ? Grey.g56 : WindowTokens.onAccent;
        final shadow = !enabled
            ? Grey.g26
            : (hot ? WindowTokens.accent : Grey.g95);
        return Opacity(
          opacity: enabled ? 1.0 : 0.55,
          child: Padding(
            padding: const EdgeInsets.only(right: 2, bottom: 2),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: Transform.translate(
                    offset: const Offset(2, 2),
                    child: ColoredBox(color: shadow),
                  ),
                ),
                Transform.translate(
                  offset: pressed ? const Offset(2, 2) : Offset.zero,
                  child: Container(
                    height: Shape.z(28),
                    decoration: BoxDecoration(
                      color: bg,
                      border: Border.all(color: Grey.g00, width: 1),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: Shape.s(11),
                          ),
                          child: Text(
                            a.label,
                            style: _grotesk(
                              fg,
                              12,
                              weight: FontWeight.w800,
                              tracking: 0.1,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: Shape.z(22),
                          height: Shape.z(26),
                          child: CustomPaint(
                            painter: _SlashPainter(
                              hot ? WindowTokens.accent : Grey.g95,
                              ground: Grey.g07,
                              doubleSlash: true,
                            ),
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
      },
    );
  }

  /// Industrial 2-cell rocker switch: inverted vermilion ON block vs hatched OFF cell.
  @override
  Widget onOff(BuildContext context, SwitchSpec s) =>
      BaseControls.toggle(s, (hovered) {
        final border = hovered ? Grey.g95 : Grey.g26;
        return Container(
          height: Shape.z(20),
          decoration: BoxDecoration(
            color: Grey.g07,
            border: Border.all(color: border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: Shape.z(26),
                alignment: Alignment.center,
                color: s.on ? null : Grey.g20,
                child: s.on
                    ? CustomPaint(
                        size: Size(Shape.z(26), Shape.z(18)),
                        painter: _HatchPainter(Grey.g26),
                      )
                    : Text('00', style: _tabular(Grey.g91, 9.5)),
              ),
              ColoredBox(
                color: border,
                child: SizedBox(width: 1, height: Shape.z(18)),
              ),
              Container(
                width: Shape.z(26),
                alignment: Alignment.center,
                color: s.on ? WindowTokens.accent : null,
                child: s.on
                    ? Text(
                        '01',
                        style: _tabular(
                          WindowTokens.onAccent,
                          9.5,
                          weight: FontWeight.w800,
                        ),
                      )
                    : CustomPaint(
                        size: Size(Shape.z(26), Shape.z(18)),
                        painter: _HatchPainter(Grey.g20),
                      ),
              ),
            ],
          ),
        );
      });

  /// Inspector card framed by a heavy top structural rule, crosshair mark, and square +/- disclosure box.
  @override
  Widget card(BuildContext context, CardSpec c) {
    final head = c.title == null
        ? c.head
        : NakedButton(
            onPressed: c.onToggle,
            enableFeedback: false,
            mouseCursor: c.onToggle != null
                ? SystemMouseCursors.click
                : MouseCursor.defer,
            builder: (context, st, _) {
              final hot = st.isHovered || st.isFocused;
              return Container(
                height: Shape.z(30),
                padding: EdgeInsets.only(left: Shape.s(8), right: Shape.s(6)),
                color: hot ? Grey.g15 : Grey.g13,
                child: Row(
                  children: [
                    if (c.tone != null) ...[
                      SizedBox.square(
                        dimension: Shape.z(11),
                        child: CustomPaint(painter: _CrosshairPainter(c.tone!)),
                      ),
                      SizedBox(width: Shape.s(7)),
                    ],
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          c.title!,
                          maxLines: 1,
                          style: _grotesk(
                            Grey.g95,
                            13,
                            weight: FontWeight.w800,
                            tracking: -0.2,
                          ),
                        ),
                      ),
                    ),
                    ?c.trailing,
                    if (c.onToggle != null) ...[
                      SizedBox(width: Shape.s(6)),
                      Container(
                        width: Shape.z(16),
                        height: Shape.z(16),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: c.open
                              ? (hot ? Grey.g95 : WindowTokens.accent)
                              : Grey.g07,
                          border: Border.all(
                            color: c.open
                                ? (hot ? Grey.g95 : WindowTokens.accent)
                                : (hot ? Grey.g95 : Grey.g38),
                            width: 1,
                          ),
                        ),
                        child: Text(
                          c.open ? '−' : '+',
                          style: _tabular(
                            c.open ? WindowTokens.onAccent : Grey.g91,
                            11,
                            weight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          );

    return Container(
      decoration: BoxDecoration(
        color: Grey.g13,
        border: Border(
          top: BorderSide(
            color: c.open ? Grey.g95 : Grey.g38,
            width: c.open ? 2 : 1,
          ),
          left: BorderSide(color: Grey.g20, width: 1),
          right: BorderSide(color: Grey.g20, width: 1),
          bottom: BorderSide(color: Grey.g20, width: 1),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ?head,
          if (c.open && c.body.isNotEmpty) ...[
            ColoredBox(color: Grey.g20, child: const SizedBox(height: 1)),
            Padding(
              padding: EdgeInsets.fromLTRB(
                Shape.s(8),
                Shape.s(8),
                Shape.s(8),
                Shape.s(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: c.body,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Continuous 1px grid segmented control with high-contrast inverted selection and top vermilion bar.
  @override
  Widget segment(BuildContext context, ChoiceSpec c) => NakedToggleGroup<int>(
    selectedValue: c.selected,
    onChanged: (v) {
      if (v != null) c.onSelect(v);
    },
    child: Container(
      height: Shape.z(22),
      decoration: BoxDecoration(
        color: Grey.g07,
        border: Border.all(color: Grey.g26, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < c.labels.length; i++) ...[
            if (i > 0)
              ColoredBox(
                color: Grey.g26,
                child: SizedBox(width: 1, height: Shape.z(20)),
              ),
            NakedToggleOption<int>(
              value: i,
              enableFeedback: false,
              mouseCursor: SystemMouseCursors.click,
              semanticLabel: c.labels[i],
              builder: (_, st, _) {
                final on = st.isSelected;
                final h = st.isHovered || st.isFocused;
                return Container(
                  height: Shape.z(20),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: on ? Grey.g95 : (h ? Grey.g20 : Grey.g07),
                    border: on
                        ? Border(
                            top: BorderSide(
                              color: WindowTokens.accent,
                              width: 2,
                            ),
                          )
                        : null,
                  ),
                  child: Text(
                    c.labels[i],
                    style: _grotesk(
                      on ? Grey.g07 : (h ? Grey.g95 : Grey.g63),
                      10.5,
                      weight: on ? FontWeight.w800 : FontWeight.w600,
                      tracking: 0.05,
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    ),
  );

  /// Sharp micro-plate flag toggle with a square vermilion status pixel.
  @override
  Widget flag(BuildContext context, FlagSpec f) => NakedToggle(
    value: f.on,
    enableFeedback: false,
    mouseCursor: SystemMouseCursors.click,
    semanticLabel: f.label,
    onChanged: (_) => f.onTap(),
    builder: (_, st, _) {
      final h = st.isHovered || st.isFocused;
      return Container(
        height: Shape.z(22),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
        decoration: BoxDecoration(
          color: f.on ? Grey.g20 : (h ? Grey.g15 : Grey.g07),
          border: Border.all(
            color: f.on ? Grey.g95 : (h ? Grey.g56 : Grey.g26),
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: Shape.z(6),
              height: Shape.z(6),
              decoration: BoxDecoration(
                color: f.on ? WindowTokens.accent : null,
                border: Border.all(
                  color: f.on ? WindowTokens.accent : Grey.g56,
                  width: 1,
                ),
              ),
            ),
            SizedBox(width: Shape.s(6)),
            if (f.mark != null) ...[
              f.mark!(f.on ? Grey.g95 : Grey.g63),
              SizedBox(width: Shape.s(4)),
            ],
            Text(
              f.label,
              style: _grotesk(
                f.on || h ? Grey.g95 : Grey.g63,
                10.5,
                weight: f.on ? FontWeight.w700 : FontWeight.w500,
                tracking: 0,
              ),
            ),
          ],
        ),
      );
    },
  );

  /// Index-style filter chips with solid vermilion selection and tabular counts.
  @override
  Widget chips(BuildContext context, ChipsSpec c) => NakedToggleGroup<String>(
    selectedValue: c.active,
    onChanged: (v) => c.onPick(v ?? c.active),
    child: SizedBox(
      height: Shape.z(28),
      child: FadedHorizontalScroll(
        padding: EdgeInsets.fromLTRB(
          WindowTokens.inset,
          Shape.s(2),
          WindowTokens.inset,
          Shape.s(4),
        ),
        child: Row(
          children: [
            for (final (name, n) in c.chips) ...[
              NakedToggleOption<String>(
                value: name,
                enableFeedback: false,
                mouseCursor: SystemMouseCursors.click,
                semanticLabel: name,
                builder: (_, st, _) {
                  final on = st.isSelected;
                  final h = st.isHovered || st.isFocused;
                  final isTag = name.startsWith('#') && name.length > 1;
                  final body = isTag ? name.substring(1) : name;
                  return Container(
                    height: Shape.z(20),
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
                    decoration: BoxDecoration(
                      color: on
                          ? WindowTokens.accent
                          : (h ? Grey.g20 : Grey.g13),
                      border: Border.all(
                        color: on
                            ? WindowTokens.accent
                            : (h ? Grey.g95 : Grey.g26),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isTag)
                          Text(
                            '#',
                            style: _tabular(
                              on ? WindowTokens.onAccent : WindowTokens.accent,
                              10,
                              weight: FontWeight.w800,
                            ),
                          ),
                        Text(
                          body,
                          style: _grotesk(
                            on ? WindowTokens.onAccent : Grey.g91,
                            10.5,
                            weight: on ? FontWeight.w800 : FontWeight.w600,
                            tracking: 0,
                          ),
                        ),
                        if (n != null) ...[
                          SizedBox(width: Shape.s(5)),
                          Text(
                            '$n',
                            style: _tabular(
                              on ? WindowTokens.onAccent : Grey.g56,
                              9.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
              SizedBox(width: WindowTokens.gap),
            ],
          ],
        ),
      ),
    ),
  );

  /// Technical datasheet number field with bottom micro-ruler ticks and tabular numerals.
  @override
  Widget number(BuildContext context, NumberSpec n) {
    final shown = n.editing && n.editor != null ? n.editor! : n.value;
    final active = n.live || n.hot || n.editing;
    final border = active ? Grey.g95 : Grey.g26;
    return Container(
      height: n.height,
      decoration: BoxDecoration(
        color: active ? Grey.g20 : Grey.g15,
        border: n.inline ? null : Border.all(color: border, width: 1),
      ),
      child: Stack(
        children: [
          if (n.fill != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: Shape.z(7),
              child: CustomPaint(
                painter: _RulerBarPainter(
                  fill: n.fill,
                  zeroAt: n.zeroAt,
                  bipolar: n.bipolar,
                  barColor: active ? WindowTokens.accent : Grey.g95,
                  tickColor: Grey.g26,
                ),
              ),
            ),
          if (n.keyDot != null)
            Positioned(
              top: 5,
              right: n.pad,
              child: keyDiamond(n.keyDot!, empty: n.keyEmpty),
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
                      Shape.s(7),
                    ),
              child: Flex(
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
                        style: _tabular(
                          n.on ? Grey.g63 : Grey.g44,
                          9.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (n.inline)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: DefaultTextStyle.merge(
                          style: const TextStyle(
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                          child: shown,
                        ),
                      ),
                    )
                  else
                    SizedBox(
                      height: Shape.z(18),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: DefaultTextStyle.merge(
                          style: const TextStyle(
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                          child: shown,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Timeline layer row: zero-padded inverted vermilion index block for the selected layer
  /// (no decorative left accent stripe) separated by crisp 1px horizontal grid rules.
  @override
  Widget track(BuildContext context, TrackSpec t) {
    final idxText = '${t.index + 1}'.padLeft(2, '0');
    return NakedButton(
      onPressed: t.onSelect,
      enableFeedback: false,
      child: Container(
        decoration: BoxDecoration(
          color: t.selected
              ? Grey.g20
              : (t.hot ? Grey.g15 : (t.index.isEven ? Grey.bandA : Grey.bandB)),
          border: Border(bottom: BorderSide(color: Grey.rowLine, width: 1)),
        ),
        padding: EdgeInsets.only(left: Shape.s(5), right: Shape.s(6)),
        child: Row(
          children: [
            Glyph(
              TimelineGlyphs.grip,
              size: 10,
              color: t.hot || t.selected ? Grey.g76 : Grey.g38,
            ),
            SizedBox(width: Shape.s(4)),
            Container(
              constraints: BoxConstraints(minWidth: Shape.z(22)),
              height: Shape.z(16),
              padding: EdgeInsets.symmetric(horizontal: Shape.s(3)),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: t.selected ? WindowTokens.accent : Grey.g07,
                border: Border.all(
                  color: t.selected ? WindowTokens.accent : Grey.g26,
                  width: 1,
                ),
              ),
              child: Text(
                idxText,
                softWrap: false,
                style: _tabular(
                  t.selected ? WindowTokens.onAccent : Grey.g63,
                  9.5,
                  weight: t.selected ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ),
            SizedBox(width: Shape.s(6)),
            t.kind,
            SizedBox(width: Shape.s(7)),
            Expanded(
              child: Text(
                t.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _grotesk(
                  t.dim ? Grey.g56 : (t.selected ? Grey.g95 : Grey.g91),
                  11.5,
                  weight: t.selected ? FontWeight.w800 : FontWeight.w500,
                  tracking: -0.1,
                ),
              ),
            ),
            if (t.badge != null) ...[SizedBox(width: Shape.s(4)), t.badge!],
            t.eye,
            t.solo,
            t.lock,
            t.clip,
            if (t.more != null) t.more!,
          ],
        ),
      ),
    );
  }

  /// Razor-sharp 0px timeline bars on high-contrast obsidian bands.
  @override
  double get trackRadius => 0;

  @override
  double trackBar({required bool selected}) => Shape.z(selected ? 20 : 16);

  @override
  Color trackFill(Color kind, {required bool dim, required bool selected}) =>
      dim ? Grey.g26 : (selected ? Color.lerp(kind, Grey.g100, 0.14)! : kind);

  @override
  Color trackBand(int index, bool selected) =>
      selected ? Grey.g20 : (index.isEven ? Grey.bandA : Grey.bandB);

  /// Active pane tab receives a crisp vermilion slash indicator.
  @override
  Widget paneMark(
    BuildContext context, {
    required bool selected,
    required Widget mark,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      SizedBox(
        width: Shape.z(10),
        height: Shape.z(12),
        child: CustomPaint(
          painter: Draw(
            (cv, sz) =>
                _SlashPainter(selected ? WindowTokens.accent : Grey.g38)
                    .paint(cv, sz),
            selected,
          ),
        ),
      ),
      SizedBox(width: Shape.s(3)),
      mark,
    ],
  );

  @override
  bool get plainTabs => true;
}
