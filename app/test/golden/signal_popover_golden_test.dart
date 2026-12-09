// Golden sheet for the pinned Group card with 1-property InlineNoiseModulator rows in Dark & Light.
// Run with:
//   cd app && flutter test --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/signal_popover_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/font_files.dart' show loadFontFile;

import '../main_tests_only.dart';

InspectorEdits _noopEdits() => InspectorEdits(
  onRoute: (_) {},
  onAim: (_) {},
  onWords: (_, {required live}) => true,
  onAnimateAll: (_) {},
  onValues: (_, {required live}) {},
  onDrop: () {},
  onKey: (_, _) {},
  together: (tells) => tells(),
);

Widget _sheet({
  required bool light,
  required ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>
  live,
}) {
  Grey.shade.value = light ? Shade.light : Shade.dark;
  final groupCard = CardDeclaration('Group', '''
struct Params {
  /// @label(Apply) @ui(select) @words(composite each)
  group_apply: f32,
}
''', toneOf: () => const Color(0xFF7B9DFF));

  var rawSignals = upsertNoiseModPipes(
    rawSignals: '',
    props: const ['x'],
    groupKey: 'x',
    speed: 0.0,
    seed: 14.5,
    independentSeeds: false,
  );
  rawSignals = upsertNoiseModPipes(
    rawSignals: rawSignals,
    props: const ['y'],
    groupKey: 'y',
    speed: 0.45,
    seed: 72.5,
    independentSeeds: false,
  );

  return Container(
    width: 300,
    padding: const EdgeInsets.all(16),
    color: WindowTokens.body,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(light ? 'Light' : 'Dark', style: TextStyles.micro(Grey.g63)),
        const SizedBox(height: 8),
        InspectorHost(
          key: ValueKey('group-noise-$light'),
          layer: InspectedLayer(
            kind: Kind.group,
            title: 'Group',
            cards: [groupCard],
          ),
          snapshot: InspectorSnapshot(
            numbers: {
              InspectorKey.value('group_apply'): 1.0,
              InspectorKey.value('x_mod_min'): -240.0,
              InspectorKey.value('x_mod_amount'): 240.0,
              InspectorKey.value('x_mod_phase'): 1.25,
              InspectorKey.value('y_mod_min'): -160.0,
              InspectorKey.value('y_mod_amount'): 40.0,
              InspectorKey.value('y_mod_phase'): 0.75,
            },
            words: {
              InspectorKey.value('group_links'): '2 3',
              InspectorKey.value('signals'): rawSignals,
            },
            keyMarks: {
              InspectorKey.value('x_mod_min'): KeyframeState.at,
              InspectorKey.value('x_mod_amount'): KeyframeState.at,
              InspectorKey.value('x_mod_phase'): KeyframeState.anim,
              InspectorKey.value('y_mod_min'): KeyframeState.at,
              InspectorKey.value('y_mod_amount'): KeyframeState.at,
            },
          ),
          actions: CardActions(
            layerChoices: () => const [
              (id: 2, name: 'Circle', hasAudio: false),
              (id: 3, name: 'Rect', hasAudio: false),
              (id: 4, name: 'Title', hasAudio: false),
            ],
            isCardPinned: (n) => n == 'Group',
            onToggleCardPin: (_) {},
            pinnedSource: (
              layerId: 5,
              name: 'Group',
              color: const Color(0xFF4ADE80),
            ),
            onTogglePickProp: () {},
          ),
          edits: _noopEdits(),
          live: live,
          child: ValuesCard(groupCard),
        ),
      ],
    ),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;
  testWidgets('Group card InlineNoiseModulator Dark & Light golden', (
    tester,
  ) async {
    await tester.runAsync(() => loadFontFile('fonts/NotoSansJP-Regular.otf'));
    await tester.binding.setSurfaceSize(const Size(332, 530));
    addTearDown(() async {
      Grey.shade.value = Shade.dark;
      await tester.binding.setSurfaceSize(null);
    });
    final live =
        ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
          const {},
          const {},
        ));
    addTearDown(live.dispose);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: DefaultTextStyle(
          style: const TextStyle(),
          child: Overlay(
            key: const ValueKey('overlay-dark'),
            initialEntries: [
              OverlayEntry(
                builder: (_) => ColoredBox(
                  color: const Color(0xFF0E0E10),
                  child: Center(child: _sheet(light: false, live: live)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/signal_popover_dark.png'),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: DefaultTextStyle(
          style: const TextStyle(),
          child: Overlay(
            key: const ValueKey('overlay-light'),
            initialEntries: [
              OverlayEntry(
                builder: (_) => ColoredBox(
                  color: const Color(0xFFF2F2F4),
                  child: Center(child: _sheet(light: true, live: live)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/signal_popover_light.png'),
    );
  });
}
