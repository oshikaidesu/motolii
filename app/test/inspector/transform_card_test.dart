// Core Transform card preview contracts: 2D drag -> Position X and 3D sphere/ring drag & reset.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/workspace/inspector_feed/values.dart' show writeFlags;
import 'package:motolii/workspace/state/workspace_controller.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

const _transform = '''
struct Params {
  /// @label(Space) @enum(2d, 2.5d, 3d) @default(0)
  space: u32,
  /// @label(Parent) @enum(None, Title) @default(0)
  parent: u32,
  /// @label(Post Process) @ui(toggle) @default(1)
  post_process: f32,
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

  Future<void> mount(
    WidgetTester tester, {
    Map<String, double> numbers = const {},
    Map<String, bool> flags = const {},
  }) async {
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
            snapshot: InspectorSnapshot(numbers: numbers, flags: flags),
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

  testWidgets('2D preview drag moves Position X and leaves Y unchanged', (
    tester,
  ) async {
    await mount(tester);
    final preview = find.byKey(const ValueKey('transform-preview'));
    await tester.dragFrom(
      tester.getCenter(preview) + const Offset(-18, 10),
      const Offset(30, 0),
    );
    await tester.pump();
    final last = told.lastWhere((t) => t.containsKey('v_x'));
    expect(last['v_x']!, greaterThan(960));
    expect(last['v_y'] ?? 540, 540);
  });

  testWidgets(
    '3D rotation mode drags X/Y on inner sphere, Z on outer ring, and resets on double-click',
    (tester) async {
      await mount(tester);
      await tester.tap(find.byKey(const ValueKey('transform-mode:rotate')));
      await tester.pumpAndSettle();
      expect(ws.view['inspector.transform.preview_rotate'], isTrue);

      final preview = find.byKey(const ValueKey('transform-preview'));
      final center = tester.getCenter(preview);

      await tester.dragFrom(center, const Offset(16, 12));
      await tester.pump();
      final tilt = told.lastWhere((t) => t.containsKey('v_rotate_x'));
      expect(tilt['v_rotate_x']!, greaterThan(0));
      expect(tilt['v_rotate_y']!, greaterThan(0));

      final size = tester.getSize(preview);
      final outerR = size.height * 0.45 < 48.0 ? size.height * 0.45 : 48.0;
      final ringR = (outerR + outerR * 0.67) * 0.5;
      await tester.dragFrom(center + Offset(0, -ringR), const Offset(20, 4));
      await tester.pump();
      expect(
        told.lastWhere((t) => t.containsKey('v_rotate'))['v_rotate']!,
        greaterThan(0),
      );

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center);
      await tester.pump();
      final resetXY = told.lastWhere((t) => t.containsKey('v_rotate_x'));
      expect((resetXY['v_rotate_x'], resetXY['v_rotate_y']), (0, 0));

      await tester.tapAt(center + Offset(0, ringR));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center + Offset(0, ringR));
      await tester.pump();
      expect(told.lastWhere((t) => t.containsKey('v_rotate'))['v_rotate'], 0);
    },
  );

  testWidgets(
    'Transform tucks default Parent and Post Process into a quiet fold and promotes active rows inline',
    (tester) async {
      await mount(tester, numbers: const {'v_parent': 0, 'v_post_process': 1});
      expect(
        find.byKey(const ValueKey('transform-options-fold')),
        findsOneWidget,
      );
      expect(find.text('Parent · Post Process'), findsOneWidget);
      expect(find.text('None'), findsNothing);

      // Expanding the fold reveals the untouched default rows.
      await tester.tap(find.byKey(const ValueKey('transform-options-fold')));
      await tester.pumpAndSettle();
      expect(find.text('None'), findsOneWidget);
      expect(find.text('Post Process'), findsOneWidget);

      // Active Parent promotes inline automatically while default Post Process stays tucked.
      await mount(
        tester,
        numbers: const {'v_parent': 1, 'v_post_process': 1},
        flags: const {'transform.options': false},
      );
      expect(find.text('Title'), findsOneWidget);
      expect(find.text('Post Process'), findsOneWidget);
      expect(find.text('Parent · Post Process'), findsNothing);
    },
  );
}
