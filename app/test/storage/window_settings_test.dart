// WindowFile caching, revision notification, and XML escaping/unescaping.
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/project/window_settings.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/media/folder_navigation.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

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

  test('round-trips WorkerPath_blender', () {
    WindowFile.set('WorkerPath_blender', '/opt/blender-4.5/blender');
    WindowFile.resetCacheForTest();
    expect(WindowFile.get('WorkerPath_blender'), '/opt/blender-4.5/blender');
  });

  test('rejects invalid XML tag characters in WindowFile.set', () {
    for (final bad in ['', '123', 'Bad Key', 'Bad<Tag>', 'Bad/Key', 'A"B']) {
      expect(() => WindowFile.set(bad, 'v'), throwsArgumentError);
    }
  });

  test(
    'folderPathOf resolves Favorites root instead of falling back to Project',
    () {
      final tempDir = Directory.systemTemp.createTempSync('motolii_fav_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final reads = ValueNotifier<int>(0);
      addTearDown(reads.dispose);
      final media = MediaController(ws, reads, ShelfTags.shared);
      addTearDown(() {
        media.removeFavoriteFolder(tempDir.path);
        media.dispose();
      });
      final c = ShelfContext(
        'Media',
        ShelfMemory(),
        '',
        ws,
        (fn) => fn(),
        () {},
      );

      expect(media.addFavoriteFolder(tempDir.path), isTrue);
      final favPath = folderPathOf(c, media, 'Favorites');
      expect(favPath, hasLength(1));
      expect(favPath.single.id, equals('Favorites'));
      expect(favPath.single.name, equals('Favorites'));

      final projPath = folderPathOf(c, media, 'Project');
      expect(projPath, hasLength(1));
      expect(projPath.single.id, equals('Project'));
    },
  );
}
