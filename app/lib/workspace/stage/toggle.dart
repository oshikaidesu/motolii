// On/off chips and marks of the stage's header and options strip.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/skin_parts.dart';
import 'package:motolii/widgets/forms/forms.dart';

/// The marks a header toggle of the stage can carry.
enum StageIcon { snap, show, overview }

/// An on/off chip: raised with an accent mark when on, a quiet well when off.
class Toggle extends StatelessWidget {
  const Toggle({
    super.key,
    required this.label,
    required this.on,
    required this.onTap,
    required this.icon,
  });
  final String label;
  final bool on;
  final VoidCallback onTap;
  final StageIcon icon;
  @override
  Widget build(BuildContext context) => Forms.worn.flag(
    context,
    FlagSpec(
      label: label,
      on: on,
      onTap: onTap,
      mark: (ink) => StageIconMark(icon, ink),
    ),
  );
}

/// Renders a [StageIcon] mark in [color].
class StageIconMark extends StatelessWidget {
  const StageIconMark(this.icon, this.color, {super.key});
  final StageIcon icon;
  final Color color;
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(12),
    painter: _IconPainter(icon, color),
  );
}

class _IconPainter extends CustomPainter {
  const _IconPainter(this.icon, this.c);
  final StageIcon icon;
  final Color c;
  @override
  void paint(Canvas cv, Size s) {
    if (SkinParts.draw(cv, s, 'stage.${icon.name}', c)) return;
    final p = Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final r = (Offset.zero & s).deflate(1);
    switch (icon) {
      case StageIcon.snap: // A U-shaped magnet with two pole tips.
        final x0 = r.left + r.width * 0.2;
        final x1 = r.right - r.width * 0.2;
        final midY = r.top + r.height * 0.56;
        final rad = (x1 - x0) * 0.5;
        final magnet = Path()
          ..moveTo(x0, r.top + r.height * 0.1)
          ..lineTo(x0, midY)
          ..arcToPoint(
            Offset(x1, midY),
            radius: Radius.circular(rad),
            clockwise: false,
          )
          ..lineTo(x1, r.top + r.height * 0.1);
        cv.drawPath(magnet, p);
        final tipY = r.top + r.height * 0.3;
        cv.drawLine(Offset(x0 - 0.8, tipY), Offset(x0 + 0.8, tipY), p);
        cv.drawLine(Offset(x1 - 0.8, tipY), Offset(x1 + 0.8, tipY), p);
      case StageIcon.show: // The image halved: then and now.
        cv.drawRect(r, p);
        cv.drawRect(
          Rect.fromLTRB(r.left, r.top, r.center.dx, r.bottom),
          p..style = PaintingStyle.fill,
        );
      case StageIcon.overview: // A tilted 3D frame seen from outside.
        final path = Path()
          ..moveTo(r.left + 2.2, r.top + .8)
          ..lineTo(r.right - .4, r.top + 2.2)
          ..lineTo(r.right - 2.2, r.bottom - .8)
          ..lineTo(r.left + .4, r.bottom - 2.2)
          ..close();
        cv.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_IconPainter o) => o.icon != icon || o.c != c;
}
