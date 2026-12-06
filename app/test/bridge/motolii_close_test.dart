// Motolii close() lifecycle: pending waiting completers and in-flight background ask drainage.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';

void main() {
  test(
    'close completes and clears pending waiting completers and is idempotent',
    () async {
      var freed = 0;
      final m = Motolii.forTest(onFree: () => freed++);
      final c1 = Completer<(int, String)>();
      final c2 = Completer<(int, String)>();
      m.waiting[1] = c1;
      m.waiting[2] = c2;

      m.close();
      expect(m.isClosed, isTrue);
      expect(m.waiting, isEmpty);
      expect(freed, 1);
      expect(await c1.future, (0, 'closed'));
      expect(await c2.future, (0, 'closed'));

      // Subsequent calls after close do not hang or free twice.
      m.close();
      expect(freed, 1);
      expect(await m.answered(99), (0, 'closed'));
      expect(m.later('set', layer: 1, name: 'x', number: 1), 0);
      expect(m.dragUpdate('x', 1), isFalse);
    },
  );

  test(
    'close defers native free until all in-flight trackAsk queries finish',
    () async {
      var freed = 0;
      final m = Motolii.forTest(onFree: () => freed++);
      final q1 = Completer<int>();
      final q2 = Completer<String>();

      final f1 = m.trackAsk(() => q1.future);
      final f2 = m.trackAsk(() => q2.future);
      expect(m.inFlightAsks, 2);

      var closeDone = false;
      final closing = m.closeAsync().then((_) {
        closeDone = true;
        expect(freed, 1);
      });
      expect(m.isClosed, isTrue);
      expect(freed, 0);
      expect(closeDone, isFalse);

      // New asks are rejected once closing has started.
      await expectLater(m.trackAsk(() async => 1), throwsStateError);

      q1.complete(42);
      expect(await f1, 42);
      await Future<void>.delayed(Duration.zero);
      expect(m.inFlightAsks, 1);
      expect(freed, 0);
      expect(closeDone, isFalse);

      // Error completion still drains the counter and frees native memory.
      final f2Expect = expectLater(f2, throwsException);
      q2.completeError(Exception('boom'));
      await f2Expect;
      await closing;
      expect(m.inFlightAsks, 0);
      expect(freed, 1);
      expect(closeDone, isTrue);
    },
  );

  test('embedTexts rejects non-positive dims without native call', () async {
    final m = Motolii.forTest();
    expect(await m.embedTexts('/nonexistent.onnx', ['hello'], dims: 0), isNull);
    expect(
      await m.embedTexts('/nonexistent.onnx', ['hello'], dims: -8),
      isNull,
    );
  });

  test('resolveLibraryPath opens bundled library directly for null or default dir', () {
    var liveCopyCalls = 0;
    String fakeLiveCopy(String built) {
      liveCopyCalls++;
      return '$built.live';
    }

    const defaultDir = '/App/Motolii.app/Contents/Resources/engine';
    const bundled = '/App/Motolii.app/Contents/Frameworks/libmotolii.dylib';

    // Standalone bundle with dir: null or dir: motoliiDir must skip _liveCopy.
    expect(
      Motolii.resolveLibraryPath(
        dir: null,
        defaultDir: defaultDir,
        bundled: bundled,
        ext: 'dylib',
        liveCopy: fakeLiveCopy,
      ),
      bundled,
    );
    expect(
      Motolii.resolveLibraryPath(
        dir: defaultDir,
        defaultDir: defaultDir,
        bundled: bundled,
        ext: 'dylib',
        liveCopy: fakeLiveCopy,
      ),
      bundled,
    );
    expect(liveCopyCalls, 0);

    // Custom dir still routes through _liveCopy even when a bundled lib exists.
    expect(
      Motolii.resolveLibraryPath(
        dir: '/custom/engine',
        defaultDir: defaultDir,
        bundled: bundled,
        ext: 'dylib',
        liveCopy: fakeLiveCopy,
      ),
      '/custom/engine/out/libmotolii.dylib.live',
    );
    expect(liveCopyCalls, 1);

    // Dev checkout (bundled == null) routes through _liveCopy for defaultDir.
    expect(
      Motolii.resolveLibraryPath(
        dir: null,
        defaultDir: '/repo/engine',
        bundled: null,
        ext: 'dylib',
        liveCopy: fakeLiveCopy,
      ),
      '/repo/engine/out/libmotolii.dylib.live',
    );
    expect(liveCopyCalls, 2);
  });
}
