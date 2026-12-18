// Core Fill card contracts: @advanced(Gradient) fold sync (hidden when solid, inline when gradient)
// and preview angle handle drag -> v_gradient_angle. Needs no engine.
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/widgets/primitives/disclosure_triangle.dart'
    show DisclosureTriangle;

import 'wgsl_card_fixture.dart' show wgslCard;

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
  /// @label(Cap) @enum(butt, round, square) @default(0)
  cap: u32,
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
    CardActions actions = const CardActions(),
    void Function(Map<String, double>)? onValues,
    void Function(Map<String, String>)? onWords,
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
            actions: actions,
            edits: InspectorEdits(
              onValues: (changed, {required live}) => onValues?.call(changed),
              onDrop: () {},
              onKey: (_, _) {},
              onWords: (changed, {required live}) {
                onWords?.call(changed);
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
  }

  testWidgets(
    '@advanced(Gradient) hides controls when solid and reveals them inline without an extra fold row when gradient',
    (tester) async {
      await mount(tester);
      expect(find.text('Angle'), findsNothing);
      expect(find.text('Stretch'), findsNothing);

      await mount(
        tester,
        numbers: {'v_gradient': 0},
        words: {'v_fill': '#59C3E8 #D64B7A'},
      );
      expect(find.text('Angle'), findsOneWidget);
      expect(find.text('Stretch'), findsOneWidget);
      expect(find.byType(DisclosureTriangle), findsOneWidget);
    },
  );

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
    await tester.dragFrom(center + const Offset(0, 17), const Offset(25, -17));
    await tester.pump();
    expect(told.any((m) => m.containsKey('v_gradient_angle')), isTrue);
  });

  testWidgets(
    'Fill row stays uncluttered at rest, reveals Copy BG / Transparent on hover, and restores prior color',
    (tester) async {
      final wordsWritten = <Map<String, String>>[];
      await mount(
        tester,
        words: const {'v_fill': '#3b82f6'},
        onWords: (m) => wordsWritten.add(Map.of(m)),
      );
      expect(find.text('#3B82F6'), findsOneWidget);
      // Subtractive desk at rest: secondary mode buttons stay hidden until hovered or active.
      expect(find.byKey(const ValueKey('fill:behind')), findsNothing);
      expect(find.byKey(const ValueKey('fill:transparent')), findsNothing);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('#3B82F6')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('fill:behind')), findsOneWidget);
      expect(find.byKey(const ValueKey('fill:transparent')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('fill:behind')));
      await tester.pumpAndSettle();
      expect(wordsWritten.last['v_fill'], 'behind');
      expect(find.text('Copy BG'), findsOneWidget);

      // Moving pointer away keeps active Copy BG pinned while hiding inactive Transparent.
      await mouse.moveTo(const Offset(0, 800));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fill:behind')), findsOneWidget);
      expect(find.byKey(const ValueKey('fill:transparent')), findsNothing);

      // Tapping active Copy Background restores the original hex color, not 'behind'.
      await tester.tap(find.byKey(const ValueKey('fill:behind')));
      await tester.pumpAndSettle();
      expect(wordsWritten.last['v_fill'], '#3b82f6');
      expect(find.text('#3B82F6'), findsOneWidget);
    },
  );

  testWidgets(
    'Zero-width Stroke stays quiet at rest, reveals color/align/details on hover or when width > 0, and hides + Stroke until active',
    (tester) async {
      var addedStroke = false;
      final actions = CardActions(onAddStroke: () => addedStroke = true);

      await mount(
        tester,
        numbers: const {'v_stroke_width': 0},
        words: const {'v_fill': '#3b82f6', 'v_stroke': '#ffffff'},
        actions: actions,
      );

      // Direct width field is immediately reachable; noisy white swatch and secondary controls stay hidden.
      expect(find.byKey(const ValueKey('fill:v_stroke_width')), findsOneWidget);
      expect(find.text('#FFFFFF'), findsNothing);
      expect(
        find.byKey(const ValueKey('stroke-align:v_stroke_align')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('stroke-more:v_stroke_width')),
        findsNothing,
      );
      expect(find.text('+ Stroke'), findsNothing);

      // Hovering the stroke row reveals color swatch, align, and details.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(
        tester.getCenter(find.byKey(const ValueKey('fill:v_stroke_width'))),
      );
      await tester.pumpAndSettle();

      expect(find.text('#FFFFFF'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('stroke-align:v_stroke_align')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('stroke-more:v_stroke_width')),
        findsOneWidget,
      );

      // With active stroke width > 0, color/align/details and + Stroke stay pinned without hover.
      await mouse.moveTo(const Offset(0, 800));
      await mount(
        tester,
        numbers: const {'v_stroke_width': 4},
        words: const {'v_fill': '#3b82f6', 'v_stroke': '#ff3366'},
        actions: actions,
      );
      expect(find.text('#FF3366'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('stroke-align:v_stroke_align')),
        findsOneWidget,
      );
      expect(find.text('+ Stroke'), findsOneWidget);
      await tester.tap(find.text('+ Stroke'));
      expect(addedStroke, isTrue);
    },
  );
}
