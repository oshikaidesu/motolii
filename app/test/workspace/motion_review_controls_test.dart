// Tests for relative numeric operators, slow-motion preview rate, and clamp-loop header controls.
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart'
    show parseRelativeNumber;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline_header.dart';

void main() {
  group('parseRelativeNumber', () {
    double? eval(String s) {
      if (s == '10*2') return 20;
      if (s == '50*2') return 100;
      return null;
    }

    test('applies +=, -=, *=, /= relative to current value', () {
      expect(parseRelativeNumber('+=100', 50, eval), 150);
      expect(parseRelativeNumber('-=25.5', 50, eval), 24.5);
      expect(parseRelativeNumber('*=2', 50, eval), 100);
      expect(parseRelativeNumber('/=4', 50, eval), 12.5);
      expect(parseRelativeNumber('+= 10*2', 50, eval), 70);
      expect(parseRelativeNumber('/=0', 50, eval), isNull);
    });

    test('preserves plain numbers and legacy * / shorthand', () {
      expect(parseRelativeNumber('42.5', 50, eval), 42.5);
      expect(parseRelativeNumber('*2', 50, eval), 100);
      expect(parseRelativeNumber('', 50, eval), isNull);
      expect(parseRelativeNumber('+=10', null, eval), isNull);
    });
  });

  group('Playhead preview rate', () {
    test('cycles 1x -> 0.5x -> 0.25x -> 1x and toggles slow motion', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);

      expect(ws.previewRate, 1.0);
      ws.playhead.cyclePreviewRate();
      expect(ws.previewRate, 0.5);
      ws.playhead.cyclePreviewRate();
      expect(ws.previewRate, 0.25);
      ws.playhead.cyclePreviewRate();
      expect(ws.previewRate, 1.0);

      ws.playhead.toggleSlowMotion();
      expect(ws.previewRate, 0.5);
      ws.playhead.toggleSlowMotion();
      expect(ws.previewRate, 1.0);
    });
  });

  group('TimelineHeader clamp & preview rate controls', () {
    testWidgets('cycles preview speed and fires clamp callback', (
      tester,
    ) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      var clampCalls = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: WorkspaceScope(
            ws: ws,
            child: SizedBox(
              width: 1100,
              height: 40,
              child: TimelineHeader(
                ws: ws,
                loop: true,
                clamped: false,
                zoom: 1.0,
                onToggle: () {},
                onStep: (_) {},
                onLoop: () {},
                onClamp: () => clampCalls++,
                onZoom: (_, {anchor, animate = true}) {},
                onFit: () {},
                onMark: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('1×'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ws-tl-preview-rate')));
      await tester.pump();
      expect(ws.previewRate, 0.5);
      expect(find.text('0.5×'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ws-tl-preview-rate')));
      await tester.pump();
      expect(ws.previewRate, 0.25);
      expect(find.text('0.25×'), findsOneWidget);

      // Right-click resets immediately to 1x.
      await tester.tap(
        find.byKey(const ValueKey('ws-tl-preview-rate')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pump();
      expect(ws.previewRate, 1.0);
      expect(find.text('1×'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('ws-tl-clamp')));
      await tester.pump();
      expect(clampCalls, 1);
    });
  });
}
