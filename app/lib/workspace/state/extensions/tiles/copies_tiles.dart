// Tiles for the Expression / Relation / CSS entries on the Create shelf.
// Drawn in another isolate via TileQueue, cached in ~/Library/Caches/Motolii/tiles/,
// and played on loop by TileMoving. Static expressions/relations automatically sweep
// their most representative parameter via tellingKnob (same mechanism as Effects shelf).
import 'package:motolii/bridge/engine_paths.dart' show motoliiShelves;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/io/disk.dart' show existsFile, modifiedOf;
import 'package:motolii/storage/io/host_platform.dart' show slashed;
import 'package:motolii/storage/media/script_files.dart' show linesOf;
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_knob.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_media.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_queue.dart';
import 'package:motolii/workspace/state/workspace_controller.dart'
    show defaultTextFont;

/// Tiles for the Expression / Relation entries on the Create shelf.
abstract final class CopiesTiles {
  static final _tiles = TileQueue<(String, String)>(
    draw,
    moving: true,
    batch: 8,
  );

  /// Notifies after a batch is drawn, so the tiles redraw.
  static final drawn = _tiles.drawn;

  static final _homeCache = <String, String>{};

  /// Clears memoized cache paths when expression files change on disk.
  static void forgetCache() => _homeCache.clear();

  /// The cache path of [file]'s tile, named by its path and modification time.
  static String home(String file) => _homeCache.putIfAbsent(file, () {
    final at = existsFile(file)
        ? (modifiedOf(file) ?? DateTime.fromMillisecondsSinceEpoch(0))
              .microsecondsSinceEpoch
        : 0;
    return tileHome('copies4', '$file|$at|v4');
  });

  /// Returns [file]'s tile, or '' when it is not drawn yet or the engine rejects the file. It is requested once.
  static String of(String file) {
    final h = home(file);
    return _tiles.of(h, (file, h));
  }

  static bool isPending(String file) => _tiles.isPending(home(file));

  /// Draws each file's tile at its cache path and returns the paths drawn.
  static List<String> draw(String dir, List<(String, String)> files) =>
      drawTiles(dir, 'motolii_copies', files, (j) => j.$2, (
        m,
        job,
        home,
        folder,
      ) {
        final (f, _) = job;
        final target = _put(m, f, folder);
        if (target <= 0) return false;
        final sweep = autoSweepKnob(m, target, folder, file: f, dir: dir);
        return captureTileFrames(
          m,
          home,
          onFrame: sweep == null
              ? null
              : (u) =>
                    m.set(target, sweep.$1, easeAlong([sweep.$2, sweep.$3], u)),
        );
      }, shared: true);

  static const _copyFill = 'ff5a5f ffd166 4ecdc4 5b8cff c084fc';

  /// Builds the tile's scene for expression/CSS file [f].
  /// Returns the target layer ID (> 0) on success, or 0 if the engine rejected [f].
  static int _put(Motolii m, String f, String folder) {
    m
      ..say(0, 'behind', 'colour')
      ..say(0, 'background', '181c24');

    final sf = slashed(f);
    final stem = sf.split('/').last.toLowerCase();
    if (sf.endsWith('.css')) return _putCss(m, sf, stem);

    final dir = _shelvesRootOf(sf);
    switch (stem) {
      case 'wave.js':
        return _addRepeated(
          m,
          dir,
          sf,
          size: 0.26,
          copies: 7,
          repeat: const {'js_StepX': 0.36},
          props: const {
            'js_wave_y': 0.45,
            'js_wave_phase': 1.2,
            'js_wave_speed': 1.4,
            'js_wave_size': 0.3,
          },
        );
      case 'rigid_body.js':
      case 'wind.js':
        return _putPhysics(m, dir, sf, isWind: stem == 'wind.js');
      case 'away_from_dark.js':
        return _putAwayFromDark(m, dir, sf);
      case 'rise_to_sound.js':
        return _putRiseToSound(m, dir, sf, folder);
    }

    final header = linesOf(f).take(14).join('\n');
    final isTextFx =
        stem.endsWith('_in.js') ||
        stem.endsWith('_out.js') ||
        stem.startsWith('print_') ||
        stem == 'lyric.js' ||
        stem == 'texflow.js' ||
        header.contains('sourceText(') ||
        header.contains('textStyles(') ||
        header.contains('per-letter');
    if (isTextFx) return _putTextExpression(m, sf, stem, header);

    // Generic expression / distribution driven by file headers + autoSweepKnob.
    final explicitCopies = _head(sf, 'copies');
    final single =
        explicitCopies == null &&
        sf.contains('/expressions/') &&
        stem != 'repeater.js';
    final shape = _said(f, 'make shape') ?? (single ? 'rect' : 'circle');
    final t = m.add('shape', shape);
    final rawSize = _head(f, 'size') ?? 0.1;
    m
      ..say(t, 'fill', single ? 'ff6b8b ffd166' : 'ff5a5f')
      ..say(t, 'copy_fill', _copyFill)
      ..set(t, 'size', single ? 0.85 : (rawSize * 2.5).clamp(0.14, 0.6))
      ..set(t, 'copies', single ? 1 : (explicitCopies ?? 7));
    if (single) m.set(t, 'round', 0.18);
    for (final l in linesOf(
      f,
    ).takeWhile((l) => l.startsWith('//') && !l.startsWith('// then '))) {
      if (RegExp(r'^// (say|set) ([a-z_]+) (.+)$').firstMatch(l) case final w?
          when !{'size', 'copies', 'script'}.contains(w[2])) {
        w[1] == 'say'
            ? m.say(t, w[2]!, w[3]!)
            : m.set(t, w[2]!, double.tryParse(w[3]!) ?? 0);
      }
    }
    if (shape == 'line') m.set(t, 'tall', (_head(f, 'tall') ?? 1) * 4);
    final ok =
        _answered(m, m.later('fx_file', layer: t, word: f)) &&
        _answered(m, m.later('code', word: f));
    return ok ? t : 0;
  }

  static int _putTextExpression(
    Motolii m,
    String f,
    String stem,
    String header,
  ) {
    final t = m.add('text', defaultTextFont);
    final isOut = stem.endsWith('_out.js') || stem == 'print_off.js';
    m
      ..say(t, 'text', 'ABCDE')
      ..say(t, 'fill', 'ffffff')
      ..say(t, 'copy_fill', _copyFill)
      ..say(t, 'split', 'letters')
      ..set(t, 'size', 0.62)
      ..set(t, 'align', 0.5)
      ..set(t, 'duration', isOut ? 1.45 : 2.2);
    if (!_answered(m, m.later('fx_file', layer: t, word: f))) return 0;
    if (header.contains('--track@far:')) m.set(t, 'js_far', 1.6);
    if (stem == 'lyric.js' || stem == 'texflow.js') {
      _setProps(m, t, const {
        'js_distance': 1.2,
        'js_length': 0.5,
        'js_delay': 0.08,
      });
    }
    return t;
  }

  static int _putPhysics(
    Motolii m,
    String dir,
    String f, {
    required bool isWind,
  }) {
    final rigid = isWind ? '$dir/expressions/rigid_body.js' : f;
    final floor = m.add('shape', 'rect');
    m
      ..say(floor, 'fill', '475569')
      ..set(floor, 'size', 0.15)
      ..set(floor, 'wide', 16)
      ..set(floor, 'y', -0.84);
    if (!_answered(m, m.later('fx_file', layer: floor, word: rigid))) return 0;
    m.set(floor, 'js_mass', 0);

    final boxes = _addRepeated(
      m,
      dir,
      rigid,
      shape: 'rect',
      size: isWind ? 0.3 : 0.34,
      copies: 4,
      round: 0.12,
      x: isWind ? -0.55 : null,
      y: isWind ? -0.3 : 0.55,
      repeat: isWind
          ? const {'js_StepX': 0.34, 'js_StepY': 0.32}
          : const {'js_StepX': 0.48, 'js_StepY': 0.14, 'js_Rotate': 14},
      props: isWind
          ? const {'js_gravity': 0.35, 'js_bounce': 0.4}
          : const {'js_bounce': 0.65, 'js_gravity': 1.6},
    );
    if (boxes <= 0 || !isWind) return boxes;
    if (!_answered(m, m.later('fx_file', layer: boxes, word: f))) return 0;
    _setProps(m, boxes, const {'js_wind': 24, 'js_lift': 7});
    return boxes;
  }

  static int _putAwayFromDark(Motolii m, String dir, String f) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    m.say(0, 'background', 'e2e8f0');
    final dark = m.add('shape', 'circle');
    m
      ..say(dark, 'fill', '0b0e14')
      ..set(dark, 'size', 1.05)
      ..key(dark, 'x', t0, -1.1)
      ..key(dark, 'x', t1, 1.1);
    return _addRepeated(
      m,
      dir,
      f,
      size: 0.17,
      copies: 25,
      repeat: const {'js_Columns': 5, 'js_StepX': 0.45, 'js_StepY': -0.45},
      props: {'js_video': dark.toDouble(), 'js_reach': 0.35, 'js_push': 0.85},
    );
  }

  static int _putRiseToSound(Motolii m, String dir, String f, String folder) {
    final wav = '$folder/pulse.wav';
    final made = ffmpeg([
      '-f',
      'lavfi',
      '-i',
      'aevalsrc=0.7*(0.5+0.5*sin(2*PI*2.2*t))*sin(2*PI*(180+700*t)*t):d=2:s=48000',
      wav,
    ]);
    final bars = _addRepeated(
      m,
      dir,
      f,
      shape: 'rect',
      size: 0.24,
      copies: 8,
      wide: 0.7,
      y: -0.45,
      repeat: const {'js_StepX': 0.32},
    );
    if (bars > 0 && made != null && made.exitCode == 0 && existsFile(wav)) {
      final audio = m.add('video', wav);
      _setProps(m, bars, {
        'js_sound': audio.toDouble(),
        'js_start': 100,
        'js_end': 1800,
        'js_height': 520,
      });
    }
    return bars;
  }

  static int _putCss(Motolii m, String f, String stem) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    if (stem.contains('flex') ||
        stem.contains('grid') ||
        stem.contains('bento')) {
      final grp = m.add('shape', 'null');
      int? firstCard;
      for (final hex in const ['ff5a5f', '4ecdc4', 'ffd166', '7c83fd']) {
        final card = m.add('shape', 'rect');
        m
          ..set(card, 'parent', grp.toDouble())
          ..say(card, 'fill', hex)
          ..set(card, 'size', 0.46)
          ..set(card, 'round', 0.14);
        firstCard ??= card;
      }
      // Animate one item's scale so live Flexbox/Grid reflow is clearly visible.
      m
        ..key(firstCard!, 'scale_x', t0, 0.7)
        ..key(firstCard, 'scale_x', t1, 1.85);
      return _answered(m, m.later('fx_file', layer: grp, word: f)) ? grp : 0;
    }
    final t = m.add('text', defaultTextFont);
    m
      ..say(t, 'text', 'HOP!')
      ..say(t, 'fill', 'f3f5f8')
      ..say(t, 'copy_fill', _copyFill)
      ..say(t, 'split', 'letters')
      ..set(t, 'size', 0.72)
      ..set(t, 'align', 0.5);
    return _answered(m, m.later('fx_file', layer: t, word: f)) ? t : 0;
  }

  static int _addRepeated(
    Motolii m,
    String dir,
    String f, {
    String shape = 'circle',
    required double size,
    required int copies,
    double? wide,
    double? round,
    double? x,
    double? y,
    Map<String, double> repeat = const {},
    Map<String, double> props = const {},
  }) {
    final t = m.add('shape', shape);
    m
      ..say(t, 'fill', '4ecdc4')
      ..say(t, 'copy_fill', _copyFill)
      ..set(t, 'size', size)
      ..set(t, 'copies', copies.toDouble());
    if (wide != null) m.set(t, 'wide', wide);
    if (round != null) m.set(t, 'round', round);
    if (x != null) m.set(t, 'x', x);
    if (y != null) m.set(t, 'y', y);
    if (!_answered(
      m,
      m.later('fx_file', layer: t, word: '$dir/create/repeats/repeater.js'),
    )) {
      return 0;
    }
    _setProps(m, t, repeat);
    if (!_answered(m, m.later('fx_file', layer: t, word: f))) return 0;
    _setProps(m, t, props);
    return t;
  }

  static void _setProps(Motolii m, int id, Map<String, double> props) {
    for (final e in props.entries) {
      m.set(id, e.key, e.value);
    }
  }

  static String _shelvesRootOf(String f) {
    const marker = '/expressions/';
    final idx = f.lastIndexOf(marker);
    if (idx >= 0) return f.substring(0, idx);
    return motoliiShelves;
  }

  /// The number a header line sets, such as "// set size 0.03", or null when the header has none.
  static double? _head(String file, String name) {
    for (final l in linesOf(file).takeWhile((l) => l.startsWith('//'))) {
      if (RegExp('^// set $name ([0-9.]+)').firstMatch(l)?[1] case final v?) {
        return double.tryParse(v);
      }
    }
    return null;
  }

  /// The word a header line gives, such as "// make shape line", or null when the header has none.
  static String? _said(String file, String what) {
    for (final l in linesOf(file).takeWhile((l) => l.startsWith('//'))) {
      if (RegExp('^// $what ([a-z_]+)').firstMatch(l)?[1] case final v?) {
        return v;
      }
    }
    return null;
  }

  static bool _answered(Motolii m, int ticket) =>
      waitTicketAnswer(m, ticket) == 1;
}
