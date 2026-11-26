// Verifies perf.log path resolution from nested engine/app working directories.
import 'dart:io' show Directory, File;

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/storage/perf_log_file.dart' show resolvePerfLogFile;

void main() {
  test('resolves app/build/perf.log from nested engine working directory', () {
    final tmp = Directory.systemTemp.createTempSync('motolii_perf_log_test_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final appBuild = Directory('${tmp.path}/app/build')
      ..createSync(recursive: true);
    final engineCwd = Directory('${tmp.path}/engine/out/filament_webgpu')
      ..createSync(recursive: true);

    final found = resolvePerfLogFile(roots: [engineCwd.path]);
    expect(found?.path, '${appBuild.path}/perf.log');
  });

  test('resolves build/perf.log when rooted inside app/', () {
    final tmp = Directory.systemTemp.createTempSync('motolii_perf_log_app_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    File('${tmp.path}/pubspec.yaml').writeAsStringSync('name: motolii\n');
    final build = Directory('${tmp.path}/build')..createSync(recursive: true);

    final found = resolvePerfLogFile(roots: [tmp.path]);
    expect(found?.path, '${build.path}/perf.log');
  });
}
