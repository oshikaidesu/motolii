// A gradient as its fill word and as a bar with stops to edit.
import 'dart:math' as math;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/hex_color.dart' show colorOfHex, hexOfColor;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/single_pointer.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';

/// Parses a gradient's fill word, such as "ff3366@0.35 ...", into colors and their positions.
/// A color without @ is spaced evenly. Returns an empty list if the word is not a gradient.
List<(Color, double)> stopsIn(String word) {
  final parts = word.split(' ').where((w) => w.isNotEmpty).toList();
  if (parts.length < 2) return const [];
  final out = <(Color, double)>[];
  for (final (i, w) in parts.indexed) {
    final col = colorOfHex(w.split('@').first);
    if (col == null) return const [];
    out.add((
      col,
      w.contains('@')
          ? (double.tryParse(w.split('@').last) ?? 0).clamp(0.0, 1.0)
          : i / (parts.length - 1),
    ));
  }
  return out;
}

/// The inverse of [stopsIn]: writes the stops back as a fill word.
String wordOfStops(List<(Color, double)> stops) => [
  for (final (col, at) in [...stops]..sort((a, b) => a.$2.compareTo(b.$2)))
    '${hexOfColor(col, hash: false, upper: false, includeAlpha: true)}@${at.toStringAsFixed(3)}',
].join(' ');

/// The gradient editor: a bar with its stops beneath
/// - Pressing the bar adds a stop there, in the color the bar has at that point.
/// - Pressing a stop selects it, and the square above then edits its color.
/// - Dragging a stop along the bar moves it.
/// - Remove deletes the selected stop, but at least two stay.
class GradientStops extends StatefulWidget {
  /// The editor of [stops]; it tells [onChanged] and [onPick] what the user does.
  const GradientStops(
    this.colors,
    this.stops,
    this.onChanged,
    this.onPick, {
    super.key,
    this.onDrag,
    this.onCancel,
  });

  /// What the shelf keeps between builds: the stop the picker edits is the one marked.
  final ColorsController colors;

  /// The gradient's colors and where each sits along the bar, from 0 to 1.
  final List<(Color, double)> stops;

  /// Called with the new stops when one is added or moved.
  final ValueChanged<List<(Color, double)>> onChanged;

  /// Called with the index of the stop the user pressed, added or dragged.
  final ValueChanged<int> onPick;

  /// Called with true when a drag starts and false when it ends, so the caller can make it one undo step.
  final ValueChanged<bool>? onDrag;

  /// Called when a drag is cancelled (Escape or pointer cancel).
  final VoidCallback? onCancel;
  @override
  State<GradientStops> createState() => _GradientStopsState();
}

class _GradientStopsState extends State<GradientStops> {
  final _focus = FocusNode(debugLabel: 'gradient-stops');
  List<(Color, double)>?
  _held; // The stops as they are while one is being dragged.
  List<(Color, double)>?
  _before; // The stops before the drag started, for Escape cancel.
  double? _dragStartDx;

  void _cancelDrag() {
    final before = _before;
    if (_held == null) return;
    _held = null;
    _before = null;
    if (mounted) setState(() {});
    if (widget.onCancel != null) {
      widget.onCancel!();
    } else {
      if (before != null) widget.onChanged(before);
      widget.onDrag?.call(false);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  Color _at(List<(Color, double)> s, double x) {
    final sorted = [...s]..sort((a, b) => a.$2.compareTo(b.$2));
    if (x <= sorted.first.$2) return sorted.first.$1;
    for (var i = 1; i < sorted.length; i++) {
      if (x <= sorted[i].$2) {
        return Color.lerp(
          sorted[i - 1].$1,
          sorted[i].$1,
          (x - sorted[i - 1].$2) /
              math.max(1e-6, sorted[i].$2 - sorted[i - 1].$2),
        )!;
      }
    }
    return sorted.last.$1;
  }

  @override
  Widget build(BuildContext context) {
    final s = _held ?? widget.stops,
        sorted = [...s]..sort((a, b) => a.$2.compareTo(b.$2)),
        knob = Shape.z(12);
    return Focus(
      focusNode: _focus,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.escape && _held != null) {
          _cancelDrag();
          return KeyEventResult.handled;
        }
        if ((e.logicalKey == LogicalKeyboardKey.delete ||
                e.logicalKey == LogicalKeyboardKey.backspace) &&
            _held == null &&
            widget.stops.length > 2) {
          final idx = widget.colors.stop.clamp(0, widget.stops.length - 1);
          final next = [...widget.stops]..removeAt(idx);
          widget.onChanged(next);
          widget.onPick(idx.clamp(0, next.length - 1));
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth - knob;
          return SizedBox(
            height: Shape.z(18) + knob + Shape.s(4),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: knob / 2,
                  width: w,
                  top: 0,
                  height: Shape.z(18),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const ValueKey('colour-stops-bar'),
                      onTapUp: (d) {
                        final x = (d.localPosition.dx / w).clamp(0.0, 1.0);
                        widget.onChanged([...s, (_at(s, x), x)]);
                        widget.onPick(s.where((e) => e.$2 <= x).length); // The index among the stops, because the document keeps them in order.
                      },
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: Shape.round(3),
                          gradient: LinearGradient(
                            colors: [for (final e in sorted) e.$1],
                            stops: [for (final e in sorted) e.$2],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                for (final (i, (col, at)) in s.indexed)
                  Positioned(
                    left: at * w,
                    top: Shape.z(18) + Shape.s(3),
                    width: knob,
                    height: knob,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeLeftRight,
                      child: SinglePointerSurface(
                        key: ValueKey('colour-stop-$i'),
                        onDown: (_, local) {
                          _focus.requestFocus();
                          widget.onPick(i);
                          widget.onDrag?.call(true);
                          _dragStartDx = local.dx;
                          setState(() {
                            _before = [...s];
                            _held = [...s];
                          });
                        },
                        onMove: (_, local) {
                          final held = _held;
                          final startDx = _dragStartDx;
                          if (held == null || startDx == null || w <= 0) return;
                          // Because this stop's Positioned left tracks held[i].$2 * w,
                          // (local.dx - startDx) equals the incremental pointer delta since the last layout.
                          held[i] = (
                            held[i].$1,
                            (held[i].$2 + (local.dx - startDx) / w).clamp(
                              0.0,
                              1.0,
                            ),
                          );
                          setState(() {});
                          widget.onChanged([...held]);
                        },
                        onUp: (_, _) {
                          _dragStartDx = null;
                          final held = _held;
                          if (held == null) {
                            return; // Already cancelled by Escape.
                          }
                          final endAt = held[i].$2;
                          widget.onPick(held.where((e) => e.$2 < endAt).length);
                          setState(() {
                            _held = null;
                            _before = null;
                          });
                          widget.onDrag?.call(false);
                        },
                        onCancel: (_) {
                          _dragStartDx = null;
                          _cancelDrag();
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            color: col,
                            borderRadius: Shape.round(2),
                            border: i == widget.colors.stop
                                ? (widget.colors.stopPicked
                                      ? WindowTokens.chosen
                                      : Border.all(color: Grey.g95, width: 1.5))
                                : Border.all(color: Grey.g44, width: 1),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
