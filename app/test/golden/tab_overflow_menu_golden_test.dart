// Golden & widget test: collapsed/overflow tab strip menu matches Motolii's Dark/Light tokens.
import 'dart:io';

import 'package:docking/docking.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/workspace/window/panes.dart' show paneTabsTheme;

import '../main_tests_only.dart';

Future<void> _loadFonts() async {
  final inter = File('fonts/Inter-Regular.ttf');
  final interBold = File('fonts/Inter-SemiBold.ttf');
  if (inter.existsSync()) {
    for (final family in [
      TextStyles.sans,
      TextStyles.mono,
      'Inter',
      'Roboto',
    ]) {
      final loader = FontLoader(family)
        ..addFont(Future.value(inter.readAsBytesSync().buffer.asByteData()));
      if (interBold.existsSync()) {
        loader.addFont(
          Future.value(interBold.readAsBytesSync().buffer.asByteData()),
        );
      }
      await loader.load();
    }
  }
}

Widget _buildNarrowTabs() {
  final entries = [
    ('Media', AppGlyphs.media),
    ('Effects', AppGlyphs.effects),
    ('Fonts', AppGlyphs.fonts),
    ('Colors', AppGlyphs.colors),
    ('Create', AppGlyphs.create),
    ('Looks', AppGlyphs.copies),
  ];
  final controller = TabbedViewController([
    for (final (name, glyph) in entries)
      TabData(
        text: name,
        closable: false,
        leading: (context, status) {
          final ink = status == TabStatus.selected
              ? Grey.g95
              : (status == TabStatus.highlighted ? Grey.g91 : Grey.g56);
          return Padding(
            padding: EdgeInsets.only(right: Shape.s(5)),
            child: Glyph(glyph, size: Shape.z(12), color: ink),
          );
        },
        content: Container(
          color: WindowTokens.body,
          padding: EdgeInsets.all(Shape.s(12)),
          alignment: Alignment.topLeft,
          child: Text('$name content', style: TextStyles.label(Grey.g56)),
        ),
      ),
  ]);
  return SizedBox(
    width: 240,
    height: 220,
    child: TabbedViewTheme(
      data: paneTabsTheme(),
      child: TabbedView(controller: controller),
    ),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;

  tearDown(() {
    Grey.shade.value = Shade.dark;
  });

  testWidgets('Collapsed tab overflow menu renders cleanly in Dark & Light', (
    tester,
  ) async {
    await tester.runAsync(_loadFonts);
    const w = 280.0;
    const h = 260.0;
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
            key: ValueKey('tab-overflow-golden-root-$shade'),
            color: WindowTokens.ground,
            child: Center(
              child: KeyedSubtree(
                key: ValueKey(shade),
                child: _buildNarrowTabs(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open the hidden-tabs overflow menu button at the top-right of the tab strip.
      final button = find
          .byWidgetPredicate(
            (w) => w.runtimeType.toString() == 'TabButtonWidget',
          )
          .last;
      expect(button, findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();

      // Overflowing tabs must appear as readable menu items.
      expect(
        find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == 'TabbedViewMenuWidget',
        ),
        findsOneWidget,
      );
      expect(find.text('Looks'), findsOneWidget);

      await expectLater(
        find.byKey(ValueKey('tab-overflow-golden-root-$shade')),
        matchesGoldenFile(golden),
      );
    }

    await capture(Shade.dark, 'goldens/tab_overflow_menu_dark.png');
    await capture(Shade.light, 'goldens/tab_overflow_menu_light.png');
  });
}
