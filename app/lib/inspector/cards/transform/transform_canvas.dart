// The Transform preview: toggles between Move/Scale box (with Z rotation knob) and 3D Rotation trackball + outer Z ring.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/cards/transform/rotation_dial.dart';
import 'package:motolii/inspector/cards/transform/row_marks.dart';
import 'package:motolii/inspector/cards/transform/transform_layout.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/gestures.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/primitives/number_field_state.dart'
    show dragRate;

/// The value id of the part hovered or held on the preview, or of the row hovered under it, so both light together.
final transformHot = ValueNotifier<String?>(null);

const _previewRotateFlag = 'transform.preview_rotate';
const _rotateId = '${InspectorKey.valuePrefix}rotate';
const _rotateXId = '${InspectorKey.valuePrefix}rotate_x';
const _rotateYId = '${InspectorKey.valuePrefix}rotate_y';

class TransformCanvas extends StatefulWidget {
  const TransformCanvas({
    super.key,
    required this.params,
    required this.linked,
    this.canMove = true,
    this.canRotate = true,
  });

  /// The card's parameters by value id; a dragged value goes only as far as a typed one may.
  final Map<String, Parameter> params;

  /// Whether a corner scales both sides by one factor.
  final bool linked;

  /// Whether the layer exposes position/scale box editing.
  final bool canMove;

  /// Whether the layer exposes rotation editing.
  final bool canRotate;

  @override
  State<TransformCanvas> createState() => _TransformCanvasState();
}

class _TransformCanvasState extends State<TransformCanvas> {
  final _focus = FocusNode(debugLabel: 'transform-preview');
  TransformLayout? _start;
  RotationDialLayout? _rotStart;
  InspectorValues? _doc;
  Map<String, double>? _before;
  (TransformZone, int)? _grab, _hover;
  RotationPart? _rotGrab, _rotHover;
  Offset _down = Offset.zero, _last = Offset.zero;
  DateTime? _lastTapAt;
  Offset _lastTapPos = Offset.zero;
  RotationPart? _lastTapPart;
  // True once the pointer has moved past _dragSlop from _down: every
  // onPointerMove before that is treated as a jitter of a click, not a drag.
  bool _moved = false;
  static const double _dragSlop = Gestures.dragSlop;
  TransformHome? _home;
  String? _homeOf;

  bool _isRotateMode(InspectorValues doc) {
    if (!widget.canMove) return true;
    if (!widget.canRotate) return false;
    return doc.flags[_previewRotateFlag] ?? false;
  }

  void _setMode(InspectorValues doc, bool rotate) {
    if (_isRotateMode(doc) == rotate) return;
    _finish(cancel: true);
    _hover = null;
    _rotHover = null;
    transformHot.value = null;
    doc.flag(_previewRotateFlag, rotate);
  }

  void _setHover((TransformZone, int)? zone) {
    if (zone?.$1 == _hover?.$1 && zone?.$2 == _hover?.$2) return;
    setState(() => _hover = zone);
    transformHot.value = (_grab ?? zone)?.$1.id;
  }

  void _setRotHover(RotationPart? part) {
    if (part == _rotHover) return;
    setState(() => _rotHover = part);
    transformHot.value = (_rotGrab ?? part) != null
        ? TransformZone.rotate.id
        : null;
  }

  void _finish({bool cancel = false}) {
    final doc = _doc;
    if ((_grab == null && _rotGrab == null) || doc == null) return;
    if (cancel && _before != null) doc.setMany(_before!);
    doc.endGesture();
    _grab = null;
    _rotGrab = null;
    _start = null;
    _rotStart = null;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (_grab != null || _rotGrab != null) _finish(cancel: true);
    _focus.dispose();
    super.dispose();
  }

  void _dragMove(Offset p) {
    final g = _start, grab = _grab, doc = _doc;
    if (g == null || grab == null || doc == null) return;
    if (!_moved && (p - _down).distance < _dragSlop) return;
    _moved = true;
    final next = g.drag(
      grab.$1,
      grab.$2,
      down: _down,
      last: _last,
      now: p,
      current: doc.numbers,
      rate: dragRate(),
      linked: widget.linked,
    );
    doc.setMany({
      for (final e in next.entries)
        e.key: widget.params[e.key]?.typed(e.value) ?? e.value,
    });
    _last = p;
  }

  void _dragRot(Offset p) {
    final g = _rotStart, grab = _rotGrab, doc = _doc;
    if (g == null || grab == null || doc == null) return;
    if (!_moved && (p - _down).distance < _dragSlop) return;
    _moved = true;
    final next = g.drag(
      grab,
      last: _last,
      now: p,
      current: doc.numbers,
      rate: dragRate(),
    );
    doc.setMany({
      for (final e in next.entries)
        e.key: widget.params[e.key]?.typed(e.value) ?? e.value,
    });
    _last = p;
  }

  void _handleRotUp(InspectorValues doc, RotationDialLayout g) {
    final part = _rotGrab;
    final wasClick = !_moved;
    _finish();
    if (!wasClick || part == null) return;
    final now = DateTime.now();
    final isDouble =
        _lastTapAt != null &&
        _lastTapPart == part &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 350) &&
        (_down - _lastTapPos).distance < 8.0;
    if (isDouble) {
      _lastTapAt = null;
      _lastTapPart = null;
      final reset = g.reset(part);
      if (reset.isNotEmpty) {
        doc.beginGesture();
        doc.setMany({
          for (final e in reset.entries)
            e.key: widget.params[e.key]?.typed(e.value) ?? e.value,
        });
        doc.endGesture();
      }
    } else {
      _lastTapAt = now;
      _lastTapPos = _down;
      _lastTapPart = part;
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    return ListenableBuilder(
      // Drawn again when one of its values is told anew: a hand on the stage, a moment of playback.
      listenable: Listenable.merge([
        for (final id in TransformLayout.watched) doc.watch(id),
        transformHot,
        doc,
      ]),
      builder: (context, _) => _drawing(doc),
    );
  }

  Widget _drawing(InspectorValues doc) {
    final rotateMode = _isRotateMode(doc);
    final showToggle = widget.canMove && widget.canRotate;
    return Padding(
      padding: EdgeInsets.only(top: Shape.s(4)),
      child: SizedBox(
        height: Shape.z(PreviewSize.height),
        child: LayoutBuilder(
          builder: (context, box) {
            final values = {
              for (final id in TransformLayout.watched) id: doc.get(id) ?? 0,
            };
            final canvasWidget = rotateMode
                ? _rotationDial(doc, box.biggest, values)
                : _movePreview(doc, box.biggest, values);
            return Stack(
              children: [
                Positioned.fill(child: canvasWidget),
                if (showToggle)
                  Positioned(
                    left: Shape.s(6),
                    top: Shape.s(6),
                    child: _ModeToggle(
                      rotateMode: rotateMode,
                      zDegrees: values[_rotateId] ?? 0,
                      onSelect: (r) => _setMode(doc, r),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _movePreview(
    InspectorValues doc,
    Size size,
    Map<String, double> values,
  ) {
    if (_homeOf != doc.name) {
      _home = null;
      _homeOf = doc.name;
    }
    TransformLayout at(TransformHome home) =>
        TransformLayout(size, values, home: home);
    var g = at(_home ??= TransformHome.of(values));
    // Gone out of the frame: back in the middle.
    if (_grab == null && g.away) g = at(_home = TransformHome.of(values));
    final own = _grab ?? _hover;
    final hot =
        own?.$1 ??
        TransformZone.values
            .where((z) => z.id == transformHot.value)
            .firstOrNull;
    return Semantics(
      label: 'Transform preview: drag the box to move, a handle to scale, the knob to rotate, the ring to move the anchor',
      child: Focus(
        focusNode: _focus,
        onKeyEvent: (_, e) {
          if (e is KeyDownEvent &&
              e.logicalKey == LogicalKeyboardKey.escape &&
              _grab != null) {
            _finish(cancel: true);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child:
            MouseRegion(
              cursor: own == null
                  ? SystemMouseCursors.basic
                  : (_grab != null
                        ? SystemMouseCursors.grabbing
                        : SystemMouseCursors.grab),
              onHover: (e) => _setHover(g.pick(e.localPosition)),
              onExit: (_) => _setHover(null),
              child: Listener(
                onPointerDown: (e) {
                  if (e.buttons != kPrimaryButton) return;
                  final grab = g.pick(e.localPosition);
                  if (grab == null) return;
                  _focus.requestFocus();
                  _before = Map.of(values);
                  _doc = doc..beginGesture();
                  _start = g;
                  _grab = grab;
                  _down = _last = e.localPosition;
                  _moved = false;
                  transformHot.value = grab.$1.id;
                },
                onPointerMove: (e) => _dragMove(e.localPosition),
                onPointerUp: (_) => _finish(),
                onPointerCancel: (_) => _finish(cancel: true),
                child: CustomPaint(
                  key: const ValueKey('transform-preview'),
                  size: size,
                  painter: _PreviewPaint(
                    g,
                    hot: hot,
                    hotIndex: own?.$2,
                    linked: widget.linked,
                  ),
                ),
              ),
            ).withHints(const [
              ActionHint.drag('move'),
              ActionHint.alt('fine'),
              ActionHint.shift('coarse'),
              ActionHint.esc('cancel'),
            ]),
      ),
    );
  }

  Widget _rotationDial(
    InspectorValues doc,
    Size size,
    Map<String, double> values,
  ) {
    final g = RotationDialLayout(
      size,
      values,
      hasX: widget.params.containsKey(_rotateXId),
      hasY: widget.params.containsKey(_rotateYId),
      hasZ: widget.params.containsKey(_rotateId),
    );
    final activePart = _rotGrab ?? _rotHover;
    final rowHot = transformHot.value == TransformZone.rotate.id;
    return Semantics(
      label: '3D rotation preview: drag the inner sphere for X and Y tilt, drag the outer ring for Z rotation, double-click to reset',
      child: Focus(
        focusNode: _focus,
        onKeyEvent: (_, e) {
          if (e is KeyDownEvent &&
              e.logicalKey == LogicalKeyboardKey.escape &&
              _rotGrab != null) {
            _finish(cancel: true);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child:
            MouseRegion(
              cursor: activePart == null
                  ? SystemMouseCursors.basic
                  : (_rotGrab != null
                        ? SystemMouseCursors.grabbing
                        : SystemMouseCursors.grab),
              onHover: (e) => _setRotHover(g.pick(e.localPosition)),
              onExit: (_) => _setRotHover(null),
              child: Listener(
                onPointerDown: (e) {
                  if (e.buttons != kPrimaryButton) return;
                  final grab = g.pick(e.localPosition);
                  if (grab == null) return;
                  _focus.requestFocus();
                  _before = Map.of(values);
                  _doc = doc..beginGesture();
                  _rotStart = g;
                  _rotGrab = grab;
                  _down = _last = e.localPosition;
                  _moved = false;
                  transformHot.value = TransformZone.rotate.id;
                },
                onPointerMove: (e) => _dragRot(e.localPosition),
                onPointerUp: (_) => _handleRotUp(doc, g),
                onPointerCancel: (_) => _finish(cancel: true),
                child: CustomPaint(
                  key: const ValueKey('transform-preview'),
                  size: size,
                  painter: RotationDialPainter(
                    g,
                    activePart: activePart,
                    rowHot: rowHot,
                  ),
                ),
              ),
            ).withHints(const [
              ActionHint.drag('rotate'),
              ActionHint.dblClick('reset'),
              ActionHint.alt('fine'),
              ActionHint.shift('coarse'),
              ActionHint.esc('cancel'),
            ]),
      ),
    );
  }
}

/// Compact 2-icon switch in the top-left corner of the Transform preview: Move/Scale vs 3D Rotation.
class _ModeToggle extends StatelessWidget {
  const _ModeToggle({
    required this.rotateMode,
    required this.zDegrees,
    required this.onSelect,
  });

  final bool rotateMode;
  final double zDegrees;
  final ValueChanged<bool> onSelect;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(Shape.s(1.5)),
    decoration: BoxDecoration(
      color: Grey.g13,
      borderRadius: Shape.round(WindowTokens.radius),
      border: Border.all(color: WindowTokens.line),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ModeButton(
          key: const ValueKey('transform-mode:move'),
          selected: !rotateMode,
          tip: 'Position & Scale',
          label: 'Position and Scale preview',
          activeColor: TransformZone.move.color,
          onTap: () => onSelect(false),
          draw: drawMove,
        ),
        SizedBox(width: Shape.s(1.5)),
        _ModeButton(
          key: const ValueKey('transform-mode:rotate'),
          selected: rotateMode,
          tip: '3D Rotation',
          label: '3D Rotation preview',
          activeColor: TransformZone.rotate.color,
          onTap: () => onSelect(true),
          draw: (c, s, ink) => drawRotation(c, s, ink, zDegrees),
          repaintKey: zDegrees,
        ),
      ],
    ),
  );
}

class _ModeButton extends StatelessWidget {
  const _ModeButton({
    super.key,
    required this.selected,
    required this.tip,
    required this.label,
    required this.activeColor,
    required this.onTap,
    required this.draw,
    this.repaintKey,
  });

  final bool selected;
  final String tip, label;
  final Color activeColor;
  final VoidCallback onTap;
  final void Function(Canvas, Size, Color) draw;
  final Object? repaintKey;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    toggled: selected,
    label: label,
    child: Pressable(
      tip: tip,
      onTap: onTap,
      builder: (_, hot) => Container(
        width: Shape.z(24),
        height: Shape.z(22),
        decoration: BoxDecoration(
          color: selected ? Grey.g26 : (hot ? Grey.g20 : null),
          borderRadius: Shape.round(WindowTokens.radius - 1),
        ),
        child: Center(
          child: Transform.scale(
            scale: 0.78,
            child: glyph(
              Shape.z(20),
              (c, s) => draw(
                c,
                s,
                selected ? activeColor : (hot ? Grey.g91 : Grey.g56),
              ),
              (selected, hot, repaintKey),
            ),
          ),
        ),
      ),
    ),
  );
}

class _PreviewPaint extends CustomPainter {
  const _PreviewPaint(
    this.g, {
    required this.hot,
    required this.hotIndex,
    required this.linked,
  });
  final TransformLayout g;
  final TransformZone? hot;
  final int? hotIndex;
  final bool linked;

  Paint line(Color color, [double width = 1]) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round;
  Paint fill(Color color) => Paint()..color = color;

  /// A part's colour; the others fade while one is hot, so the grabbed part stands alone.
  Color ink(TransformZone zone) => hot == null || hot == zone
      ? zone.color
      : zone.color.withValues(alpha: .3);

  void arrowHead(Canvas c, Offset tip, Offset from, Color color) {
    final back = (from - tip) / math.max(.001, (from - tip).distance);
    c.drawLine(tip, tip + turned(back, .6) * 4, line(color));
    c.drawLine(tip, tip + turned(back, -.6) * 4, line(color));
  }

  static const _outline = [
    Offset(-1, -1),
    Offset(.45, -1),
    Offset(1, -.45),
    Offset(1, 1),
    Offset(-1, 1),
  ];

  void object(Canvas c) {
    final front = Path()
      ..addPolygon([
        for (final p in _outline)
          g.world(Offset(p.dx * g.half.dx, p.dy * g.half.dy)),
      ], true);
    final body = ink(TransformZone.move);
    c.drawPath(
      front,
      Paint()
        ..shader = LinearGradient(
          colors: [body, Color.lerp(body, InspectorSkin.transformGlow, .55)!],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(front.getBounds()),
    );
    // The corner cut off where the layer's up and right are, in the window's accent, so a turn or a flip reads at once.
    c.drawPath(
      Path()..addPolygon([
        for (final p in const [Offset(.45, -1), Offset(1, -1), Offset(1, -.45)])
          g.world(Offset(p.dx * g.half.dx, p.dy * g.half.dy)),
      ], true),
      fill(Accent.fill),
    );
    if (hot != TransformZone.move) return;
    final reach = math.min(g.half.dx.abs(), g.half.dy.abs()) * .7;
    for (final d in const [
      Offset(1, 0),
      Offset(-1, 0),
      Offset(0, 1),
      Offset(0, -1),
    ]) {
      final from = g.center + d * (reach * .6), tip = g.center + d * reach;
      c.drawLine(from, tip, line(Grey.g100, 1.5));
      arrowHead(c, tip, from, Grey.g100);
    }
  }

  /// The Z rail: a large square at the near end, a small one at the far end, the knob between.
  void rail(Canvas c, Size size) {
    final x = g.railX,
        top = size.height / 2 - g.railHalf,
        bottom = size.height / 2 + g.railHalf;
    c.drawLine(Offset(x, top + 6), Offset(x, bottom - 4), line(Grey.g26, 2));
    c.drawLine(
      Offset(x - 3, size.height / 2),
      Offset(x + 3, size.height / 2),
      line(Grey.g38),
    );
    final end = line(Grey.g56);
    c.drawRect(
      Rect.fromCenter(center: Offset(x, top), width: 8, height: 8),
      end,
    );
    c.drawRect(
      Rect.fromCenter(center: Offset(x, bottom), width: 3, height: 3),
      end,
    );
    final lift = ink(TransformZone.lift);
    c.drawLine(Offset(x, size.height / 2), g.liftKnob, line(lift, 2));
    c.drawCircle(g.liftKnob, hot == TransformZone.lift ? 6 : 5, fill(lift));
  }

  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.clipRect(Offset.zero & size);
    c.drawRect(Offset.zero & size, fill(Grey.g07));
    final f = g.frame;
    c.drawRect(f, line(Grey.g38));
    c.drawLine(f.topCenter, f.bottomCenter, line(Grey.g15));
    c.drawLine(f.centerLeft, f.centerRight, line(Grey.g15));
    final guide = ink(TransformZone.move)
        .withValues(alpha: hot == TransformZone.move ? .8 : .28);
    c.drawLine(Offset(g.pivot.dx, f.top), g.pivot, line(guide));
    c.drawLine(Offset(f.left, g.pivot.dy), g.pivot, line(guide));
    rail(c, size);
    object(c);

    final scale = ink(TransformZone.scale),
        scaleHot = hot == TransformZone.scale;
    c.drawPath(
      Path()..addPolygon(g.corners, true),
      line(scale.withValues(alpha: scaleHot ? 1 : .45)),
    );
    if (linked && scaleHot) {
      c.drawLine(g.corners[0], g.corners[2], line(scale.withValues(alpha: .5)));
    }
    for (final (i, p) in g.handles.indexed) {
      final side =
          (i < 4 ? PreviewSize.handle : PreviewSize.handle - 2) +
          (scaleHot ? 2 : 0);
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: p, width: side, height: side),
          const Radius.circular(1.5),
        ),
        fill(scale),
      );
    }

    final rotate = ink(TransformZone.rotate);
    c.drawLine(g.stemBase, g.knob, line(rotate, 1.5));
    c.drawCircle(
      g.knob,
      PreviewSize.knob + (hot == TransformZone.rotate ? 1.5 : 0),
      fill(rotate),
    );
    const sweep = math.pi * 1.2;
    final start = g.angle - math.pi / 2 + .5, endA = start + sweep;
    c.drawArc(
      Rect.fromCircle(center: g.knob, radius: PreviewSize.turnArc),
      start,
      sweep,
      false,
      line(rotate, 1.5),
    );
    final tip =
        g.knob + Offset(math.cos(endA), math.sin(endA)) * PreviewSize.turnArc;
    arrowHead(
      c,
      tip,
      tip - Offset(-math.sin(endA), math.cos(endA)) * 4,
      rotate,
    );

    final pivot = ink(TransformZone.pivot),
        p = g.pivot,
        r = hot == TransformZone.pivot ? 6.0 : 4.5;
    c.drawCircle(p, r + 1.5, fill(Grey.g07));
    c.drawCircle(p, r, line(pivot, 2));
    c.drawCircle(p, 1.5, fill(pivot));
    if (hot == TransformZone.rotate) {
      c.drawCircle(
        p,
        (g.knob - p).distance,
        line(rotate.withValues(alpha: .35)),
      );
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_PreviewPaint old) =>
      !mapEquals(old.g.values, g.values) ||
      old.g.size != g.size ||
      old.hot != hot ||
      old.hotIndex != hotIndex ||
      old.linked != linked;
}
