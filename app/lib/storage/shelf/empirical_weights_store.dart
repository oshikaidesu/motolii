// Persistent per-effect Layer-2 empirical parameter weights cache.
// Stored under `$userCacheFolder/param_weights/<sha1>.json`, keyed by the
// effect file's modification timestamp so edits invalidate automatically.
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;
import 'package:motolii/storage/disk.dart' show modifiedOf;
import 'package:motolii/storage/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show keepText, readJsonFile;

/// Version tag bumped whenever the Layer-2 visual sensitivity metric changes.
const empiricalWeightsVersion = 2;

abstract final class EmpiricalWeightsStore {
  static final _mem = <String, (int, Map<String, double>?)>{};

  /// Test-only directory override so unit tests never touch the user cache.
  static String? cacheDirOverride;

  static String get _cacheDir =>
      cacheDirOverride ?? '$userCacheFolder/param_weights';

  /// Clears in-memory memoization (e.g. after a background tile isolate writes
  /// fresh empirical measurements to disk). Pass null to clear all entries.
  static void invalidate([String? filePath]) {
    if (filePath == null) {
      _mem.clear();
    } else {
      _mem.remove(filePath);
    }
  }

  /// Reads cached empirical weights for [filePath] (may include `#section`),
  /// returning null if no cache exists or the source file's mtime changed.
  static Map<String, double>? read(String filePath) {
    final mtime = _mtimeOf(filePath);
    if (mtime == null) return null;
    final cached = _mem[filePath];
    if (cached != null && cached.$1 == mtime) return cached.$2;

    final raw = readJsonFile(_entryPath(filePath));
    Map<String, double>? weights;
    if (raw is Map<String, dynamic> &&
        raw['v'] == empiricalWeightsVersion &&
        raw['mtime'] == mtime &&
        raw['weights'] is Map) {
      final parsed = <String, double>{};
      for (final MapEntry(:key, :value) in (raw['weights'] as Map).entries) {
        if (key is String && value is num) {
          parsed[key] = value.toDouble().clamp(0.0, 10.0);
        }
      }
      if (parsed.isNotEmpty) weights = parsed;
    }
    if (_mem.length >= 256) _mem.remove(_mem.keys.first);
    _mem[filePath] = (mtime, weights);
    return weights;
  }

  /// Persists empirical [weights] for [filePath] at its current mtime.
  static bool save(String filePath, Map<String, double> weights) {
    if (weights.isEmpty) return false;
    final mtime = _mtimeOf(filePath);
    if (mtime == null) return false;
    final clean = <String, double>{
      for (final MapEntry(:key, :value) in weights.entries)
        key: (value.clamp(0.0, 10.0) * 10).round() / 10.0,
    };
    final payload = jsonEncode({
      'v': empiricalWeightsVersion,
      'mtime': mtime,
      'file': filePath,
      'weights': clean,
    });
    keepText(_entryPath(filePath), payload);
    _mem[filePath] = (mtime, clean);
    return true;
  }

  static String _entryPath(String filePath) {
    final digest = sha1.convert(utf8.encode(filePath)).toString();
    return '$_cacheDir/$digest.json';
  }

  static int? _mtimeOf(String filePath) {
    final hash = filePath.indexOf('#', filePath.lastIndexOf('/') + 1);
    final diskPath = hash >= 0 ? filePath.substring(0, hash) : filePath;
    return modifiedOf(diskPath)?.millisecondsSinceEpoch;
  }
}
