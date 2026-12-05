// Widget tests for Settings > Workers tab: status rendering, stop control, and custom executable path override.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/bridge/worker_status.dart';
import 'package:motolii/workspace/window/settings/settings_popover.dart';

class _FakeWorkersBackend implements WorkerStatusBackend {
  _FakeWorkersBackend(this.workers);

  List<WorkerStatus> workers;
  final List<String> stopped = [];
  final List<(String, String)> pathUpdates = [];

  @override
  List<WorkerStatus> list() => List<WorkerStatus>.from(workers);

  @override
  int stop(String runnerId) {
    stopped.add(runnerId);
    workers = [
      for (final w in workers)
        if (w.id == runnerId)
          WorkerStatus(
            id: w.id,
            extensions: w.extensions,
            env: w.env,
            multiplex: w.multiplex,
            executable: w.executable,
            overridePath: w.overridePath,
            available: w.available,
            active: 0,
            pids: const [],
          )
        else
          w,
    ];
    return 1;
  }

  @override
  bool setPath(String runnerId, String exePath) {
    pathUpdates.add((runnerId, exePath));
    workers = [
      for (final w in workers)
        if (w.id == runnerId)
          WorkerStatus(
            id: w.id,
            extensions: w.extensions,
            env: w.env,
            multiplex: w.multiplex,
            executable: exePath.isNotEmpty
                ? exePath
                : '/Applications/Blender.app/Contents/MacOS/Blender',
            overridePath: exePath,
            available: true,
            active: 0,
            pids: const [],
          )
        else
          w,
    ];
    return true;
  }
}

List<WorkerStatus> _sampleWorkers() => const [
  WorkerStatus(
    id: 'blender',
    extensions: ['.blend', '.blend.py'],
    env: 'MOTOLII_BLENDER',
    multiplex: true,
    executable: '/Applications/Blender.app/Contents/MacOS/Blender',
    overridePath: '',
    available: true,
    active: 1,
    pids: [41022],
  ),
  WorkerStatus(
    id: 'dawn_webgpu',
    extensions: ['.tsl.js', '.webgpu.js', '.webgl.js', '.ts'],
    env: 'MOTOLII_NODE',
    multiplex: true,
    executable: '/opt/homebrew/bin/node',
    overridePath: '',
    available: true,
    active: 0,
    pids: [],
  ),
  WorkerStatus(
    id: 'python',
    extensions: ['.py'],
    env: 'MOTOLII_PYTHON',
    multiplex: false,
    executable: '',
    overridePath: '',
    available: false,
    active: 0,
    pids: [],
  ),
];

void main() {
  tearDown(() {
    ExternalWorkers.testBackend = null;
  });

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

  testWidgets(
    'Settings > Workers lists workers, stops running worker, and saves custom path',
    (tester) async {
      final fake = _FakeWorkersBackend(_sampleWorkers());
      ExternalWorkers.testBackend = fake;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: HomeSettingsPopover(
              folder: '/tmp/projects',
              onFolder: null,
              onSkin: (_) {},
            ),
          ),
        ),
      );

      // Navigate to Workers tab via left sidebar.
      await tester.tap(find.byKey(const ValueKey('settings-nav-workers')));
      await tester.pumpAndSettle();

      expect(find.text('Blender'), findsOneWidget);
      expect(find.text('Dawn WebGPU (Node)'), findsOneWidget);
      expect(find.text('Python'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('PID 41022'), findsOneWidget);
      expect(find.text('Ready'), findsOneWidget);
      expect(find.text('Not found'), findsOneWidget);

      // Stop the running Blender worker and verify live state transitions to Ready.
      await tester.tap(
        find.byKey(const ValueKey('settings-worker-stop-blender')),
      );
      await tester.pumpAndSettle();

      expect(fake.stopped, ['blender']);
      expect(find.text('PID 41022'), findsNothing);
      expect(
        find.byKey(const ValueKey('settings-worker-stop-blender')),
        findsNothing,
      );

      // Edit and save a custom path override, then reset back to Auto.
      await tester.tap(
        find.byKey(const ValueKey('settings-worker-path-blender')),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('settings-worker-input-blender')),
        '/opt/blender-4.5/blender',
      );
      await tester.tap(
        find.byKey(const ValueKey('settings-worker-save-blender')),
      );
      await tester.pumpAndSettle();

      expect(fake.pathUpdates.last, ('blender', '/opt/blender-4.5/blender'));
      expect(find.text('/opt/blender-4.5/blender'), findsOneWidget);
      expect(find.text('Custom path'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('settings-worker-path-blender')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('settings-worker-reset-blender')),
      );
      await tester.pumpAndSettle();

      expect(fake.pathUpdates.last, ('blender', ''));
      expect(find.text('Custom path'), findsNothing);
    },
  );
}
