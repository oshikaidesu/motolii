// Unit and widget tests for the Group host card (Composite vs Each + linked members).
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/group/group_body.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';

CardDeclaration _groupCard() => CardDeclaration.fromParams('Group', const [
  Parameter(
    id: 'group_apply',
    label: 'Apply',
    look: ParameterLook.choice,
    min: 0,
    max: 1,
    def: 0,
    dec: 0,
    options: ['Composite', 'Each'],
  ),
  Parameter(
    id: 'group_links',
    label: 'Linked',
    look: ParameterLook.scrub,
    min: 0,
    max: 0,
    def: 0,
    dec: 0,
  ),
], toneOf: () => const Color(0xFF7FB8B0));

Widget _surface(Widget child) => MediaQuery(
  data: const MediaQueryData(size: Size(360, 600)),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: const TextStyle(),
      child: Overlay(
        initialEntries: [
          OverlayEntry(
            builder: (_) => Align(alignment: Alignment.topLeft, child: child),
          ),
        ],
      ),
    ),
  ),
);

void main() {
  group('parseGroupLinks & formatGroupLinks', () {
    test(
      'deduplicates, ignores invalid/non-positive tokens, and round-trips',
      () {
        expect(parseGroupLinks('  3 7  3 -1 foo 0 12 '), [3, 7, 12]);
        expect(formatGroupLinks([3, 7, 12]), '3 7 12');
        expect(parseGroupLinks(''), isEmpty);
      },
    );
  });

  group('GroupBody widget', () {
    testWidgets(
      'switches Composite/Each, jumps to linked layer, unlinks, and auto-enables Each on link',
      (tester) async {
        final live =
            ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
              const {},
              const {},
            ));
        addTearDown(live.dispose);

        final wroteNumbers = <Map<String, double>>[];
        final wroteWords = <Map<String, String>>[];
        final jumpedTo = <int>[];
        var applyIdx = 0.0;
        var links = '2';

        Widget buildCard() => _surface(
          SizedBox(
            width: 300,
            child: InspectorHost(
              layer: InspectedLayer(
                kind: Kind.group,
                title: 'Linked Group',
                cards: [_groupCard()],
              ),
              snapshot: InspectorSnapshot(
                numbers: {InspectorKey.value('group_apply'): applyIdx},
                words: {InspectorKey.value('group_links'): links},
              ),
              actions: CardActions(
                layerChoices: () => const [
                  (id: 2, name: 'Title Text', hasAudio: false),
                  (id: 5, name: 'Neon Ring', hasAudio: false),
                ],
                onSelectLayer: jumpedTo.add,
              ),
              edits: InspectorEdits(
                onRoute: (_) {},
                onAim: (_) {},
                onWords: (changed, {required live}) {
                  wroteWords.add(changed);
                  if (changed[InspectorKey.value('group_links')]
                      case final next?) {
                    links = next;
                  }
                  return true;
                },
                onAnimateAll: (_) {},
                onValues: (changed, {required live}) {
                  wroteNumbers.add(changed);
                  if (changed[InspectorKey.value('group_apply')]
                      case final next?) {
                    applyIdx = next;
                  }
                },
                onDrop: () {},
                onKey: (_, _) {},
                together: (tells) => tells(),
              ),
              live: live,
              child: GroupBody(_groupCard()),
            ),
          ),
        );

        await tester.pumpWidget(buildCard());
        expect(
          find.byKey(const ValueKey('group-apply-composite')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('group-apply-each')), findsOneWidget);
        expect(find.byKey(const ValueKey('group-link-row-2')), findsOneWidget);
        expect(find.text('Title Text'), findsOneWidget);

        // Tapping member name jumps to that layer.
        await tester.tap(find.text('Title Text'));
        await tester.pump();
        expect(jumpedTo, [2]);

        // Adding another linked layer while in Composite auto-switches to Each (1.0).
        await tester.tap(find.byKey(const ValueKey('group-link-add')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Neon Ring'));
        await tester.pumpAndSettle();
        expect(links, '2 5');
        expect(applyIdx, 1.0);

        // Re-render with updated snapshot and unlink layer 2.
        await tester.pumpWidget(buildCard());
        expect(find.byKey(const ValueKey('group-link-row-5')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('group-link-remove-2')));
        await tester.pump();
        expect(links, '5');

        // Switch back to Composite explicitly.
        await tester.tap(find.byKey(const ValueKey('group-apply-composite')));
        await tester.pump();
        expect(applyIdx, 0.0);
      },
    );
  });
}
