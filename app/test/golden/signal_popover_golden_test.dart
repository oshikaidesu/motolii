// Golden sheet for the unified Noise (Scatter / Wiggle) SignalPopoverCard in Dark & Light.
// Run with:
//   cd app && flutter test --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/signal_popover_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/controls/signal_popover.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/signal_pipes.dart';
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
  final rawSignals = upsertNoiseModPipes(
    rawSignals: '',
    props: const ['x', 'y'],
    groupKey: 'position',
    speed: 0.0,
    seed: 14.5,
    independentSeeds: true,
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
          key: ValueKey('sig-pop-$light'),
          layer: const InspectedLayer(kind: Kind.group, title: 'Linked Group'),
          snapshot: InspectorSnapshot(
            numbers: {
              InspectorKey.value('position_mod_amount'): 240.0,
              InspectorKey.value('position_mod_phase'): 1.25,
              InspectorKey.value('radius_mod_amount'): 18.0,
              InspectorKey.value('radius_mod_phase'): 0.75,
            },
            words: {
              InspectorKey.value('signals'): upsertNoiseModPipes(
                rawSignals: rawSignals,
                props: const ['radius'],
                groupKey: 'radius',
                speed: 0.4,
                seed: 7.5,
                independentSeeds: false,
              ),
            },
            keyMarks: {
              InspectorKey.value('position_mod_amount'): KeyframeState.at,
              InspectorKey.value('position_mod_phase'): KeyframeState.anim,
              InspectorKey.value('radius_mod_amount'): KeyframeState.at,
            },
          ),
          actions: const CardActions(),
          edits: _noopEdits(),
          live: live,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: const [
              SignalPopoverCard(
                target: SignalPopoverTarget(
                  label: 'Position',
                  props: ['x', 'y'],
                  axes: [
                    SignalAxisOption(prop: 'x', label: 'X'),
                    SignalAxisOption(prop: 'y', label: 'Y'),
                    SignalAxisOption(prop: 'z', label: 'Z', defaultOn: false),
                  ],
                  groupKey: 'position',
                  unit: 'px',
                  independentSeeds: true,
                ),
              ),
              SizedBox(height: 12),
              InlineNoiseModulator(
                target: SignalPopoverTarget(
                  label: 'Position',
                  props: ['x', 'y'],
                  axes: [
                    SignalAxisOption(prop: 'x', label: 'X'),
                    SignalAxisOption(prop: 'y', label: 'Y'),
                    SignalAxisOption(prop: 'z', label: 'Z', defaultOn: false),
                  ],
                  groupKey: 'position',
                  unit: 'px',
                  independentSeeds: true,
                ),
              ),
              InlineNoiseModulator(
                showTargetLabel: true,
                target: SignalPopoverTarget(
                  label: 'Radius',
                  props: ['radius'],
                  groupKey: 'radius',
                  unit: 'px',
                  min: 0,
                  max: 100,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;
  testWidgets('SignalPopoverCard Dark & Light golden', (tester) async {
    await tester.runAsync(() => loadFontFile('fonts/NotoSansJP-Regular.otf'));
    await tester.binding.setSurfaceSize(const Size(332, 570));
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
          child: ColoredBox(
            color: const Color(0xFF0E0E10),
            child: Center(child: _sheet(light: false, live: live)),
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
          child: ColoredBox(
            color: const Color(0xFFF2F2F4),
            child: Center(child: _sheet(light: true, live: live)),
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
