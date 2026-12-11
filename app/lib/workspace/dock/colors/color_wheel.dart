// The Colors shelf's color wheel: a hue ring with a square inside it for saturation and value,
// like the Color Wheel palette in CLIP STUDIO PAINT.
// It stacks flutter_colorpicker's ring and square the way its HueRingPicker does (the square is 1/1.6 of the ring),
// without that picker's hex field, because the shelf has its own.
// It does not use flex_color_picker's ColorWheelPicker: that one compares the pointer's screen position
// with its own corner, so when the window is drawn scaled down (WindowZoom, 76%) clicks missed the wheel.
// The ring and square used here convert the position with globalToLocal, which works at any scale.
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:flutter_colorpicker/flutter_colorpicker.dart'
    show ColorPickerArea, ColorPickerHueRing, PaletteType;

import 'package:motolii/skin/tokens.dart';

/// A hue ring with a saturation and value square inside it. [onChanged] gets every new color.
class ColorWheel extends StatefulWidget {
  const ColorWheel({
    super.key,
    required this.color,
    required this.onChanged,
    this.onStart,
    this.onEnd,
    this.onCancel,
  });
  final HSVColor color;
  final ValueChanged<HSVColor> onChanged;

  /// Called when a pointer goes down on the wheel and when it is released or cancelled.
  /// It uses a Listener, which sees the pointer without taking it from the ring or square.
  final VoidCallback? onStart, onEnd, onCancel;

  static const _ring = 14.0;

  @override
  State<ColorWheel> createState() => _ColorWheelState();
}

class _ColorWheelState extends State<ColorWheel> {
  final _focus = FocusNode(debugLabel: 'color-wheel');
  HSVColor? _startColor;
  bool _cancelled = false;

  void _finish({required bool cancel}) {
    final start = _startColor;
    if (start == null) return;
    _startColor = null;
    if (cancel) {
      _cancelled = true;
      widget.onChanged(start);
      (widget.onCancel ?? widget.onEnd)?.call();
      return;
    }
    widget.onEnd?.call();
  }

  @override
  void dispose() {
    if (_startColor != null) _finish(cancel: false);
    _focus.dispose();
    super.dispose();
  }

  void _forward(HSVColor next) {
    if (_cancelled) return;
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _focus,
    skipTraversal: true,
    onKeyEvent: (_, e) {
      if (e is KeyDownEvent &&
          e.logicalKey == LogicalKeyboardKey.escape &&
          _startColor != null) {
        _finish(cancel: true);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: Listener(
      onPointerDown: (e) {
        if (e.buttons != kPrimaryButton) return;
        _focus.requestFocus();
        _cancelled = false;
        _startColor = widget.color;
        widget.onStart?.call();
      },
      onPointerUp: (_) => _finish(cancel: false),
      onPointerCancel: (_) => _finish(cancel: true),
      child: LayoutBuilder(
        builder: (context, box) {
          final s = box.biggest.shortestSide - ColorWheel._ring;
          return Stack(
            alignment: Alignment.center,
            children: [
              // The ring is stroked on the edge of its box, half of it outside, as HueRingPicker pads it.
              // That outer half takes no clicks, so an invisible ring of the full size takes them instead.
              // The hue is the angle from the center, so both rings give the same result.
              SizedBox.square(
                dimension: s,
                child: IgnorePointer(
                  child: ColorPickerHueRing(
                    widget.color,
                    _forward,
                    strokeWidth: ColorWheel._ring,
                  ),
                ),
              ),
              SizedBox.square(
                dimension: s + ColorWheel._ring,
                child: Opacity(
                  opacity: 0,
                  child: ColorPickerHueRing(
                    widget.color,
                    _forward,
                    strokeWidth: ColorWheel._ring,
                  ),
                ),
              ),
              SizedBox.square(
                dimension: s / 1.6,
                child: ClipRRect(
                  borderRadius: Shape.round(3),
                  child: ColorPickerArea(
                    widget.color,
                    _forward,
                    PaletteType.hsv,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
