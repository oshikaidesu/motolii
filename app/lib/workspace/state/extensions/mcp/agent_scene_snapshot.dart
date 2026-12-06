// Writes the current scene JSON and stage PNG snapshot into a folder for ACP/MCP agents.
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show makeFolder, writeText;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show customPanelCtxJson;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Writes the full scene JSON (`scene.json`) and/or current stage still (`stage.png`)
/// into [folder] for ACP agents.
({String? sceneJson, String? stagePng}) writeAgentSceneSnapshot(
  WorkspaceController ws,
  String folder, {
  bool writeJson = true,
  bool writePng = true,
}) {
  final m = ws.inside;
  if (m == null || (!writeJson && !writePng)) {
    return (sceneJson: null, stagePng: null);
  }
  try {
    makeFolder(folder);
    String? scenePath;
    if (writeJson) {
      scenePath = '$folder/scene.json';
      writeText(scenePath, customPanelCtxJson(ws, const {}));
    }
    String? stagePath;
    if (writePng) {
      final path = '$folder/stage.png';
      if (m.still(path)) stagePath = path;
    }
    return (sceneJson: scenePath, stagePng: stagePath);
  } catch (_) {
    return (sceneJson: null, stagePng: null);
  }
}
