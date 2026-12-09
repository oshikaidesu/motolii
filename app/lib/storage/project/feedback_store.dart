// Local storage for in-app visual feedback bundles (annotated PNG, trail PNG,
// structured Markdown/JSON) and lightweight UX telemetry session traces.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:motolii/storage/io/host_platform.dart' show userCacheFolder;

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

String? _cachedAsyncFeedbackRoot;

Future<String> _resolveFeedbackRootAsync() async {
  if (_cachedAsyncFeedbackRoot case final cached?) return cached;
  if (kDebugMode) {
    final seeds = <String>[
      Directory.current.path,
      File(Platform.resolvedExecutable).parent.path,
    ];
    for (final seed in seeds) {
      var dir = Directory(seed);
      for (var depth = 0; depth < 10; depth++) {
        final hasDocs = await Directory('${dir.path}/docs').exists();
        final hasApp = await Directory('${dir.path}/app/lib').exists();
        if (hasDocs && hasApp) {
          return _cachedAsyncFeedbackRoot =
              '${dir.path}/docs/internal/feedback';
        }
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
    }
  }
  return _cachedAsyncFeedbackRoot = '$userCacheFolder/feedback';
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

Future<void> _telemetryWriteQueue = Future<void>.value();

/// Waits for all queued background telemetry writes to complete (useful in tests).
Future<void> flushTelemetryWrites() => _telemetryWriteQueue;

/// Appends JSONL telemetry lines to `<root>/session_trace.jsonl` asynchronously
/// on a serialized queue, rotating if the log exceeds [maxBytes] (default 2 MiB)
/// so background recording stays bounded without blocking the UI thread.
Future<void> appendTelemetryLines(
  List<String> jsonLines, {
  String? root,
  int maxBytes = 2 * 1024 * 1024,
}) {
  if (jsonLines.isEmpty) return Future<void>.value();
  final payload = '${jsonLines.join('\n')}\n';
  final next = _telemetryWriteQueue.then((_) async {
    try {
      final dirPath = root ?? await _resolveFeedbackRootAsync();
      await Directory(dirPath).create(recursive: true);
      final file = File('$dirPath/session_trace.jsonl');
      if (await file.exists() && await file.length() > maxBytes) {
        final prev = File('$dirPath/session_trace.prev.jsonl');
        if (await prev.exists()) await prev.delete();
        await file.rename(prev.path);
      }
      await file.writeAsString(payload, mode: FileMode.append, flush: false);
    } catch (_) {
      // Telemetry logging must never disturb interactive editing.
    }
  });
  _telemetryWriteQueue = next;
  return next;
}
