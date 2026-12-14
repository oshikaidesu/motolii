// Regression police tests for Wave B (Timeline) and Wave C (Inspector/Signals/Controls) audit fixes.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show CopiedKeyframe;

import 'inspector_sync_fixture.dart';
import 'wgsl_card_fixture.dart' show wgslCard;

const _transformParams = '''
struct Params {
  /// @label(X) @unit(px) @default(960)
  x: f32,
  /// @label(Opacity) @range(0, 100) @unit(%) @default(100)
  opacity: f32,
  /// @label(Scale X) @unit(%) @default(100)
  scale_x: f32,
  /// @label(Scale Y) @unit(%) @default(200)
  scale_y: f32,
}
''';

void main() {
  group('Wave C — Signal preset & footer unit conversion', () {
    test('defaultSignalRange converts display px/% into engine units', () {
      // Position X on 1920x1080: reading=(540, 960), current=960px -> ~240px = 0.44 stage units (never 240!).
      final (xLo, xHi) = defaultSignalRange(
        current: 960.0,
        unitScale: 540.0,
        unitOffset: 960.0,
      );
      expect(xLo, 0.0);
      expect(xHi, greaterThan(0.05));
      expect(xHi, lessThan(1.0));

      // Opacity 0..100%: reading=(100, 0) -> 0.25 engine units (never 25!).
      final (oLo, oHi) = defaultSignalRange(
        min: 0.0,
        max: 100.0,
        current: 100.0,
        unitScale: 100.0,
        unitOffset: 0.0,
      );
      expect(oLo, 0.0);
      expect(oHi, closeTo(0.25, 1e-6));

      // Absolute '=' pipe maps display [0, 1080] with flipped Y (-540, 540) to [-1, 1].
      final (yLo, yHi) = defaultSignalRange(
        min: 0.0,
        max: 1080.0,
        op: '=',
        unitScale: -540.0,
        unitOffset: 540.0,
      );
      expect(yLo, closeTo(-1.0, 1e-6));
      expect(yHi, closeTo(1.0, 1e-6));

      // Ref preset uses stage units [-1, 1] instead of display [0, 100].
      final presets = signalPresetsFor(
        current: 960.0,
        unitScale: 540.0,
        unitOffset: 960.0,
        layers: const [(id: 7, name: 'Target', hasAudio: false)],
      );
      final refPreset = presets.firstWhere((p) => p.source == 'ref');
      expect(refPreset.args, ['7', 'x', '-1', '1']);
      expect(refPreset.hi, lessThan(1.0));
    });

    testWidgets(
      'ValuesCard signal footer drag steps smoothly in engine units without stalling',
      (tester) async {
        final previews = <String?>[];
        String? committed;
        final card = wgslCard(
          'Transform',
          _transformParams,
          toneOf: () => const Color(0xFF9AA4B2),
        );
        final live =
            ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
              const {},
              const {},
            ));
        addTearDown(live.dispose);
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Overlay(
              initialEntries: [
                OverlayEntry(
                  builder: (_) => Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 300,
                      child: InspectorHost(
                        layer: InspectedLayer(
                          kind: LayerKind.shape,
                          title: 'Rect',
                          cards: [card],
                        ),
                        snapshot: const InspectorSnapshot(
                          numbers: {'v_x': 960.0},
                          words: {'v_signals': 'x + 0 0.2 wave sine 1 0 0'},
                        ),
                        actions: CardActions(
                          onPreviewSignals: previews.add,
                          unitReadingOf: (prop) =>
                              prop == 'x' ? (540.0, 960.0) : (1.0, 0.0),
                        ),
                        edits: InspectorEdits(
                          onValues: (_, {required live}) {},
                          onDrop: () {},
                          onKey: (_, _) {},
                          onWords: (changed, {required live}) {
                            if (!live) committed = changed['v_signals'];
                            return true;
                          },
                          onAnimateAll: (_) {},
                          together: (f) => f(),
                          onRoute: (_) {},
                          onAim: (_) {},
                        ),
                        live: live,
                        child: ValuesCard(card),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
        final pill = find.textContaining('0..0.2');
        expect(pill, findsOneWidget);
        // Drag 30px right in small 2px increments (each increment ~0.0037 stage units).
        final gesture = await tester.startGesture(tester.getCenter(pill));
        for (var i = 0; i < 15; i++) {
          await gesture.moveBy(const Offset(2, 0));
          await tester.pump();
        }
        await gesture.up();
        await tester.pump();
        expect(committed, isNotNull);
        final parsed = parseSignalLines(committed!).first.pipe!;
        // Must have advanced smoothly in engine units (~0.2 + ~0.05 = ~0.25), not 0.2 (stalled) and not 30+ (unscaled px)!
        expect(parsed.hi, greaterThan(0.21));
        expect(parsed.hi, lessThan(0.6));
      },
    );
  });

  group('Wave C — InspectorSync Mixed same-as-lead edits', () {
    test('explicitly setting a Mixed number or string to lead value still emits to owner while untouched Mixed fields do not', () {
      final (doc, sync, owner) = syncStarted(
        snapshot: const InspectorSnapshot(
          numbers: {'v_amount': 1.0, 'v_x': 5.0},
          words: {'v_mode': 'High', 'name': 'Lead'},
        ),
      );
      doc.layer = InspectedLayer(
        kind: LayerKind.shape,
        cards: doc.cards,
        mixed: const {'v_amount', 'v_x', 'v_mode', 'name'},
      );
      // Clicking a Mixed toggle/field to the lead's existing value (1.0) MUST emit only v_amount, not untouched v_x.
      doc.set('v_amount', 1.0);
      expect(owner.take(), [
        '{',
        [
          'values',
          {'v_amount': 1.0},
        ],
        '}',
      ]);
      // Subsequent poke does NOT re-emit.
      doc.poke();
      expect(owner.take(), ['{', '}']);

      // Explicitly setting a Mixed string to lead's existing value MUST emit only v_mode, not untouched name.
      doc.str('v_mode', 'High');
      expect(owner.take(), [
        '{',
        [
          'words',
          {'v_mode': 'High'},
        ],
        '}',
      ]);
      doc.poke();
      expect(owner.take(), ['{', '}']);
    });
  });

  group('Wave C — Cancel gesture & Mixed NumberField Escape safety', () {
    test(
      'cancelGesture restores all mutated numbers and strings and drops drag',
      () {
        final (doc, _, owner) = syncStarted(
          snapshot: const InspectorSnapshot(
            numbers: {'v_amount': 4.0, 'v_x': 10.0},
            words: {'name': 'Start'},
          ),
        );
        doc.beginGesture();
        doc.setMany({'v_amount': 9.0, 'v_x': 50.0});
        doc.str('name', 'Changed');
        expect(owner.take(), isNotEmpty);

        doc.cancelGesture();
        expect(doc.inGesture, isFalse);
        expect(doc.get('v_amount'), 4.0);
        expect(doc.get('v_x'), 10.0);
        expect(doc.strings['name'], 'Start');
        expect(owner.take(), ['{', 'drop', '}']);
      },
    );

    testWidgets(
      'NumberField starting from null (Mixed) stays in onBy mode and calls onCancel on Escape',
      (tester) async {
        double? val;
        final deltas = <double>[];
        var cancelled = false;
        var grabbed = false;
        var dropped = false;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 100,
                height: 36,
                child: NumberField(
                  value: () => val,
                  text: (v, _) => v.toStringAsFixed(0),
                  perPx: 1.0,
                  keys: true,
                  onGrab: () => grabbed = true,
                  onDrop: () => dropped = true,
                  onCancel: () => cancelled = true,
                  onBy: (d) {
                    deltas.add(d);
                    // Simulate doc.delta populating numbers[id] mid-drag.
                    val = (val ?? 0) + d;
                  },
                  onChange: (_) => fail('Must not flip to onChange mid-drag'),
                ),
              ),
            ),
          ),
        );
        final field = find.byType(NumberField);
        final gesture = await tester.startGesture(tester.getCenter(field));
        await gesture.moveBy(const Offset(10, 0));
        await tester.pump();
        await gesture.moveBy(const Offset(10, 0));
        await tester.pump();
        expect(grabbed, isTrue);
        expect(deltas.length, 2);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await gesture.up();
        await tester.pump();

        expect(cancelled, isTrue);
        expect(dropped, isFalse);
      },
    );

    test('gestureStart anchors linked scale ratio across zero crossing', () {
      final card = wgslCard(
        'Transform',
        _transformParams,
        toneOf: () => const Color(0xFF9AA4B2),
      );
      final doc = InspectorValues(LayerKind.shape, cards: [card]);
      addTearDown(doc.dispose);
      doc.setMany({'v_scale_x': 100.0, 'v_scale_y': 200.0});
      doc.beginGesture();
      expect(doc.gestureStart('v_scale_x'), 100.0);
      expect(doc.gestureStart('v_scale_y'), 200.0);
      // Crossing 0 -> -50 -> +100 using gestureStart preserves 1:2 ratio.
      for (final target in [0.0, -50.0, 100.0]) {
        final base = doc.gestureStart('v_scale_x')!;
        doc.setMany({
          'v_scale_x': target,
          'v_scale_y': doc.gestureStart('v_scale_y')! * target / base,
        });
      }
      expect(doc.get('v_scale_x'), 100.0);
      expect(doc.get('v_scale_y'), 200.0);
      doc.endGesture();
    });
  });

  group('Wave B — Timeline state machines & multi-layer CopiedKeyframe', () {
    test(
      'CopiedKeyframe preserves source layer, timestamp, and word value',
      () {
        const CopiedKeyframe k = (
          layer: 3,
          name: 'text',
          after: 15,
          value: 0.0,
          easing: 'step',
          exactAt: 1.5,
          word: 'Hello\tWorld',
        );
        expect(k.layer, 3);
        expect(k.exactAt, 1.5);
        expect(k.name, 'text');
        expect(k.word, 'Hello\tWorld');
      },
    );
  });
}
