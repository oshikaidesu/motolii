// The disk as the shelves' tiles and items reach it, by path: the files a tile is drawn into and read from, the folders
// they are made in, the JSON the decks and stars are kept in, and the tools (ffmpeg, sips) that draw the pictures.
// Panels and state import this instead of dart:io.
import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:motolii/storage/host_platform.dart' show slashed;
import 'package:motolii/storage/json_file.dart'
    show fileJson, fileKeep, fileList;

/// The environment variable [name], or null when it is not set.
String? envVar(String name) => Platform.environment[name];

/// Makes a new folder in the system's temporary folder, named from [prefix]. Returns its path.
String makeTempFolder(String prefix) =>
    slashed(Directory.systemTemp.createTempSync(prefix).path);

/// Creates the folder [path] and any folder above it. Throws if that fails.
void makeFolder(String path) => Directory(path).createSync(recursive: true);

/// Creates the folder that the file [filePath] is in. Throws if that fails.
void makeFolderOf(String filePath) =>
    Directory(File(filePath).parent.path).createSync(recursive: true);

/// The folder above [folder], as an absolute path.
String folderAbove(String folder) =>
    slashed(Directory(folder).absolute.parent.path);

/// Removes the folder [path] and everything in it.
void removeFolder(String path) => Directory(path).deleteSync(recursive: true);

/// Makes an empty file at [path], and the folders it is in.
void makeFile(String path) => File(path).createSync(recursive: true);

void deleteFile(String path) => File(path).deleteSync();

void writeText(String path, String text) => File(path).writeAsStringSync(text);

void appendText(String path, String text) =>
    File(path).writeAsStringSync(text, mode: FileMode.append);

void copyFile(String from, String to) => File(from).copySync(to);

void moveFile(String from, String to) => File(from).renameSync(to);

/// The text of the file [path], or null when it cannot be read.
String? readTextIfThere(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

/// The bytes of the file [path]. Throws if it cannot be read.
List<int> readBytes(String path) => File(path).readAsBytesSync();

/// Reads [path] asynchronously as bytes, or null when missing or unreadable.
Future<Uint8List?> readBytesAsync(String path) async {
  try {
    final f = File(path);
    if (!await f.exists()) return null;
    return await f.readAsBytes();
  } on FileSystemException {
    return null;
  }
}

/// [count] bytes of the file [path], from byte [at]. Null when the file cannot be opened.
List<int>? readBytesAt(String path, int at, int count) {
  RandomAccessFile? f;
  try {
    f = File(path).openSync();
    f.setPositionSync(at);
    return f.readSync(count);
  } on FileSystemException {
    return null;
  } finally {
    try {
      f?.closeSync();
    } catch (_) {}
  }
}

/// The JSON in the file [path], or null when it is missing or is not JSON.
Object? readJsonFile(String path) => fileJson(File(path));

/// The list in the JSON file [path], or an empty list when the file is missing or does not hold a list.
List readJsonList(String path) => fileList(File(path));

/// Writes [text] atomically to [path], making its folder first. Any error is ignored, so nothing is saved.
void keepText(String path, String text) => fileKeep(File(path), text);

/// Every change under [folder], down into its subfolders, as the path it happened to. Listening starts the watch.
Stream<String> watchFolder(String folder) =>
    Directory(folder).watch(recursive: true).map((e) => slashed(e.path));

/// Sorted direct file paths inside [folder], or empty when missing.
List<String> listFilesIn(String folder) {
  final dir = Directory(folder);
  if (!dir.existsSync()) return const [];
  final out = <String>[
    for (final e in dir.listSync())
      if (e is File) slashed(e.path),
  ]..sort();
  return out;
}

/// Deletes oldest files in [folder] matching [extension] (by mtime) when more than [keep] exist.
void pruneOldestFiles(
  String folder, {
  String extension = '.png',
  int keep = 40,
}) {
  final dir = Directory(folder);
  if (!dir.existsSync()) return;
  final files = <(File, DateTime)>[];
  for (final e in dir.listSync(followLinks: false)) {
    if (e is! File || !e.path.endsWith(extension)) continue;
    try {
      files.add((e, e.statSync().modified));
    } catch (_) {}
  }
  if (files.length <= keep) return;
  files.sort((a, b) => a.$2.compareTo(b.$2));
  for (final (f, _) in files.take(files.length - keep)) {
    try {
      f.deleteSync();
    } catch (_) {}
  }
}

/// Removes obsolete tile cache files under [cacheDir] matching [legacyPrefixes]
/// or older than [maxAge]. Safe to run in a background isolate; ignores races.
int pruneTileCache(
  String cacheDir, {
  required List<String> legacyPrefixes,
  Duration maxAge = const Duration(days: 30),
}) {
  final dir = Directory(cacheDir);
  if (!dir.existsSync()) return 0;
  final cutoff = DateTime.now().subtract(maxAge);
  var removed = 0;
  for (final e in dir.listSync(followLinks: false)) {
    if (e is! File) continue;
    final name = e.uri.pathSegments.last;
    final legacy = legacyPrefixes.any(name.startsWith);
    var stale = false;
    if (!legacy) {
      try {
        stale = e.statSync().modified.isBefore(cutoff);
      } catch (_) {}
    }
    if (legacy || stale) {
      try {
        e.deleteSync();
        removed++;
      } catch (_) {}
    }
  }
  return removed;
}

/// File size in bytes and modification time in microseconds, or null when [path] is not a regular file.
({int size, int mtimeMicros})? fileStatBrief(String path) {
  final s = FileStat.statSync(path);
  if (s.type != FileSystemEntityType.file) return null;
  return (size: s.size, mtimeMicros: s.modified.microsecondsSinceEpoch);
}

/// Atomically replaces [targetDir] with [tmpDir], restoring any existing folder on failure.
void replaceFolderAtomically(String tmpDir, String targetDir) {
  final target = Directory(targetDir);
  target.parent.createSync(recursive: true);
  final tmp = Directory(tmpDir);
  String? backupPath;
  if (target.existsSync()) {
    backupPath = '$targetDir.old.${DateTime.now().microsecondsSinceEpoch}';
    target.renameSync(backupPath);
  }
  try {
    tmp.renameSync(targetDir);
  } catch (_) {
    if (backupPath != null &&
        Directory(backupPath).existsSync() &&
        !target.existsSync()) {
      try {
        Directory(backupPath).renameSync(targetDir);
      } catch (_) {}
    }
    rethrow;
  }
  if (backupPath != null) {
    try {
      Directory(backupPath).deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// Removes cache files/directories in [cacheDir] older than [maxAge] or exceeding [keep] newest entries.
int pruneCacheEntries(
  String cacheDir, {
  int keep = 120,
  Duration maxAge = const Duration(days: 30),
}) {
  final dir = Directory(cacheDir);
  if (!dir.existsSync()) return 0;
  final now = DateTime.now();
  final cutoff = now.subtract(maxAge);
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
    final name = slashed(e.path).split('/').last;
    DateTime mtime;
    try {
      mtime = e.statSync().modified;
    } catch (_) {
      continue;
    }
    if (name.contains('.tmp') || name.contains('.old.')) {
      if (mtime.isBefore(staleTmpCutoff)) deleteEntity(e);
      continue;
    }
    if (mtime.isBefore(cutoff)) {
      deleteEntity(e);
    } else {
      live.add((e, mtime));
    }
  }

  if (live.length > keep) {
    live.sort((a, b) => a.$2.compareTo(b.$2));
    for (final (e, _) in live.take(live.length - keep)) {
      deleteEntity(e);
    }
  }
  return removed;
}

/// What a tool printed, and how it ended. [text] is its stdout as text, and [bytes] the raw stdout when it was asked for
/// raw. The other one is empty.
class ToolRun {
  const ToolRun(this.exitCode, this.text, this.bytes, {this.stderr = ''});
  final int exitCode;
  final String text;
  final List<int> bytes;
  final String stderr;
}

/// Runs [program] with [args] and waits for it. Throws if it cannot be started.
ToolRun runTool(String program, List<String> args, {bool raw = false}) {
  final r = Process.runSync(
    program,
    args,
    stdoutEncoding: raw ? null : systemEncoding,
  );
  return ToolRun(
    r.exitCode,
    raw ? '' : '${r.stdout}',
    raw ? r.stdout as List<int> : const [],
    stderr: '${r.stderr}',
  );
}

/// As [runTool], but null when [program] cannot be started.
ToolRun? runToolIfThere(String program, List<String> args, {bool raw = false}) {
  try {
    return runTool(program, args, raw: raw);
  } on ProcessException {
    return null;
  }
}

/// Runs [program] asynchronously without blocking the UI thread or spawning a Dart Isolate.
/// Enforces [timeout] (SIGTERM then SIGKILL) and [maxStdoutBytes] cap; returns null if [program] cannot start.
Future<ToolRun?> runToolAsync(
  String program,
  List<String> args, {
  bool raw = false,
  Duration timeout = const Duration(seconds: 15),
  int maxStdoutBytes = 4 * 1024 * 1024,
}) async {
  Process proc;
  try {
    proc = await Process.start(program, args);
  } on ProcessException {
    return null;
  }
  try {
    unawaited(proc.stdin.close().catchError((Object _) {}));
  } catch (_) {}

  const maxStderrBytes = 256 * 1024;
  final outBuilder = BytesBuilder(copy: false);
  final errBuilder = BytesBuilder(copy: false);
  var outSize = 0;
  var errSize = 0;
  var overflowed = false;
  var timedOut = false;
  var exited = false;
  Timer? killTimer;

  void terminateProcess() {
    if (exited) return;
    proc.kill(ProcessSignal.sigterm);
    killTimer ??= Timer(const Duration(milliseconds: 500), () {
      if (!exited) proc.kill(ProcessSignal.sigkill);
    });
  }

  final outDone = Completer<void>();
  late final StreamSubscription<List<int>> outSub;
  outSub = proc.stdout.listen(
    (chunk) {
      if (overflowed) return;
      if (outSize + chunk.length > maxStdoutBytes) {
        overflowed = true;
        terminateProcess();
        unawaited(outSub.cancel());
        if (!outDone.isCompleted) outDone.complete();
        return;
      }
      outBuilder.add(chunk);
      outSize += chunk.length;
    },
    onError: (Object _) {
      if (!outDone.isCompleted) outDone.complete();
    },
    onDone: () {
      if (!outDone.isCompleted) outDone.complete();
    },
    cancelOnError: true,
  );

  final errDone = Completer<void>();
  proc.stderr.listen(
    (chunk) {
      if (errSize >= maxStderrBytes) return;
      final take = chunk.length <= maxStderrBytes - errSize
          ? chunk
          : chunk.sublist(0, maxStderrBytes - errSize);
      errBuilder.add(take);
      errSize += take.length;
    },
    onError: (Object _) {
      if (!errDone.isCompleted) errDone.complete();
    },
    onDone: () {
      if (!errDone.isCompleted) errDone.complete();
    },
    cancelOnError: true,
  );

  final timeoutTimer = Timer(timeout, () {
    timedOut = true;
    terminateProcess();
  });

  final code = await proc.exitCode;
  exited = true;
  timeoutTimer.cancel();
  killTimer?.cancel();
  await Future.wait([outDone.future, errDone.future]);

  final errText = utf8.decode(errBuilder.takeBytes(), allowMalformed: true);
  if (timedOut) {
    return ToolRun(
      -1,
      '',
      const [],
      stderr:
          'timed out after ${timeout.inMilliseconds}ms'
          '${errText.isEmpty ? '' : ': $errText'}',
    );
  }
  if (overflowed) {
    return ToolRun(
      -1,
      '',
      const [],
      stderr:
          'stdout exceeded $maxStdoutBytes bytes'
          '${errText.isEmpty ? '' : ': $errText'}',
    );
  }
  final outBytes = outBuilder.takeBytes();
  return ToolRun(
    code,
    raw ? '' : utf8.decode(outBytes, allowMalformed: true),
    raw ? outBytes : const [],
    stderr: errText,
  );
}

/// Stops the calling thread for [d].
void pauseFor(Duration d) => sleep(d);

/// [data] compressed with gzip, and back again.
List<int> gzipBytes(List<int> data) => gzip.encode(data);
List<int> gunzipBytes(List<int> data) => gzip.decode(data);
