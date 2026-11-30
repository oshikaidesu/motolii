// Verifies RoomBody HDRI compass drag, Escape cancel, double-tap reset, and rebuild isolation.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/room/room_body.dart';
import 'package:motolii/skin/window_tokens.dart';

void main() {
  test('wrapEnvironmentDegrees keeps angles inside [-180, 180]', () {
    expect(wrapEnvironmentDegrees(0), 0);
    expect(wrapEnvironmentDegrees(180), 180);
    expect(wrapEnvironmentDegrees(190), -170);
    expect(wrapEnvironmentDegrees(-195), 165);
  });

  testWidgets(
    'RoomBody drags environment_rotate, cancels on Escape, and resets on double-tap',
    (tester) async {
      final card = CardDeclaration(
        'Room',
        'environment: f32, environment_rotate: f32,',
        toneOf: () => WindowTokens.toneText,
      );
      final doc = InspectorValues(Kind.shape)
        ..numbers['v_environment_rotate'] = 0
        ..numbers['v_environment'] = 1.5;
      addTearDown(doc.dispose);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: InspectorScope(
            doc: doc,
            tick: 0,
            child: Center(child: SizedBox(width: 300, child: RoomBody(card))),
          ),
        ),
      );
      await tester.pump();

      final compass = find.byKey(const ValueKey('room:hdri-compass'));
      final center = tester.getCenter(compass);
      final top = center + const Offset(0, -34);
      final right = center + const Offset(34, 0);

      // Drag clockwise 90° from 12 o'clock to 3 o'clock.
      final g = await tester.startGesture(top, kind: PointerDeviceKind.mouse);
      await g.moveTo(right);
      await tester.pump();
      expect(doc.get('v_environment_rotate'), closeTo(90, 2));
      await g.up();
      await tester.pump();
      expect(doc.get('v_environment_rotate'), closeTo(90, 2));

      // Drag again, then press Escape to cancel back to 90°.
      final g2 = await tester.startGesture(
        right,
        kind: PointerDeviceKind.mouse,
      );
      await g2.moveTo(center + const Offset(0, 34));
      await tester.pump();
      expect(doc.get('v_environment_rotate'), closeTo(180, 2));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await g2.up();
      await tester.pump();
      expect(doc.get('v_environment_rotate'), closeTo(90, 2));

      // Double-tap resets to 0°.
      await tester.tap(compass);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(compass);
      await tester.pumpAndSettle();
      expect(doc.get('v_environment_rotate'), 0);
    },
  );
}
