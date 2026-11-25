// Each row's switches as the project stores them: hidden, solo and locked.
import 'package:motolii/workspace/state/media/timeline_service.dart'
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

  /// Whether the layer [id] is hidden.
  /// Hiding sets the layer's visible property to 0 in the project, so the layer is not on the canvas.
  bool isHidden(int id) => workspace.layers.any((l) => l.id == id && l.hidden);

  /// Whether [id] or any of its ancestor groups is hidden.
  bool isEffectivelyHidden(int id) {
    final byId = {for (final l in workspace.layers) l.id: l};
    final l = byId[id];
    return l != null && (l.hidden || l.ancestors(byId).any((p) => p.hidden));
  }

  /// Hides the layer [id], or shows it again. It is one undo step.
  void toggleHidden(int id) {
    workspace.after(
      timeline_service.setLayerVisible(workspace, id, isHidden(id)),
    );
  }

  /// Whether the layer [id] is solo. While any layer is solo, only the solo layers are shown.
  bool isSolo(int id) => workspace.layers.any((l) => l.id == id && l.solo);

  /// Whether the layer [id] is locked. The engine refuses to change a locked layer and reports an error.
  bool isLocked(int id) => workspace.layers.any((l) => l.id == id && l.locked);

  /// Whether [id] or any of its ancestor groups is locked.
  bool isEffectivelyLocked(int id) {
    final byId = {for (final l in workspace.layers) l.id: l};
    final l = byId[id];
    return l != null && (l.locked || l.ancestors(byId).any((p) => p.locked));
  }

  /// Whether the layer [id] is clipped to the layer below it.
  bool isClipped(int id) =>
      workspace.layers.any((l) => l.id == id && l.clipped);

  /// Clips the layer [id] to the layer below it, or removes the clip. It is one undo step.
  void toggleClipped(int id) {
    workspace.after(
      timeline_service.setLayerClipped(workspace, id, !isClipped(id)),
    );
  }

  /// Whether any layer is solo.
  bool get anySolo => workspace.layers.any((l) => isSolo(l.id));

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
