// Headless CPU budget & zero-wakeup invariants for the workspace UI.
// Guards against idle frame burns, cross-pane rebuild fan-out, and background timer leaks
// without needing the native engine or a live macOS GUI session.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/workspace/dock/shelf_pane.dart';
import 'package:motolii/workspace/state/inspector/card_guidance.dart'
    show analyzeCardSource, clearCardGuidanceCache;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show clearEffectCodeCardsCache, codeTitleOf, readVismPack;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_header.dart';

import '../inspector/wgsl_card_fixture.dart' show wgslCard;

/// Counts dirty-widget rebuilds (optionally filtered by element) while [body] runs.
Future<int> _countRebuilds(
  WidgetTester tester,
  Future<void> Function() body, {
  bool Function(Element element)? where,
}) async {
  var count = 0;
  final prev = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
    if (where == null || where(e)) count++;
    prev?.call(e, builtOnce);
  };
  try {
    await body();
  } finally {
    debugOnRebuildDirtyWidget = prev;
  }
  return count;
}

void main() {
  group('CPU Budget 1: Idle Zero-Wakeup', () {
    testWidgets(
      'idle TimelineHeader, PanelHeader, and ValuesCard schedule 0 rebuilds over 60 frames',
      (tester) async {
        final ws = WorkspaceController();
        final doc = InspectorValues(LayerKind.shape)..numbers['v_amount'] = 0.5;
        addTearDown(() {
          doc.dispose();
          ws.dispose();
        });
        final card = wgslCard('Glow', 'amount: f32,', toneOf: () => Grey.g56);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: WorkspaceScope(
              ws: ws,
              child: InspectorScope(
                doc: doc,
                tick: 0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const PanelHeader('Inspector'),
                    TimelineHeader(
                      ws: ws,
                      zoom: 1,
                      onToggle: () {},
                      onStep: (_) {},
                      onLoop: () {},
                      onZoom: (_, {anchor, animate = true}) {},
                      onFit: () {},
                      onMark: () {},
                    ),
                    ValuesCard(card),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final rebuilds = await _countRebuilds(tester, () async {
          for (var i = 0; i < 60; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
        });
        expect(
          rebuilds,
          0,
          reason:
              'Idle UI must not trigger periodic rebuilds when nothing changes',
        );
        expect(tester.binding.hasScheduledFrame, isFalse);
      },
    );
  });

  group('CPU Budget 2: Playhead & Selection Rebuild Isolation', () {
    testWidgets(
      'scrubbing playhead 60 frames rebuilds 0 non-playhead WorkspaceScope listeners',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);

        var pickedBuilds = 0;
        var layersBuilds = 0;
        var documentBuilds = 0;
        var playheadBuilds = 0;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: WorkspaceScope(
              ws: ws,
              child: Column(
                children: [
                  Builder(
                    builder: (c) {
                      WorkspaceScope.of(c, const {WorkspaceAspect.picked});
                      pickedBuilds++;
                      return const SizedBox.shrink();
                    },
                  ),
                  Builder(
                    builder: (c) {
                      WorkspaceScope.of(c, const {WorkspaceAspect.layers});
                      layersBuilds++;
                      return const SizedBox.shrink();
                    },
                  ),
                  Builder(
                    builder: (c) {
                      WorkspaceScope.of(c, const {WorkspaceAspect.document});
                      documentBuilds++;
                      return const SizedBox.shrink();
                    },
                  ),
                  Builder(
                    builder: (c) {
                      WorkspaceScope.frameOf(c);
                      playheadBuilds++;
                      return const SizedBox.shrink();
                    },
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        pickedBuilds = layersBuilds = documentBuilds = playheadBuilds = 0;

        for (var f = 1; f <= 60; f++) {
          ws.frame = f;
          await tester.pump();
        }

        expect(
          pickedBuilds,
          0,
          reason: 'Playhead must not wake picked listeners',
        );
        expect(
          layersBuilds,
          0,
          reason: 'Playhead must not wake layers listeners',
        );
        expect(
          documentBuilds,
          0,
          reason: 'Playhead must not wake document listeners',
        );
        expect(playheadBuilds, 60);
      },
    );

    testWidgets(
      'switching between selected layers rebuilds ShelfPane(Create) 0 times',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        ws.select(1);

        tester.view.physicalSize = const Size(360, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: WorkspaceScope(
              ws: ws,
              child: const SizedBox(
                width: 360,
                height: 720,
                child: ShelfPane('Create', 'Filter create…'),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 32));

        final shelfRebuilds = await _countRebuilds(tester, () async {
          for (final id in const [2, 3, 4, 5, 6]) {
            ws.select(id);
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 32));
          }
        }, where: (e) => e.widget is ShelfPane);

        expect(
          shelfRebuilds,
          0,
          reason: 'Create shelf only cares whether anything is selected, not which layer id is active',
        );
      },
    );
  });

  group('CPU Budget 3: Inspector Slider Drag Localization', () {
    testWidgets(
      'dragging 1 slider 60 steps does not rebuild sibling ValuesCards',
      (tester) async {
        final doc = InspectorValues(LayerKind.shape)
          ..numbers['v_blur'] = 4
          ..numbers['v_glow'] = 0.5
          ..numbers['v_grain'] = 0.2;
        addTearDown(doc.dispose);

        final blurCard = wgslCard('Blur', 'blur: f32,', toneOf: () => Grey.g56);
        final glowCard = wgslCard('Glow', 'glow: f32,', toneOf: () => Grey.g56);
        final grainCard = wgslCard(
          'Grain',
          'grain: f32,',
          toneOf: () => Grey.g56,
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: InspectorScope(
              doc: doc,
              tick: 0,
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    ValuesCard(blurCard),
                    ValuesCard(glowCard),
                    ValuesCard(grainCard),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        var cardRebuilds = 0;
        final totalRebuilds = await _countRebuilds(
          tester,
          () async {
            doc.beginGesture();
            for (var i = 1; i <= 60; i++) {
              doc.set('v_blur', 4.0 + i * 0.5);
              await tester.pump();
            }
            doc.endGesture();
            await tester.pump();
          },
          where: (e) {
            if (e.widget is ValuesCard) cardRebuilds++;
            return true;
          },
        );

        expect(
          cardRebuilds,
          0,
          reason: 'Live number updates must stay inside the watched field, never rebuilding ValuesCard',
        );
        // Tight ceiling per step: watched field + readout + slider track.
        expect(
          totalRebuilds,
          lessThanOrEqualTo(60 * 8),
          reason:
              'Slider drag rebuild fan-out exceeded budget ($totalRebuilds)',
        );
      },
    );
  });

  group('CPU Budget 4: Background Timer Lifecycle Guards', () {
    test('TileLoading pauses periodic timers when window is hidden/paused', () {
      for (final path in const ['lib/widgets/primitives/tile_loading.dart']) {
        final text = File(path).readAsStringSync();
        expect(
          text.contains('AppLifecycleState.hidden') &&
              text.contains('AppLifecycleState.paused'),
          isTrue,
          reason:
              '$path runs a periodic timer without pausing while app is hidden/paused',
        );
      }
    });

    testWidgets('TileLoading settles cleanly in tests without hanging timers', (
      tester,
    ) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 120,
            height: 68,
            child: TileLoading(glyph: AppGlyphs.video),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(TileLoading), findsOneWidget);
    });
  });

  group('CPU Budget 5: Card Guidance Static Analysis Cache', () {
    test(
      'analyzeCardSource caches parsed facts by mtime and refreshes on write',
      () {
        clearCardGuidanceCache();
        addTearDown(clearCardGuidanceCache);
        final dir = Directory.systemTemp.createTempSync('motolii_card_cache_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final file = File('${dir.path}/wave.js')
          ..writeAsStringSync(
            '// --picture@leader:Leader\nfunction each(i, n, t, k) { if (!k.leader) return {}; return { x: i, rotate: t }; }\n',
          );

        final first = analyzeCardSource(file.path);
        final second = analyzeCardSource(file.path);
        expect(identical(first, second), isTrue);
        expect(first.hasEach, isTrue);
        expect(first.pictureHeaders.single.guardsUnset, isTrue);
        expect(first.outputs, containsAll(['x', 'rotate']));

        // Touch with a strictly newer mtime so the cache invalidates automatically.
        file.writeAsStringSync(
          'function relate(a, b, k) { return { opacity: 0.5 }; }\n',
        );
        file.setLastModifiedSync(
          file.lastModifiedSync().add(const Duration(seconds: 2)),
        );
        final refreshed = analyzeCardSource(file.path);
        expect(identical(first, refreshed), isFalse);
        expect(refreshed.hasEach, isFalse);
        expect(refreshed.hasRelate, isTrue);
        expect(refreshed.outputs, ['opacity']);
      },
    );

    test('readVismPack and codeTitleOf cache by mtime and refresh on edit', () {
      clearEffectCodeCardsCache();
      addTearDown(clearEffectCodeCardsCache);
      final root = Directory.systemTemp.createTempSync('motolii_vism_cache_');
      addTearDown(() => root.deleteSync(recursive: true));
      final packDir = Directory('${root.path}/Halo.vism')..createSync();
      File('${packDir.path}/main.js')
          .writeAsStringSync('// Halo: glow\nfunction each() { return {}; }\n');
      final firstPack = readVismPack(packDir.path);
      final secondPack = readVismPack(packDir.path);
      expect(firstPack, isNotNull);
      expect(identical(firstPack, secondPack), isTrue);

      final js = File('${root.path}/spin.js')
        ..writeAsStringSync('// Spin Alpha: rotates\nfunction each() {}\n');
      expect(codeTitleOf(js.path), 'Spin Alpha');
      js.writeAsStringSync('// Spin Beta: rotates\nfunction each() {}\n');
      js.setLastModifiedSync(
        js.lastModifiedSync().add(const Duration(seconds: 2)),
      );
      expect(codeTitleOf(js.path), 'Spin Beta');
    });
  });
}
