// MCP scene inspection, frame rendering, card readout, and reference analysis tools.
part of 'motolii_mcp_bridge.dart';

extension _McpSceneTools on MotoliiMcpBridge {
  Future<Map<String, Object?>> _toolGetScene(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    // Fast by default: return live JSON + spatial ASCII grid in 0ms; capture
    // a stage PNG only when `preview: true` is explicitly requested.
    final wantPreview = args['preview'] == true;
    final rawAt = args['at'];
    final atArg = (rawAt is num && rawAt.isFinite) ? rawAt.toDouble() : null;
    final (frames, scene, spatial, liveNow) = await _serialized(() async {
      final cur = _liveEngine(ws);
      if (cur == null) {
        return (
          <({double at, String path, String data, String mimeType})>[],
          <Object?, Object?>{},
          '',
          null,
        );
      }
      final captured = wantPreview
          ? (await _captureFrames(
              ws,
              [atArg],
              'scene',
              restorePlayhead: true,
              encodeBase64: includeImages,
            )).nonNulls.toList()
          : <({double at, String path, String data, String mimeType})>[];
      final decoded = jsonDecode(customPanelCtxJson(ws, const {})) as Map;
      final grid = sceneSpatialGrid(ws);
      return (captured, decoded, grid, _liveEngine(ws));
    });
    if (liveNow == null) {
      return MotoliiMcpBridge._text('No open Motolii project.', isError: true);
    }
    if (spatial.isNotEmpty) scene['spatialGrid'] = spatial;
    final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
    final (workFrom, workTo) = ws.work;
    scene['stackOrder'] = 'layers[0] is FRONT-MOST (top of timeline / foreground); last layer is BACK-MOST (bottom of timeline / behind hero).';
    scene['situation'] = {
      'playing': ws.playing,
      'workArea': workTo > workFrom ? [workFrom, workTo] : null,
      'selectedInOrder': ws.manyInOrder,
      'selectedKeys': [
        for (final k in ws.keys)
          {
            'layer': k.layer,
            'frame': k.frame,
            'at': k.frame / fps,
            if (k.property != null) 'property': k.property,
          },
      ],
      'selectedStretches': [
        for (final s in ws.stretches)
          {
            'layer': s.layer,
            'name': s.name,
            'from': s.from / fps,
            'to': s.to / fps,
          },
      ],
      'isolatedGroup': ws.isolatedGroup,
      'hasAudio': ws.layers.any(
        (l) => l.kind.name == 'audio' || isSoundLayer(liveNow, l.id),
      ),
      'hasCamera': ws.layers.any((l) => l.kind.name == 'camera'),
    };
    scene['paths'] = {
      'document': ws.document,
      'documentFolder': ws.documentFolder,
      'ownFolder': ownFolder(),
      'shelvesFolder': shelvesFolder(),
      'hostTypes': '${shelvesFolder()}/motolii-host.d.ts',
      'uiTypes': '${shelvesFolder()}/motolii-ui.d.ts',
      if (frames.isNotEmpty) 'previewPng': frames.first.path,
    };
    if (frames.isNotEmpty) {
      _emitVisual(
        tool: 'get_scene',
        title: 'Stage @ ${frames.first.at.toStringAsFixed(2)}s',
        badge: 'SCENE',
        path: frames.first.path,
      );
    }
    return {
      'content': [
        {
          'type': 'text',
          'text': const JsonEncoder.withIndent('  ').convert(scene),
        },
        if (includeImages)
          for (final f in frames)
            if (f.data.isNotEmpty)
              {'type': 'image', 'data': f.data, 'mimeType': f.mimeType},
      ],
    };
  }

  Future<Map<String, Object?>> _toolRenderFrame(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    return _serialized(() async {
      if (_liveEngine(ws) == null) {
        return MotoliiMcpBridge._text(
          'No open Motolii project.',
          isError: true,
        );
      }
      final wantOnion = args['onion'] == true;
      final times = <double?>[];
      if (args['times'] is List) {
        final maxN = wantOnion ? 8 : 4;
        for (final t in (args['times'] as List).take(maxN)) {
          if (t is num && t.isFinite) times.add(t.toDouble());
        }
      }
      if (times.isEmpty && wantOnion) {
        final tFrom = (args['from'] is num && (args['from'] as num).isFinite)
            ? (args['from'] as num).toDouble()
            : 0.0;
        final tTo = (args['to'] is num && (args['to'] as num).isFinite)
            ? (args['to'] as num).toDouble()
            : tFrom + 1.0;
        final rawSteps = args['steps'];
        final steps =
            (rawSteps is num && rawSteps.isFinite ? rawSteps.toInt() : 6).clamp(
              3,
              8,
            );
        final span = math.max(0.05, tTo - tFrom);
        for (var i = 0; i < steps; i++) {
          times.add(tFrom + span * (i / (steps - 1)));
        }
      }
      if (times.isEmpty) {
        final rawAt = args['at'];
        times.add((rawAt is num && rawAt.isFinite) ? rawAt.toDouble() : null);
      }
      final willCompose =
          (wantOnion && times.length >= 2) ||
          (!wantOnion && args['filmstrip'] == true && times.length >= 2);
      final captured = (await _captureFrames(
        ws,
        times,
        'frame',
        restorePlayhead: true,
        encodeBase64: includeImages && !willCompose,
      )).nonNulls.toList();
      if (captured.isEmpty) {
        return MotoliiMcpBridge._text(
          'Failed to render stage frame.',
          isError: true,
        );
      }
      final frames = captured;
      final wantStripResolved =
          !wantOnion && args['filmstrip'] == true && frames.length >= 2;
      ({String path, String data, String mimeType})? composedImg;
      String? composedKey;
      if (wantOnion && frames.length >= 2) {
        final dir = '${ownFolder()}/programs/agent/_mcp';
        final onionPath =
            '$dir/onion_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.png';
        final made = await composeOnionSkinPng(
          [for (final f in frames) (at: f.at, path: f.path)],
          onionPath,
          width: 640,
          height: 360,
        );
        if (made != null) {
          final img = includeImages ? readBase64Image(made) : null;
          composedImg = (
            path: made,
            data: img?.data ?? '',
            mimeType: img?.mimeType ?? 'image/png',
          );
          composedKey = 'onionSkinPath';
        }
      } else if (wantStripResolved) {
        final dir = '${ownFolder()}/programs/agent/_mcp';
        final stripPath =
            '$dir/strip_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.png';
        final made = await composeFilmstripPng([
          for (final f in frames) (at: f.at, path: f.path),
        ], stripPath);
        if (made != null) {
          final img = includeImages ? readBase64Image(made) : null;
          composedImg = (
            path: made,
            data: img?.data ?? '',
            mimeType: img?.mimeType ?? 'image/png',
          );
          composedKey = 'filmstripPath';
        }
      }
      if (composedImg != null) {
        _emitVisual(
          tool: 'render_frame',
          title: wantOnion ? 'Onion-skin trajectory' : 'Frame filmstrip',
          badge: wantOnion ? 'ONION' : 'STRIP',
          path: composedImg.path,
        );
      } else if (frames.isNotEmpty) {
        _emitVisual(
          tool: 'render_frame',
          title: 'Stage @ ${frames.first.at.toStringAsFixed(2)}s',
          badge: 'FRAME',
          path: frames.first.path,
        );
      }
      return {
        'content': [
          {
            'type': 'text',
            'text': jsonEncode({
              'ok': true,
              if (composedImg != null && composedKey != null)
                composedKey: composedImg.path,
              'frames': [
                for (final f in frames)
                  {
                    'time': double.parse(f.at.toStringAsFixed(3)),
                    'path': f.path,
                  },
              ],
              'frame': ws.frame,
            }),
          },
          if (includeImages &&
              composedImg != null &&
              composedImg.data.isNotEmpty)
            {
              'type': 'image',
              'data': composedImg.data,
              'mimeType': composedImg.mimeType,
            }
          else if (includeImages)
            for (final f in frames)
              if (f.data.isNotEmpty)
                {'type': 'image', 'data': f.data, 'mimeType': f.mimeType},
        ],
      };
    });
  }

  Future<Map<String, Object?>> _toolReadLayerCards(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    final id = (args['layer'] is num)
        ? (args['layer'] as num).toInt()
        : ws.selected;
    if (id == null) {
      return MotoliiMcpBridge._text(
        'No layer selected and no layer ID given.',
        isError: true,
      );
    }
    final cards = valueCards(ws, id) ?? const [];
    final codeFiles = <Map<String, String>>[
      for (final c in cards)
        if (EffectCode.ofCard(ws, id, c.name, [for (final p in c.params) p.id])
            case final code?)
          {'card': c.name, 'file': code.word, 'slot': code.slot},
    ];
    return MotoliiMcpBridge._text(
      const JsonEncoder.withIndent('  ').convert({
        'layer': id,
        'values': cardValueLines(ws, id),
        'codeFiles': codeFiles,
      }),
    );
  }

  Future<Map<String, Object?>> _toolAnalyzeReference(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    var refPath = '${args['path'] ?? ''}'.trim();
    final refUrl = '${args['url'] ?? ''}'.trim();
    if (refPath.isNotEmpty) {
      final safePath = resolveAgentWorkspacePath(refPath, _workspaceCwd(ws), [
        ownFolder(),
        shelvesFolder(),
      ]);
      if (safePath == null) {
        return MotoliiMcpBridge._text(
          'Reference path "$refPath" is outside allowed workspace folders.',
          isError: true,
        );
      }
      refPath = safePath;
    }
    String? resolvedUrl;
    ReferenceIntakeResult? intake;
    if (refPath.isEmpty && refUrl.isNotEmpty) {
      intake = await fetchReferenceFromUrl(refUrl, '${ownFolder()}/references');
      if (intake.imagePaths.isEmpty && intake.notePath == null) {
        return MotoliiMcpBridge._text(
          intake.error ?? 'Failed to fetch reference from $refUrl.',
          isError: true,
        );
      }
      if (intake.imagePaths.isNotEmpty) refPath = intake.imagePaths.first;
      resolvedUrl = intake.resolvedUrl ?? refUrl;
    }
    if (refPath.isEmpty && intake?.notePath == null) {
      return MotoliiMcpBridge._text(
        'Provide either "path" or "url".',
        isError: true,
      );
    }
    final analysis = refPath.isNotEmpty
        ? await analyzeReferenceImage(
            refPath,
            sourceUrl: resolvedUrl ?? (refUrl.isNotEmpty ? refUrl : null),
          )
        : null;
    final noteText = intake?.notePath != null
        ? readTextIfThere(intake!.notePath!)
        : null;
    if (analysis == null && (noteText == null || noteText.isEmpty)) {
      return MotoliiMcpBridge._text(
        'Could not decode reference image at "$refPath".',
        isError: true,
      );
    }
    final preview = (analysis != null && includeImages)
        ? (await downscalePngForVision(refPath, maxWidth: 800) ??
              readBase64Image(refPath))
        : null;
    if (analysis != null) {
      _emitVisual(
        tool: 'analyze_reference',
        title:
            '${refPath.split('/').last} · ${analysis.theme} · ${analysis.focusZone}',
        badge: 'REF',
        path: refPath,
        swatches: [for (final s in analysis.palette.take(6)) s.argb],
      );
    }
    return {
      'content': [
        {
          'type': 'text',
          'text': const JsonEncoder.withIndent('  ').convert({
            'ok': true,
            if (analysis != null) ...analysis.toJson(),
            if (analysis != null) 'summary': analysis.toPromptSummary(),
            if (intake?.detectedKind != null)
              'detectedKind': intake!.detectedKind,
            if (intake?.notePath != null) 'notePath': intake!.notePath,
            if (intake != null && intake.imagePaths.length > 1)
              'allImagePaths': intake.imagePaths,
            if (intake != null && intake.linkedUrls.isNotEmpty)
              'linkedUrls': intake.linkedUrls,
            if (noteText != null && noteText.isNotEmpty)
              'referenceNote': noteText,
          }),
        },
        if (preview != null)
          {'type': 'image', 'data': preview.data, 'mimeType': preview.mimeType},
      ],
    };
  }
}
