// The inspector's flags, which are view state and not the document.
import 'package:motolii/workspace/state/workspace_controller.dart';

/// How the inspector is displayed, such as folds, preview mode, and UI toggles.
/// Every flag written through `InspectorValues.flag` is view state (never a document property).
Map<String, bool> layerFlags(WorkspaceController ws) => {
  for (final e in ws.view.entries)
    if (e.key.startsWith('inspector.') && e.value is bool)
      e.key.substring(10): e.value as bool,
};

bool writeFlags(WorkspaceController ws, Map<String, bool> changed) {
  for (final e in changed.entries) {
    if (e.key.isEmpty) continue;
    ws.view['inspector.${e.key}'] = e.value;
  }
  return true;
}
