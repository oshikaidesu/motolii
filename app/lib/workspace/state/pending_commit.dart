// Monotonic token tracker for an in-flight async engine commit.
// Prevents a late completion callback from an older drag from clearing or snapping back a newer drag.
class PendingCommit {
  bool _pending = false;
  int _token = 0;

  /// True while waiting for the engine's committed snapshot to arrive.
  bool get isPending => _pending;

  /// Invalidates any in-flight commit (call when starting a new drag or cancelling).
  void reset() {
    _pending = false;
    _token++;
  }

  /// Marks a commit as in-flight and returns its monotonic token.
  int start() {
    _pending = true;
    return ++_token;
  }

  /// Finishes the commit only if [token] is still the latest one.
  bool finish(int token) {
    if (token != _token) return false;
    _pending = false;
    return true;
  }
}
