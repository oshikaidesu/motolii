// Tests for Stagger visual distribution view, Spring waveform tiles in EaseNumbers, and Randomize Value.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart'
    show randomizedParameterValue;
import 'package:motolii/inspector/controls/parameter_grid.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/stagger_view.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart'
    show KeyframeState, Kind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/easing/ease_text.dart' show said;
import 'package:motolii/workspace/tool_panel/ease/ease_numbers.dart';

void main() {
  group('staggerFractions', () {
    test('matches engine doc_delay across all four origins', () {
      expect(staggerFractions(5, 'start'), [0.0, 0.25, 0.5, 0.75, 1.0]);
      expect(staggerFractions(5, 'end'), [1.0, 0.75, 0.5, 0.25, 0.0]);
      expect(staggerFractions(5, 'centre'), [1.0, 0.5, 0.0, 0.5, 1.0]);
      expect(staggerFractions(5, 'edges'), [0.0, 0.5, 1.0, 0.5, 0.0]);
    });
  });

  group('StaggerView in ParameterGrid', () {
    testWidgets('shows visual stagger bars and icon-based origin switches', (
      tester,
    ) async {
      final doc = InspectorValues(Kind.shape)
        ..set('v_copies', 6.0)
        ..set('v_stagger', 0.4)
        ..str('v_stagger_from', 'start');
      addTearDown(doc.dispose);

      const params = [
        Parameter(
          id: 'copies',
          label: 'Copies',
          look: ParameterLook.bar,
          def: 1,
          min: 1,
          max: 32,
        ),
        Parameter(
          id: 'stagger',
          label: 'Stagger',
          look: ParameterLook.bar,
          def: 0,
          min: 0,
          max: 2,
          dec: 2,
          unit: 's',
        ),
        Parameter(
          id: 'stagger_from',
          label: 'From',
          look: ParameterLook.choice,
          options: ['start', 'centre', 'end', 'edges'],
        ),
      ];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: InspectorScope(
            doc: doc,
            tick: 0,
            child: const RowInfo(
              keys: KeyframeState.off,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: 280, child: ParameterGrid(params)),
              ),
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('inspector-stagger-view')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stagger-origin-start')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stagger-origin-centre')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('stagger-origin-end')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('stagger-origin-edges')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('stagger-origin-centre')));
      await tester.pump();
      expect(doc.strings['v_stagger_from'], 'centre');

      await tester.tap(find.byKey(const ValueKey('stagger-origin-edges')));
      await tester.pump();
      expect(doc.strings['v_stagger_from'], 'edges');
    });
  });

  group('Spring waveform tiles in EaseNumbers', () {
    test('springToElastic generates valid Elastic parameter string', () {
      final snappy = springToElastic(bounce: 0.2, speed: 1.5);
      final wobbly = springToElastic(bounce: 0.9, speed: 0.8);
      expect(snappy.startsWith('Elastic '), isTrue);
      expect(wobbly.startsWith('Elastic '), isTrue);
      final sParts = snappy.split(' ').skip(1).map(double.parse).toList();
      final wParts = wobbly.split(' ').skip(1).map(double.parse).toList();
      expect(sParts.length, 4);
      expect(wParts[2], greaterThan(sParts[2]));
      expect(wParts[3], greaterThan(sParts[3]));
    });

    testWidgets(
      'clicking visual Bouncy waveform tile emits an Elastic easing',
      (tester) async {
        easeNumbersOpen = true;
        addTearDown(() => easeNumbersOpen = false);
        Ease? picked;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 320,
              height: 200,
              child: EaseNumbers(
                card: easingPreset('Ease'),
                onChanged: (e) => picked = e,
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('ease-spring-bouncy')));
        await tester.pump();
        expect(picked, isNotNull);
        expect(said(picked!).startsWith('Elastic '), isTrue);
      },
    );
  });

  group('randomizedParameterValue', () {
    test('stays within bounds and respects decimal precision', () {
      const p = Parameter(
        id: 'blur',
        label: 'Blur',
        look: ParameterLook.bar,
        def: 0,
        min: 10,
        max: 50,
        dec: 1,
      );
      for (var seed = 1; seed <= 20; seed++) {
        final v = randomizedParameterValue(p, 20, seed);
        expect(v, inInclusiveRange(10.0, 50.0));
        expect((v * 10).roundToDouble() / 10, closeTo(v, 1e-6));
      }
      expect(
        randomizedParameterValue(p, 20, 42),
        randomizedParameterValue(p, 20, 42),
      );
    });
  });
}
