import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/inspected_layer.dart' show LinkedByGroup;
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/controls.dart' show IconPress, Pressable;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/glyphs.dart';
import 'package:motolii/widgets/paint_helpers.dart' show paintInk;
import 'package:motolii/widgets/timeline_painters.dart' show TimelineGlyphs;
import 'package:motolii/widgets/tip.dart' show Tip;

/// The Inspector's header: the layer's kind icon, name and kind, and the Animate all switch.
class InspectorHeader extends StatelessWidget {
  const InspectorHeader({super.key});
  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final multi = doc.layer.pickedCount > 1;
    // The name the app gives the layer kind, for kinds that have no word of their own.
    final w = doc.layer.kindWord;
    final (word, glyph) = multi
        ? (doc.name, Glyphs.grid)
        : switch (doc.kind) {
            Kind.shape when w != null => (
              w,
              w == 'Film' || w == 'Picture'
                  ? Glyphs.image
                  : w == 'Sound'
                  ? Glyphs.media
                  : Glyphs.shape,
            ),
            Kind.shape => ('Shape', Glyphs.shape),
            Kind.text => ('Text', Glyphs.text),
            Kind.camera => ('Camera', Glyphs.camera),
            Kind.group => ('Group', Glyphs.grid),
            Kind.none => ('', null),
          };
    final title = multi
        ? (doc.layer.activeMultiKind != null &&
                  doc.layer.totalPickedCount > doc.layer.pickedCount
              ? '${doc.layer.pickedCount}/${doc.layer.totalPickedCount} ${doc.layer.activeMultiKind}'
              : '${doc.layer.pickedCount} layers')
        : doc.name;
    final showWord =
        word.isNotEmpty && word.toLowerCase() != title.toLowerCase();
    final onMultiOp = multi ? doc.actions.onMultiOp : null;
    final onLinkGroup = multi ? doc.actions.onLinkGroup : null;
    final header = Container(
      height: Shape.z(34),
      padding: EdgeInsets.symmetric(horizontal: InspectorSkin.inset),
      color: InspectorSkin.card,
      child: LayoutBuilder(
        builder: (context, box) {
          final compact =
              box.maxWidth <
              (onMultiOp != null && onLinkGroup != null
                  ? 320
                  : onMultiOp != null
                  ? 295
                  : 260);
          return Row(
            children: [
              Container(
                width: Shape.z(22),
                height: Shape.z(22),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: InspectorSkin.accent,
                  borderRadius: Shape.round(6),
                ),
                child: glyph == null
                    ? null
                    : Glyph(
                        glyph,
                        size: Shape.z(13),
                        color: InspectorSkin.onAccent,
                      ),
              ),
              SizedBox(width: Shape.s(8)),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Tip(
                        title,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.title(Grey.g100).copyWith(
                            fontSize: TextStyles.px(13),
                            fontWeight: FontWeight.w700,
                            height: 1,
                          ),
                        ),
                      ),
                    ),
                    if (!compact && showWord) ...[
                      SizedBox(width: Shape.s(6)),
                      Text(
                        word,
                        maxLines: 1,
                        style: TextStyles.label(Grey.g56),
                      ),
                    ],
                  ],
                ),
              ),
              if (onLinkGroup != null) ...[
                SizedBox(width: Shape.s(6)),
                _LinkGroupButton(onTap: onLinkGroup),
              ],
              if (onMultiOp != null) ...[
                SizedBox(width: Shape.s(4)),
                _MultiOpToggle(value: doc.layer.multiOp, onChanged: onMultiOp),
              ],
              SizedBox(width: Shape.s(8)),
              Tip(
                'Animate all',
                keys: defaultTargetPlatform == TargetPlatform.macOS
                    ? '⇧A'
                    : 'Shift+A',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (doc.animateAll) ...[
                      Container(
                        width: Shape.z(6),
                        height: Shape.z(6),
                        decoration: BoxDecoration(
                          color: InspectorSkin.alert,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: Shape.s(5)),
                    ],
                    if (!compact) ...[
                      Text(
                        'Animate all',
                        style: doc.animateAll
                            ? TextStyles.label(InspectorSkin.alert)
                                  .copyWith(fontWeight: FontWeight.w600)
                            : TextStyles.label(Grey.g63),
                      ),
                      SizedBox(width: Shape.s(6)),
                    ],
                    Forms.worn.onOff(
                      context,
                      SwitchSpec(
                        on: doc.animateAll,
                        onChanged: (v) {
                          doc.animateAll = v;
                          doc.poke();
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
    final layer = doc.layer;
    final showKindFilter =
        layer.multiKinds.length >= 2 && doc.actions.onMultiKindFilter != null;
    final Widget? kindStrip = showKindFilter
        ? _MultiKindFilterStrip(
            total: layer.totalPickedCount > 0
                ? layer.totalPickedCount
                : layer.pickedCount,
            buckets: layer.multiKinds,
            active: layer.activeMultiKind,
            onSelect: doc.actions.onMultiKindFilter!,
          )
        : null;
    final Widget? linkedByStrip = !multi && layer.linkedByGroups.isNotEmpty
        ? _LinkedByStrip(
            groups: layer.linkedByGroups,
            onSelectGroup: doc.actions.onSelectLayer,
            onUnlinkGroup: doc.actions.onUnlinkGroup,
          )
        : null;
    final Widget? statusStrip = layer.locked
        ? _InspectorStatusStrip(
            glyph: TimelineGlyphs.lock,
            label: multi ? 'Layers are locked' : 'Layer is locked',
            actionKey: const ValueKey('inspector-unlock'),
            actionLabel: 'Unlock',
            onAction: doc.actions.onUnlock,
          )
        : layer.hidden
        ? _InspectorStatusStrip(
            glyph: TimelineGlyphs.eyeOff,
            label: 'Hidden on stage',
            actionKey: const ValueKey('inspector-show'),
            actionLabel: 'Show',
            onAction: doc.actions.onShow,
          )
        : layer.soloDimmed
        ? const _InspectorStatusStrip(
            glyph: TimelineGlyphs.solo,
            label: 'Muted by Solo',
          )
        : null;
    if (kindStrip == null && linkedByStrip == null && statusStrip == null) {
      return header;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [header, ?kindStrip, ?linkedByStrip, ?statusStrip],
    );
  }
}

/// Quiet 1-click button in the multi-select header that creates an `Each`-mode Linked Group for the targeted layers.
class _LinkGroupButton extends StatelessWidget {
  const _LinkGroupButton({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final idleInk = Grey.light ? Grey.g76 : Grey.g63;
    return Semantics(
      button: true,
      label: 'Link selected layers as Group',
      child: Pressable(
        key: const ValueKey('inspector-link-group'),
        tip: 'Link selected layers as Group',
        onTap: onTap,
        builder: (_, hot) => Container(
          width: Shape.z(22),
          height: Shape.z(20),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hot ? Grey.g15 : Grey.g10,
            borderRadius: Shape.round(4),
            border: Border.all(color: Grey.g20),
          ),
          child: Glyph(
            TimelineGlyphs.link,
            size: Shape.z(11),
            color: hot ? Grey.g95 : idleInk,
          ),
        ),
      ),
    );
  }
}

/// Quiet strip pinned under [InspectorHeader] on a linked member layer, showing each linking group for 1-click jump or unlink.
class _LinkedByStrip extends StatelessWidget {
  const _LinkedByStrip({
    required this.groups,
    required this.onSelectGroup,
    required this.onUnlinkGroup,
  });

  final List<LinkedByGroup> groups;
  final ValueChanged<int>? onSelectGroup;
  final ValueChanged<int>? onUnlinkGroup;

  @override
  Widget build(BuildContext context) {
    final chipBg = Grey.light ? Grey.g13 : Grey.g15;
    return Container(
      key: const ValueKey('inspector-linked-by'),
      width: double.infinity,
      height: Shape.z(26),
      alignment: Alignment.centerLeft,
      padding: EdgeInsets.symmetric(horizontal: InspectorSkin.inset),
      decoration: BoxDecoration(
        color: Grey.g10,
        border: Border(top: BorderSide(color: Grey.g20)),
      ),
      child: Row(
        children: [
          Glyph(TimelineGlyphs.link, size: Shape.z(10), color: Grey.g56),
          SizedBox(width: Shape.s(5)),
          Text('Linked', style: TextStyles.micro(Grey.g56)),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < groups.length; i++) ...[
                    if (i > 0) SizedBox(width: Shape.s(4)),
                    _LinkedByChip(
                      group: groups[i],
                      bg: chipBg,
                      onSelect: onSelectGroup == null
                          ? null
                          : () => onSelectGroup!(groups[i].id),
                      onUnlink: onUnlinkGroup == null
                          ? null
                          : () => onUnlinkGroup!(groups[i].id),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LinkedByChip extends StatelessWidget {
  const _LinkedByChip({
    required this.group,
    required this.bg,
    required this.onSelect,
    required this.onUnlink,
  });

  final LinkedByGroup group;
  final Color bg;
  final VoidCallback? onSelect;
  final VoidCallback? onUnlink;

  @override
  Widget build(BuildContext context) => Container(
    key: ValueKey('inspector-linked-by-${group.id}'),
    height: Shape.z(19),
    padding: EdgeInsets.only(
      left: Shape.s(6),
      right: onUnlink == null ? Shape.s(6) : Shape.s(2),
    ),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: Shape.round(4),
      border: Border.all(color: Grey.g20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Pressable(
          tip: 'Jump to ${group.name}',
          onTap: onSelect,
          builder: (_, hot) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: Shape.z(6),
                height: Shape.z(6),
                decoration: BoxDecoration(
                  color: group.color,
                  shape: BoxShape.circle,
                  border: Grey.light
                      ? Border.all(
                          color: Grey.g100.withValues(alpha: 0.24),
                          width: 0.6,
                        )
                      : null,
                ),
              ),
              SizedBox(width: Shape.s(5)),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: Shape.z(120)),
                child: Text(
                  group.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(hot ? Grey.g100 : Grey.g91),
                ),
              ),
            ],
          ),
        ),
        if (onUnlink != null) ...[
          SizedBox(width: Shape.s(2)),
          Pressable(
            key: ValueKey('inspector-linked-by-remove-${group.id}'),
            tip: 'Unlink from ${group.name}',
            onTap: onUnlink,
            builder: (_, hot) => Container(
              width: Shape.z(15),
              height: Shape.z(15),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hot ? Grey.g20 : null,
                borderRadius: Shape.round(3),
              ),
              child: Glyph(
                AppGlyphs.close,
                size: Shape.z(8),
                color: hot ? Grey.g100 : Grey.g56,
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// Quiet flat kind-filter bar pinned under [InspectorHeader] when >= 2 layer kinds are selected together.
class _MultiKindFilterStrip extends StatelessWidget {
  const _MultiKindFilterStrip({
    required this.total,
    required this.buckets,
    required this.active,
    required this.onSelect,
  });

  final int total;
  final List<({String kind, int count})> buckets;
  final String? active;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final activeBg = Grey.light ? Grey.g13 : Grey.g20;
    final idleInk = Grey.light ? Grey.g76 : Grey.g63;

    Widget tab({
      required Key key,
      required String label,
      required int count,
      required bool selected,
      required VoidCallback onTap,
    }) => Semantics(
      button: true,
      selected: selected,
      label: '$label ($count)',
      child: Pressable(
        key: key,
        tip: selected
            ? 'Editing $label ($count)'
            : 'Filter Inspector to $label ($count)',
        onTap: onTap,
        builder: (_, hot) => Container(
          height: Shape.z(19),
          padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? activeBg : (hot ? Grey.g15 : null),
            borderRadius: Shape.round(3),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                maxLines: 1,
                style:
                    TextStyles.micro(
                      selected ? Accent.ink : (hot ? Grey.g95 : idleInk),
                    ).copyWith(
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
              ),
              SizedBox(width: Shape.s(3)),
              Text(
                '$count',
                maxLines: 1,
                style: TextStyles.micro(selected ? Grey.g91 : Grey.g56)
                    .copyWith(fontSize: TextStyles.px(10)),
              ),
            ],
          ),
        ),
      ),
    );

    return Container(
      key: const ValueKey('inspector-kind-filter'),
      width: double.infinity,
      height: Shape.z(26),
      alignment: Alignment.centerLeft,
      padding: EdgeInsets.symmetric(horizontal: InspectorSkin.inset),
      decoration: BoxDecoration(
        color: Grey.g10,
        border: Border(top: BorderSide(color: Grey.g20)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            tab(
              key: const ValueKey('inspector-kind-all'),
              label: 'All',
              count: total,
              selected: active == null,
              onTap: () {
                if (active != null) onSelect(null);
              },
            ),
            for (final b in buckets) ...[
              SizedBox(width: Shape.s(2)),
              tab(
                key: ValueKey('inspector-kind-${b.kind.toLowerCase()}'),
                label: b.kind,
                count: b.count,
                selected: active == b.kind,
                onTap: () => onSelect(active == b.kind ? null : b.kind),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Quiet flat status strip pinned directly under [InspectorHeader] for locked, hidden, or solo-muted layers.
class _InspectorStatusStrip extends StatelessWidget {
  const _InspectorStatusStrip({
    required this.glyph,
    required this.label,
    this.actionKey,
    this.actionLabel,
    this.onAction,
  });

  final TimelineGlyphs glyph;
  final String label;
  final Key? actionKey;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('inspector-status-strip'),
    height: Shape.z(26),
    padding: EdgeInsets.symmetric(horizontal: InspectorSkin.inset),
    decoration: BoxDecoration(
      color: Grey.g10,
      border: Border(top: BorderSide(color: Grey.g20)),
    ),
    child: Row(
      children: [
        Glyph(glyph, size: Shape.z(11), color: Grey.g63),
        SizedBox(width: Shape.s(6)),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyles.micro(Grey.g76),
          ),
        ),
        if (actionLabel != null && onAction != null) ...[
          SizedBox(width: Shape.s(6)),
          Pressable(
            key: actionKey,
            onTap: onAction,
            builder: (_, hot) => Container(
              padding: EdgeInsets.symmetric(
                horizontal: Shape.s(7),
                vertical: Shape.s(3),
              ),
              decoration: BoxDecoration(
                color: hot ? Grey.g20 : Grey.g15,
                borderRadius: Shape.round(WindowTokens.chipRadius),
                border: Border.all(color: hot ? Grey.g38 : Grey.g26),
              ),
              child: Text(
                actionLabel!,
                maxLines: 1,
                style: TextStyles.micro(hot ? Grey.g100 : Grey.g91),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// Compact top-of-Inspector Align & Distribute strip (single layer aligns to canvas, multi aligns to selection).
class InspectorAlignBar extends StatelessWidget {
  const InspectorAlignBar({super.key});

  static const _aligns = [
    ('left', 'Align Left'),
    ('centre', 'Align Horizontal Centers'),
    ('right', 'Align Right'),
    ('top', 'Align Top'),
    ('middle', 'Align Vertical Centers'),
    ('bottom', 'Align Bottom'),
  ];

  static const _spreads = [
    ('across', 'Distribute Horizontally'),
    ('down', 'Distribute Vertically'),
  ];

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final onAlign = doc.actions.onAlign;
    if (onAlign == null) return const SizedBox.shrink();
    final canSpread = doc.layer.pickedCount >= 3;
    return Container(
      height: Shape.z(26),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: InspectorSkin.card,
        border: Border(top: BorderSide(color: Grey.g20)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final (how, tip) in _aligns)
            IconPress(
              paintInk((ink) => _AlignGlyph(how, ink)),
              key: ValueKey('inspector-align-$how'),
              tip: tip,
              size: Shape.z(22),
              ink: Grey.g76,
              onTap: () => onAlign(how),
            ),
          Container(width: 1, height: Shape.z(12), color: Grey.g20),
          for (final (how, tip) in _spreads)
            Opacity(
              opacity: canSpread ? 1.0 : 0.32,
              child: IconPress(
                paintInk((ink) => _AlignGlyph(how, ink)),
                key: ValueKey('inspector-align-$how'),
                tip: canSpread ? tip : '$tip (select 3+ layers)',
                size: Shape.z(22),
                ink: Grey.g76,
                onTap: canSpread ? () => onAlign(how) : null,
              ),
            ),
        ],
      ),
    );
  }
}

class _AlignGlyph extends CustomPainter {
  const _AlignGlyph(this.how, this.ink);
  final String how;
  final Color ink;

  @override
  void paint(Canvas c, Size s) {
    final line = Paint()
      ..color = ink
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round;
    final bar = Paint()..color = ink.withValues(alpha: 0.72);
    final w = s.width, h = s.height;
    final pad = w * 0.22;
    final r = Shape.r(1);

    if (how == 'across') {
      c.drawLine(Offset(pad, h * 0.2), Offset(pad, h * 0.8), line);
      c.drawLine(Offset(w - pad, h * 0.2), Offset(w - pad, h * 0.8), line);
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(w * 0.5, h * 0.5),
            width: w * 0.16,
            height: h * 0.42,
          ),
          r,
        ),
        bar,
      );
      return;
    }
    if (how == 'down') {
      c.drawLine(Offset(w * 0.2, pad), Offset(w * 0.8, pad), line);
      c.drawLine(Offset(w * 0.2, h - pad), Offset(w * 0.8, h - pad), line);
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(w * 0.5, h * 0.5),
            width: w * 0.42,
            height: h * 0.16,
          ),
          r,
        ),
        bar,
      );
      return;
    }

    final horiz = how == 'left' || how == 'centre' || how == 'right';
    final pos = (how == 'left' || how == 'top')
        ? 0
        : (how == 'centre' || how == 'middle')
        ? 1
        : 2;
    final edge = pos == 0
        ? pad
        : pos == 1
        ? (horiz ? w : h) * 0.5
        : (horiz ? w : h) - pad;

    if (horiz) {
      c.drawLine(Offset(edge, h * 0.18), Offset(edge, h * 0.82), line);
      final bw1 = w * 0.40, bw2 = w * 0.24, bh = h * 0.16;
      double xOf(double bw) => pos == 0
          ? edge + 1.5
          : pos == 1
          ? edge - bw / 2
          : edge - bw - 1.5;
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(xOf(bw1), h * 0.28, bw1, bh), r),
        bar,
      );
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(xOf(bw2), h * 0.56, bw2, bh), r),
        bar,
      );
    } else {
      c.drawLine(Offset(w * 0.18, edge), Offset(w * 0.82, edge), line);
      final bh1 = h * 0.40, bh2 = h * 0.24, bw = w * 0.16;
      double yOf(double bh) => pos == 0
          ? edge + 1.5
          : pos == 1
          ? edge - bh / 2
          : edge - bh - 1.5;
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.28, yOf(bh1), bw, bh1), r),
        bar,
      );
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(w * 0.56, yOf(bh2), bw, bh2), r),
        bar,
      );
    }
  }

  @override
  bool shouldRepaint(_AlignGlyph old) => old.how != how || old.ink != ink;
}

/// Quiet dual-slider glyph toggle choosing staggered relative offsets vs aligned equal values in multi-selection.
class _MultiOpToggle extends StatelessWidget {
  const _MultiOpToggle({required this.value, required this.onChanged});

  final MultiEditOp value;
  final ValueChanged<MultiEditOp> onChanged;

  @override
  Widget build(BuildContext context) {
    final track = Grey.light ? Grey.g15 : Grey.g10;
    final activeBg = Grey.light ? Grey.g13 : Grey.g20;
    final idleInk = Grey.light ? Grey.g76 : Grey.g63;

    Widget segment(MultiEditOp op, Key key, String tip, String semantic) {
      final selected = value == op;
      return Semantics(
        button: true,
        selected: selected,
        label: semantic,
        child: Pressable(
          key: key,
          tip: tip,
          onTap: () {
            if (!selected) onChanged(op);
          },
          builder: (_, hot) => Container(
            width: Shape.z(24),
            height: Shape.z(18),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? activeBg : (hot ? Grey.g20 : null),
              borderRadius: Shape.round(3),
            ),
            child: CustomPaint(
              size: Size(Shape.z(15), Shape.z(10)),
              painter: _MultiOpGlyph(
                op,
                selected ? Accent.ink : (hot ? Grey.g95 : idleInk),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('inspector-multi-op'),
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(color: track, borderRadius: Shape.round(4)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          segment(
            MultiEditOp.delta,
            const ValueKey('inspector-multi-op-delta'),
            'Keep differences — move each layer relative to its current value',
            'Keep differences (relative multi-edit)',
          ),
          segment(
            MultiEditOp.set,
            const ValueKey('inspector-multi-op-set'),
            'Match value — set all selected layers to the same value',
            'Match value (align multi-edit)',
          ),
        ],
      ),
    );
  }
}

class _MultiOpGlyph extends CustomPainter {
  const _MultiOpGlyph(this.op, this.ink);
  final MultiEditOp op;
  final Color ink;

  @override
  void paint(Canvas c, Size s) {
    final rail = Paint()
      ..color = ink.withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round;
    final solid = Paint()..color = ink;
    final w = s.width, h = s.height;
    final y1 = h * 0.26, y2 = h * 0.74;
    final r = h * 0.17;

    c.drawLine(Offset(1.0, y1), Offset(w - 1.0, y1), rail);
    c.drawLine(Offset(1.0, y2), Offset(w - 1.0, y2), rail);

    if (op == MultiEditOp.delta) {
      c.drawCircle(Offset(w * 0.30, y1), r, solid);
      c.drawCircle(Offset(w * 0.72, y2), r, solid);
      return;
    }

    final alignX = w * 0.56;
    c.drawLine(
      Offset(alignX, 0.6),
      Offset(alignX, h - 0.6),
      Paint()
        ..color = ink.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round,
    );
    c.drawCircle(Offset(alignX, y1), r, solid);
    c.drawCircle(Offset(alignX, y2), r, solid);
  }

  @override
  bool shouldRepaint(_MultiOpGlyph old) => old.op != op || old.ink != ink;
}
