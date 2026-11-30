// Golden: CameraBody contact sheet across Free, Locked, and Picking target states.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/camera_card_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/camera/camera_view.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

import '../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('CameraBody target bar states contact sheet', (tester) async {
    final card = CardDeclaration(
      'Camera',
      'rotate_x: f32, rotate_y: f32, rotate: f32, target: f32,',
      toneOf: () => WindowTokens.toneCamera,
    );

    InspectorValues makeDoc({int target = 0, bool picking = false}) {
      final doc = InspectorValues(Kind.camera)
        ..numbers['v_rotate_x'] = -12
        ..numbers['v_rotate_y'] = 24
        ..numbers['v_rotate'] = 0
        ..numbers['v_target'] = target.toDouble()
        ..actions = CardActions(
          layerChoices: () => const [
            (id: 3, name: 'Torus Glass', hasAudio: false),
          ],
          pickingTarget: picking,
          onPickTarget: () {},
          onReleaseTarget: () {},
        );
      addTearDown(doc.dispose);
      return doc;
    }

    final freeDoc = makeDoc();
    final lockedDoc = makeDoc(target: 3);
    final pickingDoc = makeDoc(picking: true);

    tester.view.physicalSize = const Size(380, 620);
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
            child: InspectorScope(doc: doc, tick: 0, child: CameraBody(card)),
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
                section('Camera — Free', freeDoc),
                section('Camera — Locked Target', lockedDoc),
                section('Camera — Picking on Stage', pickingDoc),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/camera_card_states.png'),
    );
  });
}
