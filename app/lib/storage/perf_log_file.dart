// Appends debug-mode performance issue lines to app/build/perf.log for inspection.
import 'dart:async' show unawaited;
import 'dart:io' show Directory, File, FileMode;

import 'package:flutter/foundation.dart' show kDebugMode;

File? _perfLogFile() {
  if (!kDebugMode) return null;
  for (final dir in const ['build', 'app/build']) {
    if (Directory(dir).existsSync()) return File('$dir/perf.log');
  }
  return null;
}

/// Appends one timing/error line to `app/build/perf.log` in debug builds.
void appendPerfLog(String text) {
  final file = _perfLogFile();
  if (file == null || text.isEmpty) return;
  unawaited(
    file
        .writeAsString('$text\n', mode: FileMode.append)
        .catchError((_) => file),
  );
}
