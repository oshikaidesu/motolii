// Unified single-pointer surface for direct-manipulation canvases (Stage, Timeline tracks, Ruler).
// Eliminates Flutter GestureDetector Tap-vs-Pan arena races while still yielding to ContextMenu's
// PressOutside and letting TwoFingerGestures pass trackpad pan/pinch untouched.
import 'package:flutter/gestures.dart'
    show
        GestureDisposition,
        OneSequenceGestureRecognizer,
        PointerDeviceKind,
        kPrimaryButton,
        kSecondaryMouseButton;
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/gestures/two_finger_gestures.dart'
    show pressingDevices;

/// Wraps [child] with a single [SinglePointerRecognizer] so primary down/move/up/cancel
/// flow through one state machine without competing tap/pan recognizers.
class SinglePointerSurface extends StatelessWidget {
  const SinglePointerSurface({
    super.key,
    this.behavior = HitTestBehavior.opaque,
    this.supportedDevices = pressingDevices,
    this.onDown,
    this.onMove,
    this.onUp,
    this.onCancel,
    this.onSecondaryDown,
    required this.child,
  });

  final HitTestBehavior behavior;
  final Set<PointerDeviceKind> supportedDevices;
  final void Function(int pointer, Offset localPosition)? onDown;
  final void Function(int pointer, Offset localPosition)? onMove;
  final void Function(int pointer, Offset localPosition)? onUp;
  final void Function(int pointer)? onCancel;
  final void Function(Offset localPosition)? onSecondaryDown;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: behavior,
    gestures: {
      SinglePointerRecognizer:
          GestureRecognizerFactoryWithHandlers<SinglePointerRecognizer>(
            () => SinglePointerRecognizer(
              supportedDevices: supportedDevices,
              onDown: onDown,
              onMove: onMove,
              onUp: onUp,
              onCancel: onCancel,
              onSecondaryDown: onSecondaryDown,
            ),
            (r) {
              r.onDown = onDown;
              r.onMove = onMove;
              r.onUp = onUp;
              r.onCancel = onCancel;
              r.onSecondaryDown = onSecondaryDown;
            },
          ),
    },
    child: child,
  );
}

/// Single arena recognizer for canvas pointers: yields to [PressOutside] when dismissing
/// an open context menu, and otherwise wins immediately with zero tap-vs-pan race.
class SinglePointerRecognizer extends OneSequenceGestureRecognizer {
  SinglePointerRecognizer({
    this.onDown,
    this.onMove,
    this.onUp,
    this.onCancel,
    this.onSecondaryDown,
    super.supportedDevices,
  });

  void Function(int pointer, Offset localPosition)? onDown;
  void Function(int pointer, Offset localPosition)? onMove;
  void Function(int pointer, Offset localPosition)? onUp;
  void Function(int pointer)? onCancel;
  void Function(Offset localPosition)? onSecondaryDown;

  int? _pointer;
  Offset? _downPos;
  Offset? _pendingMovePos;
  bool _accepted = false;

  bool _isPrimary(PointerDownEvent e) =>
      (e.buttons & kPrimaryButton) != 0 ||
      (e.kind == PointerDeviceKind.touch && e.buttons == 0);

  @override
  String get debugDescription => 'single canvas pointer';

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      super.isPointerAllowed(event) &&
      (event.buttons == kSecondaryMouseButton || _isPrimary(event));

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (event.buttons == kSecondaryMouseButton) {
      onSecondaryDown?.call(event.localPosition);
      return;
    }
    if (_pointer != null) return;
    _pointer = event.pointer;
    _downPos = event.localPosition;
    _pendingMovePos = null;
    _accepted = false;
    startTrackingPointer(event.pointer, event.transform);
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer != _pointer || _accepted) return;
    _accepted = true;
    final downPos = _downPos;
    if (downPos != null) onDown?.call(pointer, downPos);
    final pending = _pendingMovePos;
    _pendingMovePos = null;
    if (pending != null) onMove?.call(pointer, pending);
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer != _pointer) return;
    final wasAccepted = _accepted;
    _reset(pointer);
    if (wasAccepted) onCancel?.call(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      if (_accepted) {
        onMove?.call(event.pointer, event.localPosition);
      } else {
        _pendingMovePos = event.localPosition;
        if (_downPos != null &&
            (event.localPosition - _downPos!).distance >= Gestures.dragSlop) {
          resolve(GestureDisposition.accepted);
        }
      }
    } else if (event is PointerUpEvent) {
      if (!_accepted) resolve(GestureDisposition.accepted);
      final accepted = _accepted;
      _reset(event.pointer);
      if (accepted) onUp?.call(event.pointer, event.localPosition);
    } else if (event is PointerCancelEvent) {
      final accepted = _accepted;
      _reset(event.pointer);
      if (accepted) onCancel?.call(event.pointer);
    }
  }

  void _reset(int pointer) {
    stopTrackingPointer(pointer);
    _pointer = null;
    _downPos = null;
    _pendingMovePos = null;
    _accepted = false;
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}
}
