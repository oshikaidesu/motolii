// Session A/B version bookmarks built directly on the engine's SQLite undo history (`jump_history`).
import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// A pinned history checkpoint (`V1`..`V9`) that can be A/B compared with `Shift+1..9`.
class VersionBookmark {
  const VersionBookmark({
    required this.stepN,
    required this.label,
    required this.summary,
  });

  final int stepN;
  final String label;
  final String summary;
}

/// Manages `SAVED` (`Shift+0`) and `V1`..`V9` (`Shift+1..9`) snapshots over the engine's undo log.
/// Holds no duplicate document copy: switching versions runs `jump_history` against the real SQLite log.
class WorkspaceVersions extends ChangeNotifier {
  WorkspaceVersions(this._ws);

  final WorkspaceController _ws;
  static const maxSlots = 9;

  int _baseStep = 0;
  int _nextNumber = 1;
  final List<VersionBookmark> _bookmarks = [];

  /// Whether an engine document is currently attached.
  bool get connected => _ws.inside != null;

  /// The history step treated as `SAVED` (`Shift+0`).
  int get baseStep => _baseStep;

  /// Pinned checkpoints (`V1`..`V9`), ordered oldest to newest.
  List<VersionBookmark> get bookmarks => List.unmodifiable(_bookmarks);

  /// Current engine history step (`0` when no undo steps are applied).
  int get currentStep {
    final raw = _ws.inside?.history['current'];
    return raw is num ? raw.toInt() : 0;
  }

  /// All history steps reported by the engine snapshot.
  List<Map<String, Object?>> get steps {
    final raw = _ws.inside?.history['steps'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map)
          {for (final e in item.entries) e.key.toString(): e.value},
    ];
  }

  /// True once the user has made edits past `baseStep` or pinned at least one version.
  bool get hasEdits =>
      currentStep != _baseStep ||
      _bookmarks.isNotEmpty ||
      steps.any((s) => ((s['n'] as num?)?.toInt() ?? 0) > _baseStep);

  /// Short label for the active state shown in the TopBar pill.
  String get activeLabel {
    final cur = currentStep;
    if (cur == _baseStep) return 'Saved';
    for (final b in _bookmarks) {
      if (b.stepN == cur) return b.label;
    }
    return 'V${_bookmarks.length + 1}*';
  }

  /// Resets bookmarks when a project is opened or closed.
  void resetForProject() {
    _baseStep = currentStep;
    _nextNumber = 1;
    _bookmarks.clear();
    notifyListeners();
  }

  /// Marks the current history step as the new `SAVED` baseline.
  void markCurrentAsSaved() {
    _baseStep = currentStep;
    notifyListeners();
  }

  /// Prunes any bookmark whose undo step was overwritten by a new branch of edits.
  void syncFromHistory() {
    if (_bookmarks.isEmpty && _baseStep == 0) return;
    final liveIds = <int>{
      0,
      for (final s in steps) (s['n'] as num?)?.toInt() ?? 0,
    };
    var changed = false;
    final before = _bookmarks.length;
    _bookmarks.removeWhere((b) => !liveIds.contains(b.stepN));
    if (_bookmarks.length != before) changed = true;
    if (_baseStep != 0 && !liveIds.contains(_baseStep)) {
      _baseStep = 0;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Pins the current state as `V1`..`V9`. Returns the existing or newly created bookmark.
  VersionBookmark? pin([String? customLabel]) {
    final cur = currentStep;
    for (final b in _bookmarks) {
      if (b.stepN == cur) return b;
    }
    if (cur == _baseStep && customLabel == null) return null;
    if (_bookmarks.length >= maxSlots) {
      _bookmarks.removeAt(0);
    }
    final label = customLabel ?? 'V${_nextNumber++}';
    final bm = VersionBookmark(
      stepN: cur,
      label: label,
      summary: _summaryAt(cur),
    );
    _bookmarks.add(bm);
    notifyListeners();
    return bm;
  }

  /// Jumps directly to [targetStep], auto-pinning the current unpinned tip so edits are never lost.
  void jumpTo(int targetStep, {String? targetLabel}) {
    final m = _ws.inside;
    if (m == null) return;
    final cur = currentStep;
    if (cur == targetStep) return;
    if (cur != _baseStep && !_bookmarks.any((b) => b.stepN == cur)) {
      pin();
    }
    final label =
        targetLabel ??
        (targetStep == _baseStep
            ? 'Saved'
            : _bookmarks
                      .where((b) => b.stepN == targetStep)
                      .firstOrNull
                      ?.label ??
                  'Step $targetStep');
    _ws.after(m.later('jump_history', number: targetStep.toDouble()), (
      done,
      why,
    ) {
      if (done) {
        _ws.notice = 'Comparing $label';
        notifyListeners();
      } else if (why.isNotEmpty) {
        _ws.notice = why;
      }
    });
  }

  /// Switches to slot `0` (`SAVED`) or `1..9` (`V1..V9`).
  void jumpSlot(int slot) {
    if (slot == 0) {
      jumpTo(_baseStep, targetLabel: 'Saved');
      return;
    }
    final idx = slot - 1;
    if (idx < 0 || idx >= _bookmarks.length) return;
    final bm = _bookmarks[idx];
    jumpTo(bm.stepN, targetLabel: bm.label);
  }

  String _summaryAt(int stepN) {
    for (final s in steps.reversed) {
      if (((s['n'] as num?)?.toInt() ?? -1) == stepN) {
        final txt = (s['summary'] as String?)?.trim() ?? '';
        if (txt.isNotEmpty) return txt;
      }
    }
    return stepN == 0 ? 'Initial' : 'Step $stepN';
  }
}
