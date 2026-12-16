// Widget test: Motolii's floating PaneOverflowMenuCard (glyphs, hover summary, selection, and Esc).
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/widgets/overlays/action_hint_bar.dart'
    show ActionHintBar;
import 'package:motolii/widgets/overlays/action_hints.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/workspace/state/window/pane.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/window/panes.dart';

List<Pane> _samplePanes() => [
  Pane(
    'Media',
    AppGlyphs.media,
    () => Padding(
      padding: EdgeInsets.all(Shape.s(12)),
      child: Text('Media shelf', style: TextStyles.label(Grey.g56)),
    ),
    at: PaneStrip.shelves,
    summary: 'media',
  ),
  Pane(
    'Effects',
    AppGlyphs.effects,
    () => Padding(
      padding: EdgeInsets.all(Shape.s(12)),
      child: Text('Effects shelf', style: TextStyles.label(Grey.g56)),
    ),
    at: PaneStrip.shelves,
    summary: 'effects',
  ),
  Pane(
    'Fonts',
    AppGlyphs.fonts,
    () => Padding(
      padding: EdgeInsets.all(Shape.s(12)),
      child: Text('Fonts shelf', style: TextStyles.label(Grey.g56)),
    ),
    at: PaneStrip.shelves,
    summary: 'fonts',
  ),
  Pane(
    'Colors',
    AppGlyphs.colors,
    () => Padding(
      padding: EdgeInsets.all(Shape.s(12)),
      child: Text('Colors shelf', style: TextStyles.label(Grey.g56)),
    ),
    at: PaneStrip.shelves,
    summary: 'colors',
  ),
  Pane(
    'Create',
    AppGlyphs.create,
    () => Padding(
      padding: EdgeInsets.all(Shape.s(12)),
      child: Text('Create shelf', style: TextStyles.label(Grey.g56)),
    ),
    at: PaneStrip.shelves,
    summary: 'create',
  ),
  Pane(
    'Looks',
    AppGlyphs.copies,
    () => Padding(
      padding: EdgeInsets.all(Shape.s(12)),
      child: Text('Looks shelf', style: TextStyles.label(Grey.g56)),
    ),
    at: PaneStrip.shelves,
    summary: 'looks',
  ),
  Pane(
    'Auto Lyric',
    null,
    () => Padding(
      padding: EdgeInsets.all(Shape.s(12)),
      child: Text('Auto Lyric Vism', style: TextStyles.label(Grey.g56)),
    ),
    at: PaneStrip.shelves,
    tone: InspectorSkin.toneTime,
    summary: 'auto lyric',
  ),
];

void main() {
  tearDown(() {
    Grey.shade.value = Shade.dark;
    GuideTranslator.targetLocaleOverride = null;
    ActionHintsController.instance.clear();
    ActionHintsController.instance.setBaseline(const []);
    ActionHintsController.instance.setBaselinePane(null);
    ActionHintsController.instance.syncLanguage();
  });

  testWidgets(
    'Collapsed tab overflow menu renders with pane glyphs in Dark & Light and supports hover summary, selection, and Esc',
    (tester) async {
      const w = 320.0;
      const h = 320.0;
      tester.view.physicalSize = const Size(w * 2, h * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.reset);

      GuideTranslator.targetLocaleOverride = 'ja';
      ActionHintsController.instance.syncLanguage();

      Future<void> verify(Shade shade) async {
        Grey.shade.value = shade;
        final ws = WorkspaceController()..panes = _samplePanes();
        addTearDown(ws.dispose);

        await tester.pumpWidget(
          WorkspaceScope(
            ws: ws,
            child: WidgetsApp(
              color: Grey.g07,
              debugShowCheckedModeBanner: false,
              pageRouteBuilder: <T>(settings, builder) =>
                  PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
              home: ColoredBox(
                color: WindowTokens.ground,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.all(Shape.s(12)),
                        child: Center(
                          child: SizedBox(
                            width: 170,
                            height: 256,
                            child: Panes(
                              key: ValueKey('panes-$shade'),
                              panes: ws.panes,
                              workspaces: {
                                'Default': (
                                  (strip) => strip(PaneStrip.shelves),
                                  const ['Media'],
                                ),
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                    const ActionHintBar(),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap Motolii's 3-dot overflow button (last TabButtonWidget in the narrow strip).
        final button = find
            .byWidgetPredicate(
              (w) => w.runtimeType.toString() == 'TabButtonWidget',
            )
            .last;
        expect(button, findsOneWidget);
        await tester.tap(button);
        await tester.pumpAndSettle();

        // Motolii's floating card opens with icons + names for built-ins and Vism badge.
        final menu = find.byKey(const ValueKey('ws-tab-overflow-menu'));
        expect(menu, findsOneWidget);
        expect(
          find.descendant(of: menu, matching: find.byType(Glyph)),
          findsNWidgets(6),
        );
        expect(
          find.byKey(const ValueKey('ws-tab-overflow-item:Looks')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ws-tab-overflow-item:Auto Lyric')),
          findsOneWidget,
        );

        // Hovering an item in the overflow menu updates the bottom bar with its 1-line JA summary.
        final pointer = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await pointer.addPointer(location: Offset.zero);
        await pointer.moveTo(
          tester.getCenter(
            find.byKey(const ValueKey('ws-tab-overflow-item:Colors')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('塗り・グラデ編集とカラーパレット'), findsOneWidget);

        // Esc dismisses the floating menu cleanly.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(menu, findsNothing);

        // Re-open and pick Looks -> switches active tab and closes menu.
        await tester.tap(button);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('ws-tab-overflow-item:Looks')),
        );
        await tester.pumpAndSettle();
        expect(menu, findsNothing);
        expect(find.text('Looks shelf'), findsOneWidget);

        await pointer.removePointer();
      }

      await verify(Shade.dark);
      await verify(Shade.light);
    },
  );
}
