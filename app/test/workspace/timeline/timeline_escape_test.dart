import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline.dart';

class _OpenLive extends LiveEdit {
  _OpenLive(super.ws);
  int cancelCalls = 0;

  @override
  bool get isOpen => true;

  @override
  bool cancel() {
    cancelCalls++;
    return true;
  }
}

class _FakeLiveWorkspace extends WorkspaceController {
  late final _OpenLive _live = _OpenLive(this);

  @override
  _OpenLive get live => _live;
}

void main() {
  Widget wrap(WorkspaceController ws) => WidgetsApp(
    color: const Color(0xFF000000),
    pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
        PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, _) => builder(context),
        ),
    home: WorkspaceScope(ws: ws, child: const TimelinePane()),
  );

  testWidgets(
    'TimelinePane does not swallow Escape when workspace.live is open by another panel',
    (tester) async {
      final ws = _FakeLiveWorkspace();
      addTearDown(ws.dispose);

      await tester.pumpWidget(wrap(ws));
      await tester.pump();

      final handled = await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(ws.live.cancelCalls, 0);
      expect(handled, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'TimelinePane consumes Escape to cancel its own active marquee drag and releases afterwards',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);

      await tester.pumpWidget(wrap(ws));
      await tester.pump();

      final tracks = find.byKey(const ValueKey('ws-tl-tracks'));
      expect(tracks, findsOneWidget);
      final start = tester.getTopLeft(tracks) + const Offset(40, 24);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(4, 4));
      await gesture.moveBy(const Offset(80, 40));
      await tester.pump();

      // First Escape cancels TimelinePane's own active selection-box drag.
      final handledDuringDrag = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.escape,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(handledDuringDrag, isTrue);

      // Once cancelled, a subsequent Escape is not consumed by TimelinePane.
      final handledAfterCancel = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.escape,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(handledAfterCancel, isFalse);

      await gesture.up();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'TimelinePane single-pointer state machine treats sub-slop jitter as tap and post-slop move as drag',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);

      await tester.pumpWidget(wrap(ws));
      await tester.pump();

      final tracks = find.byKey(const ValueKey('ws-tl-tracks'));
      final start = tester.getTopLeft(tracks) + const Offset(40, 24);

      // Sub-slop 2px jitter must NOT start a marquee drag (Escape stays unconsumed).
      final jitter = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await jitter.moveBy(const Offset(2, 1));
      await tester.pump();
      final escDuringJitter = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.escape,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      expect(escDuringJitter, isFalse);
      await jitter.up();
      await tester.pump();

      // Past 4px drag slop immediately arms the marquee drag (Escape consumes it).
      final dragGesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await dragGesture.moveBy(const Offset(6, 0));
      await tester.pump();
      final escDuringDrag = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.escape,
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      expect(escDuringDrag, isTrue);
      await dragGesture.up();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'TimelinePane layer label vertical drag reorders rows (HintRegion does not break GestureDetector hit-testing)',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      ws.project.layers.addAll([
        Layer(1, 'First', LayerKind.shape, 0, 120, const []),
        Layer(2, 'Second', LayerKind.shape, 0, 120, const []),
        Layer(3, 'Third', LayerKind.shape, 0, 120, const []),
      ]);

      await tester.pumpWidget(wrap(ws));
      await tester.pump();

      final row1 = find.byKey(const ValueKey('ws-tl-label-1'));
      final row3 = find.byKey(const ValueKey('ws-tl-label-3'));
      expect(row1, findsOneWidget);
      expect(row3, findsOneWidget);

      final y1Before = tester.getTopLeft(row1).dy;
      final gesture = await tester.startGesture(
        tester.getCenter(row1),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, 8));
      await tester.pump();
      await gesture.moveBy(const Offset(0, 64));
      await tester.pump();

      // While dragging down past row 2/3, row 1 visually follows the drag vertically.
      final y1During = tester.getTopLeft(row1).dy;
      expect(y1During, greaterThan(y1Before + 20));

      await gesture.up();
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
