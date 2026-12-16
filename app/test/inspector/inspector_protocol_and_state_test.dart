// Unit and widget tests for InspectorKey/InspectorRoute protocol, fast-path diff predicate,
// instance-scoped Inspector caches/memory, and extracted AgentCodeHeaderControls/AgentCodeSaveForm.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart'
    show randomizedParameterValue;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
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

Widget _surface(Widget child, {Key? key}) => MediaQuery(
  data: const MediaQueryData(size: Size(420, 800)),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: const TextStyle(),
      child: Overlay(
        key: key,
        initialEntries: [
          OverlayEntry(
            builder: (_) => Align(alignment: Alignment.topLeft, child: child),
          ),
        ],
      ),
    ),
  ),
);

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

  group('InspectorPanelMemory & AgentCode controls', () {
    testWidgets(
      'InspectorPanel isolates filter state unless sharing InspectorPanelMemory',
      (tester) async {
        final cards = [
          for (var i = 1; i <= 6; i++)
            wgslCard('Card$i', _sampleWgsl, toneOf: _tone),
        ];
        InspectorValues makeDoc() =>
            InspectorValues(LayerKind.shape, cards: cards)
              ..layer = InspectedLayer(
                kind: LayerKind.shape,
                title: 'Hero',
                cards: cards,
              );

        final memory = InspectorPanelMemory();
        memory.saveFilter((LayerKind.shape, 'Hero'), 'Card6');

        // Without shared memory, a standalone InspectorPanel starts with empty filter.
        final docIsolated = makeDoc();
        addTearDown(docIsolated.dispose);
        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: docIsolated,
              tick: 0,
              child: const InspectorPanel(width: 340, height: 420),
            ),
            key: const ValueKey('isolated'),
          ),
        );
        expect(find.text('Card1'), findsOneWidget);

        // With shared memory, InspectorPanel restores the remembered filter.
        final docShared = makeDoc();
        addTearDown(docShared.dispose);
        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: docShared,
              tick: 0,
              child: InspectorPanel(width: 340, height: 420, memory: memory),
            ),
            key: const ValueKey('shared'),
          ),
        );
        expect(find.text('Card1'), findsNothing);
        expect(find.byType(ValuesCard), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ValuesCard),
            matching: find.text('Card6'),
          ),
          findsOneWidget,
        );

        // Clearing memory resets subsequent mounts cleanly.
        memory.clear();
        expect(memory.filterOf((LayerKind.shape, 'Hero')), '');
      },
    );

    testWidgets(
      'ValuesCard renders AI/TEMP badge and inline shelf-save form via agent_code_badge',
      (tester) async {
        final saved = <String>[];
        var nextError = 'Name already exists';
        final card = wgslCard('CustomFx', _sampleWgsl, toneOf: _tone);
        final doc = InspectorValues(LayerKind.shape, cards: [card])
          ..layer = InspectedLayer(
            kind: LayerKind.shape,
            title: 'Layer',
            cards: [card],
          )
          ..actions = CardActions(
            cardTemporary: (title, names) => (
              isAgent: true,
              suggestedName: 'Glow Spark',
              shelfLabel: 'Effects',
              saveToShelf: (name) {
                saved.add(name);
                return nextError;
              },
            ),
          );
        addTearDown(doc.dispose);

        await tester.pumpWidget(
          _surface(
            InspectorScope(
              doc: doc,
              tick: 0,
              child: SizedBox(width: 320, child: ValuesCard(card)),
            ),
          ),
        );

        expect(find.text('AI'), findsOneWidget);
        expect(find.text('Save to Effects'), findsNothing);

        await tester.tap(
          find.byKey(const ValueKey('card-save-shelf:CustomFx')),
        );
        await tester.pump();
        expect(find.text('Save to Effects'), findsOneWidget);

        await tester.tap(find.text('Cancel'));
        await tester.pump();
        expect(find.text('Save to Effects'), findsNothing);
        expect(saved, isEmpty);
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
