// Pure-Dart unit tests for InspectorKey/InspectorRoute protocol, fast-path diff predicate,
// instance-scoped Inspector caches/memory, propOf mapping, and randomizedParameterValue.
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart'
    show randomizedParameterValue;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_panel.dart'
    show InspectorPanelMemory;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/workspace/inspector_feed/cards.dart'
    show InspectorCardCache, invalidateCardCache;
import 'package:motolii/workspace/inspector_feed/panel.dart'
    show isModNumericProp, isNumericOnlyInspectorDiff;

import 'wgsl_card_fixture.dart' show wgslCard;

Color _tone() => const Color(0xFF7FB8B0);

const _sampleWgsl = '''
struct Look {
  amount: f32, // @range(0, 100) @default(50)
}
''';

void main() {
  group('InspectorKey & InspectorRoute protocol', () {
    test('encodes and decodes value and keyframe watcher keys', () {
      expect(InspectorKey.value('opacity'), 'v_opacity');
      expect(InspectorKey.keyed('v_opacity'), 'key:v_opacity');
      expect(InspectorKey.subValue('center', 'x'), 'v_center.x');

      expect(InspectorKey.isValue('v_opacity'), isTrue);
      expect(InspectorKey.isValue('opacity'), isFalse);
      expect(InspectorKey.isKeyed('key:v_opacity'), isTrue);
      expect(InspectorKey.isKeyed('v_opacity'), isFalse);

      expect(InspectorKey.stripValue('v_opacity'), 'opacity');
      expect(InspectorKey.stripValue('opacity'), isNull);
      expect(InspectorKey.stripKeyed('key:v_opacity'), 'v_opacity');
      expect(InspectorKey.stripKeyed('v_opacity'), isNull);

      expect(InspectorKey.rawName('key:v_opacity'), 'opacity');
      expect(InspectorKey.rawName('v_opacity'), 'opacity');
      expect(InspectorKey.rawName('depth'), 'depth');
      expect(InspectorKey.rawName('key:depth'), 'depth');
    });

    test('identifies transient routing keys', () {
      expect(InspectorRoute.pathKey, 'route');
      expect(InspectorRoute.aimKey, 'route.at');
      expect(InspectorRoute.isRouteKey('route'), isTrue);
      expect(InspectorRoute.isRouteKey('route.at'), isTrue);
      expect(InspectorRoute.isRouteKey('v_fill'), isFalse);
    });
  });

  group('isNumericOnlyInspectorDiff', () {
    bool eval({
      bool hasOpenProject = true,
      bool layersChanged = false,
      int? selectedLayerId = 1,
      String cardsSignature = '[(Transform, [x, y])]',
      String? previousCardsSignature = '[(Transform, [x, y])]',
      Iterable<(int, String)> changedValues = const [(1, 'x')],
      Set<String> shapingNames = const {'fx', 'clip'},
      bool Function(String)? hasNumericRange,
      bool Function(String)? isLayerReference,
      bool Function(String)? isColourPart,
      bool disableFastPath = false,
    }) => isNumericOnlyInspectorDiff(
      hasOpenProject: hasOpenProject,
      layersChanged: layersChanged,
      selectedLayerId: selectedLayerId,
      cardsSignature: cardsSignature,
      previousCardsSignature: previousCardsSignature,
      changedValues: changedValues,
      shapingNames: shapingNames,
      hasNumericRange: hasNumericRange ?? (p) => p != 'text',
      isLayerReference: isLayerReference ?? (p) => p == 'parent',
      isColourPart: isColourPart ?? (p) => p == 'tint_x',
      disableFastPath: disableFastPath,
    );

    test('returns true for numeric non-structural edits on selected layer', () {
      expect(eval(changedValues: const [(1, 'x'), (1, 'y')]), isTrue);
      // Non-metadata edits on another layer do not require rebuilding selected layer cards.
      expect(eval(changedValues: const [(2, 'text'), (2, 'fx')]), isTrue);
    });

    test('returns false for structural or lifecycle gates', () {
      expect(eval(hasOpenProject: false), isFalse);
      expect(eval(layersChanged: true), isFalse);
      expect(eval(selectedLayerId: null), isFalse);
      expect(eval(disableFastPath: true), isFalse);
      expect(eval(previousCardsSignature: null), isFalse);
      expect(eval(cardsSignature: '[(Fill, [fill])]'), isFalse);
    });

    test('returns false when layer metadata changes on any layer', () {
      for (final meta in const ['name', 'lock', 'visible', 'solo']) {
        expect(eval(changedValues: [(2, meta)]), isFalse, reason: meta);
      }
    });

    test(
      'returns false for shaping, word, layer-ref, or colour-part edits',
      () {
        expect(eval(changedValues: const [(1, 'fx')]), isFalse);
        expect(eval(changedValues: const [(1, 'text')]), isFalse);
        expect(eval(changedValues: const [(1, 'parent')]), isFalse);
        expect(eval(changedValues: const [(1, 'tint_x')]), isFalse);
      },
    );

    test(
      'isModNumericProp recognizes dynamic Noise modulator bounds and phase',
      () {
        expect(isModNumericProp('x_mod_amount'), isTrue);
        expect(isModNumericProp('x_mod_min'), isTrue);
        expect(isModNumericProp('x_mod_phase'), isTrue);
        expect(isModNumericProp('a1b2c3:blur_mod_min'), isTrue);
        expect(isModNumericProp('_mod_min'), isFalse);
        expect(isModNumericProp('signals'), isFalse);
        expect(
          eval(
            changedValues: const [(1, 'x_mod_min'), (1, 'x_mod_amount')],
            hasNumericRange: isModNumericProp,
          ),
          isTrue,
        );
      },
    );
  });

  group('InspectorCardCache', () {
    test(
      'hits on matching key and invalidates on shape, project, or epoch',
      () {
        final cache = InspectorCardCache(maxEntries: 2);
        final projectA = Object();
        final projectB = Object();
        final cards1 = [wgslCard('One', _sampleWgsl, toneOf: _tone)];
        final cards2 = [wgslCard('Two', _sampleWgsl, toneOf: _tone)];
        final cards3 = [wgslCard('Three', _sampleWgsl, toneOf: _tone)];

        cache.store(1, 'shape-a', cards1, projectA);
        expect(identical(cache.lookup(1, 'shape-a', projectA), cards1), isTrue);
        expect(cache.lookup(1, 'shape-b', projectA), isNull);

        // Project token change clears cached entries from the prior project.
        expect(cache.lookup(1, 'shape-a', projectB), isNull);

        // Re-populate and verify LRU/bounded eviction at maxEntries = 2.
        cache.store(1, 's1', cards1, projectA);
        cache.store(2, 's2', cards2, projectA);
        cache.store(3, 's3', cards3, projectA);
        expect(cache.lookup(1, 's1', projectA), isNull);
        expect(identical(cache.lookup(2, 's2', projectA), cards2), isTrue);
        expect(identical(cache.lookup(3, 's3', projectA), cards3), isTrue);

        // Global epoch bump invalidates every live cache instance cleanly.
        invalidateCardCache();
        expect(cache.lookup(2, 's2', projectA), isNull);
        expect(cache.lookup(3, 's3', projectA), isNull);

        cache.store(2, 's2', cards2, projectA);
        cache.dispose();
        expect(cache.lookup(2, 's2', projectA), isNull);
      },
    );
  });

  group('InspectorPanelMemory', () {
    test(
      'stores, restores, isolates, and clears filter state per layer key',
      () {
        final memory = InspectorPanelMemory();
        const key = (LayerKind.shape, 'Hero');
        expect(memory.filterOf(key), '');
        memory.saveFilter(key, 'Card6');
        expect(memory.filterOf(key), 'Card6');
        expect(InspectorPanelMemory().filterOf(key), '');
        memory.clear();
        expect(memory.filterOf(key), '');
      },
    );
  });

  group('propOf', () {
    test('maps xyz and suffixed axis fields to their owning property', () {
      expect([
        propOf('v_x'),
        propOf('v_y'),
        propOf('v_z'),
      ], everyElement('v_position'));
      expect(propOf('v_scale_x'), 'v_scale');
      expect(propOf('v_rotate_y'), 'v_rotate');
      expect(propOf('v_anchor_z'), 'v_anchor');
      expect(propOf('v_rotate'), 'v_rotate');
      expect(propOf('v_opacity'), 'v_opacity');
      expect(propOf('v_blur_radius'), 'v_blur_radius');
      expect(propOf('v_center.x'), 'v_center.x');
    });
  });

  group('randomizedParameterValue', () {
    test('stays within bounds and respects decimal precision', () {
      const p = Parameter(
        id: 'blur',
        label: 'Blur',
        look: ParameterLook.bar,
        def: 0,
        min: 10,
        max: 20,
        dec: 1,
      );
      for (var i = 0; i < 40; i++) {
        final v = randomizedParameterValue(p, 15.0, i);
        expect(v, greaterThanOrEqualTo(10.0));
        expect(v, lessThanOrEqualTo(20.0));
        expect((v * 10).roundToDouble(), closeTo(v * 10, 1e-6));
      }
    });
  });
}
