import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
