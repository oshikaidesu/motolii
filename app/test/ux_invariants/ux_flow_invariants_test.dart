// Regression invariants for Motolii UX flow contracts:
// menu shortcut priority, inspector flag round-trip, modal gating,
// safe non-destructive shelf footers, and zero raw tofu-risk Unicode structural glyphs.
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/workspace/commands/keymap.dart' show Keymap, keyLabel;
import 'package:motolii/workspace/dock/common/shelf_footer.dart'
    show ShelfFooter;
import 'package:motolii/workspace/inspector_feed/values.dart'
    show layerFlags, writeFlags;
import 'package:motolii/workspace/stage/stage.dart' show stageToolCommands;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/window/settings/settings_popover.dart'
    show HomeSettingsPopover;

void main() {
  group('UX Flow Invariants (UX.md)', () {
    test('Keymap.menuKeyOf prefers modifier-bearing shortcut for OS menus', () {
      final km = Keymap.load();
      final rename = km.menuKeyOf('thing.rename');
      expect(rename, isNotNull);
      expect(rename!.meta || rename.control, isTrue);
      expect(rename.trigger, LogicalKeyboardKey.keyR);

      final zoomBack = km.menuKeyOf('zoom.back');
      expect(zoomBack, isNotNull);
      expect(zoomBack!.alt, isTrue);
      expect(keyLabel(zoomBack), isNotEmpty);
    });

    test('every inspector view flag in lib/inspector round-trips through writeFlags with zero notice', () {
      final root = Directory('lib/inspector');
      expect(root.existsSync(), isTrue);
      final callRx = RegExp(r"\.flag\(\s*'([^'$]+)'");
      final constRx = RegExp(r"Flag\s*=\s*'([^'$]+)'");
      final flags = <String>{'v.Blur.fold.Composite', 'fold.Transform'};
      for (final ent in root.listSync(recursive: true)) {
        if (ent is! File || !ent.path.endsWith('.dart')) continue;
        final src = ent.readAsStringSync();
        for (final rx in [callRx, constRx]) {
          for (final m in rx.allMatches(src)) {
            final name = m.group(1);
            if (name != null && name.isNotEmpty) flags.add(name);
          }
        }
      }
      expect(flags.length, greaterThanOrEqualTo(5));
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      for (final flag in flags) {
        expect(writeFlags(ws, {flag: true}), isTrue, reason: flag);
        expect(layerFlags(ws)[flag], isTrue, reason: flag);
        expect(ws.notice, isNull, reason: 'writeFlags refused $flag');
      }
    });

    testWidgets(
      'HomeSettingsPopover registers ModalCard.isAnyOpen while open and releases on dispose',
      (t) async {
        expect(ModalCard.isAnyOpen, isFalse);
        await t.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(900, 700)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Overlay(
                initialEntries: [
                  OverlayEntry(
                    builder: (_) => Center(
                      child: HomeSettingsPopover(
                        folder: '/tmp',
                        onFolder: null,
                        onSkin: (_) {},
                        onClose: () {},
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await t.pump();
        expect(ModalCard.isAnyOpen, isTrue);

        await t.pumpWidget(const SizedBox.shrink());
        await t.pump();
        expect(ModalCard.isAnyOpen, isFalse);
      },
    );

    testWidgets(
      'ShelfFooter with allowDoubleTapAction: false never fires destructive action on double-tap',
      (t) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        var removed = 0;
        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: WorkspaceScope(
              ws: ws,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: 320,
                  child: ShelfFooter(
                    title: 'Warm Sunset',
                    meta: 'Yours · 5 colors',
                    action: 'Remove',
                    allowDoubleTapAction: false,
                    showActionButton: true,
                    onAction: () => removed++,
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();

        final titlePos = t.getCenter(find.text('Warm Sunset'));
        await t.tapAt(titlePos);
        await t.pump(const Duration(milliseconds: 50));
        await t.tapAt(titlePos);
        await t.pumpAndSettle();
        expect(removed, 0);

        await t.tap(find.text('Remove'));
        await t.pump();
        expect(removed, 1);
      },
    );

    test(
      'selecting tool.camera only switches stage.tool without notice/mutation',
      () {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        stageToolCommands(ws)['tool.camera']!();
        expect(ws.viewOf('stage.tool', 0), greaterThan(0));
        expect(ws.notice, isNull);
      },
    );

    test('no raw tofu-risk Unicode structural glyph (⋯, ☰, ✕, ✖, ⚙, ⌕) is rendered via Text in lib/', () {
      const forbidden = ['⋯', '☰', '✕', '✖', '⚙', '⌕'];
      final hits = <String>[];
      for (final entity in Directory('lib').listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        if (entity.path.endsWith('more_menu.dart') ||
            entity.path.endsWith('ease_side.dart')) {
          continue;
        }
        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trimLeft();
          if (trimmed.startsWith('//')) continue;
          for (final ch in forbidden) {
            if (trimmed.contains("'$ch'") || trimmed.contains('"$ch"')) {
              hits.add('${entity.path}:${i + 1} ($ch)');
            }
          }
        }
      }
      expect(hits, isEmpty);
    });
  });
}
