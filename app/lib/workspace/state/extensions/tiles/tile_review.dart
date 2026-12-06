// What the reviewer recorded about each effect, read from app/assets/effect_parameter_weights.json: how much each parameter shows the effect,
// what the tile moves, what it holds still, and what the sample lacks for the effect to show. EffectTiles draws the tiles by it.
import 'dart:convert';

import 'package:motolii/bridge/engine_paths.dart'
    show motoliiDir, motoliiShelves;
import 'package:motolii/storage/shelf/empirical_weights_store.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show folderAbove, readJsonFile;
import 'package:motolii/workspace/state/extensions/tiles/param_weight_analyzer.dart';

abstract final class TileReview {
  /// Resolves a shelf-relative or absolute effect path [file] against [dir].
  static String resolveEffectPath(String dir, String file) {
    if (file.startsWith('/')) return file;
    final effectiveDir = dir.isNotEmpty ? dir : motoliiDir;
    final repoRoot = folderAbove(effectiveDir);
    return '$repoRoot/shelves/$file';
  }

  /// True when [file] already has at least one positive reviewed parameter
  /// weight in `app/assets/effect_parameter_weights.json`.
  static bool hasReviewedPositive(String dir, String file) {
    for (final MapEntry(key: k, value: w) in entry(dir, file).entries) {
      if (k != '_time' && w is num && w > 0) return true;
    }
    return false;
  }

  /// How much moving each parameter of [file] alone shows its effect, 0 to 10.
  /// Unified 4-tier priority:
  ///   1. Explicit author `@weight(N)` annotations in source (always wins)
  ///   2. Layer-2 empirical visual sensitivity cache ([EmpiricalWeightsStore])
  ///   3. Reviewed static weights in `app/assets/effect_parameter_weights.json`
  ///   4. Layer-1 pure-structure static analysis ([ParamWeightAnalyzer])
  static Map<String, double> weighed(String dir, String file) {
    final stem = _stem(file);
    final raw = entry(dir, file);
    final reviewed = <String, double>{};
    double? timeWeight;
    var hasPositiveParam = false;
    for (final MapEntry(key: k, value: w) in raw.entries) {
      if (w is! num) continue;
      final d = w.toDouble();
      if (k == '_time') {
        timeWeight = d;
        continue;
      }
      if (d > 0) hasPositiveParam = true;
      reviewed['js_${stem}_$k'] = d;
      // Legacy AviUtl weights used _r/_g/_b; mirror to _x/_y/_z for native color pickers.
      if (k.length > 2 && k[k.length - 2] == '_') {
        final axis = switch (k[k.length - 1]) {
          'r' => 'x',
          'g' => 'y',
          'b' => 'z',
          _ => null,
        };
        if (axis != null) {
          final base = k.substring(0, k.length - 2);
          reviewed.putIfAbsent('js_${stem}_${base}_$axis', () => d);
        }
      }
    }

    final resolved = resolveEffectPath(dir, file);
    final explicit = ParamWeightAnalyzer.explicitWeightsOf(resolved);
    final empirical = EmpiricalWeightsStore.read(resolved);
    final analyzed = ParamWeightAnalyzer.analyzeFile(resolved);

    final out = <String, double>{'_time': ?timeWeight};
    if (empirical != null && empirical.isNotEmpty) {
      for (final MapEntry(key: k, value: w) in analyzed.entries) {
        out['js_${stem}_$k'] = w;
      }
      for (final MapEntry(key: k, value: w) in empirical.entries) {
        out['js_${stem}_$k'] = w;
      }
    } else if (hasPositiveParam) {
      out.addAll(reviewed);
      // Supplement any newly added parameters missing from the reviewed JSON
      // while keeping all reviewed parameter weights intact.
      for (final MapEntry(key: k, value: w) in analyzed.entries) {
        out.putIfAbsent('js_${stem}_$k', () => w);
      }
    } else if (analyzed.isNotEmpty) {
      for (final MapEntry(key: k, value: w) in analyzed.entries) {
        out['js_${stem}_$k'] = w;
      }
    } else {
      out.addAll(reviewed);
    }

    // Author's explicit `@weight(N)` always overrides automatic layers.
    for (final MapEntry(key: k, value: w) in explicit.entries) {
      out['js_${stem}_$k'] = w;
    }
    return out;
  }

  /// What the tile moves to show [file] best, as chosen by someone who tried each parameter on the sample (`_best` of the same entry)
  /// or empirically discovered by Layer 2 ([EmpiricalEffectProfile.bestKnob]):
  /// a parameter by the engine's name with the values it goes from and to, or ('_time', 0, 0) to let it run. Null when none was chosen.
  static (String, double, double)? best(String dir, String file) {
    final stem = _stem(file);
    switch (entry(dir, file)['_best']) {
      case '_time':
        return ('_time', 0, 0);
      case [final String k, final num from, final num to]:
        return ('js_${stem}_$k', from.toDouble(), to.toDouble());
      default:
        final emp = EmpiricalWeightsStore.readProfile(
          resolveEffectPath(dir, file),
        );
        if (emp?.bestKnob case (final k, final from, final to)) {
          return ('js_${stem}_$k', from, to);
        }
        return null;
    }
  }

  /// The parameters the tile holds fixed while it moves the chosen one, set by hand (`_set` of the same entry)
  /// or discovered as a required gate by Layer-2 Mini Morris probing, by the engine's names.
  static Map<String, double> held(String dir, String file) {
    final stem = _stem(file);
    if (entry(dir, file)['_set'] case final Map<String, dynamic> set) {
      return {
        for (final MapEntry(:key, :value) in set.entries)
          if (value is num) 'js_${stem}_$key': value.toDouble(),
      };
    }
    final emp = EmpiricalWeightsStore.readProfile(resolveEffectPath(dir, file));
    if (emp == null || emp.heldKnobs.isEmpty) return const {};
    return {
      for (final MapEntry(:key, :value) in emp.heldKnobs.entries)
        'js_${stem}_$key': value,
    };
  }

  /// Raw (unprefixed) gate knobs discovered by Layer 2 for [file] (e.g. `{'binary_glitch_enable': 1.0}`).
  static Map<String, double> heldRaw(String dir, String file) =>
      EmpiricalWeightsStore.readProfile(resolveEffectPath(dir, file))
          ?.heldKnobs ??
      const {};

  /// Auto-classified visual-behavior tags (`blur`, `glitch`, `warp`, `color`,
  /// `edge`, `motion`) cached by Layer 2 for [file].
  static List<String> visualTags(String dir, String file) =>
      EmpiricalWeightsStore.readProfile(resolveEffectPath(dir, file))
          ?.visualTags ??
      const [];

  /// What the sample lacks for [file] to show, as the reviewer put it (`_needs`: text, picture, sound, motion, chain, path, shape, behind),
  /// or auto-detected by Layer 2 (`shape` / `motion`).
  static String needs(String dir, String file) {
    if (entry(dir, file)['_needs'] case final String w when w.isNotEmpty) {
      return w;
    }
    return EmpiricalWeightsStore.readProfile(resolveEffectPath(dir, file))
            ?.scene ??
        '';
  }

  /// What the engine said when [file] stopped as the reviewer applied it (`_said`: the "stops:" message in engine/community/aviutl/aviutl_fx.h,
  /// such as a .mod2 it needs, a call not supported yet, or one AviUtl2 does not have). '' when none. A tile that shows nothing says why under the shelf.
  static String stopped(String file) =>
      switch (entry(motoliiDir, file)['_said']) {
        final String w => w,
        _ => '',
      };

  /// What the sample lacks for [file] in the reviewer's words (`_lacks`, for example "a PSD with layers"). '' when nothing. Shown under the shelf
  /// beside the one word of [needs], so a tile that shows nothing says what to give it, not only that something is missing.
  static String lacks(String file) =>
      switch (entry(motoliiDir, file)['_lacks']) {
        final String w => w,
        _ => '',
      };

  /// The label of a tile that shows nothing, so the sample is not passed off as the effect. It names what the sample lacks, as the reviewer put it.
  /// A reviewed effect that lacks nothing (or only text, which its tile is drawn on) is one the engine cannot draw yet, as an AviUtl2 script stops
  /// on a call not supported yet (aviutl_fx.h's "not yet"). An effect that was not reviewed (the user's own) gets NO CHANGE.
  static String sameTag(String file) =>
      switch (entry(motoliiDir, file).containsKey('_stops')
      ? ''
      : needs(motoliiDir, file)) {
        // An effect seen to stop: what it lacks is not the reason.
        'picture' => 'FOR 2 LAYERS',
        'sound' => 'FOR SOUND',
        'motion' => 'FOR VIDEO',
        'chain' => 'PART OF A SET',
        'shape' => 'FOR CUT-OUTS',
        'behind' => 'NEEDS BACKDROP',
        'path' => 'FOR PATHS',
        'input' => 'NEEDS INPUT', // Something the sample lacks that none of the words above covers; [lacks] says what.
        _ when looked(motoliiDir, file) => 'UNSUPPORTED',
        _ => 'NO CHANGE',
      };

  /// Whether [file] was reviewed (it has an entry in the weights file). A reviewed tile that shows nothing and lacks nothing is one the engine cannot draw yet.
  static bool looked(String dir, String file) =>
      entry(dir, file).containsKey('_best') ||
      entry(dir, file).containsKey('_needs') ||
      entry(dir, file).containsKey('_why');

  static Map<String, dynamic> entry(String dir, String file) {
    final effectiveDir = dir.isNotEmpty ? dir : motoliiDir;
    final repoRoot = folderAbove(effectiveDir);
    final shelves = '$repoRoot/shelves';
    final all = (_weightsByRoot[repoRoot] ??= switch (readJsonFile(
      '$repoRoot/app/assets/effect_parameter_weights.json',
    )) {
      final Map<String, dynamic> weights => weights,
      _ => const <String, dynamic>{},
    });
    final key = file.startsWith('$shelves/')
        ? file.substring(shelves.length + 1)
        : (file.startsWith('$motoliiShelves/')
              ? file.substring(motoliiShelves.length + 1)
              : file);
    final hit = all[key];
    return hit is Map<String, dynamic> ? hit : const {};
  }

  /// A file's stem as parameter names spell it (`js_<stem>_<knob>`, see doc_screen_knob).
  static String knobStem(String file) => _stem(file);

  static String _stem(String file) => String.fromCharCodes([
    // Byte by byte like the engine's std::isalnum, so ライ becomes ______.
    for (final b in utf8.encode(
      file.split('/').last.replaceFirst(RegExp(r'\.[^.]*$'), ''),
    ))
      (b >= 48 && b <= 57) ||
              (b >= 65 && b <= 90) ||
              (b >= 97 && b <= 122) ||
              b == 95
          ? b
          : 95,
  ]);

  static final Map<String, Map<String, dynamic>> _weightsByRoot = {};

  /// What a tile is told when it is drawn (saved beside it as .tells): the weights it goes by, what it moves and what it
  /// lacks. A tile whose entry was weighed or reviewed again since is drawn again.
  static String tells(String dir, String file) {
    final e = entry(dir, file);
    final need = e['_needs'];
    final w = <String, Object?>{
      for (final MapEntry(:key, :value) in e.entries)
        if (key != '_why') key: value,
      // Trigger redraw only for tiles that benefit from the cutout PNG, motion MP4,
      // and auto-bound 2nd picture/sound inputs added to TileStage/TileStudio.
      if (const {'shape', 'picture', 'motion', 'sound'}.contains(need))
        '_samples': 2,
    };
    return w.isEmpty ? '' : jsonEncode(w);
  }
}
