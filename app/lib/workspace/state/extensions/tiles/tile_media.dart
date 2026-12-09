// Runs ffmpeg for the effect tiles, and measures how far an effect changed its picture
// does, so that a tile which shows nothing is told so.
import 'package:motolii/bridge/engine_paths.dart'
    show findProgram, motoliiDir, pathSeparator;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/io/host_platform.dart' show hostIsMacOS;
import 'package:motolii/storage/shelf/shelf_disk.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_frames.dart'
    show tileMoments, tileStill;

/// Shrinks tile PNG(s) in place to at most 192 px on the longer edge (sips on macOS, ffmpeg elsewhere).
void shrinkTilePictures(List<String> pngPaths) {
  if (pngPaths.isEmpty) return;
  if (hostIsMacOS) {
    runTool('sips', ['-Z', '192', ...pngPaths]);
    return;
  }
  for (final p in pngPaths) {
    final tmp = '$p.small.png';
    final res = ffmpeg([
      '-i',
      p,
      '-vf',
      'scale=192:192:force_original_aspect_ratio=decrease',
      tmp,
    ]);
    if (res != null && res.exitCode == 0) {
      try {
        moveFile(tmp, p);
      } catch (_) {}
    } else {
      try {
        deleteFile(tmp);
      } catch (_) {}
    }
  }
}

/// Scales rendered frame PNGs and encodes JPEG loop frames in a single ffmpeg pass,
/// shrinks only the single still PNG to [home], and deletes temporary PNGs.
void encodeTileFrames(
  String base,
  List<String> pictures,
  String home, {
  int stillIndex = tileStill,
}) {
  if (pictures.isEmpty) return;
  final stillPath = pictures[stillIndex.clamp(0, pictures.length - 1)];
  ffmpeg([
    '-i',
    '${base}_%d.png',
    '-vf',
    'scale=192:192:force_original_aspect_ratio=decrease',
    '-q:v',
    '6',
    '-start_number',
    '0',
    '${base}_%d.jpg',
  ]);
  shrinkTilePictures([stillPath]);
  copyFile(stillPath, home);
  for (final p in pictures) {
    deleteFile(p);
  }
}

/// Captures a single shrunk still frame at [at] into [home].
bool captureTileStill(Motolii m, double at, String home) {
  final raw = '${home.substring(0, home.length - 4)}_still.png';
  if (!m.at(at) || !m.still(raw)) return false;
  shrinkTilePictures([raw]);
  moveFile(raw, home);
  return true;
}

/// Captures a full sequence of frames into [home] + `_0.jpg`..`_N.jpg`, cleaning up
/// partial PNGs on failure. Optional [onFrame] receives smoothstep progress `0..1`.
bool captureTileFrames(
  Motolii m,
  String home, {
  List<double>? moments,
  double timeOffset = 0.0,
  int stillIndex = tileStill,
  void Function(double u)? onFrame,
}) {
  final times = moments ?? tileMoments;
  final base = home.substring(0, home.length - 4);
  final pics = <String>[];
  for (final (k, at) in times.indexed) {
    if (onFrame != null) {
      final u = times.length > 1 ? k / (times.length - 1) : 0.0;
      onFrame(u * u * (3 - 2 * u));
    }
    if (m.at(timeOffset + at) && m.still('${base}_$k.png')) {
      pics.add('${base}_$k.png');
    }
  }
  if (pics.length < times.length) {
    for (final p in pics) {
      deleteFile(p);
    }
    return false;
  }
  encodeTileFrames(base, pics, home, stillIndex: stillIndex);
  return true;
}

/// Synchronously polls a background-isolate engine [ticket] and returns its status code.
int waitTicketAnswer(
  Motolii m,
  int ticket, {
  int maxPolls = 2000,
  Duration interval = const Duration(milliseconds: 5),
}) {
  var a = -1;
  for (var n = 0; n < maxPolls && (a = m.answer(ticket)) == -1; n++) {
    pauseFor(interval);
  }
  return a;
}

/// Whether two pictures (or `_%d` runs of them) look the same: every frame differs by less than 2.0, the threshold
/// AbsentMotion's effect_thumbs.py uses. False when nothing could be measured because ffmpeg is missing.
bool looksSame(String a, String b) {
  final changes = _differ(a, b);
  return changes.isNotEmpty && changes.every((c) => c < 2.0);
}

/// Runs ffmpeg over a tile's pictures: the LGPL-only one the build made (deps/ffmpeg.sh) if it is there. Returns null when
/// ffmpeg is missing;
/// the tile is then its still alone. With [raw] its output is the bytes, not text.
ToolRun? ffmpeg(List<String> also, {bool raw = false}) => runToolIfThere(
  findProgram(
    'ffmpeg',
    '$motoliiDir/third_party/ffmpeg_lgpl/bin$pathSeparator${envVar('PATH') ?? ''}',
  ),
  ['-hide_banner', '-loglevel', 'error', '-y', ...also],
  raw: raw,
);

/// How far pictures differ, frame by frame, measured effect_thumbs.py change() does: each picture is
/// laid over grey and the mean difference per channel, out of 255, is taken. ffmpeg puts the two side by side and the
/// mean is taken here. Empty when ffmpeg is missing, so nothing is measured.
List<double> _differ(String a, String b) {
  // The PNG header holds the width and height.
  final wh = readBytesAt(a.replaceFirst('%d', '0'), 16, 8);
  if (wh == null || wh.length < 8) return const [];
  final w = wh[0] << 24 | wh[1] << 16 | wh[2] << 8 | wh[3],
      h = wh[4] << 24 | wh[5] << 16 | wh[6] << 8 | wh[7];
  if (w <= 0 || h <= 0) return const [];
  final r = ffmpeg([
    '-i',
    a,
    '-i',
    b,
    '-lavfi',
    '[0:v]format=rgba[a];[1:v]format=rgba[b];[a][b]hstack=shortest=1',
    '-f',
    'rawvideo',
    '-pix_fmt',
    'rgba',
    '-',
  ], raw: true);
  final d = r?.bytes ?? const <int>[], row = w * 4, frame = 2 * row * h;
  if (r == null || r.exitCode != 0 || frame == 0) return const [];
  double change(int f) {
    var sum = 0.0;
    for (var y = 0; y < h; y++) {
      for (var x = f + y * 2 * row, end = x + row; x < end; x += 4) {
        final pa = d[x + 3] / 255, pb = d[x + row + 3] / 255;
        for (var c = 0; c < 3; c++) {
          sum +=
              (d[x + c] * pa +
                      128 * (1 - pa) -
                      d[x + row + c] * pb -
                      128 * (1 - pb))
                  .abs();
        }
      }
    }
    return sum / (w * h * 3);
  }

  return [for (var f = 0; f + frame <= d.length; f += frame) change(f)];
}
