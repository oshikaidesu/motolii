// Pure-Dart unit tests for ActionHint 7-language lexicon, Vism node hints JSON parsing, and PaneSummary.
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/widgets/overlays/action_hints.dart';

void main() {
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

    test('bindLanguage before SchedulerBinding init updates language without throwing', () {
      final revision = ValueNotifier<int>(0);
      var lang = 'ja';
      addTearDown(() {
        ActionHintsController.bindLanguage(
          resolve: () => 'en',
          revision: ValueNotifier<int>(0),
        );
        revision.dispose();
      });
      ActionHintsController.bindLanguage(
        resolve: () => lang,
        revision: revision,
      );
      expect(ActionHintsController.instance.language.value, 'ja');
      lang = 'en';
      revision.value++;
      expect(ActionHintsController.instance.language.value, 'en');
    });
  });
}
