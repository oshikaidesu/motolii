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
}
