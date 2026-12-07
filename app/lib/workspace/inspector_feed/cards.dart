// The inspector's cards, built from what the engine reports for a layer: its cards, and the range and look of each value.
import 'dart:math' as math;

import 'package:motolii/workspace/state/extensions/tiles/param_weight_analyzer.dart';
import 'package:motolii/workspace/state/extensions/tiles/tile_review.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/host_cards.dart' show hostCards;
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/workspace/state/document/engine_access.dart';
import 'package:motolii/workspace/state/inspector/inspector_reads.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show soundLayer;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord, layerWords;
import 'package:motolii/workspace/state/workspace_controller.dart';

export 'package:motolii/workspace/state/inspector/inspector_reads.dart'
    show isEndImageParam;

/// The cards the engine shows for a layer's values beyond the sample's (motolii_cards), each written as a Params struct
/// the way effects are: a number gets its range and current value, a word gets the list of words it may take.
/// The values named in code are the exceptions in state/inspector/inspector_values_service.dart (`_onCard`, `writeNumbers`): position, scale, rotation and
/// opacity as the stage shows them, `speed`, and the other layer a value may point at.
List<CardDeclaration>? valueCards(
  WorkspaceController ws,
  int? id, {
  InspectorCardCache? cache,
}) {
  // With nothing selected the cards belong to the stage itself, layer 0.
  final t = id ?? 0;
  if (!projectOpen(ws)) return null;
  if (cache == null) return _makeCards(ws, t);
  // The cards are rebuilt only when the set of cards, their values or the layers they may name change.
  // Ending a drag changes none of these, and the numbers on the cards come from layerTransform.
  // The inspector takes a card's current value (its @default) only when it builds the cards anew.
  final shape =
      '${layerCardsOf(ws, t)}|${soundLayer(ws, t)}|${(layerValue(ws, t, 'clip', 0) ?? 0) > .5}|${ws.layers.map((l) => l.name).join(',')}';
  final project = openProjectToken(ws);
  if (cache.lookup(t, shape, project) case final hit?) {
    return hit;
  }
  final cards = _makeCards(ws, t);
  cache.store(t, shape, cards, project);
  return cards;
}

/// The weight of the value [n] in [weights], which are keyed `js_<stem>_<knob>`: the engine puts the ID of the one use
/// of an effect in front of its values ("a1b2c3:js_blur_size"), and every use of a file weighs the same.
double? weightOf(Map<String, double> weights, String n) =>
    weights[n.replaceFirst(_useId, '')];

String _choiceLabel(String baseName, String word) {
  if (baseName == 'effect_mask') {
    return switch (word) {
      'auto' => 'Auto',
      'none' => 'None',
      'self' => 'This Object',
      'below' => 'Layer Below',
      'layer' => 'Layer',
      'field' => 'Field Bus',
      _ => word,
    };
  }
  if (baseName == 'effect_mask_apply') {
    return switch (word) {
      'mask' => 'Clip Result',
      'lift' => 'Vary Strength',
      _ => word,
    };
  }
  if (baseName == 'effect_mask_mode') {
    return switch (word) {
      'smooth' => 'Smooth',
      'solid' => 'Solid',
      'quantum' => 'Quantum',
      'ising' => 'Ising',
      'cell' => 'Cell',
      _ => word,
    };
  }
  if (baseName == 'temporal_mode') {
    return switch (word) {
      'none' => 'Off',
      'feedback' => 'Feedback',
      'slitscan' => 'Slitscan',
      'datamosh' => 'Datamosh',
      _ => word,
    };
  }
  if (baseName == 'temporal_seek') {
    return switch (word) {
      'reset' => 'Reset',
      'keep' => 'Keep',
      _ => word,
    };
  }
  if (baseName == 'deposit_mode') {
    return switch (word) {
      'add' => 'Add',
      'max' => 'Max',
      'replace' => 'Replace',
      'alpha' => 'Alpha',
      _ => word,
    };
  }
  if (baseName == 'deposit_semantics') {
    return switch (word) {
      'srgb' => 'sRGB',
      'linear' => 'Linear',
      'data' => 'Data',
      _ => word,
    };
  }
  if (baseName == 'depth_composite') {
    return switch (word) {
      'z_merge' => 'Z-Merge',
      'layer' => 'Layer Stack',
      _ => word,
    };
  }
  if (baseName == 'shading') {
    return switch (word) {
      'shadow_catcher' => 'Shadow Catcher',
      'holdout' => 'Holdout',
      'filament_glass' => 'Thin Glass',
      _ => word,
    };
  }
  if (baseName == 'effect_output') {
    return switch (word) {
      'effect' => 'Effect',
      'luma_mask' => 'Luma Mask',
      'alpha_mask' => 'Alpha Mask',
      'key_black' => 'Key Black',
      _ => word,
    };
  }
  if (baseName == 'effect_blend') {
    return switch (word) {
      'normal' => 'Normal',
      'add' => 'Add',
      'screen' => 'Screen',
      'multiply' => 'Multiply',
      'overlay' => 'Overlay',
      _ => word,
    };
  }
  // AviUtl2 --select@ encodes internal spaces as U+00A0 inside space-delimited words.
  return word.replaceAll('\u00A0', ' ');
}

final _useId = RegExp(r'^[0-9a-f]{6}:');

/// Maximum ungrouped script parameters kept visible before folding the rest into Advanced.
const autoHeroLimit = 4;

/// Splits a card's visible [plain] parameter names into `(heroes, autoAdvanced)`.
/// Built-in host cards, cards that already declare explicit folds, non-script cards,
/// and cards with <= [autoHeroLimit] parameters are left untouched.
(List<String>, List<String>) splitCardParams({
  required String title,
  required List<String> plain,
  required bool hasExplicitFolds,
  required Map<String, double> weights,
  String Function(String)? labelOf,
}) {
  if (hostCards.containsKey(title) ||
      hasExplicitFolds ||
      plain.length <= autoHeroLimit ||
      !plain.any((n) => n.startsWith('js_') || _useId.hasMatch(n))) {
    return (plain, const []);
  }
  final indexed = [
    for (final (i, n) in plain.indexed)
      (
        name: n,
        index: i,
        weight: weightOf(weights, n) ?? -1.0,
        rep: ParamWeightAnalyzer.isRepresentativeName(labelOf?.call(n) ?? n)
            ? 1
            : 0,
      ),
  ];
  indexed.sort((a, b) {
    final w = b.weight.compareTo(a.weight);
    if (w != 0) return w;
    final r = b.rep.compareTo(a.rep);
    if (r != 0) return r;
    return a.index.compareTo(b.index);
  });
  final heroSet = {for (final item in indexed.take(autoHeroLimit)) item.name};
  return (
    [
      for (final n in plain)
        if (heroSet.contains(n)) n,
    ],
    [
      for (final n in plain)
        if (!heroSet.contains(n)) n,
    ],
  );
}

/// Signals live [InspectorCardCache] instances to drop cached [CardDeclaration]
/// lists so open Inspector cards pick up fresh Layer-2 parameter weights after background probing.
void invalidateCardCache() => _cardCacheEpoch++;

int _cardCacheEpoch = 0;

/// Bounded per-pane cache of built [CardDeclaration] lists, invalidated on
/// project switch, disposal, or [invalidateCardCache].
class InspectorCardCache {
  InspectorCardCache({this.maxEntries = 64});

  final int maxEntries;
  final _entries = <int, (String, List<CardDeclaration>, Object?)>{};
  int _epoch = _cardCacheEpoch;

  List<CardDeclaration>? lookup(int layerId, String shape, Object? project) {
    if (_epoch != _cardCacheEpoch) {
      clear();
      return null;
    }
    if (_entries.isNotEmpty && !identical(_entries.values.first.$3, project)) {
      clear();
      return null;
    }
    final hit = _entries[layerId];
    if (hit != null && hit.$1 == shape && identical(hit.$3, project)) {
      return hit.$2;
    }
    return null;
  }

  void store(
    int layerId,
    String shape,
    List<CardDeclaration> cards,
    Object? project,
  ) {
    _epoch = _cardCacheEpoch;
    if (_entries.length >= maxEntries && !_entries.containsKey(layerId)) {
      _entries.remove(_entries.keys.first);
    }
    _entries[layerId] = (shape, cards, project);
  }

  void clear() {
    _entries.clear();
    _epoch = _cardCacheEpoch;
  }

  void dispose() => _entries.clear();
}

List<CardDeclaration> _makeCards(WorkspaceController ws, int t) {
  // The time of the frame on screen.
  final at = drawnTime(ws);
  // How much each parameter of the layer's effects moves its result, as the effect tiles show it.
  final weights = {
    for (final f in WorkspaceController.fxFiles(
      '${layerWord(ws, t, 'fx')} ${layerWord(ws, t, 'script')}',
    ))
      ...TileReview.weighed(shelvesFolder(), f),
  };
  String usSpelling(String s) => s
      .replaceAll('Colours', 'Colors')
      .replaceAll('Colour', 'Color')
      .replaceAll('colours', 'colors')
      .replaceAll('colour', 'color');
  Parameter field(
    String n, {
    bool advanced = false,
    String? fold,
    Map<String, double>? fallbackWeights,
  }) {
    final sh = shownFactOf(ws, n),
        shownLabel = usSpelling(
          sh?.label ??
              (n.isEmpty
                  ? ''
                  : n
                        .replaceAll('_', ' ')
                        .replaceRange(0, 1, n[0].toUpperCase())),
        ),
        weight = fallbackWeights != null
            ? weightOf(fallbackWeights, n)
            : weightOf(weights, n);
    if (sh?.look == 'thing') {
      // Another layer, listed by the names the timeline shows. Transition
      // `endImage` defaults to the live backdrop copy behind this layer (0),
      // with Transparent (-1) and explicit layers following.
      final others = otherLayers(ws, t);
      final stored = (layerValue(ws, t, n, 0) ?? 0).round();
      if (isEndImageParam(n)) {
        final opts = ['Backdrop (Auto)', 'Transparent', ...others.keys];
        final defIdx = stored < 0
            ? 1
            : stored == 0
            ? 0
            : () {
                final pos = others.values.toList().indexOf(stored);
                return pos >= 0 ? pos + 2 : 0;
              }();
        return Parameter(
          id: n,
          label: shownLabel,
          look: ParameterLook.choice,
          min: 0,
          max: opts.length - 1.0,
          def: defIdx.toDouble(),
          options: opts,
          advanced: advanced,
          fold: fold,
          weight: weight,
        );
      }
      final at = others.values.toList().indexOf(stored),
          opts = ['None', ...others.keys];
      return Parameter(
        id: n,
        label: shownLabel,
        look: ParameterLook.choice,
        min: 0,
        max: opts.length - 1.0,
        def: (at + 1).toDouble(),
        options: opts,
        advanced: advanced,
        fold: fold,
        weight: weight,
      );
    }
    if (layerWords(ws, t, n) case final words when words.isNotEmpty) {
      final baseName = n.replaceFirst(_useId, '');
      final opts = [
        for (final w in words) _choiceLabel(baseName, usSpelling(w)),
      ];
      return Parameter(
        id: n,
        label: shownLabel,
        look: ParameterLook.choice,
        min: 0,
        max: opts.length - 1.0,
        def: math.max(0, words.indexOf(layerWord(ws, t, n))).toDouble(),
        options: opts,
        advanced: advanced,
        fold: fold,
        weight: weight,
      );
    }
    if (layerRangeOf(ws, t, n) case (final lo0, final hi0)) {
      final a = shownNumber(
            ws,
            t,
            n,
            sh != null && sh.high > sh.low ? sh.low : lo0,
          ),
          b = shownNumber(
            ws,
            t,
            n,
            sh != null && sh.high > sh.low ? sh.high : hi0,
          ),
          lo = math.min(a, b),
          hi = math.max(a, b);
      // The card's range is how far the slider goes. A typed number may go as far as the engine accepts.
      final va = shownNumber(ws, t, n, lo0),
          vb = shownNumber(ws, t, n, hi0),
          vLo = math.min(va, vb),
          vHi = math.max(va, vb),
          hasValid = sh?.open != true && (vLo < lo || vHi > hi);
      final turned = sh?.look == '' && hi - lo >= 90 && angleLabel(sh!.label);
      final seeded =
          sh?.look == '' && !turned && hi - lo >= 2 && seedLabel(sh!.label);
      final inferredLook = turned
          ? 'angle'
          : seeded
          ? 'seed'
          : sh?.look;
      final look = switch (inferredLook) {
        'onoff' => ParameterLook.toggle,
        'angle' => ParameterLook.angle,
        'seed' => ParameterLook.seed,
        'count' => hi - lo <= 12 ? ParameterLook.stepper : ParameterLook.bar,
        'share' when lo >= 0 && hi <= 100 => ParameterLook.percent,
        _ => lo < 0 && hi > 0 ? ParameterLook.bipolar : ParameterLook.bar,
      };
      final whole =
          inferredLook == 'count' ||
          inferredLook == 'onoff' ||
          inferredLook == 'seed';
      final unit = turned ? '°' : sh?.unit ?? '';
      return Parameter(
        id: n,
        label: shownLabel,
        look: look,
        min: look == ParameterLook.toggle ? 0 : lo,
        max: look == ParameterLook.toggle ? 1 : hi,
        def: shownNumber(ws, t, n, layerValue(ws, t, n, at) ?? lo0),
        unit: unit,
        dec: inferDecimals(
          whole: whole,
          unit: unit,
          lo: look == ParameterLook.toggle ? 0 : lo,
          hi: look == ParameterLook.toggle ? 1 : hi,
        ),
        advanced: advanced,
        fold: fold,
        open: sh?.open == true,
        validMin: hasValid ? vLo : null,
        validMax: hasValid ? vHi : null,
        weight: weight,
      );
    }
    // Any word: colours of six digits each, taken from the Colors shelf, or numbers with one for each copy.
    return Parameter(
      id: n,
      label: shownLabel,
      look: ParameterLook.color,
      unit: const ['numbers', 'colours', 'words', 'file'].contains(sh?.look)
          ? sh!.look
          : '',
      advanced: advanced,
      fold: fold,
      weight: weight,
    );
  }

  // An ISF colour input is stored by the engine as three numbers (_x, _y, _z) plus an alpha.
  Parameter colour(
    String base, {
    bool advanced = false,
    String? fold,
    Map<String, double>? fallbackWeights,
  }) {
    final xLabel = shownFactOf(ws, '${base}_x')?.label ?? base;
    final label = xLabel.length >= 2
        ? xLabel.substring(0, xLabel.length - 2)
        : xLabel;
    return Parameter(
      id: base,
      label: label,
      look: ParameterLook.color,
      unit: 'colours',
      advanced: advanced,
      fold: fold,
      weight: fallbackWeights != null
          ? weightOf(fallbackWeights, '${base}_x')
          : weightOf(weights, '${base}_x'),
    );
  }

  return [
    for (final (title, names) in layerCardsOf(ws, t))
      // A sound layer has a volume and nothing to place on the canvas
      // (docs/design/alight_motion_ui.md).
      // The Matte card is shown only when the layer is clipped (clip=1): the clip toggle is in the timeline.
      if ((title == 'Audio' || title == 'Sound' || !soundLayer(ws, t)) &&
          (title != 'Matte' || (layerValue(ws, t, 'clip', 0) ?? 0) > .5))
        () {
          final colourParts = {
            for (final x in names)
              if (colourBaseOf(ws, x, names) case final b?) ...[
                '${b}_y',
                '${b}_z',
              ],
          };
          final plain = [
            for (final n in names)
              if (shownFactOf(ws, n)?.fold == null && !colourParts.contains(n))
                n,
          ];
          final explicitFolds = {
            for (final n in names) ?shownFactOf(ws, n)?.fold,
          };
          // Keep the shared `Composite` fold last and do not let it suppress
          // automatic `Advanced` folding on effects with many parameters.
          final orderedFolds = [
            for (final f in explicitFolds)
              if (f != 'Composite') f,
            if (explicitFolds.contains('Composite')) 'Composite',
          ];
          // Fallback to unified metadata scoring when an effect card has no
          // source-derived weights (e.g. binary AE/Vision/Worker plugins, .am, Lottie).
          Map<String, double>? metaWeights;
          final scriptNames = [
            for (final n in names)
              if (!colourParts.contains(n) &&
                  (n.startsWith('js_') || _useId.hasMatch(n)) &&
                  shownFactOf(ws, n)?.fold != 'Composite')
                n,
          ];
          if (!hostCards.containsKey(title) &&
              scriptNames.isNotEmpty &&
              scriptNames.every((n) => (weightOf(weights, n) ?? 0) <= 0)) {
            final metas = <ParamMeta>[];
            for (final n in scriptNames) {
              final sh = shownFactOf(ws, n);
              final base = colourBaseOf(ws, n, names);
              final words = layerWords(ws, t, n);
              final range = layerRangeOf(ws, t, n);
              final kind = base != null
                  ? ParamMetaKind.color
                  : sh?.look == 'onoff'
                  ? ParamMetaKind.check
                  : sh?.look == 'thing'
                  ? ParamMetaKind.image
                  : sh?.look == 'words'
                  ? ParamMetaKind.text
                  : words.isNotEmpty
                  ? ParamMetaKind.select
                  : ParamMetaKind.track;
              final cleanId = (base ?? n).replaceFirst(_useId, '');
              metas.add(
                ParamMeta(
                  name: cleanId,
                  label: sh?.label ?? cleanId,
                  kind: kind,
                  folded: sh?.fold != null,
                  group: sh?.fold ?? '',
                  low: range?.$1 ?? 0,
                  high: range?.$2 ?? 1,
                  choiceCount: words.length,
                ),
              );
            }
            metaWeights = ParamWeightAnalyzer.scoreMetadata(
              metas,
              title: title,
            );
          }
          final cardWeights = metaWeights == null
              ? weights
              : {...weights, ...metaWeights};
          final (heroes, autoAdv) = splitCardParams(
            title: title,
            plain: plain,
            hasExplicitFolds: explicitFolds.any((f) => f != 'Composite'),
            weights: cardWeights,
            labelOf: (n) => shownFactOf(ws, n)?.label ?? n,
          );
          Parameter buildEntry(
            String n, {
            bool advanced = false,
            String? fold,
          }) => switch (colourBaseOf(ws, n, names)) {
            final base? => colour(
              base,
              advanced: advanced,
              fold: fold,
              fallbackWeights: metaWeights,
            ),
            null => field(
              n,
              advanced: advanced,
              fold: fold,
              fallbackWeights: metaWeights,
            ),
          };
          return CardDeclaration.fromParams(title, [
            for (final n in heroes) buildEntry(n),
            for (final n in autoAdv)
              buildEntry(n, advanced: true, fold: 'Advanced'),
            for (final fold in orderedFolds)
              for (final n in names)
                if (shownFactOf(ws, n)?.fold == fold &&
                    !colourParts.contains(n))
                  buildEntry(n, advanced: true, fold: fold),
          ], toneOf: () => InspectorSkin.toneLayer);
        }(),
  ];
}
