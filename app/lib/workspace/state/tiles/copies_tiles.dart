// Tiles for the Expression / Relation / CSS entries on the Create shelf.
// Drawn in another isolate via TileQueue, cached in ~/Library/Caches/Motolii/tiles/,
// and played on loop by TileMoving.
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/host_platform.dart' show hostIsMacOS;
import 'package:motolii/storage/script_files.dart' show linesOf, writtenAt;
import 'package:motolii/storage/shelf_disk.dart';
import 'package:motolii/workspace/state/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/tiles/tile_media.dart';
import 'package:motolii/workspace/state/tiles/tile_queue.dart';
import 'package:motolii/workspace/state/workspace_controller.dart'
    show defaultTextFont;

/// Tiles for the Expression / Relation entries on the Create shelf.
abstract final class CopiesTiles {
  static final _tiles = TileQueue<(String, String)>(draw, moving: true);

  /// Notifies after a batch is drawn, so the tiles redraw.
  static final drawn = _tiles.drawn;

  /// The cache path of [file]'s tile, named by its path and modification time.
  static String home(String file) {
    final at = existsFile(file) ? writtenAt(file).microsecondsSinceEpoch : 0;
    return tileHome('copies3', '$file|$at|v3');
  }

  /// Returns [file]'s tile, or '' when it is not drawn yet or the engine rejects the file. It is requested once.
  static String of(String file) {
    final h = home(file);
    return _tiles.of(h, (file, h));
  }

  /// Draws each file's tile at its cache path and returns the paths drawn.
  static List<String> draw(String dir, List<(String, String)> files) {
    final extras = <String>[];
    try {
      return drawTiles(dir, 'motolii_copies', files, (j) => j.$2, (
        m,
        job,
        home,
      ) {
        final (f, _) = job;
        final on = _put(m, f, extras);
        final base = home.substring(0, home.length - 4);
        final pictures = [
          if (on)
            for (final (k, at) in tileMoments.indexed)
              if (m.at(at) && m.still('${base}_$k.png')) '${base}_$k.png',
        ];
        if (pictures.length >= tileMoments.length) {
          if (hostIsMacOS) runTool('sips', ['-Z', '192', ...pictures]);
          copyFile(pictures[tileStill], home);
          ffmpeg([
            '-i',
            '${base}_%d.png',
            '-q:v',
            '6',
            '-start_number',
            '0',
            '${base}_%d.jpg',
          ]);
        }
        for (final p in pictures) {
          deleteFile(p);
        }
        return pictures.length >= tileMoments.length;
      });
    } finally {
      for (final d in extras) {
        try {
          removeFolder(d);
        } catch (_) {}
      }
    }
  }

  static const _palette = ['ff5a5f', 'ffd166', '4ecdc4', '5b8cff', 'c084fc'];

  /// Builds the tile's scene for expression/relation/CSS file [f].
  /// Returns whether the engine accepted the file cleanly.
  static bool _put(Motolii m, String f, List<String> extras) {
    m
      ..say(0, 'behind', 'colour')
      ..say(0, 'background', '181c24');

    final stem = f.split('/').last.toLowerCase();

    // 1. Relations (shelves/relations/*.js): tailored stage per relation so each
    // motion (orbit, row, follow, push, gravity, flock, swell, look, etc.) is unmistakable.
    if (f.contains('/relations/')) {
      return _putRelation(m, f, stem);
    }

    // 2. CSS layout / text animations (.css).
    if (f.endsWith('.css')) {
      return _putCss(m, f, stem);
    }

    // 3. Special expressions whose defaults are 0 or need companion layers to move.
    if (stem == 'wave.js') return _putWave(m, f);
    if (stem == 'field.js') return _putField(m, f);
    if (stem == 'scale_assist.js') return _putScaleAssist(m, f);
    if (stem == 'rigid_body.js') return _putRigidBody(m, f);
    if (stem == 'wind.js') return _putWind(m, f);
    if (stem == 'away_from_dark.js') return _putAwayFromDark(m, f);
    if (stem == 'rise_to_sound.js') return _putRiseToSound(m, f, extras);

    // 4. Letter / text animators (fade/slide/bounce/spring/swing/print/lyric/texflow).
    if (_isLetterAnimator(stem)) {
      return _putLetterAnimator(m, f, stem);
    }

    // 5. Multi-copy distribution expressions (Repeater, AE Grid/Ring/Stagger, Maze, Sunflower, Wave rows, Poster).
    final explicitCopies = _head(f, 'copies');
    final shape = _said(f, 'make shape') ?? 'circle';
    final t = m.add('shape', shape);
    final rawSize = _head(f, 'size') ?? 0.1;
    m
      ..say(t, 'fill', 'ff3366')
      ..set(t, 'size', (rawSize * 2.5).clamp(0.08, 0.6))
      ..set(t, 'copies', explicitCopies ?? 6);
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
    if (!ok) return false;

    final t0 = tileMoments.first, t1 = tileMoments.last;
    if (stem == 'repeater.js') {
      m
        ..say(t, 'copy_fill', 'ff5a5f ffd166 4ecdc4 5b8cff c084fc')
        ..set(t, 'copies', 7)
        ..set(t, 'size', 0.28)
        ..key(t, 'js_StepX', t0, 0.08)
        ..key(t, 'js_StepX', t1, 0.36)
        ..key(t, 'js_Turn', t0, 0)
        ..key(t, 'js_Turn', t1, 180);
    } else if (stem == 'ae_grid.js') {
      m
        ..say(t, 'copy_fill', 'ffd166 ff5a5f 5b8cff')
        ..set(t, 'size', 0.16)
        ..key(t, 'js_Spacing', t0, 75)
        ..key(t, 'js_Spacing', t1, 175);
    } else if (stem == 'ae_ring.js') {
      m
        ..say(t, 'copy_fill', 'ff5a5f ffd166 4ecdc4')
        ..set(t, 'size', 0.16)
        ..key(t, 'js_Turn', t0, 0)
        ..key(t, 'js_Turn', t1, 150)
        ..key(t, 'js_Radius', t0, 180)
        ..key(t, 'js_Radius', t1, 310);
    } else if (stem == 'ae_stagger.js') {
      m
        ..say(t, 'copy_fill', '4ecdc4 5b8cff c084fc')
        ..set(t, 'size', 0.2);
    }
    return true;
  }

  static bool _isLetterAnimator(String stem) => const {
    'bounce_in.js',
    'fade_in.js',
    'fade_out.js',
    'fall_out.js',
    'lyric.js',
    'print_off.js',
    'print_on.js',
    'random_fade_in.js',
    'random_fade_out.js',
    'slide_in.js',
    'slide_out.js',
    'spring_in.js',
    'swing_3d_in.js',
    'swing_3d_out.js',
    'texflow.js',
  }.contains(stem);

  static bool _putLetterAnimator(Motolii m, String f, String stem) {
    final t = m.add('text', defaultTextFont);
    final isOut = stem.endsWith('_out.js') || stem == 'print_off.js';
    m
      ..say(t, 'text', 'ABCDE')
      ..say(t, 'fill', 'ffffff')
      ..say(t, 'copy_fill', 'ff5a5f ffd166 4ecdc4 5b8cff c084fc')
      ..say(t, 'split', 'letters')
      ..set(t, 'size', 0.62)
      ..set(t, 'align', 0.5)
      ..set(t, 'duration', isOut ? 1.45 : 2.2);
    if (!_answered(m, m.later('fx_file', layer: t, word: f))) return false;
    if (stem.startsWith('slide_') ||
        stem == 'bounce_in.js' ||
        stem == 'spring_in.js' ||
        stem == 'fall_out.js') {
      m.set(t, 'js_far', 1.6);
    }
    if (stem == 'lyric.js' || stem == 'texflow.js') {
      m
        ..set(t, 'js_distance', 1.2)
        ..set(t, 'js_length', 0.5)
        ..set(t, 'js_delay', 0.08);
    }
    return true;
  }

  static bool _putWave(Motolii m, String f) {
    final t = m.add('shape', 'circle');
    m
      ..say(t, 'fill', '4ecdc4')
      ..say(t, 'copy_fill', 'ff5a5f ffd166 4ecdc4 5b8cff')
      ..set(t, 'size', 0.26)
      ..set(t, 'copies', 7);
    final dir = f.substring(0, f.lastIndexOf('/expressions/'));
    if (!_answered(
      m,
      m.later('fx_file', layer: t, word: '$dir/create/repeats/repeater.js'),
    )) {
      return false;
    }
    m.set(t, 'js_StepX', 0.36);
    if (!_answered(m, m.later('fx_file', layer: t, word: f))) return false;
    m
      ..set(t, 'js_wave_y', 0.45)
      ..set(t, 'js_wave_phase', 1.2)
      ..set(t, 'js_wave_speed', 1.4)
      ..set(t, 'js_wave_size', 0.3);
    return true;
  }

  static bool _putField(Motolii m, String f) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    final t = m.add('shape', 'circle');
    m
      ..say(t, 'fill', 'ffd166')
      ..say(t, 'copy_fill', '5b8cff 4ecdc4 ffd166 ff5a5f')
      ..set(t, 'size', 0.16)
      ..set(t, 'copies', 25);
    final dir = f.substring(0, f.lastIndexOf('/expressions/'));
    if (!_answered(
      m,
      m.later('fx_file', layer: t, word: '$dir/create/repeats/repeater.js'),
    )) {
      return false;
    }
    m
      ..set(t, 'js_Columns', 5)
      ..set(t, 'js_StepX', 0.44)
      ..set(t, 'js_StepY', -0.44);
    if (!_answered(m, m.later('fx_file', layer: t, word: f))) return false;
    m
      ..set(t, 'js_field_radius', 0.85)
      ..set(t, 'js_field_size', 1.6)
      ..set(t, 'js_field_push', 0.32)
      ..key(t, 'js_field_x', t0, -1.25)
      ..key(t, 'js_field_x', t1, 1.25);
    return true;
  }

  static bool _putScaleAssist(Motolii m, String f) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    final t = m.add('shape', 'rect');
    m
      ..say(t, 'fill', 'ff6b8b ffd166')
      ..set(t, 'size', 0.85)
      ..set(t, 'round', 0.2);
    if (!_answered(m, m.later('fx_file', layer: t, word: f))) return false;
    m
      ..key(t, 'js_assist_amount', t0, 0.58)
      ..key(t, 'js_assist_amount', t1, 1.72);
    return true;
  }

  static bool _putRigidBody(Motolii m, String f) {
    final floor = m.add('shape', 'rect');
    m
      ..say(floor, 'fill', '475569')
      ..set(floor, 'size', 0.16)
      ..set(floor, 'wide', 16)
      ..set(floor, 'y', -0.82);
    if (!_answered(m, m.later('fx_file', layer: floor, word: f))) return false;
    m.set(floor, 'js_mass', 0);

    final boxes = m.add('shape', 'rect');
    m
      ..say(boxes, 'fill', 'ff5a5f')
      ..say(boxes, 'copy_fill', 'ff5a5f ffd166 4ecdc4 5b8cff')
      ..set(boxes, 'size', 0.34)
      ..set(boxes, 'round', 0.12)
      ..set(boxes, 'y', 0.55)
      ..set(boxes, 'copies', 4);
    final dir = f.substring(0, f.lastIndexOf('/expressions/'));
    if (!_answered(
      m,
      m.later('fx_file', layer: boxes, word: '$dir/create/repeats/repeater.js'),
    )) {
      return false;
    }
    m
      ..set(boxes, 'js_StepX', 0.48)
      ..set(boxes, 'js_StepY', 0.14)
      ..set(boxes, 'js_Rotate', 14);
    if (!_answered(m, m.later('fx_file', layer: boxes, word: f))) return false;
    m
      ..set(boxes, 'js_bounce', 0.65)
      ..set(boxes, 'js_gravity', 1.6);
    return true;
  }

  static bool _putWind(Motolii m, String f) {
    final dir = f.substring(0, f.lastIndexOf('/expressions/'));
    final rigid = '$dir/expressions/rigid_body.js';
    final floor = m.add('shape', 'rect');
    m
      ..say(floor, 'fill', '475569')
      ..set(floor, 'size', 0.14)
      ..set(floor, 'wide', 16)
      ..set(floor, 'y', -0.85);
    if (!_answered(m, m.later('fx_file', layer: floor, word: rigid))) {
      return false;
    }
    m.set(floor, 'js_mass', 0);

    final boxes = m.add('shape', 'rect');
    m
      ..say(boxes, 'fill', '4ecdc4')
      ..say(boxes, 'copy_fill', '4ecdc4 5b8cff c084fc ffd166')
      ..set(boxes, 'size', 0.3)
      ..set(boxes, 'round', 0.12)
      ..set(boxes, 'x', -0.55)
      ..set(boxes, 'y', -0.3)
      ..set(boxes, 'copies', 4);
    if (!_answered(
      m,
      m.later('fx_file', layer: boxes, word: '$dir/create/repeats/repeater.js'),
    )) {
      return false;
    }
    m
      ..set(boxes, 'js_StepX', 0.34)
      ..set(boxes, 'js_StepY', 0.32);
    if (!_answered(m, m.later('fx_file', layer: boxes, word: rigid))) {
      return false;
    }
    m
      ..set(boxes, 'js_gravity', 0.35)
      ..set(boxes, 'js_bounce', 0.4);
    if (!_answered(m, m.later('fx_file', layer: boxes, word: f))) return false;
    m
      ..set(boxes, 'js_wind', 24)
      ..set(boxes, 'js_lift', 7);
    return true;
  }

  static bool _putAwayFromDark(Motolii m, String f) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    m.say(0, 'background', 'e2e8f0');
    final dark = m.add('shape', 'circle');
    m
      ..say(dark, 'fill', '0b0e14')
      ..set(dark, 'size', 1.05)
      ..key(dark, 'x', t0, -1.1)
      ..key(dark, 'x', t1, 1.1);

    final dots = m.add('shape', 'circle');
    m
      ..say(dots, 'fill', 'ff5a5f')
      ..say(dots, 'copy_fill', 'ff5a5f 5b8cff 0ea5e9')
      ..set(dots, 'size', 0.17)
      ..set(dots, 'copies', 25);
    final dir = f.substring(0, f.lastIndexOf('/expressions/'));
    if (!_answered(
      m,
      m.later('fx_file', layer: dots, word: '$dir/create/repeats/repeater.js'),
    )) {
      return false;
    }
    m
      ..set(dots, 'js_Columns', 5)
      ..set(dots, 'js_StepX', 0.45)
      ..set(dots, 'js_StepY', -0.45);
    if (!_answered(m, m.later('fx_file', layer: dots, word: f))) return false;
    m
      ..set(dots, 'js_video', dark.toDouble())
      ..set(dots, 'js_reach', 0.35)
      ..set(dots, 'js_push', 0.85);
    return true;
  }

  static bool _putRiseToSound(Motolii m, String f, List<String> extras) {
    final tmp = makeTempFolder('motolii_sound_tile');
    extras.add(tmp);
    final wav = '$tmp/pulse.wav';
    // Generate a 2s frequency-sweeping pulsed tone so real FFT bars dance cleanly.
    final made = ffmpeg([
      '-f',
      'lavfi',
      '-i',
      'aevalsrc=0.7*(0.5+0.5*sin(2*PI*2.2*t))*sin(2*PI*(180+700*t)*t):d=2:s=48000',
      wav,
    ]);
    final bars = m.add('shape', 'rect');
    m
      ..say(bars, 'fill', '4ecdc4')
      ..say(bars, 'copy_fill', '5b8cff 4ecdc4 ffd166 ff5a5f')
      ..set(bars, 'size', 0.24)
      ..set(bars, 'wide', 0.7)
      ..set(bars, 'y', -0.45)
      ..set(bars, 'copies', 8);
    final dir = f.substring(0, f.lastIndexOf('/expressions/'));
    if (!_answered(
      m,
      m.later('fx_file', layer: bars, word: '$dir/create/repeats/repeater.js'),
    )) {
      return false;
    }
    m.set(bars, 'js_StepX', 0.32);
    if (!_answered(m, m.later('fx_file', layer: bars, word: f))) return false;
    if (made != null && made.exitCode == 0 && existsFile(wav)) {
      final audio = m.add('video', wav);
      m
        ..set(bars, 'js_sound', audio.toDouble())
        ..set(bars, 'js_start', 100)
        ..set(bars, 'js_end', 1800)
        ..set(bars, 'js_height', 520);
    }
    return true;
  }

  static bool _putCss(Motolii m, String f, String stem) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    final isGroupCss =
        stem.contains('flex') ||
        stem.contains('grid') ||
        stem.contains('bento');
    if (isGroupCss) {
      final grp = m.add('shape', 'null');
      final cards = <int>[];
      for (final hex in const ['ff5a5f', '4ecdc4', 'ffd166', '7c83fd']) {
        final card = m.add('shape', 'rect');
        m
          ..set(card, 'parent', grp.toDouble())
          ..say(card, 'fill', hex)
          ..set(card, 'size', 0.46)
          ..set(card, 'round', 0.14);
        cards.add(card);
      }
      // Animate one item's scale so live Flexbox/Grid reflow is clearly visible.
      m
        ..key(cards.first, 'scale_x', t0, 0.7)
        ..key(cards.first, 'scale_x', t1, 1.85);
      return _answered(m, m.later('fx_file', layer: grp, word: f));
    }
    final t = m.add('text', defaultTextFont);
    m
      ..say(t, 'text', 'HOP!')
      ..say(t, 'fill', 'f3f5f8')
      ..say(t, 'copy_fill', 'ff5a5f ffd166 4ecdc4 5b8cff')
      ..say(t, 'split', 'letters')
      ..set(t, 'size', 0.72)
      ..set(t, 'align', 0.5);
    return _answered(m, m.later('fx_file', layer: t, word: f));
  }

  static bool _putRelation(Motolii m, String f, String stem) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    final members = <int>[];
    int? leader;

    List<int> addRow(
      int count, {
      String shape = 'circle',
      double size = 0.28,
      double gap = 0.42,
      double y = 0,
    }) {
      final out = <int>[];
      for (var i = 0; i < count; i++) {
        final id = m.add('shape', shape);
        m
          ..say(id, 'fill', _palette[i % _palette.length])
          ..set(id, 'size', size)
          ..set(id, 'x', (i - (count - 1) / 2) * gap)
          ..set(id, 'y', y);
        if (shape == 'polygon') m.set(id, 'points', 3);
        if (shape == 'rect') m.set(id, 'round', 0.16);
        out.add(id);
      }
      return out;
    }

    switch (stem) {
      case 'around.js':
        members.addAll(addRow(6, size: 0.24, gap: 0.34));
      case 'row.js':
        members.addAll(addRow(5, shape: 'rect', size: 0.26, gap: 0.34));
      case 'group.js':
        members.addAll(addRow(5, shape: 'rect', size: 0.28, gap: 0.38));
      case 'follow.js':
        leader = m.add('shape', 'circle');
        m
          ..say(leader, 'fill', 'ff5a36')
          ..set(leader, 'size', 0.34)
          ..key(leader, 'x', 0.0, -0.85)
          ..key(leader, 'x', 1.4, 0.85)
          ..key(leader, 'y', 0.0, 0.55)
          ..key(leader, 'y', 0.7, -0.55)
          ..key(leader, 'y', 1.4, 0.55);
        for (var i = 0; i < 4; i++) {
          final id = m.add('shape', 'circle');
          m
            ..say(id, 'fill', _palette[(i + 1) % _palette.length])
            ..set(id, 'size', 0.24);
          members.add(id);
        }
      case 'push.js':
        leader = m.add('shape', 'circle');
        m
          ..say(leader, 'fill', 'ff5a36')
          ..set(leader, 'size', 0.36)
          ..key(leader, 'x', 0.0, -0.95)
          ..key(leader, 'x', 1.4, 0.95)
          ..key(leader, 'y', 0.0, -0.45)
          ..key(leader, 'y', 1.4, 0.45);
        const pts = [
          (-0.4, 0.28),
          (0.0, 0.34),
          (0.4, 0.24),
          (-0.36, -0.26),
          (0.05, -0.3),
          (0.42, -0.22),
        ];
        for (final (i, (px, py)) in pts.indexed) {
          final id = m.add('shape', 'circle');
          m
            ..say(id, 'fill', _palette[(i + 1) % _palette.length])
            ..set(id, 'size', 0.24)
            ..set(id, 'x', px)
            ..set(id, 'y', py);
          members.add(id);
        }
      case 'orient.js':
        for (var i = 0; i < 3; i++) {
          final id = m.add('shape', 'polygon');
          final oy = (i - 1) * 0.52;
          m
            ..say(id, 'fill', _palette[i % _palette.length])
            ..set(id, 'points', 3)
            ..set(id, 'size', 0.34)
            ..key(id, 'x', 0.0, -0.85)
            ..key(id, 'x', 0.7, 0.0)
            ..key(id, 'x', 1.4, 0.85)
            ..key(id, 'y', 0.0, oy - 0.32)
            ..key(id, 'y', 0.7, oy + 0.38)
            ..key(id, 'y', 1.4, oy - 0.32);
          members.add(id);
        }
      case 'look.js':
        final lead = m.add('shape', 'circle');
        m
          ..say(lead, 'fill', 'ff5a36')
          ..set(lead, 'size', 0.34)
          ..key(lead, 'x', 0.0, -0.65)
          ..key(lead, 'x', 0.7, 0.65)
          ..key(lead, 'x', 1.4, -0.35)
          ..key(lead, 'y', 0.0, 0.55)
          ..key(lead, 'y', 0.7, -0.55)
          ..key(lead, 'y', 1.4, 0.45);
        members.add(lead);
        for (final (i, (px, py)) in const [
          (-0.72, -0.62),
          (0.72, -0.62),
          (-0.72, 0.62),
          (0.72, 0.62),
        ].indexed) {
          final id = m.add('shape', 'polygon');
          m
            ..say(id, 'fill', _palette[(i + 1) % _palette.length])
            ..set(id, 'points', 3)
            ..set(id, 'size', 0.32)
            ..set(id, 'x', px)
            ..set(id, 'y', py);
          members.add(id);
        }
      case 'gravity.js':
        members.addAll(addRow(5, size: 0.28, gap: 0.38, y: 0.65));
      case 'collide.js':
        for (var i = 0; i < 6; i++) {
          final id = m.add('shape', 'circle');
          final sx = (i.isEven ? -0.8 : 0.8) * (0.7 + (i % 3) * 0.15);
          final sy = (i < 3 ? 0.55 : -0.55);
          m
            ..say(id, 'fill', _palette[i % _palette.length])
            ..set(id, 'size', 0.36)
            ..key(id, 'x', t0, sx)
            ..key(id, 'x', t1, 0.0)
            ..key(id, 'y', t0, sy)
            ..key(id, 'y', t1, 0.0);
          members.add(id);
        }
      case 'flock.js':
        for (var i = 0; i < 8; i++) {
          final id = m.add('shape', 'polygon');
          m
            ..say(id, 'fill', _palette[i % _palette.length])
            ..set(id, 'points', 3)
            ..set(id, 'size', 0.24)
            ..set(id, 'x', ((i % 4) - 1.5) * 0.45)
            ..set(id, 'y', (i < 4 ? 0.35 : -0.35));
          members.add(id);
        }
      case 'shove.js':
        members.addAll(addRow(6, shape: 'rect', size: 0.34, gap: 0.32));
      case 'spring.js':
        for (var i = 0; i < 3; i++) {
          final id = m.add('shape', 'circle');
          final sy = (i - 1) * 0.52;
          m
            ..say(id, 'fill', _palette[i % _palette.length])
            ..set(id, 'size', 0.34)
            ..set(id, 'y', sy)
            ..key(id, 'x', 0.0, -0.75)
            ..key(id, 'x', 0.25 + i * 0.08, 0.65);
          members.add(id);
        }
      case 'swell.js':
        members.addAll(addRow(5, size: 0.28, gap: 0.38));
      case 'turns.js':
        members.addAll(addRow(5, shape: 'rect', size: 0.28, gap: 0.4));
      case 'wave.js':
        members.addAll(addRow(6, size: 0.26, gap: 0.34));
      case 'letter.js':
        final txt = m.add('text', defaultTextFont);
        final dir = f.substring(0, f.lastIndexOf('/relations/'));
        m
          ..say(txt, 'text', 'WAVE')
          ..say(txt, 'fill', '475569')
          ..say(txt, 'split', 'letters')
          ..set(txt, 'size', 0.66)
          ..set(txt, 'align', 0.5);
        _answered(
          m,
          m.later(
            'fx_file',
            layer: txt,
            word: '$dir/expressions/hop_valhead.css',
          ),
        );
        leader = txt;
        members.addAll(addRow(4, size: 0.24, gap: 0.3));
      case 'stay.js':
        members.addAll(addRow(5, size: 0.26, gap: 0.38));
      default:
        members.addAll(addRow(5, size: 0.26, gap: 0.38));
    }

    final rel = m.add('behaviour', 'relate');
    m
      ..say(rel, 'script', f)
      ..set(rel, 'strength', 1.0);
    final okRel = _answered(
      m,
      m.later('relate', layer: rel, word: members.join(' ')),
    );
    if (!okRel) return false;
    if (leader != null) {
      _answered(m, m.later('lead', layer: rel, number: leader.toDouble()));
      m.set(rel, 'js_leader', leader.toDouble());
    }

    switch (stem) {
      case 'around.js':
        m
          ..set(rel, 'js_radius', 0.72)
          ..key(rel, 'js_offset', t0, 0.0)
          ..key(rel, 'js_offset', t1, 0.5)
          ..key(rel, 'js_tilt', t0, 0)
          ..key(rel, 'js_tilt', t1, 50);
      case 'row.js':
        m
          ..key(rel, 'js_gap', t0, 0.16)
          ..key(rel, 'js_gap', t1, 0.48)
          ..key(rel, 'js_rotate', t0, -25)
          ..key(rel, 'js_rotate', t1, 25);
      case 'group.js':
        m
          ..set(rel, 'js_y', 0.75)
          ..set(rel, 'js_spread', 0.25)
          ..set(rel, 'js_rotate', 35)
          ..set(rel, 'js_lag', 0.12)
          ..key(rel, 'strength', t0, 1.0)
          ..key(rel, 'strength', t1, 0.0);
      case 'follow.js':
        m.set(rel, 'js_lag', 0.14);
      case 'push.js':
        m.set(rel, 'js_radius', 0.78);
      case 'gravity.js':
        m
          ..set(rel, 'js_floor', -0.82)
          ..set(rel, 'js_bounce', 0.72)
          ..set(rel, 'js_gravity', 12.0);
      case 'collide.js':
        m.set(rel, 'js_room', 1.25);
      case 'flock.js':
        m
          ..set(rel, 'js_face', 1)
          ..set(rel, 'js_speed', 2.4);
      case 'shove.js':
        m
          ..set(rel, 'js_amount', 1.8)
          ..set(rel, 'js_speed', 0.9);
      case 'spring.js':
        m
          ..set(rel, 'js_mass', 0.45)
          ..set(rel, 'js_damping', 2.2);
      case 'swell.js':
        m
          ..set(rel, 'js_reach', 0.75)
          ..set(rel, 'js_grow', 2.2)
          ..key(rel, 'js_focus', t0, -1.15)
          ..key(rel, 'js_focus', t1, 1.15);
      case 'turns.js':
        m
          ..set(rel, 'js_lag', 0.16)
          ..set(rel, 'js_rise', 0.65);
      case 'wave.js':
        m
          ..set(rel, 'js_height', 0.48)
          ..set(rel, 'js_speed', 1.2);
      case 'stay.js':
        final falloff = m.add('shape', 'circle');
        m
          ..say(falloff, 'fill', 'none')
          ..say(falloff, 'stroke', '4ecdc4')
          ..set(falloff, 'stroke_width', 4)
          ..set(falloff, 'size', 0.75)
          ..key(falloff, 'x', t0, -1.15)
          ..key(falloff, 'x', t1, 1.15);
        m
          ..set(rel, 'falloff', falloff.toDouble())
          ..set(rel, 'js_grow', 1.9)
          ..set(rel, 'js_lift', 0.35);
    }
    return true;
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

  static bool _answered(Motolii m, int ticket) => _answer(m, ticket) == 1;

  /// Waits for the engine's answer to request [ticket].
  static int _answer(Motolii m, int ticket) {
    var a = -1;
    for (var n = 0; n < 2000 && (a = m.answer(ticket)) == -1; n++) {
      pauseFor(const Duration(milliseconds: 5));
    }
    return a;
  }
}
