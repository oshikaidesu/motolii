// The Create shelf: its tiles in groups (layers, shapes, expressions, solids, materials, lights, pasted code), and the
// footer for the picked tile.
import 'package:motolii/workspace/dock/common/tile_moving.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart' show existsFile, modifiedOf;
import 'package:motolii/storage/io/open_in_host.dart';

import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/grid_columns.dart';
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_footer.dart';
import 'package:motolii/workspace/dock/create/shelf_masonry.dart';
import 'package:motolii/workspace/dock/common/shelf_reveal.dart';
import 'package:motolii/workspace/dock/common/shelf_section.dart';
import 'package:motolii/workspace/dock/create/built_in_tiles.dart';
import 'package:motolii/workspace/dock/create/code_file.dart';
import 'package:motolii/workspace/dock/create/create_catalog.dart';
import 'package:motolii/workspace/dock/create/create_commands.dart';
import 'package:motolii/workspace/dock/create/create_tile.dart';
import 'package:motolii/workspace/dock/create/expressions.dart';
import 'package:motolii/workspace/state/extensions/tiles/code_tiles.dart';
import 'package:motolii/workspace/state/extensions/tiles/copies_tiles.dart';
import 'package:motolii/workspace/dock/create/create_preview.dart';
import 'package:motolii/workspace/state/extensions/tiles/create_tiles.dart';
import 'package:motolii/workspace/state/extensions/tiles/material_tiles.dart';
import 'package:motolii/workspace/dock/common/shelf_add.dart';
import 'package:motolii/workspace/state/media/shelf_items.dart'
    show shelfAdded, shelfRename;
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/workspace/dock/common/tile_hover.dart';
import 'package:motolii/workspace/state/media/create_service.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;

/// The Create shelf: filter chips above grouped tiles, and a footer for the selected tile.
class CreateShelf extends StatefulWidget {
  const CreateShelf(this.c, {super.key});
  final ShelfContext c;

  @override
  State<CreateShelf> createState() => _CreateShelfState();
}

class _CreateShelfState extends State<CreateShelf> {
  final _menu = GlobalKey<ContextMenuState>();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _showMenu(Offset at, List<ContextMenuItem> items) {
    final box = _menu.currentContext?.findRenderObject() as RenderBox?;
    _menu.currentState?.show(box?.globalToLocal(at) ?? Offset.zero, items);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final shapesGroup = builtInGroups.firstWhere((g) => g.$1 == 'Shapes');
    final expressionGroup = builtInGroups.firstWhere(
      (g) => g.$1 == 'Expression',
    );
    final makes = [
      builtInGroups.first, // Layers
      shapesGroup, // Shapes (parametric built-ins)
      vectorShapeGroup(c.ws), // Vector Shapes (static SVG/path shapes)
      generatorGroup(c.ws), // Generators (Cavalry, repeats, pasted JS/shaders)
      elementGroup(c.ws),
      (expressionGroup.$1, [...expressionGroup.$2, ...expressionsOf(c.ws)]),
      solidGroupOf(),
      materialGroupOf(),
      lightGroup,
    ].where((e) => e.$2.isNotEmpty).toList();
    final rFiles = recipeFiles();
    // A pasted code file's tile is drawn again when the file has changed since (code_tiles.dart).
    CodeTiles.ask([
      for (final (_, items) in makes)
        for (final m in items)
          if (m.pasted) m.file!,
    ], () => codeTilesDrawn.value++);
    bool matchesTile(CreateTile m) {
      if (c.hit(m.name)) return true;
      final q = c.query.trim().toLowerCase();
      if (q.isEmpty || !m.customUi) return false;
      return q == 'vism' ||
          q == '#vism' ||
          q == 'custom' ||
          q == 'custom-ui' ||
          q == '#custom-ui';
    }

    final vismCount = makes.expand((e) => e.$2).where((m) => m.customUi).length;
    var groups = [
      for (final (g, items) in makes)
        if (c.chip == 'All' || c.chip == g || c.chip == '#vism')
          (
            g,
            items
                .where(
                  (m) => (c.chip != '#vism' || m.customUi) && matchesTile(m),
                )
                .toList(),
          ),
    ].where((e) => e.$2.isNotEmpty).toList();
    if (groups.isEmpty && c.query.trim().isNotEmpty) {
      // Nothing matches the query as typed, so show the nearest five, each in its own group.
      // Matching uses the tile's name alone. With the group name included, "Material" pulled in every material for any query.
      // RapidFuzz's WRatio of a misspelled word to its tile is 77 or more (bubbel/Bubble 83, lacker/Lacquer 77, clth/Cloth 89).
      // For a word and a tile it does not mean it is 72 or less (butterfly/Bubble 49, empty/Gem 72).
      // A Japanese query is matched by meaning (WordNet scores), so all those matches are kept.
      final near = c.near([
        for (final (_, items) in makes)
          for (final m in items) (m.id, m.name, ''),
      ], least: c.query.runes.every((r) => r < 128) ? 75 : 0);
      groups = [
        for (final (g, items) in makes)
          if (c.chip == 'All' || c.chip == g || c.chip == '#vism')
            (
              g,
              [
                for (final id in near)
                  ...items.where(
                    (m) => m.id == id && (c.chip != '#vism' || m.customUi),
                  ),
              ],
            ),
      ].where((e) => e.$2.isNotEmpty).toList();
    }
    final pickedTile = makes
        .expand((e) => e.$2)
        .where((m) => m.id == c.sel)
        .firstOrNull;
    return ContextMenu(
      key: _menu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilterChips(
            [
              ('All', makes.fold<int>(0, (s, e) => s + e.$2.length)),
              if (vismCount > 0) ('#vism', vismCount),
              for (final (g, items) in makes) (g, items.length),
            ],
            active: c.chip,
            onPick: c.pickChip,
          ),
          Expanded(
            child: groups.isEmpty
                ? EmptyShelf(c.query)
                : LayoutBuilder(
                    builder: (context, box) {
                      final baseLook = shelfLooks['Create']!;
                      final look = baseLook.withCell(c.mem.fxTileSize);
                      Widget tileFor(CreateTile m) {
                        final selected = c.sel == m.id;
                        final content =
                            m.file != null && (m.pasted || shelfAdded(m.file!))
                            ? _OwnTile(
                                m,
                                c,
                                rFiles,
                                onShowMenu: _showMenu,
                                key: ValueKey('ws-own-${m.file}'),
                              )
                            : () {
                                final src = createTileFile(m, c.ws, rFiles);
                                return _makeTile(
                                  m,
                                  c,
                                  rFiles,
                                  onMenu: src == null
                                      ? null
                                      : (at) => _showMenu(at, [
                                          ContextMenuItem(
                                            revealLabel,
                                            () => revealFile(src),
                                          ),
                                        ]),
                                );
                              }();
                        if (!selected) {
                          return ShelfScrollReveal(
                            selected: false,
                            footerOpen: false,
                            identity: m.id,
                            child: content,
                          );
                        }
                        return ListenableBuilder(
                          listenable: DockHover.secondMayCome,
                          builder: (_, _) => ShelfScrollReveal(
                            selected: true,
                            footerOpen:
                                pickedTile != null &&
                                (c.mem.footOpen ||
                                    !DockHover.secondMayCome.value),
                            identity: m.id,
                            child: content,
                          ),
                        );
                      }

                      // Single-column LeftDock: true SliverGrid.builder virtualization so off-screen
                      // sections mount zero tiles, zero TileMoving listeners, and zero disk requests.
                      if (gridColumns(box.maxWidth, 300, max: 4) == 1) {
                        const gap = 3.0;
                        final pad = EdgeInsets.fromLTRB(
                          Shape.s(4),
                          look.top,
                          Shape.s(4),
                          WindowTokens.gutter,
                        );
                        final wide = box.maxWidth - pad.horizontal;
                        final across = gridColumns(
                          wide,
                          look.sized ? Shape.z(look.cell) : look.cell,
                          gap: gap,
                          min: c.mem.fxTileSize >= 120 ? 1 : look.min,
                        );
                        final extent =
                            gridCellWidth(wide, across, gap: gap) /
                                look.aspect +
                            Shape.z(ShelfTile.bar);
                        return RawScrollbar(
                          controller: _scroll,
                          child: CustomScrollView(
                            controller: _scroll,
                            primary: false,
                            slivers: [
                              for (final (g, items) in groups) ...[
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                      bottom: WindowTokens.gutter,
                                    ),
                                    child: ShelfSection(
                                      g,
                                      count: items.length,
                                      hue: items.first.hue,
                                      folded:
                                          c.query.isEmpty &&
                                          c.mem.createFolded.contains(g),
                                      onTap: () => c.set(
                                        () => c.mem.createFolded.contains(g)
                                            ? c.mem.createFolded.remove(g)
                                            : c.mem.createFolded.add(g),
                                      ),
                                    ),
                                  ),
                                ),
                                if (!(c.query.isEmpty &&
                                    c.mem.createFolded.contains(g)))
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
                                      itemBuilder: (_, i) => tileFor(items[i]),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        );
                      }
                      return ShelfMasonry(
                        weights: [
                          for (final (_, items) in groups) 1 + items.length / 3,
                        ],
                        children: [
                          for (final (g, items) in groups)
                            Padding(
                              padding: const EdgeInsets.only(
                                bottom: WindowTokens.gutter,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ShelfSection(
                                    g,
                                    count: items.length,
                                    hue: items.first.hue,
                                    folded:
                                        c.query.isEmpty &&
                                        c.mem.createFolded.contains(g),
                                    onTap: () => c.set(
                                      () => c.mem.createFolded.contains(g)
                                          ? c.mem.createFolded.remove(g)
                                          : c.mem.createFolded.add(g),
                                    ),
                                  ),
                                  if (!(c.query.isEmpty &&
                                      c.mem.createFolded.contains(g))) ...[
                                    const SizedBox(height: WindowTokens.gutter),
                                    ShelfGrid(
                                      look,
                                      shrinkWrap: true,
                                      count: items.length,
                                      tile: (i) => tileFor(items[i]),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                        ],
                      );
                    },
                  ),
          ),
          ListenableBuilder(
            listenable: DockHover.secondMayCome,
            builder: (_, _) {
              final sel = c.foot(pickedTile);
              if (sel == null) return const SizedBox.shrink();
              final putsOnPicked = switch (sel.file) {
                final f? when isSolidFile(f) =>
                  c.ws.selected != null && c.ws.layer?.kind == LayerKind.solid,
                _ =>
                  sel.onPicked ||
                      (shadingOfTile.containsKey(sel.name) &&
                          c.ws.selected != null),
              };
              final isModifierTile =
                  sel.onPicked || shadingOfTile.containsKey(sel.name);
              return ShelfFooter(
                preview: SizedBox(
                  width: Shape.z(34),
                  height: Shape.z(34),
                  child: ClipRRect(
                    borderRadius: Shape.round(4),
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: Grey.g13),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [_makeArt(sel, c, true, rFiles)],
                      ),
                    ),
                  ),
                ),
                title: isModifierTile ? sel.name : '${sel.name} layer',
                meta:
                    c.mem.trouble[sel.name] ??
                    'At ${c.ws.timecode()} · ${sel.what}',
                action: putsOnPicked ? 'Put on' : 'Create',
                // A tile creates a new layer unless it modifies the picked layer (expression, material, or custom 3D solid on a solid layer).
                fresh: !putsOnPicked,
                onAction: () => CreateCommands(c).make(sel),
              );
            },
          ),
        ],
      ),
    );
  }
}

/// One Create tile in the shelf's look. [naming] replaces the name while it is being renamed; [onMenu] is called with the position of a right click.
Widget _makeTile(
  CreateTile m,
  ShelfContext c,
  Map<String, String> rFiles, {
  Key? key,
  Widget? naming,
  ValueChanged<Offset>? onMenu,
}) {
  final sel = c.sel == m.id;
  final makes =
      projectOpen(c.ws) &&
      (m.recipe
          ? hasScript(c.ws, m.name)
          : m.name == 'Copy Background' ||
                layerOfTile.containsKey(m.name) ||
                shadingOfTile.containsKey(m.name) ||
                m.onPicked ||
                m.pasted ||
                hasElement(c.ws, m.name));
  return ShelfTile(
    ShelfItem(m.id, m.name, about: m.what),
    shelfLooks['Create']!,
    key: key,
    picked: sel,
    naming: naming,
    onMenu: onMenu,
    onTap: () => c.pick(m.id),
    // A double-click creates it, in one undo step.
    onApply: makes ? () => CreateCommands(c).make(m) : null,
    art: (h) => _makeArt(m, c, sel || h, rFiles),
    over: (_) => [
      if (m.customUi)
        Align(
          alignment: Alignment.topRight,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: Shape.s(4),
              vertical: Shape.s(1),
            ),
            decoration: BoxDecoration(
              color: WindowTokens.scrim,
              borderRadius: Shape.round(3),
              border: Border.all(color: WindowTokens.hairline),
            ),
            child: Text(
              'vism',
              style: TextStyles.micro(Grey.g91).copyWith(
                fontSize: TextStyles.px(8),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        )
      else if (m.key.isNotEmpty)
        Align(
          alignment: Alignment.topRight,
          child: Text(m.key, style: TextStyles.micro(dockInk(sel, Grey.g56))),
        ),
    ],
  );
}

/// A tile's art: real disk-cached engine renders for recipes, 3D solids, lights,
/// shapes/text, elements, expressions, materials, and pasted code; crisp glyph
/// fallback only for abstract utilities (Camera, Null, Adjustment, Empty).
Widget _makeArt(
  CreateTile m,
  ShelfContext c,
  bool sel,
  Map<String, String> rFiles,
) {
  Widget mark() => Center(
    child: Glyph(m.g, size: Shape.z(26), color: m.hue),
  );
  if (m.recipe && hasScript(c.ws, m.name)) {
    return Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: CreateTiles.drawn,
        builder: (_, _, _) {
          final file = rFiles[m.name];
          return switch (CreateTiles.ofRecipe(m.name, file: file)) {
            '' when CreateTiles.isPendingRecipe(m.name, file: file) =>
              TileLoading(child: mark()),
            '' => RecipeMotionView(
              m.name,
              fallback: Padding(
                padding: EdgeInsets.all(Shape.s(6)),
                child: mark(),
              ),
            ),
            final p => TileMoving(p, playing: true),
          };
        },
      ),
    );
  }
  if (m.pasted) {
    // Pasted code: a few seconds of what it draws, as one looping file (code_tiles.dart). The key holds the time it was
    // drawn, because an Image keeps showing the old picture of a file of the same name.
    return Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: codeTilesDrawn,
        builder: (_, _, _) {
          final drawn = CodeTiles.home(m.file!);
          return existsFile(drawn)
              ? TileMoving(
                  drawn,
                  playing: true,
                  key: ValueKey(
                    '$drawn ${(modifiedOf(drawn) ?? DateTime.fromMillisecondsSinceEpoch(0)).millisecondsSinceEpoch}',
                  ),
                )
              : (CodeTiles.isPending(m.file!)
                    ? TileLoading(child: mark())
                    : mark());
        },
      ),
    );
  }
  if (m.file case final f? when isSolidFile(f)) {
    return Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: CreateTiles.drawn,
        builder: (_, _, _) => switch (CreateTiles.ofSolid(m.name, f)) {
          '' when CreateTiles.isPendingSolid(m.name, f) => TileLoading(
            child: mark(),
          ),
          '' => mark(),
          final p => TileMoving(p, playing: sel),
        },
      ),
    );
  }
  if (m.file case final f? when f.endsWith('.mat')) {
    return Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: CreateTiles.drawn,
        builder: (_, _, _) => switch (CreateTiles.ofCustomMaterial(m.name, f)) {
          '' when CreateTiles.isPendingCustomMaterial(m.name, f) => TileLoading(
            child: mark(),
          ),
          '' => mark(),
          final p => TileMoving(p, playing: sel),
        },
      ),
    );
  }
  if (m.file case final f? when !f.endsWith('.mat') && !isSolidFile(f)) {
    // An expression/relation/CSS: drawn by the engine like an effect's tile and played whenever visible on screen (copies_tiles.dart).
    return Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: CopiesTiles.drawn,
        builder: (_, _, _) => switch (CopiesTiles.of(f)) {
          '' when CopiesTiles.isPending(f) => TileLoading(child: mark()),
          '' => mark(),
          final p => TileMoving(p, playing: true),
        },
      ),
    );
  }
  if (shadingOfTile[m.name] case final w?) {
    // A material: a ball wearing it, drawn by the engine (material_tiles.dart).
    return Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: MaterialTiles.drawn,
        builder: (_, _, _) => switch (MaterialTiles.of(w)) {
          '' when MaterialTiles.isPending(w) => TileLoading(child: mark()),
          '' => mark(),
          final p => TileMoving(p, playing: sel),
        },
      ),
    );
  }
  if (CreateTiles.hasBuiltIn(m.name)) {
    return Positioned.fill(
      child: ValueListenableBuilder(
        valueListenable: CreateTiles.drawn,
        builder: (_, _, _) => switch (CreateTiles.ofBuiltIn(m.name)) {
          '' when CreateTiles.isPendingBuiltIn(m.name) => TileLoading(
            child: mark(),
          ),
          '' => mark(),
          final p => TileMoving(p, playing: sel),
        },
      ),
    );
  }
  if (!layerOfTile.containsKey(m.name)) {
    if (elementFile(c.ws, m.name) case final elFile?) {
      return Positioned.fill(
        child: ValueListenableBuilder(
          valueListenable: CreateTiles.drawn,
          builder: (_, _, _) => switch (CreateTiles.ofElement(m.name, elFile)) {
            '' when CreateTiles.isPendingElement(m.name, elFile) => TileLoading(
              child: mark(),
            ),
            '' => mark(),
            final p => TileMoving(p, playing: true),
          },
        ),
      );
    }
  }
  return mark();
}

/// A tile for an item the user added or pasted, with Rename… on its menu (library tiles have none), and for pasted
/// code a way to its file
/// The new name is stored beside the file and never changes the file (shelf_add.dart shelfRename).
class _OwnTile extends StatefulWidget {
  const _OwnTile(
    this.m,
    this.c,
    this.rFiles, {
    required this.onShowMenu,
    super.key,
  });
  final CreateTile m;
  final ShelfContext c;
  final Map<String, String> rFiles;
  final void Function(Offset at, List<ContextMenuItem> items) onShowMenu;
  @override
  State<_OwnTile> createState() => _OwnTileState();
}

class _OwnTileState extends State<_OwnTile> {
  bool _naming = false;

  void _renamed(String? to) {
    setState(() => _naming = false);
    final m = widget.m, ws = widget.c.ws;
    if (to == null || to.trim() == m.name) return;
    if (m.pasted) {
      // Avoid giving two pasted tiles the same name: CodeFile.rename appends
      // " 2", " 3", ... when the chosen name is already taken (B150).
      CodeFile(m.file!).rename(
        to,
        taken: {
          for (final other in codeFiles())
            if (other.file != m.file) other.name,
        },
      );
      return widget.c.set(() {});
    }
    final why = shelfRename(
      ws,
      m.file!,
      to,
      createNames(ws).difference({m.name}),
    );
    if (why.isNotEmpty) ws.notice = 'Not renamed: $why';
  }

  @override
  Widget build(BuildContext context) => _makeTile(
    widget.m,
    widget.c,
    widget.rFiles,
    naming: _naming ? ShelfNameField(widget.m.name, _renamed) : null,
    onMenu: (at) => widget.onShowMenu(at, [
      ContextMenuItem('Rename…', () => setState(() => _naming = true)),
      if (widget.m.file case final f? when existsFile(f))
        ContextMenuItem(revealLabel, () => revealFile(f)),
      if (widget.m.pasted && widget.m.file != null) ...[
        const ContextMenuItem.rule(),
        ContextMenuItem('Delete', () {
          CodeFile(widget.m.file!).delete();
          widget.c.ws.notice = 'Removed "${widget.m.name}"';
          widget.c.set(() {});
        }),
      ],
    ]),
  );
}
