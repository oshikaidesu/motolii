// WindowFile caching, revision notification, and XML escaping/unescaping.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/window_settings.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('window_settings_test_');
    WindowFile.fileForTest = File('${dir.path}/window.xml');
    WindowFile.resetCacheForTest();
  });

  tearDown(() {
    WindowFile.fileForTest = null;
    WindowFile.resetCacheForTest();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('caches values in memory without re-reading disk on every get', () {
    WindowFile.set('Zoom', '1.25');
    expect(WindowFile.get('Zoom'), '1.25');

    // Delete the file on disk: get still serves from cache without disk I/O.
    WindowFile.fileForTest!.deleteSync();
    expect(WindowFile.get('Zoom'), '1.25');

    // Resetting the cache forces a fresh read from disk.
    WindowFile.resetCacheForTest();
    expect(WindowFile.get('Zoom'), isNull);
  });

  test(
    'swapping the backing file path invalidates the cache automatically',
    () {
      WindowFile.set('Skin', 'labs');
      expect(WindowFile.get('Skin'), 'labs');

      WindowFile.fileForTest = File('${dir.path}/other.xml');
      expect(WindowFile.get('Skin'), isNull);

      WindowFile.set('Skin', 'dark');
      expect(WindowFile.get('Skin'), 'dark');
    },
  );

  test('XML-escapes special characters on write and unescapes on read', () {
    const tricky =
        '/Users/me/A & B "Quoted" <Draft> \'v1\' &amp;quot;/doc.motolii';
    WindowFile.set('LastProject', tricky);

    final raw = WindowFile.fileForTest!.readAsStringSync();
    expect(raw, contains('&amp;'));
    expect(raw, contains('&quot;'));
    expect(raw, contains('&lt;'));
    expect(raw, contains('&gt;'));
    // No unescaped quotes inside the Value attribute.
    expect(
      RegExp(r'<LastProject\s+Value="([^"]*)"\s*/>').firstMatch(raw),
      isNotNull,
    );

    WindowFile.resetCacheForTest();
    expect(WindowFile.get('LastProject'), tricky);
  });

  test('set increments revision and null removes only the targeted key', () {
    final before = WindowFile.revision.value;
    WindowFile.set('Zoom', '1.10');
    WindowFile.set('Skin', 'mint');
    expect(WindowFile.revision.value, before + 2);

    WindowFile.set('Skin', null);
    expect(WindowFile.revision.value, before + 3);
    expect(WindowFile.get('Skin'), isNull);
    expect(WindowFile.get('Zoom'), '1.10');

    WindowFile.resetCacheForTest();
    expect(WindowFile.get('Skin'), isNull);
    expect(WindowFile.get('Zoom'), '1.10');
  });

  test(
    'backs up corrupt window.xml and refuses to silently wipe it on set',
    () {
      const corrupt = '<Motolii><Window><Zoom Value="1.5" TRUNCATED';
      WindowFile.fileForTest!.writeAsStringSync(corrupt);

      expect(WindowFile.get('Zoom'), isNull);
      final backup = File('${WindowFile.fileForTest!.path}.corrupt');
      expect(backup.existsSync(), isTrue);
      expect(backup.readAsStringSync(), corrupt);

      // Calling set() while disk file is corrupt must not overwrite window.xml.
      WindowFile.set('Skin', 'dark');
      expect(WindowFile.fileForTest!.readAsStringSync(), corrupt);

      // Once the user deletes the corrupt file, set() writes cleanly again.
      WindowFile.fileForTest!.deleteSync();
      WindowFile.set('Skin', 'dark');
      WindowFile.resetCacheForTest();
      expect(WindowFile.get('Skin'), 'dark');
    },
  );

  test(
    'round-trips WorkerPath_blender and legacy colon-key WorkerPath:blender',
    () {
      // Simulate an existing window.xml written with legacy colon keys.
      WindowFile.fileForTest!.writeAsStringSync(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<Motolii>\n\t<Window>\n'
        '\t\t<WorkerPath:blender Value="/legacy/blender"/>\n'
        '\t\t<Zoom Value="1.00"/>\n'
        '\t</Window>\n</Motolii>\n',
      );
      WindowFile.resetCacheForTest();
      expect(WindowFile.get('WorkerPath:blender'), '/legacy/blender');
      expect(WindowFile.get('Zoom'), '1.00');

      WindowFile.set('WorkerPath_blender', '/opt/blender-4.5/blender');
      WindowFile.set('WorkerPath:blender', '/legacy/updated');
      WindowFile.resetCacheForTest();
      expect(WindowFile.get('WorkerPath_blender'), '/opt/blender-4.5/blender');
      expect(WindowFile.get('WorkerPath:blender'), '/legacy/updated');
    },
  );

  test('rejects invalid XML tag characters in WindowFile.set', () {
    for (final bad in ['', '123', 'Bad Key', 'Bad<Tag>', 'Bad/Key', 'A"B']) {
      expect(() => WindowFile.set(bad, 'v'), throwsArgumentError);
    }
  });
}
