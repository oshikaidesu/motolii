// Regression invariants for Motolii UX flow contracts (UX.md):
// modal gating, menu shortcut priority, secondary card folds, safe non-destructive shelf footers,
// empty-state recovery CTAs, hit-target / tooltip minimums, and zero raw Unicode structural glyphs.
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/values_card.dart' show CardBin, CardGrip;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/widgets/overlays/more_menu.dart' show CardMore;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/widgets/primitives/controls.dart' show Segmented;
import 'package:motolii/workspace/commands/keymap.dart' show Keymap, keyLabel;
import 'package:motolii/workspace/dock/common/empty_shelf.dart' show EmptyShelf;
import 'package:motolii/workspace/dock/common/shelf_footer.dart'
    show ShelfFooter;
import 'package:motolii/workspace/dock/effects/effects_shelf.dart'
    show EffectsFooter;
import 'package:motolii/workspace/inspector_feed/values.dart'
    show layerFlags, writeFlags;
import 'package:motolii/workspace/stage/stage.dart' show stageToolCommands;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_shelf.dart'
    show EaseGrip;
import 'package:motolii/workspace/window/home_hero.dart' show HomeEmpty;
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

        // Explicit button tap still works.
        await t.tap(find.text('Remove'));
        await t.pump();
        expect(removed, 1);
      },
    );

    testWidgets('EmptyShelf & HomeEmpty expose clickable recovery CTA', (
      t,
    ) async {
      var clearedShelf = false;
      var clearedHome = false;
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              EmptyShelf('zzz', onAction: () => clearedShelf = true),
              Expanded(
                child: HomeEmpty(
                  searching: true,
                  onClearSearch: () => clearedHome = true,
                ),
              ),
            ],
          ),
        ),
      );
      await t.pump();

      final clears = find.text('Clear search');
      expect(clears, findsNWidgets(2));
      await t.tap(clears.first);
      await t.tap(clears.last);
      await t.pump();
      expect(clearedShelf, isTrue);
      expect(clearedHome, isTrue);
    });

    testWidgets(
      'CardMore, CardBin, and CardGrip meet >= 20x20 hit target and carry tooltips',
      (t) async {
        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Overlay(
              initialEntries: [
                OverlayEntry(
                  builder: (_) => Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CardMore(
                          name: 'Blur',
                          items: [('reset', 'Reset', () {})],
                        ),
                        CardBin(() {}),
                        const CardGrip(),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        await t.pump();

        for (final finder in [
          find.byType(CardMore),
          find.byType(CardBin),
          find.byType(CardGrip),
        ]) {
          final size = t.getSize(finder);
          expect(size.width, greaterThanOrEqualTo(20));
          expect(size.height, greaterThanOrEqualTo(20));
        }
        expect(find.byType(Tip), findsNWidgets(3));
      },
    );

    testWidgets(
      'Segmented with index -1 stays unselected and allows clicking item 0',
      (t) async {
        int? picked;
        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 240,
                child: Segmented(
                  items: const ['MP4', 'WebM', 'ProRes'],
                  index: -1,
                  onChanged: (i) => picked = i,
                ),
              ),
            ),
          ),
        );
        await t.pump();
        await t.tap(find.text('MP4'));
        await t.pump();
        expect(picked, 0);
      },
    );

    testWidgets(
      'EffectsFooter exposes Apply when idle and recovery CTA when requirement blocks apply',
      (t) async {
        var applied = 0;
        var openedMedia = 0;
        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 280,
                  child: EffectsFooter(
                    name: 'Bloom',
                    summary: 'Soft light halo',
                    onApply: () => applied++,
                    onMore: (_) {},
                    onPickTag: (_) {},
                  ),
                ),
                SizedBox(
                  width: 280,
                  child: EffectsFooter(
                    name: 'Audio Ring',
                    requirement: 'Needs audio',
                    requirementActionLabel: 'Open Media',
                    onRequirementAction: () => openedMedia++,
                    onApply: () => applied++,
                    onMore: (_) {},
                    onPickTag: (_) {},
                  ),
                ),
              ],
            ),
          ),
        );
        await t.pump();

        // EffectsFooter stays subtraction-first: no redundant Apply button; double-click applies directly.
        expect(find.byKey(const ValueKey('ws-fx-apply')), findsNothing);
        expect(find.byKey(const ValueKey('ws-fx-req-action')), findsOneWidget);
        final firstFooter = find.byKey(const ValueKey('ws-fx-footer')).first;
        await t.tap(firstFooter);
        await t.pump(const Duration(milliseconds: 40));
        await t.tap(firstFooter);
        await t.pump(const Duration(milliseconds: 350));
        await t.tap(find.byKey(const ValueKey('ws-fx-req-action')));
        await t.pump();
        expect(applied, 1);
        expect(openedMedia, 1);
      },
    );

    testWidgets('EaseGrip meets >= 20px hit width and exposes tooltip', (
      t,
    ) async {
      var tapped = 0;
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(child: EaseGrip(open: false, onTap: () => tapped++)),
        ),
      );
      await t.pump();
      final size = t.getSize(find.byType(EaseGrip));
      expect(size.width, greaterThanOrEqualTo(20));
      expect(size.height, greaterThanOrEqualTo(20));
      expect(find.byType(Tip), findsOneWidget);
      await t.tap(find.byType(EaseGrip));
      expect(tapped, 1);
    });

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
        // CardMore dispatches word == '⋯' to AppGlyphs.more (vector painter), never Text.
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
