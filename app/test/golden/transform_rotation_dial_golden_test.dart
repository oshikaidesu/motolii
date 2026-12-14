// Golden: Transform preview mode toggle (Move/Scale with Z knob vs 3D Rotation trackball + outer Z ring).
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/transform_rotation_dial_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/cards/transform/transform_body.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';

import '../inspector/wgsl_card_fixture.dart' show wgslCard;
import '../main_tests_only.dart';

const _transformParams = '''
struct Params {
  /// @label(Space) @enum(2d, 2.5d, 3d) @default(2)
  space: u32,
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
}
''';

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('Transform Move vs 3D Rotation dial states contact sheet', (
    tester,
  ) async {
    final card = wgslCard(
      'Transform',
      _transformParams,
      toneOf: () => const Color(0xFF9AA4B2),
    );

    InspectorValues makeDoc({
      required bool rotateMode,
      double rx = 0,
      double ry = 0,
      double rz = 0,
      double sz = 0,
    }) {
      final doc = InspectorValues(LayerKind.shape)
        ..numbers['v_space'] = 2
        ..numbers['v_x'] = 960
        ..numbers['v_y'] = 540
        ..numbers['v_z'] = 0
        ..numbers['v_scale_x'] = 100
        ..numbers['v_scale_y'] = 100
        ..numbers['v_scale_z'] = sz
        ..numbers['v_rotate_x'] = rx
        ..numbers['v_rotate_y'] = ry
        ..numbers['v_rotate'] = rz
        ..flags['transform.preview_rotate'] = rotateMode;
      addTearDown(doc.dispose);
      return doc;
    }

    final moveDoc = makeDoc(rotateMode: false, rz: 15);
    final rotZero = makeDoc(rotateMode: true);
    final rotTilted = makeDoc(
      rotateMode: true,
      rx: 17,
      ry: 49,
      rz: 24,
      sz: 100,
    );
    final rotBack = makeDoc(
      rotateMode: true,
      rx: -22,
      ry: 145,
      rz: -35,
      sz: 100,
    );

    tester.view.physicalSize = const Size(760, 560);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Widget tile(String title, InspectorValues doc) => SizedBox(
      width: 356,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(5)),
            child: Text(title, style: TextStyles.label(Grey.g63)),
          ),
          Container(
            padding: EdgeInsets.all(Shape.s(10)),
            decoration: BoxDecoration(
              color: WindowTokens.card,
              borderRadius: Shape.round(WindowTokens.radius),
              border: Border.all(color: WindowTokens.line),
            ),
            child: InspectorScope(
              doc: doc,
              tick: 0,
              child: TransformBody(card),
            ),
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: WindowTokens.body,
          child: Padding(
            padding: EdgeInsets.all(Shape.s(14)),
            child: Wrap(
              spacing: Shape.s(16),
              runSpacing: Shape.s(14),
              children: [
                tile('Move Mode (Z knob kept)', moveDoc),
                tile('3D Rotation — 0°', rotZero),
                tile('3D Rotation — X:17° Y:49° Z:24°', rotTilted),
                tile('3D Rotation — Backface (Y:145°)', rotBack),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/transform_rotation_dial.png'),
    );
  });
}
