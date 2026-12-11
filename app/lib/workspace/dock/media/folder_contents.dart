// The contents of the open folder in the Media shelf: what is listed, narrowed by the search and the chips.
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/storage/io/open_in_host.dart';
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/media/file_footer.dart';
import 'package:motolii/workspace/dock/media/file_node.dart';
import 'package:motolii/workspace/dock/media/file_tile.dart';
import 'package:motolii/workspace/dock/media/folder_crumbs.dart';
import 'package:motolii/workspace/dock/media/folder_navigation.dart';
import 'package:motolii/workspace/dock/media/media_commands.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/dock/common/tile_hover.dart';

/// The contents of the open folder: breadcrumbs, the chips of the kinds found, the tiles or rows, and the footer for
/// the picked file. While searching, it shows what the search finds under the open location.
class FolderContents extends StatefulWidget {
  const FolderContents(this.c, this.media, {super.key});
  final ShelfContext c;

  /// What the shelf keeps between builds: the folders read, the files picked.
  final MediaController media;
  @override
  State<FolderContents> createState() => _FolderContentsState();
}

class _FolderContentsState extends State<FolderContents> {
  final _menu = GlobalKey<ContextMenuState>();

  void _showMenu(Offset at, List<ContextMenuItem> items) {
    final box = _menu.currentContext?.findRenderObject() as RenderBox?;
    _menu.currentState?.show(box?.globalToLocal(at) ?? Offset.zero, items);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c, media = widget.media;
    final path = folderPathOf(c, media, c.mem.folder), here = path.last;
    final root = here.disk
        ? here
        : path.first; // On the disk a search stays within the open folder.
    final searching = c.query.isNotEmpty;
    final List<FileNode> items;
    if (searching) {
      final found = <FileNode>[];
      final allFiles = <FileNode>[];
      void walk(FileNode n, int depth) {
        for (final k in media.kidsOf(n)) {
          if (k.folder) {
            if (depth < 4) walk(k, depth + 1);
          } else {
            allFiles.add(k);
            if (ShelfTags.hit(
              c.query,
              k.name,
              media.tags.of('Media', k.id, {
                kindLabelOf(k).toLowerCase(),
                if (k.id.contains('.')) k.id.split('.').last.toLowerCase(),
              }),
            )) {
              found.add(k);
            }
          }
        }
      }

      walk(root, 0);
      final unique = {for (final n in found) n.id: n};
      final qTrim = c.query.trim();
      if (qTrim.isNotEmpty &&
          (unique.isEmpty || (qTrim.length >= 2 && unique.length < 6))) {
        final ascii = qTrim.runes.every((r) => r < 128);
        final byId = {for (final n in allFiles) n.id: n};
        final near = c.near(
          [
            for (final n in byId.values)
              if (!unique.containsKey(n.id))
                (n.id, '${n.name} ${kindLabelOf(n)}', ''),
          ],
          least: ascii ? (unique.isEmpty ? 58 : 72) : 0,
          limit: 20,
        );
        for (final id in near) {
          if (byId[id] case final n?) unique[id] = n;
        }
      }
      items = unique.values
          .toList(); // A file in use appears twice, so keep one per id.
    } else {
      if (c.mem.mediaDeep) {
        // Lists the files of the folder and of every folder below it together.
        final all = <FileNode>[];
        void below(FileNode f, int depth) {
          if (f.disk && !media.listed(f) && depth > 0) media.readFolder(f.id);
          for (final k in media.kidsOf(f)) {
            if (k.folder) {
              if (depth < 4) below(k, depth + 1);
            } else {
              all.add(k);
            }
          }
        }

        below(here, 0);
        items = [...media.kidsOf(here).where((k) => k.folder), ...all];
      } else {
        items = [
          ...media.kidsOf(here).where((k) => k.folder),
          ...media.kidsOf(here).where((k) => !k.folder),
        ];
      }
    }
    final kinds = <String, int>{};
    for (final n in items) {
      kinds.update(kindLabelOf(n), (v) => v + 1, ifAbsent: () => 1);
    }
    final chip = kinds.containsKey(c.chip) ? c.chip : 'All';
    final shown = chip == 'All'
        ? items
        : items.where((n) => kindLabelOf(n) == chip).toList();
    final pickedNode = shown
        .where((n) => n.id == c.sel && !n.folder)
        .firstOrNull;
    return ContextMenu(
      key: _menu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FolderCrumbs(path, c, media, searching: searching),
          FilterChips(
            [
              ('All', items.length),
              for (final e in kinds.entries) (e.key, e.value),
            ],
            active: chip,
            onPick: c.pickChip,
          ),
          Expanded(
            child: shown.isEmpty
                ? EmptyShelf(
                    c.query,
                    loading: here.disk && media.isReading(here.id),
                    said: here.disk && media.isReading(here.id)
                        ? 'Reading folder…'
                        : null,
                  )
                : ShelfGrid(
                    shelfLooks['Media']!.withCell(c.mem.fxTileSize),
                    list: c.mem.mediaList,
                    count: shown.length,
                    tile: (i) {
                      final node = shown[i];
                      final isFav = media.favoriteFolders.contains(node.id);
                      return FileTile(
                        node,
                        c,
                        media,
                        shown: shown,
                        list: c.mem.mediaList,
                        where: searching
                            ? (node.disk ? basename(dirname(node.id)) : '')
                            : null,
                        onMenu: node.disk
                            ? (at) => _showMenu(at, [
                                if (node.folder) ...[
                                  ContextMenuItem(
                                    'Open',
                                    () => openFolder(c, media, node.id),
                                  ),
                                  ContextMenuItem(
                                    isFav
                                        ? 'Remove from Favorites'
                                        : 'Pin to Favorites',
                                    () => isFav
                                        ? media.removeFavoriteFolder(node.id)
                                        : media.addFavoriteFolder(node.id),
                                  ),
                                ] else if (media.kindOf(node.id).isNotEmpty)
                                  ContextMenuItem(
                                    'Place',
                                    () =>
                                        MediaCommands(c, media).placeFile(node),
                                  ),
                                if (node.folder ||
                                    media.kindOf(node.id).isNotEmpty)
                                  const ContextMenuItem.rule(),
                                ContextMenuItem(
                                  revealLabel,
                                  () => revealFile(node.id),
                                ),
                              ])
                            : null,
                      );
                    },
                  ),
          ),
          ListenableBuilder(
            listenable: DockHover.secondMayCome,
            builder: (_, _) {
              final sel = c.foot(pickedNode);
              return sel == null
                  ? const SizedBox.shrink()
                  : FileFooter(sel, c, media);
            },
          ),
        ],
      ),
    );
  }
}
