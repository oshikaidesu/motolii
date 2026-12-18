// Subtractive dynamic UI contracts across Inspector chrome: hover-revealed
// signal sockets, quiet InspectorHeader & on-demand card filter, hover-revealed
// ColorLink shelf label, AddEffectRow Copy/Paste, and PathsPreview fill rule pill.
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/cards/paths/paths_preview.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

const _fillAndScalar = '''
struct Params {
  /// @label(Fill) @unit(colours)
  fill: vec3<f32>,
  /// @label(Amount) @ui(bar) @range(0, 100) @unit(%) @default(50)
  amount: f32,
}
''';

CardDeclaration _dummyEffect(String name) => CardDeclaration.fromParams(name, [
  Parameter(
    id: '${name.toLowerCase()}_val',
    label: 'Mix',
    look: ParameterLook.bar,
    min: 0,
    max: 100,
    def: 50,
  ),
], toneOf: () => const Color(0xFF9AA4B2));

void main() {
  Future<void> mount(
    WidgetTester tester, {
    required List<CardDeclaration> cards,
    List<String> movable = const [],
    Map<String, double> numbers = const {},
    Map<String, String> words = const {},
    CardActions actions = const CardActions(),
  }) async {
    tester.view.physicalSize = const Size(372, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final live =
        ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
          const {},
          const {},
        ));
    addTearDown(live.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(372, 900)),
          child: InspectorHost(
            layer: InspectedLayer(
              kind: LayerKind.shape,
              title: 'Hero Rect',
              cards: cards,
              movable: movable,
            ),
            snapshot: InspectorSnapshot(numbers: numbers, words: words),
            actions: actions,
            edits: InspectorEdits(
              onValues: (_, {required live}) {},
              onDrop: () {},
              onKey: (_, _) {},
              onWords: (_, {required live}) => true,
              onAnimateAll: (_) {},
              together: (tells) => tells(),
              onRoute: (_) {},
              onAim: (_) {},
            ),
            live: live,
            child: const InspectorPanel(width: 372, height: 900),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  double descendantOpacity(WidgetTester tester, Key key) {
    final found = find.descendant(
      of: find.byKey(key),
      matching: find.byType(AnimatedOpacity),
    );
    return tester.widget<AnimatedOpacity>(found.first).opacity;
  }

  double ancestorOpacity(WidgetTester tester, Key key) {
    final found = find.ancestor(
      of: find.byKey(key),
      matching: find.byType(AnimatedOpacity),
    );
    return tester.widget<AnimatedOpacity>(found.first).opacity;
  }

  testWidgets(
    'InspectorHeader omits redundant Off/Shape text, reveals filter bar on demand, and hides AddEffect Copy/Paste at rest',
    (tester) async {
      final cards = [
        wgslCard('Fill', _fillAndScalar, toneOf: () => const Color(0xFF9AA4B2)),
        for (var i = 1; i <= 5; i++) _dummyEffect('FX$i'),
      ];
      await mount(
        tester,
        cards: cards,
        movable: const ['FX1', 'FX2', 'FX3', 'FX4', 'FX5'],
        words: const {'v_fill': '#d64550'},
        actions: CardActions(
          onAddEffect: () {},
          onCardCopy: (_) {},
          onCardPaste: () {},
        ),
      );

      // Header stays clean: no redundant "Off" beside Animate all or repeated "Shape" word.
      expect(find.text('Animate all'), findsOneWidget);
      expect(find.text('Off'), findsNothing);
      expect(find.text('Shape'), findsNothing);

      // 6+ cards keep filter bar collapsed until the compact search trigger is tapped.
      expect(find.byKey(const ValueKey('inspector-card-filter')), findsNothing);
      expect(
        find.byKey(const ValueKey('inspector-filter-toggle')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('inspector-filter-toggle')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('inspector-card-filter')),
        findsOneWidget,
      );

      // ColorLink hides "Colors" label at rest and reveals it on hover.
      expect(find.text('Colors'), findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('#D64550')));
      await tester.pumpAndSettle();
      expect(find.text('Colors'), findsOneWidget);

      // AddEffectRow keeps Copy all / Paste hidden at rest and reveals them on hover.
      expect(find.byKey(const ValueKey('effects-copy')), findsNothing);
      expect(find.byKey(const ValueKey('effects-paste')), findsNothing);
      await mouse.moveTo(
        tester.getCenter(find.byKey(const ValueKey('add-effect'))),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('effects-copy')), findsOneWidget);
      expect(find.byKey(const ValueKey('effects-paste')), findsOneWidget);
    },
  );

  testWidgets(
    'Unconnected signal socket stays hidden at rest and reveals on field hover, while connected signal stays visible',
    (tester) async {
      final cards = [
        wgslCard('Glow', _fillAndScalar, toneOf: () => const Color(0xFF9AA4B2)),
      ];
      await mount(tester, cards: cards);

      const dotKey = ValueKey('signal-dot:v_amount');
      expect(find.byKey(dotKey), findsOneWidget);
      expect(descendantOpacity(tester, dotKey), 0.0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('Amount')));
      await tester.pumpAndSettle();
      expect(descendantOpacity(tester, dotKey), 1.0);

      // Connected signal pipe stays visible even when pointer leaves.
      await mount(
        tester,
        cards: cards,
        words: const {'v_signals': 'amount + 0 12 wave sine 1 0 0'},
      );
      await mouse.moveTo(const Offset(0, 800));
      await tester.pumpAndSettle();
      expect(descendantOpacity(tester, dotKey), 1.0);
    },
  );

  testWidgets(
    'PathsPreview hides default Nonzero pill at rest, reveals on hover, and pins Even-odd when active',
    (tester) async {
      Widget buildPreview({required bool evenOdd}) => Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 300,
          child: PathsPreview(
            round: 0,
            points: 4,
            inner: 0.5,
            shape: 'rect',
            svgPath: '',
            evenOdd: evenOdd,
            onToggleFillRule: () {},
          ),
        ),
      );

      await tester.pumpWidget(buildPreview(evenOdd: false));
      const pillKey = ValueKey('paths-fill-rule');
      expect(ancestorOpacity(tester, pillKey), 0.0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(find.byKey(const ValueKey('paths-preview'))),
      );
      await tester.pumpAndSettle();
      expect(ancestorOpacity(tester, pillKey), 1.0);

      await tester.pumpWidget(buildPreview(evenOdd: true));
      await mouse.moveTo(const Offset(0, 800));
      await tester.pumpAndSettle();
      expect(ancestorOpacity(tester, pillKey), 1.0);
    },
  );
}
