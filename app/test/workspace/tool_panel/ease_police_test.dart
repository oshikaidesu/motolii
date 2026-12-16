// Ease Police: steep Bezier accuracy/monotonicity, EaseStack bounds, and core D&D stack/reorder contract.
import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/easing/ease_stacks.dart';
import 'package:motolii/workspace/easing/ease_text.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_graph.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_stack.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_tool.dart';

double _exactBezierY(double x1, double y1, double x2, double y2, double x) {
  if (x <= 0) return 0;
  if (x >= 1) return 1;
  double sample(double p1, double p2, double s) {
    final inv = 1 - s;
    return 3 * inv * inv * s * p1 + 3 * inv * s * s * p2 + s * s * s;
  }

  double lo = 0, hi = 1, s = x;
  for (var i = 0; i < 64; i++) {
    s = 0.5 * (lo + hi);
    if (sample(x1, x2, s) < x) {
      lo = s;
    } else {
      hi = s;
    }
  }
  return sample(y1, y2, 0.5 * (lo + hi));
}

Widget _hostEaseTool(WorkspaceController ws) => Directionality(
  textDirection: TextDirection.ltr,
  child: WorkspaceScope(
    ws: ws,
    child: Overlay(
      initialEntries: [
        OverlayEntry(
          builder: (_) => const Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 420, height: 260, child: EaseTool()),
          ),
        ),
      ],
    ),
  ),
);

Future<void> _mouseDrag(WidgetTester tester, Offset from, Offset to) async {
  final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump();
  for (var i = 1; i <= 8; i++) {
    await g.moveTo(Offset.lerp(from, to, i / 8.0)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await g.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('Ease Police — D&D composition & reordering', () {
    testWidgets(
      'stacking onto EaseGraph, reordering stacked cards, and inserting onto a nested card all work',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        await tester.pumpWidget(_hostEaseTool(ws));
        await tester.pump();

        await _mouseDrag(
          tester,
          tester.getCenter(find.byKey(const ValueKey('ease.Out'))),
          tester.getCenter(find.byType(EaseGraph)),
        );
        final before = easeCards(said(eases[ws]!['new']!));
        expect(before.length, 2);

        await _mouseDrag(
          tester,
          tester.getCenter(find.byKey(const ValueKey('ease.card.0'))),
          tester.getCenter(find.byKey(const ValueKey('ease.card.1'))),
        );
        final reordered = easeCards(said(eases[ws]!['new']!));
        expect(reordered, [before[1], before[0]]);

        await _mouseDrag(
          tester,
          tester.getCenter(find.byKey(const ValueKey('ease.In'))),
          tester.getCenter(find.byKey(const ValueKey('ease.card.0'))),
        );
        final inserted = easeCards(said(eases[ws]!['new']!));
        expect(inserted.length, 3);
        expect(inserted.first, said(easingPreset('In')));
      },
    );

    test('EaseStack.inserted clamps out-of-range preview indices safely', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final stack = EaseStack(easingPreset('Ease'), ws);
      final multi = easeLaid([easingPreset('In'), easingPreset('Out')]);
      final out = stack.inserted(5, multi);
      expect(easeCards(said(out)).length, 3);
    });
  });

  group('Ease Police — curve accuracy & smoothness (no rounding jitter)', () {
    test('steep cubic-bezier matches exact mathematical Bezier within 1e-7 and has smooth slope', () {
      const cases = [
        (0.95, 0.0, 0.05, 1.0),
        (0.99, 0.0, 0.01, 1.0),
        (1.0, 0.0, 0.0, 1.0),
        (0.42, 0.0, 0.58, 1.0),
        (0.34, 1.56, 0.64, 1.0),
      ];
      for (final (x1, y1, x2, y2) in cases) {
        final e = Ease(EaseKind.bezier, Offset(x1, y1), Offset(x2, y2));
        double maxErr = 0;
        double maxNonMono = 0;
        double prev = 0;
        final monotonic = y1 >= 0 && y1 <= 1 && y2 >= 0 && y2 <= 1;
        for (var i = 0; i <= 768; i++) {
          final u = i / 768.0;
          final got = e.at(u);
          final exact = _exactBezierY(x1, y1, x2, y2, u);
          maxErr = math.max(maxErr, (got - exact).abs());
          if (monotonic && got < prev) {
            maxNonMono = math.max(maxNonMono, prev - got);
          }
          prev = got;
        }
        expect(
          maxErr,
          lessThan(1e-7),
          reason: 'Bezier($x1,$y1,$x2,$y2) maxErr=$maxErr',
        );
        expect(maxNonMono, equals(0.0));
      }
    });

    test(
      'stacked steep beziers stay exact and monotonic across 768 graph samples',
      () {
        const a = Ease(EaseKind.bezier, Offset(0.9, 0.0), Offset(0.1, 1.0));
        const b = Ease(EaseKind.bezier, Offset(0.85, 0.0), Offset(0.15, 1.0));
        final laid = easeLaid([a, b]);
        double maxNonMono = 0;
        double maxErr = 0;
        double prev = 0;
        for (var i = 0; i <= 768; i++) {
          final u = i / 768.0;
          final got = laid.at(u);
          final mid = _exactBezierY(0.9, 0.0, 0.1, 1.0, u);
          final exact = _exactBezierY(0.85, 0.0, 0.15, 1.0, mid);
          maxErr = math.max(maxErr, (got - exact).abs());
          if (got < prev) maxNonMono = math.max(maxNonMono, prev - got);
          prev = got;
        }
        expect(maxErr, lessThan(1e-6), reason: 'Stacked maxErr=$maxErr');
        expect(maxNonMono, equals(0.0));
      },
    );
  });
}
