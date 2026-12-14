// The Transform card holds a small preview of the layer that is pulled to edit it, as it did before 52289b693
// (the author, 2026-11-12: "トランスフォームはちっさなプレビューがあってそのままさわれたはずなんだ").
// Expected: dragging the box to the right moves Position X right and leaves Y; the rows sit under one X / Y / Z
// heading; a value the inside does not draw is still on the card. The Anchor fold holds the layer as a box with 27
// points, as it did before 52289b693: a click on the front top-left corner puts the anchor there, as After Effects'
// Anchor Point at 0, 0 of the layer, nearest the viewer. Needs no engine.
import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/cards/transform/anchor_box.dart'
    show AnchorView;
import 'package:motolii/workspace/inspector_feed/values.dart' show writeFlags;
import 'package:motolii/workspace/state/workspace_controller.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

// Transform as workspace/inspector_feed/cards.dart writes it from engine/document/card_table.h, plus one value the
// inside does not draw (Wobble).
const _transform = '''
struct Params {
  /// @label(Space) @enum(2d, 2.5d, 3d) @default(0)
  space: u32,
  /// @label(Parent) @enum(None, Title) @default(0)
  parent: u32,
  /// @label(Position X) @ui(bipolar) @range(-3840, 3840) @unit(px) @default(960)
  x: f32,
  /// @label(Position Y) @ui(bipolar) @range(-2160, 2160) @unit(px) @default(540)
  y: f32,
  /// @label(Position Z) @ui(bipolar) @range(-5000, 5000) @unit(px) @default(0)
  z: f32,
  /// @label(Scale X) @ui(bar) @range(0, 400) @unit(%) @default(100)
  scale_x: f32,
  /// @label(Scale Y) @ui(bar) @range(0, 400) @unit(%) @default(100)
  scale_y: f32,
  /// @label(Scale Z) @ui(bar) @range(0, 400) @unit(%) @default(0)
  scale_z: f32,
  /// @label(Rotation X) @ui(angle) @range(-360, 360) @unit(°) @default(0)
  rotate_x: f32,
  /// @label(Rotation Y) @ui(angle) @range(-360, 360) @unit(°) @default(0)
  rotate_y: f32,
  /// @label(Rotation) @ui(angle) @range(-360, 360) @unit(°) @default(0)
  rotate: f32,
  /// @label(Opacity) @ui(percent) @range(0, 100) @unit(%) @default(100)
  opacity: f32,
  /// @label(Wobble) @ui(bar) @range(0, 10) @unit() @default(2)
  wobble: f32,
  // @advanced(Anchor)
  /// @label(Anchor X) @ui(bar) @range(0, 100) @unit(%) @default(50)
  anchor_x: f32,
  /// @label(Anchor Y) @ui(bar) @range(0, 100) @unit(%) @default(50)
  anchor_y: f32,
  /// @label(Anchor Z) @ui(bipolar) @range(-50, 50) @unit(%) @default(0)
  anchor_z: f32,
}
''';

void main() {
  late List<Map<String, double>> told;
  late WorkspaceController ws;

  Future<void> mount(WidgetTester tester) async {
    told = [];
    ws = WorkspaceController();
    addTearDown(ws.dispose);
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
                  'Transform',
                  _transform,
                  toneOf: () => const Color(0xFF9AA4B2),
                ),
              ],
            ),
            snapshot: const InspectorSnapshot(),
            actions: const CardActions(),
            edits: InspectorEdits(
              onValues: (changed, {required live}) => told.add(Map.of(changed)),
              onFlags: (changed) => writeFlags(ws, changed),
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
  }

  testWidgets(
    'dragging the box on the preview to the right moves Position X right and leaves Y',
    (tester) async {
      await mount(tester);
      final preview = find.byKey(const ValueKey('transform-preview'));
      expect(preview, findsOneWidget);
      // At first the layer stands in the middle of the preview, its anchor ring at the very middle; the box is grabbed
      // away from the ring.
      await tester.dragFrom(
        tester.getCenter(preview) + const Offset(-18, 10),
        const Offset(30, 0),
      );
      await tester.pump();
      final last = told.lastWhere((t) => t.containsKey('v_x'));
      expect(last['v_x']!, greaterThan(960));
      expect(last['v_y'] ?? 540, 540);
    },
  );

  testWidgets(
    'Position, Scale and Rotation sit under one X / Y / Z heading, and Wobble stays on the card',
    (tester) async {
      await mount(tester);
      for (final row in [
        'Position',
        'Scale',
        'Rotation',
        'Opacity',
        'Parent',
        'X',
        'Y',
        'Z',
      ]) {
        expect(find.text(row), findsOneWidget, reason: row);
      }
      for (final id in [
        'v_x',
        'v_y',
        'v_z',
        'v_scale_x',
        'v_scale_y',
        'v_scale_z',
        'v_rotate',
      ]) {
        expect(
          find.byKey(ValueKey('transform:$id')),
          findsOneWidget,
          reason: id,
        );
      }
      expect(find.text('Wobble'), findsOneWidget);
    },
  );

  testWidgets('while the box is dragged, the Position X field follows it', (
    tester,
  ) async {
    await mount(tester);
    final preview = find.byKey(const ValueKey('transform-preview'));
    final g = await tester.startGesture(
      tester.getCenter(preview) + const Offset(-18, 10),
    );
    await g.moveBy(const Offset(30, 0));
    await tester.pump();
    final x = find.byKey(const ValueKey('transform:v_x'));
    expect(find.descendant(of: x, matching: find.text('960')), findsNothing);
    await g.up();
  });

  testWidgets(
    'a click on the front top-left point of the Anchor box puts the anchor there',
    (tester) async {
      await mount(tester);
      await tester.tap(find.text('Anchor'));
      await tester.pumpAndSettle();
      final box = find.byKey(const ValueKey('anchor-box'));
      expect(box, findsOneWidget);
      final view = AnchorView(tester.getSize(box));
      await tester.tapAt(tester.getTopLeft(box) + view.at(0, 0, -50));
      // Past the double-click wait, which squares the view again.
      await tester.pump(const Duration(milliseconds: 400));
      final last = told.lastWhere((t) => t.containsKey('v_anchor_x'));
      expect(
        (last['v_anchor_x'], last['v_anchor_y'], last['v_anchor_z']),
        (0, 0, -50),
      );
      expect(find.text('Top left · Front'), findsOneWidget);
    },
  );

  testWidgets('Space separates 2D from 2.5D/3D with a gap and writes 0/1/2', (
    tester,
  ) async {
    await mount(tester);
    final seg2d = find.byKey(const ValueKey('space-2d-segment'));
    final segWorld = find.byKey(const ValueKey('space-world-segment'));
    expect(seg2d, findsOneWidget);
    expect(segWorld, findsOneWidget);
    expect(
      tester.getTopLeft(segWorld).dx - tester.getTopRight(seg2d).dx,
      greaterThanOrEqualTo(4.0),
    );
    await tester.tap(find.text('2.5D'));
    await tester.pumpAndSettle();
    expect(told.last['v_space'], 1.0);
    await tester.tap(find.text('3D'));
    await tester.pumpAndSettle();
    expect(told.last['v_space'], 2.0);
    await tester.tap(find.text('2D'));
    await tester.pumpAndSettle();
    expect(told.last['v_space'], 0.0);
  });

  testWidgets(
    'toggling to 3D rotation mode drags X/Y on the inner sphere, Z on the outer ring, and resets on double-click',
    (tester) async {
      await mount(tester);
      final moveBtn = find.byKey(const ValueKey('transform-mode:move'));
      final rotBtn = find.byKey(const ValueKey('transform-mode:rotate'));
      expect(moveBtn, findsOneWidget);
      expect(rotBtn, findsOneWidget);

      await tester.tap(rotBtn);
      await tester.pumpAndSettle();
      expect(ws.notice, isNull);
      expect(ws.view['inspector.transform.preview_rotate'], isTrue);

      final preview = find.byKey(const ValueKey('transform-preview'));
      final center = tester.getCenter(preview);

      // Inner sphere drag: right (+X) turns Y+, down (+Y) turns X+.
      await tester.dragFrom(center, const Offset(16, 12));
      await tester.pump();
      final tilt = told.lastWhere((t) => t.containsKey('v_rotate_x'));
      expect(tilt['v_rotate_x']!, greaterThan(0));
      expect(tilt['v_rotate_y']!, greaterThan(0));

      // Outer ring drag from 12 o'clock clockwise turns Z+.
      final size = tester.getSize(preview);
      final outerR = size.height * 0.45 < 48.0 ? size.height * 0.45 : 48.0;
      final ringR = (outerR + outerR * 0.67) * 0.5;
      final topKnob = center + Offset(0, -ringR);
      await tester.dragFrom(topKnob, const Offset(20, 4));
      await tester.pump();
      final roll = told.lastWhere((t) => t.containsKey('v_rotate'));
      expect(roll['v_rotate']!, greaterThan(0));

      // Double-click inner sphere resets X and Y to 0°.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center);
      await tester.pump();
      final resetXY = told.lastWhere((t) => t.containsKey('v_rotate_x'));
      expect(resetXY['v_rotate_x'], 0);
      expect(resetXY['v_rotate_y'], 0);

      // Double-click outer ring resets Z to 0°.
      await tester.tapAt(center + Offset(0, ringR));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center + Offset(0, ringR));
      await tester.pump();
      final resetZ = told.lastWhere((t) => t.containsKey('v_rotate'));
      expect(resetZ['v_rotate'], 0);

      // Switching back to move mode keeps the Z knob and box dragging active.
      await tester.tap(moveBtn);
      await tester.pumpAndSettle();
      await tester.dragFrom(
        center + const Offset(-18, 10),
        const Offset(24, 0),
      );
      await tester.pump();
      final moved = told.lastWhere((t) => t.containsKey('v_x'));
      expect(moved['v_x']!, greaterThan(960));
    },
  );
}
