// Property-based & stateful invariant tests for InspectorValues gestures & linked keys,
// signal_pipes bidirectional serialization, and text_ranges Unicode range edits.
import 'package:flutter_test/flutter_test.dart';
import 'package:kiri_check/kiri_check.dart';

import 'package:motolii/inspector/cards/text/text_ranges.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_state.dart'
    show KeyframeState, LayerKind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/signal_pipes.dart';

void main() {
  group('InspectorValues stateful gesture & linked-key PBT', () {
    property('cancelGesture restores exact pre-gesture numbers and strings after any edit sequence', () {
      final ops = list(
        combine3(
          integer(min: 0, max: 3), // 0=set, 1=delta, 2=str, 3=setMany
          constantFrom(const ['v_x', 'v_y', 'v_scale_x', 'v_scale_y']),
          float(min: -500.0, max: 500.0, nan: false, infinity: false),
        ),
        minLength: 1,
        maxLength: 20,
      );
      forAll(ops, (seq) {
        final doc = InspectorValues(LayerKind.shape)
          ..numbers['v_x'] = 12.5
          ..numbers['v_y'] = -4.0
          ..numbers['v_scale_x'] = 1.0
          ..numbers['v_scale_y'] = 1.0
          ..strings['v_fill'] = '#112233';
        try {
          final snapNums = Map<String, double>.of(doc.numbers);
          final snapStrs = Map<String, String>.of(doc.strings);
          doc.beginGesture();
          expect(doc.inGesture, isTrue);
          for (final (kind, key, val) in seq) {
            switch (kind) {
              case 0:
                doc.set(key, val);
              case 1:
                doc.delta(key, val);
              case 2:
                doc.str('v_fill', '#${val.abs().round().toRadixString(16)}');
              case 3:
                doc.setMany({key: val});
            }
            for (final v in doc.numbers.values) {
              expect(v.isFinite, isTrue);
            }
          }
          doc.cancelGesture();
          expect(doc.inGesture, isFalse);
          expect(doc.numbers, equals(snapNums));
          expect(doc.strings, equals(snapStrs));
        } finally {
          doc.dispose();
        }
      }, maxExamples: 80);
    });

    property('setKey synchronizes linked scale axes strictly according to transform.link, solid Z default, and pickedCount', () {
      final arb = combine5(
        boolean(), // transform.link
        boolean(), // is3dSolid (scale_z default > 0)
        integer(min: 1, max: 3), // pickedCount
        constantFrom(const ['v_scale_x', 'v_scale_y', 'v_scale_z']),
        constantFrom(const [
          KeyframeState.off,
          KeyframeState.at,
          KeyframeState.anim,
        ]),
      );
      forAll(arb, (input) {
        final (link, solid, pickedCount, axis, state) = input;
        final doc = InspectorValues(LayerKind.shape)
          ..numbers['v_scale_x'] = 1.0
          ..numbers['v_scale_y'] = 1.0
          ..numbers['v_scale_z'] = solid ? 1.0 : 0.0
          ..numberDefaults['v_scale_z'] = solid ? 1.0 : 0.0
          ..flags['transform.link'] = link;
        doc.layer = InspectedLayer(
          kind: LayerKind.shape,
          pickedCount: pickedCount,
        );
        try {
          doc.setKey(axis, state);
          expect(doc.keys[axis], equals(state));
          final linkZ = pickedCount <= 1 && solid;
          final linked = linkZ
              ? const ['v_scale_x', 'v_scale_y', 'v_scale_z']
              : const ['v_scale_x', 'v_scale_y'];
          if (link && linked.contains(axis)) {
            for (final twin in linked) {
              expect(doc.keys[twin], equals(state));
            }
          }
          if (!linkZ && axis != 'v_scale_z') {
            expect(doc.keys['v_scale_z'], isNull);
          }
        } finally {
          doc.dispose();
        }
      }, maxExamples: 100);
    });
  });

  group('signal_pipes bidirectional serialization PBT', () {
    property('parseSignalLines(serializeSignalLines(lines)) is idempotent', () {
      final pipeArb = combine5(
        constantFrom(const ['x', 'y', 'opacity', 'rotate', 'scale_x']),
        constantFrom(const ['+', '*', '=']),
        float(min: -100.0, max: 100.0, nan: false, infinity: false),
        float(min: -100.0, max: 100.0, nan: false, infinity: false),
        boolean(),
      );
      forAll(list(pipeArb, minLength: 1, maxLength: 6), (specs) {
        final rawLines = <SignalLine>[];
        for (var i = 0; i < specs.length; i++) {
          final (prop, op, lo, hi, muted) = specs[i];
          final pipe = SignalPipe(
            prop: prop,
            op: op,
            lo: double.parse(lo.toStringAsFixed(3)),
            hi: double.parse(hi.toStringAsFixed(3)),
            source: 'wave',
            args: const ['sine', '1', '0'],
            muted: muted,
          );
          rawLines.add(SignalLine(index: i, raw: pipe.serialize(), pipe: pipe));
        }
        final text1 = serializeSignalLines(rawLines);
        final parsed1 = parseSignalLines(text1);
        final text2 = serializeSignalLines(parsed1);
        final parsed2 = parseSignalLines(text2);
        expect(text2, equals(text1));
        expect(parsed2.length, equals(parsed1.length));
        for (var i = 0; i < parsed1.length; i++) {
          final a = parsed1[i].pipe!;
          final b = parsed2[i].pipe!;
          expect((b.prop, b.op, b.muted), equals((a.prop, a.op, a.muted)));
          expect(b.lo, closeTo(a.lo, 1e-6));
          expect(b.hi, closeTo(a.hi, 1e-6));
        }
      }, maxExamples: 80);
    });
  });

  group('text_ranges Unicode & range invariant PBT', () {
    property(
      'styleRange/clearRange/shiftRanges never throw and keep all ranges valid',
      () {
        final arb = combine4(
          integer(min: 0, max: 30),
          integer(min: 1, max: 12),
          integer(min: 0, max: 10),
          integer(min: 0, max: 10),
        );
        forAll(arb, (input) {
          final (start, count, removed, inserted) = input;
          final styled = styleRange('', start, count, 'size', '48');
          expect(hasRangeStyle(styled, start, count), isTrue);
          expect(rangeValue(styled, start, count, 'size'), equals('48'));

          final shifted = shiftRanges(styled, start, removed, inserted);
          for (final r in readRanges(shifted)) {
            expect(r.start, greaterThanOrEqualTo(0));
            expect(r.count, greaterThan(0));
          }

          final cleared = clearRange(styled, start, count);
          expect(hasRangeStyle(cleared, start, count), isFalse);
        }, maxExamples: 100);
      },
    );
  });
}
