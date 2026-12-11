// Unit & widget tests for Blender-style ActionHintBar, HintRegion nesting, 7-language lexicon, and Vism node hints.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/widgets/custom_ui/panel_node.dart' show PanelNode;
import 'package:motolii/widgets/custom_ui/panel_renderer.dart'
    show PanelTreeView;
import 'package:motolii/widgets/overlays/action_hint_bar.dart'
    show ActionHintBar;
import 'package:motolii/widgets/overlays/action_hints.dart';

void main() {
  setUp(() {
    ActionHintsController.instance.clear();
    ActionHintsController.instance.setBaseline(const []);
    ActionHintsController.instance.setBaselinePane(null);
    GuideTranslator.targetLocaleOverride = 'en';
    ActionHintsController.instance.syncLanguage();
  });

  tearDown(() {
    ActionHintsController.instance.clear();
    ActionHintsController.instance.setBaseline(const []);
    ActionHintsController.instance.setBaselinePane(null);
    GuideTranslator.targetLocaleOverride = null;
    ActionHintsController.instance.syncLanguage();
  });

  group('ActionHint localization & Vism JSON parsing', () {
    test('resolves built-in lexicon tokens across all 7 app languages', () {
      const hint = ActionHint.dblClick('apply');
      expect(hint.resolve('en'), 'Apply');
      expect(hint.resolve('ja'), '適用');
      expect(hint.resolve('ko'), '적용');
      expect(hint.resolve('zh'), '应用');
      expect(hint.resolve('es'), 'Aplicar');
      expect(hint.resolve('fr'), 'Appliquer');
      expect(hint.resolve('de'), 'Anwenden');
      // Unknown language falls back to English.
      expect(hint.resolve('pt'), 'Apply');
    });

    test(
      'parses Vism hint/hints forms (token, locale map, structured list)',
      () {
        final fromToken = ActionHint.parseNodeHints({'hint': 'reset'});
        expect(fromToken, hasLength(1));
        expect(fromToken.first.resolve('ja'), 'リセット');

        final fromLocaleMap = ActionHint.parseNodeHints({
          'hint': {'en': 'Angle & width', 'ja': '角度と幅'},
        });
        expect(fromLocaleMap, hasLength(1));
        expect(fromLocaleMap.first.resolve('en'), 'Angle & width');
        expect(fromLocaleMap.first.resolve('ja'), '角度と幅');

        final fromList = ActionHint.parseNodeHints({
          'hints': [
            {
              'key': 'drag',
              'label': {'en': 'Spread / Wave', 'ja': '広がり / 波'},
            },
            {'key': 'shift', 'label': 'fine'},
          ],
        });
        expect(fromList, hasLength(2));
        expect(fromList[0].input, HintInput.drag);
        expect(fromList[0].resolve('ja'), '広がり / 波');
        expect(fromList[1].input, HintInput.shift);
        expect(fromList[1].resolve('ja'), '微調整');
      },
    );
  });

  group('HintRegion + ActionHintBar widget behavior', () {
    testWidgets(
      'nested HintRegions prioritize inner hovered widget, restore parent on exit, and live-switch languages',
      (tester) async {
        ActionHintsController.instance.setBaseline(const [
          ActionHint.space('play'),
        ]);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: [
                Expanded(
                  child: Container(
                    key: const ValueKey('outer'),
                    padding: const EdgeInsets.all(24),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        key: const ValueKey('inner'),
                        width: 100,
                        height: 60,
                        child: const ColoredBox(color: Color(0xFF222222)),
                      ).withHints(const [ActionHint.dblClick('apply')]),
                    ),
                  ).withHints(const [ActionHint.drag('move')]),
                ),
                const ActionHintBar(),
              ],
            ),
          ),
        );

        // Baseline shown when nothing is hovered.
        expect(find.text('Play / Pause'), findsOneWidget);

        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer(location: const Offset(400, 400));
        await tester.pump();

        // Hover outer region -> Move.
        await pointer.moveTo(
          tester.getBottomRight(find.byKey(const ValueKey('outer'))) -
              const Offset(10, 10),
        );
        await tester.pump();
        expect(find.text('Move'), findsOneWidget);
        expect(find.text('Play / Pause'), findsNothing);

        // Hover inner region -> Apply overrides Move.
        await pointer.moveTo(
          tester.getCenter(find.byKey(const ValueKey('inner'))),
        );
        await tester.pump();
        expect(find.text('Apply'), findsOneWidget);

        // Live-switch language to Japanese -> immediate re-render without restart.
        GuideTranslator.targetLocaleOverride = 'ja';
        ActionHintsController.instance.syncLanguage();
        await tester.pump();
        expect(find.text('適用'), findsOneWidget);

        // Leave inner back to outer -> restores Japanese '移動'.
        await pointer.moveTo(
          tester.getBottomRight(find.byKey(const ValueKey('outer'))) -
              const Offset(10, 10),
        );
        await tester.pump();
        expect(find.text('移動'), findsOneWidget);

        await pointer.removePointer();
      },
    );

    testWidgets(
      'PanelTreeView automatically attaches localized hints to Vism controls and honors author overrides',
      (tester) async {
        final root = PanelNode.fromJson({
          'type': 'column',
          'children': [
            {
              'type': 'knob',
              'id': 'gain',
              'label': 'GAIN',
              'value': 0.5,
              'min': 0,
              'max': 1,
              'def': 0.5,
            },
            {
              'type': 'button',
              'id': 'spin',
              'label': 'Pad',
              'hints': [
                {
                  'key': 'drag',
                  'label': {'en': 'Spread / Wave', 'ja': '広がり / 波'},
                },
              ],
            },
          ],
        })!;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: [
                Expanded(
                  child: PanelTreeView(
                    node: root,
                    onAction: (_, _, {bool live = false}) {},
                  ),
                ),
                const ActionHintBar(),
              ],
            ),
          ),
        );

        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer(location: Offset.zero);
        await tester.pump();

        // Hover Vism knob -> automatic default hints (Adjust, Fine, Reset).
        await pointer.moveTo(tester.getCenter(find.text('GAIN')));
        await tester.pump();
        expect(find.text('Adjust'), findsOneWidget);
        expect(find.text('Fine'), findsOneWidget);
        expect(find.text('Reset'), findsOneWidget);

        // Hover Vism node with custom localized hints -> author hints win.
        await pointer.moveTo(tester.getCenter(find.text('Pad')));
        await tester.pump();
        expect(find.text('Spread / Wave'), findsOneWidget);

        GuideTranslator.targetLocaleOverride = 'ja';
        ActionHintsController.instance.syncLanguage();
        await tester.pump();
        expect(find.text('広がり / 波'), findsOneWidget);

        await pointer.removePointer();
      },
    );

    testWidgets(
      'Vism slider preserves author custom hints without inner NumberField clobbering them, and omits Esc when keys=false',
      (tester) async {
        final root = PanelNode.fromJson({
          'type': 'column',
          'children': [
            {
              'type': 'slider',
              'id': 'speed',
              'label': 'SPEED',
              'value': 1.0,
              'min': 0.0,
              'max': 4.0,
              'hints': [
                {
                  'key': 'drag',
                  'label': {'en': 'Wave speed', 'ja': '波の速さ'},
                },
              ],
            },
            {
              'type': 'number',
              'id': 'plain',
              'label': 'PLAIN',
              'value': 2.0,
              'min': 0.0,
              'max': 10.0,
              'def': 2.0,
            },
          ],
        })!;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: [
                Expanded(
                  child: PanelTreeView(
                    node: root,
                    onAction: (_, _, {bool live = false}) {},
                  ),
                ),
                const ActionHintBar(),
              ],
            ),
          ),
        );

        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer(location: Offset.zero);
        await tester.pump();

        // Author custom hint on Vism slider survives inner NumberField hover.
        await pointer.moveTo(tester.getCenter(find.text('SPEED')));
        await tester.pump();
        expect(find.text('Wave speed'), findsOneWidget);
        expect(find.text('Cancel'), findsNothing);

        // Default Vism number field shows accurate modifiers (Fine / 10× Coarse) and Alt reset (not dead dblClick reset or dead Esc).
        await pointer.moveTo(tester.getCenter(find.text('PLAIN')));
        await tester.pump();
        expect(find.text('Adjust'), findsOneWidget);
        expect(find.text('Fine'), findsOneWidget);
        expect(find.text('10× Coarse'), findsOneWidget);
        expect(find.text('Reset'), findsOneWidget);
        expect(find.text('Cancel'), findsNothing);

        await pointer.removePointer();
      },
    );

    test('PaneSummary resolves all 7 languages and Vism custom about maps', () {
      const langs = ['en', 'ja', 'ko', 'zh', 'es', 'fr', 'de'];
      for (final key in const [
        'media',
        'effects',
        'fonts',
        'colors',
        'create',
        'looks',
        'stage',
        'camera view',
        'inspector',
        'agent',
        'timeline',
        'code',
        'ease',
        'depth',
        'tool panel',
        'blend',
        'align',
        'home',
      ]) {
        final summary = PaneSummary(key, key);
        for (final lang in langs) {
          expect(
            summary.resolve(lang),
            isNotEmpty,
            reason: 'Missing $lang summary for $key',
          );
        }
      }

      final vismMap = PaneSummary.fromVism(
        'My Tool',
        about: {'en': 'Arrange beads', 'ja': 'ビーズを整列'},
      );
      expect(vismMap.resolve('en'), 'Arrange beads');
      expect(vismMap.resolve('ja'), 'ビーズを整列');

      final vismKnown = PaneSummary.fromVism(
        'Auto Lyric',
        fallbackAbout: 'Fallback EN',
      );
      expect(vismKnown.resolve('ja'), contains('歌詞'));
    });

    testWidgets(
      'ActionHintBar shows pane title + 1-line summary on pane hover, and collapses summary to title + hints on control hover',
      (tester) async {
        ActionHintsController.instance.setBaseline(const [
          ActionHint.space('play'),
        ]);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: [
                Expanded(
                  child: Container(
                    key: const ValueKey('pane-bg'),
                    padding: const EdgeInsets.all(24),
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: SizedBox(
                        key: const ValueKey('tile'),
                        width: 100,
                        height: 60,
                        child: const ColoredBox(color: Color(0xFF222222)),
                      ).withHints(const [ActionHint.dblClick('apply')]),
                    ),
                  ).withPaneSummary(const PaneSummary('Effects', 'effects')),
                ),
                const ActionHintBar(),
              ],
            ),
          ),
        );

        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer(location: const Offset(400, 400));
        await tester.pump();

        // Hover pane background -> shows pane title + 1-line summary + baseline hint.
        await pointer.moveTo(
          tester.getBottomRight(find.byKey(const ValueKey('pane-bg'))) -
              const Offset(10, 10),
        );
        await tester.pump();
        expect(find.text('Effects'), findsOneWidget);
        expect(
          find.text('Apply layer/shader effects and looks'),
          findsOneWidget,
        );

        // Live-switch to Japanese -> summary updates in place.
        GuideTranslator.targetLocaleOverride = 'ja';
        ActionHintsController.instance.syncLanguage();
        await tester.pump();
        expect(find.text('エフェクト・シェーダー・ルックを適用'), findsOneWidget);

        // Hover specific inner control -> summary collapses so gesture hints stay clear.
        await pointer.moveTo(
          tester.getCenter(find.byKey(const ValueKey('tile'))),
        );
        await tester.pump();
        expect(find.text('Effects'), findsOneWidget);
        expect(find.text('エフェクト・シェーダー・ルックを適用'), findsNothing);
        expect(find.text('適用'), findsOneWidget);

        await pointer.removePointer();
      },
    );
  });
}
