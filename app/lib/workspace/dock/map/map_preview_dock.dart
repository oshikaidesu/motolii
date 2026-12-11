// Fixed-height XO live-preview and similarity dock beneath ShelfMapView, plus compact map tool button.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show IconPress, Pressable;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/workspace/dock/common/tile_colors.dart';

class MiniToolButton extends StatelessWidget {
  const MiniToolButton({
    super.key,
    required this.label,
    required this.onTap,
    this.on = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool on;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, hot) => Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(6),
        vertical: Shape.s(3),
      ),
      decoration: BoxDecoration(
        color: on
            ? WindowTokens.accent.withValues(alpha: 0.2)
            : (hot ? WindowTokens.raised : null),
        borderRadius: Shape.round(3),
      ),
      child: Text(
        label,
        style: TextStyles.micro(
          on ? WindowTokens.accent : (hot ? Grey.g95 : Grey.g76),
        ).copyWith(fontWeight: FontWeight.w600),
      ),
    ),
  );
}

class MapPreviewDock extends StatelessWidget {
  const MapPreviewDock({
    super.key,
    required this.name,
    required this.list,
    required this.tiles,
    required this.palette,
    required this.names,
    required this.groups,
    required this.aspect,
    required this.picked,
    required this.over,
    required this.similarScroll,
    required this.simTileW,
    required this.simTileH,
    required this.gap,
    required this.portrait,
    required this.onStep,
    required this.onHoverEnter,
    required this.onHoverExit,
    required this.onSimilarTap,
    required this.onRecenter,
    required this.buildTileContent,
    this.peek,
    this.onApply,
    this.actionLabel,
  });

  final String name;
  final List<String> list;
  final Map<String, Widget> tiles;
  final Map<String, Color> palette;
  final Map<String, String> names;
  final Map<String, String> groups;
  final double aspect;
  final String? picked;
  final ValueListenable<String?> over;
  final ScrollController similarScroll;
  final double simTileW;
  final double simTileH;
  final double gap;
  final bool portrait;
  final void Function(int by) onStep;
  final ValueChanged<String> onHoverEnter;
  final ValueChanged<String> onHoverExit;
  final ValueChanged<String> onSimilarTap;
  final VoidCallback onRecenter;
  final Widget Function(String id, Widget fallbackTile, Color tint, bool picked)
  buildTileContent;
  final Widget Function(String id)? peek;
  final void Function(String id)? onApply;
  final String Function(String id)? actionLabel;

  @override
  Widget build(BuildContext context) {
    final i = list.indexOf(picked ?? '');
    final canPrev = i > 0;
    final canNext = i >= 0 && i < list.length - 1;
    Widget arrow(String key, int by, bool enabled) => Opacity(
      opacity: enabled ? 1.0 : 0.32,
      child: Transform.flip(
        flipX: by < 0,
        child: IconPress(
          dockMark(AppGlyphs.chevron),
          key: ValueKey('ws-map-$name-$key'),
          tip: by < 0 ? 'Previous' : 'Next',
          ink: enabled ? null : Grey.g38,
          onTap: enabled ? () => onStep(by) : null,
        ),
      ),
    );
    final previewH = portrait ? Shape.z(36) : Shape.z(44);
    final previewSection = ValueListenableBuilder<String?>(
      valueListenable: over,
      builder: (context, hovered, _) {
        final id = (hovered != null && tiles.containsKey(hovered))
            ? hovered
            : (picked != null && tiles.containsKey(picked))
            ? picked
            : null;
        if (id == null) {
          return const SizedBox.shrink();
        }
        final tint = palette[id] ?? WindowTokens.accent;
        final group = groups[id];
        final previewW = (previewH * aspect).clamp(
          previewH,
          portrait ? Shape.z(70) : Shape.z(92),
        );
        return Row(
          children: [
            ClipRRect(
              borderRadius: Shape.round(4),
              child: Container(
                width: previewW,
                height: previewH,
                decoration: BoxDecoration(
                  color: WindowTokens.well,
                  border: Border.all(color: tint.withValues(alpha: 0.55)),
                  borderRadius: Shape.round(4),
                ),
                child: peek?.call(id) ?? tiles[id],
              ),
            ),
            SizedBox(width: Shape.s(8)),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    names[id] ?? id.split('/').last,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.name(Grey.g95)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  SizedBox(height: Shape.s(2)),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: tint,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: Shape.s(4)),
                      Flexible(
                        child: Text(
                          group != null && group.isNotEmpty
                              ? '$group · ${hovered == id ? 'Preview' : 'Selected'}'
                              : (hovered == id ? 'Preview' : 'Selected'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.micro(Grey.g63),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (onApply != null &&
                (actionLabel?.call(id) ?? '').toLowerCase() == 'remove') ...[
              SizedBox(width: Shape.s(6)),
              MiniToolButton(
                label: actionLabel!.call(id),
                on: false,
                onTap: () => onApply!(id),
              ),
            ],
          ],
        );
      },
    );

    final similarRow = list.length > 1
        ? Row(
            children: [
              arrow('prev', -1, canPrev),
              Flexible(
                child: SingleChildScrollView(
                  controller: similarScroll,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final id in list)
                        Padding(
                          padding: EdgeInsets.only(right: gap),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            onEnter: (_) => onHoverEnter(id),
                            onExit: (_) => onHoverExit(id),
                            child:
                                GestureDetector(
                                  onTap: () => onSimilarTap(id),
                                  child: Tip(
                                    names[id] ?? id.split('/').last,
                                    child: Container(
                                      key: ValueKey('ws-alike-$name-$id'),
                                      width: simTileW,
                                      height: simTileH,
                                      decoration: BoxDecoration(
                                        borderRadius: Shape.round(3),
                                        border: Border.all(
                                          color: picked == id
                                              ? WindowTokens.accent
                                              : WindowTokens.line,
                                          width: picked == id ? 1.5 : 1,
                                        ),
                                      ),
                                      child: ClipRRect(
                                        borderRadius: Shape.round(2),
                                        child: buildTileContent(
                                          id,
                                          tiles[id]!,
                                          palette[id] ?? WindowTokens.accent,
                                          picked == id,
                                        ),
                                      ),
                                    ),
                                  ),
                                ).withHints([
                                  const ActionHint.lmb('select'),
                                  if (onApply != null)
                                    const ActionHint.dblClick('apply'),
                                ]),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              arrow('next', 1, canNext),
              IconPress(
                dockMark(AppGlyphs.reload),
                key: ValueKey('ws-map-$name-refresh'),
                tip: 'Re-center similar list',
                on: i > 0,
                onTap: onRecenter,
              ),
            ],
          )
        : Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Similar items appear here once picked',
              style: TextStyles.micro(Grey.g44),
            ),
          );

    if (portrait) {
      return Container(
        key: ValueKey('ws-alike-$name'),
        height: Shape.z(86),
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(8),
          vertical: Shape.s(5),
        ),
        decoration: BoxDecoration(
          color: WindowTokens.card,
          border: Border(top: BorderSide(color: WindowTokens.line)),
        ),
        child: Column(
          children: [
            SizedBox(height: Shape.z(42), child: previewSection),
            Container(
              height: 1,
              margin: EdgeInsets.symmetric(vertical: Shape.s(3)),
              color: WindowTokens.line,
            ),
            Expanded(child: similarRow),
          ],
        ),
      );
    }

    return Container(
      key: ValueKey('ws-alike-$name'),
      height: Shape.z(58),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(5),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        border: Border(top: BorderSide(color: WindowTokens.line)),
      ),
      child: Row(
        children: [
          Expanded(flex: 5, child: previewSection),
          if (list.length > 1) ...[
            Container(
              width: 1,
              height: Shape.z(32),
              margin: EdgeInsets.symmetric(horizontal: Shape.s(6)),
              color: WindowTokens.line,
            ),
            Expanded(flex: 4, child: similarRow),
          ],
        ],
      ),
    );
  }
}
