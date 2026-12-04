// Unit tests for Graphite/Figma-style Alt-hold stage distance measurements.
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/stage/stage_measure.dart';

void main() {
  const comp = Rect.fromLTWH(0, 0, 1920, 1080);

  test('measures all 4 insets to composition bounds when target is null', () {
    const sel = Rect.fromLTWH(400, 200, 300, 180);
    final lines = computeAltMeasurements(selected: sel, comp: comp);
    expect(lines.length, 4);
    expect(lines.where((l) => l.horizontal).map((l) => l.px), [400.0, 1220.0]);
    expect(lines.where((l) => !l.horizontal).map((l) => l.px), [200.0, 700.0]);
  });

  test(
    'measures shortest horizontal & vertical gaps between disjoint peers',
    () {
      const sel = Rect.fromLTWH(100, 100, 200, 100);
      const peer = Rect.fromLTWH(450, 320, 160, 120);
      final lines = computeAltMeasurements(
        selected: sel,
        target: peer,
        comp: comp,
      );
      expect(lines.length, 2);
      final h = lines.firstWhere((l) => l.horizontal);
      final v = lines.firstWhere((l) => !l.horizontal);
      expect(h.from, 300.0);
      expect(h.to, 450.0);
      expect(h.px, 150.0);
      expect(v.from, 200.0);
      expect(v.to, 320.0);
      expect(v.px, 120.0);
    },
  );

  test('measures 4 inner insets when target wraps selected layer', () {
    const outer = Rect.fromLTWH(100, 100, 500, 400);
    const inner = Rect.fromLTWH(180, 160, 200, 120);
    final lines = computeAltMeasurements(
      selected: inner,
      target: outer,
      comp: comp,
    );
    expect(lines.length, 4);
    expect(lines.where((l) => l.horizontal).map((l) => l.px), [80.0, 220.0]);
    expect(lines.where((l) => !l.horizontal).map((l) => l.px), [60.0, 220.0]);
  });
}
