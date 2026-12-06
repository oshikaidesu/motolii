// Persistent per-effect Layer-2 empirical profile cache.
// Stored under `$userCacheFolder/param_weights/<sha1>.json`, keyed by the
// effect file's modification timestamp so edits invalidate automatically.
// Stores calibrated parameter weights plus auto-discovered PV recipe metadata
// (best showcase sweep, gate toggles to hold active, optimal sample scene, and
// visual-behavior tags derived from the 16-D probe signatures).
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;
import 'package:motolii/storage/disk.dart' show modifiedOf;
import 'package:motolii/storage/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show keepText, readJsonFile;

/// Version tag bumped whenever the Layer-2 visual sensitivity metric or cached
/// profile schema changes.
const empiricalWeightsVersion = 4;

/// Cached Layer-2 empirical findings for one effect file.
class EmpiricalEffectProfile {
  const EmpiricalEffectProfile({
    required this.weights,
    this.bestKnob,
    this.heldKnobs = const {},
    this.scene = '',
    this.visualTags = const [],
  });

  /// Calibrated 0..9.5 parameter weights keyed by raw knob name.
  final Map<String, double> weights;

  /// Empirically chosen PV showcase sweep `(rawKnob, from, to)`, if any.
  final (String, double, double)? bestKnob;

  /// Gate toggles or master knobs held active while showing [bestKnob]
  /// (e.g. `{'binary_glitch_enable': 1.0}` unlocked by Mini Morris).
  final Map<String, double> heldKnobs;

  /// Sample scene where the effect visibly responded: `''` (default photo),
  /// `'shape'` (transparent cutout), or `'motion'` (moving clip/card).
  final String scene;

  /// Auto-classified visual behavior tags (`blur`, `glitch`, `warp`, `color`,
  /// `edge`, `motion`) derived from measured visual-change statistics.
  final List<String> visualTags;
}

abstract final class EmpiricalWeightsStore {
  /// Session cache ceiling sized to hold the full Effects catalog without eviction thrash.
  static const maxCacheEntries = 4096;

  static final _mem = <String, (int, EmpiricalEffectProfile?)>{};

  /// Test-only directory override so unit tests never touch the user cache.
  static String? cacheDirOverride;

  /// Current number of cached entries (exposed for tests).
  static int get cachedEntryCount => _mem.length;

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
  static Map<String, double>? read(String filePath) =>
      readProfile(filePath)?.weights;

  /// Reads the full cached [EmpiricalEffectProfile] for [filePath], or null if
  /// absent/stale. Memoizes per-session without repeated `statSync` calls until
  /// [invalidate] is invoked.
  static EmpiricalEffectProfile? readProfile(String filePath) {
    if (_mem.containsKey(filePath)) return _mem[filePath]!.$2;

    final mtime = _mtimeOf(filePath);
    if (mtime == null) {
      _remember(filePath, 0, null);
      return null;
    }

    final raw = readJsonFile(_entryPath(filePath));
    EmpiricalEffectProfile? profile;
    if (raw is Map<String, dynamic> &&
        raw['v'] == empiricalWeightsVersion &&
        raw['mtime'] == mtime &&
        raw['weights'] is Map) {
      final weights = <String, double>{};
      for (final MapEntry(:key, :value) in (raw['weights'] as Map).entries) {
        if (key is String && value is num) {
          weights[key] = value.toDouble().clamp(0.0, 10.0);
        }
      }
      if (weights.isNotEmpty) {
        (String, double, double)? bestKnob;
        if (raw['best'] case [final String k, final num from, final num to]) {
          bestKnob = (k, from.toDouble(), to.toDouble());
        }
        final held = <String, double>{};
        if (raw['held'] case final Map h) {
          for (final MapEntry(:key, :value) in h.entries) {
            if (key is String && value is num) held[key] = value.toDouble();
          }
        }
        final scene = raw['scene'] is String ? raw['scene'] as String : '';
        final tags = <String>[
          if (raw['tags'] case final List list)
            for (final t in list)
              if (t is String && t.isNotEmpty) t,
        ];
        profile = EmpiricalEffectProfile(
          weights: weights,
          bestKnob: bestKnob,
          heldKnobs: held,
          scene: scene,
          visualTags: tags,
        );
      }
    }
    _remember(filePath, mtime, profile);
    return profile;
  }

  /// Persists empirical [weights] (without extra PV metadata) for [filePath].
  static bool save(String filePath, Map<String, double> weights) =>
      saveProfile(filePath, EmpiricalEffectProfile(weights: weights));

  /// Persists a full [EmpiricalEffectProfile] for [filePath] at its current mtime.
  static bool saveProfile(String filePath, EmpiricalEffectProfile profile) {
    if (profile.weights.isEmpty) return false;
    final mtime = _mtimeOf(filePath);
    if (mtime == null) return false;
    final cleanWeights = <String, double>{
      for (final MapEntry(:key, :value) in profile.weights.entries)
        key: (value.clamp(0.0, 10.0) * 10).round() / 10.0,
    };
    final cleanProfile = EmpiricalEffectProfile(
      weights: cleanWeights,
      bestKnob: profile.bestKnob,
      heldKnobs: Map<String, double>.unmodifiable(profile.heldKnobs),
      scene: profile.scene,
      visualTags: List<String>.unmodifiable(profile.visualTags),
    );
    final payload = jsonEncode({
      'v': empiricalWeightsVersion,
      'mtime': mtime,
      'file': filePath,
      'weights': cleanWeights,
      if (cleanProfile.bestKnob case (final k, final a, final b))
        'best': [k, a, b],
      if (cleanProfile.heldKnobs.isNotEmpty) 'held': cleanProfile.heldKnobs,
      if (cleanProfile.scene.isNotEmpty) 'scene': cleanProfile.scene,
      if (cleanProfile.visualTags.isNotEmpty) 'tags': cleanProfile.visualTags,
    });
    keepText(_entryPath(filePath), payload);
    _remember(filePath, mtime, cleanProfile);
    return true;
  }

  static void _remember(
    String filePath,
    int mtime,
    EmpiricalEffectProfile? profile,
  ) {
    if (!_mem.containsKey(filePath) && _mem.length >= maxCacheEntries) {
      _mem.remove(_mem.keys.first);
    }
    _mem[filePath] = (mtime, profile);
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
