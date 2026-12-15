// The Motolii projects on disk: listing them in a folder, copying one, and moving one to the Trash. Panels import this
// instead of dart:io.
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart' show homeFolder, slashed;

typedef ProjectFile = ({String path, DateTime modified, int size});

/// The projects directly in [folder]: each file whose name ends in .motolii, with when it was last changed and its size.
/// Throws when [folder] cannot be listed.
List<ProjectFile> projectFilesIn(String folder) {
  final found = <ProjectFile>[];
  for (final f in Directory(folder).listSync().whereType<File>()) {
    if (!f.path.endsWith('.motolii')) continue;
    final s = f.statSync();
    found.add((path: slashed(f.path), modified: s.modified, size: s.size));
  }
  return found;
}

/// Bundled starter projects in [folder], sorted by filename. Empty if [folder] does not exist.
List<ProjectFile> sampleProjectsIn(String folder) {
  final dir = Directory(folder);
  if (!dir.existsSync()) return const [];
  final found = projectFilesIn(folder)
    ..sort((a, b) => a.path.compareTo(b.path));
  return found;
}

void _deleteQuiet(File f) {
  try {
    if (f.existsSync()) f.deleteSync();
  } catch (_) {}
}

/// Copies the SQLite project at [from] to [to], syncing any active `-wal` and clearing stale `-shm`.
void copyProjectFile(String from, String to) {
  if (from == to) return;
  File(from).copySync(to);
  final srcWal = File('$from-wal');
  final dstWal = File('$to-wal');
  try {
    srcWal.copySync(dstWal.path);
  } on PathNotFoundException {
    _deleteQuiet(dstWal);
  }
  // Never copy `-shm` (SQLite rebuilds its shared-memory index from DB + `-wal`).
  _deleteQuiet(File('$to-shm'));
}

/// Moves [from] to [to], relocating any active `-wal` and clearing `-shm` sidecars.
bool moveProjectFile(String from, String to) {
  if (from == to) return true;
  try {
    File(from).renameSync(to);
  } catch (_) {
    return false;
  }
  final srcWal = File('$from-wal');
  final dstWal = File('$to-wal');
  if (srcWal.existsSync()) {
    try {
      srcWal.renameSync(dstWal.path);
    } catch (_) {
      _deleteQuiet(dstWal);
    }
  } else {
    _deleteQuiet(dstWal);
  }
  _deleteQuiet(File('$from-shm'));
  _deleteQuiet(File('$to-shm'));
  return true;
}

/// The user's Trash folder (macOS `~/.Trash`, Linux FreeDesktop XDG Trash).
String trashFolder() {
  if (Platform.isLinux) {
    final xdg = Platform.environment['XDG_DATA_HOME']?.trim();
    if (xdg != null && xdg.isNotEmpty) return '$xdg/Trash/files';
    final home = homeFolder ?? Directory.systemTemp.path;
    return '$home/.local/share/Trash/files';
  }
  final home = homeFolder ?? Directory.systemTemp.path;
  return '$home/.Trash';
}

/// Moves [file] to Windows' Recycle Bin, as Explorer's Delete does (.NET's FileSystem.DeleteFile with SendToRecycleBin).
/// False if it could not be moved.
Future<bool> recycleFile(String file) async {
  try {
    final res = await Process.run(
      'powershell',
      [
        '-NoProfile',
        '-Command',
        r"Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($env:MOTOLII_FILE, 'OnlyErrorDialogs', 'SendToRecycleBin')",
      ],
      environment: {'MOTOLII_FILE': file.replaceAll('/', r'\')},
    );
    return res.exitCode == 0;
  } on ProcessException {
    return false;
  }
}
