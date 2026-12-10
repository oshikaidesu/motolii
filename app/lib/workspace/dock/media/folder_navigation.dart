// Where the Media shelf's tree starts, the path from there to a folder, and opening a folder or a file.
import 'package:motolii/storage/io/host_platform.dart'
    show homeFolder, isRooted;
import 'package:motolii/widgets/primitives/picks.dart' show pickOnClick;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/workspace/dock/media/file_node.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/tile_hover.dart';

final _home = homeFolder ?? '/';

/// The locations in the tree: the project's own files and the folders they are in, then the disk.
List<FileNode> mediaRoots(ShelfContext c, MediaController media) {
  final files = media.filesUsed.keys.toList()..sort();
  final favs = media.favoriteFolders;
  return [
    FileNode(
      'Project',
      'Project',
      AppGlyphs.folder,
      fixedKids: [
        for (final d in {
          ?c.ws.documentFolder,
          for (final f in files) dirname(f),
        })
          FileNode(d, basename(d), AppGlyphs.folder), // The project's own folder comes first: a new project is one step from what lies beside it.
        for (final f in files)
          if (media.glyphOf(f) case final g?) FileNode(f, basename(f), g),
      ],
    ),
    if (favs.isNotEmpty)
      FileNode(
        'Favorites',
        'Favorites',
        AppGlyphs.star,
        fixedKids: [
          for (final d in favs) FileNode(d, basename(d), AppGlyphs.folder),
        ],
      ),
    FileNode(_home, 'Home', AppGlyphs.folder),
  ];
}

/// The folders from the root down to [id], root first.
List<FileNode> folderPathOf(ShelfContext c, MediaController media, String id) {
  final roots = mediaRoots(c, media);
  if (!isRooted(id)) {
    return [roots.firstWhere((r) => r.id == id, orElse: () => roots.first)];
  }
  final out = <FileNode>[];
  for (var at = id; ; at = dirname(at)) {
    if (at == _home || at == dirname(at)) {
      return out
        ..insert(0, FileNode(at, at == _home ? 'Home' : at, AppGlyphs.folder));
    }
    out.insert(0, FileNode(at, basename(at), AppGlyphs.folder));
  }
}

/// Opens the folder [id] in the shelf: its contents are shown and its row in the tree is opened.
void openFolder(ShelfContext c, MediaController media, String id) => c.set(() {
  if (isRooted(id)) {
    // A folder on disk is read again each time it is opened.
    media.readFolder(id);
  }
  c.mem.folder = id;
  // Only that folder opens: the same folder is listed under more than one location,
  // and opening every location above it would move the rows under the pointer.
  c.mem.open.add(id);
});

/// What a press on [n] does: a folder is opened, a file is picked by the rule of picks.dart. Cmd (Ctrl) adds or removes a
/// file, and Shift takes the files from the last one picked to [n], in the order of [shown], the nodes on screen.
void openNode(
  FileNode n,
  ShelfContext c,
  MediaController media,
  List<FileNode> shown,
) {
  if (n.folder) return openFolder(c, media, n.id);
  final keys = DockHover.keysAtPress;
  if ((keys.add || keys.span) && media.kindOf(n.id).isNotEmpty) {
    // The file selected alone joins the files picked first.
    final lone = c.sel != null && media.kindOf(c.sel!).isNotEmpty
        ? c.sel
        : null;
    final r = pickOnClick(
      now: media.picked.isEmpty && lone != null ? {lone} : media.picked,
      lead: lone,
      id: n.id,
      order: [
        for (final k in shown)
          if (!k.folder && media.kindOf(k.id).isNotEmpty) k.id,
      ],
      add: keys.add,
      span: keys.span,
    );
    media.picked
      ..clear()
      ..addAll(r.picked);
    if (r.lead != null) c.pick(r.lead!);
  } else {
    media.picked.clear();
    c.pick(n.id);
  }
}
