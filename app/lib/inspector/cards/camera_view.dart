// The Camera card's picture: Z-target Track bar (with keyframe diamond, Missing
// guard, and Center offset reset), live interactive 3D gimbal editing rotate_y /
// rotate_x, and lens quick-presets (24/35/50/85/Ortho + F-Stop Off -> f/2.8).
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/link_line.dart'
    show LinkLine, LinkTo;
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart' show KeyframeState;
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/primitives/list_select.dart';

const _rotateXId = '${InspectorKey.valuePrefix}rotate_x';
const _rotateYId = '${InspectorKey.valuePrefix}rotate_y';
const _rotateId = '${InspectorKey.valuePrefix}rotate';
const _targetId = '${InspectorKey.valuePrefix}target';
const _xId = '${InspectorKey.valuePrefix}x';
const _yId = '${InspectorKey.valuePrefix}y';
const _zId = '${InspectorKey.valuePrefix}z';
const _focalId = '${InspectorKey.valuePrefix}focal_length';
const _projId = '${InspectorKey.valuePrefix}projection';
const _apertureId = '${InspectorKey.valuePrefix}aperture';

const _watched = {
  _rotateXId,
  _rotateYId,
  _rotateId,
  _targetId,
  _xId,
  _yId,
  _zId,
  _focalId,
  _projId,
  _apertureId,
};

/// The Camera card's body: Track bar, interactive 3D orientation gimbal, and
/// one-tap lens / DOF quick presets.
class CameraBody extends StatelessWidget {
  const CameraBody(this.card, {super.key});
  final CardDeclaration card;

  /// Suppresses the raw Target dropdown so target release always routes through
  /// `_TargetBar` (`cameraReleaseTarget`) without jumping.
  static const drawn = <String>{'target'};

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    return ListenableBuilder(
      listenable: Listenable.merge([
        for (final id in _watched) doc.watch(id),
        doc.watch(InspectorKey.keyed(_targetId)),
      ]),
      builder: (context, _) {
        final targetIdx = (doc.get(_targetId) ?? 0.0).round();
        final choices = doc.actions.layerChoices?.call() ?? const [];
        final missing = targetIdx < 0;
        final targetChoice = targetIdx > 0 && targetIdx <= choices.length
            ? choices[targetIdx - 1]
            : null;
        final hasOffset =
            (targetChoice != null || missing) &&
            ((doc.get(_xId) ?? 0.0).abs() > 0.5 ||
                (doc.get(_yId) ?? 0.0).abs() > 0.5 ||
                (doc.get(_zId) ?? 0.0).abs() > 0.5);
        final rx = doc.get(_rotateXId) ?? 0.0;
        final ry = doc.get(_rotateYId) ?? 0.0;
        final roll = doc.get(_rotateId) ?? 0.0;
        final focal = doc.get(_focalId) ?? 45.0;
        final ortho = (doc.get(_projId) ?? 0.0).round() == 1;
        final aperture = doc.get(_apertureId) ?? 0.0;
        final targetKey = doc.keys[_targetId] ?? KeyframeState.off;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TargetBar(
              targetId: targetChoice?.id,
              targetName: targetChoice?.name,
              choices: [(0, 'Free'), for (final c in choices) (c.id, c.name)],
              missing: missing,
              hasOffset: hasOffset,
              keyState: targetKey,
              picking: doc.actions.pickingTarget,
              onToggleKey: () {
                final next = targetKey == KeyframeState.at
                    ? KeyframeState.off
                    : KeyframeState.at;
                doc.setKey(_targetId, next);
              },
              onCenter: () => doc.setMany({_xId: 0.0, _yId: 0.0, _zId: 0.0}),
              onSelect: doc.actions.onSelectTarget,
              onPick: doc.actions.onPickTarget,
              onRelease: doc.actions.onReleaseTarget,
            ),
            _Gimbal(
              rotateX: rx,
              rotateY: ry,
              rotate: roll,
              onBegin: doc.beginGesture,
              onDrag: (nextX, nextY) =>
                  doc.setMany({_rotateXId: nextX, _rotateYId: nextY}),
              onEnd: doc.endGesture,
              onReset: () => doc.setMany({_rotateXId: 0.0, _rotateYId: 0.0}),
            ),
            _LensQuickBar(
              focal: focal,
              ortho: ortho,
              aperture: aperture,
              onFocal: (mm) => doc.setMany({_projId: 0.0, _focalId: mm}),
              onToggleOrtho: () => doc.set(_projId, ortho ? 0.0 : 1.0),
              onToggleDof: () => doc.set(_apertureId, aperture > 0 ? 0.0 : 2.8),
            ),
          ],
        );
      },
    );
  }
}

/// Top of the `Depth of Field` fold (`gi == 0`): routes directly to the Depth
/// top-down focus radar via the shared [LinkTo.depth] panel link.
class CameraFold extends StatelessWidget {
  const CameraFold(this.card, {super.key});
  final CardDeclaration card;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: Shape.s(4)),
    child: const LinkLine(
      to: LinkTo.depth,
      value: 'Focus radar',
      id: '${InspectorKey.valuePrefix}focus',
    ),
  );
}

class _TargetBar extends StatelessWidget {
  const _TargetBar({
    required this.targetId,
    required this.targetName,
    required this.choices,
    required this.missing,
    required this.hasOffset,
    required this.keyState,
    required this.picking,
    required this.onToggleKey,
    required this.onCenter,
    required this.onSelect,
    required this.onPick,
    required this.onRelease,
  });
  final int? targetId;
  final String? targetName;
  final List<(int, String)> choices;
  final bool missing;
  final bool hasOffset;
  final KeyframeState keyState;
  final bool picking;
  final VoidCallback onToggleKey;
  final VoidCallback onCenter;
  final void Function(int? targetId)? onSelect;
  final VoidCallback? onPick;
  final VoidCallback? onRelease;

  @override
  Widget build(BuildContext context) {
    final locked = targetId != null && targetName != null;
    final dotColor = missing
        ? WindowTokens.alert
        : locked
        ? layerLabelColor(targetId!)
        : (picking ? WindowTokens.toneCamera : Grey.g44);
    final keyed = keyState != KeyframeState.off;
    final atKey = keyState == KeyframeState.at;
    return Container(
      margin: EdgeInsets.only(bottom: Shape.s(6)),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(5),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.chipRadius),
        border: Border.all(
          color: missing
              ? WindowTokens.alert
              : (picking ? WindowTokens.toneCamera : WindowTokens.line),
        ),
      ),
      child: Row(
        children: [
          Pressable(
            key: const ValueKey('ws-camera-target-key'),
            tip: atKey ? 'Remove Track Keyframe' : 'Keyframe Track',
            onTap: onToggleKey,
            builder: (_, hot) => Padding(
              padding: EdgeInsets.only(right: Shape.s(6)),
              child: Transform.rotate(
                angle: math.pi / 4,
                child: Container(
                  width: Shape.z(6),
                  height: Shape.z(6),
                  decoration: BoxDecoration(
                    color: atKey
                        ? Accent.fill
                        : keyed
                        ? Accent.fill.withValues(alpha: 0.45)
                        : null,
                    border: Border.all(
                      color: atKey || keyed
                          ? Accent.fill
                          : (hot ? Grey.g91 : Grey.g44),
                      width: 1.1,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            width: Shape.z(6),
            height: Shape.z(6),
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: picking
                ? Text(
                    'Click a layer on Stage…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(Grey.g91).bold,
                  )
                : onSelect != null
                ? ListSelect<int>(
                    value: locked ? targetId! : 0,
                    options: choices,
                    onChanged: (id) => onSelect!(id == 0 ? null : id),
                    itemHeight: Shape.z(22),
                    minWidth: Shape.z(140),
                    builder: (_, st, _) => Row(
                      children: [
                        Text('Track', style: TextStyles.micro(Grey.g56)),
                        SizedBox(width: Shape.s(6)),
                        Expanded(
                          child: Text(
                            missing
                                ? 'Missing'
                                : (locked ? targetName! : 'Free'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: missing
                                ? TextStyles.micro(WindowTokens.alert).bold
                                : locked
                                ? TextStyles.micro(Grey.g91).bold
                                : TextStyles.micro(
                                    st.isHovered ? Grey.g91 : Grey.g63,
                                  ),
                          ),
                        ),
                        SizedBox(width: Shape.s(4)),
                        DisclosureTriangle(
                          open: true,
                          hot: st.isOpen || st.isHovered,
                        ),
                      ],
                    ),
                  )
                : Row(
                    children: [
                      Text('Track', style: TextStyles.micro(Grey.g56)),
                      SizedBox(width: Shape.s(6)),
                      Expanded(
                        child: Text(
                          missing ? 'Missing' : (locked ? targetName! : 'Free'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: missing
                              ? TextStyles.micro(WindowTokens.alert).bold
                              : locked
                              ? TextStyles.micro(Grey.g91).bold
                              : TextStyles.micro(Grey.g63),
                        ),
                      ),
                    ],
                  ),
          ),
          if (hasOffset) ...[
            SizedBox(width: Shape.s(4)),
            Chip(
              key: const ValueKey('ws-camera-center-target'),
              label: 'Center',
              look: ChipLook.tool,
              onTap: onCenter,
            ),
          ],
          if (onPick != null) ...[
            SizedBox(width: Shape.s(4)),
            Chip(
              key: const ValueKey('ws-camera-pick-target'),
              label: picking
                  ? 'Cancel'
                  : (locked || missing ? 'Change' : 'Pick'),
              look: picking ? ChipLook.action : ChipLook.tool,
              onTap: onPick,
            ),
          ],
          if ((locked || missing) && onRelease != null) ...[
            SizedBox(width: Shape.s(4)),
            Chip(
              key: const ValueKey('ws-camera-release-target'),
              label: '×',
              look: ChipLook.tool,
              onTap: onRelease,
            ),
          ],
        ],
      ),
    );
  }
}

class _LensQuickBar extends StatelessWidget {
  const _LensQuickBar({
    required this.focal,
    required this.ortho,
    required this.aperture,
    required this.onFocal,
    required this.onToggleOrtho,
    required this.onToggleDof,
  });
  final double focal;
  final bool ortho;
  final double aperture;
  final ValueChanged<double> onFocal;
  final VoidCallback onToggleOrtho;
  final VoidCallback onToggleDof;

  static const _presets = <double>[24, 35, 50, 85];

  @override
  Widget build(BuildContext context) {
    final dofOn = aperture > 0.0;
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(6)),
      child: Wrap(
        spacing: Shape.s(4),
        runSpacing: Shape.s(4),
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final mm in _presets)
            Chip(
              key: ValueKey('ws-camera-focal-${mm.round()}'),
              label: '${mm.round()}',
              look: !ortho && (focal - mm).abs() < 1.5
                  ? ChipLook.action
                  : ChipLook.tool,
              onTap: () => onFocal(mm),
            ),
          Chip(
            key: const ValueKey('ws-camera-ortho-toggle'),
            label: 'Ortho',
            look: ortho ? ChipLook.action : ChipLook.tool,
            onTap: onToggleOrtho,
          ),
          Chip(
            key: const ValueKey('ws-camera-dof-toggle'),
            label: dofOn ? 'DOF f/${aperture.toStringAsFixed(1)} ×' : 'DOF Off',
            look: dofOn ? ChipLook.action : ChipLook.tool,
            onTap: onToggleDof,
          ),
        ],
      ),
    );
  }
}

// ── interactive 3D orientation gimbal ───────────────────────────────────────

class _Gimbal extends StatefulWidget {
  const _Gimbal({
    required this.rotateX,
    required this.rotateY,
    required this.rotate,
    required this.onBegin,
    required this.onDrag,
    required this.onEnd,
    required this.onReset,
  });
  final double rotateX, rotateY, rotate;
  final VoidCallback onBegin;
  final void Function(double nextX, double nextY) onDrag;
  final VoidCallback onEnd;
  final VoidCallback onReset;

  @override
  State<_Gimbal> createState() => _GimbalState();
}

class _GimbalState extends State<_Gimbal> {
  static const double _viewYaw = 0.7;
  static const double _viewPitch = 0.5;
  bool _dragging = false;
  double _startX = 0.0, _startY = 0.0;
  double _accumDx = 0.0, _accumDy = 0.0;

  static double get height => Shape.z(96);

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SizedBox(
        height: height,
        child: LayoutBuilder(
          builder: (_, box) => GestureDetector(
            onDoubleTap: widget.onReset,
            child: Listener(
              onPointerDown: (e) {
                if (e.buttons != kPrimaryButton) return;
                _startX = widget.rotateX;
                _startY = widget.rotateY;
                _accumDx = 0.0;
                _accumDy = 0.0;
                widget.onBegin();
                setState(() => _dragging = true);
              },
              onPointerMove: (e) {
                if (!_dragging) return;
                _accumDx += e.delta.dx;
                _accumDy += e.delta.dy;
                final nextY = _startY - _accumDx * 0.45;
                final nextX = (_startX + _accumDy * 0.45).clamp(-89.0, 89.0);
                widget.onDrag(nextX, nextY);
              },
              onPointerUp: (_) {
                if (!_dragging) return;
                setState(() => _dragging = false);
                widget.onEnd();
              },
              onPointerCancel: (_) {
                if (!_dragging) return;
                setState(() => _dragging = false);
                widget.onEnd();
              },
              child: MouseRegion(
                cursor: _dragging
                    ? SystemMouseCursors.grabbing
                    : SystemMouseCursors.grab,
                child: CustomPaint(
                  size: Size(box.maxWidth, height),
                  painter: _GimbalPaint(
                    yaw: _viewYaw,
                    pitch: _viewPitch,
                    rotateX: widget.rotateX,
                    rotateY: widget.rotateY,
                    rotate: widget.rotate,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      Padding(
        padding: EdgeInsets.only(bottom: Shape.s(4)),
        child: Text(
          'Y ${widget.rotateY.round()}° · P ${widget.rotateX.round()}° · R ${widget.rotate.round()}°',
          style: TextStyles.micro(Grey.g56),
        ),
      ),
    ],
  );
}

// ── painter ─────────────────────────────────────────────────────────────────

class _GimbalPaint extends CustomPainter {
  const _GimbalPaint({
    required this.yaw,
    required this.pitch,
    required this.rotateX,
    required this.rotateY,
    required this.rotate,
  });

  final double yaw, pitch;
  final double rotateX, rotateY, rotate;

  Paint _line(Color col, [double w = 1.0]) => Paint()
    ..color = col
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round;

  Paint _fill(Color col) => Paint()..color = col;

  @override
  void paint(Canvas canvas, Size s) {
    final scale = math.min(s.height, s.width) * 0.33;
    final centre = s.center(Offset.zero);
    Offset p(double x, double y, double z) {
      final rx = x * math.cos(yaw) + z * math.sin(yaw);
      final rz = -x * math.sin(yaw) + z * math.cos(yaw);
      final ry = y * math.cos(pitch) - rz * math.sin(pitch);
      return centre + Offset(rx, ry) * scale;
    }

    const n = 48;
    final ring = <Offset>[
      for (int i = 0; i <= n; i++)
        p(math.cos(i / n * 2 * math.pi), 0, math.sin(i / n * 2 * math.pi)),
    ];
    final ringPath = Path()..addPolygon(ring, false);
    canvas.drawPath(ringPath, _line(Grey.g20));
    canvas.drawLine(p(-1, 0, 0), p(1, 0, 0), _line(Grey.g20));
    canvas.drawLine(p(0, 0, -1), p(0, 0, 1), _line(Grey.g20));
    canvas.drawLine(p(0, 0, 0), p(0, -1, 0), _line(Grey.g26));

    final panR = rotateY * math.pi / 180;
    final tiltR = -rotateX * math.pi / 180;
    final rollR = rotate * math.pi / 180;
    final fwd = _rot3(0, 0, -1, panR, tiltR, 0);
    final upV = _rot3(0, 1, 0, panR, tiltR, rollR);
    final rt = _cross(fwd, upV);

    final o = p(0, 0, 0);
    final u = p(upV.$1 * .26, upV.$2 * .26, upV.$3 * .26) - o;
    final r = p(rt.$1 * .34, rt.$2 * .34, rt.$3 * .34) - o;
    final body = Path()
      ..addPolygon([o - u + r, o + u + r, o + u - r, o - u - r], true);
    canvas.drawPath(body, _fill(Grey.g20));
    canvas.drawPath(body, _line(Grey.g76, 1.4));
    canvas.drawLine(o, o + u * 1.5, _line(Grey.g56, 1.2));

    final tip = p(fwd.$1 * 1.15, fwd.$2 * 1.15, fwd.$3 * 1.15);
    canvas.drawLine(o, tip, _line(Accent.fill, 2.0));
    final back = p(fwd.$1 * .92, fwd.$2 * .92, fwd.$3 * .92);
    final headR =
        (p(fwd.$1 + rt.$1 * .16, fwd.$2 + rt.$2 * .16, fwd.$3 + rt.$3 * .16) -
        p(fwd.$1, fwd.$2, fwd.$3));
    final headU =
        (p(
          fwd.$1 + upV.$1 * .16,
          fwd.$2 + upV.$2 * .16,
          fwd.$3 + upV.$3 * .16,
        ) -
        p(fwd.$1, fwd.$2, fwd.$3));
    final head = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(back.dx + headR.dx + headU.dx, back.dy + headR.dy + headU.dy)
      ..lineTo(back.dx - headR.dx - headU.dx, back.dy - headR.dy - headU.dy)
      ..close();
    canvas.drawPath(head, _fill(Accent.fill));

    final lens = p(fwd.$1 * .3, fwd.$2 * .3, fwd.$3 * .3);
    canvas.drawCircle(lens, 2.4, _fill(Grey.g13));
    canvas.drawCircle(lens, 2.4, _line(Grey.g76, 1.2));
  }

  (double, double, double) _rot3(
    double x,
    double y,
    double z,
    double panR,
    double tiltR,
    double rollR,
  ) {
    var rx = x * math.cos(panR) + z * math.sin(panR);
    var ry = y;
    var rz = -x * math.sin(panR) + z * math.cos(panR);
    final ty = ry * math.cos(tiltR) - rz * math.sin(tiltR);
    final tz = ry * math.sin(tiltR) + rz * math.cos(tiltR);
    ry = ty;
    rz = tz;
    final lx = rx * math.cos(rollR) - ry * math.sin(rollR);
    final ly = rx * math.sin(rollR) + ry * math.cos(rollR);
    return (lx, ly, rz);
  }

  (double, double, double) _cross(
    (double, double, double) a,
    (double, double, double) b,
  ) => (
    a.$2 * b.$3 - a.$3 * b.$2,
    a.$3 * b.$1 - a.$1 * b.$3,
    a.$1 * b.$2 - a.$2 * b.$1,
  );

  @override
  bool shouldRepaint(_GimbalPaint o) =>
      o.yaw != yaw ||
      o.pitch != pitch ||
      o.rotateX != rotateX ||
      o.rotateY != rotateY ||
      o.rotate != rotate;
}
