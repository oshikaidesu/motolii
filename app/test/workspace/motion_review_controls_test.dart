// Pure-Dart unit tests for relative numeric operators and slow-motion preview rate cycling.
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart'
    show parseRelativeNumber;
import 'package:motolii/workspace/state/workspace_controller.dart';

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
}
