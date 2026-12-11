// The "Saved 14:30" / "Writing film.mp4 · 48%" indicator in the top bar.
// Accepts the display values directly so it can be tested and shown in a golden without WorkspaceController.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Badge, Pressable;

/// Top-bar notice: a coloured dot, a label, and an optional slim progress bar underneath.
/// When [onGo] is set the label is underlined and tappable (e.g. "Cancel" during export).
class SavedDisplay extends StatelessWidget {
  const SavedDisplay({
    super.key,
    required this.label,
    this.progress,
    this.onGo,
  });

  final String label;

  /// 0.0–1.0 when a progress bar should be shown; null otherwise.
  final double? progress;

  /// Called when the user taps the label (e.g. to cancel export); null = not tappable.
  final VoidCallback? onGo;

  static bool _isWarning(String text) =>
      text.startsWith('Not ') ||
      text.startsWith('No ') ||
      text.startsWith('Could not ');

  static String _displayLabel(String text) =>
      text.startsWith('Not taken: ') ? text.substring(11) : text;

  @override
  Widget build(BuildContext context) {
    final warn = _isWarning(label);
    final active = progress != null || onGo != null;
    final text = _displayLabel(label);
    final said = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: onGo == null
          ? TextStyles.label(
              warn
                  ? WindowTokens.alert
                  : active
                  ? Grey.g91
                  : Grey.g76,
            )
          : TextStyles.label(active ? Grey.g91 : Grey.g76)
                .copyWith(decoration: TextDecoration.underline),
    );
    final body = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: Shape.z(260)),
      child: Column(
        // Only stretch to maxWidth when a progress bar is active; otherwise hug the label width
        // so short notices like "Saved" don't starve the top-bar breadcrumbs of 200+ px.
        crossAxisAlignment: progress != null
            ? CrossAxisAlignment.stretch
            : CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          onGo == null
              ? said
              : Pressable(onTap: onGo!, builder: (_, _) => said),
          if (progress != null) ...[
            SizedBox(height: Shape.s(3)),
            Container(
              height: 2,
              decoration: BoxDecoration(
                color: Grey.g20,
                borderRadius: Shape.round(1),
              ),
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: progress!.clamp(0.0, 1.0),
                child: Container(
                  decoration: BoxDecoration(
                    color: WindowTokens.accent,
                    borderRadius: Shape.round(1),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Badge(
          warn
              ? WindowTokens.alert
              : active
              ? WindowTokens.accent
              : Grey.g38,
          size: Shape.z(6),
          radius: Radius.circular(Shape.z(3)),
        ),
        SizedBox(width: Shape.s(6)),
        body,
      ],
    );
  }
}
