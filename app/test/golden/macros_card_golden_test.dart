// Golden: MacrosBody Map-mode banner, active ActionPill, and SourceConfigTray.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/macros_card_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/macros/macros_body.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

import '../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('MacrosBody opaque chrome states contact sheet', (tester) async {
    final card = CardDeclaration(
      'Macros',
      'macro_1: f32, macro_2: f32, macro_3: f32, macro_4: f32,',
      toneOf: () => Accent.fill,
    );

    final doc = InspectorValues(Kind.shape)
      ..numbers['v_macro_1'] = 0.65
      ..numbers['v_macro_2'] = 0.35
      ..numbers['v_macro_3'] = 0.0
      ..numbers['v_macro_4'] = 0.0
      ..strings['macro_names'] = '1 Twist\n2 Glass'
      ..strings['macro_sources'] = '1 wave sine 1.0 0.0 0.0 1.0'
      ..strings['macro_map'] = '1 v_rotate -180 180';
    addTearDown(doc.dispose);

    tester.view.physicalSize = const Size(380, 340);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: WindowTokens.body,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => Padding(
                  padding: EdgeInsets.all(Shape.s(14)),
                  child: SingleChildScrollView(
                    child: Container(
                      width: 348,
                      padding: EdgeInsets.all(Shape.s(10)),
                      decoration: BoxDecoration(
                        color: WindowTokens.card,
                        borderRadius: Shape.round(WindowTokens.radius),
                        border: Border.all(color: WindowTokens.line),
                      ),
                      child: InspectorScope(
                        doc: doc,
                        tick: 0,
                        child: MacrosBody(card),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    // Activate Map mode so the map banner and active Map pill are visible.
    final mapBtn = find.byKey(const ValueKey('macros:map'));
    if (mapBtn.evaluate().isNotEmpty) {
      await tester.tap(mapBtn);
      await tester.pump();
    }
    // Open Source tray for slot 1 so kind chips and toggles are visible.
    final srcBtn = find.byKey(const ValueKey('macros:src:1'));
    if (srcBtn.evaluate().isNotEmpty) {
      await tester.tap(srcBtn);
      await tester.pump();
    }
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/macros_card_states.png'),
    );
  });
}
