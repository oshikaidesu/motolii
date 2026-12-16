// The home screen's words about a project: the size, the length, the facts and the day it is filed under. The expected values are the
// examples of the code's own comments (CapCut's "02:13", AbsentMotion's "01:02:13", "9:16" and "1080p").
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/storage/project/project_files.dart';
import 'package:motolii/workspace/window/home_project.dart';

HomeProject _project(int wide, int high, double rate) =>
    HomeProject('/a/Film.motolii', DateTime(2026, 11, 11), 0)
      ..facts = (wide: wide, high: high, seconds: 1, rate: rate);

void main() {
  test('a size is given in the unit that keeps it short', () {
    expect(homeBytes(500), '500B');
    expect(homeBytes(1536), '1.5KB');
    expect(homeBytes(254 * 1024 * 1024), '254MB');
  });

  test('a length is minutes and seconds, or hours too from one hour', () {
    expect(homeLength(133), '02:13');
    expect(homeLength(3733), '01:02:13');
  });

  test('a project is named by its file without the extension', () {
    expect(_project(1, 1, 1).name, 'Film');
  });

  test('sampleProjectsIn lists bundled starter samples in sorted order', () {
    final samplesDir = '${Directory.current.parent.path}/shelves/samples';
    final found = sampleProjectsIn(samplesDir);
    expect(found.length, 3);
    expect(found[0].path, endsWith('01_Japanese_Typography.motolii'));
    expect(found[1].path, endsWith('02_Motion_Shapes.motolii'));
    expect(found[2].path, endsWith('03_Custom_Card_Playground.motolii'));
  });

  test('sampleTitle strips numeric prefix and underscores', () {
    final p = HomeProject(
      '/tmp/01_Japanese_Typography.motolii',
      DateTime(2026),
      100,
    );
    expect(sampleTitle(p), 'Japanese Typography');
  });

  test(
    'copySampleProject copies without mutating source and avoids collisions',
    () {
      final tmp = Directory.systemTemp.createTempSync('motolii_sample_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final srcFile = File('${tmp.path}/01_Japanese_Typography.motolii')
        ..writeAsStringSync('sample-bytes');
      final destDir = Directory('${tmp.path}/projects')..createSync();
      final sample = HomeProject(srcFile.path, DateTime(2026), 12);

      final first = copySampleProject(destDir.path, sample);
      expect(first, '${destDir.path}/Japanese Typography.motolii');
      expect(File(first).readAsStringSync(), 'sample-bytes');

      final second = copySampleProject(destDir.path, sample);
      expect(second, '${destDir.path}/Japanese Typography 2.motolii');
      expect(File(second).readAsStringSync(), 'sample-bytes');
      expect(srcFile.existsSync(), isTrue);
    },
  );
}
