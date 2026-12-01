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
      ({String path, String data, String mimeType})? filmstrip;
      String? onionPathOut;
      double? movingAreaPct;
      final orbitTargets = _inPlaceTransformLayers(parsed);
      final sampledCenters = <int, List<(double, double)>>{};
      final fpsNow = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
      final playheadSec = ws.frame / fpsNow;
      final delayedHiddenNames = <String>[];
      void scanHiddenAtPlayhead(PanelOp o) {
        if (o.op == 'add') {
          final opKeys = [
            for (final k in o.keys)
              if (k.name == 'opacity') k,
          ]..sort((a, b) => a.at.compareTo(b.at));
          if (opKeys.isNotEmpty &&
              opKeys.first.value <= 0.001 &&
              opKeys.first.at > playheadSec + 0.05) {
            delayedHiddenNames.add(
              o.name.isNotEmpty ? o.name : (o.sayMap['name'] ?? o.kind),
            );
          }
        }
        for (final c in o.children) {
          scanHiddenAtPlayhead(c);
        }
      }

      for (final o in parsed) {
        scanHiddenAtPlayhead(o);
      }
      if (wantPreview) {
        final times = <double?>[];
        var autoStrip = false;
        List<double>? autoOnionTimes;
        if (args['previewTimes'] is List) {
          for (final t in (args['previewTimes'] as List).take(4)) {
            if (t is num && t.isFinite) times.add(t.toDouble());
          }
        }
        if (times.isEmpty && args['previewAt'] is num) {
          final at = (args['previewAt'] as num).toDouble();
          if (at.isFinite) times.add(at);
        }
        if (times.isEmpty) {
          // Fast default: capture only the current frame as a local PNG for
          // the ACP panel; build multi-frame 2x2 + onion-skin sheets only
          // when `filmstrip: true` is explicitly requested.
          final wantStrip = args['filmstrip'] == true;
          final autoTimes = wantStrip ? inferAutoFilmstripTimes(parsed) : null;
          if (autoTimes != null && autoTimes.length >= 2) {
            final t0 = autoTimes.first;
            final tEnd = autoTimes.last;
            final onionSpan =
                (autoTimes.length >= 4 && autoTimes[2] > t0 + 0.05)
                ? (autoTimes[2] - t0) / 0.52
                : math.max(0.2, tEnd - t0);
            autoOnionTimes = [
              for (var i = 0; i < 5; i++)
                ((t0 + onionSpan * (i / 4.0)) * 1000).round() / 1000.0,
            ];
            final firstPreview = playheadSec < t0 - 0.05
                ? playheadSec
                : autoTimes[0];
            times.addAll([firstPreview, autoTimes[1], autoTimes.last]);
            autoStrip = true;
          } else {
            times.add(null);
          }
        }
        final uniqueTimes = <double?>[];
        int indexFor(double? t) {
          for (var i = 0; i < uniqueTimes.length; i++) {
            final u = uniqueTimes[i];
            if (u == null && t == null) return i;
            if (u != null && t != null && (u - t).abs() < 0.002) return i;
          }
          uniqueTimes.add(t);
          return uniqueTimes.length - 1;
        }

        final mainIdx = [for (final t in times) indexFor(t)];
        final onionIdx = autoOnionTimes != null
            ? [for (final t in autoOnionTimes) indexFor(t)]
            : const <int>[];
        final willStitch =
            (autoStrip || args['filmstrip'] == true) && times.length >= 2;
        final captured = await _captureFrames(
          ws,
          uniqueTimes,
          'apply',
          restorePlayhead: autoStrip,
          encodeBase64: includeImages && !willStitch,
          trackCenters: orbitTargets,
          outCenters: sampledCenters,
        );
        frames = [
          for (final idx in mainIdx)
            if (idx < captured.length && captured[idx] != null) captured[idx]!,
        ];
        final onionFrames = [
          for (final idx in onionIdx)
            if (idx < captured.length && captured[idx] != null) captured[idx]!,
        ];

        final stitch =
            (autoStrip || args['filmstrip'] == true) && frames.length >= 2;
        if (stitch) {
          final dir = '${ownFolder()}/programs/agent/_mcp';
          final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
          ({String path, String label})? extraTile;
          if (onionFrames.length >= 3) {
            final madeOnion = await composeOnionSkinWithMetrics([
              for (final f in onionFrames) (at: f.at, path: f.path),
            ], '$dir/apply_onion_$stamp.png');
            if (madeOnion != null) {
              onionPathOut = madeOnion.path;
              movingAreaPct = madeOnion.movingAreaPct;
              extraTile = (
                path: madeOnion.path,
                label:
                    'ONION ${onionFrames.first.at.toStringAsFixed(2)}–${onionFrames.last.at.toStringAsFixed(2)}s (${onionFrames.length}f)',
              );
            }
          }
          final stripPath = '$dir/apply_strip_$stamp.png';
          final composed = await composeFilmstripPng(
            [for (final f in frames) (at: f.at, path: f.path)],
            stripPath,
            extraTile: extraTile,
          );
          if (composed != null) {
            final img = readBase64Image(composed);
            if (img != null) {
              filmstrip = (
                path: composed,
                data: img.data,
                mimeType: img.mimeType,
              );
            }
          }
        }
      } else if (ok && identical(ws.inside, cur) && !cur.isClosed) {
        cur.takeSnapshots(3);
      }
      if (!identical(ws.inside, cur) || cur.isClosed) {
        return MotoliiMcpBridge._text(
          'Project closed while applying ops.',
          isError: true,
        );
      }
      // Enrich newly created layers with their live rendered stage-unit `rect`s
      // and run deterministic motion/bounds verification warnings.
      final pt = cur.point;
      final halfW = pt > 0 ? WorkspaceController.comp.width / (2 * pt) : 0.0;
      final halfH = pt > 0 ? WorkspaceController.comp.height / (2 * pt) : 0.0;
      final allWarnings = [
        ...res.warnings,
        if (delayedHiddenNames.isNotEmpty)
          'Playhead is at ${playheadSec.toStringAsFixed(2)}s where newly added layer(s) '
              '(${delayedHiddenNames.take(4).join(", ")}) are invisible (opacity=0 fade-in starts later) — '
              'avoid lazy delayed opacity fade-ins on static frames; keep them visible at ${playheadSec.toStringAsFixed(2)}s or use native text/shape path `trim` (1->0) / `split` + `stagger`.',
      ];
      final isEditOnly = parsed.every(
        (o) =>
            o.op != 'add' &&
            o.op != 'group' &&
            o.op != 'import_svg' &&
            o.op != 'create',
      );
      final orbitDrifts = <Map<String, Object?>>[];
      for (final entry in sampledCenters.entries) {
        final pts = entry.value;
        if (pts.length < 2) continue;
        final base = pts.first;
        var maxDist = 0.0;
        for (var i = 1; i < pts.length; i++) {
          final dx = pts[i].$1 - base.$1;
          final dy = pts[i].$2 - base.$2;
          final d = math.sqrt(dx * dx + dy * dy);
          if (d > maxDist) maxDist = d;
        }
        if (maxDist > 0.08) {
          final layerName =
              ws.layers.where((l) => l.id == entry.key).firstOrNull?.name ??
              'Layer ${entry.key}';
          final rounded = (maxDist * 1000).round() / 1000.0;
          orbitDrifts.add({
            'layer': entry.key,
            'name': layerName,
            'drift': rounded,
          });
          allWarnings.add(
            'Orbit drift detected on layer ${entry.key} ("$layerName"): visual center drifted by $rounded stage units during rotate/scale without x/y keys — pivot is off-center; fix pivot/anchor before rotating.',
          );
        }
      }
      if (movingAreaPct != null) {
        if (movingAreaPct < 0.05) {
          allWarnings.add(
            'Motion check: 0% of stage pixels moved across the sampled span — check keyframe timestamps, opacity, or layer visibility.',
          );
        } else if (isEditOnly && movingAreaPct > 55.0) {
          allWarnings.add(
            'Motion check: ${movingAreaPct.toStringAsFixed(1)}% of stage pixels moved during an edit-only pass — verify static backgrounds/frames were not accidentally animated.',
          );
        }
      }
      final motionMetrics = (movingAreaPct != null || orbitDrifts.isNotEmpty)
          ? <String, Object?>{
              if (movingAreaPct != null)
                'movingAreaPct': (movingAreaPct * 100).round() / 100.0,
              if (orbitDrifts.isNotEmpty) 'orbitDrift': orbitDrifts,
            }
          : null;
      final createdIds = <int>{
        for (final c in res.created)
          if (c['id'] case final int id) id,
      };
      final existingHeroBoxes = <({int id, String name, Map<String, int> px})>[
        for (final l in ws.layers)
          if (!createdIds.contains(l.id) &&
              (cur.word(l.id, 'kind') == 'text' ||
                  (cur.word(l.id, 'kind') == 'shape' &&
                      cur.word(l.id, 'shape') != 'null')))
            if (layerPxRect(ws, l.id) case final px?)
              if (px['w']! < WorkspaceController.comp.width * 0.85 ||
                  px['h']! < WorkspaceController.comp.height * 0.85)
                (id: l.id, name: l.name, px: px),
      ];
      final createdWithRects = <Map<String, Object?>>[];
      for (final c in res.created) {
        Map<String, double>? rect;
        Map<String, int>? pxRect;
        if (c['id'] case final int id when c['kind'] != 'group') {
          rect = layerStageRect(ws, id);
          pxRect = layerPxRect(ws, id);
          if (rect != null && halfW > 0 && halfH > 0) {
            final l = rect['left']!;
            final r = rect['right']!;
            final b = rect['bottom']!;
            final t = rect['top']!;
            if (l < -halfW - 0.02 ||
                r > halfW + 0.02 ||
                b < -halfH - 0.02 ||
                t > halfH + 0.02) {
              allWarnings.add(
                'Layer $id ("${c['name']}") extends outside frame '
                '([$l..$r, $b..$t] vs frame [${(-halfW).toStringAsFixed(2)}..${halfW.toStringAsFixed(2)}, '
                '${(-halfH).toStringAsFixed(2)}..${halfH.toStringAsFixed(2)}]) — '
                'use anchor_x:-1 (left-pin) / anchor_x:1 (right-pin) or adjust x/y/scale.',
              );
            }
          }
          // Flag opaque newly added layers that cover >=35% of an existing text/hero layer.
          if (pxRect != null &&
              cur.word(id, 'fill').trim() != 'none' &&
              (pxRect['w']! < WorkspaceController.comp.width * 0.85 ||
                  pxRect['h']! < WorkspaceController.comp.height * 0.85)) {
            final newIdx = ws.layers.indexWhere((l) => l.id == id);
            for (final hero in existingHeroBoxes) {
              final heroIdx = ws.layers.indexWhere((l) => l.id == hero.id);
              if (newIdx < 0 || heroIdx < 0 || newIdx > heroIdx) continue;
              final ix0 = math.max(pxRect['x']!, hero.px['x']!);
              final iy0 = math.max(pxRect['y']!, hero.px['y']!);
              final ix1 = math.min(pxRect['right']!, hero.px['right']!);
              final iy1 = math.min(pxRect['bottom']!, hero.px['bottom']!);
              if (ix1 > ix0 && iy1 > iy0) {
                final inter = (ix1 - ix0) * (iy1 - iy0);
                final heroArea = math.max(1, hero.px['w']! * hero.px['h']!);
                final pct = (inter / heroArea * 100).round();
                if (pct >= 35) {
                  allWarnings.add(
                    'Overlap: new layer $id ("${c['name']}") covers $pct% of existing layer ${hero.id} ("${hero.name}") in px '
                    '([${pxRect['x']},${pxRect['y']} ${pxRect['w']}x${pxRect['h']}] vs [${hero.px['x']},${hero.px['y']} ${hero.px['w']}x${hero.px['h']}]) — '
                    'move it into clear margin or place it behind layer ${hero.id}.',
                  );
                }
              }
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
        if (allWarnings.isNotEmpty) 'warnings': allWarnings,
        if (filmstrip != null) 'filmstripPath': filmstrip.path,
        'onionSkinPath': ?onionPathOut,
        'motionMetrics': ?motionMetrics,
        if (frames.isNotEmpty)
          'previewTimes': [
            for (final f in frames) double.parse(f.at.toStringAsFixed(3)),
          ],
        if (frames.isNotEmpty) 'previewPaths': [for (final f in frames) f.path],
        if (ok && sceneSpatialGrid(ws).isNotEmpty)
          'spatialGrid': sceneSpatialGrid(ws),
        'layerCount': ws.layers.length,
        'selected': ws.many.isNotEmpty ? ws.many.toList() : [?ws.selected],
        'frame': ws.frame,
      });
      if (ok) {
        if (filmstrip != null) {
          _emitVisual(
            tool: 'apply_ops',
            title: notice.isNotEmpty ? notice : '2×2 motion sheet',
            badge: onionPathOut != null ? '2×2 + ONION' : '2×2 SHEET',
            path: filmstrip.path,
          );
        } else if (frames.isNotEmpty) {
          _emitVisual(
            tool: 'apply_ops',
            title: notice.isNotEmpty
                ? notice
                : 'Stage @ ${frames.first.at.toStringAsFixed(2)}s',
            badge: 'STAGE',
            path: frames.first.path,
          );
        }
      }
      return {
        if (!ok) 'isError': true,
        'content': [
          {'type': 'text', 'text': payload},
          if (includeImages && filmstrip != null)
            {
              'type': 'image',
              'data': filmstrip.data,
              'mimeType': filmstrip.mimeType,
            }
          else if (includeImages)
            for (final f in frames)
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
        final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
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
