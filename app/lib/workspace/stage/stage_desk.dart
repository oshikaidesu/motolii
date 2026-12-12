// The engine drawing the whole pane. When it does, the stage sits inside the pane's texture where the view puts it; the engine is told
// where, and which layer is selected and which hovered, after the frame (it cannot be asked during build). Nothing here draws.
import 'dart:async';

import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

class StageDesk {
  StageDesk({required this.alive, required this.rebuild});

  /// Whether the view is still on screen, and its setState.
  final bool Function() alive;
  final void Function(VoidCallback change) rebuild;

  // Tells the engine where the stage sits when that changes (or the window's pixel ratio does).
  final _link = StageDeskLink();

  /// The texture id of the whole pane as the engine draws it, once it has been made.
  int? id;
  int _epoch = 0;
  StageViewport? _toldDesk;
  double? _toldDpr;
  int? _sentWidth;
  int? _sentHeight;

  // Single-flight coalescing + resize throttle so sliding a pane divider never
  // piles up GPU desk reallocations, while same-size pan/zoom runs at full VSync.
  bool _inFlight = false;
  (StageViewport, double)? _pending;
  Timer? _resizeTimer;
  DateTime? _lastResizeSent;

  static const _resizeThrottle = Duration(milliseconds: 48);

  void follow(
    WorkspaceController ws,
    StageViewport v, {
    required double dpr,
    required bool textured,
  }) {
    if (_link.changedFor(ws)) {
      // A different project was opened: forget the old engine view and adopt the current one immediately.
      _epoch++;
      id = null;
      _toldDesk = null;
      _toldDpr = null;
      _sentWidth = null;
      _sentHeight = null;
      _toldPick = null;
      _toldOverlay = null;
      _inFlight = false;
      _pending = null;
      _resizeTimer?.cancel();
      _resizeTimer = null;
      _lastResizeSent = null;
      _link.adopt(ws);
    }
    if (!textured || (v == _toldDesk && dpr == _toldDpr)) {
      return; // Also sent again when the window's pixel ratio changes.
    }
    _toldDesk = v;
    _toldDpr = dpr;
    _link.adopt(ws);
    if (!_link.attached) return;

    final nextW = (v.area.width * dpr).round();
    final nextH = (v.area.height * dpr).round();
    final isResize =
        _sentWidth != null &&
        _sentHeight != null &&
        (nextW != _sentWidth || nextH != _sentHeight);

    _pending = (v, dpr);
    if (id == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _pump());
      return;
    }
    if (isResize) {
      final now = DateTime.now();
      final elapsed = _lastResizeSent == null
          ? _resizeThrottle
          : now.difference(_lastResizeSent!);
      if (elapsed < _resizeThrottle) {
        _resizeTimer ??= Timer(_resizeThrottle - elapsed, () {
          _resizeTimer = null;
          _pump();
        });
        return;
      }
    }
    _resizeTimer?.cancel();
    _resizeTimer = null;
    _pump();
  }

  void _pump() {
    if (_inFlight || !alive() || !_link.attached) return;
    final next = _pending;
    if (next == null) return;
    final (v, dpr) = next;
    final w = (v.area.width * dpr).round();
    final h = (v.area.height * dpr).round();
    final isResize =
        _sentWidth != null &&
        _sentHeight != null &&
        (w != _sentWidth || h != _sentHeight);
    if (isResize && _lastResizeSent != null) {
      final elapsed = DateTime.now().difference(_lastResizeSent!);
      if (elapsed < _resizeThrottle) {
        _resizeTimer ??= Timer(_resizeThrottle - elapsed, () {
          _resizeTimer = null;
          _pump();
        });
        return;
      }
    }

    _pending = null;
    _inFlight = true;
    if (isResize) _lastResizeSent = DateTime.now();
    _sentWidth = w;
    _sentHeight = h;

    final epoch = _epoch;
    final ticket = _link.draw(
      w,
      h,
      (v.origin.dx - v.area.left) * dpr,
      (v.origin.dy - v.area.top) * dpr,
      v.scale * dpr,
      dpr,
    );
    // Event-driven ticket completion instead of per-frame scheduleFrameCallback polling.
    unawaited(
      _link
          .answered(ticket)
          .then((ans) {
            if (epoch != _epoch) return;
            _inFlight = false;
            if (!alive()) return;
            if (ans.$1 != 0) {
              _toldPick = null;
              _toldOverlay = null;
              if (id == null) {
                unawaited(
                  _link
                      .texture()
                      .then(
                        (got) => alive() && epoch == _epoch && got >= 0
                            ? rebuild(() => id = got)
                            : null,
                      )
                      .catchError((Object _) {}),
                );
              }
            }
            if (_pending != null) _pump();
          })
          .catchError((Object _) {
            if (epoch == _epoch) _inFlight = false;
          }),
    );
  }

  // With the engine drawing the pane: tells it which layer is selected and which is hovered whenever they change.
  (int, int)? _toldPick;
  void pick(int? selected, int? hover) {
    if (id == null || !_link.attached) return;
    final now = (selected ?? 0, hover ?? 0);
    if (now == _toldPick) return;
    _toldPick = now;
    _link.pick(now.$1, now.$2);
  }

  String? _toldOverlay;
  void overlay(String spec) {
    if (id == null || !_link.attached) return;
    if (spec == _toldOverlay) return;
    _toldOverlay = spec;
    _link.overlay(spec);
  }

  /// Back to the engine's own stage view.
  void release() {
    _epoch++;
    _resizeTimer?.cancel();
    _resizeTimer = null;
    _inFlight = false;
    _pending = null;
    _lastResizeSent = null;
    _toldDesk = null;
    _toldDpr = null;
    _sentWidth = null;
    _sentHeight = null;
    _toldPick = null;
    _toldOverlay = null;
    id = null;
    _link.release();
  }
}
