// Each row's switches as the project stores them: hidden, solo and locked.
import 'package:motolii/workspace/state/document/document_reads.dart'
    show isConnected;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectSession;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// The hidden, solo and locked switches of the layers of a workspace, and the commands that turn them.
/// Solo and lock are stored in the project. Reading a switch reads the last snapshot of the
/// project, so no engine call is made while a row is built.
class RowFlags {
  /// The switches of the layers of [workspace].
  const RowFlags(this.workspace);

  /// The workspace whose layers are read and whose engine takes the commands.
  final WorkspaceController workspace;

  // Always read the live map owned by ProjectReader: ProjectReader updates
  // `layers[i]` in place on flag changes, so an Expando keyed on `layers`
  // served stale solo/hidden flags.
  Map<int, Layer> get _byId => workspace.project.byId;

  /// Whether the layer [id] is hidden.
  /// Hiding sets the layer's visible property to 0 in the project, so the layer is not on the canvas.
  bool isHidden(int id) => _byId[id]?.hidden ?? false;

  /// Whether [id] or any of its ancestor groups is hidden.
  bool isEffectivelyHidden(int id) {
    final byId = _byId;
    final l = byId[id];
    return l != null && (l.hidden || l.ancestors(byId).any((p) => p.hidden));
  }

  static Object? _unmutedSession;
  static final _unmutedVolume = <int, double>{};

  Map<int, double> _sessionVolumeMap() {
    final session = projectSession(workspace);
    if (!identical(_unmutedSession, session)) {
      _unmutedVolume.clear();
      _unmutedSession = session;
    }
    return _unmutedVolume;
  }

  /// Whether an audio layer is muted (volume near 0).
  bool isAudioMuted(int id) {
    if (_byId[id]?.muted == true) return true;
    if (!isConnected(workspace)) return false;
    final vol = layerValue(
      workspace,
      id,
      'volume',
      workspace.frame / workspace.composition.frameRate,
    );
    return vol != null && vol < 0.001;
  }

  /// Toggles mute on an audio layer by switching `volume` between 0 and its last audible level,
  /// leaving `visible` untouched so extracted sound tracks keep their audio kind.
  void toggleAudioMute(int id) {
    if (!isConnected(workspace)) return;
    final at = workspace.frame / workspace.composition.frameRate;
    final cur = layerValue(workspace, id, 'volume', at) ?? 1.0;
    final saved = _sessionVolumeMap();
    if (cur >= 0.001) {
      saved[id] = cur;
      workspace.after(timeline_service.setLayerVolume(workspace, id, 0));
    } else {
      final restore = saved[id] ?? 1.0;
      workspace.after(timeline_service.setLayerVolume(workspace, id, restore));
    }
  }

  /// Hides the layer [id], or shows it again. It is one undo step.
  void toggleHidden(int id) {
    workspace.after(
      timeline_service.setLayerVisible(workspace, id, isHidden(id)),
    );
  }

  /// Whether the layer [id] is solo. While any layer is solo, only the solo layers are shown.
  bool isSolo(int id) => _byId[id]?.solo ?? false;

  /// Whether [id] is effectively kept active under solo: solo itself, inside a
  /// soloed group/null (matching engine `solo_of`), or a group holding a soloed child.
  bool isEffectivelySolo(int id) {
    final byId = _byId;
    final l = byId[id];
    if (l == null) return false;
    if (l.solo) return true;
    if (l
        .ancestors(byId)
        .any(
          (p) =>
              p.solo && (p.kind == LayerKind.group || p.form?.shape == 'null'),
        )) {
      return true;
    }
    if (l.kind == LayerKind.group) {
      for (final child in workspace.project.under(id)) {
        if (byId[child]?.solo == true) return true;
      }
    }
    return false;
  }

  /// Whether the layer [id] is locked. The engine refuses to change a locked layer and reports an error.
  bool isLocked(int id) => _byId[id]?.locked ?? false;

  /// Whether [id] or any of its ancestor groups is locked.
  bool isEffectivelyLocked(int id) {
    final byId = _byId;
    final l = byId[id];
    return l != null && (l.locked || l.ancestors(byId).any((p) => p.locked));
  }

  /// Whether the layer [id] is clipped to the layer below it.
  bool isClipped(int id) => _byId[id]?.clipped ?? false;

  /// Clips the layer [id] to the layer below it, or removes the clip. It is one undo step.
  void toggleClipped(int id) {
    workspace.after(
      timeline_service.setLayerClipped(workspace, id, !isClipped(id)),
    );
  }

  /// Whether any layer is solo.
  bool get anySolo => workspace.layers.any((l) => l.solo);

  /// Turns the switch [name] of the layer [id] on or off. [name] is `solo` or `lock`, as the project spells it.
  void toggle(String name, int id) {
    workspace.after(
      timeline_service.setLayerSwitch(
        workspace,
        id,
        name,
        !(name == 'solo' ? isSolo(id) : isLocked(id)),
      ),
    );
  }
}
