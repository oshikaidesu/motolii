// Files the Create and Effects shelves read and write beside their items: the code a user pasted, the names given to
// the user's files, and the create scripts' folders. Panels import this instead of dart:io.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show FileImage, ImageProvider;

import 'package:motolii/storage/disk.dart' show putBounded;
import 'package:motolii/storage/host_platform.dart'
    show hostIsWindows, isRooted, slashed;

/// Maximum byte size accepted for panel-relative asset reads (16 MiB).
const int maxRelativeFileBytes = 16 * 1024 * 1024;
const int _maxRelativeCacheEntries = 64;

final _drivePrefixRe = RegExp(r'^[A-Za-z]:');
final _sepRe = RegExp(r'[/\\]');

final _relativeBytesCache =
    <String, ({int mtimeMicros, int size, Uint8List bytes})>{};
final _relativeImageCache = <String, FileImage>{};

bool _isSafeRelativeTarget(String trimmed) {
  if (trimmed.isEmpty || trimmed.contains('\x00')) return false;
  if (isRooted(trimmed) ||
      trimmed.startsWith('/') ||
      trimmed.startsWith(r'\') ||
      _drivePrefixRe.hasMatch(trimmed)) {
    return false;
  }
  return !trimmed.split(_sepRe).contains('..');
}

String? _resolveSafeRelativeFile(
  String baseFile,
  String trimmed, {
  int maxBytes = maxRelativeFileBytes,
}) {
  final base = baseFile.trim();
  if (base.isEmpty || !_isSafeRelativeTarget(trimmed)) return null;
  try {
    final baseDir = Directory(File(base).parent.path);
    if (!baseDir.existsSync()) return null;
    final root = slashed(baseDir.resolveSymbolicLinksSync());
    final candidate = File('${baseDir.path}/$trimmed');
    if (!candidate.existsSync()) return null;
    final resolved = slashed(candidate.resolveSymbolicLinksSync());
    final normRoot = hostIsWindows ? root.toLowerCase() : root;
    final normCand = hostIsWindows ? resolved.toLowerCase() : resolved;
    final prefix = normRoot.endsWith('/') ? normRoot : '$normRoot/';
    if (!normCand.startsWith(prefix)) return null;
    final stat = File(resolved).statSync();
    if (stat.type != FileSystemEntityType.file || stat.size > maxBytes) {
      return null;
    }
    return resolved;
  } catch (_) {
    return null;
  }
}

/// Resolves [target] strictly inside [baseFile]'s folder (rejecting rooted paths,
/// `..` traversal, symlink escapes, and files over [maxBytes]) and returns cached
/// raw bytes, or null when invalid, missing, or unreadable.
Uint8List? readRelativeBytes(
  String baseFile,
  String target, {
  int maxBytes = maxRelativeFileBytes,
}) {
  final trimmed = target.trim();
  final resolved = _resolveSafeRelativeFile(
    baseFile,
    trimmed,
    maxBytes: maxBytes,
  );
  if (resolved == null) return null;
  try {
    final file = File(resolved);
    final stat = file.statSync();
    if (stat.type != FileSystemEntityType.file || stat.size > maxBytes) {
      return null;
    }
    final mtime = stat.modified.microsecondsSinceEpoch;
    final cached = _relativeBytesCache[resolved];
    if (cached != null &&
        cached.mtimeMicros == mtime &&
        cached.size == stat.size) {
      putBounded(
        _relativeBytesCache,
        resolved,
        cached,
        maxEntries: _maxRelativeCacheEntries,
        refreshOrder: true,
      );
      return cached.bytes;
    }
    final bytes = file.readAsBytesSync();
    if (bytes.length > maxBytes) return null;
    putBounded(
      _relativeBytesCache,
      resolved,
      (mtimeMicros: mtime, size: stat.size, bytes: bytes),
      maxEntries: _maxRelativeCacheEntries,
      refreshOrder: true,
    );
    return bytes;
  } catch (_) {
    return null;
  }
}

/// Returns a bounded-cached [FileImage] for [target] inside [baseFile]'s folder
/// so `Widget.build()` avoids per-frame sync disk reads and uses Flutter's [ImageCache].
ImageProvider? relativeImageProvider(
  String baseFile,
  String target, {
  int maxBytes = maxRelativeFileBytes,
}) {
  final trimmed = target.trim();
  final base = baseFile.trim();
  if (base.isEmpty || !_isSafeRelativeTarget(trimmed)) return null;
  final cacheKey = '$base\x00$trimmed';
  if (_relativeImageCache[cacheKey] case final hit?) {
    putBounded(
      _relativeImageCache,
      cacheKey,
      hit,
      maxEntries: _maxRelativeCacheEntries,
      refreshOrder: true,
    );
    return hit;
  }
  final resolved = _resolveSafeRelativeFile(base, trimmed, maxBytes: maxBytes);
  if (resolved == null) return null;
  final provider = FileImage(File(resolved));
  putBounded(
    _relativeImageCache,
    cacheKey,
    provider,
    maxEntries: _maxRelativeCacheEntries,
    refreshOrder: true,
  );
  return provider;
}

/// The paths of the files under [folder], down into its subfolders when [recursive]. None when there is no such folder.
List<String> filesUnder(String folder, {bool recursive = false}) {
  final d = Directory(folder);
  if (!d.existsSync()) return const [];
  return [
    for (final f in d.listSync(recursive: recursive).whereType<File>())
      slashed(f.path),
  ];
}

/// The lines of the text file at [path].
List<String> linesOf(String path) => File(path).readAsLinesSync();

/// The text of the file at [path].
String textOf(String path) => File(path).readAsStringSync();

/// When the file at [path] was last written.
DateTime writtenAt(String path) => File(path).lastModifiedSync();

/// The folder two levels above [path] (the folder that holds the folder of a file).
String folderTwoUp(String path) => File(path).parent.parent.path;

/// The name the user gave a file, kept beside it in [sidecar], or null when there is none.
String? sidecarText(File sidecar) =>
    sidecar.existsSync() ? sidecar.readAsStringSync() : null;

/// Writes [text] as the name kept in [sidecar].
void writeSidecar(File sidecar, String text) => sidecar.writeAsStringSync(text);

/// Removes the name kept in [sidecar], if there is one.
void deleteSidecar(File sidecar) {
  if (sidecar.existsSync()) sidecar.deleteSync();
}
