// Pure-Dart unit test for WorkerStatus JSON schema parsing.
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/bridge/worker_status.dart';

void main() {
  test('WorkerStatus.fromJson parses engine status array schema', () {
    final w = WorkerStatus.fromJson({
      'id': 'blender',
      'state': 'running',
      'executable': '/Applications/Blender.app/Contents/MacOS/Blender',
      'env': 'MOTOLII_BLENDER',
      'override': '',
      'multiplex': true,
      'activeCount': 2,
      'pids': [111, 222],
      'extensions': ['.blend', '.blend.py'],
    });
    expect(w.id, 'blender');
    expect(w.available, isTrue);
    expect(w.isRunning, isTrue);
    expect(w.active, 2);
    expect(w.pids, [111, 222]);
    expect(w.extensions, ['.blend', '.blend.py']);

    final missing = WorkerStatus.fromJson({
      'id': 'python',
      'state': 'missing',
      'executable': '',
      'env': 'MOTOLII_PYTHON',
      'override': '',
      'multiplex': false,
      'activeCount': 0,
      'pids': <int>[],
      'extensions': ['.py'],
    });
    expect(missing.available, isFalse);
    expect(missing.isRunning, isFalse);
  });
}
