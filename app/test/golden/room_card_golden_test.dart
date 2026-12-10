// Golden: full Room ValuesCard showing integrated 360° HDRI compass + inline Turn/Bright
// with zero duplicate tiles below.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/room_card_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

import '../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('RoomBody HDRI compass states contact sheet', (tester) async {
    final card = CardDeclaration.fromParams('Room', const [
      Parameter(
        id: 'environment_rotate',
        label: 'Turn',
        look: ParameterLook.angle,
        min: -180,
        max: 180,
        def: 0,
        unit: '°',
      ),
      Parameter(
        id: 'environment',
        label: 'Bright',
        look: ParameterLook.bar,
        min: 0,
        max: 5,
        def: 1,
        dec: 1,
        unit: '×',
      ),
    ], toneOf: () => WindowTokens.toneText);

    InspectorValues makeDoc(double deg, double bright) {
      final doc = InspectorValues(LayerKind.shape)
        ..numbers['v_environment_rotate'] = deg
        ..numbers['v_environment'] = bright;
      addTearDown(doc.dispose);
      return doc;
    }

    final d1 = makeDoc(-45, 0.8);
    final d2 = makeDoc(0, 1.5);
    final d3 = makeDoc(135, 3.0);

    tester.view.physicalSize = const Size(760, 820);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    Widget section(String title, InspectorValues doc) => Padding(
      padding: EdgeInsets.only(bottom: Shape.s(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(4)),
            child: Text(title, style: TextStyles.micro(Grey.g63)),
          ),
          InspectorScope(doc: doc, tick: 0, child: ValuesCard(card)),
        ],
      ),
    );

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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      section('Room — -45° · 0.8× (low key)', d1),
                      section('Room — 0° · 1.5× (overhead)', d2),
                      section('Room — 135° · 3.0× (bright rim)', d3),
                    ],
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
      matchesGoldenFile('goldens/room_card_states.png'),
    );
  });
}
