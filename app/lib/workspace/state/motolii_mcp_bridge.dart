// Built-in local MCP server for ACP agents: exposes live Motolii scene state,
// arbitrary-timestamp frame rendering (image), pre-flight validated single-undo ops,
// shelf search, code hot-reload with compiler feedback, Vism panel docking,
// export/pack, and host TypeScript API references.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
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
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/skin/tokens.dart' show DarkGrey;
import 'package:motolii/storage/agent_files.dart'
    show readAgentBytes, readBase64Image, readOptionalTextFile, writeAgentBytes;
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
        layerStageRect,
        openVismPanelInDock;
import 'package:motolii/workspace/state/document/expression_engine.dart'
    show readCodeFile;
import 'package:motolii/workspace/state/engine_access.dart'
    show engineFolder, ownFolder, shelvesFolder;
import 'package:motolii/workspace/state/motolii_ops_schema.dart'
    show
        motoliiMcpInstructions,
        motoliiOpsReference,
        motoliiPropsReferenceByKind;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Singleton loopback MCP server attached to the active [WorkspaceController].
class MotoliiMcpBridge {
  MotoliiMcpBridge._();
  static final instance = MotoliiMcpBridge._();

  AgentMcpTransport? _transport;
  Future<AgentMcpTransport?>? _starting;
  WorkspaceController? _ws;
  Future<void> _mutationChain = Future<void>.value();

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
      'name': {
        'type': 'string',
        'description': 'Keyframeable property name (e.g. trim, trim_begin, x, y, scale_x, scale_y, rotate, opacity, size, stroke_width).',
      },
      'at': {'type': 'number', 'description': 'Timestamp in seconds.'},
      'value': {'type': 'number', 'description': 'Numeric value at `at`.'},
      'ease': {
        'type': 'string',
        'description': 'Optional easing (e.g. "Bezier 0.16 1 0.3 1").',
      },
    },
  };

  static const _propsSchema = <String, Object?>{
    'type': 'object',
    'description': 'Unified property map (numeric & string mixed — auto-routed to engine types, strips `#` on colors, accepts align "left"|"center"|"right" or 0|0.5|1, and normalizes common CSS/AE aliases).',
    'properties': {
      'name': {'type': 'string'},
      'space': {
        'type': 'string',
        'enum': ['2d', '2.5d', '3d'],
      },
      'x': {'type': 'number'},
      'y': {'type': 'number'},
      'z': {'type': 'number'},
      'scale_x': {'type': 'number'},
      'scale_y': {'type': 'number'},
      'scale_z': {'type': 'number'},
      'rotate': {'type': 'number'},
      'opacity': {'type': 'number', 'minimum': 0, 'maximum': 1},
      'fill': {
        'type': 'string',
        'description': '6-hex color (no #) or "none" for hollow shapes.',
      },
      'stroke': {'type': 'string', 'description': '6-hex color (no #).'},
      'stroke_width': {'type': 'number'},
      'wide': {'type': 'number'},
      'tall': {'type': 'number'},
      'round': {'type': 'number', 'minimum': 0, 'maximum': 0.5},
      'trim': {'type': 'number', 'minimum': 0, 'maximum': 1},
      'trim_begin': {'type': 'number', 'minimum': 0, 'maximum': 1},
      'trim_offset': {'type': 'number'},
      'heads': {
        'type': 'string',
        'enum': ['none', 'end', 'start', 'both'],
      },
      'head_size': {'type': 'number'},
      'head_shape': {'type': 'string'},
      'path': {
        'type': 'string',
        'description': 'SVG path d string for file:"path".',
      },
      'text': {'type': 'string'},
      'file': {
        'type': 'string',
        'description': 'Font path on text layers (omit for default font).',
      },
      'size': {
        'type': 'number',
        'description': 'Stage-unit text scale (~0.10 micro, ~0.50 giant).',
      },
      'align': {
        'description':
            '0=left, 0.5=center, 1=right (or "left"|"center"|"right").',
      },
      'letter_spacing': {
        'type': 'number',
        'description': 'Thousandths of an em (-20 tight, 80 wide).',
      },
      'line_spacing': {
        'type': 'number',
        'description': 'Line-height multiplier (default 1.2).',
      },
      'wrap': {
        'type': 'string',
        'enum': ['none', 'character', 'word', 'smart', 'ellipsis', 'vertical'],
      },
      'wrap_at': {'type': 'number'},
      'writing': {
        'type': 'string',
        'enum': ['horizontal', 'vertical'],
      },
      'split': {
        'type': 'string',
        'enum': ['none', 'letters', 'words', 'lines'],
      },
      'start': {'type': 'number'},
      'duration': {'type': 'number'},
    },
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
      'file': {
        'type': 'string',
        'description': 'Shape subtype (rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer), solid subtype (cube|ball|ring|gem|sketch), light subtype (sun|point|spot), or absolute file path. Omit for default font on text.',
      },
      'props': _propsSchema,
      'set': {'type': 'object'},
      'say': {'type': 'object'},
      'keys': {'type': 'array', 'items': _keySchema},
      'fx': {'description': 'Shader/expression file path or array of paths.'},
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
      'description':
          'Read the complete live Motolii scene AND current stage preview PNG in one call (set preview=false for JSON only). '
          'Layers are listed FRONT-TO-BACK (index 0 = top/foreground, last = bottom/background) with exact stage-unit bounds '
          '(comp.left..right, comp.bottom..top, comp.safe*, comp.fullFrameImageScale) and per-layer rect, space, parent, order, fill, text, font, fx.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'preview': {
            'type': 'boolean',
            'description': 'Defaults to true: includes the live stage PNG right in the response so you can see the stage anytime in 1 call.',
          },
          'at': {
            'type': 'number',
            'description': 'Optional timestamp in seconds to seek before capturing the preview PNG.',
          },
        },
      },
    },
    {
      'name': 'render_frame',
      'title': 'Render Stage Frame(s)',
      'annotations': _readOnlyAnnotations,
      'description': 'Render the Motolii stage at one timestamp (`at`) or up to 4 timestamps (`times`, e.g. [0.1, 0.35, 0.6]) and return PNG image(s) directly so you can inspect both layout and motion.',
      'inputSchema': {
        'type': 'object',
        'properties': {
          'at': {
            'type': 'number',
            'description':
                'Timestamp in seconds (defaults to current playhead).',
          },
          'times': {
            'type': 'array',
            'items': {'type': 'number'},
            'description': 'Optional list of up to 4 timestamps in seconds to capture a motion strip in one call.',
          },
          'filmstrip': {
            'type': 'boolean',
            'description': 'When true with 2–4 `times`, stitches frames into ONE labeled 2x2 contact-sheet PNG (saves tokens while showing motion progression clearly).',
          },
        },
      },
    },
    {
      'name': 'apply_ops',
      'title': 'Apply Atomic Scene Ops',
      'annotations': _writeAnnotations,
      'description':
          'Pre-flight validate (0ms) and apply one or more Motolii operations atomically in a single undo step, returning `created` layer IDs + live `rect`s AND rendered preview PNG(s) immediately. '
          'For multi-element graphics, marks, or full compositions (including `<defs>` `<use>`/`<symbol>` patterns, `<linearGradient>`/`<radialGradient>`, `<clipPath>`/`<mask>` -> native `group_mask`, CSS `@keyframes` & SMIL `<animate>`/`<animateTransform>` animations, and `<image href="/abs/path.png" .../>`), pass ONE `1920x1080` `<svg>` directly via `{"op":"import_svg","svg":"<svg viewBox=\\"0 0 1920 1080\\">...</svg>"}` (or `"file":"/abs/path.svg"`). You can also attach CSS Flexbox/Grid expressions (`fx:"flex_row.css"` / `"bento_grid.css"`) to any `op:"group"` for live Taffy auto-layout! '
          'Or use compact `op:"group"` (with nested `children`) and a single unified `props: {...}` map, and `op:"update"` with `layer` + `props`/`keys` to tweak existing layers.',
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
                  'description': 'Target layer ID (0 = stage, -1 = most recently added layer). Required for update/set/say/raise/key/remove.',
                },
                'name': {
                  'type': 'string',
                  'description': 'Group/layer name (group/add), property name (flat set/say/key), recipe name (create), or engine verb (later).',
                },
                'value': {
                  'description': 'Numeric value for flat set/key/raise/play (strings also accepted).',
                },
                'word': {
                  'type': 'string',
                  'description': 'String value for flat say.',
                },
                'svg': {
                  'type': 'string',
                  'description': 'Inline `<svg viewBox="0 0 1920 1080">...</svg>` markup for `op:"import_svg"` (compiled into editable native Motolii groups, path shapes, text, and image layers).',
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
                  ],
                },
                'file': {
                  'type': 'string',
                  'description': 'Shape subtype (rect|circle|polygon|star|line|null|ring|arc|arrow|squircle|cog|path|spiral|chamfer), solid subtype (cube|ball|ring|gem|sketch), light subtype (sun|point|spot), or absolute file path.',
                },
                'props': _propsSchema,
                'set': {
                  'type': 'object',
                  'description': 'Legacy alias for numeric properties (prefer unified `props`).',
                },
                'say': {
                  'type': 'object',
                  'description': 'Legacy alias for string properties (prefer unified `props`).',
                },
                'keys': {
                  'type': 'array',
                  'description': 'Inline keyframes for group/add/update.',
                  'items': _keySchema,
                },
                'fx': {
                  'description': 'Shader/expression file path (string or array of strings).',
                },
                'raise': {
                  'type': 'number',
                  'description': 'Relative stacking offset (+N forward, -N behind). Prefer semantic `place`, `behind`, or `above`.',
                },
                'place': {
                  'type': 'string',
                  'enum': ['back', 'front'],
                  'description': 'Semantic layer stacking: "back" puts the whole group/layer behind ALL existing layers (for backdrop typography behind hero); "front" brings it to the front (for foreground HUD).',
                },
                'behind': {
                  'type': 'integer',
                  'description': 'Place this group/layer immediately behind the given layer ID.',
                },
                'above': {
                  'type': 'integer',
                  'description': 'Place this group/layer immediately in front of the given layer ID.',
                },
                'children': {
                  'type': 'array',
                  'description': 'Child layer specs nested inside `group` (each defaults to op:"add", auto-parented).',
                  'items': _childSchema,
                },
                'at': {
                  'type': 'number',
                  'description': 'Timestamp in seconds (for flat key / time).',
                },
                'ease': {
                  'type': 'string',
                  'description':
                      'Optional easing (e.g. "Bezier 0.16 1 0.3 1").',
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
            'description': 'Defaults to true: automatically renders and returns updated stage PNG(s).',
          },
          'previewAt': {
            'type': 'number',
            'description': 'Optional timestamp in seconds for the returned preview PNG (e.g. 0.6 to inspect landed keyframes).',
          },
          'previewTimes': {
            'type': 'array',
            'items': {'type': 'number'},
            'description': 'Optional list of up to 4 timestamps in seconds (e.g. [0.0, 0.5, 1.2, 2.5]). When omitted on animated ops, Motolii automatically captures a labeled 4-frame 2x2 filmstrip PNG.',
          },
          'filmstrip': {
            'type': 'boolean',
            'description': 'When true with multiple `previewTimes`, stitches them into ONE labeled contact-sheet PNG.',
          },
        },
      },
    },
    {
      'name': 'read_layer_cards',
      'title': 'Read Layer Inspector Cards',
      'annotations': _readOnlyAnnotations,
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
      'title': 'Search Built-in Shelves',
      'annotations': _readOnlyAnnotations,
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
      'title': 'Hot-Reload Code File',
      'annotations': _writeAnnotations,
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
      'title': 'Open Vism Panel',
      'annotations': _writeAnnotations,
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
      'title': 'Export Still or Project Pack',
      'annotations': _writeAnnotations,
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
      'title': 'Read Motolii API & Property Reference',
      'annotations': _readOnlyAnnotations,
      'description': 'Get exact Motolii documentation: `ops` (apply_ops cookbook), `props` (complete property table by layer kind), `host` (motolii-host.d.ts), `ui` (motolii-ui.d.ts), `ae` (AE expression globals), or `paths`.',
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
  }) async {
    final m = ws.inside!;
    final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
    final origFrame = ws.frame;
    final origSec = origFrame / fps;
    final dir = '${ownFolder()}/programs/fx/_mcp';
    makeFolder(dir);
    final out = <({double at, String path, String data, String mimeType})>[];
    var moved = false;
    for (var i = 0; i < timestamps.length; i++) {
      final sec = timestamps[i];
      if (sec != null) {
        moved = true;
        ws.frame = (sec * fps).round();
        m.at(sec);
        await Future<void>.delayed(const Duration(milliseconds: 90));
        ws.reread();
      } else if (i == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 90));
        ws.reread();
      }
      final file =
          '$dir/${prefix}_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}_$i.png';
      if (!m.still(file)) continue;
      final img = readBase64Image(file);
      if (img != null) {
        out.add((
          at: sec ?? (ws.frame / fps),
          path: file,
          data: img.data,
          mimeType: img.mimeType,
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
        final wantPreview = args['preview'] != false;
        var frames =
            <({double at, String path, String data, String mimeType})>[];
        if (wantPreview) {
          final atArg = args['at'] is num
              ? (args['at'] as num).toDouble()
              : null;
          frames = await _serialized(
            () => _captureFrames(ws, [atArg], 'scene', restorePlayhead: true),
          );
        }
        final scene = jsonDecode(customPanelCtxJson(ws, const {})) as Map;
        final fps = WorkspaceController.fps > 0 ? WorkspaceController.fps : 60;
        final (workFrom, workTo) = ws.work;
        scene['stackOrder'] = 'layers[0] is FRONT-MOST (top of timeline / foreground); last layer is BACK-MOST (bottom of timeline / behind hero).';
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
          if (frames.isNotEmpty) 'previewPng': frames.first.path,
        };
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
          final times = <double?>[];
          if (args['times'] is List) {
            for (final t in (args['times'] as List).take(4)) {
              if (t is num) times.add(t.toDouble());
            }
          }
          if (times.isEmpty) {
            times.add(
              args['at'] is num ? (args['at'] as num).toDouble() : null,
            );
          }
          final frames = await _captureFrames(
            ws,
            times,
            'frame',
            restorePlayhead: true,
          );
          if (frames.isEmpty) {
            return _text('Failed to render stage frame.', isError: true);
          }
          final wantStrip = args['filmstrip'] == true && frames.length >= 2;
          ({String path, String data, String mimeType})? strip;
          if (wantStrip) {
            final dir = '${ownFolder()}/programs/fx/_mcp';
            final stripPath =
                '$dir/strip_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.png';
            final composed = await composeFilmstripPng([
              for (final f in frames) (at: f.at, path: f.path),
            ], stripPath);
            if (composed != null) {
              final img = readBase64Image(composed);
              if (img != null) {
                strip = (
                  path: composed,
                  data: img.data,
                  mimeType: img.mimeType,
                );
              }
            }
          }
          return {
            'content': [
              {
                'type': 'text',
                'text': jsonEncode({
                  'ok': true,
                  if (strip != null) 'filmstripPath': strip.path,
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
              if (strip != null)
                {
                  'type': 'image',
                  'data': strip.data,
                  'mimeType': strip.mimeType,
                }
              else
                for (final f in frames)
                  {'type': 'image', 'data': f.data, 'mimeType': f.mimeType},
            ],
          };
        });

      case 'apply_ops':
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
          final res = await applyPanelOpsAsync(ws, parsed);
          final ok = res.ok;
          final why = res.error;
          final notice = args['notice']?.toString() ?? '';
          if (ok && notice.isNotEmpty) ws.notice = notice;
          final wantPreview = ok && args['preview'] != false;
          var frames =
              <({double at, String path, String data, String mimeType})>[];
          ({String path, String data, String mimeType})? filmstrip;
          if (wantPreview) {
            final times = <double?>[];
            var autoStrip = false;
            if (args['previewTimes'] is List) {
              for (final t in (args['previewTimes'] as List).take(4)) {
                if (t is num) times.add(t.toDouble());
              }
            }
            if (times.isEmpty && args['previewAt'] is num) {
              times.add((args['previewAt'] as num).toDouble());
            }
            if (times.isEmpty) {
              final autoTimes = inferAutoFilmstripTimes(parsed);
              if (autoTimes != null && autoTimes.length >= 2) {
                times.addAll(autoTimes);
                autoStrip = true;
              } else {
                times.add(null);
              }
            }
            frames = await _captureFrames(
              ws,
              times,
              'apply',
              restorePlayhead: autoStrip,
            );
            final stitch =
                (autoStrip || args['filmstrip'] == true) && frames.length >= 2;
            if (stitch) {
              final dir = '${ownFolder()}/programs/fx/_mcp';
              final stripPath =
                  '$dir/apply_strip_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}.png';
              final composed = await composeFilmstripPng([
                for (final f in frames) (at: f.at, path: f.path),
              ], stripPath);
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
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
          // Enrich newly created layers with their live rendered stage-unit `rect`s
          // and auto-warn if any created layer clips outside the stage frame.
          final pt = m.point;
          final halfW = pt > 0
              ? WorkspaceController.comp.width / (2 * pt)
              : 0.0;
          final halfH = pt > 0
              ? WorkspaceController.comp.height / (2 * pt)
              : 0.0;
          final allWarnings = [...res.warnings];
          final createdWithRects = <Map<String, Object?>>[];
          for (final c in res.created) {
            Map<String, double>? rect;
            if (c['id'] case final int id) {
              rect = layerStageRect(ws, id);
              if (rect != null &&
                  halfW > 0 &&
                  halfH > 0 &&
                  c['kind'] != 'group') {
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
            }
            createdWithRects.add({...c, 'rect': ?rect});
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
            if (frames.isNotEmpty)
              'previewTimes': [
                for (final f in frames) double.parse(f.at.toStringAsFixed(3)),
              ],
            if (frames.isNotEmpty)
              'previewPaths': [for (final f in frames) f.path],
            'layerCount': ws.layers.length,
            'selected': ws.many.isNotEmpty ? ws.many.toList() : [?ws.selected],
            'frame': ws.frame,
          });
          return {
            if (!ok) 'isError': true,
            'content': [
              {'type': 'text', 'text': payload},
              if (filmstrip != null)
                {
                  'type': 'image',
                  'data': filmstrip.data,
                  'mimeType': filmstrip.mimeType,
                }
              else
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
        return _serialized(() async {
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
    for (final k in o.keys) {
      hasMotion = true;
      if (k.at < minAt) minAt = k.at;
      if (k.at > maxAt) maxAt = k.at;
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

/// Stitches 2–4 captured stage PNGs into ONE labeled 1x2 or 2x2 contact-sheet
/// PNG (with crisp timestamp badges) so agents can inspect motion progression
/// in a single image token.
Future<String?> composeFilmstripPng(
  List<({double at, String path})> frames,
  String outputPath, {
  int tileWidth = 640,
  int tileHeight = 360,
}) async {
  if (frames.length < 2) return null;
  final count = math.min(frames.length, 4);
  final decoded = <({double at, ui.Image image})>[];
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
      decoded.add((at: frames[i].at, image: frame.image));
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

      final label = 't=${decoded[i].at.toStringAsFixed(2)}s';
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
        Rect.fromLTWH(ox + 10, oy + 10, tp.width + 16, tp.height + 8),
        const Radius.circular(6),
      );
      canvas.drawRRect(pill, badgeBg);
      canvas.drawRRect(pill, badgeBorder);
      tp.paint(canvas, Offset(ox + 18, oy + 14));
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
