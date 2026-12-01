// Tiles for pasted/saved code files on the Create shelf (group Code).
// Uses the same 16-frame JPEG + still PNG pipeline and shared 24 fps TileMoving
// beat as Effects, Create, Expression, and Material tiles.
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile, modifiedOf;
import 'package:motolii/storage/shelf/shelf_disk.dart';
import 'package:motolii/workspace/state/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/tiles/tile_media.dart';
import 'package:motolii/workspace/state/tiles/tile_queue.dart';

abstract final class CodeTiles {
  static const _render = 384, _from = 0.8;
  // Four at a time, so a code file that crashes the app loses at most four.
  static final _tiles = TileQueue<(String, String)>(
    _draw,
    moving: true,
    batch: 4,
  );

  /// The cache path of a code file's still PNG (with `_0.jpg`…`_15.jpg` beside it).
  static String home(String file) => tileHome('program16', file);

  /// True while [file]'s code thumbnail is queued or rendering.
  static bool isPending(String file) {
    final written = modifiedOf(file);
    if (written == null) return false;
    final to = home(file);
    bool since(String p) {
      final mt = modifiedOf(p);
      return mt != null && !mt.isBefore(written);
    }

    if (since(to) || since('$to.none')) return false;
    final key = '$file $written';
    final tryingAt = modifiedOf('$to.trying');
    final busy =
        tryingAt != null &&
        !tryingAt.isBefore(written) &&
        DateTime.now().difference(tryingAt) < const Duration(minutes: 2);
    return _tiles.isPendingKey(key) || busy;
  }

  /// Queues the code files whose tile has not been drawn since the file last changed.
  /// A code file that crashed the app (its .trying marker was left behind) waits until its file changes.
  static void ask(Iterable<String> files, void Function() changed) {
    if (envVar('FLUTTER_TEST') == 'true') return;
    _tiles.onDrawn = (_) => changed();
    for (final f in files) {
      final written = modifiedOf(f);
      if (written == null) continue;
      final to = home(f);
      bool since(String p) {
        final mt = modifiedOf(p);
        return mt != null && !mt.isBefore(written);
      }

      // Treat a leftover .trying marker older than 2 minutes as stale so a prior crash can retry.
      final trying = '$to.trying';
      final tryingAt = modifiedOf(trying);
      final busy =
          tryingAt != null &&
          !tryingAt.isBefore(written) &&
          DateTime.now().difference(tryingAt) < const Duration(minutes: 2);
      if (!since(to) && !since('$to.none') && !busy) {
        _tiles.ask('$f $written', (f, to));
      }
    }
    _tiles.start();
  }

  static List<String> _draw(String dir, List<(String, String)> files) {
    final folder = makeTempFolder('motolii_programs');
    final made = <String>[];
    final m = Motolii.open(
      '$folder/tiles.motolii',
      wide: _render,
      high: _render,
      dir: dir,
    );
    if (m == null) {
      try {
        removeFolder(folder);
      } catch (_) {}
      throw StateError('Could not open engine for code tiles');
    }
    try {
      for (final (f, to) in files) {
        makeFolderOf(to);
        makeFile('$to.trying');
        try {
          m.at(0);
          final said = waitTicketAnswer(
            m,
            m.later('adapter', word: f),
            maxPolls: 6000,
            interval: const Duration(milliseconds: 10),
          );
          var drew = false;
          if (said >= 1) {
            final base = to.substring(0, to.length - 4);
            final pics = <String>[
              for (final (k, at) in tileMoments.indexed)
                if (m.at(_from + at) && m.still('${base}_$k.png'))
                  '${base}_$k.png',
            ];
            if (pics.length >= tileMoments.length) {
              encodeTileFrames(base, pics, to);
              if (existsFile('$to.none')) deleteFile('$to.none');
              made.add(to);
              drew = true;
            } else {
              for (final p in pics) {
                deleteFile(p);
              }
            }
          }
          if (!drew) {
            if (existsFile(to)) deleteFile(to);
            final base = to.substring(0, to.length - 4);
            for (var k = 0; k < tileMoments.length; k++) {
              final jpg = '${base}_$k.jpg';
              if (existsFile(jpg)) deleteFile(jpg);
            }
            writeText('$to.none', '');
          }
        } finally {
          for (final t in m.layers.toList()) {
            m.remove(t);
          }
          if (existsFile('$to.trying')) deleteFile('$to.trying');
        }
      }
    } finally {
      m.close();
      try {
        removeFolder(folder);
      } catch (_) {}
    }
    return made;
  }
}
