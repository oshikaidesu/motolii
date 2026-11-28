// Built-in local MCP server for ACP agents: exposes live Motolii scene state,
// arbitrary-timestamp frame rendering (image), pre-flight validated single-undo ops,
// shelf search, code hot-reload with compiler feedback, Vism panel docking,
// export/pack, and host TypeScript API references.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate' show Isolate;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:acpd/acpd.dart' show HttpHeader, McpServer, McpServerHttp;
import 'package:flutter/painting.dart'
    show
        FontWeight,
        Offset,
        Paint,
        RRect,
        Radius,
        Rect,
        TextDirection,
        TextPainter,
        TextSpan,
        TextStyle;

import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/skin/tokens.dart' show DarkGrey;
import 'package:motolii/storage/agent/agent_files.dart'
    show readAgentBytes, readBase64Image, readOptionalTextFile, writeAgentBytes;
import 'package:motolii/storage/agent/agent_mcp_transport.dart';
import 'package:motolii/storage/agent/reference_intake.dart'
    show ReferenceIntakeResult, fetchReferenceFromUrl;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show listFilesIn, makeFolder, readTextIfThere;
import 'package:motolii/storage/shelf/shelf_meta.dart' show clearShelfMetaCache;
import 'package:motolii/storage/shelf/shelf_tags_file.dart'
    show ownTagsOf, updateOwnTags;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelOp, parsePanelList;
import 'package:motolii/workspace/agent/reference_analysis.dart'
    show analyzeReferenceImage;
import 'package:motolii/workspace/inspector_feed/cards.dart' show valueCards;
import 'package:motolii/workspace/shelf/effect_code.dart' show EffectCode;
import 'package:motolii/workspace/state/mcp/agent_context.dart'
    show cardValueLines, sceneSpatialGrid;
import 'package:motolii/workspace/state/mcp/shelf_curation.dart'
    show
        AgentEffectEntry,
        browseFontsForAgent,
        composeFontSheetPng,
        rankSimilarEffects;
import 'package:motolii/workspace/state/custom_panel/custom_panel_service.dart'
    show
        applyPanelOpsAsync,
        clearCustomCardUiCache,
        customPanelCtxJson,
        customPanelListRaw,
        layerPxRect,
        layerStageRect,
        openVismPanelInDock;
import 'package:motolii/workspace/state/document/expression_engine.dart'
    show readCodeFile;
import 'package:motolii/workspace/state/engine_access.dart'
    show engineFolder, ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show
        motoliiMcpInstructions,
        motoliiOpsReference,
        motoliiPropsReferenceByKind;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Visual frame emitted by a Motolii MCP tool (`apply_ops`, `render_frame`,
/// `get_scene`, `analyze_reference`) so the Agent pane shows what the agent sees.
typedef McpVisualEvent = ({
  String tool,
  String title,
  String badge,
  String path,
  List<int> swatches,
});

/// Singleton loopback MCP server attached to the active [WorkspaceController].
class MotoliiMcpBridge {
  MotoliiMcpBridge._();
  static final instance = MotoliiMcpBridge._();

  AgentMcpTransport? _transport;
  Future<AgentMcpTransport?>? _starting;
  WorkspaceController? _ws;
  Future<void> _mutationChain = Future<void>.value();

  /// Optional UI listener notified whenever an MCP tool captures or analyzes an
  /// image so the Agent pane displays the exact same visuals live.
  void Function(McpVisualEvent event)? onVisualEvent;

  void _emitVisual({
    required String tool,
    required String title,
    required String badge,
    required String path,
    List<int> swatches = const [],
  }) {
    if (path.isEmpty) return;
    onVisualEvent?.call((
      tool: tool,
      title: title,
      badge: badge,
      path: path,
      swatches: swatches,
    ));
  }

  /// When false (default fast mode), tools return compact spatial grids,
  /// exact pixel rects, and local PNG file paths (shown in the ACP panel)
  /// without heavy base64 image payloads over MCP.
  bool includeImages = false;

  /// True when the active ACP model accepts image blocks, so explicit visual
  /// requests (e.g. `list_shelves(kind:"fonts", preview:true)`) include the PNG.
  bool supportsVision = false;

  /// When true (Talk mode), scene-mutating tools are blocked so the agent
  /// responds quickly like a chatbot without altering layers or files.
  bool readOnlyMode = true;

  /// Binds the active workspace so tool calls operate on the currently open project
  /// and eagerly starts the local MCP server once a project is open.
  void attach(WorkspaceController ws) {
    _ws = ws;
    if (ws.inside != null && _transport == null && _starting == null) {
      unawaited(ensureServer(ws));
    }
  }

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
        instructions: motoliiMcpInstructions,
        discoveryPath: '${ownFolder()}/mcp_live.json',
      );
    } catch (_) {
      _starting = null;
      return null;
    }
  }

  /// Serializes mutating engine calls so concurrent HTTP requests never
  /// interleave `together(1)...together(0)` transactions or playhead seeks.
  Future<T> _serialized<T>(Future<T> Function() fn) {
    final next = _mutationChain.then((_) => fn());
    _mutationChain = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Directly invokes a tool (also used by unit tests without needing HTTP).
  Future<Map<String, Object?>> invokeTool(
    String name,
    Map<String, Object?> args,
  ) => _callTool(name, args);

  static const _readOnlyAnnotations = <String, Object?>{
    'readOnlyHint': true,
    'destructiveHint': false,
    'idempotentHint': true,
    'openWorldHint': false,
  };

  static const _writeAnnotations = <String, Object?>{
    'readOnlyHint': false,
    'destructiveHint': false,
    'idempotentHint': false,
    'openWorldHint': false,
  };

  static const _keySchema = <String, Object?>{
    'type': 'object',
    'required': ['name', 'at', 'value'],
    'properties': {
      'name': {'type': 'string'},
      'at': {'type': 'number'},
      'value': {'type': 'number'},
      'ease': {'type': 'string'},
    },
  };

  static const _propsSchema = <String, Object?>{
    'type': 'object',
    'description': 'Flat props (auto-normalized): name, x, y, z, rotate, scale_x/y, size (stage), opacity, space, fill (6-hex|"none"), stroke, stroke_width (px), wide, tall, round, path (+y DOWN), trim, dash (px), text, file, align, letter_spacing (1/1000 em), split, <prop>_loop.',
    'additionalProperties': true,
  };

  static const _childSchema = <String, Object?>{
    'type': 'object',
    'properties': {
      'op': {
        'type': 'string',
        'enum': ['add', 'group'],
      },
      'name': {'type': 'string'},
      'kind': {
        'type': 'string',
        'enum': [
          'shape',
          'text',
          'image',
          'solid',
          'video',
          'sound',
          'camera',
          'light',
          'environment',
        ],
      },
      'file': {'type': 'string'},
      'props': {
        'type': 'object',
        'description': 'Same flat props map as top-level op.',
      },
      'keys': {
        'type': 'array',
        'items': {'type': 'object'},
        'description': 'Same keyframe specs as top-level op.',
      },
      'fx': {'description': 'Shader/expression file path(s).'},
      'raise': {'type': 'number'},
    },
  };

  /// Exposed for unit tests.
  static List<Map<String, Object?>> toolSchemas() => _toolSchemas();

  static List<Map<String, Object?>> _toolSchemas() => const [
    {
      'name': 'get_scene',
      'title': 'Read Live Scene + Preview PNG',
      'annotations': _readOnlyAnnotations,
      'description': 'Read live scene JSON (layers front-to-back with stage-unit rects) and optional stage PNG.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'preview': {'type': 'boolean'},
          'at': {'type': 'number'},
        },
      },
    },
    {
      'name': 'render_frame',
      'title': 'Render Stage Frame(s)',
      'annotations': _readOnlyAnnotations,
      'description': 'Render stage at `at`, `times` (up to 4, optional `filmstrip:true`), or `onion:true` (`from`..`to`, `steps` 3..8).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'at': {'type': 'number'},
          'times': {
            'type': 'array',
            'items': {'type': 'number'},
          },
          'filmstrip': {'type': 'boolean'},
          'onion': {'type': 'boolean'},
          'from': {'type': 'number'},
          'to': {'type': 'number'},
          'steps': {'type': 'integer'},
        },
      },
    },
    {
      'name': 'apply_ops',
      'title': 'Apply Scene Ops',
      'annotations': _writeAnnotations,
      'description': 'Validate & apply ops atomically (1 undo); auto-returns 2x2+onion PNG on animated edits.',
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
                    'import_svg',
                    'add',
                    'update',
                    'set',
                    'say',
                    'raise',
                    'key',
                    'unkey',
                    'duplicate',
                    'mark',
                    'unmark',
                    'fx',
                    'pivot',
                    'explode',
                    'outline',
                    'remove',
                    'create',
                    'relate',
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
                  'description': 'Target layer ID (0=stage, -1=last added).',
                },
                'layers': {
                  'type': 'array',
                  'items': {'type': 'integer'},
                  'description': 'Batch target layer IDs (for `update`, `group`, `select`).',
                },
                'stagger': {
                  'type': 'number',
                  'description': 'Seconds offset per layer index when `update` targets `layers:[...]`.',
                },
                'name': {'type': 'string'},
                'value': {},
                'word': {'type': 'string'},
                'svg': {
                  'type': 'string',
                  'description': 'Inline `<svg viewBox="0 0 1920 1080">...</svg>` for `import_svg`.',
                },
                'kind': {
                  'type': 'string',
                  'enum': [
                    'shape',
                    'text',
                    'image',
                    'solid',
                    'video',
                    'sound',
                    'camera',
                    'light',
                    'environment',
                    'behaviour',
                  ],
                },
                'file': {
                  'type': 'string',
                  'description': 'Shape/solid/light subtype or file path (omit for default text font).',
                },
                'props': _propsSchema,
                'keys': {'type': 'array', 'items': _keySchema},
                'fx': {'description': 'Shader/expression/CSS file path(s).'},
                'raise': {'type': 'number'},
                'place': {
                  'type': 'string',
                  'enum': ['back', 'front'],
                },
                'behind': {'type': 'integer'},
                'above': {'type': 'integer'},
                'children': {'type': 'array', 'items': _childSchema},
                'at': {'type': 'number'},
                'ease': {'type': 'string'},
                'x': {'type': 'number'},
                'y': {'type': 'number'},
                'mode': {'type': 'string'},
              },
            },
          },
          'notice': {'type': 'string'},
          'allowReplaceScene': {'type': 'boolean'},
          'preview': {'type': 'boolean'},
          'previewAt': {'type': 'number'},
          'previewTimes': {
            'type': 'array',
            'items': {'type': 'number'},
          },
          'filmstrip': {'type': 'boolean'},
        },
      },
    },
    {
      'name': 'read_layer_cards',
      'title': 'Read Layer Inspector Cards',
      'annotations': _readOnlyAnnotations,
      'description': 'Read Inspector cards, values, and code paths for a layer (omit `layer` for selected).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'layer': {'type': 'integer'},
        },
      },
    },
    {
      'name': 'list_shelves',
      'title': 'Browse Shelves & Fonts',
      'annotations': _readOnlyAnnotations,
      'description': 'Browse effects, fonts (`kind:"fonts"`, `preview:true` renders specimen PNG), or find similar items (`similarTo`).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'kind': {
            'type': 'string',
            'enum': [
              'effects',
              'fonts',
              'animators',
              'relations',
              'behaviours',
              'expressions',
              'recipes',
              'presets',
              'panels',
              'layer_effects',
            ],
          },
          'query': {'type': 'string'},
          'similarTo': {'type': 'string'},
          'sampleText': {'type': 'string'},
          'preview': {'type': 'boolean'},
          'limit': {'type': 'integer'},
        },
      },
    },
    {
      'name': 'tag_shelf_item',
      'title': 'Tag Effect or Font',
      'annotations': _readOnlyAnnotations,
      'description': 'Add/remove user tags in `~/.motolii/tags.json` for an effect or font.',
      'inputSchema': {
        'type': 'object',
        'required': ['shelf', 'item'],
        'properties': {
          'shelf': {
            'type': 'string',
            'enum': ['Effects', 'Fonts'],
          },
          'item': {'type': 'string'},
          'add': {
            'type': 'array',
            'items': {'type': 'string'},
          },
          'remove': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
      },
    },
    {
      'name': 'reload_file',
      'title': 'Hot-Reload Code File',
      'annotations': _writeAnnotations,
      'description': 'Hot-reload a code file (.js/.fs/.wgsl/.css/.ui.js) and return compile/runtime errors.',
      'inputSchema': {
        'type': 'object',
        'required': ['path'],
        'properties': {
          'path': {'type': 'string'},
          'openPanel': {'type': 'boolean'},
        },
      },
    },
    {
      'name': 'open_panel',
      'title': 'Open Vism Panel',
      'annotations': _writeAnnotations,
      'description': 'Reload and dock a Vism panel by `path` or `name`.',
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
      'title': 'Export Still or Project Pack',
      'annotations': _writeAnnotations,
      'description': 'Export a still PNG (`mode:"still"`) or portable project pack (`mode:"pack"`).',
      'inputSchema': {
        'type': 'object',
        'required': ['mode', 'path'],
        'properties': {
          'mode': {
            'type': 'string',
            'enum': ['still', 'pack'],
          },
          'path': {'type': 'string'},
          'name': {'type': 'string'},
          'at': {'type': 'number'},
        },
      },
    },
    {
      'name': 'get_host_reference',
      'title': 'Read Motolii API & Property Reference',
      'annotations': _readOnlyAnnotations,
      'description': 'Read exact Motolii docs: `ops`, `props`, `host`, `ui`, `ae`, or `paths`.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'topic': {
            'type': 'string',
            'enum': ['ops', 'props', 'host', 'ui', 'ae', 'paths'],
          },
        },
      },
    },
    {
      'name': 'analyze_reference',
      'title': 'Analyze Reference (Image / X / URL)',
      'annotations': _readOnlyAnnotations,
      'description': 'Resolve X/Twitter, GitHub, Shadertoy, Pinterest URL or local path: palette, linked code, and Motolii target (.tgpu.js/.wgsl/.fs/TSL/p5).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'path': {'type': 'string'},
          'url': {'type': 'string'},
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

  Future<List<({double at, String path, String data, String mimeType})>>
  _captureFrames(
    WorkspaceController ws,
    List<double?> timestamps,
    String prefix, {
    bool restorePlayhead = false,
    bool encodeBase64 = true,
    Set<int> trackCenters = const {},
    Map<int, List<(double, double)>>? outCenters,
  }) async {
    final m = ws.inside!;
    final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
    final origFrame = ws.frame;
    final origSec = origFrame / fps;
    final dir = '${ownFolder()}/programs/agent/_mcp';
    makeFolder(dir);
    final out = <({double at, String path, String data, String mimeType})>[];
    var moved = false;
    for (var i = 0; i < timestamps.length; i++) {
      final sec = timestamps[i];
      if (sec != null) {
        moved = true;
        if (!restorePlayhead) ws.frame = (sec * fps).round();
        m.at(sec);
      }
      final file =
          '$dir/${prefix}_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_$i.png';
      // motolii_still executes synchronously on the render thread after
      // motolii_at, so no blind sleep is needed before capturing.
      if (!m.still(file)) continue;
      // Sample visual centers on start + midpoint + end (at most 3 frames) via
      // lightweight m.changes() to catch orbit drift without full UI rebuilds.
      final checkCenter =
          outCenters != null &&
          trackCenters.isNotEmpty &&
          (i == 0 || i == timestamps.length ~/ 2 || i == timestamps.length - 1);
      if (checkCenter) {
        m.changes();
        if (sec != null) {
          for (
            var retry = 0;
            retry < 3 && (m.now - sec).abs() > 0.5 / fps;
            retry++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 16));
            m.changes();
          }
        }
        for (final id in trackCenters) {
          final r = layerStageRect(ws, id);
          if (r != null) {
            final cx = (r['left']! + r['right']!) * 0.5;
            final cy = (r['bottom']! + r['top']!) * 0.5;
            (outCenters[id] ??= []).add((cx, cy));
          }
        }
      }
      if (encodeBase64) {
        final img = await downscalePngForVision(file);
        if (img != null) {
          out.add((
            at: sec ?? (ws.frame / fps),
            path: file,
            data: img.data,
            mimeType: img.mimeType,
          ));
        }
      } else {
        out.add((
          at: sec ?? (ws.frame / fps),
          path: file,
          data: '',
          mimeType: 'image/png',
        ));
      }
    }
    if (restorePlayhead && moved) {
      ws.frame = origFrame;
      m.at(origSec);
      ws.reread();
    }
    return out;
  }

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
        // Fast by default: return live JSON + spatial ASCII grid in 0ms; capture
        // a stage PNG only when `preview: true` is explicitly requested.
        final wantPreview = args['preview'] == true;
        var frames =
            <({double at, String path, String data, String mimeType})>[];
        if (wantPreview) {
          final atArg = args['at'] is num
              ? (args['at'] as num).toDouble()
              : null;
          frames = await _serialized(
            () => _captureFrames(
              ws,
              [atArg],
              'scene',
              restorePlayhead: true,
              encodeBase64: includeImages,
            ),
          );
        }
        final scene = jsonDecode(customPanelCtxJson(ws, const {})) as Map;
        final spatial = sceneSpatialGrid(ws);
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
            for (final f in frames)
              {'type': 'image', 'data': f.data, 'mimeType': f.mimeType},
          ],
        };

      case 'render_frame':
        return _serialized(() async {
          final wantOnion = args['onion'] == true;
          final times = <double?>[];
          if (args['times'] is List) {
            final maxN = wantOnion ? 8 : 4;
            for (final t in (args['times'] as List).take(maxN)) {
              if (t is num) times.add(t.toDouble());
            }
          }
          if (times.isEmpty && wantOnion) {
            final tFrom = args['from'] is num
                ? (args['from'] as num).toDouble()
                : 0.0;
            final tTo = args['to'] is num
                ? (args['to'] as num).toDouble()
                : tFrom + 1.0;
            final steps =
                (args['steps'] is num ? (args['steps'] as num).toInt() : 6)
                    .clamp(3, 8);
            final span = math.max(0.05, tTo - tFrom);
            for (var i = 0; i < steps; i++) {
              times.add(tFrom + span * (i / (steps - 1)));
            }
          }
          if (times.isEmpty) {
            times.add(
              args['at'] is num ? (args['at'] as num).toDouble() : null,
            );
          }
          final willCompose =
              (wantOnion && times.length >= 2) ||
              (!wantOnion && args['filmstrip'] == true && times.length >= 2);
          final captured = await _captureFrames(
            ws,
            times,
            'frame',
            restorePlayhead: true,
            encodeBase64: includeImages && !willCompose,
          );
          if (captured.isEmpty) {
            return _text('Failed to render stage frame.', isError: true);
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

      case 'apply_ops':
        if (readOnlyMode) {
          return _text(
            'Talk mode is active (read-only). Reply concisely with your suggestion first; the user can switch to Edit mode when ready to apply changes.',
            isError: true,
          );
        }
        return _serialized(() async {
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
          // Protect existing user composition from accidental full-scene wipes
          // (e.g. when applying a reference image and over-eagerly deleting original layers).
          final existingIds = {for (final l in ws.layers) l.id};
          if (existingIds.length >= 2 && args['allowReplaceScene'] != true) {
            final removedExisting = <int>{};
            for (final o in parsed) {
              if (o.op != 'remove') continue;
              if (existingIds.contains(o.layer)) {
                removedExisting.add(o.layer);
              }
              for (final id in o.layers) {
                if (existingIds.contains(id)) removedExisting.add(id);
              }
            }
            if (removedExisting.length >= 2 &&
                removedExisting.length * 2 >= existingIds.length) {
              return _text(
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
          var frames =
              <({double at, String path, String data, String mimeType})>[];
          ({String path, String data, String mimeType})? filmstrip;
          String? onionPathOut;
          double? movingAreaPct;
          final orbitTargets = _inPlaceTransformLayers(parsed);
          final sampledCenters = <int, List<(double, double)>>{};
          final fpsNow = WorkspaceController.fps > 0
              ? WorkspaceController.fps
              : 60;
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
                if (t is num) times.add(t.toDouble());
              }
            }
            if (times.isEmpty && args['previewAt'] is num) {
              times.add((args['previewAt'] as num).toDouble());
            }
            if (times.isEmpty) {
              // Fast default: capture only the current frame as a local PNG for
              // the ACP panel; build multi-frame 2x2 + onion-skin sheets only
              // when `filmstrip: true` is explicitly requested.
              final wantStrip = args['filmstrip'] == true;
              final autoTimes = wantStrip
                  ? inferAutoFilmstripTimes(parsed)
                  : null;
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
                if (idx < captured.length) captured[idx],
            ];
            final onionFrames = [
              for (final idx in onionIdx)
                if (idx < captured.length) captured[idx],
            ];

            final stitch =
                (autoStrip || args['filmstrip'] == true) && frames.length >= 2;
            if (stitch) {
              final dir = '${ownFolder()}/programs/agent/_mcp';
              final stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(
                36,
              );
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
          } else if (ok) {
            m.changes();
          }
          // Enrich newly created layers with their live rendered stage-unit `rect`s
          // and run deterministic motion/bounds verification warnings.
          final pt = m.point;
          final halfW = pt > 0
              ? WorkspaceController.comp.width / (2 * pt)
              : 0.0;
          final halfH = pt > 0
              ? WorkspaceController.comp.height / (2 * pt)
              : 0.0;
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
          final motionMetrics =
              (movingAreaPct != null || orbitDrifts.isNotEmpty)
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
          final existingHeroBoxes =
              <({int id, String name, Map<String, int> px})>[
                for (final l in ws.layers)
                  if (!createdIds.contains(l.id) &&
                      (m.word(l.id, 'kind') == 'text' ||
                          (m.word(l.id, 'kind') == 'shape' &&
                              m.word(l.id, 'shape') != 'null')))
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
                  m.word(id, 'fill').trim() != 'none' &&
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
            if (frames.isNotEmpty)
              'previewPaths': [for (final f in frames) f.path],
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
        final similarTo = '${args['similarTo'] ?? ''}'.trim();
        final sampleText = '${args['sampleText'] ?? ''}'.trim();
        final wantPreview = args['preview'] == true;
        final limit = (args['limit'] is num)
            ? (args['limit'] as num).toInt().clamp(1, 200)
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
            'noise': 'Smooth Perlin/simplex noise modulator. Wire via `<prop>_by:<id>`.',
            'random': 'Per-copy / per-step random modulator. Wire via `<prop>_by:<id>`.',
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
        return _text(
          jsonEncode({
            'kind': kind,
            'total': filtered.length,
            if (similarTo.isNotEmpty) 'similarTo': similarTo,
            'items': filtered.take(limit).toList(),
          }),
        );

      case 'tag_shelf_item':
        final shelf = '${args['shelf'] ?? 'Effects'}'.trim();
        final item = '${args['item'] ?? ''}'.trim();
        if (item.isEmpty || (shelf != 'Effects' && shelf != 'Fonts')) {
          return _text(
            'Provide shelf ("Effects" or "Fonts") and item name.',
            isError: true,
          );
        }
        final add = [for (final t in (args['add'] as List? ?? const [])) '$t'];
        final remove = [
          for (final t in (args['remove'] as List? ?? const [])) '$t',
        ];
        final resultTags = updateOwnTags(shelf, item, add: add, remove: remove);
        ws.reread();
        return _text(
          jsonEncode({
            'ok': true,
            'shelf': shelf,
            'item': item,
            'userTags': resultTags,
          }),
        );

      case 'reload_file':
        if (readOnlyMode) {
          return _text(
            'Blocked in Talk mode (read-only). Switch to Edit mode to reload or apply code files.',
            isError: true,
          );
        }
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
          const Duration(seconds: 30),
          onTimeout: () => (false, 'Timed out reloading $path'),
        );
        return _text(
          jsonEncode({'ok': ok, 'path': path, if (!ok) 'error': why.trim()}),
          isError: !ok,
        );

      case 'open_panel':
        if (readOnlyMode) {
          return _text(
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
          return _text(
            'Panel not found. Save a .js panel under ${ownFolder()}/panels/ or ${shelvesFolder()}/panels/.',
            isError: true,
          );
        }
        return _text(jsonEncode({'ok': true, 'openedPanel': opened}));

      case 'export_media':
        if (readOnlyMode) {
          return _text(
            'Blocked in Talk mode (read-only). Switch to Edit mode to export media.',
            isError: true,
          );
        }
        return _serialized(() async {
          final mode = '${args['mode'] ?? ''}';
          final path = '${args['path'] ?? ''}'.trim();
          if (path.isEmpty) return _text('Missing "path".', isError: true);
          if (mode == 'still') {
            final fps = WorkspaceController.fps > 0
                ? WorkspaceController.fps
                : 60;
            final wasSec = ws.frame / fps;
            final moved = args['at'] is num;
            if (args['at'] case final num sec) {
              m.at(sec.toDouble());
            }
            try {
              final ok = m.still(path);
              return _text(jsonEncode({'ok': ok, 'path': path}), isError: !ok);
            } finally {
              if (moved) m.at(wasSec);
            }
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
        });

      case 'get_host_reference':
        final hostPath = '${shelvesFolder()}/motolii-host.d.ts';
        final uiPath = '${shelvesFolder()}/motolii-ui.d.ts';
        final aePath =
            '${engineFolder()}/third_party/js/expression-globals-typescript/index.d.ts';
        final topic = '${args['topic'] ?? 'paths'}';
        if (topic == 'ops') {
          return _text(motoliiOpsReference);
        }
        if (topic == 'props') {
          return _text(motoliiPropsReferenceByKind());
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

      case 'analyze_reference':
        var refPath = '${args['path'] ?? ''}'.trim();
        final refUrl = '${args['url'] ?? ''}'.trim();
        String? resolvedUrl;
        ReferenceIntakeResult? intake;
        if (refPath.isEmpty && refUrl.isNotEmpty) {
          intake = await fetchReferenceFromUrl(
            refUrl,
            '${ownFolder()}/references',
          );
          if (intake.imagePaths.isEmpty && intake.notePath == null) {
            return _text(
              intake.error ?? 'Failed to fetch reference from $refUrl.',
              isError: true,
            );
          }
          if (intake.imagePaths.isNotEmpty) refPath = intake.imagePaths.first;
          resolvedUrl = intake.resolvedUrl ?? refUrl;
        }
        if (refPath.isEmpty && intake?.notePath == null) {
          return _text('Provide either "path" or "url".', isError: true);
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
          return _text(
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
              {
                'type': 'image',
                'data': preview.data,
                'mimeType': preview.mimeType,
              },
          ],
        };

      default:
        return _text('Unknown tool: $name', isError: true);
    }
  }
}

/// Inspects an `apply_ops` batch and returns 4 diagnostic timestamps whenever
/// the batch creates or modifies animation (keys, `*_loop`, or animated SVG),
/// or `null` for purely static edits.
List<double>? inferAutoFilmstripTimes(
  List<PanelOp> ops, {
  double fallbackSpan = 2.0,
}) {
  var hasMotion = false;
  var hasLoop = false;
  var minAt = double.infinity;
  var maxAt = double.negativeInfinity;

  void scan(PanelOp o) {
    if (o.op == 'key') {
      hasMotion = true;
      final t = o.at ?? 0.0;
      if (t < minAt) minAt = t;
      if (t > maxAt) maxAt = t;
    }
    final maxStagger =
        (o.op == 'update' && o.layers.length > 1 && o.stagger > 0)
        ? o.stagger * (o.layers.length - 1)
        : 0.0;
    for (final k in o.keys) {
      hasMotion = true;
      if (k.at < minAt) minAt = k.at;
      if (k.at + maxStagger > maxAt) maxAt = k.at + maxStagger;
    }
    for (final e in o.sayMap.entries) {
      if (e.key.endsWith('_loop') &&
          e.value.trim().isNotEmpty &&
          e.value.trim().toLowerCase() != 'none') {
        hasMotion = true;
        hasLoop = true;
      }
    }
    if (o.op == 'say' &&
        o.name.endsWith('_loop') &&
        o.word.trim().isNotEmpty &&
        o.word.trim().toLowerCase() != 'none') {
      hasMotion = true;
      hasLoop = true;
    }
    if (o.op == 'import_svg' && o.svg.isNotEmpty) {
      final low = o.svg.toLowerCase();
      if (low.contains('@keyframes') ||
          low.contains('<animate') ||
          low.contains('data-trim') ||
          low.contains('data-fade') ||
          low.contains('data-slide-')) {
        hasMotion = true;
        if (low.contains('infinite') || low.contains('indefinite')) {
          hasLoop = true;
        }
      }
    }
    for (final c in o.children) {
      scan(c);
    }
  }

  for (final o in ops) {
    scan(o);
  }
  if (!hasMotion) return null;

  final t0 = minAt.isFinite ? math.max(0.0, minAt) : 0.0;
  final rawSpan = (minAt.isFinite && maxAt.isFinite && maxAt > minAt + 0.05)
      ? (maxAt - minAt)
      : fallbackSpan;
  final span = rawSpan.clamp(0.2, 12.0);
  double r3(double v) => (v * 1000).round() / 1000.0;

  // Use non-aliasing sample fractions so 2-, 3-, and 4-fold symmetric loops
  // (e.g. 120deg/180deg icons) never land on identical visual phases.
  final raw = <double>[
    r3(t0),
    r3(t0 + span * 0.18),
    r3(t0 + span * 0.52),
    r3(hasLoop ? t0 + span * 1.27 : t0 + span),
  ];
  final unique = <double>[];
  for (final t in raw) {
    if (unique.isEmpty || (t - unique.last).abs() > 0.01) unique.add(t);
  }
  return unique.length >= 2 ? unique : null;
}

/// Stitches 2–4 captured stage PNGs (plus an optional pre-labeled [extraTile],
/// such as an onion-skin trajectory overlay) into ONE labeled 1x2 or 2x2
/// contact-sheet PNG so agents inspect motion in a single image token.
Future<String?> composeFilmstripPng(
  List<({double at, String path})> frames,
  String outputPath, {
  ({String path, String label})? extraTile,
  int tileWidth = 480,
  int tileHeight = 270,
}) async {
  final maxBase = extraTile != null ? 3 : 4;
  if (frames.length + (extraTile != null ? 1 : 0) < 2) return null;
  final count = math.min(frames.length, maxBase);
  final decoded = <({String label, ui.Image image, bool alreadyBadged})>[];
  try {
    for (var i = 0; i < count; i++) {
      final bytes = await readAgentBytes(frames[i].path);
      if (bytes == null) continue;
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: tileWidth,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      decoded.add((
        label: 't=${frames[i].at.toStringAsFixed(2)}s',
        image: frame.image,
        alreadyBadged: false,
      ));
    }
    if (extraTile != null) {
      final bytes = await readAgentBytes(extraTile.path);
      if (bytes != null) {
        final codec = await ui.instantiateImageCodec(
          bytes,
          targetWidth: tileWidth,
        );
        final frame = await codec.getNextFrame();
        codec.dispose();
        decoded.add((
          label: extraTile.label,
          image: frame.image,
          alreadyBadged: true,
        ));
      }
    }
    if (decoded.length < 2) return null;

    final cols = 2;
    final rows = decoded.length <= 2 ? 1 : 2;
    const gutter = 4;
    final totalW = cols * tileWidth + (cols - 1) * gutter;
    final totalH = rows * tileHeight + (rows - 1) * gutter;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
      Paint()..color = DarkGrey.g10,
    );

    final imgPaint = Paint()..filterQuality = ui.FilterQuality.medium;
    final badgeBg = Paint()..color = DarkGrey.g07.withValues(alpha: 0.82);
    final badgeBorder = Paint()
      ..color = DarkGrey.g100.withValues(alpha: 0.40)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (var i = 0; i < decoded.length; i++) {
      final col = i % cols;
      final row = i ~/ cols;
      final ox = col * (tileWidth + gutter).toDouble();
      final oy = row * (tileHeight + gutter).toDouble();
      final dst = Rect.fromLTWH(
        ox,
        oy,
        tileWidth.toDouble(),
        tileHeight.toDouble(),
      );
      final img = decoded[i].image;
      final src = Rect.fromLTWH(
        0,
        0,
        img.width.toDouble(),
        img.height.toDouble(),
      );
      canvas.drawImageRect(img, src, dst, imgPaint);

      if (!decoded[i].alreadyBadged) {
        final tp = TextPainter(
          text: TextSpan(
            text: decoded[i].label,
            style: const TextStyle(
              color: DarkGrey.g95,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final pill = RRect.fromRectAndRadius(
          Rect.fromLTWH(ox + 10, oy + 10, tp.width + 16, tp.height + 8),
          const Radius.circular(6),
        );
        canvas.drawRRect(pill, badgeBg);
        canvas.drawRRect(pill, badgeBorder);
        tp.paint(canvas, Offset(ox + 18, oy + 14));
      }
    }

    final picture = recorder.endRecording();
    final outImg = await picture.toImage(totalW, totalH);
    picture.dispose();
    final byteData = await outImg.toByteData(format: ui.ImageByteFormat.png);
    outImg.dispose();
    if (byteData == null) return null;

    await writeAgentBytes(outputPath, byteData.buffer.asUint8List());
    return outputPath;
  } catch (_) {
    return null;
  } finally {
    for (final d in decoded) {
      d.image.dispose();
    }
  }
}

/// Downscales a full-res stage PNG to [maxWidth] before base64 encoding so
/// LLM Vision turns stay fast and token-lean while keeping details crisp.
Future<({String data, String mimeType})?> downscalePngForVision(
  String path, {
  int maxWidth = 640,
}) async {
  final raw = await readAgentBytes(path);
  if (raw == null) return null;
  try {
    final codec = await ui.instantiateImageCodec(raw, targetWidth: maxWidth);
    final frame = await codec.getNextFrame();
    codec.dispose();
    final img = frame.image;
    final pngData = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    if (pngData == null) return readBase64Image(path);
    return (
      data: base64Encode(pngData.buffer.asUint8List()),
      mimeType: 'image/png',
    );
  } catch (_) {
    return readBase64Image(path);
  }
}

/// Returns IDs of existing layers that receive `rotate`/`scale_x`/`scale_y`
/// animation WITHOUT `x`/`y` translation keys, so we can detect off-center
/// pivot orbit drift automatically.
Set<int> _inPlaceTransformLayers(List<PanelOp> ops) {
  final out = <int>{};
  for (final o in ops) {
    if (o.op == 'update' && o.keys.isNotEmpty) {
      final hasRotScale = o.keys.any(
        (k) => k.name == 'rotate' || k.name == 'scale_x' || k.name == 'scale_y',
      );
      final hasXY = o.keys.any((k) => k.name == 'x' || k.name == 'y');
      if (hasRotScale && !hasXY) {
        if (o.layer > 0) out.add(o.layer);
        for (final id in o.layers) {
          if (id > 0) out.add(id);
        }
      }
    }
  }
  return out;
}

/// Composites 2–8 equally-spaced frames into ONE background-clean onion-skin
/// trajectory PNG and returns its path.
Future<String?> composeOnionSkinPng(
  List<({double at, String path})> frames,
  String outputPath, {
  int width = 480,
  int height = 270,
}) async {
  final res = await composeOnionSkinWithMetrics(
    frames,
    outputPath,
    width: width,
    height: height,
  );
  return res?.path;
}

/// Composites 2–8 equally-spaced frames into ONE background-clean onion-skin
/// trajectory PNG AND returns deterministic motion metrics (`movingAreaPct`):
/// estimates static background via per-pixel median so static art stays 100%
/// crisp, renders past moving pixels as time-graded semi-opaque cyan-tinted
/// ghosts, and draws the latest frame at full opacity on top.
Future<({String path, double movingAreaPct})?> composeOnionSkinWithMetrics(
  List<({double at, String path})> frames,
  String outputPath, {
  int width = 480,
  int height = 270,
}) async {
  if (frames.length < 2) return null;
  final count = math.min(frames.length, 8);
  final rawList = <Uint8List>[];
  var imgW = 0;
  var imgH = 0;
  try {
    for (var i = 0; i < count; i++) {
      final bytes = await readAgentBytes(frames[i].path);
      if (bytes == null) continue;
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: width,
        targetHeight: height,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      final img = frame.image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (imgW == 0) {
        imgW = img.width;
        imgH = img.height;
      }
      final sameSize = img.width == imgW && img.height == imgH;
      img.dispose();
      if (bd != null && sameSize) {
        rawList.add(bd.buffer.asUint8List());
      }
    }
    final n = rawList.length;
    if (n < 2 || imgW <= 0 || imgH <= 0) return null;

    // Compute per-pixel median background + ghost compositing off the UI Isolate
    // using an inline insertion sort on small N (<=8) instead of 390k List.sort calls.
    final composite = await Isolate.run(() {
      final pxCount = imgW * imgH;
      final out = Uint8List(pxCount * 4);
      final bg = Uint8List(pxCount * 4);
      final chR = Uint8List(n);
      final chG = Uint8List(n);
      final chB = Uint8List(n);
      final mid = n >> 1;

      void sortSmall(Uint8List arr) {
        for (var i = 1; i < n; i++) {
          final v = arr[i];
          var j = i - 1;
          while (j >= 0 && arr[j] > v) {
            arr[j + 1] = arr[j];
            j--;
          }
          arr[j + 1] = v;
        }
      }

      // 1. Estimate clean static background per pixel via channel median.
      for (var p = 0; p < pxCount; p++) {
        final o = p * 4;
        for (var k = 0; k < n; k++) {
          final buf = rawList[k];
          chR[k] = buf[o];
          chG[k] = buf[o + 1];
          chB[k] = buf[o + 2];
        }
        sortSmall(chR);
        sortSmall(chG);
        sortSmall(chB);
        bg[o] = out[o] = chR[mid];
        bg[o + 1] = out[o + 1] = chG[mid];
        bg[o + 2] = out[o + 2] = chB[mid];
        bg[o + 3] = out[o + 3] = 255;
      }

      // 2. Layer past moving pixels (oldest -> newest) with rising opacity & cool past-tint.
      const diffThreshold = 26;
      final movedMask = Uint8List(pxCount);
      for (var k = 0; k < n - 1; k++) {
        final buf = rawList[k];
        final progress = (k + 1) / n;
        final alpha = 0.22 + 0.42 * progress;
        final invA = 1.0 - alpha;
        final coolTint = (1.0 - progress) * 0.28;
        for (var p = 0; p < pxCount; p++) {
          final o = p * 4;
          final r = buf[o];
          final g = buf[o + 1];
          final b = buf[o + 2];
          final diff =
              (r - bg[o]).abs() + (g - bg[o + 1]).abs() + (b - bg[o + 2]).abs();
          if (diff < diffThreshold) continue;
          movedMask[p] = 1;
          final tr = (r * (1.0 - coolTint) + 40.0 * coolTint);
          final tg = (g * (1.0 - coolTint) + 170.0 * coolTint);
          final tb = (b * (1.0 - coolTint) + 235.0 * coolTint);
          out[o] = (out[o] * invA + tr * alpha).round().clamp(0, 255);
          out[o + 1] = (out[o + 1] * invA + tg * alpha).round().clamp(0, 255);
          out[o + 2] = (out[o + 2] * invA + tb * alpha).round().clamp(0, 255);
        }
      }

      // 3. Stamp the final frame's moving pixels at full opacity on top.
      final last = rawList[n - 1];
      for (var p = 0; p < pxCount; p++) {
        final o = p * 4;
        final r = last[o];
        final g = last[o + 1];
        final b = last[o + 2];
        final diff =
            (r - bg[o]).abs() + (g - bg[o + 1]).abs() + (b - bg[o + 2]).abs();
        if (diff < diffThreshold) continue;
        movedMask[p] = 1;
        out[o] = r;
        out[o + 1] = g;
        out[o + 2] = b;
        out[o + 3] = 255;
      }
      var movedPixels = 0;
      for (var p = 0; p < pxCount; p++) {
        movedPixels += movedMask[p];
      }
      return (
        out: out,
        movingAreaPct: pxCount > 0 ? (movedPixels * 100.0) / pxCount : 0.0,
      );
    });
    final out = composite.out;
    final movingAreaPct = composite.movingAreaPct;

    // Encode RGBA buffer + crisp top-left ONION badge into PNG.
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      out,
      imgW,
      imgH,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final rawImg = await completer.future;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
    );
    canvas.drawImage(rawImg, Offset.zero, Paint());
    rawImg.dispose();

    final badgeBg = Paint()..color = DarkGrey.g07.withValues(alpha: 0.82);
    final badgeBorder = Paint()
      ..color = DarkGrey.g100.withValues(alpha: 0.40)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final label =
        'ONION ${frames.first.at.toStringAsFixed(2)}–${frames[count - 1].at.toStringAsFixed(2)}s (${n}f)';
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: const TextStyle(
          color: DarkGrey.g95,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final pill = RRect.fromRectAndRadius(
      Rect.fromLTWH(10, 10, tp.width + 16, tp.height + 8),
      const Radius.circular(6),
    );
    canvas.drawRRect(pill, badgeBg);
    canvas.drawRRect(pill, badgeBorder);
    tp.paint(canvas, const Offset(18, 14));

    final picture = recorder.endRecording();
    final finalImg = await picture.toImage(imgW, imgH);
    picture.dispose();
    final pngData = await finalImg.toByteData(format: ui.ImageByteFormat.png);
    finalImg.dispose();
    if (pngData == null) return null;

    await writeAgentBytes(outputPath, pngData.buffer.asUint8List());
    return (path: outputPath, movingAreaPct: movingAreaPct);
  } catch (_) {
    return null;
  }
}
