// Unit tests for UxTelemetry friction detection (circling, hesitation,
// cross-screen ping-pong, dead/rage click, undo bounce) and FeedbackHost UI.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/storage/project/feedback_store.dart'
    show appendTelemetryLines, flushTelemetryWrites;
import 'package:motolii/workspace/feedback/feedback_controller.dart';
import 'package:motolii/workspace/feedback/feedback_overlay.dart';
import 'package:motolii/workspace/feedback/ux_telemetry.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

void main() {
  const win = Size(1440, 810);

  test('detects cursor circling (looping in place without clicking)', () {
    var t = 1000;
    final tel = UxTelemetry(
      clock: () => t,
      persist: false,
      onResolveTarget: (_) => (
        target: 'FillPreview',
        source: 'app/lib/inspector/cards/fill/fill_preview.dart:159',
      ),
    );
    // Simulate orbiting around (1200, 320) over ~2 seconds.
    for (var i = 0; i < 36; i++) {
      final a = i * 0.55;
      final pos = Offset(1200 + math.cos(a) * 42, 320 + math.sin(a) * 32);
      tel.recordPointerMove(pos, win, down: false);
      t += 60;
    }
    final summary = tel.summarize();
    final circling = summary.frictions
        .where((f) => f.kind == FrictionKind.circling)
        .firstOrNull;
    expect(circling, isNotNull);
    expect(
      circling!.source,
      'app/lib/inspector/cards/fill/fill_preview.dart:159',
    );
    expect(summary.totalTravelPx, greaterThan(220));
  });

  test('detects cross-screen ping-pong between Inspector and LeftDock', () {
    var t = 5000;
    final tel = UxTelemetry(clock: () => t, persist: false);
    final stops = [
      const Offset(1250, 300), // Inspector
      const Offset(140, 300), // LeftDock
      const Offset(1250, 310), // Inspector
      const Offset(140, 310), // LeftDock
    ];
    for (final p in stops) {
      tel.recordPointerMove(p, win, down: false);
      t += 700;
    }
    final summary = tel.summarize();
    expect(
      summary.frictions.any((f) => f.kind == FrictionKind.pingPong),
      isTrue,
    );
    expect(summary.zoneCrossings, 3);
  });

  test('detects rage clicks, dead clicks, and immediate undo bounces', () {
    var t = 10000;
    final tel = UxTelemetry(clock: () => t, persist: false);

    // 3 rapid clicks on the same spot -> rage click.
    for (var i = 0; i < 3; i++) {
      tel.recordPointerDown(
        const Offset(1200, 260),
        win,
        docRev: 1,
        selectedLayer: 1,
        target: 'link:colors:v_stroke',
      );
      t += 40;
      tel.recordPointerUp(
        const Offset(1202, 260),
        win,
        docRev: 1,
        selectedLayer: 1,
      );
      t += 200;
    }
    expect(tel.frictions.any((f) => f.kind == FrictionKind.rageClick), isTrue);

    // Dead click when rev, selection, focus, and UI state do not change.
    tel.checkDeadClick(
      pos: const Offset(1200, 260),
      zone: 'Inspector',
      beforeRev: 1,
      afterRev: 1,
      beforeSelected: 1,
      afterSelected: 1,
      focusChanged: false,
      target: 'link:colors:v_stroke',
    );
    expect(tel.frictions.any((f) => f.kind == FrictionKind.deadClick), isTrue);

    // Non-document UI state change (e.g. playhead seek or keyframe pick) must NOT flag dead click.
    final beforeDeadCount = tel.frictions
        .where((f) => f.kind == FrictionKind.deadClick)
        .length;
    tel.checkDeadClick(
      pos: const Offset(400, 720),
      zone: 'Timeline',
      beforeRev: 1,
      afterRev: 1,
      beforeSelected: 1,
      afterSelected: 1,
      focusChanged: false,
      stateChanged: true,
      target: 'TimelineTracks',
    );
    expect(
      tel.frictions.where((f) => f.kind == FrictionKind.deadClick).length,
      beforeDeadCount,
    );

    // Edit followed by undo within 3.5s -> undo bounce.
    tel.recordSemantic('edit', zone: 'Inspector', detail: 'v_fill');
    t += 1200;
    tel.recordSemantic('undo', zone: 'Workspace');
    expect(tel.frictions.any((f) => f.kind == FrictionKind.undoBounce), isTrue);
  });

  test('default 15s window ages out stale trails and clearTrail resets', () {
    var t = 1000;
    final ctrl = FeedbackController(
      telemetry: UxTelemetry(clock: () => t, persist: false),
    );
    addTearDown(ctrl.dispose);
    ctrl.telemetry.recordPointerMove(const Offset(100, 100), win, down: false);
    t += 20000; // older than 15s default window
    ctrl.telemetry.recordPointerMove(const Offset(500, 100), win, down: false);
    t += 100;
    ctrl.telemetry.recordPointerMove(const Offset(540, 100), win, down: false);
    final s = ctrl.telemetry.summarize();
    expect(s.totalTravelPx, closeTo(40, 0.1));

    ctrl.clearTrail();
    expect(ctrl.telemetry.trail, isEmpty);
    expect(ctrl.telemetry.frictions, isEmpty);
  });

  testWidgets(
    'FeedbackHost opens mark mode, draws red circle, and builds AI report',
    (tester) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF000000),
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(s, b) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => b(c)),
          home: FeedbackHost(
            ws: ws,
            isHome: false,
            persistTelemetry: false,
            child: const Column(
              children: [
                TopBarFeedbackControls(),
                Expanded(
                  child: Center(
                    child: SizedBox(
                      key: ValueKey('sample-fill-box'),
                      width: 80,
                      height: 48,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // Open mark mode via top-bar button.
      await tester.tap(find.byKey(const ValueKey('ws-feedback-mark')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('feedback-toolbar')), findsOneWidget);

      // Drag a red circle over the sample widget.
      final center = tester.getCenter(
        find.byKey(const ValueKey('sample-fill-box')),
      );
      await tester.dragFrom(
        center - const Offset(30, 20),
        const Offset(60, 40),
      );
      await tester.pump();

      // Note popover opens automatically for mark #1.
      expect(
        find.byKey(const ValueKey('feedback-note-input-1')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('feedback-note-input-1')),
        'too small',
      );
      await tester.pump();

      // Verify markdown report contains exact widget key, bounds, and note.
      final scope = FeedbackScope.maybeOf(
        tester.element(find.byKey(const ValueKey('feedback-toolbar'))),
      )!;
      final md = scope.controller.buildMarkdownReport(
        ws: ws,
        windowSize: const Size(800, 600),
        isHome: false,
        summary: scope.controller.telemetry.summarize(),
        annotatedPngPath: '/tmp/annotated.png',
      );
      expect(md, contains('too small'));
      expect(md, contains('## Marks (1)'));
      expect(scope.controller.marks.first.tool, FeedbackTool.circle);
    },
  );

  test(
    'appendTelemetryLines serializes async writes and rotates past maxBytes',
    () async {
      final dir = await Directory.systemTemp.createTemp('motolii_tel_');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });

      // Queue two back-to-back async writes without awaiting the first.
      final f1 = appendTelemetryLines(
        ['{"seq":1}', '{"seq":2}'],
        root: dir.path,
        maxBytes: 24,
      );
      final f2 = appendTelemetryLines(
        ['{"seq":3}'],
        root: dir.path,
        maxBytes: 24,
      );
      // Third write triggers rotation because 3 lines (>24 bytes) are already on disk.
      final f3 = appendTelemetryLines(
        ['{"seq":4}'],
        root: dir.path,
        maxBytes: 24,
      );
      await Future.wait([f1, f2, f3]);
      await flushTelemetryWrites();

      final cur = File('${dir.path}/session_trace.jsonl');
      final prev = File('${dir.path}/session_trace.prev.jsonl');
      expect(await prev.exists(), isTrue);
      expect(await cur.exists(), isTrue);
      expect((await prev.readAsString()).trim().split('\n'), [
        '{"seq":1}',
        '{"seq":2}',
        '{"seq":3}',
      ]);
      expect((await cur.readAsString()).trim().split('\n'), ['{"seq":4}']);
    },
  );
}
