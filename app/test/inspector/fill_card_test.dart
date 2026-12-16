// The Fill card groups the gradient's own settings (Angle, Stretch, Past end) under the gradient, and shows them only
// while a gradient is chosen. The grouping is the engine's fold, not a list named in the UI: in the struct below those
// three sit under `// @advanced(Gradient)`, exactly as workspace/inspector_feed/cards.dart writes them from
// engine/document/values.h's fold="Gradient". Expected: with no gradient the three are hidden; with a gradient they
// show inline (the body draws them), and no empty "Gradient" fold row appears, since the body draws them itself.
// Needs no engine.
import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/fill/stroke_details_view.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/controls/parameter_tile.dart'
    show ParameterTile;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/widgets/primitives/disclosure_triangle.dart'
    show DisclosureTriangle;

import 'wgsl_card_fixture.dart' show wgslCard;

// Fill as workspace/inspector_feed/cards.dart writes it from engine/document/card_table.h and values.h: the gradient's
// Angle/Stretch/Past end carry fold="Gradient", so they come after an `// @advanced(Gradient)` marker.
const _fill = '''
struct Params {
  /// @label(Fill) @unit(colours)
  fill: vec3<f32>,
  /// @label(Gradient) @enum(linear, radial) @default(0)
  gradient: u32,
  /// @label(Stroke) @unit(colours)
  stroke: vec3<f32>,
  /// @label(Stroke width) @ui(bar) @range(0, 16) @unit(px) @default(0)
  stroke_width: f32,
  /// @label(Align) @enum(center, inside, outside) @default(0)
  stroke_align: u32,
  // @advanced(Gradient)
  /// @label(Angle) @ui(angle) @range(-180, 180) @unit(°) @default(0)
  gradient_angle: f32,
  /// @label(Stretch) @ui(bar) @range(0.1, 4) @unit(×) @default(1)
  gradient_scale: f32,
  /// @label(Past end) @enum(pad, reflect, repeat) @default(0)
  gradient_spread: u32,
}
''';

void main() {
  Future<void> mount(
    WidgetTester tester, {
    Map<String, double> numbers = const {},
    Map<String, String> words = const {},
    void Function(Map<String, double>)? onValues,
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
              title: 'Rectangle 1',
              cards: [
                wgslCard('Fill', _fill, toneOf: () => const Color(0xFF9AA4B2)),
              ],
            ),
            snapshot: InspectorSnapshot(numbers: numbers, words: words),
            actions: const CardActions(),
            edits: InspectorEdits(
              onValues: (changed, {required live}) => onValues?.call(changed),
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

  testWidgets('with no gradient, the gradient settings are hidden', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('Angle'), findsNothing);
    expect(find.text('Stretch'), findsNothing);
    expect(find.byKey(const ValueKey('fill-mode-pill')), findsNothing);
    expect(find.byKey(const ValueKey('fill-spread-pill')), findsNothing);
  });

  testWidgets(
    'with a gradient, continuous settings show inline and discrete modes sit in the preview',
    (tester) async {
      await mount(tester, numbers: {'v_gradient': 1});
      expect(find.text('Angle'), findsOneWidget);
      expect(find.text('Stretch'), findsOneWidget);
      expect(find.byKey(const ValueKey('fill-mode-pill')), findsOneWidget);
      expect(find.byKey(const ValueKey('fill-spread-pill')), findsOneWidget);
      // No stray "Gradient" fold row; only the section header disclosure.
      expect(find.byType(DisclosureTriangle), findsOneWidget);
    },
  );

  testWidgets(
    'turning the gradient on shows two continuous parameter tiles (Angle, Stretch)',
    (tester) async {
      await mount(tester);
      final off = tester.widgetList(find.byType(ParameterTile)).length;
      await mount(tester, numbers: {'v_gradient': 1});
      final on = tester.widgetList(find.byType(ParameterTile)).length;
      expect(on, off + 2);
    },
  );

  testWidgets(
    'multi-color linear fill shows gradient settings even at index 0',
    (tester) async {
      await mount(
        tester,
        numbers: {'v_gradient': 0},
        words: {'v_fill': '#59C3E8 #D64B7A'},
      );
      expect(find.text('Angle'), findsOneWidget);
      expect(find.text('Stretch'), findsOneWidget);
      expect(find.byKey(const ValueKey('fill-mode-pill')), findsOneWidget);
      expect(find.byKey(const ValueKey('fill-spread-pill')), findsOneWidget);
    },
  );

  testWidgets('tapping the in-preview pills cycles gradient mode and spread', (
    tester,
  ) async {
    final told = <Map<String, double>>[];
    await mount(
      tester,
      numbers: {'v_gradient': 0, 'v_gradient_spread': 0},
      words: {'v_fill': '#59C3E8 #D64B7A'},
      onValues: (m) => told.add(Map.of(m)),
    );
    await tester.tap(find.byKey(const ValueKey('fill-mode-pill')));
    await tester.pump();
    expect(told.any((m) => m['v_gradient'] == 1.0), isTrue);

    await tester.tap(find.byKey(const ValueKey('fill-spread-pill')));
    await tester.pump();
    expect(told.any((m) => m['v_gradient_spread'] == 1.0), isTrue);
  });

  testWidgets('dragging the preview angle handle edits v_gradient_angle', (
    tester,
  ) async {
    final told = <Map<String, double>>[];
    await mount(
      tester,
      numbers: {'v_gradient': 0, 'v_gradient_angle': 0},
      words: {'v_fill': '#59C3E8 #D64B7A'},
      onValues: (m) => told.add(Map.of(m)),
    );
    final preview = find.byKey(const ValueKey('fill-preview'));
    expect(preview, findsOneWidget);
    final center = tester.getCenter(preview);
    // At angle 0 deg the handle sits directly below center; drag right to turn it.
    await tester.dragFrom(center + const Offset(0, 17), const Offset(25, -17));
    await tester.pump();
    expect(told.any((m) => m.containsKey('v_gradient_angle')), isTrue);
  });

  testWidgets(
    'gradient stroke enables gradient controls and shows color count',
    (tester) async {
      await mount(
        tester,
        numbers: {'v_gradient': 0, 'v_stroke_width': 4},
        words: {'v_fill': '#202630', 'v_stroke': '#F5C242 #F06A5B'},
      );
      expect(find.text('2 colors'), findsOneWidget);
      expect(find.text('Angle'), findsOneWidget);
      expect(find.byKey(const ValueKey('fill-mode-pill')), findsOneWidget);
    },
  );

  testWidgets('tapping stroke align cycles center -> inside -> outside', (
    tester,
  ) async {
    final told = <Map<String, double>>[];
    await mount(
      tester,
      numbers: {'v_stroke_width': 4, 'v_stroke_align': 0},
      words: {'v_stroke': '#F5C242'},
      onValues: (m) => told.add(Map.of(m)),
    );
    final btn = find.byKey(const ValueKey('stroke-align:v_stroke_align'));
    expect(btn, findsOneWidget);
    await tester.tap(btn);
    await tester.pump();
    expect(told.any((m) => m['v_stroke_align'] == 1.0), isTrue);
    await tester.tap(btn);
    await tester.pump();
    expect(told.any((m) => m['v_stroke_align'] == 2.0), isTrue);
    await tester.tap(btn);
    await tester.pump();
    expect(told.last['v_stroke_align'], 0.0);
  });

  testWidgets(
    'solid fill omits Media button and Transparent toggle switches none and restores color',
    (tester) async {
      const fillWithMedia = '''
struct Params {
  /// @label(Fill) @unit(colours)
  fill: vec3<f32>,
  /// @label(Media) @unit(file)
  fill_media: vec3<f32>,
  /// @label(Gradient) @enum(linear, radial) @default(0)
  gradient: u32,
}
''';
      tester.view.physicalSize = const Size(372, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);
      final writtenWords = <Map<String, String>>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(372, 900)),
            child: InspectorHost(
              layer: InspectedLayer(
                kind: LayerKind.shape,
                title: 'Rect',
                cards: [
                  wgslCard(
                    'Fill',
                    fillWithMedia,
                    toneOf: () => const Color(0xFF9AA4B2),
                  ),
                ],
              ),
              snapshot: const InspectorSnapshot(
                words: {'v_fill': '#59AEA5', 'v_fill_media': '—'},
              ),
              actions: const CardActions(),
              edits: InspectorEdits(
                onValues: (_, {required live}) {},
                onDrop: () {},
                onKey: (_, _) {},
                onWords: (changed, {required live}) {
                  writtenWords.add(Map.of(changed));
                  return true;
                },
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
      expect(find.text('Media'), findsWidgets);
      expect(find.text('#59AEA5'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);

      final toggle = find.byKey(const ValueKey('fill:transparent'));
      expect(toggle, findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(writtenWords.last['v_fill'], 'none');
      await tester.tap(toggle);
      await tester.pump();
      expect(writtenWords.last['v_fill'], '#59AEA5');
    },
  );

  group('StrokeDetailsView', () {
    testWidgets('updates cap/join via geometry icons and labels dash fields', (
      tester,
    ) async {
      final doc = InspectorValues(LayerKind.shape)
        ..str('v_stroke', '#F2C94C')
        ..set('v_cap', 0)
        ..set('v_join', 0)
        ..set('v_dash', 0)
        ..set('v_dash_gap', 8)
        ..set('v_dash_offset', 0);
      addTearDown(doc.dispose);

      const details = [
        Parameter(
          id: 'cap',
          label: 'Cap',
          look: ParameterLook.choice,
          options: ['butt', 'round', 'square'],
        ),
        Parameter(
          id: 'join',
          label: 'Join',
          look: ParameterLook.choice,
          options: ['miter', 'round', 'bevel'],
        ),
        Parameter(
          id: 'dash',
          label: 'Dash',
          look: ParameterLook.bar,
          def: 0,
          min: 0,
          max: 100,
          dec: 0,
        ),
        Parameter(
          id: 'dash_gap',
          label: 'Gap',
          look: ParameterLook.bar,
          def: 0,
          min: 0,
          max: 100,
          dec: 0,
        ),
        Parameter(
          id: 'dash_offset',
          label: 'Offset',
          look: ParameterLook.bipolar,
          def: 0,
          min: -100,
          max: 100,
          dec: 0,
        ),
      ];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: InspectorScope(
            doc: doc,
            tick: 0,
            child: RowInfo(
              keys: KeyframeState.off,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 280,
                  child: StrokeDetailsView(
                    doc: doc,
                    colorId: 'v_stroke',
                    details: details,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('Dash'), findsOneWidget);
      expect(find.text('Gap'), findsOneWidget);
      expect(find.text('Offset'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('stroke-cap-1')));
      await tester.pump();
      expect(doc.get('v_cap'), 1.0);

      await tester.tap(find.byKey(const ValueKey('stroke-join-2')));
      await tester.pump();
      expect(doc.get('v_join'), 2.0);
    });
  });
}
