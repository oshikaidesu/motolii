import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/pending_commit.dart';

void main() {
  group('PendingCommit', () {
    test('ignores stale tokens after reset or newer commit', () {
      final commit = PendingCommit();
      expect(commit.isPending, isFalse);

      final t1 = commit.start();
      expect(commit.isPending, isTrue);

      // Starting a newer drag/commit invalidates t1.
      final t2 = commit.start();
      expect(commit.finish(t1), isFalse);
      expect(commit.isPending, isTrue);

      // Latest token completes cleanly.
      expect(commit.finish(t2), isTrue);
      expect(commit.isPending, isFalse);
    });

    test('reset cancels pending state and invalidates in-flight token', () {
      final commit = PendingCommit();
      final t = commit.start();
      commit.reset();
      expect(commit.isPending, isFalse);
      expect(commit.finish(t), isFalse);
    });
  });
}
