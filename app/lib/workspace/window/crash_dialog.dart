// Shows a dialog when the previous session crashed, with the crash report.
import 'dart:async' show Completer;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart' show existsFile;
import 'package:motolii/storage/io/open_in_host.dart' show openInHost;
import 'package:motolii/storage/shelf/shelf_disk.dart' show deleteFile;
import 'package:motolii/storage/io/disk.dart' show readTextNow;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/workspace/state/extensions/update_check.dart'
    show crashLogsFolder, issueReportUrl;

String get _crashReportPath => '${crashLogsFolder()}/crash_report.txt';

/// Checks for a crash report and shows a dialog if one exists.
Future<void> showCrashDialogIfNeeded(BuildContext context) async {
  final path = _crashReportPath;
  if (!existsFile(path)) return;
  final report = readTextNow(path);
  if (report.trim().isEmpty) {
    deleteFile(path);
    return;
  }
  if (!context.mounted) return;
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final done = Completer<void>();
  late OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _CrashDialog(
      report: report,
      path: path,
      onClose: () {
        if (entry.mounted) entry.remove();
        if (!done.isCompleted) done.complete();
      },
    ),
  );
  overlay.insert(entry);
  await done.future;
}

class _CrashDialog extends StatefulWidget {
  const _CrashDialog({
    required this.report,
    required this.path,
    required this.onClose,
  });
  final String report;
  final String path;
  final VoidCallback onClose;

  @override
  State<_CrashDialog> createState() => _CrashDialogState();
}

class _CrashDialogState extends State<_CrashDialog> {
  bool _copied = false;

  void _dismiss() {
    deleteFile(widget.path);
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) => ModalCard(
    title: 'Previous Session Crashed',
    onClose: _dismiss,
    across: CrossAxisAlignment.stretch,
    children: [
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: Shape.z(280)),
        child: Container(
          padding: EdgeInsets.all(Shape.s(10)),
          decoration: BoxDecoration(
            color: WindowTokens.well,
            borderRadius: Shape.round(6),
            border: Border.all(color: WindowTokens.line),
          ),
          child: SingleChildScrollView(
            child: Text(
              widget.report,
              style: TextStyles.value(Grey.g63).copyWith(height: 1.5),
            ),
          ),
        ),
      ),
      SizedBox(height: Shape.s(12)),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          _button(_copied ? 'Copied' : 'Copy', () {
            Clipboard.setData(ClipboardData(text: widget.report));
            setState(() => _copied = true);
          }),
          SizedBox(width: Shape.s(8)),
          _button('Report Issue', () {
            Clipboard.setData(ClipboardData(text: widget.report));
            openInHost(issueReportUrl);
          }),
          SizedBox(width: Shape.s(8)),
          _button('Close', _dismiss),
        ],
      ),
    ],
  );

  Widget _button(String label, VoidCallback onPressed) => Pressable(
    onTap: onPressed,
    builder: (ctx, hot) => AnimatedContainer(
      duration: Motion.durOf(ctx, Motion.effectsFastDur),
      curve: Motion.curveOf(ctx, Motion.effectsFastCurve),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(12),
        vertical: Shape.s(6),
      ),
      decoration: BoxDecoration(
        color: hot ? WindowTokens.raised : WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Text(label, style: TextStyles.name(hot ? Grey.g100 : Grey.g91)),
    ),
  );
}
