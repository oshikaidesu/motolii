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
  static const _version = 'create_v2';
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
    final m = Motolii.open(
      '$folder/studio.motolii',
      wide: 512,
      high: 512,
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

  static bool _captureAnimated(Motolii m, String home) {
    final base = home.substring(0, home.length - 4);
    final pics = <String>[
      for (final (k, at) in tileMoments.indexed)
        if (m.at(at) && m.still('${base}_$k.png')) '${base}_$k.png',
    ];
    if (pics.length < tileMoments.length) {
      for (final p in pics) {
        deleteFile(p);
      }
      return false;
    }
    if (hostIsMacOS) runTool('sips', ['-Z', '192', ...pics]);
    copyFile(pics[tileStill], home);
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
          ..set(s, 'roughness', name == 'Cube' ? 0.35 : 0.2)
          ..set(s, 'metallic', name == 'Ring' ? 0.75 : 0.1)
          ..set(s, 'scale_x', 1.35)
          ..set(s, 'scale_y', 1.35)
          ..set(s, 'scale_z', 1.35)
          ..set(s, 'rotate_x', name == 'Ring' ? 28 : -22)
          ..key(s, 'rotate_y', t0, -18)
          ..key(s, 'rotate_y', t1, 58);
        final key = m.add('light', 'sun');
        m
          ..set(key, 'rotate_x', -35)
          ..key(key, 'rotate_y', t0, 20)
          ..key(key, 'rotate_y', t1, 65)
          ..set(key, 'intensity', 2.2);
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
          ..set(floor, 'rotate_x', 16)
          ..set(floor, 'rotate_y', 22);
        final orb = m.add('solid', 'ball');
        m
          ..say(orb, 'shading', 'lit')
          ..say(orb, 'fill', 'ff6b4a')
          ..set(orb, 'roughness', 0.25)
          ..set(orb, 'scale_x', 0.78)
          ..set(orb, 'scale_y', 0.78)
          ..set(orb, 'scale_z', 0.78)
          ..key(orb, 'y', t0, 0.04)
          ..key(orb, 'y', t1, 0.44);
        final sun = m.add('light', 'sun');
        m
          ..set(sun, 'rotate_x', -48)
          ..set(sun, 'rotate_y', 35)
          ..set(sun, 'intensity', 2.6);
        return _captureAnimated(m, home);

      case 'Sun':
      case 'Point':
      case 'Spot':
        m
          ..say(0, 'background', '0b0d13')
          ..set(0, 'environment', 0.12);
        final ball = m.add('solid', 'ball');
        m
          ..say(ball, 'shading', 'lit')
          ..say(ball, 'fill', 'dde3ec')
          ..set(ball, 'roughness', 0.55)
          ..set(ball, 'scale_x', 1.25)
          ..set(ball, 'scale_y', 1.25)
          ..set(ball, 'scale_z', 1.25);
        final light = m.add('light', name.toLowerCase());
        if (name == 'Sun') {
          m
            ..say(light, 'fill', 'fff0d4')
            ..set(light, 'rotate_x', -28)
            ..key(light, 'rotate_y', t0, -35)
            ..key(light, 'rotate_y', t1, 65)
            ..set(light, 'intensity', 3.2);
        } else if (name == 'Point') {
          m
            ..say(light, 'fill', 'ffae42')
            ..key(light, 'x', t0, -1.1)
            ..key(light, 'x', t1, 1.1)
            ..set(light, 'y', 0.75)
            ..set(light, 'z', 1.2)
            ..set(light, 'intensity', 5.5);
        } else {
          m
            ..say(light, 'fill', '72c8ff')
            ..key(light, 'x', t0, -1.0)
            ..key(light, 'x', t1, 0.7)
            ..set(light, 'y', 1.1)
            ..set(light, 'z', 1.5)
            ..set(light, 'rotate_x', -36)
            ..key(light, 'rotate_y', t0, -35)
            ..key(light, 'rotate_y', t1, 25)
            ..set(light, 'intensity', 7.0);
        }
        return _captureAnimated(m, home);

      case 'Environment':
        m
          ..say(0, 'behind', 'hdr')
          ..set(0, 'environment', 1.35)
          ..key(0, 'environment_rotate', t0, 0)
          ..key(0, 'environment_rotate', t1, 90);
        final chrome = m.add('solid', 'ball');
        m
          ..say(chrome, 'shading', 'lit')
          ..say(chrome, 'fill', 'f5f7fa')
          ..set(chrome, 'metallic', 0.96)
          ..set(chrome, 'roughness', 0.08)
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
          ..set(r, 'stroke_width', 3)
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
          ..set(c, 'stroke_width', 3)
          ..set(c, 'size', 1.55);
        return _captureStill(m, 0, home);

      case 'Line':
        _addStudioBackdrop(m, '1d212b 12151c');
        final l = m.add('shape', 'line');
        m
          ..say(l, 'fill', 'none')
          ..say(l, 'stroke', '5eead4')
          ..set(l, 'stroke_width', 10)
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
    if (m.create(name) == 0) return false;
    final layers = m.layers;
    if (layers.isEmpty) return false;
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
    return animated ? _captureAnimated(m, home) : _captureStill(m, 0.5, home);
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
