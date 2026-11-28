// Shows a dialog when the previous session crashed, with the crash report.
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/open_in_host.dart' show openInHost;
import 'package:motolii/storage/shelf/shelf_disk.dart' show deleteFile;
import 'package:motolii/storage/text_file.dart' show readTextNow;
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/modal_card.dart' show ModalCard;
import 'package:motolii/workspace/state/help_readme.dart'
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
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: false,
    barrierLabel: 'crash report',
    barrierColor: Grey.g00.withValues(alpha: 0),
    pageBuilder: (dialogContext, a1, a2) => _CrashDialog(
      report: report,
      path: path,
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );
}

class _CrashDialog extends StatelessWidget {
  const _CrashDialog({
    required this.report,
    required this.path,
    required this.onClose,
  });
  final String report;
  final String path;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    void dismiss() {
      deleteFile(path);
      onClose();
    }

    return ModalCard(
      title: '前回クラッシュしました',
      onClose: dismiss,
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
                report,
                style: TextStyles.value(Grey.g63).copyWith(height: 1.5),
              ),
            ),
          ),
        ),
        SizedBox(height: Shape.s(12)),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            _button('コピー', () {
              Clipboard.setData(ClipboardData(text: report));
            }),
            SizedBox(width: Shape.s(8)),
            _button('問題を報告', () {
              Clipboard.setData(ClipboardData(text: report));
              openInHost(issueReportUrl);
            }),
            SizedBox(width: Shape.s(8)),
            _button('閉じる', dismiss),
          ],
        ),
      ],
    );
  }

  Widget _button(String label, VoidCallback onPressed) => Pressable(
    onTap: onPressed,
    builder: (_, hot) => AnimatedContainer(
      duration: Motion.dur,
      curve: Motion.ease,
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
