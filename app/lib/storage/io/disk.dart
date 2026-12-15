// Pure dart:io file and folder read/stat/listing primitives.
// Panels and state import this instead of dart:io.
import 'dart:io';
import 'dart:typed_data';

import 'package:motolii/storage/io/host_platform.dart' show slashed;

/// When [path] was last changed, or null when there is no such file.
DateTime? modifiedOf(String path) {
  final stat = FileStat.statSync(path);
  return stat.type == FileSystemEntityType.notFound ? null : stat.modified;
}

/// Last-modified time of [path] in microseconds since epoch, or -1 if missing.
int modifiedMicrosOf(String path) =>
    modifiedOf(path)?.microsecondsSinceEpoch ?? -1;

bool existsFile(String path) {
  if (path.isEmpty) return false;
  try {
    return File(path).existsSync();
  } catch (_) {
    return false;
  }
}

bool existsFolder(String path) => Directory(path).existsSync();

/// The folder that holds [path].
String parentFolderOf(String path) => File(path).parent.path;

/// Makes a new folder in the system's temporary folder, named from [prefix]. Returns its path.
String makeTempFolder(String prefix) =>
    slashed(Directory.systemTemp.createTempSync(prefix).path);

/// Reads [path] synchronously as UTF-8. Throws if missing or unreadable.
String readTextNow(String path) => File(path).readAsStringSync();

/// Reads [path] synchronously as UTF-8, or null if missing or unreadable.
String? readText(String path) {
  try {
    return File(path).readAsStringSync();
  } catch (_) {
    return null;
  }
}

/// Reads [path] as UTF-8 asynchronously, or null if missing or unreadable.
Future<String?> readTextFileAsync(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    return await file.readAsString();
  } catch (_) {
    return null;
  }
}

/// Reads [path] as UTF-8 asynchronously, or empty string if missing or unreadable.
Future<String> readTextOrEmpty(String path) =>
    File(path).readAsString().catchError((_) => '');

/// Reads [path] asynchronously as bytes. Throws if missing or unreadable.
Future<Uint8List> readBytesAsync(String path) => File(path).readAsBytes();

/// Reads [path] asynchronously as bytes, or null when missing or unreadable.
Future<Uint8List?> readBytesOrNullAsync(String path) async {
  if (path.isEmpty) return null;
  try {
    final f = File(path);
    if (!await f.exists()) return null;
    return await f.readAsBytes();
  } catch (_) {
    return null;
  }
}

/// The paths of files in [folder] (optionally [recursive] and/or [sorted]),
/// or empty when there is no such folder.
List<String> filesIn(
  String folder, {
  bool recursive = false,
  bool sorted = false,
}) {
  final dir = Directory(folder);
  if (!dir.existsSync()) return const [];
  final out = <String>[
    for (final e in dir.listSync(recursive: recursive))
      if (e is File) slashed(e.path),
  ];
  if (sorted) out.sort();
  return out;
}

/// The entries of [folder] that [make] keeps, in the order the disk lists them.
/// A folder that cannot be read has no entries.
Future<List<T>> entriesKept<T>(
  String folder,
  Future<T?> Function(
    ({String path, bool folder, bool file}) e,
    Future<int> Function() size,
  )
  make,
) async {
  try {
    final out = <T>[];
    for (final e in await Directory(folder).list().toList()) {
      final kept = await make((
        // Windows joins names with backslashes; panels cut paths at '/'.
        path: slashed(e.path),
        folder: e is Directory,
        file: e is File,
      ), () async => (await e.stat()).size);
      if (kept != null) out.add(kept);
    }
    return out;
  } on FileSystemException {
    return [];
  }
}

/// Removes cache files/directories in [cacheDir] older than [maxAge] or exceeding [keep] newest entries.
/// When [extension] is set, only matching regular files are considered.
int pruneCacheEntries(
  String cacheDir, {
  int? keep = 120,
  Duration? maxAge = const Duration(days: 30),
  String? extension,
  bool filesOnly = false,
}) {
  final dir = Directory(cacheDir);
  if (!dir.existsSync()) return 0;
  final now = DateTime.now();
  final cutoff = maxAge == null ? null : now.subtract(maxAge);
  final staleTmpCutoff = now.subtract(const Duration(minutes: 10));
  final live = <(FileSystemEntity, DateTime)>[];
  var removed = 0;

  void deleteEntity(FileSystemEntity e) {
    try {
      e.deleteSync(recursive: true);
      removed++;
    } catch (_) {}
  }

  for (final e in dir.listSync(followLinks: false)) {
    if ((filesOnly || extension != null) && e is! File) continue;
    final name = slashed(e.path).split('/').last;
    if (extension != null && !name.endsWith(extension)) continue;
    DateTime mtime;
    try {
      mtime = e.statSync().modified;
    } catch (_) {
      continue;
    }
    if (extension == null &&
        (name.contains('.tmp') || name.contains('.old.'))) {
      if (mtime.isBefore(staleTmpCutoff)) deleteEntity(e);
      continue;
    }
    if (cutoff != null && mtime.isBefore(cutoff)) {
      deleteEntity(e);
    } else {
      live.add((e, mtime));
    }
  }

  if (keep != null && live.length > keep) {
    live.sort((a, b) => a.$2.compareTo(b.$2));
    for (final (e, _) in live.take(live.length - keep)) {
      deleteEntity(e);
    }
  }
  return removed;
}
