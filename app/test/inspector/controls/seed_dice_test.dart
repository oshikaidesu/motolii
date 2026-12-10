// Main test for seedLabel inference, rollSeedValue non-repeatability, and Dice widget tap.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart'
    show rollSeedValue;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show LayerKind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/window_tokens.dart';

void main() {
  test('seedLabel matches English and Japanese seed names only', () {
    expect(seedLabel('Seed'), isTrue);
    expect(seedLabel('Random Seed'), isTrue);
    expect(seedLabel('シード'), isTrue);
    expect(seedLabel('乱数シード'), isTrue);
    expect(seedLabel('Seed speed'), isFalse);
    expect(seedLabel('乱数幅'), isFalse);
    expect(seedLabel('Twist'), isFalse);
  });

  test('rollSeedValue stays in range and never repeats when span >= 2', () {
    for (final (lo, hi) in const [(0.0, 100.0), (0.0, 1.0), (-50.0, 50.0)]) {
      var v = lo;
      for (var i = 0; i < 40; i++) {
        final next = rollSeedValue(v, lo: lo, hi: hi);
        expect(next, greaterThanOrEqualTo(lo));
        expect(next, lessThanOrEqualTo(hi));
        expect(next, equals(next.roundToDouble()));
        expect(next, isNot(equals(v.roundToDouble())));
        v = next;
      }
    }
  });

  testWidgets('tapping Dice in ValuesCard rolls a new whole-number seed', (
    tester,
  ) async {
    final doc = InspectorValues(LayerKind.shape);
    doc.set('v_seed', 1);
    final card = CardDeclaration.fromParams('Torus Knot', const [
      Parameter(
        id: 'seed',
        label: 'Seed',
        look: ParameterLook.seed,
        min: 0,
        max: 100,
        def: 1,
      ),
    ], toneOf: () => WindowTokens.seiji);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (_) =>
                  InspectorScope(doc: doc, tick: 0, child: ValuesCard(card)),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final dice = find.byKey(const ValueKey('dice:v_seed'));
    expect(dice, findsOneWidget);

    final first = doc.get('v_seed');
    await tester.tap(dice);
    await tester.pumpAndSettle();
    final second = doc.get('v_seed');
    expect(second, isNot(equals(first)));
    expect(second, inInclusiveRange(0, 100));

    await tester.tap(dice);
    await tester.pumpAndSettle();
    expect(doc.get('v_seed'), isNot(equals(second)));
  });
}
