// Regression tests for multi-selection Inspector & Timeline bugfixes.
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart';
import 'package:motolii/workspace/state/project_reader.dart'
    show CompositionSettings;
import 'package:motolii/workspace/state/selection.dart';

void main() {
  test('mergeSignalsDiff preserves unrelated peer pipes and patches only changed props', () {
    const oldLead = 'x + 0 10 wave sine 1 0 0';
    const newLead =
        'x + 0 10 wave sine 1 0 0\nopacity + 0 0.5 beat pulse 1 0 4';
    const peerExisting =
        'rotate + 0 45 wave noise 2 0 0\nopacity + 0 0.2 wave tri 1 0 0';

    final merged = mergeSignalsDiff(oldLead, newLead, peerExisting);
    expect(
      merged,
      'rotate + 0 45 wave noise 2 0 0\nopacity + 0 0.5 beat pulse 1 0 4',
    );

    // Removing `x` on lead removes only `x` on peer and preserves `rotate`.
    final removed = mergeSignalsDiff(
      oldLead,
      '',
      'rotate + 0 45 wave noise 2 0 0\nx + 0 5 wave sine 1 0 0',
    );
    expect(removed, 'rotate + 0 45 wave noise 2 0 0');
  });

  test('reverseEasingCurve mirrors Bezier handles symmetrically and preserves operator prefixes', () {
    expect(reverseEasingCurve('Bezier 0.42 0 1 1'), 'Bezier 0 0 0.58 1');
    expect(
      reverseEasingCurve('morph Bezier 0.2 0.1 0.8 0.9'),
      'morph Bezier 0.2 0.1 0.8 0.9',
    );
    expect(
      reverseEasingCurve('morph Bezier 0.1 0.2 0.3 0.8'),
      'morph Bezier 0.7 0.2 0.9 0.8',
    );
    expect(reverseEasingCurve('Linear'), 'Linear');
    expect(reverseEasingCurve(''), '');
  });

  test('signalPresetsFor emits valid engine wave/index sub-modes', () {
    final presets = signalPresetsFor(min: 0, max: 100);
    final waveRandom = presets.firstWhere((p) => p.id == 'wave-random');
    expect(waveRandom.args.first, 'noise');
    final indexStagger = presets.firstWhere((p) => p.id == 'index-stagger');
    expect(indexStagger.args.first, 'stagger');
  });

  test(
    'Selection.revision increments even when lead and count stay identical',
    () {
      final sel = Selection(
        engine: () => null,
        layers: () => const [],
        composition: CompositionSettings(),
        onChanged: () {},
        onLayerSelected: () {},
        onStretchSelected: () {},
      );
      sel.select(1);
      sel.pickMany([1, 2], lead: 1);
      final revA = sel.revision;
      sel.pickMany([1, 3], lead: 1);
      expect(sel.selected, 1);
      expect(sel.many.length, 2);
      expect(sel.revision, greaterThan(revA));
    },
  );
}
