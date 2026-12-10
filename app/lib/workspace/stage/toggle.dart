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
      case StageIcon.snap: // A camera body and its lens.
        cv.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(r.left, r.top + r.height * .25, r.right, r.bottom),
            const Radius.circular(1.5),
          ),
          p,
        );
        cv.drawCircle(r.center.translate(0, r.height * .12), r.width * .2, p);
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
