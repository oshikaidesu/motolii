// Tests TopBar new-project button separation, Settings open state highlight, and AppGlyphs.gear rendering.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/primitives/controls.dart' show IconPress;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/workspace/commands/keymap.dart' show CommandIntent;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/top_bar/top_bar.dart';

void main() {
  testWidgets(
    'TopBar renders separated ws-new-project button and reflects Settings open state',
    (tester) async {
      final ws = WorkspaceController()..document = 'Demo.motolii';
      addTearDown(ws.dispose);

      tester.view.physicalSize = const Size(1240, 200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final invoked = <String>[];
      Widget wrap({bool? settingsOpen}) => Directionality(
        textDirection: TextDirection.ltr,
        child: Actions(
          actions: {
            CommandIntent: CallbackAction<CommandIntent>(
              onInvoke: (i) {
                invoked.add(i.name);
                return null;
              },
            ),
          },
          child: Overlay(
            key: ValueKey(settingsOpen),
            initialEntries: [
              OverlayEntry(
                builder: (_) => WorkspaceScope(
                  ws: ws,
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 1200,
                      height: WindowTokens.topBar,
                      child: TopBar(settingsOpen: settingsOpen),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      await tester.pumpWidget(wrap(settingsOpen: false));
      await tester.pump();

      final newBtn = tester.widget<IconPress>(
        find.byKey(const ValueKey('ws-new-project')),
      );
      expect(newBtn.tip, 'New Project');
      expect(newBtn.rest, WindowTokens.well);

      final settingsClosed = tester.widget<IconPress>(
        find.byKey(const ValueKey('ws-settings')),
      );
      expect(settingsClosed.lit, isFalse);

      await tester.tap(find.byKey(const ValueKey('ws-new-project')));
      await tester.tap(find.byKey(const ValueKey('ws-settings')));
      await tester.pump();
      expect(invoked, ['file.new', 'file.settings']);

      await tester.pumpWidget(wrap(settingsOpen: true));
      await tester.pump();
      final settingsOpen = tester.widget<IconPress>(
        find.byKey(const ValueKey('ws-settings')),
      );
      expect(settingsOpen.lit, isTrue);
    },
  );

  testWidgets(
    'AppGlyphs.gear and AppGlyphs.check paint without throwing at 11..24px',
    (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            children: [
              for (final sz in const [11.0, 12.0, 14.0, 24.0]) ...[
                Glyph(AppGlyphs.gear, size: sz, color: Grey.g91),
                Glyph(AppGlyphs.check, size: sz, color: Grey.g91),
              ],
            ],
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
