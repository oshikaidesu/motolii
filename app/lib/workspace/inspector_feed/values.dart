// The inspector's flags, which are view state and not the document.
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show tellRefusal;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// How the inspector is displayed, such as its folds and whether an effect's Advanced section is open.
/// This is part of the app's view, not the document.
Map<String, bool> layerFlags(WorkspaceController ws, int? id) => {
  for (final e in ws.view.entries)
    if (e.key.startsWith('inspector.') && e.value is bool)
      e.key.substring(10): e.value as bool,
};

bool writeFlags(WorkspaceController ws, int? id, Map<String, bool> changed) {
  // View-only inspector flags (card folds, params drawer, range override,
  // script code fold, transform link, OpenType fold, and noise row fold/mirror).
  bool looked(String k) =>
      k.endsWith('.open') ||
      k.endsWith('.adv') ||
      k.endsWith('.code') ||
      k.endsWith('.past') ||
      k.endsWith('.params') ||
      k.startsWith('fold.') ||
      k.startsWith('noise.') ||
      k == 'transform.link' ||
      k == 'text.ot';
  for (final e in changed.entries) {
    if (looked(e.key)) ws.view['inspector.${e.key}'] = e.value;
  }
  final other = changed.keys.where((k) => !looked(k)).firstOrNull;
  if (other == null) return true;
  // The .on flag is an effect switched off, which the document keeps as bypass.
  tellRefusal(
    ws,
    'the document has no ${other.endsWith('.on') ? 'bypass' : other}: ',
  );
  return false;
}
