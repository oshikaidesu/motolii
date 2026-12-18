import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedToggleGroup, NakedToggleOption;

import 'package:motolii/inspector/inspected_layer.dart' show LinkedByGroup;
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, IconPress, Pressable;
import 'package:motolii/widgets/forms/base_controls.dart' show BaseControls;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/primitives/switch_track.dart' show PopSwitch;
import 'package:motolii/widgets/painting/glyphs.dart';
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;

/// The Inspector's header: the layer's kind icon, name and kind, and the Animate all switch.
class InspectorHeader extends StatelessWidget {
  const InspectorHeader({
    super.key,
    this.onToggleFilter,
    this.filterOpen = false,
  });

  /// Optional search/filter trigger shown when the layer has many cards.
  final VoidCallback? onToggleFilter;
  final bool filterOpen;

  Widget _buildFilterButton() => Padding(
    padding: EdgeInsets.only(left: Shape.s(4)),
    child: Pressable(
      key: const ValueKey('inspector-filter-toggle'),
      tip: filterOpen ? 'Hide card filter' : 'Filter cards',
      onTap: onToggleFilter,
      builder: (_, hot) => SizedBox(
        width: Shape.z(22),
        height: Shape.z(22),
        child: Center(
          child: Glyph(
            AppGlyphs.search,
            size: Shape.z(11),
            color: filterOpen
                ? InspectorSkin.accent
                : (hot ? Grey.g95 : Grey.g56),
          ),
        ),
      ),
    ),
  );

  Widget _buildAnimateAllToggle(InspectorValues doc, {required bool compact}) =>
      Tip(
        'Animate all',
        keys: defaultTargetPlatform == TargetPlatform.macOS ? '⇧A' : 'Shift+A',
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
            Text(
              compact ? 'Rec' : 'Animate all',
              style: doc.animateAll
                  ? TextStyles.label(InspectorSkin.alert)
                        .copyWith(fontWeight: FontWeight.w600)
                  : TextStyles.label(Grey.g63),
            ),
            SizedBox(width: Shape.s(6)),
            BaseControls.toggle(
              SwitchSpec(
                on: doc.animateAll,
                onChanged: (v) {
                  doc.animateAll = v;
                  doc.poke();
                },
              ),
              (_) => PopSwitch(on: doc.animateAll),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final multi = doc.layer.pickedCount > 1;
    final w = doc.layer.kindWord;
    final (word, glyph) = multi
        ? (doc.name, Glyphs.grid)
        : switch (doc.kind) {
            null => ('', null),
            final k => (
              w ?? k.displayName,
              switch (k) {
                LayerKind.text => Glyphs.text,
                LayerKind.camera || LayerKind.environment => Glyphs.camera,
                LayerKind.group => Glyphs.grid,
                LayerKind.image || LayerKind.video => Glyphs.image,
                LayerKind.audio => Glyphs.media,
                _ => Glyphs.shape,
              },
            ),
          };
    final title = multi
        ? (doc.layer.activeMultiKind != null &&
                  doc.layer.totalPickedCount > doc.layer.pickedCount
              ? '${doc.layer.pickedCount}/${doc.layer.totalPickedCount} ${doc.layer.activeMultiKind}'
              : '${doc.layer.pickedCount} layers')
        : doc.name;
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
              Tip(
                word.isNotEmpty ? word : title,
                child: Container(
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
              ),
              SizedBox(width: Shape.s(8)),
              Expanded(
                child: Tip(
                  word.isNotEmpty && word.toLowerCase() != title.toLowerCase()
                      ? '$title · $word'
                      : title,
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
              if (onLinkGroup != null) ...[
                SizedBox(width: Shape.s(6)),
                _LinkGroupButton(onTap: onLinkGroup),
              ],
              if (onMultiOp != null) ...[
                SizedBox(width: Shape.s(4)),
                _MultiOpToggle(value: doc.layer.multiOp, onChanged: onMultiOp),
              ],
              if (onToggleFilter != null) _buildFilterButton(),
              SizedBox(width: Shape.s(8)),
              _buildAnimateAllToggle(doc, compact: compact),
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
  Widget build(BuildContext context) => IconPress(
    (ink) => Glyph(TimelineGlyphs.link, size: Shape.z(11), color: ink),
    key: const ValueKey('inspector-link-group'),
    tip: 'Link selected layers as Group',
    width: Shape.z(22),
    size: Shape.z(20),
    rest: Grey.g10,
    onTap: onTap,
  );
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
      right: onUnlink == null ? Shape.s(6) : Shape.s(1),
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
        if (onUnlink != null)
          IconPress(
            (ink) => Glyph(AppGlyphs.close, size: Shape.z(8), color: ink),
            key: ValueKey('inspector-linked-by-remove-${group.id}'),
            tip: 'Unlink from ${group.name}',
            size: Shape.z(16),
            onTap: onUnlink,
          ),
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

  static ChipLook _filterTabLook() => ChipLook(
    height: 20,
    padX: 6,
    radius: 4,
    fill: null,
    hoverFill: Grey.g15,
    onFill: Grey.light ? Grey.g13 : Grey.g20,
    ink: Grey.light ? Grey.g76 : Grey.g63,
    hoverInk: Grey.g95,
    onInk: Accent.ink,
    onWeight: FontWeight.w600,
    text: (c) => TextStyles.micro(c).copyWith(fontWeight: FontWeight.w500),
  );

  @override
  Widget build(BuildContext context) {
    final tabLook = _filterTabLook();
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
            Chip(
              key: const ValueKey('inspector-kind-all'),
              label: 'All $total',
              on: active == null,
              look: tabLook,
              onTap: () {
                if (active != null) onSelect(null);
              },
            ),
            for (final b in buckets) ...[
              SizedBox(width: Shape.s(2)),
              Chip(
                key: ValueKey('inspector-kind-${b.kind.toLowerCase()}'),
                label: '${b.kind} ${b.count}',
                on: active == b.kind,
                look: tabLook,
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
          Chip(
            key: actionKey,
            label: actionLabel!,
            look: ChipLook.tool,
            onTap: onAction,
          ),
        ],
      ],
    ),
  );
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

    Widget segment(MultiEditOp op, Key key, String tip, String semantic) => Tip(
      tip,
      child: NakedToggleOption<MultiEditOp>(
        key: key,
        value: op,
        enableFeedback: false,
        mouseCursor: SystemMouseCursors.click,
        semanticLabel: semantic,
        builder: (_, st, _) {
          final selected = value == op;
          final hot = st.isHovered || st.isFocused;
          return Container(
            width: Shape.z(24),
            height: Shape.z(20),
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
          );
        },
      ),
    );

    return NakedToggleGroup<MultiEditOp>(
      selectedValue: value,
      onChanged: (v) {
        if (v != null && v != value) onChanged(v);
      },
      child: Container(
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
