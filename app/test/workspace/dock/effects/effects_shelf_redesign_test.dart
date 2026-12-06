// Unit & widget tests for Area 4 (Effects Shelf redesign):
// - EmpiricalWeightsStore 4,096-entry session cache without eviction thrash
// - cleanEffectSummary developer junk removal
// - EffectSimilarityIndex IDF-weighted hybrid similarity & map stability
// - 5-tier search ranking, visual tag priority, stratified discovery order
// - ShelfSearchField compact hint & `#` tag trigger
// - EffectsFooter subtraction layout, Dead-Click elimination, Similar drawer
// - ShelfMapView narrow portrait k >= 12, 0ms Listener tap, and live hover/picked boost
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/shelf/empirical_weights_store.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_search_field.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/effects/effect_catalog.dart';
import 'package:motolii/workspace/dock/effects/effects_shelf.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/map/shelf_map_view.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;
import 'package:motolii/workspace/state/workspace_controller.dart';

EffectEntry _entry(
  String id,
  String name, {
  String label = 'Stylize',
  bool on = false,
  String said = '',
}) => (
  id: id,
  name: name,
  label: label,
  tile: (_, _) => const SizedBox.shrink(),
  on: on,
  apply: () {},
  said: said,
);

void main() {
  group('EmpiricalWeightsStore session cache', () {
    test('retains 1,405+ entries without eviction and skips repeated statSync until invalidate', () {
      final tmp = Directory.systemTemp.createTempSync('motolii_emp_1405_');
      addTearDown(() {
        EmpiricalWeightsStore.cacheDirOverride = null;
        EmpiricalWeightsStore.invalidate();
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      EmpiricalWeightsStore.cacheDirOverride = tmp.path;
      EmpiricalWeightsStore.invalidate();

      // Create one real script file plus 1,404 virtual paths (negative-cached).
      final real = File('${tmp.path}/real_fx.fs')..writeAsStringSync('// ok');
      expect(
        EmpiricalWeightsStore.saveProfile(
          real.path,
          const EmpiricalEffectProfile(
            weights: {'radius': 7.5},
            visualTags: ['blur'],
          ),
        ),
        isTrue,
      );

      for (var i = 0; i < 1404; i++) {
        expect(
          EmpiricalWeightsStore.readProfile('${tmp.path}/missing_$i.fs'),
          isNull,
        );
      }

      // All 1,405 entries remain cached (ceiling is 4,096, never evicting at 256).
      expect(EmpiricalWeightsStore.cachedEntryCount, 1405);

      // Delete the file on disk: session cache still returns profile without statSync until invalidate().
      real.deleteSync();
      final cached = EmpiricalWeightsStore.readProfile(real.path);
      expect(cached, isNotNull);
      expect(cached!.visualTags, ['blur']);

      // Explicit invalidate clears the cache and reflects disk state.
      EmpiricalWeightsStore.invalidate(real.path);
      expect(EmpiricalWeightsStore.readProfile(real.path), isNull);
    });
  });

  group('cleanEffectSummary', () {
    test('strips licenses, copyrights, provenance, slugs, and pass noise', () {
      expect(
        cleanEffectSummary(
          "Sashimono Edit's 縁のぼかし (border_blur, ぼかし; MIT, src/sashimono/effects/builtin.py), made an ISF effect by shelves/effects/sources/from_sashimono.py",
          name: 'Border Blur',
        ),
        '縁のぼかし',
      );
      expect(
        cleanEffectSummary(
          "Noise: AbsentMotion's noise (Apache-2.0, Copyright 2026 The AbsentMotion authors, github.com/Comett1225/AbsentMotion), its SkSL made WGSL by Skia's skslc (shelves/effects/sources/from_absent.py)",
          name: 'Noise',
        ),
        '',
      );
      expect(
        cleanEffectSummary(
          "Threshold: Shader Lab's (Apache-2.0, Copyright 2026 basement.studio LLC, github.com/basementstudio/shader-lab), by three.js's own builder",
          name: 'Threshold',
        ),
        '',
      );
      expect(
        cleanEffectSummary(
          "Borders round what is seen, each round the one before (Alight Motion's Multi-Border): pixi-filters' OutlineFilter (MIT, Copyright (c) 2013-2025 Mathew Groves), its fragment shader's lines",
          name: 'Multi-Border',
        ),
        'Borders round what is seen, each round the one before',
      );
      expect(cleanEffectSummary('PASSINDEX is 0'), '');
      expect(cleanEffectSummary('Pass 2'), '');
      expect(cleanEffectSummary('Applies to selected layer'), '');
      expect(cleanEffectSummary('BSD-3 Copyright 2025 Foo'), '');
      expect(cleanEffectSummary('GPL v3 licensed shader'), '');
      expect(
        cleanEffectSummary('Bayer style dithering', name: 'Dither-Bayer'),
        'Bayer style dithering',
      );
      expect(
        cleanEffectSummary(
          'Holds the output on the captured freeze frame',
          name: 'Freeze Frame',
        ),
        'Holds the output on the captured freeze frame',
      );
    });
  });

  group('EffectSimilarityIndex hybrid similarity', () {
    test('weights rare IDF tags above common/meta tags and stays stable across map open/close', () {
      final pool = <EffectEntry>[
        _entry('fx/gaussian_blur.fs', 'Gaussian Blur', label: 'Blur'),
        _entry('fx/radial_blur.fs', 'Radial Blur', label: 'Blur'),
        _entry('fx/bokeh_blur.fs', 'Bokeh Blur', label: 'Blur'),
        _entry('fx/halftone_dots.fs', 'Halftone Dots', label: 'Stylize'),
        _entry('fx/halftone_lines.fs', 'Halftone Lines', label: 'Stylize'),
        for (var i = 0; i < 40; i++)
          _entry('fx/gen_$i.fs', 'Pattern $i', label: 'Generate'),
      ];
      final tagMap = <String, Set<String>>{
        'fx/gaussian_blur.fs': {'blur', 'soft', 'time'},
        'fx/radial_blur.fs': {'blur', 'radial', 'time'},
        'fx/bokeh_blur.fs': {'blur', 'soft', 'lens', 'time'},
        'fx/halftone_dots.fs': {'halftone', 'retro', 'time'},
        'fx/halftone_lines.fs': {'halftone', 'retro', 'time'},
        for (var i = 0; i < 40; i++)
          'fx/gen_$i.fs': {'time', 'generator', 'pass'},
      };

      final index = EffectSimilarityIndex(
        pool,
        tagsOf: (id) => tagMap[id] ?? const {},
      );

      // Rare visual tag ('halftone', df=2) has much higher IDF than ubiquitous meta tag ('time', df=45).
      expect(index.idfOf('halftone'), greaterThan(index.idfOf('time') * 5));

      final withoutMap = index.similarTo(pool[0], limit: 5);
      expect(withoutMap, isNotEmpty);
      // Both Bokeh Blur and Radial Blur share 'blur' + Blur category + 'blur' name token.
      expect(withoutMap.take(2).map((e) => e.id).toSet(), {
        'fx/bokeh_blur.fs',
        'fx/radial_blur.fs',
      });
      // Bokeh Blur shares rare 'soft' tag too, so it leads.
      expect(withoutMap.first.id, 'fx/bokeh_blur.fs');

      // Adding map coordinates adds only a 0..2.0 proximity bonus so semantic top matches stay stable.
      final withMap = index.similarTo(
        pool[0],
        mapPlaces: {
          'fx/gaussian_blur.fs': const Offset(100, 100),
          'fx/bokeh_blur.fs': const Offset(110, 105),
          'fx/radial_blur.fs': const Offset(118, 112),
          'fx/gen_0.fs': const Offset(
            101,
            100,
          ), // closest on map, but no shared visual tags/category/name
        },
        limit: 5,
      );
      expect(withMap.first.id, 'fx/bokeh_blur.fs');
      expect(withMap[1].id, 'fx/radial_blur.fs');
    });
  });

  group('effectListing ranking, tags, and stratified discovery order', () {
    test('ranks search hits: exact -> prefix -> word boundary -> substring -> tag -> description', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final tags = ShelfTags();
      final mem = ShelfMemory(fxOrderSeed: 7);
      final c = ShelfContext('Effects', mem, 'blur', ws, (_) {}, () {});

      final seen = <String, ShelfItem>{
        'desc': ShelfItem(
          'desc',
          'Soft Lens',
          picture: 'p.png',
          about: 'Adds a gentle blur halo to bright edges',
          from: 'screen',
        ),
        'tag': ShelfItem(
          'tag',
          'Bokeh',
          picture: 'p.png',
          tags: {'blur'},
          from: 'screen',
        ),
        'sub': ShelfItem('sub', 'Unblur', picture: 'p.png', from: 'screen'),
        'bound': ShelfItem(
          'bound',
          'Gaussian Blur',
          picture: 'p.png',
          from: 'screen',
        ),
        'prefix': ShelfItem(
          'prefix',
          'Blur Radial',
          picture: 'p.png',
          from: 'screen',
        ),
        'exact': ShelfItem('exact', 'Blur', picture: 'p.png', from: 'screen'),
      };
      final every = [
        for (final s in seen.values) _entry(s.id, s.name, label: 'Blur'),
      ];

      final listing = effectListing(c: c, tags: tags, every: every, seen: seen);
      expect(listing.shown.map((e) => e.id).toList(), [
        'exact',
        'prefix',
        'bound',
        'sub',
        'tag',
        'desc',
      ]);
    });

    test('places Tier 1 working effects before Tier 2 same/unrendered effects in discovery order', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final tags = ShelfTags();
      final mem = ShelfMemory(fxOrderSeed: 42);
      final c = ShelfContext('Effects', mem, '', ws, (_) {}, () {});

      final seen = <String, ShelfItem>{
        for (var i = 0; i < 10; i++)
          'same_$i': ShelfItem(
            'same_$i',
            'A_Broken_$i',
            picture: 'p.png',
            same: true,
            from: 'screen',
          ),
        for (var i = 0; i < 6; i++)
          'unrendered_$i': ShelfItem(
            'unrendered_$i',
            'B_Pending_$i',
            picture: '',
            same: false,
            from: 'screen',
          ),
        for (var i = 0; i < 10; i++)
          'good_$i': ShelfItem(
            'good_$i',
            'Z_Working_$i',
            picture: 'ok_$i.png',
            same: false,
            from: 'screen',
          ),
      };
      final every = [
        for (final s in seen.values) _entry(s.id, s.name, label: 'Stylize'),
      ];

      final listing = effectListing(c: c, tags: tags, every: every, seen: seen);
      final ids = listing.shown.map((e) => e.id).toList();
      // Every Tier 1 working effect must precede every Tier 2 (same or unrendered) effect.
      for (var i = 0; i < 10; i++) {
        expect(ids[i], startsWith('good_'));
      }
      for (var i = 10; i < ids.length; i++) {
        expect(ids[i], isNot(startsWith('good_')));
      }

      // Different session seeds produce different Tier 1 permutations.
      final mem2 = ShelfMemory(fxOrderSeed: 99);
      final c2 = ShelfContext('Effects', mem2, '', ws, (_) {}, () {});
      final listing2 = effectListing(
        c: c2,
        tags: tags,
        every: every,
        seen: seen,
      );
      expect(
        listing2.shown.take(10).map((e) => e.id).toList(),
        isNot(equals(ids.take(10).toList())),
      );
      expect(ShelfMemory().fxOrderSeed, isNonZero);
    });

    test('prioritizes expressive visual tags over technical meta tags (#time, #generator, #pass)', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final tags = ShelfTags();
      final mem = ShelfMemory(fxOrderSeed: 3);
      final c = ShelfContext('Effects', mem, '', ws, (_) {}, () {});

      final seen = <String, ShelfItem>{
        for (var i = 0; i < 10; i++)
          'fx_$i': ShelfItem(
            'fx_$i',
            'FX $i',
            picture: 'p.png',
            tags: {
              'time',
              'generator',
              'pass',
              if (i < 4) 'glow',
              if (i < 3) 'blur',
              if (i < 2) 'glitch',
            },
            from: 'screen',
          ),
      };
      final every = [for (final s in seen.values) _entry(s.id, s.name)];
      final listing = effectListing(c: c, tags: tags, every: every, seen: seen);
      final keys = listing.tagChips.map((e) => e.key).toList();

      expect(keys.indexOf('#glow'), lessThan(keys.indexOf('#time')));
      expect(keys.indexOf('#blur'), lessThan(keys.indexOf('#generator')));
      expect(keys.indexOf('#glitch'), lessThan(keys.indexOf('#pass')));

      expect(
        pickCuratedFooterTags([
          'time',
          'pass',
          'generator',
          'glow',
          'blur',
          'retro',
        ], max: 4),
        ['blur', 'glow', 'retro', 'generator'],
      );
      expect(
        filterChipDisplayPriority('#blur'),
        lessThan(filterChipDisplayPriority('#time')),
      );
    });
  });

  group('ShelfSearchField tag trigger & compact placeholder', () {
    testWidgets('shortens verbose effects hint and toggles # tag trigger', (
      tester,
    ) async {
      final ctrl = TextEditingController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: ColoredBox(
            color: WindowTokens.body,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 280,
                child: ShelfSearchField(
                  controller: ctrl,
                  hint: 'Search effects or #tag (e.g. #glow #blur)',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Search effects, #tags'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('ws-search-tag-trigger')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('ws-search-tag-trigger')));
      await tester.pump();
      expect(ctrl.text, '#');

      // Second tap toggles bare '#' off cleanly.
      await tester.tap(find.byKey(const ValueKey('ws-search-tag-trigger')));
      await tester.pump();
      expect(ctrl.text, '');
    });
  });

  group('EffectsFooter subtraction & direct interaction', () {
    testWidgets(
      'hides Similar when empty, shows Remove only when applied, and expands Related drawer',
      (tester) async {
        var expanded = false;
        var removed = 0;
        var filtered = 0;
        String? picked;
        String? applied;
        String? hovered;

        Widget buildFooter({
          required bool isApplied,
          required List<SimilarEffectItem> similar,
          String requirement = '',
        }) => WidgetsApp(
          color: Grey.g07,
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: StatefulBuilder(
            builder: (_, setState) => ColoredBox(
              color: WindowTokens.body,
              child: Align(
                alignment: Alignment.bottomLeft,
                child: SizedBox(
                  width: 280,
                  child: EffectsFooter(
                    name: 'Gaussian Blur',
                    requirement: requirement,
                    summary: 'Smooth directional softening',
                    tags: const ['blur', 'glow', 'soft'],
                    isApplied: isApplied,
                    onRemove: isApplied ? () => removed++ : null,
                    onMore: (_) {},
                    onPickTag: (_) {},
                    similar: similar,
                    similarExpanded: expanded,
                    onToggleSimilar: similar.isEmpty
                        ? null
                        : () => setState(() => expanded = !expanded),
                    onFilterRelated: similar.isEmpty ? null : () => filtered++,
                  ),
                ),
              ),
            ),
          ),
        );

        // 1. Zero similar candidates -> Similar disclosure is completely absent (no Dead Click).
        await tester.pumpWidget(
          buildFooter(
            isApplied: false,
            similar: const [],
            requirement: 'Needs audio',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('ws-fx-similar-toggle')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('ws-fx-remove')), findsNothing);
        expect(find.text('Needs audio'), findsOneWidget);
        expect(find.text('Smooth directional softening'), findsNothing);

        // 2. Applied + similar candidates -> Remove works, Similar expands with Related (N) and Filter ↗.
        final similarItems = [
          for (var i = 0; i < 4; i++)
            SimilarEffectItem(
              id: 'sim_$i',
              name: 'Radial Blur $i',
              label: 'Blur',
              picture: '',
              onPick: () => picked = 'sim_$i',
              onApply: () => applied = 'sim_$i',
              onHover: (h) => hovered = h ? 'sim_$i' : null,
            ),
        ];
        await tester.pumpWidget(
          buildFooter(isApplied: true, similar: similarItems),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('ws-fx-remove')));
        expect(removed, 1);

        await tester.tap(find.byKey(const ValueKey('ws-fx-similar-toggle')));
        await tester.pumpAndSettle();
        expect(find.text('Related (4)'), findsOneWidget);
        expect(find.text('Filter ↗'), findsOneWidget);

        // Filter ↗ works.
        await tester.tap(find.byKey(const ValueKey('ws-fx-similar-filter')));
        expect(filtered, 1);

        // Hover triggers stage tryOn callback; card supports Draggable<VoidCallback>.
        final cardFinder = find.byKey(const ValueKey('ws-fx-similar-sim_0'));
        expect(
          find.ancestor(
            of: cardFinder,
            matching: find.byType(Draggable<VoidCallback>),
          ),
          findsOneWidget,
        );
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: tester.getCenter(cardFinder));
        addTearDown(mouse.removePointer);
        await tester.pump();
        expect(hovered, 'sim_0');

        // Single click picks immediately.
        await tester.tap(cardFinder);
        await tester.pump();
        expect(picked, 'sim_0');

        // Double click applies.
        await tester.tap(cardFinder);
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(cardFinder);
        await tester.pump(const Duration(milliseconds: 350));
        expect(applied, 'sim_0');
      },
    );
  });

  group('ShelfMapView narrow k >= 12, 0ms Listener tap, and live boost', () {
    testWidgets(
      'narrow 280px map keeps >= 12 similar items, disables boundary arrows, and taps at 0ms',
      (tester) async {
        tester.view.physicalSize = const Size(280, 560);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final map = ShelfMap('narrow_fx');
        addTearDown(map.dispose);
        final positions = <String, Offset>{};
        final names = <String, String>{};
        final groups = <String, String>{};
        final tiles = <(String, Widget)>[];
        for (var i = 0; i < 24; i++) {
          final a = i * 2.39996;
          final r = 20 + math.sqrt(i) * 28;
          final id = 'fx_$i';
          positions[id] = Offset(200 + math.cos(a) * r, 200 + math.sin(a) * r);
          names[id] = 'Effect $i';
          groups[id] = i.isEven ? 'Blur' : 'Glow';
          tiles.add((id, ColoredBox(color: WindowTokens.card)));
        }
        map.places.value = positions;

        String? picked = 'fx_0';
        String? hoveredOnStage;
        final boostedIds = <String>{};

        await tester.pumpWidget(
          WidgetsApp(
            color: Grey.g07,
            debugShowCheckedModeBanner: false,
            pageRouteBuilder: <T>(settings, builder) =>
                PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
            home: StatefulBuilder(
              builder: (_, setState) => ColoredBox(
                color: WindowTokens.body,
                child: ShelfMapView(
                  map,
                  tiles,
                  aspect: 16 / 9,
                  picked: picked,
                  names: names,
                  groups: groups,
                  press: (id) => setState(() => picked = id),
                  onHover: (id) => hoveredOnStage = id,
                  tileBuilder:
                      (
                        id,
                        _, {
                        required picked,
                        required hovered,
                        required animate,
                        required boost,
                      }) {
                        if (boost && animate) boostedIds.add(id);
                        return ColoredBox(color: WindowTokens.card);
                      },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Even at 280px width, similarity list must hold >= 12 items (never collapsed to 3).
        final alike = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key as ValueKey<String>).value.startsWith(
                'ws-alike-narrow_fx-',
              ),
        );
        expect(alike.evaluate().length, greaterThanOrEqualTo(12));

        // Picked tile is always boosted and animated.
        expect(boostedIds, contains('fx_0'));

        // At index 0, tapping prev does nothing (disabled); tapping next advances selection.
        await tester.tap(find.byKey(const ValueKey('ws-map-narrow_fx-prev')));
        await tester.pumpAndSettle();
        expect(picked, 'fx_0');

        await tester.tap(find.byKey(const ValueKey('ws-map-narrow_fx-next')));
        await tester.pumpAndSettle();
        expect(picked, isNot('fx_0'));

        // Hovering a tile triggers onHover (stage tryOn) and boosts it.
        final targetTile = find.byKey(const ValueKey('ws-map-narrow_fx-fx_1'));
        if (targetTile.evaluate().isNotEmpty) {
          final center = tester.getCenter(targetTile);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: center);
          addTearDown(mouse.removePointer);
          await tester.pump();
          expect(hoveredOnStage, 'fx_1');
          expect(boostedIds, contains('fx_1'));

          // Short pointer tap (< 6px) selects immediately via Listener with 0ms latency.
          await tester.tapAt(center);
          await tester.pump();
          expect(picked, 'fx_1');
        }
      },
    );
  });
}
