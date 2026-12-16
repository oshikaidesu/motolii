// The Room card's inside: a 360° HDRI compass paired inline with compact Turn
// and Bright fields, replacing duplicate number tiles below.
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;

const _rotId = '${InspectorKey.valuePrefix}environment_rotate';
const _brightId = '${InspectorKey.valuePrefix}environment';

const _fallbackRotate = Parameter(
  id: 'environment_rotate',
  label: 'Turn',
  look: ParameterLook.angle,
  min: -180,
  max: 180,
  def: 0,
  unit: '°',
);

const _fallbackBright = Parameter(
  id: 'environment',
  label: 'Bright',
  look: ParameterLook.bar,
  min: 0,
  max: 10,
  def: 1,
  dec: 1,
  unit: '×',
);

/// Wraps [deg] into the Room card's `[-180, 180]` range.
double wrapEnvironmentDegrees(double deg) {
  var v = (deg + 180) % 360;
  if (v < 0) v += 360;
  v -= 180;
  return v == -180 && deg > 0 ? 180 : v;
}

/// The Room card's integrated control: 360° HDRI compass beside compact Turn
/// and Bright numeric fields (scrub, type, keyframes, and Macros all stay intact).
class RoomBody extends StatelessWidget {
  const RoomBody(this.card, {super.key});
  final CardDeclaration card;

  /// Replaces the standalone Turn and Bright blocks below to avoid duplicate readouts.
  static const drawn = <String>{'environment_rotate', 'environment'};

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final byId = {for (final p in card.params) p.id: p};
    final rotParam = byId['environment_rotate'] ?? _fallbackRotate;
    final brightParam = byId['environment'] ?? _fallbackBright;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        ListenableBuilder(
          listenable: Listenable.merge([
            doc.watch(_rotId),
            doc.watch(_brightId),
          ]),
          builder: (context, _) => _EnvironmentCompass(
            rotateDeg: doc.get(_rotId) ?? 0,
            brightness: doc.get(_brightId) ?? 1,
          ),
        ),
        SizedBox(width: Shape.s(10)),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _RoomFieldRow(label: rotParam.label, id: _rotId, param: rotParam),
              SizedBox(height: Shape.s(6)),
              _RoomFieldRow(
                label: brightParam.label,
                id: _brightId,
                param: brightParam,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RoomFieldRow extends StatelessWidget {
  const _RoomFieldRow({
    required this.label,
    required this.id,
    required this.param,
  });

  final String label;
  final String id;
  final Parameter param;

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final unit = param.unit;
    return Row(
      children: [
        SizedBox(
          width: Shape.z(48),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(Grey.g63),
                ),
              ),
              if (unit.isNotEmpty)
                Text(unit, style: TextStyles.micro(Grey.g44)),
            ],
          ),
        ),
        SizedBox(width: Shape.s(6)),
        Expanded(
          child: RowInfo(
            keys: doc.keys[id] ?? KeyframeState.off,
            child: InspectorNumberField(
              param,
              key: ValueKey('room:$id'),
              id: id,
              caption: '',
              compact: true,
            ),
          ),
        ),
      ],
    );
  }
}

class _EnvironmentCompass extends StatefulWidget {
  const _EnvironmentCompass({
    required this.rotateDeg,
    required this.brightness,
  });
  final double rotateDeg;
  final double brightness;

  @override
  State<_EnvironmentCompass> createState() => _EnvironmentCompassState();
}

class _EnvironmentCompassState extends State<_EnvironmentCompass> {
  double? _lastRad;
  double? _startDeg;
  double _accumDeg = 0;
  InspectorValues? _dragDoc;
  final _focus = FocusNode(debugLabel: 'room-compass');
  bool _hot = false;

  static double get _size => Shape.z(68);

  double _pointerAngle(Offset local, Size size) {
    final c = size.center(Offset.zero);
    return math.atan2(local.dy - c.dy, local.dx - c.dx);
  }

  void _finish({required bool cancel}) {
    if (_lastRad == null) return;
    final doc = _dragDoc;
    final start = _startDeg;
    _lastRad = null;
    _startDeg = null;
    _dragDoc = null;
    if (cancel && doc != null && start != null) {
      doc.set(_rotId, start);
    }
    if (doc != null && !doc.isDisposed) doc.endGesture();
    if (mounted) setState(() {});
  }

  void _reset() {
    final doc = InspectorScope.read(context).doc;
    doc.beginGesture();
    doc.set(_rotId, 0);
    doc.endGesture();
  }

  @override
  void dispose() {
    if (_lastRad != null) _finish(cancel: true);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dragging = _lastRad != null;
    final side = _size;
    final size = Size.square(side);
    return Focus(
      focusNode: _focus,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent &&
            e.logicalKey == LogicalKeyboardKey.escape &&
            _lastRad != null) {
          _finish(cancel: true);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child:
          SizedBox(
            key: const ValueKey('room:hdri-compass'),
            width: side,
            height: side,
            child: GestureDetector(
              onDoubleTap: _reset,
              child: Listener(
                onPointerDown: (e) {
                  if (e.buttons != kPrimaryButton) return;
                  _focus.requestFocus();
                  final doc = InspectorScope.read(context).doc;
                  _lastRad = _pointerAngle(e.localPosition, size);
                  _startDeg = doc.get(_rotId) ?? 0;
                  _accumDeg = _startDeg!;
                  _dragDoc = doc;
                  doc.beginGesture();
                  setState(() {});
                },
                onPointerMove: (e) {
                  final last = _lastRad;
                  final doc = _dragDoc;
                  if (last == null || doc == null) return;
                  final cur = _pointerAngle(e.localPosition, size);
                  var delta = cur - last;
                  if (delta > math.pi) delta -= 2 * math.pi;
                  if (delta < -math.pi) delta += 2 * math.pi;
                  _lastRad = cur;
                  // Preserve cumulative degrees so multi-turn HDRI animations (e.g. 0° -> 720°) stay intact.
                  _accumDeg += delta * 180 / math.pi;
                  final snapped = HardwareKeyboard.instance.isShiftPressed
                      ? (_accumDeg / 15).round() * 15.0
                      : _accumDeg.roundToDouble();
                  doc.set(_rotId, snapped);
                },
                onPointerUp: (_) => _finish(cancel: false),
                onPointerCancel: (_) => _finish(cancel: true),
                child: MouseRegion(
                  cursor: dragging
                      ? SystemMouseCursors.grabbing
                      : SystemMouseCursors.grab,
                  onEnter: (_) => setState(() => _hot = true),
                  onExit: (_) => setState(() => _hot = false),
                  child: CustomPaint(
                    size: size,
                    painter: _CompassPainter(
                      rotateDeg: widget.rotateDeg,
                      brightness: widget.brightness,
                      active: _hot || dragging,
                    ),
                  ),
                ),
              ),
            ),
          ).withHints(const [
            ActionHint.drag('rotate'),
            ActionHint.shift('snap'),
            ActionHint.dblClick('reset'),
            ActionHint.esc('cancel'),
          ]),
    );
  }
}

class _CompassPainter extends CustomPainter {
  const _CompassPainter({
    required this.rotateDeg,
    required this.brightness,
    required this.active,
  });

  final double rotateDeg;
  final double brightness;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final ringR = math.min(size.width, size.height) * 0.42;
    final sphereR = ringR * 0.44;
    // 0° points straight up (12 o'clock) so clockwise turns match positive degrees.
    final theta = (rotateDeg - 90) * math.pi / 180;
    final lightPos = Offset(
      center.dx + math.cos(theta) * ringR,
      center.dy + math.sin(theta) * ringR,
    );

    final ringPaint = Paint()
      ..color = active ? Grey.g26 : Grey.g20
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawCircle(center, ringR, ringPaint);

    // 24 ticks (every 15°), with cardinal ticks slightly longer.
    for (var i = 0; i < 24; i++) {
      final a = i * math.pi / 12;
      final cardinal = i % 6 == 0;
      final inner = ringR - (cardinal ? 4.5 : 2.2);
      final tickPaint = Paint()
        ..color = cardinal ? Grey.g44 : Grey.g20
        ..strokeWidth = cardinal ? 1.2 : 1.0
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(
        Offset(
          center.dx + math.cos(a) * inner,
          center.dy + math.sin(a) * inner,
        ),
        Offset(
          center.dx + math.cos(a) * ringR,
          center.dy + math.sin(a) * ringR,
        ),
        tickPaint,
      );
    }

    // Center sphere representing the 3D subject with a specular highlight facing the HDRI peak.
    canvas.drawCircle(center, sphereR, Paint()..color = Grey.g15);
    canvas.drawCircle(
      center,
      sphereR,
      Paint()
        ..color = Grey.g26
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    final glow = (brightness / 2.5).clamp(0.25, 1.0);
    final specArc = Paint()
      ..color = Color.lerp(Grey.g44, Grey.g95, glow)!
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: sphereR - 2.0),
      theta - 0.55,
      1.10,
      false,
      specArc,
    );

    // Subtle ray from HDRI handle toward the sphere.
    final rayEnd = Offset(
      center.dx + math.cos(theta) * (sphereR + 3),
      center.dy + math.sin(theta) * (sphereR + 3),
    );
    canvas.drawLine(
      lightPos,
      rayEnd,
      Paint()
        ..color = active ? Accent.fill : Grey.g44
        ..strokeWidth = active ? 1.5 : 1.1
        ..strokeCap = StrokeCap.round,
    );

    // HDRI peak handle on the ring.
    canvas.drawCircle(lightPos, 3.8, Paint()..color = Accent.fill);
    canvas.drawCircle(lightPos, 1.4, Paint()..color = Accent.on);
  }

  @override
  bool shouldRepaint(_CompassPainter old) =>
      old.rotateDeg != rotateDeg ||
      old.brightness != brightness ||
      old.active != active;
}
