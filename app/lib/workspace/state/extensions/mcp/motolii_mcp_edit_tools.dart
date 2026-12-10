// MCP atomic document edits (apply_ops), file hot-reload, panel docking, and export tools.
part of 'motolii_mcp_bridge.dart';

extension _McpEditTools on MotoliiMcpBridge {
  Future<Map<String, Object?>> _toolApplyOps(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    if (readOnlyMode) {
      return MotoliiMcpBridge._text(
        'Talk mode is active (read-only). Reply concisely with your suggestion first; the user can switch to Edit mode when ready to apply changes.',
        isError: true,
      );
    }
    return _serialized(() async {
      final cur = _liveEngine(ws);
      if (cur == null) {
        return MotoliiMcpBridge._text(
          'No open Motolii project.',
          isError: true,
        );
      }
      final rawOps = args['ops'];
      if (rawOps is! List) {
        return MotoliiMcpBridge._text(
          '"ops" must be a JSON array.',
          isError: true,
        );
      }
      final parsed = <PanelOp>[];
      for (var i = 0; i < rawOps.length; i++) {
        final op = PanelOp.fromJson(rawOps[i]);
        if (op == null) {
          return MotoliiMcpBridge._text(
            'Invalid op at ops[$i]: each entry must be an object with a valid "op" or shorthand fields.',
            isError: true,
          );
        }
        parsed.add(op);
      }
      if (parsed.isEmpty) {
        return MotoliiMcpBridge._text(
          'No valid ops found in array.',
          isError: true,
        );
      }
      // Protect existing user composition from accidental full-scene wipes
      // (e.g. when applying a reference image and over-eagerly deleting original layers).
      final existingIds = {for (final l in ws.layers) l.id};
      if (existingIds.length >= 2 && args['allowReplaceScene'] != true) {
        final removedExisting = <int>{};
        for (final o in parsed) {
          if (o.op != 'remove' && !(o.op == 'later' && o.name == 'remove')) {
            continue;
          }
          if (existingIds.contains(o.layer)) {
            removedExisting.add(o.layer);
          }
          for (final id in o.layers) {
            if (existingIds.contains(id)) removedExisting.add(id);
          }
        }
        if (removedExisting.length >= 2 &&
            removedExisting.length * 2 >= existingIds.length) {
          return MotoliiMcpBridge._text(
            'Refused destructive scene wipe: ops attempt to remove '
            '${removedExisting.length} of ${existingIds.length} existing layers '
            '(ids: ${removedExisting.toList()..sort()}). Preserve the user\'s '
            'existing composition/layers and restyle or enhance them in place '
            'using `op:"update"` and additive accents. Only pass '
            '`allowReplaceScene: true` if the user explicitly asked to erase '
            'and rebuild the entire scene from scratch.',
            isError: true,
          );
        }
      }
      final res = await applyPanelOpsAsync(ws, parsed);
      final ok = res.ok;
      final why = res.error;
      final notice = args['notice']?.toString() ?? '';
      if (ok && notice.isNotEmpty) ws.notice = notice;
      final wantPreview = ok && args['preview'] != false;
      var frames = <({double at, String path, String data, String mimeType})>[];
      if (wantPreview) {
        final times = <double?>[];
        if (args['previewTimes'] is List) {
          for (final t in (args['previewTimes'] as List).take(4)) {
            if (t is num && t.isFinite) times.add(t.toDouble());
          }
        }
        if (times.isEmpty && args['previewAt'] is num) {
          final at = (args['previewAt'] as num).toDouble();
          if (at.isFinite) times.add(at);
        }
        if (times.isEmpty) times.add(null);
        frames = (await _captureFrames(
          ws,
          times,
          'apply',
          encodeBase64: includeImages,
        )).nonNulls.toList();
      } else if (ok && identical(ws.inside, cur) && !cur.isClosed) {
        cur.takeSnapshots(3);
      }
      if (!identical(ws.inside, cur) || cur.isClosed) {
        return MotoliiMcpBridge._text(
          'Project closed while applying ops.',
          isError: true,
        );
      }
      final createdWithRects = <Map<String, Object?>>[];
      for (final c in res.created) {
        Map<String, double>? rect;
        Map<String, int>? pxRect;
        if (c['id'] case final int id when c['kind'] != 'group') {
          if (layerBoundsOf(cur, id) case final box?) {
            rect = box.stageRect;
            if (box.pxRect['w']! > 0 && box.pxRect['h']! > 0) {
              pxRect = box.pxRect;
            }
          }
        }
        createdWithRects.add({...c, 'rect': ?rect, 'pxRect': ?pxRect});
      }
      final payload = jsonEncode({
        'ok': ok,
        if (!ok)
          'error': why.trim().isEmpty
              ? 'Operation refused by engine (undo group rolled back).'
              : why.trim(),
        if (!ok) 'hint': 'Call get_host_reference(topic:"props") for the exact property catalog by layer kind, or put mixed numeric/string fields in `props: {...}`.',
        'applied': ok ? parsed.length : 0,
        if (createdWithRects.isNotEmpty) 'created': createdWithRects,
        if (res.normalized.isNotEmpty) 'normalized': res.normalized,
        if (res.warnings.isNotEmpty) 'warnings': res.warnings,
        if (frames.isNotEmpty)
          'previewTimes': [
            for (final f in frames) double.parse(f.at.toStringAsFixed(3)),
          ],
        if (frames.isNotEmpty) 'previewPaths': [for (final f in frames) f.path],
        'layerCount': ws.layers.length,
        'selected': ws.many.isNotEmpty ? ws.many.toList() : [?ws.selected],
        'frame': ws.frame,
      });
      if (ok && frames.isNotEmpty) {
        _emitVisual(
          tool: 'apply_ops',
          title: notice.isNotEmpty
              ? notice
              : 'Stage @ ${frames.first.at.toStringAsFixed(2)}s',
          badge: 'STAGE',
          path: frames.first.path,
        );
      }
      return {
        if (!ok) 'isError': true,
        'content': [
          {'type': 'text', 'text': payload},
          if (includeImages)
            for (final f in frames)
              if (f.data.isNotEmpty)
                {'type': 'image', 'data': f.data, 'mimeType': f.mimeType},
        ],
      };
    });
  }

  Future<Map<String, Object?>> _toolReloadFile(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    if (readOnlyMode) {
      return MotoliiMcpBridge._text(
        'Blocked in Talk mode (read-only). Switch to Edit mode to reload or apply code files.',
        isError: true,
      );
    }
    final rawPath = '${args['path'] ?? ''}'.trim();
    if (rawPath.isEmpty) {
      return MotoliiMcpBridge._text('Missing "path".', isError: true);
    }
    final path = resolveAgentWorkspacePath(rawPath, _workspaceCwd(ws), [
      ownFolder(),
      shelvesFolder(),
    ]);
    if (path == null) {
      return MotoliiMcpBridge._text(
        'Path "$rawPath" is outside allowed workspace folders.',
        isError: true,
      );
    }
    return _serialized(() async {
      final cur = _liveEngine(ws);
      if (cur == null) {
        return MotoliiMcpBridge._text(
          'No open Motolii project.',
          isError: true,
        );
      }
      invalidateShelfCaches(cur);
      final isPanel =
          path.contains('/panels/') &&
          path.endsWith('.js') &&
          !path.endsWith('.ui.js');
      if (path.endsWith('.ui.js') || isPanel || path.endsWith('.way')) {
        ws.reread();
        String? opened;
        if (isPanel && args['openPanel'] == true) {
          opened = openVismPanelInDock(ws, path: path);
        }
        return MotoliiMcpBridge._text(
          jsonEncode({'ok': true, 'reloaded': path, 'openedPanel': ?opened}),
        );
      }
      final completer = Completer<(bool, String)>();
      readCodeFile(ws, path, (done, why) {
        ws.reread();
        if (!completer.isCompleted) completer.complete((done, why));
      });
      final (ok, why) = await completer.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () => (false, 'Timed out reloading $path'),
      );
      return MotoliiMcpBridge._text(
        jsonEncode({'ok': ok, 'path': path, if (!ok) 'error': why.trim()}),
        isError: !ok,
      );
    });
  }

  Future<Map<String, Object?>> _toolOpenPanel(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    if (readOnlyMode) {
      return MotoliiMcpBridge._text(
        'Blocked in Talk mode (read-only). Switch to Edit mode to open Vism panels.',
        isError: true,
      );
    }
    final opened = openVismPanelInDock(
      ws,
      path: args['path']?.toString(),
      name: args['name']?.toString(),
    );
    if (opened == null) {
      return MotoliiMcpBridge._text(
        'Panel not found. Save a .js panel under ${ownFolder()}/panels/ or ${shelvesFolder()}/panels/.',
        isError: true,
      );
    }
    return MotoliiMcpBridge._text(
      jsonEncode({'ok': true, 'openedPanel': opened}),
    );
  }

  Future<Map<String, Object?>> _toolExportMedia(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    if (readOnlyMode) {
      return MotoliiMcpBridge._text(
        'Blocked in Talk mode (read-only). Switch to Edit mode to export media.',
        isError: true,
      );
    }
    return _serialized(() async {
      final cur = _liveEngine(ws);
      if (cur == null) {
        return MotoliiMcpBridge._text(
          'No open Motolii project.',
          isError: true,
        );
      }
      final mode = '${args['mode'] ?? ''}';
      final rawPath = '${args['path'] ?? ''}'.trim();
      if (rawPath.isEmpty) {
        return MotoliiMcpBridge._text('Missing "path".', isError: true);
      }
      final path = resolveAgentWorkspacePath(rawPath, _workspaceCwd(ws), [
        ownFolder(),
      ]);
      if (path == null) {
        return MotoliiMcpBridge._text(
          'Export path "$rawPath" is outside allowed workspace folders.',
          isError: true,
        );
      }
      if (mode == 'still') {
        final fps = ws.composition.frameRate > 0
            ? ws.composition.frameRate
            : 60;
        final wasSec = ws.frame / fps;
        final rawAt = args['at'];
        final sec = rawAt is num ? rawAt.toDouble() : null;
        if (sec != null && !sec.isFinite) {
          return MotoliiMcpBridge._text(
            'Export timestamp "at" must be finite.',
            isError: true,
          );
        }
        final moved = sec != null;
        if (sec != null) cur.at(sec);
        try {
          final ok = cur.still(path);
          return MotoliiMcpBridge._text(
            jsonEncode({'ok': ok, 'path': path}),
            isError: !ok,
          );
        } finally {
          if (moved && identical(ws.inside, cur) && !cur.isClosed) {
            cur.at(wasSec);
          }
        }
      }
      if (mode == 'pack') {
        final rawName = '${args['name'] ?? 'project'}'.trim();
        final packName = rawName.isEmpty ? 'project' : rawName;
        if (packName == '.' ||
            packName == '..' ||
            packName.contains('..') ||
            RegExp(r'[/\\:\x00]').hasMatch(packName)) {
          return MotoliiMcpBridge._text(
            'Invalid pack name "$rawName": must be a plain filename without path separators.',
            isError: true,
          );
        }
        final count = cur.pack(path, packName);
        return MotoliiMcpBridge._text(
          jsonEncode({'ok': count >= 0, 'folder': path, 'files': count}),
          isError: count < 0,
        );
      }
      return MotoliiMcpBridge._text(
        'Unsupported export mode: $mode',
        isError: true,
      );
    });
  }
}
