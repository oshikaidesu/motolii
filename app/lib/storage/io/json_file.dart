// Small files the app keeps: atomic write (temp + rename), private cache dirs, and checked JSON reads.
import 'dart:convert';
import 'dart:developer' show log;
import 'dart:io';

int _atomicWriteSeq = 0;
final _privateDirsChecked = <String>{};

/// Optional test hook overriding `chmod` execution for `fileKeep(ownerOnly: true)`.
ProcessResult Function(String executable, List<String> arguments)?
chmodRunnerForTest;

/// Ensures [path] exists and restricts its mode to 0700 on POSIX (once per path per process).
Directory ensurePrivateDir(String path) {
  final dir = Directory(path);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  if (!Platform.isWindows && _privateDirsChecked.add(dir.path)) {
    try {
      final run = chmodRunnerForTest ?? Process.runSync;
      final res = run('chmod', ['700', dir.path]);
      if (res.exitCode != 0) {
        log(
          'ensurePrivateDir: chmod 700 failed for ${dir.path} (exit ${res.exitCode}): ${res.stderr}',
          name: 'motolii',
        );
      }
    } catch (e, stack) {
      log(
        'ensurePrivateDir: chmod 700 error for ${dir.path}: $e',
        name: 'motolii',
        error: e,
        stackTrace: stack,
      );
    }
  }
  return dir;
}

/// Writes text or bytes to [f] atomically (same-dir temp file + rename), creating
/// parent folders first. When [ownerOnly] is true on POSIX, enforces mode 0600
/// before writing data and refuses to publish the file if `chmod` fails.
/// Returns true on success, false on error (logged).
bool fileKeep(File f, Object data, {bool ownerOnly = false}) {
  File? tmp;
  try {
    f.parent.createSync(recursive: true);
    final seq = _atomicWriteSeq++;
    tmp = File('${f.path}.tmp.$pid.$seq');
    if (ownerOnly && !Platform.isWindows) {
      // Create empty file and restrict mode to 0600 BEFORE writing secrets.
      tmp.createSync(exclusive: true);
      final run = chmodRunnerForTest ?? Process.runSync;
      final res = run('chmod', ['600', tmp.path]);
      if (res.exitCode != 0) {
        log(
          'fileKeep: chmod 600 failed for ${tmp.path} (exit ${res.exitCode}): ${res.stderr}',
          name: 'motolii',
        );
        try {
          if (tmp.existsSync()) tmp.deleteSync();
        } catch (_) {}
        tmp = null;
        return false;
      }
    }
    if (data is String) {
      tmp.writeAsStringSync(data, flush: true);
    } else {
      tmp.writeAsBytesSync(data as List<int>, flush: true);
    }
    tmp.renameSync(f.path);
    tmp = null;
    return true;
  } catch (e, stack) {
    log(
      'fileKeep failed for ${f.path}: $e',
      name: 'motolii',
      error: e,
      stackTrace: stack,
    );
    try {
      if (tmp != null && tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
    return false;
  }
}

/// Best-effort backup of an existing corrupt file to `<path>.corrupt`.
/// Returns true if a backup exists after this call.
bool backupCorruptFile(File f, {Object? error}) {
  if (!f.existsSync()) return false;
  final backup = File('${f.path}.corrupt');
  try {
    if (!backup.existsSync()) {
      f.copySync(backup.path);
    }
    log(
      'Preserved corrupt file ${f.path} at ${backup.path}${error != null ? ': $error' : ''}',
      name: 'motolii',
    );
    return true;
  } catch (e, stack) {
    log(
      'Failed to back up corrupt file ${f.path}: $e',
      name: 'motolii',
      error: e,
      stackTrace: stack,
    );
    return false;
  }
}

/// Decodes JSON from [f], distinguishing missing files from corrupt/unreadable ones.
/// On corrupt/unreadable existing files, logs and creates a `<path>.corrupt` backup.
({Object? value, bool missing, bool corrupt}) fileJsonChecked(File f) {
  if (!f.existsSync()) {
    return (value: null, missing: true, corrupt: false);
  }
  try {
    return (
      value: jsonDecode(f.readAsStringSync()),
      missing: false,
      corrupt: false,
    );
  } catch (e, stack) {
    log(
      'Failed to read/parse JSON ${f.path}: $e',
      name: 'motolii',
      error: e,
      stackTrace: stack,
    );
    backupCorruptFile(f, error: e);
    return (value: null, missing: false, corrupt: true);
  }
}

/// The JSON decoded from [f], or null if the file is missing or is not JSON.
Object? fileJson(File f) {
  try {
    return jsonDecode(f.readAsStringSync());
  } catch (_) {
    return null;
  }
}

/// The list stored in [f] as JSON, or an empty list if the file is missing or does not hold a list.
List fileList(File f) => switch (fileJson(f)) {
  final List l => l,
  _ => const [],
};
