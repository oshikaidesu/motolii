import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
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
  @override
  late final _OpenLive live = _OpenLive(this);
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

      expect(ws.live.cancelCalls, 0);
      expect(downstreamSawEscape, isTrue);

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

      var downstreamEscapeCount = 0;
      bool downstream(KeyEvent e) {
        if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
          downstreamEscapeCount++;
        }
        return false;
      }

      HardwareKeyboard.instance.addHandler(downstream);
      addTearDown(() => HardwareKeyboard.instance.removeHandler(downstream));

      final tracks = find.byKey(const ValueKey('ws-tl-tracks'));
      expect(tracks, findsOneWidget);
      final start = tester.getTopLeft(tracks) + const Offset(40, 24);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(80, 40));
      await tester.pump();

      // First Escape cancels TimelinePane's own active selection-box drag.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(downstreamEscapeCount, 0);

      // Once cancelled, a subsequent Escape passes through to downstream handlers.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(downstreamEscapeCount, 1);

      await gesture.up();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
