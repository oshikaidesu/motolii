// The Looks shelf: saved looks (presets) and elements, applied by double-click.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/storage/io/open_in_host.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Chip, IconPress;
import 'package:motolii/widgets/primitives/grid_columns.dart';
import 'package:motolii/widgets/overlays/tip.dart';
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_footer.dart';
import 'package:motolii/workspace/dock/common/shelf_reveal.dart';
import 'package:motolii/workspace/dock/common/shelf_section.dart';
import 'package:motolii/workspace/dock/looks/look_commands.dart';
import 'package:motolii/workspace/dock/common/shelf_add.dart'
    show ShelfNameField;
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/workspace/dock/common/tile_hover.dart';
import 'package:motolii/workspace/dock/common/tile_moving.dart';
import 'package:motolii/workspace/state/document/command_writes.dart'
    show keepLook;
import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/media/create_service.dart'
    show addElement;
import 'package:motolii/workspace/state/media/shelf_reads.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// Real Look/Element visual preview shared between shelf tiles and the footer.
class LookPreview extends StatelessWidget {
  const LookPreview({
    super.key,
    required this.name,
    required this.picture,
    this.isElement = false,
    this.boost = false,
  });

  final String name;
  final String picture;
  final bool isElement;
  final bool boost;

  @override
  Widget build(BuildContext context) {
    if (picture.isNotEmpty) {
      return ColoredBox(
        color: WindowTokens.well,
        child: TileMoving(picture, playing: true),
      );
    }
    final initial = name.isNotEmpty ? name[0].toUpperCase() : '';
    return ColoredBox(
      color: WindowTokens.well,
      child: Center(
        child: Text(
          initial,
          style: TextStyles.title(
            isElement ? Grey.g63 : InspectorSkin.tonePlace,
          ),
        ),
      ),
    );
  }
}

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

  // Optimistic local state bridges the brief window before the folder watcher refreshes engine listings.
  final _deleted = <String>{};
  final _renamed = <String, (String name, String file)>{};
  String? _renaming;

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

  /// Resolves engine-reported entries against optimistic local renames/deletes.
  List<(String, String)> _effectiveEntries(List<(String, String)> raw) {
    final rawFiles = {for (final (_, f) in raw) f};
    final out = <(String, String)>[];
    final seen = <String>{};
    for (final (name, file) in raw) {
      if (_deleted.contains(file)) continue;
      final override = _renamed[file];
      final effective = override != null && !rawFiles.contains(override.$2)
          ? override
          : (name, file);
      if (_deleted.contains(effective.$2)) continue;
      if (seen.add(effective.$2)) out.add(effective);
    }
    return out;
  }

  void _commitRename(
    String file,
    String oldName,
    String? to,
    Iterable<String> siblingNames,
  ) {
    setState(() => _renaming = null);
    if (to == null) return;
    final trimmed = to.trim();
    if (trimmed.isEmpty || trimmed == oldName) return;
    final taken = {
      for (final n in siblingNames)
        if (n != oldName) n,
    };
    final res = renameUserLook(file, trimmed, taken: taken);
    if (res.error.isNotEmpty || res.newFile == null) {
      c.ws.notice = 'Not renamed: ${res.error}';
      return;
    }
    final nextFile = res.newFile!;
    setState(() {
      var updatedChain = false;
      for (final key in _renamed.keys.toList()) {
        if (_renamed[key]?.$2 == file) {
          _renamed[key] = (trimmed, nextFile);
          updatedChain = true;
        }
      }
      if (!updatedChain) {
        _renamed[file] = (trimmed, nextFile);
      }
      if (c.sel == file) {
        c.mem.sel[c.shelf] = nextFile;
      }
    });
    c.ws.notice = 'Renamed to "$trimmed"';
    c.ws.reread();
  }

  void _deleteLook(String file, String name) {
    final why = deleteUserLook(file);
    if (why.isNotEmpty) {
      c.ws.notice = 'Not deleted: $why';
      return;
    }
    setState(() {
      _deleted.add(file);
      for (final key in _renamed.keys.toList()) {
        if (_renamed[key]?.$2 == file) {
          _deleted.add(key);
          _renamed.remove(key);
        }
      }
      if (_renaming == file) _renaming = null;
      if (c.sel == file) {
        c.mem.sel.remove(c.shelf);
        c.mem.footOpen = false;
      }
    });
    c.ws.notice = 'Deleted "$name"';
    c.ws.reread();
  }

  void _applyEntry(String file, {required bool isElement}) {
    final ws = c.ws;
    if (isElement) {
      ws.after(
        addElement(ws, file, ws.frame / ws.composition.frameRate),
        null,
        (made) => ws.select(made),
      );
      return;
    }
    ws.lookPut(file);
  }

  void _openMenu(
    Offset at,
    String name,
    String file, {
    required bool isElement,
  }) {
    final ws = c.ws;
    final userOwned = isUserLookFile(file);
    final box = _menu.currentContext?.findRenderObject() as RenderBox?;
    _menu.currentState?.show(box?.globalToLocal(at) ?? Offset.zero, [
      if (isElement)
        ContextMenuItem(
          'Place Element',
          () => _applyEntry(file, isElement: true),
        )
      else ...[
        ContextMenuItem('Apply', () => ws.lookPut(file)),
        ContextMenuItem(
          'Apply to New Layer',
          () => ws.lookPut(file, newLayer: true),
        ),
      ],
      if (userOwned) ...[
        const ContextMenuItem.rule(),
        ContextMenuItem('Rename…', () => setState(() => _renaming = file)),
        ContextMenuItem('Delete', () => _deleteLook(file, name)),
      ],
      if (existsFile(file)) ...[
        const ContextMenuItem.rule(),
        ContextMenuItem(revealLabel, () => revealFile(file)),
      ],
    ]);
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
    final looks = _effectiveEntries(presetsOf(ws));
    final elements = _effectiveEntries(elementsOf(ws));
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
    // Filter by chip; if the active chip has no remaining entries (e.g. after deleting the last one), fall back to all.
    if (c.chip != 'All') {
      final byChip = filtered.where((e) => e.$1 == c.chip).toList();
      if (byChip.isNotEmpty) filtered = byChip;
    }
    final selEntry = <(String, String, bool)>[
      for (final (group, items) in filtered)
        for (final (name, file) in items)
          if (file == c.sel) (name, file, group == 'Elements'),
    ].firstOrNull;
    String pictureFor(String file) =>
        resolveLookPicture(file, itemOf(ws, file)?.picture ?? '');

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
                                    final isElement = group == 'Elements';
                                    final picture = pictureFor(file);
                                    final item = ShelfItem(
                                      file,
                                      name,
                                      label: isElement ? 'Element' : 'Look',
                                      picture: picture,
                                    );
                                    final pickedTile = c.sel == file;
                                    final siblingNames = isElement
                                        ? elements.map((e) => e.$1)
                                        : looks.map((e) => e.$1);
                                    final tile = ShelfTile(
                                      item,
                                      look,
                                      key: ValueKey('ws-look-tile-$file'),
                                      picked: pickedTile,
                                      art: (h) => LookPreview(
                                        name: name,
                                        picture: picture,
                                        isElement: isElement,
                                      ),
                                      naming: _renaming == file
                                          ? ShelfNameField(
                                              name,
                                              (to) => _commitRename(
                                                file,
                                                name,
                                                to,
                                                siblingNames,
                                              ),
                                            )
                                          : null,
                                      onTap: () => c.pick(file),
                                      onApply: () => _applyEntry(
                                        file,
                                        isElement: isElement,
                                      ),
                                      onMenu: (at) => _openMenu(
                                        at,
                                        name,
                                        file,
                                        isElement: isElement,
                                      ),
                                    );
                                    if (!pickedTile) {
                                      return ShelfScrollReveal(
                                        selected: false,
                                        footerOpen: false,
                                        identity: file,
                                        child: tile,
                                      );
                                    }
                                    return ListenableBuilder(
                                      listenable: DockHover.secondMayCome,
                                      builder: (_, _) => ShelfScrollReveal(
                                        selected: true,
                                        footerOpen:
                                            selEntry != null &&
                                            (c.mem.footOpen ||
                                                !DockHover.secondMayCome.value),
                                        identity: file,
                                        child: tile,
                                      ),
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
          ListenableBuilder(
            listenable: DockHover.secondMayCome,
            builder: (_, _) {
              final sel = c.foot(selEntry);
              if (sel == null) return const SizedBox.shrink();
              return ShelfFooter(
                preview: LookPreview(
                  key: const ValueKey('looks-footer-preview'),
                  name: sel.$1,
                  picture: pictureFor(sel.$2),
                  isElement: sel.$3,
                ),
                title: sel.$1,
                meta: sel.$3 ? 'Element' : 'Look',
                action: sel.$3 ? 'Place' : 'Apply',
                fresh: sel.$3,
                more: Padding(
                  padding: EdgeInsets.only(right: Shape.s(4)),
                  child: Builder(
                    builder: (b) => IconPress(
                      dockMark(AppGlyphs.more),
                      key: const ValueKey('looks-footer-more'),
                      tip: 'More',
                      onTap: () => _openMenu(
                        (b.findRenderObject() as RenderBox).localToGlobal(
                          Offset.zero,
                        ),
                        sel.$1,
                        sel.$2,
                        isElement: sel.$3,
                      ),
                    ),
                  ),
                ),
                onAction: () => _applyEntry(sel.$2, isElement: sel.$3),
              );
            },
          ),
        ],
      ),
    );
  }
}
