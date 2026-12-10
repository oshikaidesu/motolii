// Skins on disk: discovering skin folders, watching theme.xml, and reading skin SVG parts.
import 'dart:async';
import 'dart:io';

import 'package:flutter_svg/flutter_svg.dart';

/// The folders skins are read from, later ones winning when two skins have the same name.
List<String> _skinFolders({required String shelves, required String own}) => [
  '$shelves/skins',
  '$own/skins',
];

/// The folder of each skin, by skin name. A folder counts as a skin when it holds a theme.xml.
Map<String, String> skinFoldersByName({
  required String shelves,
  required String own,
}) {
  final by = <String, String>{};
  for (final at in _skinFolders(shelves: shelves, own: own)) {
    try {
      for (final d in Directory(at).listSync().whereType<Directory>()) {
        if (File('${d.path}/theme.xml').existsSync()) {
          by[d.uri.pathSegments[d.uri.pathSegments.length - 2]] = d.path;
        }
      }
    } catch (_) {
      // A folder that is not there has no skins.
    }
  }
  return by;
}

/// Calls [changed] whenever the file at [path] is written. Its folder is made first.
/// Null when the folder cannot be watched, and the file is then read once.
StreamSubscription<dynamic>? watchFile(String path, void Function() changed) {
  try {
    final file = File(path);
    file.parent.createSync(recursive: true);
    return file.parent
        .watch()
        .where((e) => e.path == file.path)
        .listen((_) => changed());
  } catch (_) {
    // A folder that cannot be watched is read once.
    return null;
  }
}

/// Each `.svg` file in [dir] as a picture, by its name without the extension. [onSlice] hears the corner size
/// (`data-slice`) of a picture that gives one. A file that cannot be read is skipped.
Future<Map<String, PictureInfo>> readSkinPictures(
  String dir,
  void Function(String name, double slice) onSlice,
) async {
  final next = <String, PictureInfo>{};
  final folder = Directory(dir);
  if (dir.isNotEmpty && folder.existsSync()) {
    for (final f in folder.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.svg'),
    )) {
      try {
        final name = f.uri.pathSegments.last.replaceAll('.svg', '');
        next[name] = await vg.loadPicture(SvgFileLoader(f), null);
        if (RegExp(r'data-slice="([0-9.]+)"').firstMatch(f.readAsStringSync())
            case final m?) {
          onSlice(name, double.parse(m.group(1)!));
        }
      } catch (_) {
        // A picture that cannot be read is skipped, so the built-in drawing stays.
      }
    }
  }
  return next;
}
