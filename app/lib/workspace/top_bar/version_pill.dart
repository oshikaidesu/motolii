// Compact TopBar A/B version compare selector (`Saved` / `V1..V9`, Shift+0..9).
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/context_menu.dart'
    show ContextMenu, ContextMenuItem, ContextMenuState;
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook;
import 'package:motolii/widgets/tip.dart' show Tip;
import 'package:motolii/workspace/commands/command_keys.dart' show keysOf;
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// Compact version switcher beside Undo/Redo for 0-second A/B comparison across edit checkpoints.
class VersionPill extends StatefulWidget {
  const VersionPill({super.key});

  @override
  State<VersionPill> createState() => _VersionPillState();
}

class _VersionPillState extends State<VersionPill> {
  final _menu = GlobalKey<ContextMenuState>();

  void _open(BuildContext context, WorkspaceController ws) {
    final versions = ws.versions;
    final cur = versions.currentStep;
    final items = <ContextMenuItem>[
      ContextMenuItem(
        cur == versions.baseStep ? '● Saved (Base)' : 'Saved (Base)',
        () => versions.jumpTo(versions.baseStep, targetLabel: 'Saved'),
        keys: keysOf(context, 'version.slot0'),
      ),
      if (versions.bookmarks.isNotEmpty) const ContextMenuItem.rule(),
      for (var i = 0; i < versions.bookmarks.length; i++)
        () {
          final b = versions.bookmarks[i];
          final active = cur == b.stepN;
          final desc = b.summary.length > 26
              ? '${b.summary.substring(0, 26)}…'
              : b.summary;
          return ContextMenuItem(
            '${active ? '● ' : ''}${b.label} · $desc',
            () => versions.jumpTo(b.stepN, targetLabel: b.label),
            keys: keysOf(context, 'version.slot${i + 1}'),
          );
        }(),
      const ContextMenuItem.rule(),
      ContextMenuItem('Snapshot Current State', () {
        final bm = versions.pin();
        if (bm != null) ws.notice = 'Pinned ${bm.label}';
      }, keys: keysOf(context, 'version.pin')),
      if (cur != versions.baseStep)
        ContextMenuItem('Mark Current as Base', () {
          versions.markCurrentAsSaved();
          ws.notice = 'Updated Saved baseline';
        }),
    ];
    final box = context.findRenderObject() as RenderBox?;
    _menu.currentState?.show(Offset(0, (box?.size.height ?? 24) + 4), items);
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.document,
      WorkspaceAspect.structure,
    });
    if (!ws.versions.connected) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: ws.versions,
      builder: (context, _) {
        final v = ws.versions;
        final comparing = v.hasEdits;
        final label = comparing ? v.activeLabel : 'V0';
        final onModified = comparing && v.currentStep != v.baseStep;
        return ContextMenu(
          key: _menu,
          child: Tip(
            comparing
                ? 'A/B Versions (${v.bookmarks.length + 1}) · Shift+0 Saved, Shift+1..9 Versions'
                : 'A/B Version Snapshots · Press to pin or compare',
            keys: keysOf(context, 'version.pin'),
            child: Chip(
              key: const ValueKey('ws-versions'),
              label: label,
              on: onModified,
              onTap: () => _open(context, ws),
              look: ChipLook(
                height: 20,
                padX: 7,
                radius: WindowTokens.radius,
                center: true,
                fill: WindowTokens.well,
                hoverFill: WindowTokens.raised,
                onFill: Grey.g26,
                ink: comparing ? Grey.g91 : Grey.g56,
                hoverInk: Grey.g95,
                onInk: Grey.g95,
                onWeight: FontWeight.w600,
                text: (c) =>
                    TextStyles.value(c).copyWith(fontSize: TextStyles.px(10.5)),
              ),
            ),
          ),
        );
      },
    );
  }
}
