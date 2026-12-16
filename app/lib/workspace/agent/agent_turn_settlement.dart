// Headless turn-settlement handler for the Agent pane: applies `ops.json`,
// writes `ops_result.json` and delayed scene snapshots, and syncs newly written
// or edited shelf/effect/panel files back into the active workspace.
import 'dart:convert' show jsonEncode;

import 'package:motolii/storage/agent/agent_files.dart' show tryFileUriToPath;
import 'package:motolii/storage/io/disk.dart'
    show filesIn, modifiedOf, readTextNow;
import 'package:motolii/storage/shelf/shelf_disk.dart' show writeText;
import 'package:motolii/storage/shelf/shelf_meta.dart' show clearShelfMetaCache;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show parsePanelOpsJson;
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/state/document/expression_engine.dart'
    show readCodeFile;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show openVismPanelInDock, reloadAgentShelves;
import 'package:motolii/workspace/state/extensions/custom_panel/panel_ops_async.dart'
    show applyPanelOpsAsync;
import 'package:motolii/workspace/state/extensions/mcp/agent_scene_snapshot.dart'
    show writeAgentSceneSnapshot;
import 'package:motolii/workspace/state/extensions/tiles/effect_put.dart'
    show putEffectFile;
import 'package:motolii/workspace/state/workspace_controller.dart';

final _agentEffectExtRe = RegExp(
  r'\.(wgsl|fs|glsl|js|mjs|css|am|lua|anm2|obj2|scn2|tra2|af)$',
);

/// Attaches the turn-settlement callback to [talk] when it is idle, watching
/// [fresh] for `ops.json` edits and newly written or modified layer/shelf files.
void attachAgentTurnSettlement({
  required WorkspaceController ws,
  required AcpChatSession talk,
  required String fresh,
  required List<ContentBlock> attachedBlocks,
  required bool hasSelectedLayer,
  required bool Function() isActive,
}) {
  if (talk.sending) return;
  final opsFile = '$fresh/ops.json';
  final opsResultFile = '$fresh/ops_result.json';
  final sceneFile = '$fresh/scene.json';
  final stageFile = '$fresh/stage.png';
  DateTime? opsSeen = modifiedOf(opsFile);
  String? opsAppliedRaw;
  final opsOwnedFiles = <String>{};
  final seen = <String, DateTime?>{};
  for (final b in attachedBlocks) {
    if (b is ResourceLink) {
      final path = tryFileUriToPath(b.uri);
      if (path != null) seen[path] = modifiedOf(path);
    }
  }
  final originDoc = ws.document;
  final controlFiles = {opsFile, opsResultFile, sceneFile, stageFile};

  talk.settled = ({required bool turnEnded}) {
    if (talk.turnMode == AgentTurnMode.talk ||
        !isActive() ||
        ws.document != originDoc) {
      return;
    }
    if (turnEnded) {
      final opsMod = modifiedOf(opsFile);
      if (opsMod != null && opsMod != opsSeen) {
        opsSeen = opsMod;
        opsAppliedRaw = _applyOpsFileIfChanged(
          ws: ws,
          talk: talk,
          fresh: fresh,
          opsFile: opsFile,
          opsResultFile: opsResultFile,
          sceneFile: sceneFile,
          stageFile: stageFile,
          lastAppliedRaw: opsAppliedRaw,
          opsOwnedFiles: opsOwnedFiles,
          seen: seen,
          isActive: isActive,
        );
      }
    }
    for (final f in filesIn(fresh)) {
      if (controlFiles.contains(f) || opsOwnedFiles.contains(f)) continue;
      if (!seen.containsKey(f)) {
        seen[f] = modifiedOf(f);
        handleAgentNewFile(ws, talk, hasSelectedLayer, f);
      }
    }
    for (final f in seen.keys.toList()) {
      if (controlFiles.contains(f)) continue;
      if (modifiedOf(f) case final t when t != seen[f]) {
        seen[f] = t;
        reloadAgentCodeFile(ws, talk, f);
      }
    }
    // Refresh shelf metadata cache so newly written `meta.yaml` guides show up immediately.
    clearShelfMetaCache();
    ws.reread();
  };
}

String? _applyOpsFileIfChanged({
  required WorkspaceController ws,
  required AcpChatSession talk,
  required String fresh,
  required String opsFile,
  required String opsResultFile,
  required String sceneFile,
  required String stageFile,
  required String? lastAppliedRaw,
  required Set<String> opsOwnedFiles,
  required Map<String, DateTime?> seen,
  required bool Function() isActive,
}) {
  try {
    final raw = readTextNow(opsFile);
    if (raw == lastAppliedRaw) return lastAppliedRaw;
    final parsed = parsePanelOpsJson(raw);
    if (parsed.error != null) {
      writeText(
        opsResultFile,
        jsonEncode({'ok': false, 'error': parsed.error}),
      );
      talk.tell('ops.json error: ${parsed.error}');
      return raw;
    }
    if (parsed.ops.isEmpty) return raw;
    for (final o in parsed.ops) {
      if (o.op == 'fx' && o.file.isNotEmpty) {
        opsOwnedFiles.add(o.file);
        seen[o.file] = modifiedOf(o.file);
      }
    }
    applyPanelOpsAsync(ws, parsed.ops).then((res) {
      final done = res.ok, why = res.error;
      final fps = ws.composition.frameRate > 0 ? ws.composition.frameRate : 60;
      writeText(
        opsResultFile,
        jsonEncode({
          'ok': done,
          'applied': done ? parsed.ops.length : 0,
          if (res.created.isNotEmpty) 'created': res.created,
          if (!done)
            'error': why.trim().isEmpty
                ? 'Operation refused by engine (undo group rolled back).'
                : why.trim(),
          'layerCount': ws.layers.length,
          'frame': ws.frame,
          'time': ws.frame / fps,
        }),
      );
      if (!done) {
        talk.tell(
          'ops.json refused (all ops rolled back): '
          '${why.trim().isEmpty ? 'invalid property or value' : why.trim()}',
        );
        return;
      }
      if (parsed.notice != null && parsed.notice!.isNotEmpty) {
        ws.notice = parsed.notice;
      }
      if (!isActive()) return;
      Future<void>.delayed(const Duration(milliseconds: 120), () {
        if (!isActive()) return;
        writeAgentSceneSnapshot(ws, fresh);
        seen[sceneFile] = modifiedOf(sceneFile);
        seen[stageFile] = modifiedOf(stageFile);
      });
    });
    return raw;
  } catch (e) {
    talk.tell('ops.json could not be read: $e');
    return lastAppliedRaw;
  }
}

/// Handles a newly written file without mis-attaching `.ui.js` cards or Vism panels.
void handleAgentNewFile(
  WorkspaceController ws,
  AcpChatSession talk,
  bool hasLayer,
  String file,
) {
  if (file.endsWith('.ui.js') || file.endsWith('.way')) {
    reloadAgentShelves(ws);
    return;
  }
  if (file.contains('/panels/') && file.endsWith('.js')) {
    openVismPanelInDock(ws, path: file);
    ws.reread();
    return;
  }
  if (hasLayer) putAgentEffectFile(ws, talk, file);
}

/// Puts a new file the agent wrote on the selected layer, as the Effects shelf puts an empty one.
void putAgentEffectFile(
  WorkspaceController ws,
  AcpChatSession talk,
  String file,
) {
  final isPack = file.endsWith('/vism.json') || file == 'vism.json';
  if (!isPack && !_agentEffectExtRe.hasMatch(file)) return;
  putEffectFile(
    ws,
    file,
    expression: !isPack && (file.endsWith('.js') || file.endsWith('.css')),
    told: (why) {
      if (why.isNotEmpty) {
        talk.tell(
          '${file.split('/').last} was not put on the layer: ${why.trim()}',
        );
      }
    },
  );
}

/// Has the engine read a file the agent wrote, including `.ui.js` cards and Vism panels.
void reloadAgentCodeFile(
  WorkspaceController ws,
  AcpChatSession talk,
  String file,
) {
  if (file.endsWith('.ui.js') ||
      file.endsWith('.way') ||
      (file.contains('/panels/') && file.endsWith('.js'))) {
    reloadAgentShelves(ws);
    return;
  }
  if (!_agentEffectExtRe.hasMatch(file)) return;
  readCodeFile(ws, file, (done, why) {
    if (!done) {
      talk.tell('${file.split('/').last} does not run: ${why.trim()}');
    }
    ws.reread();
  });
}
