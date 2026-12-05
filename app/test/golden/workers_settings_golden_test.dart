// Golden: Settings > Workers tab in Dark and Light shades.
// Run with:
//   flutter test --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/workers_settings_golden_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/bridge/worker_status.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/window/settings/settings_popover.dart';

import '../main_tests_only.dart';

class _GoldenWorkersBackend implements WorkerStatusBackend {
  @override
  List<WorkerStatus> list() => const [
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

  @override
  int stop(String runnerId) => 0;

  @override
  bool setPath(String runnerId, String exePath) => true;
}

void main() {
  if (skipUnlessEveryTest()) return;

  tearDown(() {
    ExternalWorkers.testBackend = null;
    Grey.shade.value = Shade.dark;
  });

  testWidgets('settings popover — Workers tab (dark & light)', (tester) async {
    ExternalWorkers.testBackend = _GoldenWorkersBackend();
    tester.view.physicalSize = const Size(620, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    Grey.shade.value = Shade.dark;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Container(
          color: Grey.g00,
          alignment: Alignment.center,
          child: HomeSettingsPopover(
            folder: '/Users/demo/Motolii',
            onFolder: () {},
            onSkin: (_) {},
            onClose: () {},
            initialPage: SettingsPage.workers,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(HomeSettingsPopover),
      matchesGoldenFile('goldens/settings_workers_dark.png'),
    );

    Grey.shade.value = Shade.light;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Container(
          color: Grey.g00,
          alignment: Alignment.center,
          child: HomeSettingsPopover(
            folder: '/Users/demo/Motolii',
            onFolder: () {},
            onSkin: (_) {},
            onClose: () {},
            initialPage: SettingsPage.workers,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(HomeSettingsPopover),
      matchesGoldenFile('goldens/settings_workers_light.png'),
    );
  });
}
