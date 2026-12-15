// MCP scene inspection, frame rendering, card readout, and reference analysis tools.
part of 'motolii_mcp_bridge.dart';

extension _McpSceneTools on MotoliiMcpBridge {
  Future<Map<String, Object?>> _toolGetScene(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    final wantPreview = args['preview'] == true;
    final rawAt = args['at'];
    final atArg = (rawAt is num && rawAt.isFinite) ? rawAt.toDouble() : null;
    final (frames, scene, liveNow) = await _serialized(() async {
      final cur = _liveEngine(ws);
      if (cur == null) {
        return (
          <({double at, String path, String data, String mimeType})>[],
          <Object?, Object?>{},
          null,
        );
      }
      final fpsNow = ws.composition.frameRate > 0
          ? ws.composition.frameRate
          : 60;
      final origFrame = ws.frame;
      final origSec = origFrame / fpsNow;
      final needSeek = atArg != null && (atArg - origSec).abs() > 1e-6;
      try {
        if (needSeek) {
          ws.frame = (atArg * fpsNow).round();
          cur.at(atArg);
          if (!wantPreview) {
            await cur.answered(cur.later('snapshot_check'));
          }
        }
        final captured = wantPreview
            ? (await _captureFrames(
                ws,
                [atArg],
                'scene',
                restorePlayhead: false,
                encodeBase64: includeImages,
              )).nonNulls.toList()
            : <({double at, String path, String data, String mimeType})>[];
        final decoded = jsonDecode(customPanelCtxJson(ws, const {})) as Map;
        return (captured, decoded, _liveEngine(ws));
      } finally {
        if (needSeek && identical(ws.inside, cur) && !cur.isClosed) {
          ws.frame = origFrame;
          cur.at(origSec);
          ws.reread();
        }
      }
    });
    if (liveNow == null) {
      return MotoliiMcpBridge._text('No open Motolii project.', isError: true);
    }
    final fps = ws.composition.frameRate > 0 ? ws.composition.frameRate : 60;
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
      'hasAudio': sceneHasAudio(ws),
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
      final times = <double?>[];
      if (args['times'] is List) {
        for (final t in (args['times'] as List).take(4)) {
          if (t is num && t.isFinite) times.add(t.toDouble());
        }
      }
      if (times.isEmpty) {
        final rawAt = args['at'];
        times.add((rawAt is num && rawAt.isFinite) ? rawAt.toDouble() : null);
      }
      final frames = (await _captureFrames(
        ws,
        times,
        'frame',
        restorePlayhead: true,
        encodeBase64: includeImages,
      )).nonNulls.toList();
      if (frames.isEmpty) {
        return MotoliiMcpBridge._text(
          'Failed to render stage frame.',
          isError: true,
        );
      }
      _emitVisual(
        tool: 'render_frame',
        title: 'Stage @ ${frames.first.at.toStringAsFixed(2)}s',
        badge: 'FRAME',
        path: frames.first.path,
      );
      return {
        'content': [
          {
            'type': 'text',
            'text': jsonEncode({
              'ok': true,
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
          if (includeImages)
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
        if (codeOfCard(ws, id, c.name, [for (final p in c.params) p.id])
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

  NormalizedCrop? _parseNormalizedCrop(Object? raw) {
    if (raw is! List || raw.length < 4) return null;
    final vals = <double>[];
    for (var i = 0; i < 4; i++) {
      final v = raw[i];
      if (v is! num || !v.isFinite) return null;
      vals.add(v.toDouble());
    }
    return (x: vals[0], y: vals[1], w: vals[2], h: vals[3]);
  }

  Future<Map<String, Object?>> _analyzeVideoReference(
    String refPath,
    String refUrl,
    Map<String, Object?> args,
  ) async {
    final fromSec = args['from'] is num
        ? (args['from'] as num).toDouble()
        : 0.0;
    final durSec = args['duration'] is num
        ? (args['duration'] as num).toDouble()
        : 4.0;
    final fps = args['fps'] is num ? (args['fps'] as num).toDouble() : null;
    final crop = _parseNormalizedCrop(args['crop']);

    final extracted = await extractReferenceVideoAssets(
      localPath: refPath.isNotEmpty ? refPath : null,
      url: refPath.isEmpty && refUrl.isNotEmpty ? refUrl : null,
      cacheDir: '${ownFolder()}/references',
      fromSec: fromSec,
      durationSec: durSec,
      requestedFps: fps,
      crop: crop,
    );
    if (extracted.data == null) {
      return MotoliiMcpBridge._text(
        extracted.error ?? 'Failed to analyze video reference.',
        isError: true,
      );
    }
    final analysis = await analyzeExtractedVideoReference(extracted.data!);
    final swatches = [
      for (final s in (analysis.still?.palette ?? const []).take(6)) s.argb,
    ];
    _emitVisual(
      tool: 'analyze_reference',
      title:
          'Video ${analysis.video.fromSec.toStringAsFixed(1)}s · '
          '${analysis.video.sampledFps}fps · ${analysis.detectedCadence}',
      badge: 'VID',
      path: analysis.video.contactSheetPath,
      swatches: swatches,
    );
    if (analysis.video.diffSheetPath.isNotEmpty) {
      _emitVisual(
        tool: 'analyze_reference',
        title: 'Temporal Diff & FX Spikes',
        badge: 'DIFF',
        path: analysis.video.diffSheetPath,
        swatches: swatches,
      );
    }
    final wantImg = includeImages || supportsVision;
    final contactImg = wantImg
        ? (await downscalePngForVision(
                analysis.video.contactSheetPath,
                maxWidth: 1024,
              ) ??
              readBase64Image(analysis.video.contactSheetPath))
        : null;
    final diffImg = wantImg && analysis.video.diffSheetPath.isNotEmpty
        ? (await downscalePngForVision(
                analysis.video.diffSheetPath,
                maxWidth: 1024,
              ) ??
              readBase64Image(analysis.video.diffSheetPath))
        : null;
    return {
      'content': [
        {
          'type': 'text',
          'text': const JsonEncoder.withIndent('  ').convert({
            'ok': true,
            ...analysis.toJson(),
            'summary': analysis.toPromptSummary(),
          }),
        },
        if (contactImg != null)
          {
            'type': 'image',
            'data': contactImg.data,
            'mimeType': contactImg.mimeType,
          },
        if (diffImg != null)
          {'type': 'image', 'data': diffImg.data, 'mimeType': diffImg.mimeType},
      ],
    };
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
    if ((refPath.isNotEmpty && isReferenceVideoPath(refPath)) ||
        (refPath.isEmpty && refUrl.isNotEmpty && isReferenceVideoUrl(refUrl))) {
      return _analyzeVideoReference(refPath, refUrl, args);
    }
    String? resolvedUrl;
    if (refPath.isEmpty && refUrl.isNotEmpty) {
      final intake = await fetchReferenceFromUrl(
        refUrl,
        '${ownFolder()}/references',
      );
      if (intake.imagePaths.isEmpty) {
        return MotoliiMcpBridge._text(
          intake.error ?? 'Failed to fetch reference from $refUrl.',
          isError: true,
        );
      }
      refPath = intake.imagePaths.first;
      resolvedUrl = intake.resolvedUrl ?? refUrl;
    }
    if (refPath.isEmpty) {
      return MotoliiMcpBridge._text(
        'Provide either "path" or "url".',
        isError: true,
      );
    }
    final analysis = await analyzeReferenceImage(
      refPath,
      sourceUrl: resolvedUrl ?? (refUrl.isNotEmpty ? refUrl : null),
    );
    if (analysis == null) {
      return MotoliiMcpBridge._text(
        'Could not decode reference image at "$refPath".',
        isError: true,
      );
    }
    final preview = includeImages
        ? (await downscalePngForVision(refPath, maxWidth: 800) ??
              readBase64Image(refPath))
        : null;
    _emitVisual(
      tool: 'analyze_reference',
      title:
          '${refPath.split('/').last} · ${analysis.theme} · ${analysis.focusZone}',
      badge: 'REF',
      path: refPath,
      swatches: [for (final s in analysis.palette.take(6)) s.argb],
    );
    return {
      'content': [
        {
          'type': 'text',
          'text': const JsonEncoder.withIndent('  ').convert({
            'ok': true,
            ...analysis.toJson(),
            'summary': analysis.toPromptSummary(),
          }),
        },
        if (preview != null)
          {'type': 'image', 'data': preview.data, 'mimeType': preview.mimeType},
      ],
    };
  }
}
