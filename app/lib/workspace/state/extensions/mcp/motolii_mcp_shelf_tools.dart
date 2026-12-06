// MCP shelf discovery, tagging, and host TypeScript API reference tools.
part of 'motolii_mcp_bridge.dart';

extension _McpShelfTools on MotoliiMcpBridge {
  Future<Map<String, Object?>> _toolListShelves(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    final kind = '${args['kind'] ?? 'effects'}';
    final query = '${args['query'] ?? ''}'.trim().toLowerCase();
    final similarTo = '${args['similarTo'] ?? ''}'.trim();
    final sampleText = '${args['sampleText'] ?? ''}'.trim();
    final wantPreview = args['preview'] == true;
    final rawLimit = args['limit'];
    final limit = (rawLimit is num && rawLimit.isFinite)
        ? rawLimit.toInt().clamp(1, 200)
        : 40;
    if (kind == 'fonts') {
      final fontRes = await browseFontsForAgent(
        ws,
        query: query,
        similarTo: similarTo,
        sampleText: sampleText,
        limit: limit,
      );
      String? sheetPath;
      ({String data, String mimeType})? sheetImg;
      if (wantPreview && fontRes.items.isNotEmpty) {
        final dir = '${ownFolder()}/mcp_preview';
        makeFolder(dir);
        final dst =
            '$dir/fonts_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.png';
        sheetPath = await composeFontSheetPng(
          ws,
          fontRes.items,
          fontRes.sample,
          dst,
        );
        if (sheetPath != null) {
          try {
            pruneOldestFiles(dir, extension: '.png', keep: 40);
          } catch (_) {}
          _emitVisual(
            tool: 'list_shelves',
            title:
                'Font View (${fontRes.items.take(8).length} faces · "${fontRes.sample}")',
            badge: 'FONTS',
            path: sheetPath,
          );
          if (includeImages || supportsVision) {
            sheetImg =
                await downscalePngForVision(sheetPath, maxWidth: 800) ??
                readBase64Image(sheetPath);
          }
        }
      }
      return {
        'content': [
          {
            'type': 'text',
            'text': jsonEncode({
              'kind': 'fonts',
              'total': fontRes.total,
              'sample': fontRes.sample,
              if (similarTo.isNotEmpty) 'similarTo': similarTo,
              'specimenSheet': ?sheetPath,
              'items': [
                for (final f in fontRes.items)
                  {
                    'family': f.family,
                    'path': f.path,
                    'script': ?f.script,
                    'tags': f.coreTags.toList()..sort(),
                    'userTags': f.userTags.toList()..sort(),
                    'coversSample': f.coversSample,
                  },
              ],
            }),
          },
          if (sheetImg != null)
            {
              'type': 'image',
              'data': sheetImg.data,
              'mimeType': sheetImg.mimeType,
            },
        ],
      };
    }
    final rows = <Map<String, Object?>>[];
    if (kind == 'panels') {
      for (final p in parsePanelList(customPanelListRaw(ws))) {
        rows.add({
          'name': p.name,
          'path': p.path,
          'about': p.about,
          'acts': p.acts,
        });
      }
    } else if (kind == 'recipes') {
      for (final (n, what) in m.createScripts) {
        rows.add({'name': n, 'about': what});
      }
    } else if (kind == 'behaviours') {
      const aboutByName = {
        'oscillator': 'Sine/wave modulator. Add via {"op":"add","kind":"behaviour","file":"oscillator"} then wire `<prop>_by:<id>` on target layer.',
        'noise':
            'Smooth Perlin/simplex noise modulator. Wire via `<prop>_by:<id>`.',
        'random':
            'Per-copy / per-step random modulator. Wire via `<prop>_by:<id>`.',
        'stagger':
            'Ordered copy/layer stagger offset. Wire via `<prop>_by:<id>`.',
      };
      for (final path in listFilesIn('${shelvesFolder()}/behaviours')) {
        final base = path.split('/').last;
        if (!base.endsWith('.js') || base.endsWith('.ui.js')) continue;
        final name = base.substring(0, base.length - 3);
        rows.add({
          'name': name,
          'path': path,
          'about': aboutByName[name] ?? m.about(path),
        });
      }
    } else if (kind == 'expressions') {
      for (final path in listFilesIn('${shelvesFolder()}/expressions')) {
        final base = path.split('/').last;
        if ((!base.endsWith('.js') && !base.endsWith('.css')) ||
            base.endsWith('.ui.js')) {
          continue;
        }
        rows.add({
          'name': base,
          'path': path,
          'about': m.about(path),
          'tags': m.tags(path).toList(),
        });
      }
    } else {
      final pairs = switch (kind) {
        'animators' => m.animators,
        'relations' => m.relations,
        'presets' => m.presets,
        'layer_effects' => m.layerEffects,
        _ => m.effects,
      };
      final isEffectShelf = kind == 'effects' || kind == 'layer_effects';
      if (isEffectShelf && similarTo.isNotEmpty) {
        final entries = <AgentEffectEntry>[
          for (final (n, f) in pairs)
            (
              name: n,
              path: f,
              about: m.about(f),
              tags: m.tags(f),
              userTags: ownTagsOf('Effects', n),
            ),
        ];
        for (final e in rankSimilarEffects(
          entries,
          similarTo: similarTo,
          limit: limit,
        )) {
          rows.add({
            'name': e.name,
            'path': e.path,
            'about': e.about,
            'tags': e.tags.toList(),
            if (e.userTags.isNotEmpty) 'userTags': e.userTags.toList(),
          });
        }
      } else {
        for (final (n, f) in pairs) {
          final userTags = isEffectShelf
              ? ownTagsOf('Effects', n)
              : const <String>{};
          rows.add({
            'name': n,
            'path': f,
            'about': m.about(f),
            'tags': m.tags(f).toList(),
            if (userTags.isNotEmpty) 'userTags': userTags.toList(),
          });
        }
      }
    }
    final filtered = query.isEmpty
        ? rows
        : [
            for (final r in rows)
              if ('${r['name']} ${r['path']} ${r['about']} ${r['tags']} ${r['userTags'] ?? ''}'
                  .toLowerCase()
                  .contains(query))
                r,
          ];
    return MotoliiMcpBridge._text(
      jsonEncode({
        'kind': kind,
        'total': filtered.length,
        if (similarTo.isNotEmpty) 'similarTo': similarTo,
        'items': filtered.take(limit).toList(),
      }),
    );
  }

  Future<Map<String, Object?>> _toolTagShelfItem(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    if (readOnlyMode) {
      return MotoliiMcpBridge._text(
        'Blocked in Talk mode (read-only). Switch to Edit mode to edit shelf tags.',
        isError: true,
      );
    }
    final shelf = '${args['shelf'] ?? 'Effects'}'.trim();
    final item = '${args['item'] ?? ''}'.trim();
    if (item.isEmpty || (shelf != 'Effects' && shelf != 'Fonts')) {
      return MotoliiMcpBridge._text(
        'Provide shelf ("Effects" or "Fonts") and item name.',
        isError: true,
      );
    }
    final rawAdd = args['add'];
    final rawRemove = args['remove'];
    if ((rawAdd != null && rawAdd is! List) ||
        (rawRemove != null && rawRemove is! List)) {
      return MotoliiMcpBridge._text(
        '"add" and "remove" must be arrays of tag strings.',
        isError: true,
      );
    }
    final add = [for (final t in (rawAdd as List? ?? const [])) '$t'];
    final remove = [for (final t in (rawRemove as List? ?? const [])) '$t'];
    final resultTags = updateOwnTags(shelf, item, add: add, remove: remove);
    ws.reread();
    return MotoliiMcpBridge._text(
      jsonEncode({
        'ok': true,
        'shelf': shelf,
        'item': item,
        'userTags': resultTags,
      }),
    );
  }

  Future<Map<String, Object?>> _toolGetHostReference(
    WorkspaceController ws,
    Motolii m,
    Map<String, Object?> args,
  ) async {
    final hostPath = '${shelvesFolder()}/motolii-host.d.ts';
    final uiPath = '${shelvesFolder()}/motolii-ui.d.ts';
    final aePath =
        '${engineFolder()}/third_party/js/expression-globals-typescript/index.d.ts';
    final topic = '${args['topic'] ?? 'paths'}';
    if (topic == 'ops') {
      return MotoliiMcpBridge._text(motoliiOpsReference);
    }
    if (topic == 'props') {
      return MotoliiMcpBridge._text(motoliiPropsReferenceByKind());
    }
    if (topic == 'host') {
      return MotoliiMcpBridge._text(
        readOptionalTextFile(hostPath) ?? 'Not found: $hostPath',
      );
    }
    if (topic == 'ui') {
      return MotoliiMcpBridge._text(
        readOptionalTextFile(uiPath) ?? 'Not found: $uiPath',
      );
    }
    if (topic == 'ae') {
      return MotoliiMcpBridge._text(
        readOptionalTextFile(aePath) ?? 'Not found: $aePath',
      );
    }
    return MotoliiMcpBridge._text(
      jsonEncode({
        'motoliiHostTypes': hostPath,
        'motoliiUiTypes': uiPath,
        'aeExpressionGlobals': aePath,
        'shelvesFolder': shelvesFolder(),
        'userOwnFolder': ownFolder(),
      }),
    );
  }
}
