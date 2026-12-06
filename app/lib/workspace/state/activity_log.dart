// Bounded observer log of recent workspace actions, decoupled from any specific consumer.

/// Callback invoked whenever a new non-duplicate activity entry is recorded.
typedef ActivityListener = void Function(String entry);

/// Ring buffer of recent workspace activity entries with optional observer fan-out.
class ActivityLog {
  ActivityLog({this.maxEntries = 8});

  final int maxEntries;
  final List<String> _entries = [];
  final List<ActivityListener> _listeners = [];

  /// Recent activity entries from oldest to newest.
  List<String> get entries => List.unmodifiable(_entries);

  /// Subscribes [listener] to receive newly recorded entries.
  void addListener(ActivityListener listener) {
    if (!_listeners.contains(listener)) _listeners.add(listener);
  }

  /// Unsubscribes a previously registered [listener].
  void removeListener(ActivityListener listener) {
    _listeners.remove(listener);
  }

  /// Appends [entry] if non-empty and different from the most recent entry,
  /// notifying registered listeners.
  void record(String entry) {
    final trimmed = entry.trim();
    if (trimmed.isEmpty) return;
    if (_entries.isNotEmpty && _entries.last == trimmed) return;
    _entries.add(trimmed);
    if (_entries.length > maxEntries) _entries.removeAt(0);
    for (final listener in List<ActivityListener>.of(_listeners)) {
      listener(trimmed);
    }
  }

  /// Clears stored entries (e.g. on project switch) while preserving active listeners.
  void clear() => _entries.clear();

  /// Releases stored entries and listeners when the owning controller disposes.
  void dispose() {
    _entries.clear();
    _listeners.clear();
  }
}
