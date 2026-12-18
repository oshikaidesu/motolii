// Subtractive dynamic UI contracts for BlendPreview (compact achromatic at normal,
// full schematic when active/scrubbing) and ValuesCard header hover-reveal chrome.
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/blend_preview.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

const _blending = '''
struct Params {
  /// @label(Blend) @enum(normal, multiply, screen, overlay) @default(0)
  blend: u32,
  /// @label(Clip) @ui(toggle) @default(0)
  clip: f32,
}
''';

void main() {
  Future<void> mount(
    WidgetTester tester, {
    Map<String, double> numbers = const {},
    CardActions actions = const CardActions(),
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
                wgslCard(
                  'Blending',
                  _blending,
                  toneOf: () => const Color(0xFF9AA4B2),
                ),
              ],
            ),
            snapshot: InspectorSnapshot(numbers: numbers),
            actions: actions,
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

  double opacityOfKey(WidgetTester tester, Key key) {
    final ancestor = find.ancestor(
      of: find.byKey(key),
      matching: find.byType(AnimatedOpacity),
    );
    return tester.widget<AnimatedOpacity>(ancestor.first).opacity;
  }

  testWidgets(
    'BlendPreview rests compact at normal and expands to full schematic when non-normal or scrubbed',
    (tester) async {
      final told = <Map<String, double>>[];
      await mount(
        tester,
        numbers: const {'v_blend': 0},
        onValues: (m) => told.add(Map.of(m)),
      );
      final preview = find.byKey(const ValueKey('blend-preview'));
      expect(tester.getSize(preview).height, BlendPreview.compactHeight);
      expect(find.text('normal'), findsOneWidget);

      // Dragging the compact left glyph zone scrubs blend mode and expands live.
      final leftZone = tester.getTopLeft(preview) + const Offset(16, 15);
      final gesture = await tester.startGesture(leftZone);
      await tester.pump();
      expect(tester.getSize(preview).height, BlendPreview.height);
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(told.any((m) => (m['v_blend'] ?? 0) > 0), isTrue);

      // Non-normal blend mode stays expanded at full schematic height at rest.
      await mount(tester, numbers: const {'v_blend': 1});
      expect(tester.getSize(preview).height, BlendPreview.height);
      expect(find.text('multiply'), findsOneWidget);
    },
  );

  testWidgets(
    'ValuesCard hides inactive header chrome at rest, reveals on card hover, and keeps pinned icon visible',
    (tester) async {
      var pinned = false;
      final actions = CardActions(
        isCardPinned: (_) => pinned,
        onToggleCardPin: (_) => pinned = !pinned,
        onCardReset: (_) {},
      );
      await mount(tester, actions: actions);

      const pinKey = ValueKey('card-pin:Blending');
      const moreKey = ValueKey('card-more:Blending');
      expect(opacityOfKey(tester, pinKey), 0.0);
      expect(opacityOfKey(tester, moreKey), 0.0);

      // Hovering anywhere over the card reveals utility chrome.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('Blending')));
      await tester.pumpAndSettle();
      expect(opacityOfKey(tester, pinKey), 1.0);
      expect(opacityOfKey(tester, moreKey), 1.0);

      // Pinning keeps the pin icon visible even after pointer leaves the card.
      pinned = true;
      await mount(tester, actions: actions);
      await mouse.moveTo(const Offset(0, 800));
      await tester.pumpAndSettle();
      expect(opacityOfKey(tester, pinKey), 1.0);
      expect(opacityOfKey(tester, moreKey), 0.0);
    },
  );

  testWidgets(
    'Blending absorbs Clip into a hover-revealed button and pins it when active',
    (tester) async {
      final told = <Map<String, double>>[];
      await mount(
        tester,
        numbers: const {'v_blend': 0, 'v_clip': 0},
        onValues: (m) => told.add(Map.of(m)),
      );
      // No standalone Clip tile below the blend bar; compact clip button hides at rest.
      expect(find.text('Clip'), findsNothing);
      expect(find.byKey(const ValueKey('blend-clip')), findsNothing);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('normal')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('blend-clip')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('blend-clip')));
      await tester.pumpAndSettle();
      expect(told.last['v_clip'], 1.0);

      // Active clip stays pinned even when pointer leaves the Blending bar.
      await mount(tester, numbers: const {'v_blend': 0, 'v_clip': 1});
      await mouse.moveTo(const Offset(0, 800));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('blend-clip')), findsOneWidget);
    },
  );
}
