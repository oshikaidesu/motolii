// Golden: RoomBody 360° HDRI compass contact sheet across angles and brightness levels.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/room_card_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/room/room_body.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

import '../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('RoomBody HDRI compass states contact sheet', (tester) async {
    final card = CardDeclaration(
      'Room',
      'environment: f32, environment_rotate: f32,',
      toneOf: () => WindowTokens.toneText,
    );

    InspectorValues makeDoc(double deg, double bright) {
      final doc = InspectorValues(Kind.shape)
        ..numbers['v_environment_rotate'] = deg
        ..numbers['v_environment'] = bright;
      addTearDown(doc.dispose);
      return doc;
    }

    final d1 = makeDoc(-45, 0.8);
    final d2 = makeDoc(0, 1.5);
    final d3 = makeDoc(135, 3.0);

    tester.view.physicalSize = const Size(380, 460);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Widget section(String title, InspectorValues doc) => Padding(
      padding: EdgeInsets.only(bottom: Shape.s(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(5)),
            child: Text(title, style: TextStyles.label(Grey.g63)),
          ),
          Container(
            width: 348,
            padding: EdgeInsets.all(Shape.s(10)),
            decoration: BoxDecoration(
              color: WindowTokens.card,
              borderRadius: Shape.round(WindowTokens.radius),
              border: Border.all(color: WindowTokens.line),
            ),
            child: InspectorScope(doc: doc, tick: 0, child: RoomBody(card)),
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: WindowTokens.body,
          child: Padding(
            padding: EdgeInsets.all(Shape.s(14)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                section('Room — -45° · 0.8× (low key)', d1),
                section('Room — 0° · 1.5× (overhead)', d2),
                section('Room — 135° · 3.0× (bright rim)', d3),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/room_card_states.png'),
    );
  });
}
