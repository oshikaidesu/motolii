// The layer name column: a header, and one row per layer with visibility, solo and lock toggles.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph, GlyphKind;
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart' show TypedField;
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';

/// Header of the name column: layer count and optional compact inline layer filter.
class TimelineLabelHeader extends StatefulWidget {
  const TimelineLabelHeader({
    super.key,
    required this.count,
    required this.solo,
    this.filter = '',
    this.shownCount,
    this.onFilter,
  });
  final int count;
  final int? shownCount;
  final bool solo;
  final String filter;
  final ValueChanged<String>? onFilter;

  @override
  State<TimelineLabelHeader> createState() => _TimelineLabelHeaderState();
}

class _TimelineLabelHeaderState extends State<TimelineLabelHeader> {
  bool _searching = false;

  @override
  void didUpdateWidget(TimelineLabelHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Collapse the inline filter bar when cleared externally (e.g. via the empty-state CTA).
    if (oldWidget.filter.isNotEmpty && widget.filter.isEmpty) {
      _searching = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final open = _searching || widget.filter.isNotEmpty;
    final filtered = widget.filter.isNotEmpty;
    return PanelHeader(
      '',
      height: TimelineMetrics.ruler,
      color: Grey.g10,
      padding: EdgeInsets.only(left: Shape.s(8), right: Shape.s(10)),
      leading: open && widget.onFilter != null
          ? Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      height: Shape.z(18),
                      padding: EdgeInsets.symmetric(horizontal: Shape.s(5)),
                      alignment: Alignment.centerLeft,
                      decoration: BoxDecoration(
                        color: WindowTokens.well,
                        borderRadius: Shape.round(4),
                        border: Border.all(
                          color: filtered
                              ? WindowTokens.accent.withValues(alpha: 0.6)
                              : WindowTokens.line,
                        ),
                      ),
                      child: TypedField(
                        key: const ValueKey('ws-tl-layer-filter'),
                        text: widget.filter,
                        placeholder: 'Filter layers…',
                        style: TextStyles.micro(Grey.g95),
                        cursor: WindowTokens.accent,
                        take: true,
                        escapes: true,
                        onPick: (v) => widget.onFilter?.call(v.text),
                        onDone: (v) {
                          if (v == null || v.trim().isEmpty) {
                            widget.onFilter?.call('');
                            setState(() => _searching = false);
                          }
                        },
                      ),
                    ),
                  ),
                  if (filtered && widget.shownCount != null) ...[
                    SizedBox(width: Shape.s(4)),
                    Text(
                      '${widget.shownCount}/${widget.count}',
                      key: const ValueKey('ws-tl-layer-filter-count'),
                      style: TextStyles.value(Grey.g63)
                          .copyWith(fontSize: TextStyles.px(10)),
                    ),
                  ],
                  SizedBox(width: Shape.s(4)),
                  Pressable(
                    key: const ValueKey('ws-tl-layer-filter-close'),
                    tip: 'Clear filter',
                    onTap: () {
                      widget.onFilter?.call('');
                      setState(() => _searching = false);
                    },
                    builder: (_, hot) => SizedBox(
                      width: Shape.z(20),
                      height: Shape.z(20),
                      child: Center(
                        child: Glyph(
                          AppGlyphs.close,
                          size: Shape.z(9),
                          color: hot ? Grey.g95 : Grey.g56,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('#', style: TextStyles.micro(Grey.g56)),
                SizedBox(width: Shape.s(12)),
                Text('Layer', style: TextStyles.micro(Grey.g63).bold),
                SizedBox(width: Shape.s(6)),
                Text(
                  filtered && widget.shownCount != null
                      ? '${widget.shownCount}/${widget.count}'
                      : '${widget.count}',
                  style: TextStyles.value(Grey.g56)
                      .copyWith(fontSize: TextStyles.px(10)),
                ),
              ],
            ),
      trailing: !open && widget.onFilter != null
          ? [
              IconPress(
                (c) => Glyph(AppGlyphs.search, size: Shape.z(11), color: c),
                key: const ValueKey('ws-tl-layer-filter-btn'),
                tip: 'Filter layers',
                onTap: () => setState(() => _searching = true),
              ),
            ]
          : const [],
    );
  }
}

/// One layer's row in the name column.
class TimelineLabelRow extends StatefulWidget {
  const TimelineLabelRow({
    super.key,
    required this.index,
    required this.depth,
    required this.row,
    required this.hidden,
    required this.solo,
    required this.lanes,
    required this.onLanes,
    required this.onSelect,
    required this.onEye,
    required this.onSolo,
    required this.onLock,
    required this.clip,
    required this.onClip,
    this.onLink,
    this.onMenu,
  });
  final int index, depth;
  final TimelineRow row;
  final bool hidden, solo, clip;
  final bool? lanes; // Whether its keyframed properties are expanded; null if the layer has no keyframes.
  final VoidCallback onLanes, onSelect, onEye, onSolo, onLock, onClip;
  final ValueChanged<Offset>? onLink, onMenu;
  @override
  State<TimelineLabelRow> createState() => _LabelRowState();
}

class _LabelRowState extends State<TimelineLabelRow> {
  bool _h = false;

  Widget _buildEye(TimelineRow r, {required bool isAudio}) {
    if (isAudio) {
      final audioMuted = widget.hidden || r.audioMuted;
      return _Toggle(
        audioMuted ? _AudioGlyphs.speakerOff : _AudioGlyphs.speaker,
        key: ValueKey('ws-tl-mute-${r.id}'),
        on: false,
        lit: !audioMuted,
        visible: _h || audioMuted,
        tip: audioMuted ? 'Unmute Audio' : 'Mute Audio',
        onTap: widget.onEye,
      );
    }
    return _Toggle(
      widget.hidden ? TimelineGlyphs.eyeOff : TimelineGlyphs.eye,
      key: ValueKey('ws-tl-eye-${r.id}'),
      on: false,
      lit: !widget.hidden,
      visible: _h || widget.hidden,
      tip: widget.hidden ? 'Show Layer' : 'Hide Layer',
      onTap: widget.onEye,
    );
  }

  Widget? _buildLink(
    TimelineRow r, {
    required bool isGroup,
    required bool sel,
  }) {
    final hasLinks =
        r.linkedGroupColors.isNotEmpty || (isGroup && r.linkedMemberCount > 0);
    if (widget.onLink == null && !hasLinks) return null;
    return _LinkButton(
      key: ValueKey('ws-tl-link-${r.id}'),
      isGroup: isGroup,
      groupTone: r.tone ?? WindowTokens.accent,
      linkedGroupColors: r.linkedGroupColors,
      linkedMemberCount: r.linkedMemberCount,
      lit: _h || sel,
      visible: _h || hasLinks,
      onLink: widget.onLink,
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.row, sel = r.selected;
    final isGroup = r.kind == LayerKind.group;
    final isAudio = r.kind == LayerKind.audio;
    return MouseRegion(
      onEnter: (_) => setState(() => _h = true),
      onExit: (_) => setState(() => _h = false),
      child: Forms.worn.track(
        context,
        TrackSpec(
          index: widget.index,
          name: r.name,
          selected: sel,
          dim: r.dim,
          hot: _h,
          onSelect: widget.onSelect,
          badge: _rowBadge(r, isGroup: isGroup),
          kind: Row(
            // Quiet 1px tree guides sit inside the indent column without competing with layer names.
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.depth > 0)
                SizedBox(
                  width: Shape.z(10) * widget.depth,
                  height: TimelineMetrics.row - 1,
                  child: r.groupRails.isNotEmpty
                      ? CustomPaint(
                          painter: GroupBracketPainter(rails: r.groupRails),
                        )
                      : null,
                ),
              if (widget.lanes case final open?)
                _Toggle(
                  open ? TimelineGlyphs.caretD : TimelineGlyphs.caretR,
                  on: false,
                  lit: true,
                  tip: isGroup
                      ? (open ? 'Fold Group' : 'Unfold Group')
                      : (open ? 'Hide Keyframes' : 'Show Keyframes'),
                  onTap: widget.onLanes,
                )
              else
                SizedBox(width: Shape.z(20)),
              TimelineThumbnail(r),
            ],
          ),
          eye: _buildEye(r, isAudio: isAudio),
          solo: _Toggle(
            TimelineGlyphs.solo,
            key: ValueKey('ws-tl-solo-${r.id}'),
            on: widget.solo,
            lit: _h || sel,
            visible: _h || widget.solo,
            tip: widget.solo ? 'Unsolo Layer' : 'Solo Layer',
            onTap: widget.onSolo,
          ),
          lock: _Toggle(
            r.locked ? TimelineGlyphs.lock : TimelineGlyphs.unlock,
            key: ValueKey('ws-tl-lock-${r.id}'),
            on: false,
            lit: r.locked || _h || sel,
            visible: _h || r.locked,
            strong: r.locked,
            tip: r.locked ? 'Unlock Layer' : 'Lock Layer',
            onTap: widget.onLock,
          ),
          clip: _Toggle(
            TimelineGlyphs.clip,
            key: ValueKey('ws-tl-clip-${r.id}'),
            on: widget.clip,
            lit: widget.clip || _h || sel,
            visible: _h || widget.clip,
            tip: widget.clip ? 'Release Clipping Mask' : 'Clip to Layer Below',
            onTap: widget.onClip,
          ),
          link: _buildLink(r, isGroup: isGroup, sel: sel),
          linkAccent: r.linkHighlight,
          more: widget.onMenu == null
              ? null
              : _MenuButton(
                  key: ValueKey('ws-tl-more-${r.id}'),
                  lit: _h || sel,
                  visible: _h,
                  tip: isGroup ? 'Group Actions' : 'Layer Actions',
                  onMenu: widget.onMenu!,
                ),
        ),
      ),
    );
  }
}

/// A row toggle shown as a bare icon. [on] puts it on an accent chip, [strong] on a raised grey one.
class _Toggle extends StatelessWidget {
  const _Toggle(
    this.g, {
    super.key,
    required this.on,
    required this.lit,
    this.visible = true,
    this.strong = false,
    this.tip = '',
    required this.onTap,
  });
  final GlyphKind g;
  final bool on, lit, visible, strong;
  final String tip;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: visible ? 1.0 : 0.0,
    duration: Motion.durOf(context, Motion.effectsFastDur),
    curve: Motion.curveOf(context, Motion.effectsFastCurve),
    child: Pressable(
      tip: tip,
      onTap: onTap,
      builder: (_, hot) => SizedBox(
        width: Shape.z(20),
        height: TimelineMetrics.row - 1,
        child: Center(
          child: Container(
            width: Shape.z(17),
            height: Shape.z(17),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on
                  ? WindowTokens.accent
                  : (strong ? Grey.g26 : (hot ? WindowTokens.raised : null)),
              borderRadius: Shape.round(WindowTokens.chipRadius),
            ),
            child: Glyph(
              g,
              size: 10,
              color: on
                  ? WindowTokens.onAccent
                  : (strong || hot ? Grey.g95 : (lit ? Grey.g76 : Grey.g38)),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Compact link button on a timeline row: shows group color dots when linked, a tinted link chip on linked groups,
/// or a quiet link glyph on hover/selection, and opens the 1-click link popup menu.
class _LinkButton extends StatelessWidget {
  const _LinkButton({
    super.key,
    required this.isGroup,
    required this.groupTone,
    required this.linkedGroupColors,
    required this.linkedMemberCount,
    required this.lit,
    this.visible = true,
    required this.onLink,
  });

  final bool isGroup;
  final Color groupTone;
  final List<Color> linkedGroupColors;
  final int linkedMemberCount;
  final bool lit;
  final bool visible;
  final ValueChanged<Offset>? onLink;

  @override
  Widget build(BuildContext context) {
    final hasMemberLinks = linkedGroupColors.isNotEmpty;
    final hasGroupLinks = isGroup && linkedMemberCount > 0;
    final tip = hasGroupLinks
        ? 'Linked to $linkedMemberCount layer${linkedMemberCount == 1 ? '' : 's'} — click to manage'
        : hasMemberLinks
        ? 'Linked to ${linkedGroupColors.length == 1 ? 'group' : '${linkedGroupColors.length} groups'} — click to manage'
        : isGroup
        ? 'Link layers to this group'
        : 'Link to group';
    final linkInk = Grey.light && groupTone.computeLuminance() > 0.45
        ? Color.lerp(groupTone, Grey.g100, 0.48)!
        : groupTone;
    final memberInk =
        hasMemberLinks &&
            Grey.light &&
            linkedGroupColors.first.computeLuminance() > 0.45
        ? Color.lerp(linkedGroupColors.first, Grey.g100, 0.48)!
        : (hasMemberLinks ? linkedGroupColors.first : Grey.g76);
    return AnimatedOpacity(
      opacity: visible ? 1.0 : 0.0,
      duration: Motion.durOf(context, Motion.effectsFastDur),
      curve: Motion.curveOf(context, Motion.effectsFastCurve),
      child: Builder(
        builder: (ctx) => Pressable(
          tip: tip,
          onTap: onLink == null
              ? null
              : () {
                  final box = ctx.findRenderObject() as RenderBox?;
                  final pos = box == null
                      ? Offset.zero
                      : box.localToGlobal(Offset(0, box.size.height));
                  onLink!(pos);
                },
          builder: (_, hot) => SizedBox(
            width: Shape.z(20),
            height: TimelineMetrics.row - 1,
            child: Center(
              child: Container(
                width: Shape.z(17),
                height: Shape.z(17),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hot
                      ? WindowTokens.raised
                      : hasGroupLinks
                      ? groupTone.withValues(alpha: Grey.light ? 0.26 : 0.20)
                      : null,
                  border: !hot && hasGroupLinks && Grey.light
                      ? Border.all(
                          color: linkInk.withValues(alpha: 0.35),
                          width: 0.75,
                        )
                      : null,
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                ),
                child: hasMemberLinks && !hot
                    ? _LinkDots(colors: linkedGroupColors)
                    : Glyph(
                        TimelineGlyphs.link,
                        size: 10,
                        color: hasGroupLinks
                            ? linkInk
                            : hasMemberLinks
                            ? memberInk
                            : (hot ? Grey.g95 : (lit ? Grey.g76 : Grey.g38)),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkDots extends StatelessWidget {
  const _LinkDots({required this.colors});
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    final shown = colors.length > 3 ? colors.sublist(0, 3) : colors;
    final rim = Grey.light
        ? Border.all(color: Grey.g100.withValues(alpha: 0.24), width: 0.6)
        : null;
    if (shown.length == 1) {
      return Container(
        width: Shape.z(6),
        height: Shape.z(6),
        decoration: BoxDecoration(
          color: shown.first,
          shape: BoxShape.circle,
          border: rim,
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < shown.length; i++) ...[
          if (i > 0) SizedBox(width: Shape.s(1.5)),
          Container(
            width: Shape.z(4.5),
            height: Shape.z(4.5),
            decoration: BoxDecoration(
              color: shown[i],
              shape: BoxShape.circle,
              border: rim,
            ),
          ),
        ],
      ],
    );
  }
}

/// Compact three-dot menu trigger for layer/group actions, anchored under the button.
class _MenuButton extends StatelessWidget {
  const _MenuButton({
    super.key,
    required this.lit,
    this.visible = true,
    required this.tip,
    required this.onMenu,
  });
  final bool lit;
  final bool visible;
  final String tip;
  final ValueChanged<Offset> onMenu;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: visible ? 1.0 : 0.0,
    duration: Motion.durOf(context, Motion.effectsFastDur),
    curve: Motion.curveOf(context, Motion.effectsFastCurve),
    child: Builder(
      builder: (ctx) => Pressable(
        tip: tip,
        onTap: () {
          final box = ctx.findRenderObject() as RenderBox?;
          final pos = box == null
              ? Offset.zero
              : box.localToGlobal(Offset(0, box.size.height));
          onMenu(pos);
        },
        builder: (_, hot) => SizedBox(
          width: Shape.z(20),
          height: TimelineMetrics.row - 1,
          child: Center(
            child: Glyph(
              TimelineGlyphs.more,
              size: 10,
              color: hot ? Grey.g95 : (lit ? Grey.g76 : Grey.g38),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Speaker ON / muted-slash glyph matching the Inspector Audio card's mute toggle.
enum _AudioGlyphs implements GlyphKind {
  speaker,
  speakerOff;

  @override
  String get skin => 'tp.$name';
  @override
  double stroke(double w) => 1.2;
  @override
  void draw(Canvas c, Size s, Paint line, Paint fill) {
    final w = s.width, h = s.height;
    final body = Path()
      ..moveTo(w * 0.12, h * 0.36)
      ..lineTo(w * 0.34, h * 0.36)
      ..lineTo(w * 0.56, h * 0.16)
      ..lineTo(w * 0.56, h * 0.84)
      ..lineTo(w * 0.34, h * 0.64)
      ..lineTo(w * 0.12, h * 0.64)
      ..close();
    c.drawPath(body, fill);
    if (this == _AudioGlyphs.speakerOff) {
      c.drawLine(
        Offset(w * 0.14, h * 0.86),
        Offset(w * 0.88, h * 0.14),
        line..strokeWidth = 1.35,
      );
    } else {
      c.drawArc(
        Rect.fromCircle(center: Offset(w * 0.54, h * 0.5), radius: w * 0.2),
        -math.pi * 0.32,
        math.pi * 0.64,
        false,
        line,
      );
      c.drawArc(
        Rect.fromCircle(center: Offset(w * 0.54, h * 0.5), radius: w * 0.36),
        -math.pi * 0.34,
        math.pi * 0.68,
        false,
        line,
      );
    }
  }
}

/// Paints quiet 1px vertical nesting guides inside the label indent column.
class GroupBracketPainter extends CustomPainter {
  const GroupBracketPainter({required this.rails, this.startX});
  final List<GroupRail> rails;
  final double? startX;

  @override
  void paint(Canvas c, Size s) {
    final p = Paint()
      ..isAntiAlias = false
      ..color = Grey.g26;
    final step = Shape.z(10);
    final base = startX ?? Shape.z(8);
    for (var i = 0; i < rails.length; i++) {
      final rail = rails[i];
      final x = base + i * step;
      c.drawRect(
        Rect.fromLTWH(x, 0, 1, rail.isLast ? s.height - 4 : s.height),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(GroupBracketPainter o) =>
      o.startX != startX ||
      o.rails.length != rails.length ||
      [for (var i = 0; i < rails.length; i++) o.rails[i] == rails[i]]
          .any((same) => !same);
}

Widget? _rowBadge(TimelineRow r, {required bool isGroup}) {
  if (!isGroup) return null;
  final role = r.groupRole;
  final count = r.groupCount;
  if (role.isEmpty && count <= 0) return null;
  final text = role.isEmpty ? '$count' : (count > 0 ? '$role · $count' : role);
  return Text(
    text,
    key: ValueKey('ws-tl-group-count-${r.id}'),
    style: TextStyles.micro(role.isNotEmpty ? Grey.g63 : Grey.g44)
        .copyWith(fontSize: TextStyles.px(9)),
  );
}
