// Small files the app keeps: atomic write (temp + rename) and JSON reads.
import 'dart:convert';
import 'dart:io';

int _atomicWriteSeq = 0;

/// Writes text or bytes to [f] atomically (same-dir temp file + rename), creating
/// parent folders first. When [ownerOnly] is true on POSIX, restricts mode to
/// 0600 before moving into place so secrets are never world-readable.
/// Any error is ignored so callers keep best-effort persistence semantics.
void fileKeep(File f, Object data, {bool ownerOnly = false}) {
  File? tmp;
  try {
    f.parent.createSync(recursive: true);
    final seq = _atomicWriteSeq++;
    tmp = File('${f.path}.tmp.$pid.$seq');
    if (ownerOnly && !Platform.isWindows) {
      // Create empty file and restrict mode to 0600 BEFORE writing secrets.
      tmp.createSync(exclusive: true);
      Process.runSync('chmod', ['600', tmp.path]);
    }
    if (data is String) {
      tmp.writeAsStringSync(data, flush: true);
    } else {
      tmp.writeAsBytesSync(data as List<int>, flush: true);
    }
    tmp.renameSync(f.path);
    tmp = null;
  } catch (_) {
    try {
      if (tmp != null && tmp.existsSync()) tmp.deleteSync();
    } catch (_) {}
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
