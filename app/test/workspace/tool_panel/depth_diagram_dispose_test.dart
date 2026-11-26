import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/tool_panel/depth_diagram.dart';
import 'package:motolii/workspace/tool_panel/depth_lens.dart';

void main() {
  Widget wrap(
    WorkspaceController ws,
    DepthLens lens, {
    required void Function(double zPx, int? id) onFocus,
    required void Function(double focal) onFocal,
    required VoidCallback onDone,
    required VoidCallback onCancel,
  }) => Directionality(
    textDirection: TextDirection.ltr,
    child: WorkspaceScope(
      ws: ws,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 240,
          child: DepthDiagram(
            lens: lens,
            onFocus: onFocus,
            onFocal: onFocal,
            onDone: onDone,
            onCancel: onCancel,
          ),
        ),
      ),
    ),
  );

  // With size 300x240, default eye=(0,6), look=(0,0), point=200, focus=600:
  // worldRadius=7.5, scale=216/15=14.4, origin=(150, 110.4), focusUnits=3.0
  // -> focus bar centre is at (150.0, 110.4 + 3.0 * 14.4) = (150.0, 153.6).
  const focusBarCentre = Offset(150.0, 153.6);

  testWidgets('DepthDiagram Escape cancels an active focus-bar drag', (
    tester,
  ) async {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    final lens = DepthLens()
      ..point = 200
      ..focus = 600;
    var focusCalls = 0;
    var cancelCalls = 0;

    await tester.pumpWidget(
      wrap(
        ws,
        lens,
        onFocus: (zPx, _) {
          focusCalls++;
          lens.focus = zPx;
        },
        onFocal: (_) {},
        onDone: () {},
        onCancel: () => cancelCalls++,
      ),
    );

    final origin = tester.getTopLeft(find.byType(DepthDiagram));
    final gesture = await tester.startGesture(
      origin + focusBarCentre,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(0, -4));
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(focusCalls, greaterThan(0));
    expect(lens.focus, isNot(600));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(cancelCalls, 1);
    expect(lens.focus, 600);

    await gesture.up();
    await tester.pump();
  });

  testWidgets(
    'DepthDiagram removes HardwareKeyboard handler on dispose during drag',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final lens = DepthLens()
        ..point = 200
        ..focus = 600;
      var focusCalls = 0;
      var cancelCalls = 0;

      await tester.pumpWidget(
        wrap(
          ws,
          lens,
          onFocus: (zPx, _) {
            focusCalls++;
            lens.focus = zPx;
          },
          onFocal: (_) {},
          onDone: () {},
          onCancel: () => cancelCalls++,
        ),
      );

      final origin = tester.getTopLeft(find.byType(DepthDiagram));
      final gesture = await tester.startGesture(
        origin + focusBarCentre,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, -4));
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump();
      expect(focusCalls, greaterThan(0));

      // Unmount while the drag is still active (before pointer release).
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      var downstreamSawEscape = false;
      bool downstream(KeyEvent e) {
        if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
          downstreamSawEscape = true;
        }
        return false;
      }

      HardwareKeyboard.instance.addHandler(downstream);
      addTearDown(() => HardwareKeyboard.instance.removeHandler(downstream));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(cancelCalls, 0);
      expect(downstreamSawEscape, isTrue);

      await gesture.up();
    },
  );
}
