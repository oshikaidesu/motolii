// Golden: Torus Knot card with 1-click Seed Dice control next to Twist/Warp/Cutout.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/seed_tile_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show LayerKind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

import '../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('Torus Knot card with Seed dice tile', (tester) async {
    final doc = InspectorValues(LayerKind.shape);
    doc.set('v_twist', 1.8);
    doc.set('v_warp', 0.20);
    doc.set('v_cutout', 0.36);
    doc.set('v_seed', 42);

    final card = CardDeclaration.fromParams('Torus Knot', const [
      Parameter(
        id: 'twist',
        label: 'Twist',
        look: ParameterLook.bipolar,
        min: -4,
        max: 4,
        def: 1.2,
        dec: 2,
      ),
      Parameter(
        id: 'warp',
        label: 'Warp',
        look: ParameterLook.bar,
        min: 0,
        max: 1,
        def: 0.2,
        dec: 2,
      ),
      Parameter(
        id: 'cutout',
        label: 'Cutout',
        look: ParameterLook.bar,
        min: 0,
        max: 0.8,
        def: 0,
        dec: 2,
      ),
      Parameter(
        id: 'seed',
        label: 'Seed',
        look: ParameterLook.seed,
        min: 0,
        max: 100,
        def: 1,
      ),
    ], toneOf: () => WindowTokens.seiji);

    tester.view.physicalSize = const Size(760, 360);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (_) => ColoredBox(
                color: WindowTokens.body,
                child: Padding(
                  padding: EdgeInsets.all(Shape.s(12)),
                  child: InspectorScope(
                    doc: doc,
                    tick: 0,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ValuesCard(card),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(Overlay),
      matchesGoldenFile('goldens/seed_tile_card.png'),
    );
  });
}
