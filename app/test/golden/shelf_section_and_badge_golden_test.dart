// Golden: ShelfSection Title Case hierarchy + ValuesCard flat opaque ACP/TEMP badges.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/shelf_section_and_badge_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show Kind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/dock/common/shelf_section.dart';

import '../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('ShelfSection Title Case and ValuesCard flat badges', (
    tester,
  ) async {
    final doc = InspectorValues(Kind.shape);
    doc.actions = CardActions(
      cardTemporary: (name, _) => (
        isAgent: name == 'AgentDistort',
        suggestedName: name,
        shelfLabel: 'Effects',
        saveToShelf: (_) => '',
      ),
    );
    doc.set('v_amount', 0.65);

    final agentCard = CardDeclaration(
      'AgentDistort',
      'amount: f32,',
      toneOf: () => WindowTokens.accent,
    );
    final tempCard = CardDeclaration(
      'ScratchWarp',
      'amount: f32,',
      toneOf: () => Grey.g56,
    );

    tester.view.physicalSize = const Size(760, 470);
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'ShelfSection (Title Case)',
                          style: TextStyles.micro(Grey.g56),
                        ),
                        SizedBox(height: Shape.s(6)),
                        Container(
                          decoration: BoxDecoration(
                            color: WindowTokens.card,
                            borderRadius: Shape.round(4),
                            border: Border.all(color: WindowTokens.line),
                          ),
                          child: Column(
                            children: [
                              ShelfSection(
                                'Solids & 3D',
                                count: 16,
                                hue: WindowTokens.seiji,
                                folded: false,
                                onTap: () {},
                              ),
                              ShelfSection(
                                'Glass & Distort',
                                count: 24,
                                hue: WindowTokens.accent,
                                folded: true,
                                onTap: () {},
                              ),
                              const ShelfSection(
                                'Saved Palettes',
                                count: 8,
                                hue: Color(0xFF42A5F5),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(height: Shape.s(14)),
                        Text(
                          'ValuesCard Badges (Flat Opaque ACP / TEMP)',
                          style: TextStyles.micro(Grey.g56),
                        ),
                        SizedBox(height: Shape.s(6)),
                        ValuesCard(agentCard),
                        SizedBox(height: Shape.s(8)),
                        ValuesCard(tempCard),
                      ],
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
      matchesGoldenFile('goldens/shelf_section_and_badge.png'),
    );
  });
}
