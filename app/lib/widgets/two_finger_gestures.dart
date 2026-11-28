// A trackpad's two-finger gestures as Flutter reports them. Since Flutter 3.3 a trackpad's two-finger move and pinch arrive as
// pan/zoom events, not as wheel scroll events (https://docs.flutter.dev/release/breaking-changes/trackpad-gestures).
// Their meaning follows Apple's guidelines: two fingers move the content and a pinch zooms about the fingers
// (https://developer.apple.com/design/human-interface-guidelines/pointing-devices).
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// The pointer kinds that press and drag: mouse (including a trackpad's click and drag), touch and stylus.
/// It excludes a trackpad's two-finger gesture, which a drag recognizer would otherwise treat as a drag (see GestureDetector.supportedDevices).
const pressingDevices = {
  PointerDeviceKind.mouse,
  PointerDeviceKind.touch,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown,
};

/// Reports a trackpad's two-finger gestures over [child].
class TwoFingerGestures extends StatefulWidget {
  const TwoFingerGestures({
    super.key,
    this.onPanStart,
    this.onPan,
    this.onPanEnd,
    this.onPinch,
    this.onPinchStep,
    this.onWheel,
    this.onWheelAt,
    required this.child,
  });

  /// Called with a mouse wheel's scroll delta. This is the other way to move the view.
  final void Function(Offset by)? onWheel;

  /// Called with a mouse wheel's scroll delta and pointer position in local coordinates.
  final void Function(Offset by, Offset at)? onWheelAt;

  /// Called when a two-finger trackpad gesture starts (e.g. to stop any active scroll inertia).
  final VoidCallback? onPanStart;

  /// Called on each move with the movement of the fingers in local points and their position.
  final void Function(Offset by, Offset at)? onPan;

  /// Called when a two-finger pan ends with its release velocity in pixels per second (skipped after a pinch).
  final void Function(Offset velocity)? onPanEnd;

  /// Called on each change of the spread between the fingers with the scale ratio since the previous update and the position of the fingers.
  final void Function(double by, Offset at)? onPinch;

  /// Called with +1 or -1 each time the spread has opened or closed by a quarter, for zooming in a few discrete steps.
  final void Function(int step)? onPinchStep;
  final Widget child;

  @override
  State<TwoFingerGestures> createState() => _TwoFingerGesturesState();
}

class _TwoFingerGesturesState extends State<TwoFingerGestures> {
  // Flutter's scale is relative to where the fingers touched down, so each change is converted to a ratio.
  // _spread accumulates that ratio until it triggers a pinch step.
  double _scale = 1, _spread = 1;
  bool _pinched = false;
  Offset _panTotal = Offset.zero;
  VelocityTracker _tracker = VelocityTracker.withKind(
    PointerDeviceKind.trackpad,
  );

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: (e) {
      if (e is PointerScrollEvent &&
          (widget.onWheel != null || widget.onWheelAt != null)) {
        GestureBinding.instance.pointerSignalResolver.register(e, (event) {
          final s = event as PointerScrollEvent;
          widget.onWheel?.call(s.scrollDelta);
          widget.onWheelAt?.call(s.scrollDelta, s.localPosition);
        });
      }
    },
    onPointerPanZoomStart: (_) {
      _scale = _spread = 1;
      _pinched = false;
      _panTotal = Offset.zero;
      _tracker = VelocityTracker.withKind(PointerDeviceKind.trackpad);
      widget.onPanStart?.call();
    },
    onPointerPanZoomUpdate: (e) {
      if (e.scale != _scale) {
        _pinched = true;
        widget.onPinch?.call(e.scale / _scale, e.localPosition);
        _spread *= e.scale / _scale;
        _scale = e.scale;
        if (widget.onPinchStep != null && (_spread > 1.25 || _spread < .8)) {
          widget.onPinchStep!(_spread > 1 ? 1 : -1);
          _spread = 1;
        }
      }
      if (e.localPanDelta != Offset.zero) {
        _panTotal += e.localPanDelta;
        _tracker.addPosition(e.timeStamp, _panTotal);
        widget.onPan?.call(e.localPanDelta, e.localPosition);
      }
    },
    onPointerPanZoomEnd: (_) {
      if (!_pinched && widget.onPanEnd != null) {
        widget.onPanEnd!(_tracker.getVelocity().pixelsPerSecond);
      }
    },
    child: widget.child,
  );
}
