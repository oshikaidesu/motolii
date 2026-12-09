// The disk as the panels reach it: a file's time, whether it is there, and an image read from it. Panels import this
// instead of dart:io, so every read of the disk is in one place.
import 'dart:io';

import 'package:flutter/painting.dart';

export 'package:motolii/widgets/painting/bounded_map.dart' show putBounded;

/// When [path] was last changed, or null when there is no such file.
DateTime? modifiedOf(String path) {
  final stat = FileStat.statSync(path);
  return stat.type == FileSystemEntityType.notFound ? null : stat.modified;
}

/// Last-modified time of [path] in microseconds since epoch, or -1 if missing.
int modifiedMicrosOf(String path) =>
    modifiedOf(path)?.microsecondsSinceEpoch ?? -1;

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
