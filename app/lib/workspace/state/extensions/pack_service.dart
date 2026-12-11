// Workspace actions for exporting and importing `.vism` / `.motoliipack` archives and bundles
// with automatic shelf hot-reload and immediate open/apply.
// 詳細: docs/design/motoliipack.md
import 'package:motolii/storage/project/motolii_pack.dart';
export 'package:motolii/storage/project/motolii_pack.dart'
    show isDroppedShelfPluginPath;
import 'package:motolii/storage/io/open_in_host.dart'
    show openInEditor, pickFile, saveFile;
import 'package:motolii/widgets/custom_ui/panel_node.dart' show parsePanelList;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show customPanelListRaw, customPanelPane, invalidateShelfCaches;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/extensions/tiles/effect_put.dart'
    show putEffectFile;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Exports an effect, expression, or custom Vism panel [sourceFile] as a `.vism` archive via save dialog (or [outPath]).
Future<PackExportResult?> exportPackFromWorkspace(
  WorkspaceController ws, {
  required String sourceFile,
  required String kind,
  String? name,
  String? outPath,
}) async {
  final suggested =
      '${(name ?? 'pack').replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.vism';
  final dest =
      outPath ??
      await saveFile(prompt: 'Export Vism Pack', defaultName: suggested);
  if (dest == null || dest.isEmpty || ws.isDisposed) return null;
  try {
    final res = await exportMotoliiPackAsync(
      sourceFile: sourceFile,
      kind: kind,
      outPath: dest,
      name: name,
    );
    if (!ws.isDisposed) {
      ws.notice =
          'Exported ${res.name}.vism (${res.fileCount} ${res.fileCount == 1 ? 'file' : 'files'})';
    }
    return res;
  } catch (e) {
    if (!ws.isDisposed) ws.notice = 'Not exported: $e';
    return null;
  }
}

/// Scaffolds a new ready-to-edit Vism panel in the user's `panels/` folder (with `motolii-ui.d.ts`
/// IntelliSense), opens it immediately as a live docking tab, and launches the external IDE.
void createNewVismPanel(WorkspaceController ws, {bool launchEditor = true}) {
  final made = createVismPanelStarter(
    ownFolder: ownFolder(),
    shelvesFolder: shelvesFolder(),
  );
  invalidateShelfCaches(ws.inside);
  ws.reread();
  final desc = (
    name: made.name,
    path: made.path,
    about: 'Custom Vism panel starter',
    acts: 'Selection',
    tone: 'accent',
  );
  ws.openDockTab(customPanelPane(desc));
  if (launchEditor) openInEditor(made.path);
  ws.notice = 'Created Vism "${made.name}" — save in your editor to hot-reload';
}

/// Imports one or more `.motoliipack` files into the user's shelf folder and hot-reloads the engine & shelves.
Future<List<PackImportResult>> importPacksIntoWorkspace(
  WorkspaceController ws,
  List<String> packPaths, {
  String? targetOwnFolder,
}) async {
  final own = targetOwnFolder ?? ownFolder();
  final results = <PackImportResult>[];
  for (final p in packPaths) {
    if (ws.isDisposed) return results;
    try {
      results.add(await importMotoliiPackAsync(p, ownFolder: own));
    } catch (e) {
      if (!ws.isDisposed) ws.notice = 'Not imported: $e';
    }
  }
  if (ws.isDisposed) return results;
  if (results.isNotEmpty) {
    invalidateShelfCaches(ws.inside);
    ws.reread();
    for (final r in results) {
      _activateInstalledBundle(ws, r);
    }
    final names = results.map((r) => r.name).join(', ');
    final total = results.fold<int>(0, (n, r) => n + r.installedPaths.length);
    ws.notice =
        'Installed pack: $names ($total ${total == 1 ? 'file' : 'files'})';
  }
  return results;
}

/// Immediately opens an installed custom panel as a docking tab, or applies an installed
/// effect/expression to the active layer and fronts Inspector so the VST card shows at once.
void _activateInstalledBundle(WorkspaceController ws, PackImportResult res) {
  if (res.kind == 'panel') {
    final panels = parsePanelList(customPanelListRaw(ws));
    final hit = panels
        .where(
          (d) =>
              res.installedPaths.any((p) => p == d.path) ||
              d.name.toLowerCase() == res.name.toLowerCase(),
        )
        .firstOrNull;
    if (hit != null) {
      ws.openDockTab(customPanelPane(hit));
    }
    return;
  }
  if (ws.inside == null) return;
  if (res.kind == 'effect' || res.kind == 'expression') {
    final mainFile = res.installedPaths.where((p) {
      final low = p.replaceAll(r'\', '/').toLowerCase();
      final base = low.split('/').last;
      if (base == 'ui.js' || low.endsWith('.ui.js')) return false;
      return low.endsWith('.fs') ||
          low.endsWith('.wgsl') ||
          low.endsWith('.js') ||
          low.endsWith('.mjs');
    }).firstOrNull;
    if (mainFile != null) {
      putEffectFile(
        ws,
        mainFile,
        expression: res.kind == 'expression',
        told: (_) {},
      );
      ws.front('Inspector');
    }
  }
}

/// Prompts the user for a `.vism` / `.motoliipack` file and installs it with hot-reload.
Future<void> importPackFromDialog(WorkspaceController ws) async {
  final picked = await pickFile(
    prompt: 'Import Pack (.vism / .motoliipack)',
    extensions: const ['vism', 'motoliipack', 'zip'],
  );
  if (picked == null || picked.isEmpty || ws.isDisposed) return;
  await importPacksIntoWorkspace(ws, [picked]);
}

/// Copies dropped AviUtl2 scripts and After Effects plugins into `$MOTOLII_OWN` and reloads shelves.
int installShelfPluginsIntoWorkspace(
  WorkspaceController ws,
  List<String> paths, {
  String? targetOwnFolder,
}) {
  final own = targetOwnFolder ?? ownFolder();
  final names = <String>[];
  for (final raw in paths) {
    final base = raw.replaceAll(r'\', '/').split('/').last;
    try {
      final copied = copyShelfPluginToOwn(raw, ownFolder: own);
      if (copied != null) names.add(copied);
    } catch (e) {
      ws.notice = 'Not installed: $base ($e)';
    }
  }
  if (names.isNotEmpty) {
    invalidateShelfCaches(ws.inside);
    ws.reread();
    ws.notice = 'Installed to shelf: ${names.join(', ')}';
  }
  return names.length;
}
