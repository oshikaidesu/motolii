// Settings > Workers page: live status, PIDs, executable path overrides, and stop controls.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/project/window_settings.dart' show WindowFile;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/gestures/text_gestures.dart' show TypedField;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show ExternalWorkers, WorkerStatus;
import 'package:motolii/workspace/window/home_card.dart' show homeCaps;

class WorkersSettingsView extends StatefulWidget {
  const WorkersSettingsView({super.key});

  @override
  State<WorkersSettingsView> createState() => _WorkersSettingsViewState();
}

class _WorkersSettingsViewState extends State<WorkersSettingsView> {
  List<WorkerStatus> _workers = const [];
  String? _editingId;
  String _draftPath = '';

  @override
  void initState() {
    super.initState();
    ExternalWorkers.syncSavedOverrides(
      (id) => WindowFile.get('WorkerPath_$id'),
    );
    _workers = ExternalWorkers.list();
  }

  void _refresh() {
    setState(() {
      _workers = ExternalWorkers.list();
    });
  }

  void _beginEdit(WorkerStatus w) {
    if (_editingId == w.id) {
      setState(() => _editingId = null);
      return;
    }
    _draftPath = w.overridePath.isNotEmpty ? w.overridePath : w.executable;
    setState(() => _editingId = w.id);
  }

  void _applyPath(String id, String value) {
    final trimmed = value.trim();
    WindowFile.set('WorkerPath_$id', trimmed);
    ExternalWorkers.setPath(id, trimmed);
    setState(() {
      _editingId = null;
      _workers = ExternalWorkers.list();
    });
  }

  void _stopWorker(String id) {
    ExternalWorkers.stop(id);
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Shade>(
      valueListenable: Grey.shade,
      builder: (context, _, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final runningCount = _workers.where((w) => w.isRunning).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(left: Shape.s(4), bottom: Shape.s(6)),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  runningCount > 0
                      ? 'EXTERNAL WORKERS · $runningCount ACTIVE'
                      : 'EXTERNAL WORKERS',
                  style: homeCaps(Grey.g56, 9),
                ),
              ),
              _QuietActionButton(
                key: const ValueKey('settings-workers-refresh'),
                label: 'Refresh',
                onTap: _refresh,
              ),
            ],
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: WindowTokens.card,
            borderRadius: Shape.round(8),
            border: Border.all(color: WindowTokens.line),
          ),
          child: _workers.isEmpty
              ? Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: Shape.s(12),
                    vertical: Shape.s(14),
                  ),
                  child: Text(
                    'No external workers reported by the engine.',
                    style: TextStyles.micro(Grey.g56),
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < _workers.length; i++) ...[
                      if (i > 0) Container(height: 1, color: WindowTokens.line),
                      _workerRow(_workers[i]),
                    ],
                  ],
                ),
        ),
        SizedBox(height: Shape.s(10)),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
          child: Text(
            'Sandboxed workers start on demand when a layer uses their file type. Stopping a running worker frees its memory immediately.',
            style: TextStyles.micro(Grey.g56),
          ),
        ),
      ],
    );
  }

  Widget _workerRow(WorkerStatus w) {
    final Color dotColor = w.isRunning
        ? WindowTokens.spectrum[3]
        : w.available
        ? Grey.g63
        : WindowTokens.effectInk;
    final String stateLabel = w.isRunning
        ? (w.active == 1 ? 'Running' : 'Running (${w.active})')
        : w.available
        ? 'Ready'
        : 'Not found';
    final String exts = w.extensions.join(' · ');
    final String shownPath = w.executable.isNotEmpty
        ? w.executable
        : (w.overridePath.isNotEmpty
              ? '${w.overridePath} (missing)'
              : 'Not detected — set executable path');
    final bool editing = _editingId == w.id;

    return Padding(
      key: ValueKey('settings-worker-${w.id}'),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(12),
        vertical: Shape.s(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: Shape.z(7),
                height: Shape.z(7),
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: Shape.s(8)),
              Text(
                w.displayName,
                style: TextStyles.name(Grey.g95, 12, FontWeight.w600),
              ),
              SizedBox(width: Shape.s(8)),
              Text(
                stateLabel,
                style: TextStyles.micro(w.isRunning ? Grey.g91 : Grey.g56),
              ),
              const Spacer(),
              if (w.isRunning) ...[
                _QuietActionButton(
                  key: ValueKey('settings-worker-stop-${w.id}'),
                  label: 'Stop',
                  onTap: () => _stopWorker(w.id),
                ),
                SizedBox(width: Shape.s(6)),
              ],
              _QuietActionButton(
                key: ValueKey('settings-worker-path-${w.id}'),
                label: editing ? 'Cancel' : 'Path',
                onTap: () => _beginEdit(w),
              ),
            ],
          ),
          SizedBox(height: Shape.s(4)),
          Row(
            children: [
              Expanded(
                child: Text(
                  shownPath,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(w.available ? Grey.g76 : Grey.g56),
                ),
              ),
              if (w.pids.isNotEmpty) ...[
                SizedBox(width: Shape.s(8)),
                Text(
                  'PID ${w.pids.join(", ")}',
                  style: TextStyles.value(Grey.g56),
                ),
              ],
            ],
          ),
          if (exts.isNotEmpty) ...[
            SizedBox(height: Shape.s(2)),
            Row(
              children: [
                Expanded(
                  child: Text(
                    exts,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.micro(Grey.g56),
                  ),
                ),
                if (w.overridePath.isNotEmpty)
                  Text('Custom path', style: TextStyles.micro(Grey.g56)),
              ],
            ),
          ],
          if (editing) ...[
            SizedBox(height: Shape.s(8)),
            Row(
              children: [
                Expanded(
                  child: Container(
                    height: Shape.z(24),
                    alignment: Alignment.centerLeft,
                    padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
                    decoration: BoxDecoration(
                      color: WindowTokens.well,
                      borderRadius: Shape.round(WindowTokens.chipRadius),
                      border: Border.all(color: Grey.g44),
                    ),
                    child: TypedField(
                      key: ValueKey('settings-worker-input-${w.id}'),
                      text: _draftPath,
                      style: TextStyles.micro(Grey.g95),
                      cursor: WindowTokens.accent,
                      take: true,
                      sayOnLeave: false,
                      placeholder: '/path/to/executable',
                      onPick: (v) => _draftPath = v.text,
                      onDone: (said) {
                        if (said == null) {
                          setState(() => _editingId = null);
                        } else {
                          _applyPath(w.id, said);
                        }
                      },
                    ),
                  ),
                ),
                SizedBox(width: Shape.s(6)),
                _QuietActionButton(
                  key: ValueKey('settings-worker-save-${w.id}'),
                  label: 'Save',
                  onTap: () => _applyPath(w.id, _draftPath),
                ),
                if (w.overridePath.isNotEmpty) ...[
                  SizedBox(width: Shape.s(4)),
                  _QuietActionButton(
                    key: ValueKey('settings-worker-reset-${w.id}'),
                    label: 'Auto',
                    onTap: () => _applyPath(w.id, ''),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _QuietActionButton extends StatelessWidget {
  const _QuietActionButton({
    super.key,
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, hot) => Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(3),
      ),
      decoration: BoxDecoration(
        color: hot ? WindowTokens.raised : WindowTokens.well,
        borderRadius: Shape.round(WindowTokens.chipRadius),
        border: Border.all(color: WindowTokens.line),
      ),
      child: Text(label, style: TextStyles.micro(hot ? Grey.g95 : Grey.g76)),
    ),
  );
}
