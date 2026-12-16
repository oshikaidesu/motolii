// Shared reference-counted VSync preview clock and viewport visibility check
// for animated Dock shelf tiles (stops when hidden, paused, or in widget tests).
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Shared VSync-aligned clock that ticks only while at least one tile is active
/// and the application window is visible.
final class TileVSyncClock {
  TileVSyncClock({this.stepMicros});

  /// When non-null, notifies listeners only when `elapsed.inMicroseconds ~/ stepMicros` advances.
  final int? stepMicros;

  final elapsed = ValueNotifier<Duration>(Duration.zero);
  final step = ValueNotifier<int>(0);
  Ticker? _ticker;
  int _users = 0;
  int _lastStep = -1;

  static bool get _isTestBinding =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  static bool get _isHidden => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.hidden || AppLifecycleState.paused => true,
    _ => false,
  };

  void join([VoidCallback? listener]) {
    if (_users++ == 0 && !_isTestBinding) {
      _lastStep = -1;
      _ticker = Ticker(_onTick)..start();
    }
    if (listener != null) {
      (stepMicros != null ? step : elapsed).addListener(listener);
    }
  }

  void leave([VoidCallback? listener]) {
    if (listener != null) {
      (stepMicros != null ? step : elapsed).removeListener(listener);
    }
    if (--_users <= 0) {
      _users = 0;
      _ticker?.stop();
      _ticker?.dispose();
      _ticker = null;
      _lastStep = -1;
      elapsed.value = Duration.zero;
      step.value = 0;
    }
  }

  void _onTick(Duration now) {
    if (_isHidden) return;
    final micros = stepMicros;
    if (micros != null) {
      final next = now.inMicroseconds ~/ micros;
      if (next != _lastStep) {
        _lastStep = next;
        step.value = next;
      }
      return;
    }
    elapsed.value = now;
  }
}

/// Returns whether any part of [context]'s RenderBox overlaps its enclosing
/// scroll viewport and window bounds.
bool isTileInSight(
  BuildContext context, {
  RenderBox? scrollBox,
  Size? windowSize,
}) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return false;
  var rect = MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
  final view =
      scrollBox ??
      Scrollable.maybeOf(context)?.context.findRenderObject() as RenderBox?;
  if (view != null && view.attached && view.hasSize) {
    final viewRect = MatrixUtils.transformRect(
      view.getTransformTo(null),
      Offset.zero & view.size,
    );
    rect = rect.intersect(viewRect);
    if (rect.width <= 0 || rect.height <= 0) return false;
  }
  final screen = windowSize != null && !windowSize.isEmpty
      ? windowSize
      : context.getInheritedWidgetOfExactType<MediaQuery>()?.data.size;
  if (screen != null && !screen.isEmpty) {
    rect = rect.intersect(Offset.zero & screen);
    return rect.width > 0 && rect.height > 0;
  }
  return true;
}
