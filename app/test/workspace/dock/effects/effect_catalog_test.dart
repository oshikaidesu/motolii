// Pure-Dart unit tests for effect catalog: EmpiricalWeightsStore cache,
// cleanEffectSummary, EffectSimilarityIndex IDF similarity, and 5-tier search ranking.
import 'dart:io';

import 'package:flutter/widgets.dart' show Offset, SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/shelf/empirical_weights_store.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/common/filter_chips.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/effects/effect_catalog.dart';
import 'package:motolii/workspace/dock/effects/effect_commands.dart';
import 'package:motolii/workspace/dock/effects/effects_controller.dart';
import 'package:motolii/workspace/state/layer.dart' show Layer, LayerKind;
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

  group('EffectCommands intent target menu', () {
    test('exposes target layer name and Apply to Whole Screen for file effects when a layer is selected', () {
      final tmp = Directory.systemTemp.createTempSync('motolii_fx_cmd_');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final wgsl = File('${tmp.path}/tint.wgsl')..writeAsStringSync('// wgsl');

      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      ws.layers.add(Layer(7, 'Hero Group', LayerKind.group, 0, 120, const []));
      ws.select(7);

      final tags = ShelfTags();
      final mem = ShelfMemory(fxOrderSeed: 1);
      final c = ShelfContext('Effects', mem, '', ws, (_) {}, () {});
      final ctrl = EffectsController(tags);
      final cmds = EffectCommands(c, ctrl);
      final entry = _entry(wgsl.path, 'Tint');
      final listing = effectListing(
        c: c,
        tags: tags,
        every: [entry],
        seen: {wgsl.path: ShelfItem(wgsl.path, 'Tint', from: 'screen')},
      );

      final items = cmds.menuItems(
        listing,
        entry,
        tags: () {},
        rename: () {},
        newDeck: (_) {},
      );
      final labels = items.map((m) => m.label).toList();
      expect(labels, contains('Add to Hero Group'));
      expect(labels, contains('Apply to Whole Screen'));

      ws.select(null);
      final unselectedLabels = cmds
          .menuItems(
            listing,
            entry,
            tags: () {},
            rename: () {},
            newDeck: (_) {},
          )
          .map((m) => m.label)
          .toList();
      expect(unselectedLabels, contains('Add to Whole Screen'));
      expect(unselectedLabels, isNot(contains('Apply to Whole Screen')));

      // Saved Look preset files must not expose "Apply to Whole Screen" and target "New Layer" when unselected.
      final lookFile = File('${tmp.path}/cinematic.motolii')
        ..writeAsStringSync('{}');
      final lookEntry = _entry(lookFile.path, 'Cinematic', label: 'Look');
      final thingEntry = _entry('blur', 'Blur', label: 'Layer');
      ws.select(7);
      final lookSelectedLabels = cmds
          .menuItems(
            listing,
            lookEntry,
            tags: () {},
            rename: () {},
            newDeck: (_) {},
          )
          .map((m) => m.label)
          .toList();
      expect(lookSelectedLabels, contains('Add to Hero Group'));
      expect(lookSelectedLabels, isNot(contains('Apply to Whole Screen')));

      ws.select(null);
      final lookUnselectedLabels = cmds
          .menuItems(
            listing,
            lookEntry,
            tags: () {},
            rename: () {},
            newDeck: (_) {},
          )
          .map((m) => m.label)
          .toList();
      expect(lookUnselectedLabels, contains('Add to New Layer'));
      final thingUnselectedLabels = cmds
          .menuItems(
            listing,
            thingEntry,
            tags: () {},
            rename: () {},
            newDeck: (_) {},
          )
          .map((m) => m.label)
          .toList();
      expect(thingUnselectedLabels, contains('Add to New Layer'));
    });
  });
}
