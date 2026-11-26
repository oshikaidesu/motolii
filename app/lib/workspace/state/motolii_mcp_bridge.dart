// Built-in local MCP server for ACP agents: exposes live Motolii scene state,
// arbitrary-timestamp frame rendering (image), unrestricted single-undo ops,
// shelf search, code hot-reload with compiler feedback, Vism panel docking,
// export/pack, and host TypeScript API references.
import 'dart:async';
import 'dart:convert';

import 'package:acpd/acpd.dart' show HttpHeader, McpServer, McpServerHttp;

import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/agent_files.dart'
    show readBase64Image, readOptionalTextFile;
import 'package:motolii/storage/agent_mcp_transport.dart';
import 'package:motolii/storage/shelf_disk.dart' show makeFolder;
import 'package:motolii/storage/shelf_meta.dart' show clearShelfMetaCache;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelOp, parsePanelList;
import 'package:motolii/workspace/inspector_feed/cards.dart' show valueCards;
import 'package:motolii/workspace/shelf/effect_code.dart' show EffectCode;
import 'package:motolii/workspace/state/agent_context.dart' show cardValueLines;
import 'package:motolii/workspace/state/custom_panel_service.dart'
    show
        applyPanelOpsAsync,
        clearCustomCardUiCache,
        customPanelCtxJson,
        customPanelListRaw,
        openVismPanelInDock;
import 'package:motolii/workspace/state/document/expression_engine.dart'
    show readCodeFile;
import 'package:motolii/workspace/state/engine_access.dart'
    show engineFolder, ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Singleton loopback MCP server attached to the active [WorkspaceController].
class MotoliiMcpBridge {
  MotoliiMcpBridge._();
  static final instance = MotoliiMcpBridge._();

  AgentMcpTransport? _transport;
  Future<AgentMcpTransport?>? _starting;
  WorkspaceController? _ws;

  /// Binds the active workspace so tool calls operate on the currently open project.
  void attach(WorkspaceController ws) => _ws = ws;

  /// Ensures the local HTTP MCP server is running and returns the ACP
  /// [McpServerHttp] descriptor to inject into `session/new`.
  Future<McpServer?> ensureServer(WorkspaceController ws) async {
    _ws = ws;
    final t = _transport ?? await (_starting ??= _start());
    if (t == null) return null;
    return McpServerHttp(
      name: 'motolii',
      url: t.url,
      headers: [HttpHeader(name: 'Authorization', value: 'Bearer ${t.token}')],
    );
  }

  Future<AgentMcpTransport?> _start() async {
    try {
      return _transport = await AgentMcpTransport.start(
        listTools: _toolSchemas,
        callTool: _callTool,
      );
    } catch (_) {
      _starting = null;
      return null;
    }
  }

  /// Directly invokes a tool (also used by unit tests without needing HTTP).
  Future<Map<String, Object?>> invokeTool(
    String name,
    Map<String, Object?> args,
  ) => _callTool(name, args);

  static List<Map<String, Object?>> _toolSchemas() => const [
    {
      'name': 'get_scene',
      'description':
          'Read the complete live Motolii scene: comp pixel size AND exact stage-unit frame bounds '
          '(comp.left..right, comp.bottom..top, comp.stageWidth, comp.stageHeight, comp.safeLeft..safeTop, comp.fullFrameImageScale), '
          'every layer (id, name, kind, shape, parent, order, transform, rect {left,right,bottom,top} in stage units, fill, text, font, fx), '
          'bpm, marks, audio, selection, and project/shelf folder paths.',
      'inputSchema': {'type': 'object', 'properties': {}},
    },
    {
      'name': 'render_frame',
      'description': 'Render the Motolii stage at an optional timestamp (in seconds) and return the PNG image directly so you can visually inspect your edits across multiple frames.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'at': {
            'type': 'number',
            'description':
                'Timestamp in seconds (defaults to current playhead).',
          },
        },
      },
    },
    {
      'name': 'apply_ops',
      'description':
          'Apply one or more Motolii operations atomically in a single undo step AND return the updated preview PNG immediately (no separate render_frame call needed unless preview=false). '
          'Prefer compact one-object `group` (with nested `children`) and compact `add` (with inline `say`, `set`, `keys`, `fx`, `raise`) to build entire animated graphic groups in a single fast call and keep the timeline clean!\n'
          'Compact examples:\n'
          '- group: {"op":"group","name":"Frame HUD","say":{"space":"2d"},"raise":-10,"children":[{"kind":"shape","file":"rect","say":{"name":"Border","fill":"none","stroke":"111111","space":"2d"},"set":{"scale_x":5.2,"scale_y":2.9,"stroke_width":2},"keys":[{"name":"trim","at":0,"value":0,"ease":"Bezier 0.16 1 0.3 1"},{"name":"trim","at":0.45,"value":1}]},{"kind":"text","say":{"name":"Label","text":"01/04","fill":"111111","space":"2d"},"set":{"x":-2.4,"y":1.38,"size":0.12}}]}\n'
          '- group existing layers: {"op":"group","name":"My Group","layers":[3,4,5]}\n'
          '- flat ops also work: add, set, say, raise (+N forward / -N behind hero), key, fx, pivot, explode, outline, remove, select, time, play, undo, redo, create, psd, later. '
          'Layer 0 = stage, layer -1 = last added. Hex colors have NO `#`; hollow shape uses fill:"none" + stroke + stroke_width.',
      'inputSchema': {
        'type': 'object',
        'required': ['ops'],
        'properties': {
          'ops': {
            'type': 'array',
            'items': {
              'type': 'object',
              'required': ['op'],
              'properties': {
                'op': {
                  'type': 'string',
                  'enum': [
                    'group',
                    'add',
                    'set',
                    'say',
                    'raise',
                    'key',
                    'fx',
                    'pivot',
                    'explode',
                    'outline',
                    'remove',
                    'create',
                    'psd',
                    'select',
                    'time',
                    'play',
                    'undo',
                    'redo',
                    'reload_shelves',
                    'open_panel',
                    'later',
                  ],
                },
                'layer': {
                  'type': 'integer',
                  'description': 'Target layer ID (0 = stage, -1 = most recently added layer).',
                },
                'name': {
                  'type': 'string',
                  'description': 'Group/layer name (for group/add), property name (for set/say/key), recipe name (create), or engine verb (later).',
                },
                'value': {
                  'description': 'Numeric value (for set/key/raise/play). String values are also accepted for say/set.',
                },
                'word': {
                  'type': 'string',
                  'description': 'String value for say (text, fill hex without #, fill="none", stroke, space="2d"|"2.5d", file/font path, name). Text align is numeric in set (0=left, 0.5=center, 1=right).',
                },
                'kind': {
                  'type': 'string',
                  'description': 'Layer kind for add: text, shape, image, solid, video, sound, camera, light, environment.',
                },
                'file': {
                  'type': 'string',
                  'description': 'Shape subtype (rect, circle, star, line, null, ring, arc, arrow, squircle, cog, path, spiral, chamfer), solid subtype (cube, ball, ring, gem, sketch), light subtype (sun, point, spot), or absolute file path.',
                },
                'set': {
                  'type': 'object',
                  'description': 'Inline numeric properties map for compact add/group (e.g. {"x":0,"y":-1.2,"scale_x":5.2,"stroke_width":2,"size":0.3}).',
                },
                'say': {
                  'type': 'object',
                  'description': 'Inline string properties map for compact add/group (e.g. {"name":"Border","fill":"none","stroke":"111111","space":"2d","text":"HELLO","file":"/path/Font.otf"}).',
                },
                'keys': {
                  'type': 'array',
                  'description': 'Inline keyframes for compact add/group: [{"name":"trim","at":0,"value":0,"ease":"Bezier 0.16 1 0.3 1"},{"name":"trim","at":0.45,"value":1}].',
                  'items': {'type': 'object'},
                },
                'fx': {
                  'description': 'Shader/expression file path (string or array of strings) attached to this layer.',
                },
                'raise': {
                  'type': 'number',
                  'description': 'Stacking offset for compact add/group (+N forward, -N behind hero).',
                },
                'children': {
                  'type': 'array',
                  'description': 'Child layer specs nested inside a `group` (each defaults to op:"add", automatically parented to the group).',
                  'items': {'type': 'object'},
                },
                'at': {
                  'type': 'number',
                  'description': 'Timestamp in seconds (for key / time).',
                },
                'ease': {
                  'type': 'string',
                  'description':
                      'Optional easing for key (e.g. "Bezier 0.16 1 0.3 1").',
                },
                'x': {'type': 'number'},
                'y': {'type': 'number'},
                'mode': {'type': 'string'},
                'layers': {
                  'type': 'array',
                  'items': {'type': 'integer'},
                },
              },
            },
          },
          'notice': {'type': 'string'},
          'preview': {
            'type': 'boolean',
            'description': 'Defaults to true: automatically renders and returns the updated stage PNG so you skip an extra render_frame round-trip.',
          },
          'previewAt': {
            'type': 'number',
            'description': 'Optional timestamp in seconds for the returned preview PNG (e.g. 0.6 to inspect after entrance keyframes settle).',
          },
        },
      },
    },
    {
      'name': 'read_layer_cards',
      'description': 'Read every Inspector card, current parameter values, and attached code files for a layer (defaults to selected layer).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'layer': {
            'type': 'integer',
            'description':
                'Layer ID (0 for stage, omit for currently selected layer).',
          },
        },
      },
    },
    {
      'name': 'list_shelves',
      'description': 'Search or list Motolii shelves: effects (.fs/.wgsl/AviUtl/AE), animators (expressions), relations, recipes (create scripts), presets, panels (Vism tools), or layer_effects.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'kind': {
            'type': 'string',
            'enum': [
              'effects',
              'animators',
              'relations',
              'recipes',
              'presets',
              'panels',
              'layer_effects',
            ],
          },
          'query': {'type': 'string'},
          'limit': {'type': 'integer'},
        },
      },
    },
    {
      'name': 'reload_file',
      'description': 'Hot-reload a code file you created or edited (.js, .fs, .wgsl, .ui.js, panels/*.js, .css, .way, .am, .mjs) in the live engine and return any compile/runtime error immediately.',
      'inputSchema': {
        'type': 'object',
        'required': ['path'],
        'properties': {
          'path': {'type': 'string'},
          'openPanel': {
            'type': 'boolean',
            'description':
                'If true and the file is a Vism panel, dock and open it.',
          },
        },
      },
    },
    {
      'name': 'open_panel',
      'description': 'Reload discovered Vism panels (shelves/panels/*.js or user panels/*.js) and open one immediately as a live docking tab.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'path': {'type': 'string'},
          'name': {'type': 'string'},
        },
      },
    },
    {
      'name': 'export_media',
      'description': 'Export a still PNG frame or package the project and its media into a portable folder (mode: "still" or "pack").',
      'inputSchema': {
        'type': 'object',
        'required': ['mode', 'path'],
        'properties': {
          'mode': {
            'type': 'string',
            'enum': ['still', 'pack'],
          },
          'path': {
            'type': 'string',
            'description':
                'Output PNG file path (for still) or target folder (for pack).',
          },
          'name': {
            'type': 'string',
            'description': 'Package name when mode is "pack".',
          },
          'at': {
            'type': 'number',
            'description':
                'Optional timestamp in seconds before taking a still.',
          },
        },
      },
    },
    {
      'name': 'get_host_reference',
      'description':
          'Get Motolii MCP/ops command cheatsheet (topic:"ops") or TypeScript API definitions: '
          'motolii-host.d.ts ("host"), motolii-ui.d.ts ("ui"), AE expression globals ("ae"), or file paths ("paths").',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'topic': {
            'type': 'string',
            'enum': ['ops', 'host', 'ui', 'ae', 'paths'],
          },
        },
      },
    },
  ];

  static Map<String, Object?> _text(String s, {bool isError = false}) => {
    if (isError) 'isError': true,
    'content': [
      {'type': 'text', 'text': s},
    ],
  };

  Future<Map<String, Object?>> _callTool(
    String name,
    Map<String, Object?> args,
  ) async {
    final ws = _ws;
    if (ws == null || ws.inside == null) {
      return _text('No open Motolii project.', isError: true);
    }
    final m = ws.inside!;
    switch (name) {
      case 'get_scene':
        final scene = jsonDecode(customPanelCtxJson(ws, const {})) as Map;
        final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
        final (workFrom, workTo) = ws.work;
        scene['situation'] = {
          'playing': ws.playing,
          'workArea': workTo > workFrom ? [workFrom, workTo] : null,
          'selectedInOrder': ws.manyInOrder,
          'selectedKeys': [
            for (final k in ws.keys)
              {'layer': k.layer, 'frame': k.frame, 'at': k.frame / fps},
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
            (l) => l.kind.name == 'audio' || isSoundLayer(m, l.id),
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
        };
        return _text(const JsonEncoder.withIndent('  ').convert(scene));

      case 'render_frame':
        if (args['at'] case final num sec) {
          final fps = WorkspaceController.fps > 0
              ? WorkspaceController.fps
              : 60;
          ws.frame = (sec.toDouble() * fps).round();
          m.at(sec.toDouble());
          await Future<void>.delayed(const Duration(milliseconds: 90));
        }
        final dir = '${ownFolder()}/programs/fx/_mcp';
        makeFolder(dir);
        final out =
            '$dir/frame_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.png';
        if (!m.still(out)) {
          return _text('Failed to render stage frame.', isError: true);
        }
        final img = readBase64Image(out);
        final atSec =
            ws.frame /
            (WorkspaceController.fps > 0 ? WorkspaceController.fps : 60);
        return {
          'content': [
            {
              'type': 'text',
              'text': jsonEncode({
                'ok': true,
                'path': out,
                'frame': ws.frame,
                'time': atSec,
              }),
            },
            if (img != null)
              {'type': 'image', 'data': img.data, 'mimeType': img.mimeType},
          ],
        };

      case 'apply_ops':
        final rawOps = args['ops'];
        if (rawOps is! List) {
          return _text('"ops" must be a JSON array.', isError: true);
        }
        final parsed = <PanelOp>[];
        for (final item in rawOps) {
          final op = PanelOp.fromJson(item);
          if (op != null) parsed.add(op);
        }
        if (parsed.isEmpty) {
          return _text('No valid ops found in array.', isError: true);
        }
        final res = await applyPanelOpsAsync(ws, parsed);
        final ok = res.ok;
        final why = res.error;
        final notice = args['notice']?.toString() ?? '';
        if (ok && notice.isNotEmpty) ws.notice = notice;
        final wantPreview = ok && args['preview'] != false;
        ({String data, String mimeType})? previewImg;
        if (wantPreview) {
          if (args['previewAt'] case final num sec) {
            final fps = WorkspaceController.fps > 0
                ? WorkspaceController.fps
                : 60;
            ws.frame = (sec.toDouble() * fps).round();
            m.at(sec.toDouble());
          }
          await Future<void>.delayed(const Duration(milliseconds: 90));
          final dir = '${ownFolder()}/programs/fx/_mcp';
          makeFolder(dir);
          final out =
              '$dir/apply_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.png';
          if (m.still(out)) {
            previewImg = readBase64Image(out);
          }
        } else if (ok) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        final payload = jsonEncode({
          'ok': ok,
          if (!ok)
            'error': why.trim().isEmpty
                ? 'Operation refused by engine (undo group rolled back).'
                : why.trim(),
          'applied': ok ? parsed.length : 0,
          if (res.created.isNotEmpty) 'created': res.created,
          'layerCount': ws.layers.length,
          'selected': ws.many.isNotEmpty ? ws.many.toList() : [?ws.selected],
          'frame': ws.frame,
        });
        return {
          if (!ok) 'isError': true,
          'content': [
            {'type': 'text', 'text': payload},
            if (previewImg != null)
              {
                'type': 'image',
                'data': previewImg.data,
                'mimeType': previewImg.mimeType,
              },
          ],
        };

      case 'read_layer_cards':
        final id = (args['layer'] is num)
            ? (args['layer'] as num).toInt()
            : ws.selected;
        if (id == null) {
          return _text(
            'No layer selected and no layer ID given.',
            isError: true,
          );
        }
        final cards = valueCards(ws, id) ?? const [];
        final codeFiles = <Map<String, String>>[
          for (final c in cards)
            if (EffectCode.ofCard(ws, id, c.name, [
                  for (final p in c.params) p.id,
                ])
                case final code?)
              {'card': c.name, 'file': code.word, 'slot': code.slot},
        ];
        return _text(
          const JsonEncoder.withIndent('  ').convert({
            'layer': id,
            'values': cardValueLines(ws, id),
            'codeFiles': codeFiles,
          }),
        );

      case 'list_shelves':
        final kind = '${args['kind'] ?? 'effects'}';
        final query = '${args['query'] ?? ''}'.trim().toLowerCase();
        final limit = (args['limit'] is num)
            ? (args['limit'] as num).toInt().clamp(1, 200)
            : 40;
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
        } else {
          final pairs = switch (kind) {
            'animators' => m.animators,
            'relations' => m.relations,
            'presets' => m.presets,
            'layer_effects' => m.layerEffects,
            _ => m.effects,
          };
          for (final (n, f) in pairs) {
            rows.add({
              'name': n,
              'path': f,
              'about': m.about(f),
              'tags': m.tags(f).toList(),
            });
          }
        }
        final filtered = query.isEmpty
            ? rows
            : [
                for (final r in rows)
                  if ('${r['name']} ${r['path']} ${r['about']} ${r['tags']}'
                      .toLowerCase()
                      .contains(query))
                    r,
              ];
        return _text(
          jsonEncode({
            'kind': kind,
            'total': filtered.length,
            'items': filtered.take(limit).toList(),
          }),
        );

      case 'reload_file':
        final path = '${args['path'] ?? ''}'.trim();
        if (path.isEmpty) {
          return _text('Missing "path".', isError: true);
        }
        clearShelfMetaCache();
        clearCustomCardUiCache();
        m.forgetFolders();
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
          return _text(
            jsonEncode({'ok': true, 'reloaded': path, 'openedPanel': ?opened}),
          );
        }
        final completer = Completer<(bool, String)>();
        readCodeFile(ws, path, (done, why) {
          ws.reread();
          if (!completer.isCompleted) completer.complete((done, why));
        });
        final (ok, why) = await completer.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => (true, ''),
        );
        return _text(
          jsonEncode({'ok': ok, 'path': path, if (!ok) 'error': why.trim()}),
          isError: !ok,
        );

      case 'open_panel':
        final opened = openVismPanelInDock(
          ws,
          path: args['path']?.toString(),
          name: args['name']?.toString(),
        );
        if (opened == null) {
          return _text(
            'Panel not found. Save a .js panel under ${ownFolder()}/panels/ or ${shelvesFolder()}/panels/.',
            isError: true,
          );
        }
        return _text(jsonEncode({'ok': true, 'openedPanel': opened}));

      case 'export_media':
        final mode = '${args['mode'] ?? ''}';
        final path = '${args['path'] ?? ''}'.trim();
        if (path.isEmpty) return _text('Missing "path".', isError: true);
        if (mode == 'still') {
          if (args['at'] case final num sec) {
            m.at(sec.toDouble());
            await Future<void>.delayed(const Duration(milliseconds: 80));
          }
          final ok = m.still(path);
          return _text(jsonEncode({'ok': ok, 'path': path}), isError: !ok);
        }
        if (mode == 'pack') {
          final packName = '${args['name'] ?? 'project'}'.trim();
          final count = m.pack(path, packName.isEmpty ? 'project' : packName);
          return _text(
            jsonEncode({'ok': count >= 0, 'folder': path, 'files': count}),
            isError: count < 0,
          );
        }
        return _text('Unsupported export mode: $mode', isError: true);

      case 'get_host_reference':
        final hostPath = '${shelvesFolder()}/motolii-host.d.ts';
        final uiPath = '${shelvesFolder()}/motolii-ui.d.ts';
        final aePath =
            '${engineFolder()}/third_party/js/expression-globals-typescript/index.d.ts';
        final topic = '${args['topic'] ?? 'paths'}';
        if (topic == 'ops') {
          return _text(_opsReference);
        }
        if (topic == 'host') {
          return _text(
            readOptionalTextFile(hostPath) ?? 'Not found: $hostPath',
          );
        }
        if (topic == 'ui') {
          return _text(readOptionalTextFile(uiPath) ?? 'Not found: $uiPath');
        }
        if (topic == 'ae') {
          return _text(readOptionalTextFile(aePath) ?? 'Not found: $aePath');
        }
        return _text(
          jsonEncode({
            'motoliiHostTypes': hostPath,
            'motoliiUiTypes': uiPath,
            'aeExpressionGlobals': aePath,
            'shelvesFolder': shelvesFolder(),
            'userOwnFolder': ownFolder(),
          }),
        );

      default:
        return _text('Unknown tool: $name', isError: true);
    }
  }

  static const _opsReference = '''
# Motolii MCP `apply_ops` Reference

All ops inside one `apply_ops` call execute atomically as a single undo step.
Use `layer: 0` for Stage settings, `layer: -1` for the most recently added layer in the batch, or a numeric layer ID from `get_scene`.

## Stage Frame & Coordinate System
- Origin `(0, 0)` is the exact center of the frame; `+x` is RIGHT, `+y` is UP.
- Always read `comp` from `get_scene`:
  - Full frame edges: `x = comp.left .. comp.right`, `y = comp.bottom .. comp.top`
  - 5% safe margin inset: `comp.safeLeft .. comp.safeRight`, `comp.safeBottom .. comp.safeTop`
  - Every layer has `rect: {left, right, bottom, top}` in stage units so you know exactly where the hero sits inside the frame.
- Unit sizes at `scale_x = 1, scale_y = 1`:
  - `shape` (`rect`, `circle`, `star`, ...): height = `1.0`, width = `wide` (default `1.0`; `line` has height `0.04`, `wide = 25`).
  - `image` (`.svg`, `.png`, ...): height = `1.0`, width = `aspect` (e.g. `16/9 = 1.778`).
  - Full-frame `1920x1080` SVG/image overlay: `x: 0, y: 0, scale_x: comp.fullFrameImageScale, scale_y: comp.fullFrameImageScale`.
  - Full-frame `rect` (`wide: 1`): `x: 0, y: 0, scale_x: comp.stageWidth, scale_y: comp.stageHeight`.

## Core Operations
1. **Add layer**
   - Text:  `{"op":"add","kind":"text","file":""}` (or `file: "/abs/path/Font.otf"`)
   - Shape: `{"op":"add","kind":"shape","file":"rect"}` (`rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer`)
   - SVG/Image: `{"op":"add","kind":"image","file":"/abs/path/ornament.svg"}`
   - 3D Solid: `{"op":"add","kind":"solid","file":"cube"}` (`cube|ball|ring|gem|sketch` or `.glb`)
   - Camera / Light / Env: `kind: "camera" | "light" (sun|point|spot) | "environment"`
2. **Numeric properties (`set`)**: `{"op":"set","layer":-1,"name":"x","value":-2.2}`
   - Transform: `x`, `y`, `z`, `scale_x`, `scale_y`, `scale_z`, `rotate`, `rotate_x`, `rotate_y`, `anchor_x`, `anchor_y`, `opacity` (0..1)
   - Text: `size` (stage-relative font scale), `align` (`0` = left, `0.5` = center, `1` = right), `letter_spacing`, `line_spacing`, `wrap_at`
   - Shape: `wide` (width/height ratio; NO `tall`), `stroke_width`, `round`, `points`, `inner`, `bloat`, `trim`, `trim_begin`, `trim_offset`
   - Timing: `start`, `duration`
3. **String/word properties (`say`)**: `{"op":"say","layer":-1,"name":"text","word":"HELLO"}`
   - Common: `name` (layer label), `space` (`"2d"` for strict overlay / `"2.5d"` default), `blend`, `parent`
   - Colors (6-hex WITHOUT `#`): `fill` (`"111111"`, or `"none"` for hollow outline-only frame!), `stroke` (`"111111"`)
   - Text: `text`, `file` (font file path or family), `writing` (`"horizontal"|"vertical"`), `split` (`"letters"|"words"`)
   - Stage (`layer: 0`): `behind` (`"colour"|"image"|"hdr"`), `background` (`"f4f4f0"` or multi-hex gradient), `background_gradient` (`"linear"|"radial"`), `background_angle`
4. **Stack order (`raise`)**: `{"op":"raise","layer":-1,"value":-10}`
   - Positive `value` brings the layer forward (higher in timeline); negative `value` sends it backward (behind the hero!).
5. **Keyframes (`key`)**: `{"op":"key","layer":-1,"name":"y","at":0.0,"value":-1.8,"ease":"Bezier 0.2 0 0.2 1"}`
6. **Attach shader/expression (`fx`)**: `{"op":"fx","layer":-1,"file":"/abs/path/effect.fs"}`
7. **Other**: `pivot` (`x`,`y` in -1..1), `explode` (`mode:"letters"|"strokes"`), `outline`, `remove`, `select` (`layers:[...]`), `time` (`at`), `play` (`value:1|0`), `undo`, `redo`.
''';
}
