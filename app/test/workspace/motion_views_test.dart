// Tests for Inspector randomizedParameterValue bounds and precision.
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart'
    show randomizedParameterValue;
import 'package:motolii/inspector/controls/parameter_inference.dart';

void main() {
  group('randomizedParameterValue', () {
    test('stays within bounds and respects decimal precision', () {
      const p = Parameter(
        id: 'blur',
        label: 'Blur',
        look: ParameterLook.bar,
        def: 0,
        min: 10,
        max: 20,
        dec: 1,
      );
      for (var i = 0; i < 40; i++) {
        final v = randomizedParameterValue(p, 15.0, i);
        expect(v, greaterThanOrEqualTo(10.0));
        expect(v, lessThanOrEqualTo(20.0));
        expect((v * 10).roundToDouble(), closeTo(v * 10, 1e-6));
      }
    });
  });
}
