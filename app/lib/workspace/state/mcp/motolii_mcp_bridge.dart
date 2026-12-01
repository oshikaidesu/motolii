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

import 'package:motolii/bridge/motolii.dart' show Motolii;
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
    show deleteFile, listFilesIn, makeFolder, readTextIfThere;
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

part 'motolii_mcp_edit_tools.dart';
part 'motolii_mcp_scene_tools.dart';
part 'motolii_mcp_shelf_tools.dart';
part 'motolii_mcp_visuals.dart';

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

  /// Releases the reference to a disposing [WorkspaceController] so it can be garbage-collected.
  void detach(WorkspaceController ws) {
    if (identical(_ws, ws)) _ws = null;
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
    final m = ws.inside;
    if (m == null || m.isClosed) return const [];
    final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
    final origFrame = ws.frame;
    final origSec = origFrame / fps;
    final dir = '${ownFolder()}/programs/agent/_mcp';
    makeFolder(dir);
    final out = <({double at, String path, String data, String mimeType})>[];
    var moved = false;
    try {
      for (var i = 0; i < timestamps.length; i++) {
        if (!identical(ws.inside, m) || m.isClosed) break;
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
            (i == 0 ||
                i == timestamps.length ~/ 2 ||
                i == timestamps.length - 1);
        if (checkCenter) {
          m.changes();
          if (sec != null) {
            for (
              var retry = 0;
              retry < 3 && (m.now - sec).abs() > 0.5 / fps;
              retry++
            ) {
              await Future<void>.delayed(const Duration(milliseconds: 16));
              if (!identical(ws.inside, m) || m.isClosed) break;
              m.changes();
            }
          }
          if (!identical(ws.inside, m) || m.isClosed) break;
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
    } finally {
      if (restorePlayhead && moved && identical(ws.inside, m) && !m.isClosed) {
        ws.frame = origFrame;
        m.at(origSec);
        ws.reread();
      }
      // Keep the most recent 40 temporary MCP captures so disk usage stays bounded.
      try {
        final existing = listFilesIn(dir)
            .where((p) => p.endsWith('.png'))
            .toList();
        if (existing.length > 40) {
          for (final old in existing.take(existing.length - 40)) {
            deleteFile(old);
          }
        }
      } catch (_) {}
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
    return switch (name) {
      'get_scene' => _toolGetScene(ws, m, args),
      'render_frame' => _toolRenderFrame(ws, m, args),
      'apply_ops' => _toolApplyOps(ws, m, args),
      'read_layer_cards' => _toolReadLayerCards(ws, m, args),
      'list_shelves' => _toolListShelves(ws, m, args),
      'tag_shelf_item' => _toolTagShelfItem(ws, m, args),
      'reload_file' => _toolReloadFile(ws, m, args),
      'open_panel' => _toolOpenPanel(ws, m, args),
      'export_media' => _toolExportMedia(ws, m, args),
      'get_host_reference' => _toolGetHostReference(ws, m, args),
      'analyze_reference' => _toolAnalyzeReference(ws, m, args),
      _ => Future.value(_text('Unknown tool: $name', isError: true)),
    };
  }
}
