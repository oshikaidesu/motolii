// Per-window temporary/cache paths: untitled projects, posters, clipboards, and stage snapshots.
// Panels import this instead of dart:io.
import 'dart:io';

import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/storage/io/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/io/json_file.dart' show ensurePrivateDir;
import 'package:motolii/storage/io/unique_name.dart' show firstFree;

/// A new untitled project in a new temporary folder, for a window opened without a project.
String untitledProjectPath() =>
    '${Directory.systemTemp.createTempSync('motolii').path}/Untitled.motolii';

/// Where the project picture of this run is written (inside a private per-user cache folder).
String posterPath() =>
    '${ensurePrivateDir('$userCacheFolder/posters').path}/poster_$pid.png';

/// The file where a copied layer or preset ([what]: `thing`, `style` or `card`) is kept between windows (the engine's own
/// format: document/edit/presets.h). Its folder is made if it is not there.
String clipboardFile(String what) {
  final dir = ensurePrivateDir(userCacheFolder);
  return '${dir.path}/clipboard_$what.motolii';
}

/// Whether the clipboard file for [what] is there, so a paste has something to take.
bool clipboardFileThere(String what) => File(clipboardFile(what)).existsSync();

/// A name for an untitled project in [folder] that is not taken yet: untitled_1.motolii, untitled_2.motolii and so on.
String freeUntitledPath(String folder) => firstFree(
  '$folder/untitled_1.motolii',
  existsFile,
  (n) => '$folder/untitled_$n.motolii',
);

/// A new file name for a stage snapshot. Each is unique so Flutter's image cache never collides.
String newSnapshotPath() =>
    '${ensurePrivateDir('$userCacheFolder/snapshots').path}/snapshot_${DateTime.now().microsecondsSinceEpoch}.png';

/// Deletes the snapshot at [path]. A file that is already gone is not an error.
void deleteSnapshot(String path) {
  try {
    File(path).deleteSync();
  } catch (_) {}
}
