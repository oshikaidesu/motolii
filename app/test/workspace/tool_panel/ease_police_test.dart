import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/widgets/overlays/tip.dart';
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

Widget _hostEaseTool(
  WorkspaceController ws, {
  Size size = const Size(420, 260),
}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: WorkspaceScope(
      ws: ws,
      child: Overlay(
        initialEntries: [
          OverlayEntry(
            builder: (_) => Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: size.width,
                height: size.height,
                child: const EaseTool(),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

Future<void> _mouseDrag(
  WidgetTester tester,
  Offset from,
  Offset to, {
  List<Offset> via = const [],
}) async {
  final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump();
  final stops = [...via, to];
  var cur = from;
  for (final next in stops) {
    for (var i = 1; i <= 8; i++) {
      await g.moveTo(Offset.lerp(cur, next, i / 8.0)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    cur = next;
  }
  await g.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('Ease Police — D&D composition & reordering', () {
    testWidgets(
      'dragging a preset tile onto EaseGraph stacks it onto current ease',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        await tester.pumpWidget(_hostEaseTool(ws));
        await tester.pump();

        final from = tester.getCenter(find.byKey(const ValueKey('ease.Out')));
        final to = tester.getCenter(find.byType(EaseGraph));
        await _mouseDrag(tester, from, to);

        final current = eases[ws]?['new'];
        expect(current != null && easeIsLaid(said(current)), isTrue);
        expect(easeCards(said(current!)).length, 2);
        expect(find.byKey(const ValueKey('ease.card.0')), findsOneWidget);
        expect(find.byKey(const ValueKey('ease.card.1')), findsOneWidget);
      },
    );

    testWidgets(
      'dragging a preset tile onto the single existing card stacks it',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        await tester.pumpWidget(_hostEaseTool(ws));
        await tester.pump();

        final from = tester.getCenter(find.byKey(const ValueKey('ease.In')));
        final to = tester.getCenter(find.byKey(const ValueKey('ease.card.0')));
        await _mouseDrag(tester, from, to);

        final current = eases[ws]?['new'];
        expect(current != null && easeIsLaid(said(current)), isTrue);
        expect(easeCards(said(current!)).length, 2);
      },
    );

    testWidgets(
      'diagonal drag from preset ListView starts drag instead of losing to scroll',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        await tester.pumpWidget(_hostEaseTool(ws));
        await tester.pump();

        final from = tester.getCenter(find.byKey(const ValueKey('ease.Out')));
        final to = tester.getCenter(find.byType(EaseGraph));
        await _mouseDrag(tester, from, to, via: [from + const Offset(-4, -12)]);

        final current = eases[ws]?['new'];
        expect(current != null && easeIsLaid(said(current)), isTrue);
      },
    );

    testWidgets(
      'reordering stacked cards by D&D and inserting onto a nested card both work',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        await tester.pumpWidget(_hostEaseTool(ws));
        await tester.pump();

        // Stack Out onto default Ease -> [Ease, Out].
        await _mouseDrag(
          tester,
          tester.getCenter(find.byKey(const ValueKey('ease.Out'))),
          tester.getCenter(find.byType(EaseGraph)),
        );
        final before = easeCards(said(eases[ws]!['new']!));
        expect(before.length, 2);

        // Reorder card 0 -> card 1 via D&D (previously killed by EaseHoverBox opaque: false).
        await _mouseDrag(
          tester,
          tester.getCenter(find.byKey(const ValueKey('ease.card.0'))),
          tester.getCenter(find.byKey(const ValueKey('ease.card.1'))),
        );
        final reordered = easeCards(said(eases[ws]!['new']!));
        expect(reordered, [before[1], before[0]]);

        // Insert In at index 0 by dropping on card 0.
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

    testWidgets(
      'crossing a nested card target back to EaseGraph still drops cleanly',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        await tester.pumpWidget(_hostEaseTool(ws));
        await tester.pump();

        // First stack to 2 cards so card.0 has a nested DragTarget.
        await _mouseDrag(
          tester,
          tester.getCenter(find.byKey(const ValueKey('ease.Out'))),
          tester.getCenter(find.byType(EaseGraph)),
        );
        expect(easeCards(said(eases[ws]!['new']!)).length, 2);

        // Drag In over card 0 (nested DragTarget), then leave card 0 back to graph and drop.
        await _mouseDrag(
          tester,
          tester.getCenter(find.byKey(const ValueKey('ease.In'))),
          tester.getCenter(find.byType(EaseGraph)),
          via: [tester.getCenter(find.byKey(const ValueKey('ease.card.0')))],
        );
        expect(easeCards(said(eases[ws]!['new']!)).length, 3);
      },
    );
    testWidgets(
      'Tip preserves hit-test transparency on ignored children while restoring Draggable hits',
      (tester) async {
        var behindTapped = false;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Overlay(
              initialEntries: [
                OverlayEntry(
                  builder: (_) => Stack(
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => behindTapped = true,
                        child: const SizedBox(width: 100, height: 100),
                      ),
                      const Tip(
                        'Pass-through',
                        child: IgnorePointer(
                          child: SizedBox(width: 100, height: 100),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.tapAt(const Offset(50, 50));
        await tester.pump();
        expect(behindTapped, isTrue);
      },
    );

    test('EaseStack.inserted clamps out-of-range preview indices safely', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final stack = EaseStack(easingPreset('Ease'), ws);
      final multi = easeLaid([easingPreset('In'), easingPreset('Out')]);
      // Preview pile index can exceed base cards.length when dragging a multi-card preset.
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
