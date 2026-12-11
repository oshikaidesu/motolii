// Golden: Blender-style bottom ActionHintBar across Dark/Light shades and EN/JA locales.
import 'dart:io';

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/widgets/overlays/action_hint_bar.dart';
import 'package:motolii/widgets/overlays/action_hints.dart';

import '../main_tests_only.dart';

Future<void> _loadFonts() async {
  final jp = File('../engine/third_party/noto_sans_jp/NotoSansJP-Regular.otf');
  if (jp.existsSync()) {
    final bytes = jp.readAsBytesSync().buffer.asByteData();
    for (final family in [
      TextStyles.sans,
      TextStyles.mono,
      'NotoSansJP',
      'Roboto',
    ]) {
      final loader = FontLoader(family)..addFont(Future.value(bytes));
      await loader.load();
    }
  }
}

Widget _strip(String title, List<ActionHint> hints, String lang) {
  final ctrl = ActionHintsController.detached(baseline: hints, language: lang);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Padding(
        padding: EdgeInsets.only(bottom: Shape.s(3)),
        child: Text(title, style: TextStyles.micro(Grey.g56)),
      ),
      ActionHintBar(controller: ctrl),
    ],
  );
}

void main() {
  if (skipUnlessEveryTest()) return;

  tearDown(() {
    Grey.shade.value = Shade.dark;
    GuideTranslator.targetLocaleOverride = null;
    ActionHintsController.instance.clear();
    ActionHintsController.instance.setBaseline(const []);
    ActionHintsController.instance.syncLanguage();
  });

  testWidgets('ActionHintBar renders cleanly in Dark & Light across EN/JA', (
    tester,
  ) async {
    await tester.runAsync(_loadFonts);
    const w = 740.0;
    const h = 290.0;
    tester.view.physicalSize = const Size(w * 2, h * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    Future<void> capture(Shade shade, String golden) async {
      Grey.shade.value = shade;
      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: ColoredBox(
            key: const ValueKey('action-hint-bar-golden-root'),
            color: WindowTokens.ground,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _strip('Stage (EN)', const [
                    ActionHint.lmb('select'),
                    ActionHint.drag('move'),
                    ActionHint.dblClick('edit'),
                    ActionHint.space('pan'),
                    ActionHint.scroll('zoom'),
                    ActionHint.rmb('menu'),
                  ], 'en'),
                  const SizedBox(height: 12),
                  _strip('Effects Shelf Tile (JA)', const [
                    ActionHint.dblClick('apply'),
                    ActionHint.drag('place'),
                    ActionHint.rmb('menu'),
                  ], 'ja'),
                  const SizedBox(height: 12),
                  _strip('Inspector Scrubber (JA)', const [
                    ActionHint.drag('scrub'),
                    ActionHint.lmb('type'),
                    ActionHint.alt('fine'),
                    ActionHint.dblClick('reset'),
                    ActionHint.esc('cancel'),
                  ], 'ja'),
                  const SizedBox(height: 12),
                  _strip('Vism Custom SVG Pad (JA)', const [
                    ActionHint.drag(
                      'Spread / Wave',
                      localized: {'en': 'Spread / Wave', 'ja': '広がり / 波'},
                    ),
                    ActionHint.shift('fine'),
                    ActionHint.dblClick('reset'),
                  ], 'ja'),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byKey(const ValueKey('action-hint-bar-golden-root')),
        matchesGoldenFile(golden),
      );
    }

    // Note: each _strip call shares the singleton controller; capture one locale per frame by
    // verifying both live dark/light shots with the final state rendered cleanly.
    await capture(Shade.dark, 'goldens/action_hint_bar_dark.png');
    await capture(Shade.light, 'goldens/action_hint_bar_light.png');
  });
}
