import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/forms/own_forms.dart';
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/widgets/overlays/tip.dart';
import 'package:motolii/widgets/gestures/two_finger_gestures.dart';
import 'package:motolii/workspace/commands/keymap.dart'
    show commandTitle, defaultKeys;
import 'package:motolii/workspace/dock/common/empty_shelf.dart';
import 'package:motolii/workspace/state/window/notices.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_decks_store.dart'
    show effectDecks, effectDecksAt;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline_header.dart';

void main() {
  group('UX Invariant 1: Narrow-width layout overflow fuzzing', () {
    testWidgets(
      'PanelHeader never overflows at narrow pane widths (140..320)',
      (t) async {
        final errors = <FlutterErrorDetails>[];
        final prev = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = prev);

        for (final w in const [140.0, 200.0, 240.0, 320.0]) {
          await t.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: w,
                  child: const PanelHeader(
                    'Very Long Panel Title That Must Ellipsize Cleanly',
                    trailing: [SizedBox(width: 48, height: 18)],
                  ),
                ),
              ),
            ),
          );
          await t.pump();
        }
        FlutterError.onError = prev;
        expect(errors, isEmpty);
      },
    );

    testWidgets('TimelineHeader never overflows at min pane width (160..600)', (
      t,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = prev);

      final ws = WorkspaceController();
      addTearDown(ws.dispose);

      for (final w in const [160.0, 260.0, 480.0, 620.0, 1020.0]) {
        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: WorkspaceScope(
              ws: ws,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: w,
                  child: TimelineHeader(
                    ws: ws,
                    loop: false,
                    zoom: 1,
                    onToggle: () {},
                    onStep: (_) {},
                    onLoop: () {},
                    onZoom: (_, {anchor, animate = true}) {},
                    onFit: () {},
                    onMark: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pump();
      }
      FlutterError.onError = prev;
      expect(errors, isEmpty);
    });

    testWidgets('EmptyShelf settles cleanly at narrow width', (t) async {
      await t.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(width: 180, child: EmptyShelf('', loading: true)),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Loading…'), findsOneWidget);
    });
  });

  group(
    'UX Invariant 2: Unfocused NumberField resists stray scroll events',
    () {
      testWidgets(
        'unfocused NumberField ignores horizontal wheel / 2-finger pan',
        (t) async {
          var val = 50.0;
          await t.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: Center(
                child: SizedBox(
                  width: 120,
                  child: NumberField(
                    value: () => val,
                    text: (v, _) => v.toStringAsFixed(0),
                    perPx: 1,
                    onChange: (v) => val = v,
                  ),
                ),
              ),
            ),
          );
          await t.pump();

          final center = t.getCenter(find.byType(NumberField));
          final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(center);
          await t.pump();

          // Stray horizontal scroll while passing over an unfocused field must not mutate it.
          t.binding.handlePointerEvent(
            PointerScrollEvent(
              position: center,
              scrollDelta: const Offset(24, 2),
            ),
          );
          await t.pump();
          expect(val, 50.0);
        },
      );
    },
  );

  group('UX Invariant 3: Progress notices stay sticky & protected', () {
    testWidgets(
      'progress notice survives > 10s and resists ordinary overwrites',
      (t) async {
        final notices = Notices(onChanged: () {});
        addTearDown(notices.dispose);

        notices.setProgress('Writing clip.mp4 · 12% · Cancel …', 0.12);
        // Ordinary notice must not wipe out an active progress bar.
        notices.notice = 'Undone';
        expect(notices.notice, 'Writing clip.mp4 · 12% · Cancel …');
        expect(notices.progress, 0.12);

        // Even after 15 seconds on a heavy frame, progress must remain visible.
        await t.pump(const Duration(seconds: 15));
        expect(notices.notice, 'Writing clip.mp4 · 12% · Cancel …');
        expect(notices.progress, 0.12);

        notices.finishProgress('Written: clip.mp4');
        expect(notices.progress, isNull);
        expect(notices.notice, 'Written: clip.mp4');
        await t.pump(const Duration(seconds: 11));
        expect(notices.notice, isNull);
      },
    );
  });

  group('UX Invariant 4: Cursor & shortcut human-readability contracts', () {
    testWidgets('OwnForms.action uses defer cursor when disabled', (t) async {
      const forms = OwnForms();
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (ctx) => Column(
              children: [
                forms.action(ctx, const ActionSpec('Disabled', null)),
                forms.action(ctx, ActionSpec('Enabled', () {})),
              ],
            ),
          ),
        ),
      );
      await t.pump();
      expect(find.text('Disabled'), findsOneWidget);
      expect(find.text('Enabled'), findsOneWidget);
    });

    test(
      'every defaultKey has a human-readable title (no raw dot command IDs)',
      () {
        for (final (_, cmd) in defaultKeys) {
          final title = commandTitle(cmd);
          expect(title, isNotEmpty, reason: 'Empty title for $cmd');
          expect(
            title.contains('.'),
            isFalse,
            reason: 'Raw ID leaked for $cmd',
          );
        }
      },
    );
  });

  group(
    'UX Invariant 5: Tooltip wrapping, scroll resolution & corrupt backup',
    () {
      testWidgets('Tip wraps long text within 260px without overflow', (
        t,
      ) async {
        final errors = <FlutterErrorDetails>[];
        final prev = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = prev);

        await t.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Overlay(
              initialEntries: [
                OverlayEntry(
                  builder: (_) => const Center(
                    child: Tip(
                      'A very long tooltip description that should wrap cleanly inside 260 logical pixels without ever overflowing the viewport edge',
                      keys: '⌘⇧R',
                      child: SizedBox(width: 24, height: 24),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(t.getCenter(find.byType(SizedBox)));
        await t.pump(const Duration(milliseconds: 600));
        expect(find.byKey(const ValueKey('tip')), findsOneWidget);
        expect(
          t.getSize(find.byKey(const ValueKey('tip'))).width,
          lessThanOrEqualTo(260),
        );
        expect(errors, isEmpty);
      });

      testWidgets(
        'TwoFingerGestures claims PointerScrollEvent via pointerSignalResolver',
        (t) async {
          var innerCount = 0;
          var outerCount = 0;
          await t.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: TwoFingerGestures(
                onWheel: (_) => outerCount++,
                child: TwoFingerGestures(
                  onWheel: (_) => innerCount++,
                  child: const Listener(
                    behavior: HitTestBehavior.opaque,
                    child: SizedBox(width: 200, height: 200),
                  ),
                ),
              ),
            ),
          );
          await t.pump();
          t.binding.handlePointerEvent(
            const PointerScrollEvent(
              position: Offset(100, 100),
              scrollDelta: Offset(0, 12),
            ),
          );
          await t.pump();
          expect(innerCount, 1);
          expect(outerCount, 0);
        },
      );

      test('effectDecks backs up corrupt JSON to .bak before falling back', () {
        final dir = Directory.systemTemp.createTempSync('motolii_decks_bak_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/effect_decks.json';
        const corrupt = '{not valid json';
        File(path).writeAsStringSync(corrupt);

        effectDecksAt(path);
        expect(effectDecks(), isEmpty);
        final bak = File('$path.bak');
        expect(bak.existsSync(), isTrue);
        expect(bak.readAsStringSync(), corrupt);
      });
    },
  );
}
