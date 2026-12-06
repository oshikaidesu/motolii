// Engine write calls on one layer, for panels: setting words/numbers, moving, and grouping undo steps.
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Whether layer [layer] is a sound: a video with no image, which has nothing to color.
bool soundLayer(WorkspaceController ws, int layer) {
  final m = ws.inside;
  return m != null && isSoundLayer(m, layer);
}

/// Gives layer [layer] the word [word] for [name], queued. Returns its ticket.
int sayWord(WorkspaceController ws, int layer, String name, String word) =>
    ws.inside?.later('say', layer: layer, name: name, word: word) ?? 0;

/// Gives layer [layer] the number [number] for [name], queued. Returns its ticket.
int setNumber(WorkspaceController ws, int layer, String name, double number) =>
    ws.inside?.later('set', layer: layer, name: name, number: number) ?? 0;

/// Says [word] for [name] on [layer] as one undo step. Nothing happens when not connected.
void sayLayer(WorkspaceController ws, int layer, String name, String word) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.later('say', layer: layer, name: name, word: word));
}

/// Moves [layer] by ([dx], [dy]) canvas points as a drag on the stage, one undo step.
void moveLayerBy(
  WorkspaceController ws,
  int layer,
  double dx,
  double dy,
  void Function(bool done, String why) then,
) {
  final m = ws.inside;
  if (m == null) return;
  m.later('drag_start', layer: layer);
  m.dragUpdate('place', dx, dy);
  ws.after(m.later('drag_end', number: 1), then);
}

/// Starts an undo step: every change queued until [groupEnd] is one step. Returns its ticket.
int groupBegin(WorkspaceController ws) =>
    ws.inside?.later('together', number: 1) ?? 0;

/// Ends the undo step that [groupBegin] started. Returns its ticket.
int groupEnd(WorkspaceController ws) => ws.inside?.later('together') ?? 0;
