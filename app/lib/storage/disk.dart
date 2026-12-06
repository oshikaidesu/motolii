// The disk as the panels reach it: a file's time, whether it is there, and an image read from it. Panels import this
// instead of dart:io, so every read of the disk is in one place.
import 'dart:io';

import 'package:flutter/painting.dart';

/// When [path] was last changed, or null when there is no such file.
DateTime? modifiedOf(String path) {
  final stat = FileStat.statSync(path);
  return stat.type == FileSystemEntityType.notFound ? null : stat.modified;
}

/// Last-modified time of [path] in microseconds since epoch, or -1 if missing.
int modifiedMicrosOf(String path) =>
    modifiedOf(path)?.microsecondsSinceEpoch ?? -1;

/// Inserts [key] -> [value] into [cache], evicting oldest entries past [maxEntries].
/// When [refreshOrder] is true, updating an existing key moves it to most-recent.
void putBounded<K, V>(
  Map<K, V> cache,
  K key,
  V value, {
  int maxEntries = 256,
  bool refreshOrder = false,
}) {
  if (refreshOrder) cache.remove(key);
  if (!cache.containsKey(key) && cache.length >= maxEntries) {
    cache.remove(cache.keys.first);
  }
  cache[key] = value;
  while (cache.length > maxEntries) {
    cache.remove(cache.keys.first);
  }
}

bool existsFile(String path) => File(path).existsSync();

bool existsFolder(String path) => Directory(path).existsSync();

/// Reads [path] as UTF-8 asynchronously, or null if missing/unreadable.
Future<String?> readTextFileAsync(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    return await file.readAsString();
  } catch (_) {
    return null;
  }
}

/// The image in [path], shrunk to [cacheWidth] wide when given.
ImageProvider imageFile(String path, {int? cacheWidth}) {
  final image = FileImage(File(path));
  return cacheWidth == null ? image : ResizeImage(image, width: cacheWidth);
}
