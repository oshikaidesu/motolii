// Tests for atomic fileKeep/chmod 600 verification, corrupt config preservation,
// private userCacheFolder paths, reference filename sanitization, and async free space.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/io/free_space.dart';
import 'package:motolii/storage/io/host_platform.dart' show userCacheFolder;
import 'package:motolii/storage/io/json_file.dart';
import 'package:motolii/storage/io/unique_name.dart' show firstFree;
import 'package:motolii/storage/project/panel_presets_file.dart';
import 'package:motolii/storage/project/saved_colors_file.dart';
import 'package:motolii/storage/shelf/shelf_tags_file.dart';
import 'package:motolii/storage/project/window_paths.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('json_file_configs_test_');
  });

  tearDown(() {
    chmodRunnerForTest = null;
    panelPresetsDirForTest = null;
    invalidatePanelPresetsCache();
    referencesDirForTest = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test(
    'fileKeep returns bool and enforces chmod 600 when ownerOnly is true',
    () {
      final secret = File('${tmp.path}/secret.json');
      expect(fileKeep(secret, '{"token":"abc"}', ownerOnly: true), isTrue);
      expect(secret.readAsStringSync(), '{"token":"abc"}');
      if (!Platform.isWindows) {
        expect(secret.statSync().mode & 0x1ff, 0x180);
      }

      // Write failure returns false without throwing.
      expect(fileKeep(File('${secret.path}/child.json'), '{}'), isFalse);
    },
  );

  test('fileKeep(ownerOnly: true) refuses to publish file if chmod fails', () {
    if (Platform.isWindows) return;
    chmodRunnerForTest = (exe, args) => ProcessResult(0, 1, '', 'denied');
    final secret = File('${tmp.path}/unreadable_secret.json');

    expect(fileKeep(secret, '{"token":"leak"}', ownerOnly: true), isFalse);
    expect(secret.existsSync(), isFalse);
    // Temp file must also be cleaned up.
    expect(tmp.listSync(), isEmpty);
  });

  test(
    'fileJsonChecked distinguishes missing vs corrupt and creates backup',
    () {
      final missing = File('${tmp.path}/missing.json');
      final missingRes = fileJsonChecked(missing);
      expect(missingRes.missing, isTrue);
      expect(missingRes.corrupt, isFalse);

      final broken = File('${tmp.path}/broken.json')
        ..writeAsStringSync('{oops');
      final brokenRes = fileJsonChecked(broken);
      expect(brokenRes.missing, isFalse);
      expect(brokenRes.corrupt, isTrue);
      expect(File('${broken.path}.corrupt').readAsStringSync(), '{oops');
    },
  );

  test('panel_presets_file backs up corrupt JSON and refuses to wipe on merge/write', () {
    panelPresetsDirForTest = Directory('${tmp.path}/presets')..createSync();
    invalidatePanelPresetsCache();

    final corruptFile = File('${panelPresetsDirForTest!.path}/MyPanel.json')
      ..writeAsStringSync('{not valid json');

    expect(readPanelPresets('MyPanel'), isEmpty);
    expect(
      File('${corruptFile.path}.corrupt').readAsStringSync(),
      '{not valid json',
    );

    mergePanelPresets('MyPanel', {'NewPreset': 1});
    expect(corruptFile.readAsStringSync(), '{not valid json');

    writePanelPresets('MyPanel', {'Replacement': 2});
    expect(corruptFile.readAsStringSync(), '{not valid json');
  });

  test('shelf_tags_file backs up corrupt tags.json and refuses to wipe on update/keep', () {
    final tagsFile = File('${tmp.path}/tags.json')
      ..writeAsStringSync('{corrupt');
    ownTagsAt(tagsFile.path);

    expect(readOwnTagsMap(), isEmpty);
    expect(File('${tagsFile.path}.corrupt').readAsStringSync(), '{corrupt');

    expect(updateOwnTags('Effects', 'Blur', add: const ['fav']), isEmpty);
    expect(tagsFile.readAsStringSync(), '{corrupt');

    keepOwnTags('{"Effects|Blur":["fav"]}');
    expect(tagsFile.readAsStringSync(), '{corrupt');
  });

  test('keepReference rejects path traversal and copies valid basenames', () {
    final src = File('${tmp.path}/photo.png')..writeAsBytesSync([1, 2, 3]);
    referencesDirForTest = Directory('${tmp.path}/refs');

    for (final bad in const [
      '',
      '.',
      '..',
      '../escape.png',
      'a/b.png',
      r'a\b.png',
      'foo..bar.png',
    ]) {
      expect(() => keepReference(src.path, bad), throwsArgumentError);
    }

    final copied = keepReference(src.path, 'palette.png');
    expect(File(copied).existsSync(), isTrue);
    expect(copied.startsWith(referencesDirForTest!.path), isTrue);
  });

  test('posterPath and newSnapshotPath use private userCacheFolder', () {
    final poster = posterPath();
    final snap = newSnapshotPath();
    expect(poster.startsWith(userCacheFolder), isTrue);
    expect(snap.startsWith(userCacheFolder), isTrue);
    if (!Platform.isWindows) {
      expect(File(poster).parent.statSync().mode & 0x1ff, 0x1c0);
      expect(File(snap).parent.statSync().mode & 0x1ff, 0x1c0);
    }
  });

  test('freeKilobytesOnAsync returns positive available disk space', () async {
    final kb = await freeKilobytesOnAsync(tmp.path);
    expect(kb, greaterThan(0));
  });

  test('firstFree picks base name or lowest unused numbered suffix', () {
    String free(Set<String> taken) =>
        firstFree('Deck', taken.contains, (n) => 'Deck $n');
    expect(free({}), 'Deck');
    expect(free({'Deck'}), 'Deck 2');
    expect(free({'Deck', 'Deck 2', 'Deck 3'}), 'Deck 4');
    expect(free({'Deck', 'Deck 3'}), 'Deck 2');
  });

  test('fileKeep/fileJson/fileList handle nested dirs, raw bytes, and invalid files', () {
    final nested = File('${tmp.path}/made/on/the/way/kept.json');
    fileKeep(nested, '{"decks": ["a", 2]}');
    expect(fileJson(nested), {
      'decks': ['a', 2],
    });

    final raw = File('${tmp.path}/raw.json');
    fileKeep(raw, '[7]'.codeUnits);
    expect(raw.readAsStringSync(), '[7]');

    expect(fileJson(File('${tmp.path}/missing.json')), isNull);
    expect(fileJson(raw..writeAsStringSync('not json')), isNull);

    raw.writeAsStringSync('["a", 2]');
    expect(fileList(raw), ['a', 2]);
    expect(fileList(raw..writeAsStringSync('{"a": 2}')), isEmpty);
    expect(fileList(raw..writeAsStringSync('not json')), isEmpty);
    expect(fileList(File('${tmp.path}/missing.json')), isEmpty);
  });
}
