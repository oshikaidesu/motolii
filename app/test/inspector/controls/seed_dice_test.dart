// Pure-Dart unit tests for seedLabel inference and rollSeedValue non-repeatability.
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/controls/parameter_grid.dart'
    show rollSeedValue;
import 'package:motolii/inspector/controls/parameter_inference.dart';

void main() {
  test('seedLabel matches English and Japanese seed names only', () {
    expect(seedLabel('Seed'), isTrue);
    expect(seedLabel('Random Seed'), isTrue);
    expect(seedLabel('シード'), isTrue);
    expect(seedLabel('乱数シード'), isTrue);
    expect(seedLabel('Seed speed'), isFalse);
    expect(seedLabel('乱数幅'), isFalse);
    expect(seedLabel('Twist'), isFalse);
  });

  test('rollSeedValue stays in range and never repeats when span >= 2', () {
    for (final (lo, hi) in const [(0.0, 100.0), (0.0, 1.0), (-50.0, 50.0)]) {
      var v = lo;
      for (var i = 0; i < 40; i++) {
        final next = rollSeedValue(v, lo: lo, hi: hi);
        expect(next, greaterThanOrEqualTo(lo));
        expect(next, lessThanOrEqualTo(hi));
        expect(next, equals(next.roundToDouble()));
        expect(next, isNot(equals(v.roundToDouble())));
        v = next;
      }
    }
  });
}
