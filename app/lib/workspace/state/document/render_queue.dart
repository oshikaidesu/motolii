// Sequential background export queue for batch PV/MV renders (16:9 master, 9:16 social, WAV/M4A audio stems).
import 'package:flutter/foundation.dart';

enum RenderJobStatus { pending, running, done, failed, cancelled }

class RenderQueueItem {
  RenderQueueItem({
    required this.id,
    required this.outputPath,
    required this.height,
    required this.rate,
    required this.mbps,
    required this.blur,
    required this.alpha,
    this.status = RenderJobStatus.pending,
    this.error = '',
  });

  final String id;
  final String outputPath;
  final int height;
  final int rate;
  final int mbps;
  final int blur;
  final int alpha;
  RenderJobStatus status;
  String error;

  String get fileName => outputPath.replaceAll(r'\', '/').split('/').last;
}

/// Manages a sequential list of render jobs and notifies listeners on status transitions.
class RenderQueueController extends ChangeNotifier {
  final List<RenderQueueItem> _items = [];
  bool _running = false;
  bool _stopRequested = false;
  int _seq = 0;

  List<RenderQueueItem> get items => List.unmodifiable(_items);
  bool get running => _running;
  int get pendingCount =>
      _items.where((e) => e.status == RenderJobStatus.pending).length;

  RenderQueueItem enqueue({
    required String outputPath,
    required int height,
    required int rate,
    required int mbps,
    required int blur,
    required int alpha,
  }) {
    final item = RenderQueueItem(
      id: 'job_${++_seq}',
      outputPath: outputPath,
      height: height,
      rate: rate,
      mbps: mbps,
      blur: blur,
      alpha: alpha,
    );
    _items.add(item);
    notifyListeners();
    return item;
  }

  void remove(String id) {
    final before = _items.length;
    _items.removeWhere(
      (e) => e.id == id && e.status != RenderJobStatus.running,
    );
    if (_items.length != before) notifyListeners();
  }

  void retry(String id) {
    for (final item in _items) {
      if (item.id == id &&
          (item.status == RenderJobStatus.failed ||
              item.status == RenderJobStatus.cancelled)) {
        item.status = RenderJobStatus.pending;
        item.error = '';
        notifyListeners();
        return;
      }
    }
  }

  void clearFinished() {
    final before = _items.length;
    _items.removeWhere(
      (e) =>
          e.status == RenderJobStatus.done ||
          e.status == RenderJobStatus.failed ||
          e.status == RenderJobStatus.cancelled,
    );
    if (_items.length != before) notifyListeners();
  }

  void stopAfterCurrent() {
    if (_running) _stopRequested = true;
  }

  /// Runs all pending jobs sequentially using [runOne], returning the number of completed jobs.
  Future<int> runAll(
    Future<({bool ok, bool cancelled, String error})> Function(
      RenderQueueItem item,
    )
    runOne,
  ) async {
    if (_running) return 0;
    _running = true;
    _stopRequested = false;
    notifyListeners();
    var completed = 0;
    try {
      while (!_stopRequested) {
        final next = _items
            .where((e) => e.status == RenderJobStatus.pending)
            .firstOrNull;
        if (next == null) break;
        next.status = RenderJobStatus.running;
        next.error = '';
        notifyListeners();
        final res = await runOne(next);
        if (res.ok) {
          next.status = RenderJobStatus.done;
          completed++;
        } else if (res.cancelled) {
          next.status = RenderJobStatus.cancelled;
          _stopRequested = true;
        } else {
          next.status = RenderJobStatus.failed;
          next.error = res.error;
        }
        notifyListeners();
      }
    } finally {
      _running = false;
      _stopRequested = false;
      notifyListeners();
    }
    return completed;
  }
}
