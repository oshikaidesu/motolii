// Built-in local MCP server for ACP agents: exposes live Motolii scene state,
// arbitrary-timestamp frame rendering (image), pre-flight validated single-undo ops,
// shelf search, code hot-reload with compiler feedback, Vism panel docking,
// export/pack, and host TypeScript API references.
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:motolii/storage/agent/acp_protocol_types.dart'
    show HttpHeader, McpServer, McpServerHttp;

import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerBoundsOf;
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/agent/agent_files.dart'
    show readBase64Image, resolveAgentWorkspacePath;
import 'package:motolii/storage/agent/agent_mcp_transport.dart';
import 'package:motolii/storage/agent/reference_intake.dart'
    show fetchReferenceFromUrl;
import 'package:motolii/storage/agent/reference_video_intake.dart'
    show
        NormalizedCrop,
        extractReferenceVideoAssets,
        isReferenceVideoPath,
        isReferenceVideoUrl;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show makeFolder, pruneCacheEntries;
import 'package:motolii/storage/shelf/shelf_tags_file.dart'
    show ownTagsOf, updateOwnTags;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show PanelOp, parsePanelList;
import 'package:motolii/workspace/state/extensions/mcp/reference_analysis.dart'
    show analyzeReferenceImage;
import 'package:motolii/workspace/state/extensions/mcp/video_reference_analysis.dart'
    show analyzeExtractedVideoReference;
import 'package:motolii/workspace/inspector_feed/cards.dart' show valueCards;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart'
    show codeOfCard;
import 'package:motolii/workspace/state/extensions/mcp/agent_context.dart'
    show cardValueLines, sceneHasAudio;
import 'package:motolii/workspace/state/extensions/mcp/shelf_curation.dart'
    show
        AgentEffectEntry,
        browseFontsForAgent,
        composeFontSheetPng,
        rankSimilarEffects;
import 'package:motolii/workspace/state/extensions/custom_panel/custom_panel_service.dart'
    show
        customPanelCtxJson,
        customPanelListRaw,
        invalidateShelfCaches,
        openVismPanelInDock;
import 'package:motolii/workspace/state/extensions/custom_panel/panel_ops_async.dart'
    show applyPanelOpsAsync;
import 'package:motolii/workspace/state/document/expression_engine.dart'
    show readCodeFile;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show engineFolder, ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/extensions/mcp/motolii_ops_schema.dart'
    show
        motoliiMcpInstructions,
        motoliiOpsReference,
        motoliiPropsReferenceByKind,
        motoliiValidKinds,
        motoliiValidOps;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/storage/io/disk.dart'
    show filesIn, readBytesOrNullAsync, readText;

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
  int _closeGen = 0;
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

  /// Shuts down the loopback MCP HTTP server and removes its discovery file.
  Future<void> close() async {
    _closeGen++;
    final t = _transport;
    final pending = _starting;
    _transport = null;
    _starting = null;
    if (t != null) await t.close();
    if (pending != null) {
      final late = await pending;
      if (late != null && !identical(late, t)) {
        await late.close();
      }
    }
  }

  Motolii? _liveEngine(WorkspaceController ws) {
    final cur = ws.inside;
    return (cur != null && !cur.isClosed) ? cur : null;
  }

  String _workspaceCwd(WorkspaceController ws) =>
      (ws.documentFolder != null && ws.documentFolder!.isNotEmpty)
      ? ws.documentFolder!
      : ownFolder();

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
    final gen = _closeGen;
    try {
      final started = await AgentMcpTransport.start(
        listTools: _toolSchemas,
        callTool: _callTool,
        instructions: motoliiMcpInstructions,
        discoveryPath: '${ownFolder()}/mcp_live.json',
      );
      if (gen != _closeGen) {
        await started.close();
        return null;
      }
      return _transport = started;
    } catch (_) {
      if (gen == _closeGen) _starting = null;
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

  static List<String> get _mcpOpEnum => [
    for (final op in motoliiValidOps)
      if (op != 'preset_save' && op != 'preset_delete') op,
  ];

  static List<String> get _mcpKindEnum => motoliiValidKinds.toList();

  static Map<String, Object?> _childSchema() => {
    'type': 'object',
    'properties': {
      'op': {
        'type': 'string',
        'enum': ['add', 'group'],
      },
      'name': {'type': 'string'},
      'kind': {'type': 'string', 'enum': _mcpKindEnum},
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

  static List<Map<String, Object?>> _toolSchemas() => [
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
      'description':
          'Render stage PNG(s) at `at` or `times` (up to 4 timestamps).',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'at': {'type': 'number'},
          'times': {
            'type': 'array',
            'items': {'type': 'number'},
          },
        },
      },
    },
    {
      'name': 'apply_ops',
      'title': 'Apply Scene Ops',
      'annotations': _writeAnnotations,
      'description': 'Validate & apply ops atomically in a single undo step and capture preview PNG(s).',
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
                'op': {'type': 'string', 'enum': _mcpOpEnum},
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
                'kind': {'type': 'string', 'enum': _mcpKindEnum},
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
                'children': {'type': 'array', 'items': _childSchema()},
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
      'annotations': _writeAnnotations,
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
    _analyzeReferenceSchema(),
  ];

  static Map<String, Object?> _analyzeReferenceSchema() => {
    'name': 'analyze_reference',
    'title': 'Analyze Reference Image or Video',
    'annotations': _readOnlyAnnotations,
    'description': 'Analyze image/video path or URL: HEX palette, layout, plus for video/YouTube: cached MP4, contact & diff sheets, cadence, spikes, onsets, Bloom/RGB-split/grain/flash metrics.',
    'inputSchema': {
      'type': 'object',
      'properties': {
        'path': {'type': 'string'},
        'url': {'type': 'string'},
        'from': {'type': 'number', 'description': 'Start sec (default 0).'},
        'duration': {
          'type': 'number',
          'description': 'Span sec (default 4, max 30).',
        },
        'fps': {
          'type': 'number',
          'description': 'Sample FPS (auto, or 12..24 on short cuts).',
        },
        'crop': {
          'type': 'array',
          'description': 'Normalized [x,y,w,h] 0..1.',
          'items': {'type': 'number'},
        },
      },
    },
  };

  static Map<String, Object?> _text(String s, {bool isError = false}) => {
    if (isError) 'isError': true,
    'content': [
      {'type': 'text', 'text': s},
    ],
  };

  /// Returns a list aligned 1:1 with [timestamps]; failed frames are `null`.
  Future<List<({double at, String path, String data, String mimeType})?>>
  _captureFrames(
    WorkspaceController ws,
    List<double?> timestamps,
    String prefix, {
    bool restorePlayhead = false,
    bool encodeBase64 = true,
  }) async {
    final m = _liveEngine(ws);
    if (m == null) {
      return List<
        ({double at, String path, String data, String mimeType})?
      >.filled(timestamps.length, null);
    }
    final fps = ws.composition.frameRate > 0 ? ws.composition.frameRate : 60;
    final origFrame = ws.frame;
    final origSec = origFrame / fps;
    final dir = '${ownFolder()}/programs/agent/_mcp';
    makeFolder(dir);
    final out =
        List<({double at, String path, String data, String mimeType})?>.filled(
          timestamps.length,
          null,
        );
    var moved = false;
    try {
      for (var i = 0; i < timestamps.length; i++) {
        if (!identical(ws.inside, m) || m.isClosed) break;
        final rawSec = timestamps[i];
        final sec = (rawSec != null && rawSec.isFinite) ? rawSec : null;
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
        if (encodeBase64) {
          final img = await downscalePngForVision(file);
          if (img != null) {
            out[i] = (
              at: sec ?? (ws.frame / fps),
              path: file,
              data: img.data,
              mimeType: img.mimeType,
            );
          }
        } else {
          out[i] = (
            at: sec ?? (ws.frame / fps),
            path: file,
            data: '',
            mimeType: 'image/png',
          );
        }
      }
    } finally {
      if (restorePlayhead && moved && identical(ws.inside, m) && !m.isClosed) {
        ws.frame = origFrame;
        m.at(origSec);
        ws.reread();
      }
      // Keep the most recent 40 temporary MCP captures by mtime so disk usage stays bounded.
      try {
        pruneCacheEntries(dir, extension: '.png', keep: 40, maxAge: null);
      } catch (_) {}
    }
    return out;
  }

  Future<Map<String, Object?>> _callTool(
    String name,
    Map<String, Object?> args,
  ) async {
    final ws = _ws;
    final m = ws == null ? null : _liveEngine(ws);
    if (ws == null || m == null) {
      return _text('No open Motolii project.', isError: true);
    }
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
