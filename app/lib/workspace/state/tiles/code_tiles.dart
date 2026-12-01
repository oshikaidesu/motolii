// Tiles for pasted/saved code files on the Create shelf (group Code).
// Uses the same 16-frame JPEG + still PNG pipeline and shared 24 fps TileMoving
// beat as Effects, Create, Expression, and Material tiles.
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/script_files.dart' show writtenAt;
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
    final to = home(file);
    if (existsFile(to) || existsFile('$to.none')) return false;
    final key = '$file ${writtenAt(file)}';
    return _tiles.isPendingKey(key) || existsFile('$to.trying');
  }

  /// Queues the code files whose tile has not been drawn since the file last changed.
  /// A code file that crashed the app (its .trying marker was left behind) waits until its file changes.
  static void ask(Iterable<String> files, void Function() changed) {
    if (envVar('FLUTTER_TEST') == 'true') return;
    _tiles.onDrawn = (_) => changed();
    for (final f in files) {
      final to = home(f), written = writtenAt(f);
      bool since(String p) => existsFile(p) && writtenAt(p).isAfter(written);
      // Treat a leftover .trying marker older than 2 minutes as stale so a prior crash can retry.
      final trying = '$to.trying';
      final busy =
          since(trying) &&
          DateTime.now().difference(writtenAt(trying)) <
              const Duration(minutes: 2);
      if (!since(to) && !busy) {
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
      return made;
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
          if (said >= 1) {
            final base = to.substring(0, to.length - 4);
            final pics = <String>[
              for (final (k, at) in tileMoments.indexed)
                if (m.at(_from + at) && m.still('${base}_$k.png'))
                  '${base}_$k.png',
            ];
            if (pics.length >= tileMoments.length) {
              encodeTileFrames(base, pics, to);
              made.add(to);
            } else {
              for (final p in pics) {
                deleteFile(p);
              }
            }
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
