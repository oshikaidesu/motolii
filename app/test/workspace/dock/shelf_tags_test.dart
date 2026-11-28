// ShelfTags: the user's own tags are kept in a file and come back, with the tags an item already has.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/dock/common/shelf_tags.dart';

import '../../main_tests_only.dart';

void main() {
  if (skipUnlessEveryTest()) return;
  test('own tags set on an item are read back by a new window', () {
    final dir = Directory.systemTemp.createTempSync('shelf_tags');
    addTearDown(() => dir.deleteSync(recursive: true));
    ShelfTags.ownAt('${dir.path}/tags.json');

    ShelfTags().setOwn('Effects', 'corner pin', ['#Basic', ' warp ', '']);

    final again = ShelfTags();
    expect(again.ownOf('Effects', 'corner pin'), {'basic', 'warp'});
    expect(again.of('Effects', 'corner pin', {'time'}), {
      'time',
      'basic',
      'warp',
    });
    expect(again.ownOf('Effects', 'other'), isEmpty);
  });

  test('setting no tags removes the item from the file', () {
    final dir = Directory.systemTemp.createTempSync('shelf_tags');
    addTearDown(() => dir.deleteSync(recursive: true));
    ShelfTags.ownAt('${dir.path}/tags.json');

    ShelfTags()
      ..setOwn('Effects', 'a', ['x'])
      ..setOwn('Effects', 'a', []);

    expect(ShelfTags().ownOf('Effects', 'a'), isEmpty);
  });

  test(
    '#tag search matches tags explicitly and ranks completions by frequency',
    () {
      final dir = Directory.systemTemp.createTempSync('shelf_tags_search');
      addTearDown(() => dir.deleteSync(recursive: true));
      ShelfTags.ownAt('${dir.path}/tags.json');

      expect(ShelfTags.hit('#glitch', 'VHS Look', {'glitch', 'retro'}), isTrue);
      expect(ShelfTags.hit('#vhs', 'VHS Look', {'glitch', 'retro'}), isFalse);
      expect(ShelfTags.hit('#', 'VHS Look', const {}), isTrue);

      final tags = ShelfTags();
      for (var i = 0; i < 12; i++) {
        tags.of('Effects', 'fx_$i', {
          'blur',
          if (i < 3) 'bloom',
          if (i < 5) 'motion-blur',
        });
      }
      // Bare `#` surfaces top tags sorted by real item count.
      final top = tags.completingWithCounts('Effects', '#');
      expect(top.items.first, ('blur', 12));
      expect(top.items[1], ('motion-blur', 5));
      expect(top.items[2], ('bloom', 3));

      // Substring match finds `motion-blur` after prefix `blur` and preserves `#` on complete.
      final sub = tags.completingWithCounts('Effects', '#bl');
      expect(sub.items.map((e) => e.$1).toList(), [
        'blur',
        'bloom',
        'motion-blur',
      ]);
      expect(ShelfTags.complete('glow #bl', 'blur'), 'glow #blur ');
      expect(ShelfTags.complete('glow bl', 'blur'), 'glow blur ');
    },
  );
}
