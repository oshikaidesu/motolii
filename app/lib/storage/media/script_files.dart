// Safe panel-relative image resolution and line reading for user script files.
// Panels import this instead of dart:io.
import 'dart:io';

import 'package:flutter/painting.dart' show FileImage, ImageProvider;

import 'package:motolii/storage/io/bounded_map.dart' show putBounded;
import 'package:motolii/storage/io/host_platform.dart'
    show hostIsWindows, isRooted, slashed;

/// Maximum byte size accepted for panel-relative asset reads (16 MiB).
const int maxRelativeFileBytes = 16 * 1024 * 1024;
const int _maxRelativeCacheEntries = 64;

final _drivePrefixRe = RegExp(r'^[A-Za-z]:');
final _sepRe = RegExp(r'[/\\]');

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

/// The lines of the text file at [path].
List<String> linesOf(String path) => File(path).readAsLinesSync();
