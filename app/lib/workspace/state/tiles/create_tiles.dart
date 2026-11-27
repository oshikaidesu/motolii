// Disk-cached engine-rendered thumbnails for the Create shelf (3D solids,
// lights, built-in shapes/text, Create recipes, and My Elements).
// Reuses TileQueue + ~/Library/Caches/Motolii/tiles/ so 2nd launch is instant.
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/host_platform.dart' show hostIsMacOS;
import 'package:motolii/storage/script_files.dart' show writtenAt;
import 'package:motolii/storage/shelf_disk.dart';
import 'package:motolii/workspace/state/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/tiles/tile_media.dart';
import 'package:motolii/workspace/state/tiles/tile_queue.dart';
import 'package:motolii/workspace/state/workspace_controller.dart'
    show defaultTextFont;

typedef _CreateJob = ({String kind, String name, String file, String home});

/// Disk-cached engine thumbnails for Create shelf tiles (3D, Light, Shapes,
/// Text, Recipes, and Elements).
abstract final class CreateTiles {
  static const _version = 'create_v3';
  static final _tiles = TileQueue<_CreateJob>(
    _drawBatch,
    moving: true,
    batch: 8,
  );

  /// Notifies listeners after each rendered batch so tiles refresh.
  static final drawn = _tiles.drawn;

  /// Built-in Create tiles rendered via the engine instead of flat placeholder glyphs.
  static const builtInNames = {
    'Ring',
    'Gem',
    'Cube',
    'Floor',
    'Ball',
    'Sun',
    'Point',
    'Spot',
    'Environment',
    'Rectangle',
    'Ellipse',
    'Line',
    'Text',
  };

  static bool hasBuiltIn(String name) => builtInNames.contains(name);

  static String homeBuiltIn(String name) =>
      tileHome('create', '$_version|builtin|$name');

  static String homeRecipe(String name, {String? file}) {
    final stamp = (file != null && existsFile(file))
        ? writtenAt(file).microsecondsSinceEpoch
        : 0;
    return tileHome('create', '$_version|recipe|$name|$stamp');
  }

  static String homeElement(String name, String file) {
    final stamp = existsFile(file) ? writtenAt(file).microsecondsSinceEpoch : 0;
    return tileHome('create', '$_version|element|$name|$file|$stamp');
  }

  static String ofBuiltIn(String name) {
    final h = homeBuiltIn(name);
    return _tiles.of(h, (kind: 'builtin', name: name, file: '', home: h));
  }

  static String ofRecipe(String name, {String? file}) {
    final h = homeRecipe(name, file: file);
    return _tiles.of(h, (
      kind: 'recipe',
      name: name,
      file: file ?? '',
      home: h,
    ));
  }

  static String ofElement(String name, String file) {
    final h = homeElement(name, file);
    return _tiles.of(h, (kind: 'element', name: name, file: file, home: h));
  }

  static List<String> _drawBatch(String dir, List<_CreateJob> jobs) {
    final folder = makeTempFolder('motolii_create_tiles');
    final made = <String>[];
    // 1080 square matches CopiesTiles so pixel-calibrated Cavalry distributions
    // (±300 px) stay framed instead of clipping at the edges of a 512 canvas.
    final m = Motolii.open(
      '$folder/studio.motolii',
      wide: 1080,
      high: 1080,
      dir: dir,
    );
    if (m == null) {
      try {
        removeFolder(folder);
      } catch (_) {}
      return made;
    }
    try {
      for (final job in jobs) {
        try {
          makeFolderOf(job.home);
          _resetStage(m);
          final ok = switch (job.kind) {
            'builtin' => _drawBuiltIn(m, job.name, job.home),
            'recipe' => _drawRecipe(m, job.name, job.home),
            'element' => _drawElement(m, job.file, job.home),
            _ => false,
          };
          if (ok) {
            made.add(job.home);
          } else {
            writeText('${job.home}.none', '');
          }
        } catch (_) {
          try {
            writeText('${job.home}.none', '');
          } catch (_) {}
        } finally {
          for (final id in m.layers.toList()) {
            m.remove(id);
          }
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

  static void _resetStage(Motolii m) {
    for (final id in m.layers.toList()) {
      m.remove(id);
    }
    m
      ..say(0, 'behind', 'colour')
      ..say(0, 'background', '181c24')
      ..set(0, 'environment', 1.0)
      ..at(0);
  }

  static void _addStudioBackdrop(Motolii m, String colors) {
    final bg = m.add('shape', 'rect');
    m
      ..say(bg, 'fill', colors)
      ..set(bg, 'gradient_angle', 135)
      ..set(bg, 'scale_x', 5)
      ..set(bg, 'scale_y', 5)
      ..set(bg, 'z', -2.5);
  }

  static bool _captureStill(Motolii m, double at, String home) {
    final raw = '${home.substring(0, home.length - 4)}_still.png';
    if (!m.at(at) || !m.still(raw)) return false;
    if (hostIsMacOS) runTool('sips', ['-Z', '192', raw]);
    moveFile(raw, home);
    return true;
  }

  static bool _captureAnimated(
    Motolii m,
    String home, {
    List<double>? moments,
    int stillIndex = tileStill,
  }) {
    final times = moments ?? tileMoments;
    final base = home.substring(0, home.length - 4);
    final pics = <String>[
      for (final (k, at) in times.indexed)
        if (m.at(at) && m.still('${base}_$k.png')) '${base}_$k.png',
    ];
    if (pics.length < times.length) {
      for (final p in pics) {
        deleteFile(p);
      }
      return false;
    }
    if (hostIsMacOS) runTool('sips', ['-Z', '192', ...pics]);
    copyFile(pics[stillIndex.clamp(0, pics.length - 1)], home);
    ffmpeg([
      '-i',
      '${base}_%d.png',
      '-q:v',
      '6',
      '-start_number',
      '0',
      '${base}_%d.jpg',
    ]);
    for (final p in pics) {
      deleteFile(p);
    }
    return true;
  }

  static bool _drawBuiltIn(Motolii m, String name, String home) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    switch (name) {
      case 'Ring':
      case 'Gem':
      case 'Cube':
      case 'Ball':
        _addStudioBackdrop(m, '222836 11141c');
        final shape = name.toLowerCase();
        final s = m.add('solid', shape);
        m
          ..say(s, 'shading', name == 'Gem' ? 'glass' : 'lit')
          ..say(s, 'fill', switch (name) {
            'Ring' => 'e8705a',
            'Gem' => '6cd4f0',
            'Cube' => 'e6dfd1',
            _ => 'f0a64b',
          })
          ..set(s, 'roughness', name == 'Cube' ? 0.32 : 0.18)
          ..set(s, 'metallic', name == 'Ring' ? 0.78 : 0.15)
          ..set(s, 'scale_x', 1.38)
          ..set(s, 'scale_y', 1.38)
          ..set(s, 'scale_z', 1.38)
          ..set(s, 'rotate_x', name == 'Ring' ? 32 : -22)
          ..key(s, 'rotate_y', t0, -35)
          ..key(s, 'rotate_y', t1, 95);
        final key = m.add('light', 'sun');
        m
          ..set(key, 'rotate_x', -38)
          ..key(key, 'rotate_y', t0, 10)
          ..key(key, 'rotate_y', t1, 100)
          ..set(key, 'intensity', 2.4);
        return _captureAnimated(m, home);

      case 'Floor':
        _addStudioBackdrop(m, '1f2532 10131a');
        final floor = m.add('solid', 'cube');
        m
          ..say(floor, 'shading', 'lit')
          ..say(floor, 'fill', 'c7cedb')
          ..set(floor, 'roughness', 0.65)
          ..set(floor, 'scale_x', 3.4)
          ..set(floor, 'scale_y', 0.08)
          ..set(floor, 'scale_z', 3.4)
          ..set(floor, 'y', -0.45)
          ..set(floor, 'rotate_x', 18)
          ..set(floor, 'rotate_y', 22);
        final orb = m.add('solid', 'ball');
        m
          ..say(orb, 'shading', 'lit')
          ..say(orb, 'fill', 'ff6b4a')
          ..set(orb, 'roughness', 0.22)
          ..set(orb, 'scale_x', 0.78)
          ..set(orb, 'scale_y', 0.78)
          ..set(orb, 'scale_z', 0.78)
          ..key(orb, 'y', t0, 0.56)
          ..key(orb, 'y', (t0 + t1) * 0.5, 0.02)
          ..key(orb, 'y', t1, 0.44);
        final sun = m.add('light', 'sun');
        m
          ..set(sun, 'rotate_x', -52)
          ..set(sun, 'rotate_y', 35)
          ..set(sun, 'intensity', 2.8);
        return _captureAnimated(m, home);

      case 'Sun':
      case 'Point':
      case 'Spot':
        m
          ..say(0, 'background', '0b0d13')
          ..set(0, 'environment', 0.1);
        final ball = m.add('solid', 'ball');
        m
          ..say(ball, 'shading', 'lit')
          ..say(ball, 'fill', 'dde3ec')
          ..set(ball, 'roughness', 0.5)
          ..set(ball, 'scale_x', 1.3)
          ..set(ball, 'scale_y', 1.3)
          ..set(ball, 'scale_z', 1.3);
        final light = m.add('light', name.toLowerCase());
        if (name == 'Sun') {
          m
            ..say(light, 'fill', 'fff0d4')
            ..set(light, 'rotate_x', -24)
            ..key(light, 'rotate_y', t0, -60)
            ..key(light, 'rotate_y', t1, 85)
            ..set(light, 'intensity', 3.4);
        } else if (name == 'Point') {
          m
            ..say(light, 'fill', 'ff9f38')
            ..key(light, 'x', t0, -1.35)
            ..key(light, 'x', t1, 1.35)
            ..key(light, 'y', t0, 0.85)
            ..key(light, 'y', t1, -0.35)
            ..set(light, 'z', 1.25)
            ..set(light, 'intensity', 6.0);
        } else {
          m
            ..say(light, 'fill', '5cc8ff')
            ..set(light, 'cone', 24)
            ..key(light, 'x', t0, -1.1)
            ..key(light, 'x', t1, 1.0)
            ..set(light, 'y', 0.9)
            ..set(light, 'z', 1.65)
            ..set(light, 'rotate_x', -28)
            ..key(light, 'rotate_y', t0, -40)
            ..key(light, 'rotate_y', t1, 35)
            ..set(light, 'intensity', 9.0);
        }
        return _captureAnimated(m, home);

      case 'Environment':
        m
          ..say(0, 'behind', 'hdr')
          ..set(0, 'environment', 1.35)
          ..key(0, 'environment_rotate', t0, 0)
          ..key(0, 'environment_rotate', t1, 140);
        final chrome = m.add('solid', 'ball');
        m
          ..say(chrome, 'shading', 'lit')
          ..say(chrome, 'fill', 'f5f7fa')
          ..set(chrome, 'metallic', 0.96)
          ..set(chrome, 'roughness', 0.06)
          ..set(chrome, 'scale_x', 1.4)
          ..set(chrome, 'scale_y', 1.4)
          ..set(chrome, 'scale_z', 1.4);
        return _captureAnimated(m, home);

      case 'Rectangle':
        _addStudioBackdrop(m, '1d212b 12151c');
        final r = m.add('shape', 'rect');
        m
          ..say(r, 'fill', '5b8cff 8b6dff')
          ..say(r, 'stroke', 'ffffff')
          ..set(r, 'stroke_width', 4)
          ..set(r, 'size', 1.35)
          ..set(r, 'wide', 1.25)
          ..set(r, 'round', 0.14);
        return _captureStill(m, 0, home);

      case 'Ellipse':
        _addStudioBackdrop(m, '1d212b 12151c');
        final c = m.add('shape', 'circle');
        m
          ..say(c, 'fill', 'ff6b8b ff9f43')
          ..say(c, 'stroke', 'ffffff')
          ..set(c, 'stroke_width', 4)
          ..set(c, 'size', 1.55);
        return _captureStill(m, 0, home);

      case 'Line':
        _addStudioBackdrop(m, '1d212b 12151c');
        final l = m.add('shape', 'line');
        m
          ..say(l, 'fill', 'none')
          ..say(l, 'stroke', '5eead4')
          ..set(l, 'stroke_width', 14)
          ..say(l, 'cap', 'round')
          ..say(l, 'heads', 'end')
          ..set(l, 'size', 1.8)
          ..set(l, 'rotate', 32);
        return _captureStill(m, 0, home);

      case 'Text':
        _addStudioBackdrop(m, '1d212b 12151c');
        final t = m.add('text', defaultTextFont);
        m
          ..say(t, 'text', 'Aa')
          ..say(t, 'fill', 'f3f5f8')
          ..set(t, 'size', 1.45)
          ..set(t, 'align', 0.5);
        return _captureStill(m, 0, home);

      default:
        return false;
    }
  }

  static bool _drawRecipe(Motolii m, String name, String home) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    // Over-footage recipes need a vivid moving subject behind them so the effect reads clearly.
    if (name == 'White Flash') {
      _addStudioBackdrop(m, '2b3a67 ff5a7e');
      final badge = m.add('shape', 'circle');
      m
        ..say(badge, 'fill', 'ffd166')
        ..set(badge, 'size', 0.9);
      if (m.create(name) == 0) return false;
      final times = [for (var k = 0; k < 16; k++) k * 0.04];
      return _captureAnimated(m, home, moments: times, stillIndex: 4);
    }
    if (name == 'Blob Track') {
      _addStudioBackdrop(m, '151a24 0e1118');
      for (final (i, col) in const ['ff5a36', '4ecdc4', 'ffd166'].indexed) {
        final dot = m.add('shape', 'circle');
        final sx = -0.8 + i * 0.8;
        final sy = i.isEven ? -0.45 : 0.45;
        m
          ..say(dot, 'fill', col)
          ..set(dot, 'size', 0.34)
          ..key(dot, 'x', 0.0, sx)
          ..key(dot, 'x', 1.5, -sx * 0.8)
          ..key(dot, 'y', 0.0, sy)
          ..key(dot, 'y', 1.5, -sy);
      }
      if (m.create(name) == 0) return false;
      return _captureAnimated(m, home);
    }

    if (m.create(name) == 0) return false;
    final layers = m.layers;
    if (layers.isEmpty) return false;

    var isCavalry3d = false;
    for (final id in layers) {
      final script = m.word(id, 'script');
      if (script.contains('/cavalry/')) {
        // Thicken tiny 0.012-0.03 point-cloud dots so they survive 192px downscaling cleanly.
        final sz = m.value(id, 'size', 0) ?? 0.03;
        if (sz < 0.06) m.set(id, 'size', 0.065);
        if (name == 'Platonic Solids') {
          m
            ..set(id, 'js_n2', 2)
            ..set(id, 'size', 0.075);
        }
        final hasKeys = m.layerKeyTimes(id).length > 1;
        if (hasKeys) {
          isCavalry3d = true;
        } else {
          _animateStaticCavalry(m, id, name, t0, t1);
        }
      }
    }

    // Fast path: static single-shape recipes (e.g. am_* icons) need 1 still frame
    // instead of 16, keeping first-launch baking under ~1s.
    final animated = layers.any((id) {
      if (m.word(id, 'script').isNotEmpty) return true;
      if (m.word(id, 'fx').isNotEmpty) return true;
      if (m.word(id, 'kind') == 'behaviour') return true;
      if ((m.value(id, 'copies', 0) ?? 1) > 1) return true;
      if (m.layerKeyTimes(id).length > 1) return true;
      return false;
    });
    if (!animated) return _captureStill(m, 0.5, home);
    // 3D Cavalry distributions spin 360° over 8s; sample 0..2.6s so a ~120° turn reads clearly.
    if (isCavalry3d) {
      final times = [for (var k = 0; k < 16; k++) 0.1 + k * (2.5 / 15)];
      return _captureAnimated(m, home, moments: times, stillIndex: 6);
    }
    return _captureAnimated(m, home);
  }

  /// Adds subtle thumbnail-only parameter motion to 2D Cavalry distributions that
  /// have no default keyframes so each tile visibly demonstrates what it shapes.
  static void _animateStaticCavalry(
    Motolii m,
    int id,
    String name,
    double t0,
    double t1,
  ) {
    switch (name) {
      case 'Superellipse':
        m
          ..key(id, 'js_n2', t0, 0.7)
          ..key(id, 'js_n2', t1, 5.5);
      case 'Superformula':
        m
          ..key(id, 'js_n1', t0, 3)
          ..key(id, 'js_n1', t1, 8);
      case 'Rose curve':
        m
          ..key(id, 'js_n1', t0, 3)
          ..key(id, 'js_n1', t1, 7);
      case 'Wave Interference':
        m
          ..key(id, 'js_n2', t0, -170)
          ..key(id, 'js_n2', t1, -40)
          ..key(id, 'js_n4', t0, 170)
          ..key(id, 'js_n4', t1, 40);
      case 'Epitrochoid':
      case 'Hypotrochoid':
        m
          ..key(id, 'js_n2', t0, 45)
          ..key(id, 'js_n2', t1, 135)
          ..key(id, 'rotate', t0, 0)
          ..key(id, 'rotate', t1, 40);
      case 'Archimedean Spiral':
        m
          ..key(id, 'js_n2', t0, 4)
          ..key(id, 'js_n2', t1, 9)
          ..key(id, 'rotate', t0, 0)
          ..key(id, 'rotate', t1, 90);
      case 'Concentric Rings':
        m
          ..key(id, 'js_n3', t0, 0.0)
          ..key(id, 'js_n3', t1, 0.85)
          ..key(id, 'rotate', t0, 0)
          ..key(id, 'rotate', t1, 35);
      case 'Galaxy Spiral':
        m
          ..key(id, 'rotate', t0, 0)
          ..key(id, 'rotate', t1, 90);
      case 'Honeycomb':
        m
          ..key(id, 'js_n0', t0, 36)
          ..key(id, 'js_n0', t1, 64)
          ..key(id, 'rotate', t0, -12)
          ..key(id, 'rotate', t1, 12);
      case 'Heart Curve':
        m
          ..key(id, 'scale_x', t0, 0.82)
          ..key(id, 'scale_x', (t0 + t1) * 0.5, 1.12)
          ..key(id, 'scale_x', t1, 0.86)
          ..key(id, 'scale_y', t0, 0.82)
          ..key(id, 'scale_y', (t0 + t1) * 0.5, 1.12)
          ..key(id, 'scale_y', t1, 0.86);
      default:
        m
          ..key(id, 'rotate', t0, -18)
          ..key(id, 'rotate', t1, 22)
          ..key(id, 'scale_x', t0, 0.88)
          ..key(id, 'scale_x', t1, 1.08)
          ..key(id, 'scale_y', t0, 0.88)
          ..key(id, 'scale_y', t1, 1.08);
    }
  }

  static bool _drawElement(Motolii m, String file, String home) {
    if (!existsFile(file)) return false;
    final ticket = m.later('element', word: file, number: 0.0);
    var said = -1;
    for (var n = 0; said < 0 && n < 2000; n++) {
      pauseFor(const Duration(milliseconds: 5));
      said = m.answer(ticket);
    }
    if (said <= 0) return false;
    return _captureStill(m, 0.5, home);
  }
}
