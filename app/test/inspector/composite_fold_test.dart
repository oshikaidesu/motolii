// Verifies that ValuesCard renders distinct fold groups (e.g. Advanced and
// Composite) as separate collapsible rows with independent open state.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';

void main() {
  testWidgets('ValuesCard renders Advanced and Composite folds independently', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(372, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final live =
        ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
          const {},
          const {},
        ));
    addTearDown(live.dispose);

    final card = CardDeclaration.fromParams('ASCII Boxes', [
      const Parameter(
        id: 'a1b2c3:js_sl_ascii_boxes_columns',
        label: 'Columns',
        look: ParameterLook.bar,
        min: 4,
        max: 400,
        def: 80,
      ),
      const Parameter(
        id: 'a1b2c3:js_sl_ascii_boxes_boldness',
        label: 'Boldness',
        look: ParameterLook.bipolar,
        min: -1,
        max: 1,
        def: 0,
        advanced: true,
        fold: 'Advanced',
      ),
      const Parameter(
        id: 'a1b2c3:effect_mask',
        label: 'Mask',
        look: ParameterLook.choice,
        min: 0,
        max: 4,
        def: 0,
        options: ['Auto', 'None', 'This Object', 'Layer Below', 'Layer'],
        advanced: true,
        fold: 'Composite',
      ),
      const Parameter(
        id: 'a1b2c3:effect_output',
        label: 'Output',
        look: ParameterLook.choice,
        min: 0,
        max: 3,
        def: 0,
        options: ['Effect', 'Luma Mask', 'Alpha Mask', 'Key Black'],
        advanced: true,
        fold: 'Composite',
      ),
      const Parameter(
        id: 'a1b2c3:effect_opacity',
        label: 'Opacity',
        look: ParameterLook.percent,
        min: 0,
        max: 100,
        def: 100,
        unit: '%',
        advanced: true,
        fold: 'Composite',
      ),
    ], toneOf: () => const Color(0xFF9AA4B2));

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(size: Size(372, 900)),
          child: InspectorHost(
            layer: InspectedLayer(
              kind: LayerKind.shape,
              title: 'Shape 1',
              cards: [card],
              movable: const ['ASCII Boxes'],
            ),
            snapshot: const InspectorSnapshot(
              numbers: {
                'v_a1b2c3:js_sl_ascii_boxes_columns': 80,
                'v_a1b2c3:js_sl_ascii_boxes_boldness': 0,
                'v_a1b2c3:effect_mask': 0,
                'v_a1b2c3:effect_output': 0,
                'v_a1b2c3:effect_opacity': 100,
              },
            ),
            actions: const CardActions(),
            edits: InspectorEdits(
              onValues: (_, {required live}) {},
              onDrop: () {},
              onKey: (_, _) {},
              onWords: (_, {required live}) => true,
              onAnimateAll: (_) {},
              together: (f) => f(),
              onRoute: (_) {},
              onAim: (_) {},
            ),
            live: live,
            child: const InspectorPanel(width: 372, height: 900),
          ),
        ),
      ),
    );

    // Both fold rows are visible and collapsed initially.
    expect(find.text('Advanced'), findsOneWidget);
    expect(find.text('Composite'), findsOneWidget);
    expect(find.text('Boldness'), findsNothing);
    expect(find.text('Mask'), findsNothing);
    expect(find.text('Output'), findsNothing);

    // Expanding Composite leaves Advanced collapsed and shows Composite fields.
    await tester.tap(
      find.byKey(const ValueKey('card-fold:ASCII Boxes:Composite')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Boldness'), findsNothing);
    expect(find.text('Mask'), findsOneWidget);
    expect(find.text('Output'), findsOneWidget);
    expect(find.text('Opacity'), findsOneWidget);
  });
}
