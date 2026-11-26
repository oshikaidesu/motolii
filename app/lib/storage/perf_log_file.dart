// Appends debug-mode performance issue lines to app/build/perf.log for inspection.
import 'dart:async' show unawaited;
import 'dart:io' show Directory, File, FileMode, Platform;

import 'package:flutter/foundation.dart' show kDebugMode;

File? _cached;
bool _resolved = false;

/// Walks up from [roots] to locate `<repo>/app/build/perf.log` (or `<app>/build/perf.log`).
File? resolvePerfLogFile({List<String>? roots}) {
  final starts =
      roots ??
      [Directory.current.path, File(Platform.resolvedExecutable).parent.path];
  final seen = <String>{};
  for (final start in starts) {
    var dir = Directory(start).absolute;
    for (var depth = 0; depth < 12; depth++) {
      if (!seen.add(dir.path)) break;
      final appBuild = Directory('${dir.path}/app/build');
      if (appBuild.existsSync()) return File('${appBuild.path}/perf.log');
      if (File('${dir.path}/pubspec.yaml').existsSync() &&
          Directory('${dir.path}/build').existsSync()) {
        return File('${dir.path}/build/perf.log');
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
  }
  return null;
}

File? _perfLogFile() {
  if (!kDebugMode) return null;
  if (!_resolved) {
    _cached = resolvePerfLogFile();
    _resolved = true;
  }
  return _cached;
}

/// Appends one timing/error line to `app/build/perf.log` in debug builds.
/// Returns true if a destination log file was resolved and the write was queued.
bool appendPerfLog(String text) {
  final file = _perfLogFile();
  if (file == null || text.isEmpty) return false;
  unawaited(
    file
        .writeAsString('$text\n', mode: FileMode.append)
        .catchError((_) => file),
  );
  return true;
}
