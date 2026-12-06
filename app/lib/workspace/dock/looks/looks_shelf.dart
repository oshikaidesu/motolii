// The Looks shelf: saved looks (presets) and elements, applied by double-click.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/reveal_in_finder.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/context_menu.dart';
import 'package:motolii/widgets/controls.dart' show Chip;
import 'package:motolii/widgets/grid_columns.dart';
import 'package:motolii/widgets/tip.dart';
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_footer.dart';
import 'package:motolii/workspace/dock/common/shelf_section.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/shelf/shelf_looks.dart';
import 'package:motolii/workspace/shelf/shelf_tile.dart';
import 'package:motolii/workspace/shelf/tile_colors.dart';
import 'package:motolii/workspace/state/document/command_writes.dart'
    show keepLook;
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/engine_access.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// The Looks shelf: saved looks and elements as tiles.
class LooksShelf extends StatefulWidget {
  const LooksShelf(this.c, {super.key});
  final ShelfContext c;
  @override
  State<LooksShelf> createState() => _LooksShelfState();
}

class _LooksShelfState extends State<LooksShelf> {
  final _menu = GlobalKey<ContextMenuState>();
  final _scroll = ScrollController();
  ShelfContext get c => widget.c;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _saveCurrentLook() {
    final ws = c.ws, l = ws.layer;
    if (!projectOpen(ws) || l == null) return;
    keepLook(ws, l.id, l.name, (done, why) {
      ws.notice = done ? 'Look saved: ${l.name}' : 'Not saved: $why';
      ws.reread();
    });
  }

  @override
  Widget build(BuildContext context) {
    WorkspaceScope.of(context, {
      WorkspaceAspect.picked,
      WorkspaceAspect.structure,
    });
    final ws = c.ws;
    if (!projectOpen(ws)) return EmptyShelf(c.query);
    final baseLook = shelfLooks['Looks']!;
    final look = baseLook.withCell(c.mem.fxTileSize);
    final looks = presetsOf(ws);
    final elements = elementsOf(ws);
    final picked = ws.layer;
    final saveButton = Tip(
      picked != null
          ? 'Save "${picked.name}" as a Look'
          : 'Select a layer to save as a Look',
      child: Chip(
        key: const ValueKey('looks-save'),
        label: '+ Save Look',
        onTap: picked != null ? _saveCurrentLook : null,
      ),
    );
    if (looks.isEmpty && elements.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              WindowTokens.inset,
              Shape.s(6),
              WindowTokens.inset,
              Shape.s(2),
            ),
            child: Row(children: [const Spacer(), saveButton]),
          ),
          Expanded(
            child: EmptyShelf(
              c.query,
              said: 'No looks yet. Select a layer and click + Save Look.',
            ),
          ),
        ],
      );
    }
    final all = <(String, String, String)>[
      for (final (name, file) in looks) (file, name, 'Looks'),
      for (final (name, file) in elements) (file, name, 'Elements'),
    ];
    var filtered = [
      if (looks.isNotEmpty)
        (
          'Looks',
          [
            for (final (name, file) in looks)
              if (c.hit(name)) (name, file),
          ],
        ),
      if (elements.isNotEmpty)
        (
          'Elements',
          [
            for (final (name, file) in elements)
              if (c.hit(name)) (name, file),
          ],
        ),
    ].where((e) => e.$2.isNotEmpty).toList();
    // Fuzzy search when the exact match finds nothing.
    if (filtered.isEmpty && c.query.trim().isNotEmpty) {
      final near = c.near(all);
      filtered = [
        (
          'Looks',
          [for (final id in near) ...looks.where((e) => e.$2 == id).take(1)],
        ),
        (
          'Elements',
          [for (final id in near) ...elements.where((e) => e.$2 == id).take(1)],
        ),
      ].where((e) => e.$2.isNotEmpty).toList();
    }
    // Filter by chip.
    if (c.chip != 'All') {
      filtered = filtered.where((e) => e.$1 == c.chip).toList();
    }
    final sel = c.foot(
      filtered.expand((e) => e.$2).where((e) => e.$2 == c.sel).firstOrNull,
    );
    return ContextMenu(
      key: _menu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: FilterChips(
                  [
                    ('All', looks.length + elements.length),
                    if (looks.isNotEmpty) ('Looks', looks.length),
                    if (elements.isNotEmpty) ('Elements', elements.length),
                  ],
                  active: c.chip,
                  onPick: c.pickChip,
                ),
              ),
              Padding(
                padding: EdgeInsets.only(right: WindowTokens.inset),
                child: saveButton,
              ),
            ],
          ),
          Expanded(
            child: filtered.isEmpty
                ? EmptyShelf(c.query)
                : LayoutBuilder(
                    builder: (context, box) {
                      const gap = 3.0;
                      final pad = EdgeInsets.fromLTRB(
                        Shape.s(4),
                        look.top,
                        Shape.s(4),
                        WindowTokens.inset,
                      );
                      final wide = box.maxWidth - pad.horizontal;
                      final across = gridColumns(
                        wide,
                        look.sized ? Shape.z(look.cell) : look.cell,
                        gap: gap,
                        min: c.mem.fxTileSize >= 120 ? 1 : look.min,
                      );
                      final extent =
                          gridCellWidth(wide, across, gap: gap) / look.aspect +
                          Shape.z(ShelfTile.bar);
                      // Direct SliverGrid.builder per section preserves full virtualization even with 500+ looks.
                      return RawScrollbar(
                        controller: _scroll,
                        child: CustomScrollView(
                          controller: _scroll,
                          primary: false,
                          slivers: [
                            for (final (group, items) in filtered) ...[
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    bottom: WindowTokens.gutter,
                                  ),
                                  child: ShelfSection(
                                    group,
                                    count: items.length,
                                    hue: group == 'Looks'
                                        ? InspectorSkin.tonePlace
                                        : Grey.g76,
                                  ),
                                ),
                              ),
                              SliverPadding(
                                padding: pad,
                                sliver: SliverGrid.builder(
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: across,
                                        crossAxisSpacing: gap,
                                        mainAxisSpacing: gap,
                                        mainAxisExtent: extent,
                                      ),
                                  itemCount: items.length,
                                  itemBuilder: (_, i) {
                                    final (name, file) = items[i];
                                    final item =
                                        itemOf(ws, file) ??
                                        ShelfItem(file, name);
                                    return ShelfTile(
                                      item,
                                      look,
                                      picked: c.sel == file,
                                      onTap: () => c.pick(file),
                                      onApply: () => ws.lookPut(file),
                                      onMenu: (at) {
                                        final box =
                                            _menu.currentContext
                                                    ?.findRenderObject()
                                                as RenderBox?;
                                        _menu.currentState?.show(
                                          box?.globalToLocal(at) ?? Offset.zero,
                                          [
                                            ContextMenuItem(
                                              'Apply',
                                              () => ws.lookPut(file),
                                            ),
                                            ContextMenuItem(
                                              'Apply to New Layer',
                                              () => ws.lookPut(
                                                file,
                                                newLayer: true,
                                              ),
                                            ),
                                            if (existsFile(file)) ...[
                                              const ContextMenuItem.rule(),
                                              ContextMenuItem(
                                                revealLabel,
                                                () => revealFile(file),
                                              ),
                                            ],
                                          ],
                                        );
                                      },
                                    );
                                  },
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
          ),
          if (sel != null)
            ShelfFooter(
              preview: dockBadge(AppGlyphs.files, Grey.g76, size: Shape.z(34)),
              title: sel.$1,
              meta: sel.$1 == sel.$2 ? 'Look' : sel.$2,
              action: 'Apply',
              onAction: () => ws.lookPut(sel.$2),
            ),
        ],
      ),
    );
  }
}
