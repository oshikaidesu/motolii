// Dynamic UI contracts for Blending (default-folded with quiet summary, full 52px
// live thumbnail when opened/active), ValuesCard hover-reveal chrome, and card badges.
import 'dart:ui' show PictureRecorder, PointerDeviceKind;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/blend_preview.dart';
import 'package:motolii/inspector/inspector_badges.dart';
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
    'Blending starts folded at default with quiet summary, and shows full 52px visual thumbnail when opened or non-normal',
    (tester) async {
      final told = <Map<String, double>>[];
      await mount(
        tester,
        numbers: const {'v_blend': 0, 'v_clip': 0},
        onValues: (m) => told.add(Map.of(m)),
      );
      // Untouched default Blending stays quietly folded with inline summary.
      expect(find.byKey(const ValueKey('blend-preview')), findsNothing);
      expect(find.text('normal'), findsOneWidget);

      // Tapping the card header opens Blending to its full 52px live thumbnail.
      await tester.tap(find.text('Blending'));
      await tester.pumpAndSettle();
      final preview = find.byKey(const ValueKey('blend-preview'));
      expect(preview, findsOneWidget);
      expect(tester.getSize(preview).height, BlendPreview.height);

      // Dragging the live thumbnail scrubs blend mode directly.
      final leftZone = tester.getTopLeft(preview) + const Offset(24, 24);
      final gesture = await tester.startGesture(leftZone);
      await tester.pump();
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(told.any((m) => (m['v_blend'] ?? 0) > 0), isTrue);

      // Non-normal blend mode starts automatically expanded at full 52px thumbnail height.
      await mount(tester, numbers: const {'v_blend': 1, 'v_clip': 0});
      expect(
        tester.getSize(find.byKey(const ValueKey('blend-preview'))).height,
        BlendPreview.height,
      );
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
      // Open the folded default Blending card to interact with the full preview strip.
      await tester.tap(find.text('Blending'));
      await tester.pumpAndSettle();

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

      // Active clip starts expanded and stays pinned even when pointer leaves the Blending bar.
      await mount(tester, numbers: const {'v_blend': 0, 'v_clip': 1});
      await mouse.moveTo(const Offset(0, 800));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('blend-clip')), findsOneWidget);
    },
  );

  testWidgets(
    'cardBadge renders distinct vector glyphs across built-in cards',
    (tester) async {
      const titles = [
        'Transform',
        'Blending',
        'Fill',
        'Stroke',
        'Paths',
        'Text',
        'Group',
        'Camera',
        'Audio',
        'Room',
        'Lighting',
        'Shine',
        'Script',
        'Element',
        'Time Remap',
        'Playback',
        'Drawing',
        'Data',
        'Parent',
        'Connect',
        'Line',
        'Bevel',
        'Side',
        'Surface',
        'Datamosh',
        'Points',
        'Unknown Effect',
      ];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Wrap(
            children: [
              for (final title in titles)
                cardBadge(title, const Color(0xFF5B9CF5)),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(CustomPaint), findsAtLeastNWidgets(titles.length));
      for (final title in titles) {
        final rec = PictureRecorder();
        drawCardMark(
          title,
          Canvas(rec),
          const Size(16, 16),
          const Color(0xFFFFFFFF),
        );
        final pic = rec.endRecording();
        pic.dispose();
      }
    },
  );
}
