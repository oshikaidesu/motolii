// The photo studio the tiles of the Effects shelf are taken in. On its stage (tile_stage.dart) it takes each effect's tile: it puts
// the effect on, chooses what to turn (the weights, the table, the reviewer), takes sixteen pictures, judges whether the effect did
// anything, and writes the still, the moving pictures and the marks beside them. EffectTiles queues the effects and runs this in another isolate.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart'
    show seedLabel;
import 'package:motolii/storage/io/disk.dart' show existsFile, makeTempFolder;
import 'package:motolii/storage/shelf/empirical_weights_store.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart';
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/state/extensions/tiles/param_weight_analyzer.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_frames.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_knob.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_media.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_profile.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_review.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_stage.dart';
import 'package:motolii/workspace/state/extensions/tiles/visual_sensitivity.dart';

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
        probeEmpiricalAdaptive(
          f,
          on,
          isScreen: whole,
          moving: moving,
          passes: passes,
          alone: alone,
        );
      }
      // If Layer 2 discovered that this effect needs a transparent cutout
      // (`scene == 'shape'`) and we are still on the default opaque photo,
      // shoot the 16-frame PV tile on the cutout so it shows its real effect.
      final empScene = EmpiricalWeightsStore.readProfile(
        TileReview.resolveEffectPath(dir, f),
      )?.scene;
      var shootOn = on;
      var usedCutoutForShoot = false;
      if (!whole &&
          alone == 0 &&
          !moving &&
          empScene == 'shape' &&
          cutout > 0 &&
          on != cutout) {
        m.say(thing, 'fx', 'none');
        lay(false, road: true, only: cutout);
        if (m.say(cutout, 'fx', f)) {
          shootOn = cutout;
          usedCutoutForShoot = true;
        } else {
          lay(moving, road: passes, only: alone);
          m.say(thing, 'fx', f);
        }
      }
      final sweeps = _sweeps(f, shootOn, profile);
      if (!moving &&
          alone == 0 &&
          !usedCutoutForShoot &&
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
              shootOn,
              knob,
              easeAlong(stops, t * t * (3 - 2 * t)),
            ); // Smoothstep, so it eases at its ends instead of hitting them.
          }
        },
      );
      if (whole) m.say(0, 'script', 'none');
      if (usedCutoutForShoot) {
        m.say(cutout, 'fx', 'none');
      } else if (onIt) {
        m.say(thing, 'fx', 'none');
      }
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
        // Re-read weights and best/held so freshly probed Layer-2 empirical
        // recipes immediately drive the 16-frame PV tile sweep and gates.
        weights = TileReview.weighed(
          dir,
          f,
        ),
        time = p.time,
        chosen = p.chosen ?? TileReview.best(dir, f),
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

  /// Runs Layer-2 empirical probing on the current stage layout and, when the
  /// Coverage Gate rejects a static opaque photo (e.g. alpha-cutout splitters
  /// or frame-history motion trails), automatically falls back to the studio's
  /// transparent [cutout] and moving [card] (with multi-frame history warmup)
  /// before restoring the original layout and effect attachment.
  Map<String, double>? probeEmpiricalAdaptive(
    String file,
    int on, {
    bool isScreen = false,
    bool moving = false,
    bool passes = false,
    int alone = 0,
    int maxProbes = 10,
    bool force = false,
  }) {
    final resolved = TileReview.resolveEffectPath(dir, file);
    if (!force && EmpiricalWeightsStore.read(resolved) != null) return null;

    final direct = probeEmpiricalWeights(
      m,
      on,
      dir,
      file,
      folder,
      own: own,
      maxProbes: maxProbes,
      force: force,
      warmupFrames: moving,
    );
    if (direct != null || isScreen) return direct;

    // Detach from the original layer before testing alternate sample scenes.
    m.say(on, 'fx', 'none');
    Map<String, double>? result;
    try {
      // Fallback A: transparent alpha cutout for silhouette/outline/splitter effects.
      if (cutout > 0 && on != cutout) {
        lay(false, only: cutout);
        if (m.say(cutout, 'fx', file)) {
          result = probeEmpiricalWeights(
            m,
            cutout,
            dir,
            file,
            folder,
            own: own,
            maxProbes: maxProbes,
            force: force,
            scene: 'shape',
          );
          m.say(cutout, 'fx', 'none');
        }
      }
      // Fallback B: moving video clip (object-local motion) or moving card with
      // multi-frame history warmup for trail/echo/temporal effects.
      final motionLayer = film > 0 ? film : card;
      if (result == null && on != motionLayer) {
        if (motionLayer == film) {
          lay(false, only: film);
        } else {
          lay(true);
        }
        if (m.say(motionLayer, 'fx', file)) {
          result = probeEmpiricalWeights(
            m,
            motionLayer,
            dir,
            file,
            folder,
            own: own,
            maxProbes: maxProbes,
            force: force,
            warmupFrames: true,
            scene: 'motion',
          );
          m.say(motionLayer, 'fx', 'none');
        }
      }
    } finally {
      lay(moving, road: passes, only: alone);
      m.say(on, 'fx', file);
    }
    return result;
  }

  /// Layer-2 empirical rigid-invariant probe for an effect already applied on
  /// layer [on]. Combines:
  ///   - Rigid- and cyclic-invariant visual sensitivity ([measurePvSensitivity])
  ///   - Mini Morris 2-trajectory probing (unlocks gated child knobs behind a
  ///     default-OFF toggle or default-0 master knob)
  ///   - Design-Galleries MMR dispersion on 16-D visual signatures
  /// Persists calibrated weights to [EmpiricalWeightsStore] keyed by mtime.
  static Map<String, double>? probeEmpiricalWeights(
    Motolii m,
    int on,
    String dir,
    String file,
    String folder, {
    Set<String> own = const {},
    int maxProbes = 10,
    bool force = false,
    bool warmupFrames = false,
    String scene = '',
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

    // Group RGB `_x/_y/_z` color triplets into a single candidate per color,
    // and track 2D point pairs (`_x`/`_y` without `_z`) so spatial anchors
    // (center/position/offset) are damped relative to creative intensity knobs.
    final colorParts = <String>{};
    final colorBases = <String>{};
    final pointAxes = <String>{};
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
        if (knobSet.contains('${base}_y') && !knobSet.contains('${base}_z')) {
          pointAxes.add(raw);
          pointAxes.add('${base.substring(prefix.length)}_y');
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

    candidates.sort((a, b) => b.$4.compareTo(a.$4));
    // For large effects/plugins (>16 knobs, e.g. 65-param .mod2 DLLs), use
    // stratified group/prefix round-robin sampling so deep feature groups get
    // measured instead of only probing the first 10 declared parameters.
    final isLargeEffect = candidates.length > 16;
    final budget = isLargeEffect
        ? math.min(18, math.max(maxProbes, 18))
        : math.min(maxProbes, candidates.length);
    final toProbe = <(String full, String raw, bool isColor, double prior)>[];
    if (!isLargeEffect) {
      toProbe.addAll(candidates.take(budget));
    } else {
      final keepHead = math.min(6, budget);
      toProbe.addAll(candidates.take(keepHead));
      final picked = {for (final c in toProbe) c.$1};
      final buckets =
          <
            String,
            List<(String full, String raw, bool isColor, double prior)>
          >{};
      for (final c in candidates.skip(keepHead)) {
        final parts = c.$2
            .toLowerCase()
            .split('_')
            .where((p) => p.isNotEmpty && p != 'param')
            .toList();
        final fold = m.shown(c.$1)?.fold;
        final key = (fold != null && fold.isNotEmpty)
            ? 'fold:$fold'
            : (parts.isNotEmpty ? parts.first : c.$2);
        (buckets[key] ??= []).add(c);
      }
      var added = true;
      var round = 0;
      while (toProbe.length < budget && added) {
        added = false;
        for (final list in buckets.values) {
          if (round < list.length && toProbe.length < budget) {
            final c = list[round];
            if (picked.add(c.$1)) {
              toProbe.add(c);
              added = true;
            }
          }
        }
        round++;
      }
    }

    final basePath = '$folder/emp_base.png';
    final probePath = '$folder/emp_probe.png';
    final warmPath = '$folder/emp_warm.png';

    Rgba64? captureFrame(String outPath) {
      if (warmupFrames) {
        final start = math.max(0, tileStill - 3);
        for (var idx = start; idx < tileStill; idx++) {
          if (!m.at(tileMoments[idx]) || !m.still(warmPath)) return null;
        }
      }
      if (!m.at(tileMoments[tileStill]) || !m.still(outPath)) return null;
      return decodePngToRgba64(readBytes(outPath));
    }

    bool isToggleKnob(
      String full,
      String raw,
      double low,
      double high,
      double from,
    ) {
      final sh = m.shown(full);
      return sh?.look == 'onoff' ||
          (low == 0 &&
              high == 1 &&
              (from == 0 || from == 1) &&
              raw.startsWith('check'));
    }

    ProbeEffect? probeOne(
      Rgba64 refImg,
      String full,
      String raw,
      bool isColor,
      Set<String> toggleKeys,
      Set<String> seedKeys, {
      bool singleStep = false,
    }) {
      if (isColor) {
        final ox = m.value(on, '${full}_x', 0);
        final oy = m.value(on, '${full}_y', 0);
        final oz = m.value(on, '${full}_z', 0);
        if (ox == null || oy == null || oz == null) return null;
        final nearRed = ox > 0.65 && oy < 0.4 && oz < 0.4;
        m.set(on, '${full}_x', nearRed ? 0.12 : 0.95);
        m.set(on, '${full}_y', nearRed ? 0.85 : 0.22);
        m.set(on, '${full}_z', nearRed ? 0.95 : 0.15);
        final img = captureFrame(probePath);
        m.set(on, '${full}_x', ox);
        m.set(on, '${full}_y', oy);
        m.set(on, '${full}_z', oz);
        return img == null ? null : measurePvSensitivity(refImg, img);
      }

      final words = m.words(on, full);
      if (words.length >= 2) {
        final orig = m.word(on, full);
        final next = words.firstWhere((w) => w != orig, orElse: () => words[1]);
        m.say(on, full, next);
        final img = captureFrame(probePath);
        if (orig.isNotEmpty) m.say(on, full, orig);
        return img == null
            ? null
            : measurePvSensitivity(
                refImg,
                img,
                isBinaryChoice: words.length == 2,
              );
      }

      final range = m.range(on, full);
      final from = m.value(on, full, 0);
      if (range == null || from == null) return null;
      final sh = m.shown(full);
      final (low, high) = sh != null && sh.high > sh.low
          ? (sh.low, sh.high)
          : range;
      if ((high - low).abs() < 1e-6) return null;
      final isToggle = isToggleKnob(full, raw, low, high, from);
      if (isToggle) toggleKeys.add(raw);
      if (isToggle) {
        m.set(on, full, from > 0.5 ? 0.0 : 1.0);
        final img = captureFrame(probePath);
        m.set(on, full, from);
        return img == null
            ? null
            : measurePvSensitivity(refImg, img, isToggle: true);
      }
      final isSeed =
          sh?.look == 'seed' || seedLabel(sh?.label ?? '') || seedLabel(raw);
      if (isSeed) seedKeys.add(raw);

      // Asymmetric positive-tail multipliers (e.g. scale [0.05..10] def 1) stay
      // well inside the frame (`shrink` and modest `mildGrow`) and average both
      // directions so pure uniform scale cannot spike from edge clipping.
      // Normal/asymptotic knobs (e.g. jpeg_quality [1..100] def 80, distortion1)
      // sweep deep (0.92) to expose their full visual signature.
      final asymmetricScale =
          low >= 0 &&
          from > low &&
          high > from &&
          (high - from) > 3.0 * (from - low);
      final List<double> targets;
      if (asymmetricScale) {
        final shrink = low + (from - low) * 0.48;
        final mildGrow = math.min(high, from + (from - low) * 0.45);
        targets = singleStep || warmupFrames ? [shrink] : [shrink, mildGrow];
      } else {
        final far = (high - from).abs() >= (from - low).abs() ? high : low;
        targets = singleStep || warmupFrames
            ? [from + (far - from) * 0.78]
            : [from + (far - from) * 0.38, from + (far - from) * 0.92];
      }
      ProbeEffect? best;
      var sumScore = 0.0;
      var hitCount = 0;
      final isPointAxis = pointAxes.contains(raw);
      for (final target in targets) {
        m.set(on, full, target);
        final img = captureFrame(probePath);
        if (img != null) {
          final eff = measurePvSensitivity(
            refImg,
            img,
            isSeed: isSeed,
            isPointAxis: isPointAxis,
          );
          sumScore += eff.score;
          hitCount++;
          if (best == null || eff.score > best.score) best = eff;
        }
      }
      m.set(on, full, from);
      if (best != null && asymmetricScale && hitCount == 2) {
        return ProbeEffect(
          score: sumScore * 0.5,
          signature: best.signature,
          macroNonRigid: best.macroNonRigid,
          nonRigid: best.nonRigid,
          dOri: best.dOri,
          dColor: best.dColor,
          dHfSigned: best.dHfSigned,
        );
      }
      return best;
    }

    final baseImg = captureFrame(basePath);
    if (existsFile(basePath)) deleteFile(basePath);
    if (baseImg == null) return null;

    final rawScores = <String, double>{};
    final effectsByRaw = <String, ProbeEffect>{};
    final sweepRanges = <String, (double from, double to)>{};
    final signatures = <String, Float64List>{};
    final toggleKeys = <String>{};
    final seedKeys = <String>{};

    void recordRange(String full, String raw) {
      if (sweepRanges.containsKey(raw)) return;
      final range = m.range(on, full);
      final from = m.value(on, full, 0);
      if (range == null || from == null) return;
      final sh = m.shown(full);
      final (lo, hi) = sh != null && sh.high > sh.low
          ? (sh.low, sh.high)
          : range;
      if ((hi - lo).abs() < 1e-6) return;
      final isAngle = sh?.look == 'angle' || (lo <= -360 && hi >= 360);
      final double to;
      if (isAngle) {
        to = (from + 180.0).clamp(lo, hi);
      } else if (lo >= 0 &&
          from > lo &&
          hi > from &&
          (hi - from) > 3 * (from - lo)) {
        to = math.min(hi, from + (from - lo) * 0.75);
      } else {
        final far = (hi - from).abs() >= (from - lo).abs() ? hi : lo;
        to = from + (far - from) * 0.72;
      }
      sweepRanges[raw] = (from, to);
    }

    // Trajectory 1: probe around the default operating point (single-step on
    // large >16-knob plugins to keep stratified 18-knob probing fast).
    var activePass1 = 0;
    for (final (full, raw, isColor, _) in toProbe) {
      final eff = probeOne(
        baseImg,
        full,
        raw,
        isColor,
        toggleKeys,
        seedKeys,
        singleStep: isLargeEffect,
      );
      if (eff != null) {
        rawScores[raw] = eff.score;
        effectsByRaw[raw] = eff;
        signatures[raw] = eff.signature;
        if (!isColor &&
            !toggleKeys.contains(raw) &&
            !seedKeys.contains(raw) &&
            m.words(on, full).isEmpty) {
          recordRange(full, raw);
        }
        if (!toggleKeys.contains(raw) &&
            !seedKeys.contains(raw) &&
            eff.score > 0.025) {
          activePass1++;
        }
      }
    }

    // Trajectory 2 (Mini Morris): when Pass 1 hits a gated wall (many dormant
    // knobs), find an activating gate (a default-OFF toggle or default-0 master
    // knob) and re-probe up to 6 dormant candidates from that active point.
    final unlockedGateRaw = <String, double>{};
    final gatedChildren = <String>{};
    final dormant = [
      for (final c in toProbe)
        if (!toggleKeys.contains(c.$2) &&
            !seedKeys.contains(c.$2) &&
            (rawScores[c.$2] ?? 0.0) < 0.015)
          c,
    ];
    if (dormant.length >= 2 &&
        (activePass1 < 2 || dormant.length * 3 >= toProbe.length)) {
      (
        String full,
        String raw,
        double orig,
        double activeVal,
        double gateScore,
      )?
      gate;

      // Priority 1: any default-OFF toggle (including ones just outside top-N
      // that share a prefix with dormant knobs, e.g. binary_glitch_enable).
      final dormantPrefixes = {
        for (final d in dormant)
          if (d.$2.contains('_')) d.$2.split('_').first.toLowerCase(),
      };
      final toggleCandidates = <(String full, String raw, bool prefMatch)>[];
      for (final c in candidates) {
        if (c.$3) continue;
        final range = m.range(on, c.$1);
        final from = m.value(on, c.$1, 0);
        if (range == null || from == null) continue;
        final sh = m.shown(c.$1);
        final (lo, hi) = sh != null && sh.high > sh.low
            ? (sh.low, sh.high)
            : range;
        if (isToggleKnob(c.$1, c.$2, lo, hi, from) && from < 0.5) {
          final pref = c.$2.contains('_')
              ? c.$2.split('_').first.toLowerCase()
              : '';
          toggleCandidates.add((
            c.$1,
            c.$2,
            pref.isNotEmpty && dormantPrefixes.contains(pref),
          ));
        }
      }
      toggleCandidates.sort((a, b) => (b.$3 ? 1 : 0).compareTo(a.$3 ? 1 : 0));
      // When nothing at all responded in Pass 1 (activePass1 == 0), only unlock
      // a toggle that structurally belongs to the dormant knob group (shared
      // prefix, e.g. `binary_glitch_enable` -> `binary_*`) so unrelated preview
      // switches (e.g. `visualize_parts`) do not mask a cutout/motion scene.
      final filteredToggles = activePass1 == 0
          ? toggleCandidates.where((t) => t.$3).toList()
          : toggleCandidates;
      for (final (full, raw, _) in filteredToggles.take(3)) {
        double score;
        if (rawScores.containsKey(raw)) {
          score = rawScores[raw]!;
        } else {
          final eff = probeOne(baseImg, full, raw, false, toggleKeys, seedKeys);
          score = eff?.score ?? 0.0;
          if (eff != null) {
            rawScores[raw] = eff.score;
            effectsByRaw[raw] = eff;
            signatures[raw] = eff.signature;
          }
        }
        if (score > 0.04 && (gate == null || score > gate.$5)) {
          gate = (full, raw, 0.0, 1.0, score);
        }
      }

      // Priority 2: active default-zero continuous knob (e.g. strength = 0).
      if (gate == null) {
        for (final c in toProbe) {
          if (c.$3 || toggleKeys.contains(c.$2) || seedKeys.contains(c.$2)) {
            continue;
          }
          final sc = rawScores[c.$2] ?? 0.0;
          if (sc <= 0.08) continue;
          final range = m.range(on, c.$1);
          final from = m.value(on, c.$1, 0);
          if (range == null || from == null) continue;
          final sh = m.shown(c.$1);
          final (lo, hi) = sh != null && sh.high > sh.low
              ? (sh.low, sh.high)
              : range;
          if (lo >= 0 && (from - lo).abs() < 1e-5 && hi > lo) {
            final active = lo + (hi - lo) * 0.55;
            if (gate == null || sc > gate.$5) {
              gate = (c.$1, c.$2, from, active, sc);
            }
          }
        }
      }

      if (gate != null) {
        m.set(on, gate.$1, gate.$4);
        final activeBase = captureFrame(basePath);
        if (existsFile(basePath)) deleteFile(basePath);
        if (activeBase != null) {
          for (final (full, raw, isColor, _) in dormant.take(6)) {
            if (full == gate.$1) continue;
            final eff = probeOne(
              activeBase,
              full,
              raw,
              isColor,
              toggleKeys,
              seedKeys,
              singleStep: true,
            );
            if (eff != null && eff.score > 0.015) {
              // Gated child knobs get 0.72 factor so always-on heroes keep lead.
              rawScores[raw] = eff.score * 0.72;
              effectsByRaw[raw] = eff;
              signatures[raw] = eff.signature;
              gatedChildren.add(raw);
              if (!isColor && m.words(on, full).isEmpty) {
                recordRange(full, raw);
              }
            }
          }
          if (gatedChildren.isNotEmpty) {
            unlockedGateRaw[gate.$2] = gate.$4;
          }
        }
        m.set(on, gate.$1, gate.$3);
      }
    }

    if (existsFile(probePath)) deleteFile(probePath);
    if (existsFile(warmPath)) deleteFile(warmPath);

    final calibrated = calibrateEmpiricalWeights(
      rawScores,
      staticPrior: staticPrior,
      colorBases: colorBases,
      toggleKeys: toggleKeys,
      seedKeys: seedKeys,
      signatures: signatures,
    );
    if (calibrated.isEmpty) return null;

    // Pick the top continuous showcase knob for PV tile sweeping & hover scrub.
    (String, double, double)? bestKnob;
    final rankedNumeric = [
      for (final MapEntry(:key, :value) in calibrated.entries)
        if (value > 0 && sweepRanges.containsKey(key)) (key, value),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    if (rankedNumeric.isNotEmpty) {
      final topRaw = rankedNumeric.first.$1;
      final r = sweepRanges[topRaw]!;
      bestKnob = (topRaw, r.$1, r.$2);
    }

    // Only persist the Mini Morris gate when the chosen PV hero actually relies
    // on it (so always-on heroes do not needlessly flip unrelated toggles).
    final heldKnobs = (bestKnob != null && gatedChildren.contains(bestKnob.$1))
        ? unlockedGateRaw
        : const <String, double>{};

    // Infer 0..2 automatic visual-behavior tags from the top active probes.
    final topEffects = [
      for (final MapEntry(:key)
          in (rawScores.entries.toList()
                ..sort((a, b) => b.value.compareTo(a.value)))
              .take(4))
        if (!toggleKeys.contains(key) && effectsByRaw[key] != null)
          effectsByRaw[key]!,
    ];
    final visualTags = inferVisualTags(topEffects, scene: scene);

    EmpiricalWeightsStore.saveProfile(
      resolved,
      EmpiricalEffectProfile(
        weights: calibrated,
        bestKnob: bestKnob,
        heldKnobs: heldKnobs,
        scene: scene,
        visualTags: visualTags,
      ),
    );
    return calibrated;
  }
}
