// Hot-reload file watcher for JS Custom UI scripts (`shelves/panels/*.js` and `<effect>.ui.js`).
// Lives under `lib/storage/` so UI widgets never touch `dart:io` directly.
import 'dart:async';
import 'dart:io';

import 'package:motolii/storage/io/host_platform.dart'
    show hostIsWindows, slashed;

/// Watches a single script file on disk and invokes [onChanged] (debounced) when
/// it is saved or atomically replaced by an editor. Safe no-op when [path] does
/// not exist or directory watching is unavailable.
class ScriptFileWatcher {
  StreamSubscription<FileSystemEvent>? _sub;
  Timer? _debounce;
  String _watchedPath = '';
  void Function()? _onChanged;

  static String _baseName(String path) {
    final norm = slashed(path);
    final slash = norm.lastIndexOf('/');
    final base = slash >= 0 ? norm.substring(slash + 1) : norm;
    return hostIsWindows ? base.toLowerCase() : base;
  }

  void watch(String path, void Function() onChanged) {
    _onChanged = onChanged;
    if (path == _watchedPath && _sub != null) return;
    dispose();
    _onChanged = onChanged;
    if (path.isEmpty) return;
    final file = File(path);
    if (!file.existsSync()) return;
    final dir = file.parent;
    if (!dir.existsSync()) return;
    final baseName = _baseName(file.path);
    if (baseName.isEmpty) return;

    try {
      _sub = dir.watch().listen((event) {
        final hitPath = _baseName(event.path) == baseName;
        final hitDest =
            event is FileSystemMoveEvent &&
            event.destination != null &&
            _baseName(event.destination!) == baseName;
        if (!hitPath && !hitDest) return;
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 80), () {
          _onChanged?.call();
        });
      }, onError: (_) {});
      _watchedPath = path;
    } on FileSystemException {
      // Headless / sandboxed environments may disallow directory watches.
    }
  }

  void dispose() {
    _debounce?.cancel();
    _debounce = null;
    _sub?.cancel();
    _sub = null;
    _watchedPath = '';
    _onChanged = null;
  }
}
