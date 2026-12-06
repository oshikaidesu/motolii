// The queue that draws tiles in another isolate, one batch after another, and the cache path a tile is drawn to.
import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show ValueNotifier;

import 'package:motolii/bridge/engine_paths.dart' show motoliiDir;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile, imageFile;
import 'package:motolii/storage/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/shelf/shelf_disk.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_frames.dart';

/// The cache path of a tile: [kind] and a hash of [key] under the tiles' cache folder.
String tileHome(String kind, String key) {
  var hash = 1469598103934665603;
  for (final c in key.codeUnits) {
    hash = (hash ^ c) * 1099511628211;
  }
  return '$userCacheFolder/tiles/${kind}_${(hash & 0x7fffffffffffffff).toRadixString(16)}.png';
}

/// A queue that draws the tiles of one kind, each requested once, in another isolate.
/// [draw] draws up to [batch] jobs at a time and returns the paths it drew. With [moving], the frames beside each still
/// are evicted from the image cache too. [progress] reports how many are drawn out of how many.
class TileQueue<T> {
  TileQueue(
    this.draw, {
    this.moving = false,
    this.batch = 1 << 30,
    this.progress,
  });
  final List<String> Function(String dir, List<T> jobs) draw;
  final bool moving;
  final int batch;
  final ValueNotifier<(int, int)?>? progress;
  final _asked = <String>{},
      _ready = <String>{},
      _none = <String>{},
      _queue = <(String, T)>[];
  var _drawing = false;
  var _scheduled = false;

  /// Notifies after a batch is drawn, so the tiles redraw.
  final drawn = ValueNotifier<int>(0);

  /// Called with the paths of each batch drawn.
  void Function(List<String> homes)? onDrawn;

  /// Returns the tile at [home], or '' when it is not drawn yet or the engine could not draw it.
  /// [job] is queued once. Uses in-memory readiness sets so repeated UI builds do zero disk stat() calls.
  String of(String home, T job) {
    if (_ready.contains(home)) return home;
    if (_none.contains(home) || _asked.contains(home)) return '';
    if (existsFile(home)) {
      _ready.add(home);
      return home;
    }
    if (existsFile('$home.none')) {
      _none.add(home);
      return '';
    }
    ask(home, job);
    start();
    return '';
  }

  /// Queues [job] once per [key], at index [at] or at the end, whatever is on disk (the caller has decided the tile is stale).
  /// Returns false when [key] was already requested, or under flutter test, where nothing is drawn.
  bool ask(String key, T job, {int? at}) {
    if (envVar('FLUTTER_TEST') == 'true' || !_asked.add(key)) {
      return false;
    }
    _queue.insert(at ?? _queue.length, (key, job));
    return true;
  }

  /// True when [home] has been queued for rendering and neither its image nor `.none` marker exists yet.
  bool isPending(String home) =>
      _asked.contains(home) && !_ready.contains(home) && !_none.contains(home);

  /// True when a custom request [key] is currently queued or rendering.
  bool isPendingKey(String key) => _asked.contains(key);

  void forget(String key) {
    _asked.remove(key);
    _ready.remove(key);
    _none.remove(key);
  }

  void drop(bool Function(T job) where) =>
      _queue.removeWhere((e) => where(e.$2));
  void start() {
    if (_drawing || _scheduled || _queue.isEmpty) return;
    // Coalesce same-frame tile requests into a single batch instead of spawning a 1-item engine on the first tile.
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (!_drawing && _queue.isNotEmpty) unawaited(_work());
    });
  }

  // Serialize tile isolates across all TileQueue instances (Effects, Materials,
  // Copies, Code, Recipes) so Dawn WebGPU never spins up overlapping background engines.
  static Future<void> _serial = Future<void>.value();
  static var _pruned = false;

  /// Runs [action] inside the shared background-engine serialization queue.
  static Future<R> runSerialized<R>(Future<R> Function() action) async {
    final prev = _serial;
    final doneSlot = Completer<void>();
    _serial = doneSlot.future;
    await prev;
    try {
      return await action();
    } finally {
      doneSlot.complete();
    }
  }

  static const _legacyPrefixes = [
    'copies_',
    'copies2_',
    'copies3_',
    'program_',
    'program24_',
  ];

  static void _pruneLegacyOnce() {
    if (_pruned || envVar('FLUTTER_TEST') == 'true') return;
    _pruned = true;
    final cacheDir = '$userCacheFolder/tiles';
    unawaited(
      Isolate.run(
        () => pruneTileCache(cacheDir, legacyPrefixes: _legacyPrefixes),
      ).catchError((_) => 0),
    );
  }

  Future<void> _work() async {
    _pruneLegacyOnce();
    _drawing = true;
    final dir = motoliiDir, draw = this.draw;
    var done = 0;
    try {
      while (_queue.isNotEmpty) {
        progress?.value = (done, done + _queue.length);
        final batchItems = _queue.take(batch).toList();
        _queue.removeRange(0, batchItems.length);
        done += batchItems.length;
        final some = [for (final (_, job) in batchItems) job];
        List<String> homes;
        try {
          homes = await runSerialized(() => Isolate.run(() => draw(dir, some)));
        } catch (_) {
          // Release failed keys so they do not stay permanently pending, and continue remaining batches.
          for (final (key, _) in batchItems) {
            _asked.remove(key);
          }
          continue;
        }
        final drawnSet = homes.toSet();
        for (final h in homes) {
          _ready.add(h);
          _none.remove(h);
        }
        for (final (key, _) in batchItems) {
          if (drawnSet.contains(key)) continue;
          if (existsFile(key)) {
            _ready.add(key);
          } else if (existsFile('$key.none')) {
            _none.add(key);
          } else {
            _asked.remove(key);
          }
        }
        for (final h in homes) {
          for (final p in [
            h,
            if (moving)
              for (final (k, _) in tileMoments.indexed) tileFrame(h, k),
          ]) {
            imageFile(p, cacheWidth: tileReadWide).evict();
          }
        }
        onDrawn?.call(homes);
        drawn.value++;
      }
    } finally {
      _drawing = false;
      progress?.value = null;
    }
  }
}

/// Draws each job's tile in a temporary folder named from [prefix] at [homeOf].
/// When [shared] is true, reuses a single [Motolii] instance across all jobs in the batch
/// and clears layers between jobs; otherwise opens a fresh project per job.
/// If [one] returns false or throws, writes a `.none` marker (unless [writeNone] is false).
List<String> drawTiles<T>(
  String dir,
  String prefix,
  List<T> jobs,
  String Function(T) homeOf,
  bool Function(Motolii m, T job, String home, String folder) one, {
  int size = 1080,
  bool shared = false,
  bool writeNone = true,
  bool throwOnOpenFailure = false,
}) {
  final folder = makeTempFolder(prefix), made = <String>[];
  Motolii? sharedEngine;
  try {
    if (shared) {
      sharedEngine = Motolii.open(
        '$folder/studio.motolii',
        wide: size,
        high: size,
        dir: dir,
      );
      if (sharedEngine == null) {
        if (throwOnOpenFailure) {
          throw StateError('Could not open engine for $prefix');
        }
        return made;
      }
    }
    for (final (i, job) in jobs.indexed) {
      final home = homeOf(job);
      final m =
          sharedEngine ??
          Motolii.open('$folder/$i.motolii', wide: size, high: size, dir: dir);
      if (m == null) continue;
      try {
        makeFolderOf(home);
        if (one(m, job, home, folder)) {
          made.add(home);
        } else if (writeNone) {
          writeText('$home.none', '');
        }
      } catch (_) {
        if (writeNone) {
          try {
            writeText('$home.none', '');
          } catch (_) {}
        }
      } finally {
        if (shared) {
          for (final id in m.layers.toList()) {
            m.remove(id);
          }
        } else {
          m.close();
        }
      }
    }
  } finally {
    sharedEngine?.close();
    try {
      removeFolder(folder);
    } catch (_) {}
  }
  return made;
}
