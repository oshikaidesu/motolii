// Stage viewport pan/zoom physics, smooth wheel zoom ticker, and Space/middle-mouse pan state.
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show Ticker, TickerProvider;
import 'package:flutter/services.dart'
    show HardwareKeyboard, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/workspace/stage/camera_gestures.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_pointer.dart';
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';

/// Owns stage pan/zoom state, smooth wheel-zoom animation, and Space / middle-mouse panning.
class StageViewportNav extends ChangeNotifier {
  StageViewportNav({
    required TickerProvider vsync,
    required this.shown,
    required this.compositionSize,
    required this.zoomStep,
    required this.rulerHeight,
    required this.contentBounds,
  }) {
    _zoomTicker = vsync.createTicker(_onZoomTick);
  }

  final StageViewport? Function() shown;
  final Size Function() compositionSize;
  final int Function() zoomStep;
  final double Function() rulerHeight;
  final Rect Function() contentBounds;

  Offset _pan = Offset.zero;
  double? _customScale;
  double? _targetScale;
  Offset? _zoomAnchor;
  late final Ticker _zoomTicker;
  Duration _lastTick = Duration.zero;
  bool _midPanning = false;
  bool _spaceHeld = false;
  bool _spacePanning = false;
  bool _spaceDragged = false;

  Offset get pan => _pan;
  double? get customScale => _customScale;
  bool get hasCustomZoom => _customScale != null;
  bool get midPanning => _midPanning;
  bool get spaceHeld => _spaceHeld;
  bool get spacePanning => _spacePanning;
  bool get spaceDragged => _spaceDragged;

  StageViewport viewFor(Size size) => StageViewport.of(
    size,
    composition: compositionSize(),
    zoom: zoomStep(),
    customScale: _customScale,
    pan: _pan,
    ruler: rulerHeight(),
    margin: StageTokens.fitMargin,
  );

  void stopZoomAnim() {
    if (_zoomTicker.isActive) _zoomTicker.stop();
    _targetScale = null;
    _lastTick = Duration.zero;
  }

  /// Resets custom scale and pan (called on zoom-step or reset-sequence change during widget update).
  void resetZoom() {
    stopZoomAnim();
    _customScale = null;
    _pan = Offset.zero;
  }

  /// Fits the composition and all placed off-stage layers into view.
  void fitAll({bool notify = true}) {
    final v = shown();
    if (v == null) return;
    stopZoomAnim();
    final fitted = v.fitRect(contentBounds(), margin: StageTokens.fitMargin);
    _customScale = fitted.scale;
    _pan = fitted.pan;
    if (notify) notifyListeners();
  }

  void applyZoom(StageViewport v, double nextScale, Offset anchor) {
    final clamped = nextScale.clamp(stageMinScale, stageMaxScale);
    final nextPan = v.zoomPan(anchor, clamped);
    final nextV = StageViewport.of(
      Size(v.area.right, v.area.bottom),
      composition: compositionSize(),
      zoom: zoomStep(),
      customScale: clamped,
      pan: nextPan,
      ruler: rulerHeight(),
      margin: StageTokens.fitMargin,
    );
    _customScale = clamped;
    _pan = nextV.clampPan(nextPan, contentBounds: contentBounds());
    notifyListeners();
  }

  void smoothZoomWheel(StageViewport v, Offset delta, Offset at) {
    final cur = _targetScale ?? _customScale ?? v.scale;
    _targetScale = (cur * math.exp(-delta.dy * Gestures.zoomWheelRate)).clamp(
      stageMinScale,
      stageMaxScale,
    );
    _zoomAnchor = at;
    _customScale ??= v.scale;
    if (!_zoomTicker.isActive) {
      _lastTick = Duration.zero;
      _zoomTicker.start();
    }
  }

  void _onZoomTick(Duration elapsed) {
    final v = shown(), target = _targetScale, anchor = _zoomAnchor;
    if (v == null || target == null || anchor == null) {
      return stopZoomAnim();
    }
    final dt = _lastTick == Duration.zero
        ? .016
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(.001, .05);
    _lastTick = elapsed;
    final cur = _customScale ?? v.scale;
    final alpha = 1 - math.exp(-dt * 24.0);
    final next = math.exp(
      math.log(cur) + (math.log(target) - math.log(cur)) * alpha,
    );
    final done = (next - target).abs() / target < .0015;
    applyZoom(v, done ? target : next, anchor);
    if (done) stopZoomAnim();
  }

  void pinchZoom(
    StageViewport v,
    double ratio,
    Offset at, {
    required String? toolMake,
    required CameraGestures camera,
  }) {
    if (toolMake == 'camera') {
      camera.dollyPinch(ratio);
      return;
    }
    stopZoomAnim();
    applyZoom(v, v.scale * ratio, at);
  }

  /// Pans by [by] (two-finger trackpad or middle-mouse drag). Smoothly detaches from Fit if panned.
  void panBy(Offset by, StageViewport v) {
    stopZoomAnim();
    _customScale ??= v.scale;
    _pan = v.clampPan(_pan + by, contentBounds: contentBounds());
    notifyListeners();
  }

  /// Centers the viewport on composition coordinate [compPoint] (used by StageNavigator click/drag).
  void panTo(Offset compPoint, StageViewport v) {
    final targetScreen = v.toScreen(compPoint);
    panBy(v.area.center - targetScreen, v);
  }

  void handleWheelAt(
    StageViewport v,
    Offset delta,
    Offset at, {
    required StageDrag drag,
    required CameraGestures camera,
    required StagePointer pointer,
    required String? toolMake,
  }) {
    if (drag.held?.by == 'point') {
      drag.adjustPointFalloff(v, delta.dy, pointer.last ?? at);
    } else if (toolMake == 'camera') {
      camera.dolly(delta.dy);
    } else {
      smoothZoomWheel(v, delta, at);
    }
  }

  void handleTwoFingerPan(
    StageViewport v,
    Offset by,
    Offset at, {
    required CameraGestures camera,
    required String? toolMake,
  }) {
    final k = HardwareKeyboard.instance;
    if (k.isAltPressed || k.isMetaPressed || k.isControlPressed) {
      if (toolMake == 'camera') {
        camera.dolly(-by.dy);
      } else {
        smoothZoomWheel(v, Offset(0, -by.dy), at);
      }
    } else {
      panBy(by, v);
    }
  }

  void onPointerDown(PointerDownEvent e, {required bool hasActivePointer}) {
    if (e.buttons == kMiddleMouseButton) {
      _midPanning = true;
    } else if (_spaceHeld &&
        e.buttons == kPrimaryMouseButton &&
        !hasActivePointer) {
      _spacePanning = true;
      _spaceDragged = true;
      notifyListeners();
    }
  }

  void onPointerMove(PointerMoveEvent e, StageViewport v) {
    if ((_midPanning && (e.buttons & kMiddleMouseButton) != 0) ||
        (_spacePanning && (e.buttons & kPrimaryMouseButton) != 0)) {
      panBy(e.delta, v);
    }
  }

  void onPointerUpOrCancel() {
    _midPanning = false;
    if (_spacePanning) {
      _spacePanning = false;
      notifyListeners();
    }
  }

  bool tryStartSpaceHold({required bool busy, required bool hasHover}) {
    if (busy) return true;
    if (hasHover) {
      _spaceHeld = true;
      _spaceDragged = false;
      notifyListeners();
      return true;
    }
    return false;
  }

  void setSpaceState({bool? held, bool? panning, bool? dragged}) {
    if (held != null) _spaceHeld = held;
    if (panning != null) _spacePanning = panning;
    if (dragged != null) _spaceDragged = dragged;
    notifyListeners();
  }

  void clearSpaceState({bool includeMidPan = false, bool notify = true}) {
    final dirty =
        _spaceHeld ||
        _spacePanning ||
        _spaceDragged ||
        (includeMidPan && _midPanning);
    _spaceHeld = false;
    _spacePanning = false;
    _spaceDragged = false;
    if (includeMidPan) _midPanning = false;
    if (notify && dirty) notifyListeners();
  }

  /// Clears held Space state on pointer exit when not actively panning; returns true if mutated.
  bool consumeExitSpaceClear() {
    if (!_spaceHeld || _spacePanning) return false;
    _spaceHeld = false;
    _spaceDragged = false;
    return true;
  }

  /// Clears stale Space-held state if the OS lost key-up before the next primary pointer down.
  void syncSpaceKeyDown() {
    if (_spaceHeld &&
        !HardwareKeyboard.instance.logicalKeysPressed.contains(
          LogicalKeyboardKey.space,
        )) {
      clearSpaceState();
    }
  }

  @override
  void dispose() {
    _zoomTicker.dispose();
    super.dispose();
  }
}
