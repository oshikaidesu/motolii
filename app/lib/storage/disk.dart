// The disk as the panels reach it: a file's time, whether it is there, and an image read from it. Panels import this
// instead of dart:io, so every read of the disk is in one place.
import 'dart:io';

import 'package:flutter/painting.dart';

/// When [path] was last changed, or null when there is no such file.
DateTime? modifiedOf(String path) {
  final stat = FileStat.statSync(path);
  return stat.type == FileSystemEntityType.notFound ? null : stat.modified;
}

bool existsFile(String path) => File(path).existsSync();

/// The image in [path], shrunk to [cacheWidth] wide when given.
ImageProvider imageFile(String path, {int? cacheWidth}) {
  final image = FileImage(File(path));
  return cacheWidth == null ? image : ResizeImage(image, width: cacheWidth);
}

String? _liveBuildPath(String name) {
  const engineDir = String.fromEnvironment('MOTOLII_DIR');
  if (engineDir.isNotEmpty) {
    return '${Directory(engineDir).parent.path}/app/build/$name';
  }
  return 'build/$name';
}

/// Persists the open document & home flag across a `live.sh` hot restart so work resumes in place.
void saveLiveResume({String? doc, required bool home}) {
  final path = _liveBuildPath('live.resume');
  if (path == null) return;
  try {
    File(path).writeAsStringSync('${home ? '1' : '0'}\n${doc ?? ''}\n');
  } catch (_) {}
}

/// Reads and deletes the one-shot hot-restart resume marker, or returns null on normal launch.
({String? doc, bool home})? consumeLiveResume() {
  final path = _liveBuildPath('live.resume');
  if (path == null) return null;
  final f = File(path);
  if (!f.existsSync()) return null;
  try {
    final lines = f.readAsLinesSync();
    f.deleteSync();
    final home = lines.isNotEmpty && lines[0].trim() == '1';
    final doc = lines.length > 1 && lines[1].trim().isNotEmpty
        ? lines[1].trim()
        : null;
    return (doc: doc, home: home);
  } catch (_) {
    return null;
  }
}

/// Sends SIGUSR2 to the `app/tool/live.sh` flutter-attach process for a hot restart.
bool triggerLiveHotRestart() {
  final candidates = [?_liveBuildPath('live.pid'), 'build/live.pid'];
  for (final path in candidates) {
    final f = File(path);
    if (!f.existsSync()) continue;
    final pid = f.readAsStringSync().trim();
    if (pid.isEmpty) continue;
    Process.run('kill', ['-USR2', pid]);
    return true;
  }
  return false;
}
