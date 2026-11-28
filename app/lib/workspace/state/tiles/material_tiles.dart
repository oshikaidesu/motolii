// Tiles for the materials in the Create tab, drawn like the Effects shelf's tiles (tile_queue.dart) and the
// expression tiles (copies_tiles.dart).
// Each tile renders a 16-frame looping sweep of light across a ball wearing the material in front of a
// two-colour ramp so highlights, sheen, subsurface glow, and glass refraction read immediately.
import 'package:motolii/bridge/engine_paths.dart' show motoliiDir;
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/host_platform.dart' show hostIsMacOS;
import 'package:motolii/storage/script_files.dart' show writtenAt;
import 'package:motolii/storage/shelf/shelf_disk.dart';
import 'package:motolii/workspace/state/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/tiles/tile_media.dart';
import 'package:motolii/workspace/state/tiles/tile_queue.dart';

abstract final class MaterialTiles {
  static final _tiles = TileQueue<(String, String)>(draw, moving: true);

  /// Notifies listeners once some tiles are drawn, so the tiles reload.
  static final drawn = _tiles.drawn;

  /// The compiled material that a ball with the material [wears] is drawn with (document/match.h: surface_model, thick_glass, solid_wear).
  static const _filamat = {
    'lit': 'floor_lit',
    'cloth': 'solid_cloth',
    'subsurface': 'solid_subsurface',
    'glass': 'thick_glass',
    'filament_glass': 'own_glass',
    'lacquer': 'blade',
    'bubble': 'bubble_worn',
  };

  /// Extra settings that make a ball show what its material looks like.
  static const _shows =
      <String, (String, Map<String, double>, (double, double)?)>{
        'lit': ('e8452c', {'roughness': .22}, null),
        'cloth': ('2a3fa8', {'roughness': 1, 'sheen': 1}, (150, 1.5)),
        'subsurface': (
          'ff5a2a',
          {'thickness': .02, 'roughness': .7},
          (180, 1.5),
        ),
      };

  /// The cache path of the tile for [wears].
  static String home(String wears) {
    final f =
        '$motoliiDir/out/filament_webgpu/${_filamat[wears] ?? wears}.filamat';
    return tileHome(
      'material',
      'material4|$wears|${_shows[wears]}|${existsFile(f) ? writtenAt(f).microsecondsSinceEpoch : 0}',
    );
  }

  /// The tile for [wears], or '' if it is not drawn yet or the engine failed to draw it. Requests it once.
  static String of(String wears) {
    final h = home(wears);
    return _tiles.of(h, (wears, h));
  }

  static bool isPending(String wears) => _tiles.isPending(home(wears));

  /// Draws each material's animated tile at its home path and returns the paths drawn.
  static List<String> draw(String dir, List<(String, String)> materials) =>
      drawTiles(dir, 'motolii_materials', materials, (j) => j.$2, (
        m,
        job,
        home,
      ) {
        final t0 = tileMoments.first, t1 = tileMoments.last;
        final wears = job.$1;
        final back = m.add('shape', 'rect');
        m
          ..say(back, 'fill', 'ff3366 3366ff')
          ..key(back, 'gradient_angle', t0, 45)
          ..key(back, 'gradient_angle', t1, 165)
          ..set(back, 'scale_x', 4)
          ..set(back, 'scale_y', 4)
          ..set(back, 'z', -1);
        final ball = m.add('solid', 'ball');
        m
          ..say(ball, 'shading', wears)
          ..set(ball, 'scale_x', 1.4)
          ..set(ball, 'scale_y', 1.4)
          ..set(ball, 'scale_z', 1.4)
          ..key(ball, 'rotate_y', t0, -35)
          ..key(ball, 'rotate_y', t1, 55);
        final key = m.add('light', 'sun');
        m
          ..set(key, 'rotate_x', -28)
          ..key(key, 'rotate_y', t0, -50)
          ..key(key, 'rotate_y', t1, 70)
          ..set(key, 'intensity', 2.0);
        if (_shows[wears] case (final fill, final numbers, final sun)) {
          m.say(ball, 'fill', fill);
          for (final e in numbers.entries) {
            m.set(ball, e.key, e.value);
          }
          if (sun != null) {
            final rim = m.add('light', 'sun');
            m
              ..key(rim, 'rotate_y', t0, sun.$1 - 35)
              ..key(rim, 'rotate_y', t1, sun.$1 + 35)
              ..set(rim, 'intensity', sun.$2);
          }
        }
        final base = home.substring(0, home.length - 4);
        final pics = [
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
      });
}
