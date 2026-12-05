// Local storage for in-app visual feedback bundles (annotated PNG, trail PNG,
// structured Markdown/JSON) and lightweight UX telemetry session traces.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:motolii/storage/host_platform.dart' show userCacheFolder;

/// Paths written for a single feedback snapshot.
typedef FeedbackSavedPaths = ({
  String folder,
  String latestFolder,
  String reportMdPath,
  String reportJsonPath,
  String annotatedPngPath,
  String? trailPngPath,
});

/// Finds the repository's `docs/internal/feedback` directory when running in
/// debug mode from a checkout; otherwise falls back to the user cache folder.
String feedbackRootFolder() {
  if (kDebugMode) {
    final repoRoot = _findRepoRoot();
    if (repoRoot != null) {
      return '$repoRoot/docs/internal/feedback';
    }
  }
  return '$userCacheFolder/feedback';
}

String? _findRepoRoot() {
  final seeds = <String>[
    Directory.current.path,
    File(Platform.resolvedExecutable).parent.path,
  ];
  for (final seed in seeds) {
    var dir = Directory(seed);
    for (var depth = 0; depth < 10; depth++) {
      final hasDocs = Directory('${dir.path}/docs').existsSync();
      final hasApp = Directory('${dir.path}/app/lib').existsSync();
      if (hasDocs && hasApp) return dir.path;
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
  }
  return null;
}

String _stamp(DateTime t) =>
    '${t.year}'
    '${t.month.toString().padLeft(2, '0')}'
    '${t.day.toString().padLeft(2, '0')}_'
    '${t.hour.toString().padLeft(2, '0')}'
    '${t.minute.toString().padLeft(2, '0')}'
    '${t.second.toString().padLeft(2, '0')}';

/// Saves a feedback bundle to a timestamped folder and mirrors it into `latest/`
/// so an AI coding agent can always inspect `<root>/latest/report.md` directly.
FeedbackSavedPaths saveFeedbackBundle({
  required String reportMd,
  required String reportJson,
  required Uint8List annotatedPng,
  Uint8List? trailPng,
}) {
  final root = feedbackRootFolder();
  final stamp = _stamp(DateTime.now());
  final folder = '$root/$stamp';
  final latest = '$root/latest';

  for (final dirPath in [folder, latest]) {
    Directory(dirPath).createSync(recursive: true);
    File('$dirPath/annotated.png').writeAsBytesSync(annotatedPng);
    final trailFile = File('$dirPath/trail.png');
    if (trailPng != null) {
      trailFile.writeAsBytesSync(trailPng);
    } else if (trailFile.existsSync()) {
      trailFile.deleteSync();
    }
    File('$dirPath/report.md').writeAsStringSync(reportMd);
    File('$dirPath/report.json').writeAsStringSync(reportJson);
  }

  return (
    folder: folder,
    latestFolder: latest,
    reportMdPath: '$latest/report.md',
    reportJsonPath: '$latest/report.json',
    annotatedPngPath: '$latest/annotated.png',
    trailPngPath: trailPng == null ? null : '$latest/trail.png',
  );
}

/// Appends JSONL telemetry lines to `<root>/session_trace.jsonl`, rotating if
/// the log exceeds 2 MiB so background recording stays bounded.
void appendTelemetryLines(List<String> jsonLines) {
  if (jsonLines.isEmpty) return;
  try {
    final root = feedbackRootFolder();
    Directory(root).createSync(recursive: true);
    final file = File('$root/session_trace.jsonl');
    if (file.existsSync() && file.lengthSync() > 2 * 1024 * 1024) {
      final prev = File('$root/session_trace.prev.jsonl');
      if (prev.existsSync()) prev.deleteSync();
      file.renameSync(prev.path);
    }
    file.writeAsStringSync(
      '${jsonLines.join('\n')}\n',
      mode: FileMode.append,
      flush: false,
    );
  } catch (_) {
    // Telemetry logging must never disturb interactive editing.
  }
}
