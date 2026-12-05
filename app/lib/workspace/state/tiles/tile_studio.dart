// The photo studio the tiles of the Effects shelf are taken in. On its stage (tile_stage.dart) it takes each effect's tile: it puts
// the effect on, chooses what to turn (the weights, the table, the reviewer), takes sixteen pictures, judges whether the effect did
// anything, and writes the still, the moving pictures and the marks beside them. EffectTiles queues the effects and runs this in another isolate.
import 'dart:math' as math;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/shelf/empirical_weights_store.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart';
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/inspector_feed/param_weight_analyzer.dart';
import 'package:motolii/workspace/state/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/tiles/tile_knob.dart';
import 'package:motolii/workspace/state/tiles/tile_media.dart';
import 'package:motolii/workspace/state/tiles/tile_profile.dart';
import 'package:motolii/workspace/state/tiles/tile_review.dart';
import 'package:motolii/workspace/state/tiles/tile_stage.dart';
import 'package:motolii/workspace/state/tiles/visual_sensitivity.dart';

class TileStudio extends TileStage {
  TileStudio._(super.dir, super.folder, super.m);

  /// Opens the studio and takes the pictures every effect is compared with; null when no project can be opened.
  static TileStudio? open(String dir) {
    final folder = makeTempFolder('motolii_tiles');
    final m = Motolii.open(
      '$folder/tiles.motolii',
      wide: 384,
      high: 384,
      dir: dir,
    ); // AbsentMotion's RENDER size. Its THUMB size is below.
    if (m == null) {
      try {
        removeFolder(folder);
      } catch (_) {}
      return null;
    }
    final studio = TileStudio._(dir, folder, m);
    try {
      studio.setUp();
    } catch (_) {
      studio.close();
      return null;
    }
    return studio;
  }

  /// Takes one effect's tile, [f] being the effect's file and [home] where its still goes; false when nothing could be written.
  bool tile(String f, String home) {
    try {
      makeFolderOf(home);
    } catch (_) {
      return false;
    }
    final profile = TileProfile.of(m, dir, f, shows),
        show = profile.show,
        said = profile.said,
        plays = profile.plays,
        ears = profile.ears,
        pictures = profile.pictures,
        hears = profile.hears,
        runs = profile.runs,
        first = profile.first;
    final base = home.substring(0, home.length - 4);
    var same = false, split = false, stands = true;
    var made = const <String>[];
    final need = TileReview.needs(dir, f);
    final worded = show?.text != null || need == 'text'; // For text effects, as the table or the reviewer says: shown on words alone.
    final alone = worded
        ? words
        : (show?.drawn ?? false) || need == 'path'
        ? math.max(sketch(), 0)
        : need == 'shape' && cutout > 0
        ? cutout
        : need == 'motion' && film > 0
        ? film
        : 0; // Dedicated sample asset (text, path strokes, transparent cutout PNG, or moving video).
    final aloneRoad = alone == cutout && cutout > 0;
    final aloneOk =
        alone != 0 &&
        () {
          if (worded) {
            m.say(
              words,
              'text',
              show?.text?.isNotEmpty ?? false ? show!.text! : 'Motolii',
            );
          }
          lay(false, road: aloneRoad, only: alone);
          return shoot('$folder/alone.png').length == tileMoments.length;
        }();
    final bare = alone != 0 ? 'alone' : 'plain';
    // For effects that take the layer round a path (Mathy_Su's curves): the photo is small over the grid, so the path shows about it, not under it.
    small = alone == 0 && TileReview.entry(dir, f)['_lay'] == 'small';
    if (small) m.set(photo, 'size', 0.6);
    for (final moving in alone != 0 ? [false] : [first, if (!first) true]) {
      // Nothing shows on the whole photo, so use a card moving past, where its edge and motion effects show.
      // A transition goes on the photo with the road under it. So does an effect that shows what is behind (rain on a pane over
      // nothing was black) and one for cut-outs, which gets its cutout over the road: a glass or a shape needs a background to refract.
      final passes =
          aloneRoad ||
          ((said.contains('transition') ||
                  const {'behind', 'shape'}.contains(need)) &&
              alone == 0);
      lay(moving, road: passes, only: alone);
      // A screen effect. A .json is Filament's own settings (engine/stage/effects/viewer_settings.h). An AviUtl2 script goes on a layer instead.
      final whole =
          !moving &&
          !passes &&
          alone == 0 &&
          !f.endsWith('_points.wgsl') &&
          (f.endsWith('.fs') || f.endsWith('.wgsl') || f.endsWith('.json')) &&
          m.say(0, 'script', f);
      final thing = alone != 0
              ? alone
              : moving
              ? card
              : photo,
          on = whole ? 0 : thing,
          onIt =
              !whole &&
              m.say(
                thing,
                'fx',
                f,
              ); // Applied to a layer, as edit.sh says (engine/edit.sh).
      for (final e in ears) {
        m.set(
          on,
          'js_${TileReview.knobStem(f)}_$e',
          song.toDouble(),
        ); // On the beat.
      }
      for (final p in pictures) {
        m.set(
          on,
          'js_${TileReview.knobStem(f)}_$p',
          under.toDouble(),
        ); // Second sample layer for composite/map/LUT inputs.
      }
      if (hears && !heard && (whole || onIt)) {
        // Asked for once and waited for, so its pictures are drawn hearing it from the first.
        if (m.at(tileMoments.first)) m.still('$folder/warm.png');
        pauseFor(const Duration(seconds: 1));
        heard = true;
      }
      if ((whole || onIt) && !TileReview.hasReviewedPositive(dir, f)) {
        probeEmpiricalWeights(m, on, dir, f, folder, own: own);
      }
      final sweeps = _sweeps(f, on, profile);
      if (!moving &&
          alone == 0 &&
          !runs &&
          sweeps.isEmpty &&
          enough &&
          looksSame('$folder/usual.png', '$folder/sample.png')) {
        // Nothing on the photo: no sixteen pictures of nothing.
        if (whole) m.say(0, 'script', 'none');
        if (onIt) m.say(thing, 'fx', 'none');
        same = true;
        continue;
      }
      made = shoot(
        home,
        plays: plays,
        turn: (at) {
          final t =
              ((at - tileMoments.first) /
                      (tileMoments.last - tileMoments.first))
                  .clamp(0.0, 1.0);
          for (final MapEntry(key: knob, value: stops) in sweeps.entries) {
            m.set(
              on,
              knob,
              easeAlong(stops, t * t * (3 - 2 * t)),
            ); // Smoothstep, so it eases at its ends instead of hitting them.
          }
        },
      );
      if (whole) m.say(0, 'script', 'none');
      if (onIt) m.say(thing, 'fx', 'none');
      if (made.length < tileMoments.length) continue;
      // Also unchanged when hardly different from nothing, black, or the grid alone. A square that a sound, a video or what it lacks would fill is marked so.
      same =
          enough &&
          (alone == 0 || aloneOk) &&
          ([
            if (alone != 0)
              bare
            else
              '${moving ? 'moved' : bare}${passes ? '_road' : ''}',
            'none',
            'stage',
          ].any((b) => looksSame('${base}_%d.png', '$folder/${b}_%d.png')));
      stands = !moving && !runs && sweeps.isEmpty;
      split = stands && !said.contains('generator');
      if (!same) break;
    }
    if (small) m.set(photo, 'size', 3.6);
    small = false;
    if (made.length < tileMoments.length || same) {
      // Put on but not drawn (a script that stops), or nothing seen: the sample as it is.
      for (final (k, _) in tileMoments.indexed) {
        if (enough) {
          copyFile(
            '$folder/${aloneOk ? bare : 'plain'}_$k.png',
            tileDrawnFrame(home, k),
          );
        }
      }
      stands = true;
      if (!enough) return false;
    }
    _write(
      f,
      home,
      base: base,
      bare: bare,
      split: split,
      splitWord: show?.split,
      same: same,
      stands: stands,
    );
    return true;
  }

  /// Sets the parameters of layer [on] as the table and the reviewer set them and chooses what to turn while the sixteen pictures are taken:
  /// the stops each parameter goes through. A transition goes from 0 to 1; otherwise the reviewer's choice, then the table's, then the one
  /// the measure finds (tellingKnob); an effect that runs by the clock has its heaviest parameter turned as it runs, or none.
  Map<String, List<double>> _sweeps(String f, int on, TileProfile p) {
    final show = p.show,
        said = p.said,
        // Re-read weights so freshly probed Layer-2 empirical weights immediately guide tile sweep selection.
        weights = TileReview.weighed(
          dir,
          f,
        ),
        time = p.time,
        chosen = p.chosen,
        runs = p.runs,
        lists = p.lists;
    final filed = <String, double>{};
    for (final MapEntry(:key, :value) in {
      ...?show?.knobs,
      ...TileReview.held(dir, f),
    }.entries) {
      if (m.value(on, key, 0) case final was? when !vectorPart.hasMatch(key)) {
        filed[key] = was;
      }
      m.set(on, key, value); // As AbsentMotion shows it: the table's values, not the file's defaults.
    }
    final knobs = [
      for (final v in m.values(on))
        if (v.startsWith('js_') && !own.contains(v)) v,
    ];
    final sweeps = <String, List<double>>{...?show?.sweeps};
    final heaviest = ([
      for (final k in knobs)
        if (weights[k] case final w? when w > time) (k, w),
    ]..sort((a, b) => b.$2.compareTo(a.$2))).firstOrNull?.$1; // The parameter whose weight shows the effect most, more than letting it run.
    if (knobs.where((k) => k.endsWith('_progress')).firstOrNull case final p?
        when said.contains('transition')) {
      sweeps[p] = const [
        0,
        1,
      ]; // A transition is seen going from 0 to 1 across its pictures.
    } else if (chosen case (final k, final from, final to)
        when sweeps.isEmpty && knobs.contains(k)) {
      sweeps[k] = [
        from,
        to,
      ]; // As the reviewer chose it, ahead of the measured one.
    } else if (sweeps.isEmpty && (!runs || heaviest != null)) {
      // An effect that runs by the clock has its heaviest parameter turned as it runs, or none.
      if (tellingKnob(
            m,
            on,
            knobs,
            filed,
            lists,
            folder,
            first: heaviest,
            alone: runs,
          )
          case final knob?) {
        sweeps[knob.$1] = [knob.$2, knob.$3];
      }
    }
    return sweeps;
  }

  /// Writes the tile of [f] at [home]: the still, the sixteen pictures as JPEG when something moves, and the marks beside them
  /// (.same for an effect that did nothing, .tells for what the tile was told). [base] is where the pictures were taken, [bare] the sample
  /// they are compared with, [split] a line going across for an effect with nothing to turn, [splitWord] where the table puts that line.
  void _write(
    String f,
    String home, {
    required String base,
    required String bare,
    required bool split,
    required double? splitWord,
    required bool same,
    required bool stands,
  }) {
    // AbsentMotion's split, at its 22 where one stands. With no parameter to turn, a line going across shows what the effect did, so no tile stands still.
    final at = split ? '0.1+0.8*(3*pow(N/15,2)-2*pow(N/15,3))' : splitWord;
    if (at != null && !same && enough) {
      // Before is at its left effect_thumbs.py lays the photo over it up to there, with a white line where they meet.
      if (ffmpeg([
            '-i',
            '${base}_%d.png',
            '-i',
            '$folder/${bare}_%d.png',
            '-filter_complex',
            "[0:v]format=gbrp[a];[1:v]format=gbrp[b];[a][b]blend=all_expr='if(lt(abs(X-W*($at)),1),255,if(lt(X,W*($at)),B,A))'",
            '-start_number',
            '0',
            '${base}_%d.split.png',
          ])?.exitCode ==
          0) {
        for (final (k, _) in tileMoments.indexed) {
          moveFile('${base}_$k.split.png', tileDrawnFrame(home, k));
        }
        stands = false;
      }
    }
    copyFile(tileDrawnFrame(home, tileStill), home);
    if (stands) {
      for (final (k, _) in tileMoments.indexed) {
        existsFile(tileFrame(home, k))
            ? deleteFile(tileFrame(home, k))
            : null; // Nothing moves, so only the still.
      }
    } else {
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
    for (final (k, _) in tileMoments.indexed) {
      deleteFile(tileDrawnFrame(home, k));
    }
    try {
      same ? writeText('$home.same', '') : deleteFile('$home.same');
    } catch (_) {}
    writeText('$home.tells', TileReview.tells(dir, f));
  }

  /// Layer-2 empirical rigid-invariant probe for an effect already applied on
  /// layer [on]. Measures up to [maxProbes] top candidates in pure Dart (zero
  /// ffmpeg subprocesses) and persists calibrated weights to
  /// [EmpiricalWeightsStore] keyed by the file's mtime. Returns the saved map,
  /// or null if already cached or no measurable change occurred.
  static Map<String, double>? probeEmpiricalWeights(
    Motolii m,
    int on,
    String dir,
    String file,
    String folder, {
    Set<String> own = const {},
    int maxProbes = 10,
    bool force = false,
  }) {
    final resolved = TileReview.resolveEffectPath(dir, file);
    if (!force && EmpiricalWeightsStore.read(resolved) != null) return null;

    final stem = TileReview.knobStem(file);
    final prefix = 'js_${stem}_';
    final knobs = [
      for (final v in m.values(on))
        if (v.startsWith(prefix) && !own.contains(v)) v,
    ];
    if (knobs.length < 2) return null;

    final knobSet = knobs.toSet();
    final staticPrior = ParamWeightAnalyzer.analyzeFile(resolved);

    // Group RGB `_x/_y/_z` color triplets into a single candidate per color.
    final colorParts = <String>{};
    final colorBases = <String>{};
    final candidates =
        <(String full, String raw, bool isColor, double prior)>[];
    for (final k in knobs) {
      if (colorParts.contains(k)) continue;
      final raw = k.substring(prefix.length);
      if (k.endsWith('_x')) {
        final base = k.substring(0, k.length - 2);
        if (knobSet.contains('${base}_y') && knobSet.contains('${base}_z')) {
          colorParts.add('${base}_y');
          colorParts.add('${base}_z');
          final rawBase = base.substring(prefix.length);
          colorBases.add(rawBase);
          final prior = staticPrior[rawBase] ?? staticPrior[raw] ?? 2.0;
          candidates.add((base, rawBase, true, prior));
          continue;
        }
      }
      final sh = m.shown(k);
      if (sh?.look == 'thing' || sh?.look == 'words' || sh?.look == 'file') {
        continue;
      }
      final prior = staticPrior[raw] ?? 2.0;
      if (prior <= 0 && staticPrior.containsKey(raw)) continue;
      candidates.add((k, raw, false, prior));
    }
    if (candidates.isEmpty) return null;

    // Probe the top Layer-1 candidates first to keep background work fast.
    candidates.sort((a, b) => b.$4.compareTo(a.$4));
    final toProbe = candidates.take(maxProbes).toList();

    final basePath = '$folder/emp_base.png';
    final probePath = '$folder/emp_probe.png';
    if (!m.at(tileMoments[tileStill]) || !m.still(basePath)) return null;
    final baseImg = decodePngToRgba64(readBytes(basePath));
    if (existsFile(basePath)) deleteFile(basePath);
    if (baseImg == null) return null;

    final rawScores = <String, double>{};
    final toggleKeys = <String>{};
    for (final (full, raw, isColor, _) in toProbe) {
      if (isColor) {
        final ox = m.value(on, '${full}_x', 0);
        final oy = m.value(on, '${full}_y', 0);
        final oz = m.value(on, '${full}_z', 0);
        if (ox == null || oy == null || oz == null) continue;
        // Shift to a contrasting chromatic color so color levers visibly register.
        final nearRed = ox > 0.65 && oy < 0.4 && oz < 0.4;
        m.set(on, '${full}_x', nearRed ? 0.12 : 0.95);
        m.set(on, '${full}_y', nearRed ? 0.85 : 0.22);
        m.set(on, '${full}_z', nearRed ? 0.95 : 0.15);
        final ok = m.still(probePath);
        m.set(on, '${full}_x', ox);
        m.set(on, '${full}_y', oy);
        m.set(on, '${full}_z', oz);
        if (ok) {
          final img = decodePngToRgba64(readBytes(probePath));
          if (img != null) rawScores[raw] = pvSensitivity(baseImg, img);
        }
        continue;
      }

      final words = m.words(on, full);
      if (words.length >= 2) {
        final orig = m.word(on, full);
        final next = words.firstWhere((w) => w != orig, orElse: () => words[1]);
        m.say(on, full, next);
        final ok = m.still(probePath);
        if (orig.isNotEmpty) m.say(on, full, orig);
        if (ok) {
          final img = decodePngToRgba64(readBytes(probePath));
          if (img != null) {
            rawScores[raw] = pvSensitivity(
              baseImg,
              img,
              isBinaryChoice: words.length == 2,
            );
          }
        }
        continue;
      }

      final range = m.range(on, full);
      final from = m.value(on, full, 0);
      if (range == null || from == null) continue;
      final sh = m.shown(full);
      final (low, high) = sh != null && sh.high > sh.low
          ? (sh.low, sh.high)
          : range;
      if ((high - low).abs() < 1e-6) continue;
      final isToggle =
          sh?.look == 'onoff' ||
          (low == 0 &&
              high == 1 &&
              (from == 0 || from == 1) &&
              raw.startsWith('check'));
      if (isToggle) toggleKeys.add(raw);
      if (isToggle) {
        m.set(on, full, from > 0.5 ? 0.0 : 1.0);
        final ok = m.still(probePath);
        m.set(on, full, from);
        if (ok) {
          final img = decodePngToRgba64(readBytes(probePath));
          if (img != null) {
            rawScores[raw] = pvSensitivity(baseImg, img, isToggle: true);
          }
        }
      } else {
        // Choose probe values that stay in-frame for asymmetric positive-tail
        // multipliers (e.g. scale [0.05..10] default 1) while still sweeping
        // deep enough for asymptotic controls (e.g. jpeg_quality [1..100] def 80).
        final List<double> targets;
        if (low >= 0 &&
            from > low &&
            high > from &&
            (high - from) > 3.0 * (from - low)) {
          final shrink = low + (from - low) * 0.45;
          final grow = math.min(high, from + (from - low) * 0.9);
          targets = [shrink, grow];
        } else {
          final far = (high - from).abs() >= (from - low).abs() ? high : low;
          targets = [from + (far - from) * 0.38, from + (far - from) * 0.82];
        }
        var best = 0.0;
        for (final target in targets) {
          m.set(on, full, target);
          if (m.still(probePath)) {
            final img = decodePngToRgba64(readBytes(probePath));
            if (img != null) {
              final s = pvSensitivity(baseImg, img);
              if (s > best) best = s;
            }
          }
        }
        m.set(on, full, from);
        rawScores[raw] = best;
      }
    }
    if (existsFile(probePath)) deleteFile(probePath);

    final calibrated = calibrateEmpiricalWeights(
      rawScores,
      staticPrior: staticPrior,
      colorBases: colorBases,
      toggleKeys: toggleKeys,
    );
    if (calibrated.isEmpty) return null;
    EmpiricalWeightsStore.save(resolved, calibrated);
    return calibrated;
  }
}
