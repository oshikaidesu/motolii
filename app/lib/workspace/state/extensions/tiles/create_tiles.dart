// Disk-cached engine-rendered thumbnails for the Create shelf (3D solids,
// lights, built-in shapes/text, Create recipes, and My Elements).
// Reuses TileQueue + tellingKnob so any newly added static recipe automatically
// animates its most representative parameter without per-file hardcoding.
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/io/disk.dart' show existsFile, modifiedOf;

import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_knob.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_media.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_queue.dart';
import 'package:motolii/workspace/state/workspace_controller.dart'
    show WorkspaceController, defaultTextFont;

/// Attaches a custom `.mat` shader or procedural `solids/*.js` [file] to [layer]
/// (`-1` targets the layer just created in an active undo group).
int addEffectFile(WorkspaceController ws, int layer, String file) =>
    ws.inside?.later('fx_file', layer: layer, word: file) ?? 0;

typedef _CreateJob = ({String kind, String name, String file, String home});

/// Disk-cached engine thumbnails for Create shelf tiles (3D, Light, Shapes,
/// Text, Recipes, and Elements).
abstract final class CreateTiles {
  static const _version = 'create_v6';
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
    'Polygon',
    'Star',
    'Donut',
    'Arc',
    'Arrow',
    'Squircle',
    'Cog',
    'Spiral',
    'Chamfer',
    'Wave',
    'Text',
  };

  static const _solidStyles =
      <
        String,
        ({String fill, String shading, double rough, double metal, double rx})
      >{
        'Ring': (
          fill: 'e8705a',
          shading: 'lit',
          rough: 0.18,
          metal: 0.78,
          rx: 32,
        ),
        'Gem': (
          fill: '6cd4f0',
          shading: 'glass',
          rough: 0.18,
          metal: 0.15,
          rx: -22,
        ),
        'Cube': (
          fill: 'e6dfd1',
          shading: 'lit',
          rough: 0.32,
          metal: 0.15,
          rx: -22,
        ),
        'Ball': (
          fill: 'f0a64b',
          shading: 'lit',
          rough: 0.18,
          metal: 0.15,
          rx: -22,
        ),
      };

  static bool hasBuiltIn(String name) => builtInNames.contains(name);

  static final _homeCache = <String, String>{};

  /// Clears memoized cache paths when shelf files change on disk.
  static void forgetCache() => _homeCache.clear();

  static String homeBuiltIn(String name) => _homeCache.putIfAbsent(
    'b|$name',
    () => tileHome('create', '$_version|builtin|$name'),
  );

  static String homeRecipe(String name, {String? file}) =>
      _homeCache.putIfAbsent('r|$name|${file ?? ''}', () {
        final stamp = (file != null && existsFile(file))
            ? (modifiedOf(file) ?? DateTime.fromMillisecondsSinceEpoch(0))
                  .microsecondsSinceEpoch
            : 0;
        return tileHome('create', '$_version|recipe|$name|$stamp');
      });

  static String homeElement(String name, String file) =>
      _homeCache.putIfAbsent('e|$name|$file', () {
        final stamp = existsFile(file)
            ? (modifiedOf(file) ?? DateTime.fromMillisecondsSinceEpoch(0))
                  .microsecondsSinceEpoch
            : 0;
        return tileHome('create', '$_version|element|$name|$file|$stamp');
      });

  static String homeSolid(String name, String file) =>
      _homeCache.putIfAbsent('s|$name|$file', () {
        final stamp = existsFile(file)
            ? (modifiedOf(file) ?? DateTime.fromMillisecondsSinceEpoch(0))
                  .microsecondsSinceEpoch
            : 0;
        return tileHome('create', '$_version|solid|$name|$file|$stamp');
      });

  static String homeCustomMaterial(String name, String file) =>
      _homeCache.putIfAbsent('m|$name|$file', () {
        final stamp = existsFile(file)
            ? (modifiedOf(file) ?? DateTime.fromMillisecondsSinceEpoch(0))
                  .microsecondsSinceEpoch
            : 0;
        return tileHome('create', '$_version|mat|$name|$file|$stamp');
      });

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

  static String ofSolid(String name, String file) {
    final h = homeSolid(name, file);
    return _tiles.of(h, (kind: 'solid', name: name, file: file, home: h));
  }

  static String ofCustomMaterial(String name, String file) {
    final h = homeCustomMaterial(name, file);
    return _tiles.of(h, (kind: 'mat', name: name, file: file, home: h));
  }

  static bool isPendingBuiltIn(String name) =>
      _tiles.isPending(homeBuiltIn(name));

  static bool isPendingRecipe(String name, {String? file}) =>
      _tiles.isPending(homeRecipe(name, file: file));

  static bool isPendingElement(String name, String file) =>
      _tiles.isPending(homeElement(name, file));

  static bool isPendingSolid(String name, String file) =>
      _tiles.isPending(homeSolid(name, file));

  static bool isPendingCustomMaterial(String name, String file) =>
      _tiles.isPending(homeCustomMaterial(name, file));

  static List<String> _drawBatch(String dir, List<_CreateJob> jobs) =>
      // 1080 square matches CopiesTiles so pixel-calibrated Cavalry distributions
      // (±300 px) stay framed instead of clipping at the edges of a 512 canvas.
      drawTiles(
        dir,
        'motolii_create_tiles',
        jobs,
        (j) => j.home,
        (m, job, home, folder) {
          m
            ..say(0, 'behind', 'colour')
            ..say(0, 'background', '181c24')
            ..set(0, 'environment', 1.0)
            ..at(0);
          return switch (job.kind) {
            'builtin' => _drawBuiltIn(m, job.name, home),
            'recipe' => _drawRecipe(m, job.name, job.file, home, folder, dir),
            'element' => _drawElement(m, job.file, home),
            'solid' => _drawSolid(m, job.file, home),
            'mat' => _drawCustomMaterial(m, job.file, home),
            _ => false,
          };
        },
        shared: true,
        throwOnOpenFailure: true,
      );

  static void _addBackdrop(Motolii m, String colors) {
    final bg = m.add('shape', 'rect');
    m
      ..say(bg, 'fill', colors)
      ..set(bg, 'gradient_angle', 135)
      ..set(bg, 'scale_x', 5)
      ..set(bg, 'scale_y', 5)
      ..set(bg, 'z', -2.5);
  }

  static void _setUniformScale(Motolii m, int id, double s) => m
    ..set(id, 'scale_x', s)
    ..set(id, 'scale_y', s)
    ..set(id, 'scale_z', s);

  static bool _drawBuiltIn(Motolii m, String name, String home) {
    final t0 = tileMoments.first, t1 = tileMoments.last;
    if (_solidStyles[name] case final st?) {
      _addBackdrop(m, '222836 11141c');
      final s = m.add('solid', name.toLowerCase());
      m
        ..say(s, 'shading', st.shading)
        ..say(s, 'fill', st.fill)
        ..set(s, 'roughness', st.rough)
        ..set(s, 'metallic', st.metal)
        ..set(s, 'rotate_x', st.rx)
        ..key(s, 'rotate_y', t0, -35)
        ..key(s, 'rotate_y', t1, 95);
      _setUniformScale(m, s, 1.38);
      final key = m.add('light', 'sun');
      m
        ..set(key, 'rotate_x', -38)
        ..key(key, 'rotate_y', t0, 10)
        ..key(key, 'rotate_y', t1, 100)
        ..set(key, 'intensity', 2.4);
      return captureTileFrames(m, home);
    }

    switch (name) {
      case 'Floor':
        _addBackdrop(m, '1f2532 10131a');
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
          ..key(orb, 'y', t0, 0.56)
          ..key(orb, 'y', (t0 + t1) * 0.5, 0.02)
          ..key(orb, 'y', t1, 0.44);
        _setUniformScale(m, orb, 0.78);
        final sun = m.add('light', 'sun');
        m
          ..set(sun, 'rotate_x', -52)
          ..set(sun, 'rotate_y', 35)
          ..set(sun, 'intensity', 2.8);
        return captureTileFrames(m, home);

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
          ..set(ball, 'roughness', 0.5);
        _setUniformScale(m, ball, 1.3);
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
        return captureTileFrames(m, home);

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
          ..set(chrome, 'roughness', 0.06);
        _setUniformScale(m, chrome, 1.4);
        return captureTileFrames(m, home);

      case 'Rectangle':
      case 'Ellipse':
      case 'Line':
      case 'Polygon':
      case 'Star':
      case 'Donut':
      case 'Arc':
      case 'Arrow':
      case 'Squircle':
      case 'Cog':
      case 'Spiral':
      case 'Chamfer':
      case 'Wave':
      case 'Text':
        _addBackdrop(m, '1d212b 12151c');
        if (name == 'Text') {
          final t = m.add('text', defaultTextFont);
          m
            ..say(t, 'text', 'Aa')
            ..say(t, 'fill', 'f3f5f8')
            ..set(t, 'size', 1.45)
            ..set(t, 'align', 0.5);
        } else {
          final shape = switch (name) {
            'Rectangle' => 'rect',
            'Ellipse' => 'circle',
            'Line' => 'line',
            'Polygon' => 'polygon',
            'Star' => 'star',
            'Donut' => 'ring',
            'Arc' => 'arc',
            'Arrow' => 'arrow',
            'Squircle' => 'squircle',
            'Cog' => 'cog',
            'Spiral' => 'spiral',
            'Chamfer' => 'chamfer',
            'Wave' => 'wave',
            _ => 'rect',
          };
          final s = m.add('shape', shape);
          final isStrokeShape =
              name == 'Line' ||
              name == 'Arc' ||
              name == 'Spiral' ||
              name == 'Wave';
          if (isStrokeShape) {
            m
              ..say(s, 'fill', 'none')
              ..say(s, 'stroke', switch (name) {
                'Arc' => '60a5fa',
                'Spiral' => 'c084fc',
                'Wave' => '34d399',
                _ => '5eead4',
              })
              ..set(s, 'stroke_width', name == 'Spiral' ? 8 : 12)
              ..say(s, 'cap', 'round')
              ..set(s, 'size', name == 'Line' ? 1.8 : 1.5);
            if (name == 'Line') {
              m
                ..say(s, 'heads', 'end')
                ..set(s, 'rotate', 32);
            }
          } else {
            final grad = switch (name) {
              'Rectangle' => '5b8cff 8b6dff',
              'Ellipse' => 'ff6b8b ff9f43',
              'Polygon' => '38bdf8 6366f1',
              'Star' => 'fbbf24 f97316',
              'Donut' => 'f472b6 a855f7',
              'Arrow' => '2dd4bf 3b82f6',
              'Squircle' => 'a78bfa ec4899',
              'Cog' => '94a3b8 64748b',
              'Chamfer' => 'fb7185 f59e0b',
              _ => '5b8cff 8b6dff',
            };
            m
              ..say(s, 'fill', grad)
              ..say(s, 'stroke', 'ffffff')
              ..set(s, 'stroke_width', 4)
              ..set(s, 'size', name == 'Rectangle' ? 1.35 : 1.5);
            if (name == 'Rectangle') {
              m
                ..set(s, 'wide', 1.25)
                ..set(s, 'round', 0.14);
            }
          }
        }
        return captureTileStill(m, 0, home);

      default:
        return false;
    }
  }

  static bool _drawRecipe(
    Motolii m,
    String name,
    String file,
    String home,
    String folder,
    String dir,
  ) {
    if (name == 'White Flash' || name == 'Blob Track') {
      _addBackdrop(
        m,
        name == 'White Flash' ? '2b3a67 ff5a7e' : '151a24 0e1118',
      );
      if (name == 'White Flash') {
        final badge = m.add('shape', 'circle');
        m
          ..say(badge, 'fill', 'ffd166')
          ..set(badge, 'size', 0.9);
        if (m.create(name) == 0) return false;
        return captureTileFrames(
          m,
          home,
          moments: [for (var k = 0; k < 16; k++) k * 0.04],
          stillIndex: 4,
        );
      }
      for (final (i, col) in const ['ff5a36', '4ecdc4', 'ffd166'].indexed) {
        final dot = m.add('shape', 'circle');
        final sx = -0.8 + i * 0.8, sy = i.isEven ? -0.45 : 0.45;
        m
          ..say(dot, 'fill', col)
          ..set(dot, 'size', 0.34)
          ..key(dot, 'x', 0.0, sx)
          ..key(dot, 'x', 1.5, -sx * 0.8)
          ..key(dot, 'y', 0.0, sy)
          ..key(dot, 'y', 1.5, -sy);
      }
      return m.create(name) != 0 && captureTileFrames(m, home);
    }

    if (m.create(name) == 0) return false;
    final layers = m.layers;
    if (layers.isEmpty) return false;

    var isCavalry3d = false;
    int? scriptLayer;
    for (final id in layers) {
      final script = m.word(id, 'script');
      if (script.isNotEmpty) scriptLayer ??= id;
      if (script.contains('/cavalry/')) {
        // Thicken tiny point-cloud dots so they survive 192px downscaling cleanly.
        if ((m.value(id, 'size', 0) ?? 0.03) < 0.06) m.set(id, 'size', 0.065);
        if (name == 'Platonic Solids') {
          m
            ..set(id, 'js_n2', 2)
            ..set(id, 'size', 0.075);
        }
        if (m.layerKeyTimes(id).length > 1) isCavalry3d = true;
      }
    }

    // Fast path: static single-shape recipes need only 1 still frame.
    final hasMotionOrScript = layers.any(
      (id) =>
          m.word(id, 'script').isNotEmpty ||
          m.word(id, 'fx').isNotEmpty ||
          (m.value(id, 'copies', 0) ?? 1) > 1 ||
          m.layerKeyTimes(id).length > 1,
    );
    if (!hasMotionOrScript) return captureTileStill(m, 0.5, home);

    if (isCavalry3d) {
      return captureTileFrames(
        m,
        home,
        moments: [for (var k = 0; k < 16; k++) 0.1 + k * (2.5 / 15)],
        stillIndex: 6,
      );
    }

    final target = scriptLayer ?? layers.last;
    final sweep = autoSweepKnob(
      m,
      target,
      folder,
      file: file.isEmpty ? null : file,
      dir: dir,
    );
    return captureTileFrames(
      m,
      home,
      onFrame: sweep == null
          ? null
          : (u) => m.set(target, sweep.$1, easeAlong([sweep.$2, sweep.$3], u)),
    );
  }

  static bool _drawElement(Motolii m, String file, String home) =>
      existsFile(file) &&
      waitTicketAnswer(m, m.later('element', word: file, number: 0.0)) > 0 &&
      captureTileStill(m, 0.5, home);

  static const _studioSolidPalette =
      <({String fill, double rough, double metal})>[
        (fill: '8bb8e8', rough: 0.24, metal: 0.28),
        (fill: 'd9a97c', rough: 0.28, metal: 0.34),
        (fill: '9ec4b0', rough: 0.26, metal: 0.22),
        (fill: 'c6b4d9', rough: 0.22, metal: 0.30),
      ];

  static int _stableHash(String s) {
    var h = 2166136261;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 16777619) % 2147483647;
    }
    return h;
  }

  /// Dynamically renders any procedural `solids/*.js` (shipped or user-added).
  static bool _drawSolid(Motolii m, String file, String home) {
    if (!existsFile(file)) return false;
    final t0 = tileMoments.first, t1 = tileMoments.last;
    final base = file.split(RegExp(r'[/\\]')).last;
    final look =
        _studioSolidPalette[_stableHash(base) % _studioSolidPalette.length];
    _addBackdrop(m, '222836 11141c');
    final s = m.add('solid', 'cube');
    m
      ..say(s, 'shading', 'lit')
      ..say(s, 'fill', look.fill)
      ..set(s, 'roughness', look.rough)
      ..set(s, 'metallic', look.metal)
      ..set(s, 'rotate_x', -24)
      ..key(s, 'rotate_y', t0, -35)
      ..key(s, 'rotate_y', t1, 95);
    _setUniformScale(m, s, 1.08);
    final ok = waitTicketAnswer(m, m.later('fx_file', layer: s, word: file));
    if (ok < 0) return false;
    final key = m.add('light', 'sun');
    m
      ..set(key, 'rotate_x', -38)
      ..key(key, 'rotate_y', t0, 10)
      ..key(key, 'rotate_y', t1, 100)
      ..set(key, 'intensity', 2.4);
    return captureTileFrames(m, home);
  }

  /// Dynamically renders any custom `.mat` shader (shipped or user-added).
  static bool _drawCustomMaterial(Motolii m, String file, String home) {
    if (!existsFile(file)) return false;
    final t0 = tileMoments.first, t1 = tileMoments.last;
    _addBackdrop(m, 'ff3366 3366ff');
    final ball = m.add('solid', 'ball');
    m
      ..key(ball, 'rotate_y', t0, -35)
      ..key(ball, 'rotate_y', t1, 55);
    _setUniformScale(m, ball, 1.4);
    final ok = waitTicketAnswer(m, m.later('fx_file', layer: ball, word: file));
    if (ok < 0) return false;
    final key = m.add('light', 'sun');
    m
      ..set(key, 'rotate_x', -28)
      ..key(key, 'rotate_y', t0, -50)
      ..key(key, 'rotate_y', t1, 70)
      ..set(key, 'intensity', 2.2);
    return captureTileFrames(m, home);
  }
}
