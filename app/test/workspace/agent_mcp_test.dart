// Tests for Motolii's built-in loopback MCP transport, custom ACP agent
// discovery, ACP text/image file helpers, and unrestricted PanelOp parsing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:acpd/acpd.dart'
    show
        SessionConfigBooleanOption,
        SessionConfigOptionCategory,
        SessionConfigSelectOption,
        SessionConfigSelectOptionValue,
        SessionConfigUngroupedOptions,
        TextContentBlock;
import 'package:acpd_io/acpd_io.dart' show AcpAgentConfig;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/custom_card_body.dart' show CardParamNames;
import 'package:motolii/storage/agent/agent_files.dart';
import 'package:motolii/storage/agent/agent_mcp_transport.dart';
import 'package:motolii/storage/shelf/shelf_tags_file.dart'
    show canonicalShelfTagId, ownTagsAt, updateOwnTags;
import 'package:motolii/workspace/commands/keymap.dart' show activatorOf;
import 'package:motolii/storage/agent/reference_intake.dart'
    show
        detectMotoliiTarget,
        extractImageUrlFromHtml,
        extractProjectNameCandidates,
        extractReferenceUrls,
        githubBlobToRawUrl,
        isReferenceImageUrl,
        matchAuthorGitHubRepo,
        parseFxTwitterResponse,
        parseTwitterStatusUrl;
import 'package:motolii/widgets/custom_ui/panel_node.dart'
    show parsePanelOpsJson;
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_pane.dart'
    show AgentStarterPrompts;
import 'package:motolii/workspace/agent/agent_registry.dart' show agentRegistry;
import 'package:motolii/workspace/agent/agent_settings.dart';
import 'package:motolii/workspace/agent/layer_code.dart'
    show
        MotoliiGuideMode,
        ReferenceMode,
        ownedFor,
        ReferenceModeX,
        buildMotoliiGuide,
        composerHintFor,
        isCodeWorkspace;
import 'package:motolii/workspace/agent/reference_analysis.dart'
    show analyzeReferenceRgba;
import 'package:motolii/workspace/dock/common/shelf_tags.dart' show ShelfTags;
import 'package:motolii/workspace/state/mcp/shelf_curation.dart'
    show AgentEffectEntry, AgentFontEntry, rankFonts, rankSimilarEffects;
import 'package:motolii/workspace/state/mcp/system1_router.dart'
    show routeHeuristic, routeWithEmbeddings;
import 'package:motolii/workspace/state/custom_panel/custom_panel_service.dart'
    show normalizePanelColorWord;
import 'package:motolii/workspace/state/svg_import/svg_to_motolii_ops.dart'
    show compileSvgToPanelOps;
import 'package:motolii/workspace/state/mcp/motolii_mcp_bridge.dart'
    show
        MotoliiMcpBridge,
        composeFilmstripPng,
        composeOnionSkinPng,
        composeOnionSkinWithMetrics,
        inferAutoFilmstripTimes;
import 'package:motolii/workspace/state/mcp/motolii_ops_schema.dart'
    show
        motoliiMcpInstructions,
        motoliiPropsReferenceByKind,
        validateAndNormalizeOps;
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart'
    show isVismPackPath, readVismPack, vismPackCells;
import 'package:motolii/workspace/state/workspace_controller.dart';

class _PassthroughHttpOverrides extends HttpOverrides {}

Future<(int, Map<String, Object?>?)> _postJson(
  String url,
  Object body, {
  String? bearer,
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse(url));
    req.headers.contentType = ContentType.json;
    if (bearer != null) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
    }
    req.write(jsonEncode(body));
    final res = await req.close();
    final text = await utf8.decoder.bind(res).join();
    return (
      res.statusCode,
      text.trim().isEmpty ? null : jsonDecode(text) as Map<String, Object?>,
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  test(
    'AgentMcpTransport serves authenticated MCP initialize, list, and call',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final transport = await AgentMcpTransport.start(
          listTools: () => [
            {
              'name': 'echo',
              'description': 'Echo input',
              'inputSchema': {'type': 'object'},
            },
          ],
          callTool: (name, args) => {
            'content': [
              {'type': 'text', 'text': '$name:${args['msg']}'},
            ],
          },
        );
        addTearDown(transport.close);

        // Rejects missing/wrong token.
        final (unauthCode, _) = await _postJson(transport.url, {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'ping',
        });
        expect(unauthCode, HttpStatus.unauthorized);

        // Initialize + tools/list + tools/call with valid Bearer token.
        final (initCode, initBody) = await _postJson(transport.url, {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': {},
        }, bearer: transport.token);
        expect(initCode, HttpStatus.ok);
        expect((initBody?['result'] as Map)['serverInfo'], {
          'name': 'motolii',
          'version': '1.0.0',
        });

        final (listCode, listBody) = await _postJson(transport.url, {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
        }, bearer: transport.token);
        expect(listCode, HttpStatus.ok);
        final tools = ((listBody?['result'] as Map)['tools'] as List);
        expect(tools.length, 1);
        expect((tools.first as Map)['name'], 'echo');

        final (callCode, callBody) = await _postJson(transport.url, {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': {
            'name': 'echo',
            'arguments': {'msg': 'hello'},
          },
        }, bearer: transport.token);
        expect(callCode, HttpStatus.ok);
        final content = ((callBody?['result'] as Map)['content'] as List);
        expect((content.first as Map)['text'], 'echo:hello');
      }, _PassthroughHttpOverrides());
    },
  );

  test(
    'agent_files reads line slices, writes files, and loads custom ACP agents',
    () async {
      final tmp = Directory.systemTemp.createTempSync('motolii_acp_test_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final txt = '${tmp.path}/nested/demo.txt';
      writeAgentTextFile(txt, 'a\nb\nc\nd');
      expect(readAgentTextFile(txt, line: 2, limit: 2), 'b\nc');

      // Write custom.json and cached empty registry.json so agentRegistry stays offline-safe.
      writeAgentTextFile(
        '${tmp.path}/agents/custom.json',
        jsonEncode([
          {
            'id': 'local-ollama',
            'name': 'Local Ollama ACP',
            'description': 'Offline local agent',
            'command': 'ollama-acp',
            'args': ['--model', 'qwen2.5-coder'],
            'env': {'OLLAMA_HOST': 'http://127.0.0.1:11434'},
          },
        ]),
      );
      writeAgentTextFile('${tmp.path}/agents/registry.json', '{"agents":[]}');

      final entries = await agentRegistry(tmp.path);
      expect(entries.any((e) => e.id == 'local-ollama'), isTrue);
      final custom = entries.firstWhere((e) => e.id == 'local-ollama');
      expect(custom.name, 'Local Ollama ACP');
      expect(custom.method, 'custom');
      expect(custom.installed, isTrue);
      expect(custom.line, ['ollama-acp', '--model', 'qwen2.5-coder']);
      expect(custom.env['OLLAMA_HOST'], 'http://127.0.0.1:11434');
    },
  );

  test('parsePanelOpsJson accepts stage layer 0, create, open_panel, and raw later ops', () {
    final res = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {'op': 'set', 'layer': 0, 'name': 'bpm', 'value': 128},
          {'op': 'create', 'word': 'Glow Title'},
          {'op': 'open_panel', 'file': '/tmp/my_tool.js'},
          {
            'op': 'later',
            'name': 'mark',
            'layer': 0,
            'word': 'Chorus',
            'at': 4.5,
          },
        ],
        'notice': 'Stage updated',
      }),
    );
    expect(res.error, isNull);
    expect(res.ops.length, 4);
    expect(res.ops[0].layer, 0);
    expect(res.ops[0].name, 'bpm');
    expect(res.ops[1].op, 'create');
    expect(res.ops[2].op, 'open_panel');
    expect(res.ops[3].op, 'later');
    expect(res.ops[3].at, 4.5);
    expect(res.notice, 'Stage updated');
  });

  test('parsePanelOpsJson supports compact group with nested children, inline props, keys, and raise', () {
    final res = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {
            'op': 'group',
            'name': 'Frame HUD',
            'say': {'space': '2d'},
            'raise': -10,
            'children': [
              {
                'kind': 'shape',
                'file': 'rect',
                'say': {'name': 'Border', 'fill': 'none', 'stroke': '111111'},
                'set': {'scale_x': 5.2, 'scale_y': 2.9, 'stroke_width': 2},
                'keys': [
                  {
                    'name': 'trim',
                    'at': 0,
                    'value': 0,
                    'ease': 'Bezier 0.16 1 0.3 1',
                  },
                  {'name': 'trim', 'at': 0.45, 'value': 1},
                ],
              },
              {
                'kind': 'text',
                'say': {'text': '01/04', 'fill': '111111'},
                'set': {'x': -2.4, 'y': 1.38},
              },
            ],
          },
        ],
      }),
    );
    expect(res.error, isNull);
    expect(res.ops.length, 1);
    final g = res.ops.single;
    expect(g.op, 'group');
    expect(g.name, 'Frame HUD');
    expect(g.raiseBy, -10);
    expect(g.children.length, 2);
    expect(g.children[0].op, 'add');
    expect(g.children[0].sayMap['fill'], 'none');
    expect(g.children[0].setMap['stroke_width'], 2);
    expect(g.children[0].keys.length, 2);
    expect(g.children[0].keys[0].ease, 'Bezier 0.16 1 0.3 1');
    expect(g.children[1].kind, 'text');
    expect(g.children[1].sayMap['text'], '01/04');
  });

  test('normalizePanelColorWord strips leading # on color properties only', () {
    expect(normalizePanelColorWord('fill', '#ff3366'), 'ff3366');
    expect(normalizePanelColorWord('background', '#1A2B3C'), '1A2B3C');
    expect(
      normalizePanelColorWord('copy_fill', '#ff3366 #1b2fd8'),
      'ff3366 1b2fd8',
    );
    expect(normalizePanelColorWord('1:stroke', '#abcdef'), 'abcdef');
    expect(normalizePanelColorWord('text', '#ff3366 tag'), '#ff3366 tag');
  });

  test('buildMotoliiGuide documents exact engine shapes, stage props, and ops_result', () {
    final guide = buildMotoliiGuide(
      hasMcp: true,
      fresh: '/tmp/fx',
      opsPath: '/tmp/fx/ops.json',
      opsResultPath: '/tmp/fx/ops_result.json',
      hostTypes: '/shelves/motolii-host.d.ts',
      uiTypes: '/shelves/motolii-ui.d.ts',
      aeReference: '/ae/index.d.ts',
      ownPath: '/own',
      shelvesPath: '/shelves',
    );
    expect(guide, contains('rect|circle|polygon'));
    expect(guide, contains('NO "ellipse"'));
    expect(guide, contains('frame_rate'));
    expect(guide, contains('layer_length'));
    expect(guide, contains('/tmp/fx/ops_result.json'));
    expect(guide, contains('ONCE when your turn ends'));
    expect(guide, contains('Implicit & creative partner mode'));
    expect(guide, contains('Vism on demand only'));
    expect(guide, contains('Group array motion'));
    expect(guide, contains('say` `name: "script"'));
    expect(guide, contains('up to 8 `--track@` params'));
  });

  testWidgets('AgentStarterPrompts renders custom context-aware starters', (
    tester,
  ) async {
    String? picked;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AgentStarterPrompts(
          prompts: const [(id: 'ctx-1', title: '空から作る', prompt: 'タイトル演出を組んで')],
          onPick: (p) => picked = p,
        ),
      ),
    );
    expect(find.text('空から作る'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('agent-starter-ctx-1')));
    expect(picked, 'タイトル演出を組んで');
  });

  test('readVismPack & vismPackCells parse bundled Kinetic Array pack', () {
    final pack =
        '${Directory.current.parent.path}/shelves/effects/stylize/Kinetic Array/vism.json';
    expect(isVismPackPath(pack), isTrue);
    final info = readVismPack(pack);
    expect(info, isNotNull);
    expect(info!.name, 'Kinetic Array');
    expect(info.uiFile, endsWith('Kinetic Array.ui.js'));
    expect(info.steps.length, 2);
    final cells = vismPackCells(pack);
    expect(cells.map((c) => c.role).toList(), [
      'Vism UI',
      'Step 1 · JS',
      'Step 2 · ISF',
    ]);
  });

  test(
    'CardParamNames exposes step-prefixed names and non-colliding leaf aliases',
    () {
      final card = CardDeclaration('Kinetic Array', '''
struct Params {
  /// @label(Speed) @default(0.5)
  js_speed: f32,
  /// @label(Aura Speed) @default(0.2)
  a1b2c3:js_aura_speed: f32,
  /// @label(Glow) @default(0.35)
  a1b2c3:js_aura_glow: f32,
}
''', toneOf: () => const Color(0xFF4ECDC4));
      final names = CardParamNames(card);
      expect(names.resolve('speed'), 'js_speed');
      expect(names.resolve('aura_speed'), 'a1b2c3:js_aura_speed');
      expect(names.resolve('aura_glow'), 'a1b2c3:js_aura_glow');
      expect(names.resolve('glow'), 'a1b2c3:js_aura_glow');
    },
  );

  test(
    'CODE workspace mode switches ACP awareness, hint, and activity log',
    () {
      final ws = WorkspaceController();
      expect(isCodeWorkspace(ws), isFalse);
      expect(composerHintFor(ws, 'Cursor'), contains('タイトル演出'));

      ws.setView('workspace', 'Code');
      expect(isCodeWorkspace(ws), isTrue);
      expect(ws.recentActivity, contains('switched to Code workspace'));
      expect(composerHintFor(ws, 'Cursor'), contains('p5.js'));
    },
  );

  test('AgentMcpTransport returns initialize.instructions and handles concurrent requests without head-of-line blocking', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final gate = Completer<void>();
      final transport = await AgentMcpTransport.start(
        instructions: motoliiMcpInstructions,
        listTools: MotoliiMcpBridge.toolSchemas,
        callTool: (name, args) async {
          if (name == 'slow') {
            await gate.future;
          }
          return {
            'content': [
              {'type': 'text', 'text': 'ok:$name'},
            ],
          };
        },
      );
      addTearDown(transport.close);

      final (initCode, initBody) = await _postJson(transport.url, {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {},
      }, bearer: transport.token);
      expect(initCode, HttpStatus.ok);
      final initResult = initBody?['result'] as Map;
      expect(initResult['instructions'], contains('UNIFIED `props`'));

      final (_, listBody) = await _postJson(transport.url, {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      }, bearer: transport.token);
      final tools = (listBody?['result'] as Map)['tools'] as List;
      final getScene = tools.cast<Map>().firstWhere(
        (t) => t['name'] == 'get_scene',
      );
      expect((getScene['annotations'] as Map)['readOnlyHint'], isTrue);
      final applyOps = tools.cast<Map>().firstWhere(
        (t) => t['name'] == 'apply_ops',
      );
      expect((applyOps['annotations'] as Map)['readOnlyHint'], isFalse);
      expect(
        ((applyOps['inputSchema'] as Map)['properties'] as Map).containsKey(
          'previewTimes',
        ),
        isTrue,
      );

      // Fire a blocked slow call, then ensure a concurrent `ping` finishes first.
      final slowFut = _postJson(transport.url, {
        'jsonrpc': '2.0',
        'id': 3,
        'method': 'tools/call',
        'params': {'name': 'slow', 'arguments': {}},
      }, bearer: transport.token);
      final (pingCode, _) = await _postJson(transport.url, {
        'jsonrpc': '2.0',
        'id': 4,
        'method': 'ping',
      }, bearer: transport.token);
      expect(pingCode, HttpStatus.ok);
      gate.complete();
      final (slowCode, _) = await slowFut;
      expect(slowCode, HttpStatus.ok);
    }, _PassthroughHttpOverrides());
  });

  test('validateAndNormalizeOps routes unified props, normalizes CSS/AE aliases, and catches invalid ops pre-flight', () {
    // Valid unified `props` with CSS/AE/Figma aliases + hex colors + string align.
    final okParsed = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {
            'op': 'group',
            'name': 'HUD',
            'props': {'space': '2d'},
            'children': [
              {
                'kind': 'shape',
                'file': 'rect',
                'props': {
                  'fill': 'transparent',
                  'stroke': '#111111',
                  'strokeWidth': 2,
                  'scaleX': 5.1,
                  'scaleY': 2.8,
                },
                'keys': [
                  {'prop': 'trimEnd', 't': 0, 'val': 0},
                  {'prop': 'trim', 't': 0.5, 'val': 1},
                ],
              },
              {
                'kind': 'text',
                'props': {
                  'text': 'HELLO',
                  'color': '#111111',
                  'fontSize': 0.4,
                  'align': 'center',
                  'tracking': 80,
                  'leading': 1.1,
                },
              },
            ],
          },
          {
            'op': 'update',
            'layer': 2,
            'props': {'opacity': 0.85, 'rotation': 15},
          },
        ],
      }),
    );
    expect(okParsed.error, isNull);
    final okRes = validateAndNormalizeOps(
      okParsed.ops,
      existingLayerKinds: {2: 'shape'},
    );
    expect(okRes.errors, isEmpty);
    expect(okRes.normalized, contains('tracking->letter_spacing'));
    expect(okRes.normalized, contains('leading->line_spacing'));
    expect(okRes.normalized, contains('align:"center"->0.5'));
    final rect = okRes.ops[0].children[0];
    expect(rect.sayMap['fill'], 'none');
    expect(rect.sayMap['stroke'], '111111');
    expect(rect.setMap['stroke_width'], 2.0);
    expect(rect.keys.first.name, 'trim');
    final txt = okRes.ops[0].children[1];
    expect(txt.sayMap['fill'], '111111');
    expect(txt.setMap['size'], 0.4);
    expect(txt.setMap['align'], 0.5);
    expect(txt.setMap['letter_spacing'], 80.0);
    expect(txt.setMap['line_spacing'], 1.1);
    expect(okRes.ops[1].setMap['rotate'], 15.0);

    // Invalid batch: collects ALL actionable errors with suggestions in 0ms.
    final badParsed = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {'op': 'add', 'kind': 'shape', 'file': 'banana'},
          {
            'op': 'add',
            'kind': 'shape',
            'file': 'rect',
            'props': {
              'storke_width': 2,
              'round': 12,
              'space': 'screen',
              'fill': '',
              'stroke': '111111',
            },
          },
          {
            'op': 'add',
            'kind': 'text',
            'keys': [
              {'name': 'align', 'at': 0, 'value': 0.5},
            ],
          },
          {'op': 'add', 'kind': 'image', 'file': '/does/not/exist.svg'},
        ],
      }),
    );
    final badRes = validateAndNormalizeOps(
      badParsed.ops,
      fileExists: (_) => false,
    );
    expect(badRes.errors.any((e) => e.contains('unknown shape')), isTrue);
    expect(badRes.errors.any((e) => e.contains('stroke_width')), isTrue);
    expect(badRes.warnings.any((w) => w.contains('[0.0..0.5]')), isTrue);
    expect(badRes.errors.any((e) => e.contains('2.5d, 2d, 3d')), isTrue);
    expect(badRes.errors.any((e) => e.contains('not keyframeable')), isTrue);
    expect(badRes.errors.any((e) => e.contains('file not found')), isTrue);
    expect(badRes.warnings.any((w) => w.contains('fill:"none"')), isTrue);
    expect(motoliiPropsReferenceByKind(), contains('letter_spacing'));
  });

  test('guardrails auto-fill default names, default fonts, missing subtypes, top-level props, colors, opacity, and semantic stacking', () {
    final parsed = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {
            // Missing op and name -> inferred group + "Group 1"
            'place': 'back',
            'children': [
              {
                // Missing file (font) & name, top-level props, 3-digit hex, % opacity
                'kind': 'text',
                'text': 'THE SURFACE',
                'x': 0,
                'y': -1.1,
                'fill': '#111',
                'opacity': 85,
              },
              {
                // Missing file on shape -> defaults to "rect" + name "Rect"; fill:"" + stroke -> fill:"none"
                'kind': 'shape',
                'fill': '',
                'stroke': 'white',
                'stroke_width': 2,
              },
              {
                // ellipse -> auto-normalized to circle
                'kind': 'shape',
                'shape': 'ellipse',
                'scale_x': 2.0,
                'scale_y': 1.0,
              },
              {
                // shape with path but no file -> auto-set file:"path"
                'kind': 'shape',
                'props': {'path': 'M 0 0 L 1 1'},
              },
              {'kind': 'solid'},
              {'kind': 'light'},
            ],
          },
        ],
      }),
    );
    expect(parsed.error, isNull);
    final res = validateAndNormalizeOps(
      parsed.ops,
      resolveFont: (req) =>
          '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
    );
    expect(res.errors, isEmpty);
    final grp = res.ops.single;
    expect(grp.op, 'group');
    expect(grp.name, 'Group 1');
    expect(grp.sayMap['name'], 'Group 1');
    expect(grp.place, 'back');

    final txt = grp.children[0];
    expect(txt.file, '/System/Library/Fonts/Supplemental/Arial Unicode.ttf');
    expect(txt.name, 'THE SURFACE');
    expect(txt.sayMap['fill'], '111111');
    expect(txt.setMap['opacity'], 0.85);
    expect(txt.setMap['y'], -1.1);

    final rect = grp.children[1];
    expect(rect.file, 'rect');
    expect(rect.name, 'Rect');
    expect(rect.sayMap['fill'], 'none');
    expect(rect.sayMap['stroke'], 'ffffff');

    final ell = grp.children[2];
    expect(ell.file, 'circle');
    expect(ell.name, 'Circle');

    final pth = grp.children[3];
    expect(pth.file, 'path');
    expect(pth.name, 'Path');

    expect(grp.children[4].file, 'cube');
    expect(grp.children[4].name, 'Cube');
    expect(grp.children[5].file, 'sun');
    expect(grp.children[5].name, 'Sun Light');
  });

  test('inferAutoFilmstripTimes detects motion & loop spans and skips static edits', () {
    final staticOps = parsePanelOpsJson(
      '{"ops":[{"op":"update","layer":2,"props":{"opacity":0.8}}]}',
    ).ops;
    expect(inferAutoFilmstripTimes(staticOps), isNull);

    final loopedOps = parsePanelOpsJson('''
{"ops":[{"op":"update","layer":2,"props":{"rotate_loop":"cycle"},
  "keys":[{"name":"rotate","at":0,"value":0},{"name":"rotate","at":2.0,"value":-360}]}]}
''').ops;
    final times = inferAutoFilmstripTimes(loopedOps);
    expect(times, isNotNull);
    expect(times, hasLength(4));
    expect(times!.first, closeTo(0.0, 0.001));
    // 4th sample intentionally checks past cycle 1 (2.0 * 1.27 = 2.54s) without aliasing 2/3/4-fold symmetry.
    expect(times.last, closeTo(2.54, 0.01));

    final svgOps = parsePanelOpsJson(
      '{"ops":[{"op":"import_svg","svg":"<svg><rect><animate attributeName=\\"opacity\\" from=\\"0\\" to=\\"1\\" dur=\\"1s\\" repeatCount=\\"indefinite\\"/></rect></svg>"}]}',
    ).ops;
    expect(inferAutoFilmstripTimes(svgOps), hasLength(4));
  });

  testWidgets(
    'composeFilmstripPng stitches 4 frames into a single 2x2 PNG contact sheet',
    (tester) async {
      await tester.runAsync(() async {
        final tmp = Directory.systemTemp.createTempSync('motolii_strip_test_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        // Minimal valid 1x1 PNG bytes.
        const tinyPng = <int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
          0x00,
          0x00,
          0x00,
          0x0D,
          0x49,
          0x48,
          0x44,
          0x52,
          0x00,
          0x00,
          0x00,
          0x01,
          0x00,
          0x00,
          0x00,
          0x01,
          0x08,
          0x02,
          0x00,
          0x00,
          0x00,
          0x90,
          0x77,
          0x53,
          0xDE,
          0x00,
          0x00,
          0x00,
          0x0C,
          0x49,
          0x44,
          0x41,
          0x54,
          0x08,
          0xD7,
          0x63,
          0xF8,
          0xCF,
          0xC0,
          0x00,
          0x00,
          0x03,
          0x01,
          0x01,
          0x00,
          0x18,
          0xDD,
          0x8D,
          0xB0,
          0x00,
          0x00,
          0x00,
          0x00,
          0x49,
          0x45,
          0x4E,
          0x44,
          0xAE,
          0x42,
          0x60,
          0x82,
        ];
        final inputs = <({double at, String path})>[];
        for (var i = 0; i < 4; i++) {
          final p = '${tmp.path}/f$i.png';
          File(p).writeAsBytesSync(tinyPng);
          inputs.add((at: i * 0.5, path: p));
        }
        final outPath = '${tmp.path}/strip.png';
        final result = await composeFilmstripPng(
          inputs,
          outPath,
          tileWidth: 160,
          tileHeight: 90,
        );
        expect(result, outPath);
        final bytes = File(outPath).readAsBytesSync();
        // PNG signature + non-empty composed output
        expect(bytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
        expect(bytes.length, greaterThan(200));

        final onionPath = '${tmp.path}/onion.png';
        final onionRes = await composeOnionSkinWithMetrics(
          inputs,
          onionPath,
          width: 160,
          height: 90,
        );
        expect(onionRes, isNotNull);
        expect(onionRes!.path, onionPath);
        // Identical 1x1 input frames -> 0% moving area.
        expect(onionRes.movingAreaPct, closeTo(0.0, 0.001));
        expect(
          await composeOnionSkinPng(inputs, onionPath, width: 160, height: 90),
          onionPath,
        );
        final onionBytes = File(onionPath).readAsBytesSync();
        expect(onionBytes.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
        expect(onionBytes.length, greaterThan(200));
      });
    },
  );

  test('buildMotoliiGuide routes lean editExisting / emptyCreate / codeWorkspace guides', () {
    final full = buildMotoliiGuide(
      hasMcp: true,
      fresh: '/tmp/fx',
      opsPath: '/tmp/fx/ops.json',
      opsResultPath: '/tmp/fx/ops_result.json',
      hostTypes: '/shelves/motolii-host.d.ts',
      uiTypes: '/shelves/motolii-ui.d.ts',
      aeReference: '/ae/index.d.ts',
      ownPath: '/own',
      shelvesPath: '/shelves',
    );
    final edit = buildMotoliiGuide(
      hasMcp: true,
      fresh: '/tmp/fx',
      opsPath: '/tmp/fx/ops.json',
      opsResultPath: '/tmp/fx/ops_result.json',
      hostTypes: '/shelves/motolii-host.d.ts',
      uiTypes: '/shelves/motolii-ui.d.ts',
      aeReference: '/ae/index.d.ts',
      ownPath: '/own',
      shelvesPath: '/shelves',
      mode: MotoliiGuideMode.editExisting,
    );
    final create = buildMotoliiGuide(
      hasMcp: true,
      fresh: '/tmp/fx',
      opsPath: '/tmp/fx/ops.json',
      opsResultPath: '/tmp/fx/ops_result.json',
      hostTypes: '/shelves/motolii-host.d.ts',
      uiTypes: '/shelves/motolii-ui.d.ts',
      aeReference: '/ae/index.d.ts',
      ownPath: '/own',
      shelvesPath: '/shelves',
      mode: MotoliiGuideMode.emptyCreate,
    );
    expect(edit.length, lessThan(full.length * 0.6));
    expect(edit, contains('px=[x,y WxH]'));
    expect(edit, contains('orbitDrift'));
    expect(edit, contains('group_mask: "mask"'));
    expect(edit, contains('analyze_reference'));
    expect(edit, isNot(contains('Vism on demand')));
    expect(create, contains('import_svg'));
    expect(create.length, lessThan(full.length * 0.6));
  });

  test('update batch layers + stagger expands cleanly and tool schema stays compact', () {
    final parsed = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {
            'op': 'update',
            'layers': [2, 3, 4],
            'stagger': 0.12,
            'props': {'trim_loop': 'cycle'},
            'keys': [
              {
                'name': 'trim',
                'at': 0.0,
                'value': 0.1,
                'ease': 'Bezier 0.65 0 0.35 1',
              },
              {'name': 'trim', 'at': 0.8, 'value': 0.0},
            ],
          },
        ],
      }),
    );
    expect(parsed.error, isNull);
    final auto = inferAutoFilmstripTimes(parsed.ops);
    expect(auto, isNotNull);
    expect(
      auto!.last,
      greaterThan(1.0),
    ); // includes 2 * 0.12 stagger + loop extension

    final res = validateAndNormalizeOps(
      parsed.ops,
      existingLayerKinds: {2: 'shape', 3: 'shape', 4: 'shape'},
    );
    expect(res.errors, isEmpty);
    expect(res.ops.length, 3);
    expect([for (final o in res.ops) o.layer], [2, 3, 4]);
    expect(res.ops[0].keys.first.at, closeTo(0.0, 0.001));
    expect(res.ops[1].keys.first.at, closeTo(0.12, 0.001));
    expect(res.ops[2].keys.first.at, closeTo(0.24, 0.001));
    expect(res.ops[2].keys.last.at, closeTo(1.04, 0.001));

    // Verify MCP tool schema stays lean and exposes analyze_reference.
    final schemaJson = jsonEncode(MotoliiMcpBridge.toolSchemas());
    expect(schemaJson.length, lessThan(7600));
    expect(schemaJson, contains('"stagger"'));
    expect(schemaJson, contains('"analyze_reference"'));

    // Verify all scene-editing guide modes recommend 1-layer reactive 2D p5.js
    // sketches (layer(...).bounds + setLineDash) instead of spamming static SVGs.
    for (final mode in const [
      MotoliiGuideMode.editExisting,
      MotoliiGuideMode.emptyCreate,
      MotoliiGuideMode.full,
    ]) {
      final guide = buildMotoliiGuide(
        hasMcp: true,
        fresh: '/tmp/fx',
        opsPath: '/tmp/ops.json',
        opsResultPath: '/tmp/ops.result.json',
        hostTypes: '/tmp/host.d.ts',
        uiTypes: '/tmp/ui.d.ts',
        aeReference: '/tmp/ae.d.ts',
        ownPath: '/tmp/own',
        shelvesPath: '/tmp/shelves',
        mode: mode,
      );
      expect(guide, contains('layer("Name").bounds'), reason: 'mode=$mode');
      expect(guide, contains('"kind":"image"'), reason: 'mode=$mode');
      expect(guide, contains('3.2154'), reason: 'mode=$mode');
      expect(guide, contains('setLineDash'), reason: 'mode=$mode');
      expect(guide, contains('op:"relate"'), reason: 'mode=$mode');
      expect(guide, contains('strokes'), reason: 'mode=$mode');
      expect(guide, contains('--track@'), reason: 'mode=$mode');
    }

    // Verify `op:"relate"` and `kind:"behaviour"` pass schema validation cleanly.
    final relParsed = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {
            'op': 'relate',
            'file': 'Around.js',
            'layers': [1, 2],
            'layer': 1,
            'value': 0.85,
          },
          {
            'op': 'add',
            'kind': 'behaviour',
            'file': 'oscillator',
            'props': {'name': 'Pulse', 'frequency': 1.5},
          },
        ],
      }),
    );
    expect(relParsed.error, isNull);
    final relRes = validateAndNormalizeOps(relParsed.ops);
    expect(relRes.errors, isEmpty);
    expect(relRes.ops.length, 2);
    expect(relRes.ops[0].op, 'relate');
    expect(relRes.ops[0].file, 'Around.js');
    expect(relRes.ops[1].kind, 'behaviour');
    expect(relRes.ops[1].file, 'oscillator');
    // Behaviours have no `start` property in C++ doc_kinds; guardrail must NOT inject start:0.0!
    expect(relRes.ops[1].setMap.containsKey('start'), isFalse);
  });

  test('ownedFor talkMode carries Motolii Weapon Map and rejects lazy static-SVG renaming', () async {
    final talkWs = WorkspaceController();
    final talkBlocks = await ownedFor(
      talkWs,
      null,
      '/tmp/fx',
      talkMode: true,
      hasMcp: true,
    );
    final talkText = talkBlocks
        .whereType<TextContentBlock>()
        .map((b) => b.text)
        .join('\n');
    expect(talkText, contains('Motolii Weapon Map'));
    expect(talkText, contains('layer("Name").bounds'));
    expect(talkText, contains('op:"relate"'));
    expect(talkText, contains('--track@'));
    expect(talkText, contains('NEVER settle for lazy busywork'));
  });

  testWidgets(
    'AgentSettings exposes Model, Effort, Mode, and Boolean ACP params as separate chips with scrollable menus',
    (tester) async {
      final session = AcpChatSession(
        'OpenCode',
        const AcpAgentConfig(command: 'true'),
        '/tmp',
      );
      session.options = [
        SessionConfigSelectOptionValue(
          id: 'model',
          name: 'Model',
          category: SessionConfigOptionCategory.model,
          currentValue: 'm0',
          options: SessionConfigUngroupedOptions([
            for (var i = 0; i < 30; i++)
              SessionConfigSelectOption(value: 'm$i', name: 'Model $i'),
          ]),
        ),
        const SessionConfigSelectOptionValue(
          id: 'effort',
          name: 'Effort',
          category: SessionConfigOptionCategory.thoughtLevel,
          currentValue: 'low',
          options: SessionConfigUngroupedOptions([
            SessionConfigSelectOption(value: 'low', name: 'Low'),
            SessionConfigSelectOption(value: 'medium', name: 'Medium'),
            SessionConfigSelectOption(value: 'high', name: 'High'),
          ]),
        ),
        const SessionConfigBooleanOption(
          id: 'fast',
          name: 'Fast',
          currentValue: true,
        ),
      ];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: TapRegionSurface(
            child: Overlay(
              initialEntries: [
                OverlayEntry(
                  builder: (_) => ColoredBox(
                    color: const Color(0xFF000000),
                    child: Center(
                      child: SizedBox(
                        width: 320,
                        child: AgentSettings(session),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // Every ACP parameter chip is directly exposed (Effort is never buried under 30 models).
      expect(find.byKey(const ValueKey('agent-opt-model')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-opt-effort')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-bool-fast')), findsOneWidget);
      expect(find.text('Effort: Low ▾'), findsOneWidget);
      expect(find.text('Fast: On'), findsOneWidget);

      // Open the 30-item Model menu and scroll it: menu MUST stay open and scroll!
      await tester.tap(find.byKey(const ValueKey('agent-opt-model')));
      await tester.pumpAndSettle();
      final menuFinder = find.byKey(const ValueKey('ws-menu'));
      expect(menuFinder, findsOneWidget);
      final beforeY = tester
          .getTopLeft(find.byKey(const ValueKey('agent-model-m0')))
          .dy;

      final center = tester.getCenter(menuFinder);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: center, scrollDelta: const Offset(0, 240)),
      );
      await tester.pumpAndSettle();
      expect(menuFinder, findsOneWidget);
      final afterY = tester
          .getTopLeft(find.byKey(const ValueKey('agent-model-m0')))
          .dy;
      expect(afterY, lessThan(beforeY - 100));

      // Dismiss via outside tap and open Effort directly: only Effort options show immediately.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(menuFinder, findsNothing);
      await tester.tap(find.byKey(const ValueKey('agent-opt-effort')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('agent-effort-high')), findsOneWidget);
      expect(find.byKey(const ValueKey('agent-model-m0')), findsNothing);

      // sendImages defaults to false (fast text/grid mode) and toggles cleanly to MCP bridge callback.
      bool? synced;
      session.onSendImagesChanged = (on) => synced = on;
      expect(session.sendImages, isFalse);
      session.sendImages = true;
      expect(session.sendImages, isTrue);
      expect(synced, isTrue);
      session.sendImages = false;
      expect(session.sendImages, isFalse);
      expect(synced, isFalse);
    },
  );

  test('validateAndNormalizeOps warns on invisible strokes/hollow shapes without blocking engine values and maps width/height', () {
    final parsed = parsePanelOpsJson(
      jsonEncode({
        'ops': [
          {
            'op': 'add',
            'kind': 'shape',
            'file': 'rect',
            'props': {
              'name': 'SubpixelFrame',
              'fill': 'none',
              'stroke': '1b1f3b',
              'stroke_width': 0.006,
              'dash': 0.02,
              'dash_gap': 0.015,
            },
          },
          {
            'op': 'add',
            'kind': 'shape',
            'file': 'rect',
            'props': {
              'name': 'StretchedBorder',
              'fill': 'none',
              'stroke': '1b1f3b',
              'stroke_width': 2.0,
              'scale_x': 5.1,
              'scale_y': 2.86,
            },
          },
          {
            'op': 'add',
            'kind': 'shape',
            'file': 'rect',
            'props': {'name': 'EmptyHollow', 'fill': 'none'},
          },
          {
            'op': 'add',
            'kind': 'text',
            'props': {
              'name': 'MicroMeta',
              'text': 'POLYMER',
              'letter_spacing': 0.08,
              'trim': 0.0,
            },
          },
          {
            'op': 'add',
            'kind': 'shape',
            'file': 'rect',
            'props': {
              'name': 'CleanFrame',
              'fill': 'none',
              'stroke': '1b1f3b',
              'stroke_width': 1.5,
              'width': 5.0,
              'height': 2.5,
            },
          },
        ],
      }),
    );
    expect(parsed.error, isNull);
    final checked = validateAndNormalizeOps(parsed.ops);
    expect(checked.errors, isEmpty);

    final warnText = checked.warnings.join('\n');
    expect(warnText, contains('stroke_width is in PIXELS'));
    expect(warnText, contains('hollow shape (fill:"none") needs both stroke'));
    expect(warnText, contains('dash is in PIXELS'));
    expect(warnText, contains('dash_gap is in PIXELS'));
    expect(warnText, contains('stretches stroke_width unevenly'));
    expect(warnText, contains('letter_spacing is in thousandths of an em'));

    // width=5.0, height=2.5 auto-compiles to size=2.5, wide=2.0 with zero errors.
    final cleanOp = checked.ops.last;
    expect(cleanOp.setMap['size'], closeTo(2.5, 0.001));
    expect(cleanOp.setMap['wide'], closeTo(2.0, 0.001));

    // Verify editExisting guide and props reference explicitly cover px strokes,
    // text path trim, split+stagger, import_svg, group_mask, and analyze_reference.
    final editGuide = buildMotoliiGuide(
      hasMcp: true,
      fresh: '/tmp/fx',
      opsPath: '/tmp/fx/ops.json',
      opsResultPath: '/tmp/fx/ops_result.json',
      hostTypes: '/shelves/motolii-host.d.ts',
      uiTypes: '/shelves/motolii-ui.d.ts',
      aeReference: '/ae/index.d.ts',
      ownPath: '/own',
      shelvesPath: '/shelves',
      mode: MotoliiGuideMode.editExisting,
    );
    expect(editGuide, contains('stroke_width'));
    expect(editGuide, contains('PIXELS'));
    expect(editGuide, contains('letter_spacing'));
    expect(editGuide, contains('import_svg'));
    expect(editGuide, contains('text` layers are real vector paths'));
    expect(editGuide, contains('group_mask: "mask"'));

    final propsDoc = motoliiPropsReferenceByKind();
    expect(propsDoc, contains('stroke_width (**PIXELS**'));
    expect(propsDoc, contains('works directly on text'));
    expect(propsDoc, contains('stagger'));
  });

  test('reference image analyzer and Pinterest URL intake work deterministically', () async {
    // 1. URL detection & HTML og:image / i.pinimg.com extraction
    expect(
      isReferenceImageUrl('https://www.pinterest.com/pin/123456789/'),
      isTrue,
    );
    expect(isReferenceImageUrl('https://pin.it/abc123'), isTrue);
    expect(
      isReferenceImageUrl('https://i.pinimg.com/736x/aa/bb/cc.jpg'),
      isTrue,
    );
    expect(isReferenceImageUrl('https://example.com/poster.png?v=1'), isTrue);
    expect(isReferenceImageUrl('https://example.com/article'), isFalse);

    // X / Twitter, GitHub / Gist, and creative-coding URL recognition
    expect(
      isReferenceImageUrl('https://x.com/shaderdev/status/1234567890123456789'),
      isTrue,
    );
    expect(
      isReferenceImageUrl(
        'https://twitter.com/user/status/999888777666555444?s=20',
      ),
      isTrue,
    );
    expect(
      parseTwitterStatusUrl(
        'https://x.com/TypeGPU/status/1899999999999999999?s=20',
      ),
      (user: 'TypeGPU', id: '1899999999999999999'),
    );
    expect(
      githubBlobToRawUrl(
        'https://github.com/org/repo/blob/main/shaders/wave.tgpu.js',
      ),
      'https://raw.githubusercontent.com/org/repo/main/shaders/wave.tgpu.js',
    );
    expect(
      isReferenceImageUrl('https://github.com/software-mansion/TypeGPU'),
      isTrue,
    );
    expect(
      isReferenceImageUrl('https://www.shadertoy.com/view/XsXXDn'),
      isTrue,
    );

    // FxTwitter JSON payload parsing (text, expanded facet links, photos, video thumb, quote)
    final parsedPost = parseFxTwitterResponse({
      'code': 200,
      'tweet': {
        'url': 'https://x.com/gpu_artist/status/42',
        'text': 'Built a pure JS compute prism shader with TypeGPU!',
        'raw_text': {
          'facets': [
            {
              'original': 'https://t.co/abc',
              'replacement':
                  'https://github.com/gpu/prism/blob/main/prism.tgpu.js',
            },
          ],
        },
        'author': {'name': 'GPU Artist', 'screen_name': 'gpu_artist'},
        'media': {
          'photos': [
            {'url': 'https://pbs.twimg.com/media/shot1.jpg'},
          ],
          'videos': [
            {
              'thumbnail_url':
                  'https://pbs.twimg.com/ext_tw_video_thumb/v1.jpg',
              'url': 'https://video.twimg.com/ext_tw_video/v1.mp4',
            },
          ],
        },
        'quote': {
          'author': {'screen_name': 'typegpu'},
          'text': 'Try "use gpu" in 0.12!',
        },
      },
    });
    expect(parsedPost, isNotNull);
    expect(parsedPost!.authorHandle, 'gpu_artist');
    expect(parsedPost.photoUrls, ['https://pbs.twimg.com/media/shot1.jpg']);
    expect(parsedPost.videoThumbUrls, [
      'https://pbs.twimg.com/ext_tw_video_thumb/v1.jpg',
    ]);
    expect(parsedPost.linkedUrls, [
      'https://github.com/gpu/prism/blob/main/prism.tgpu.js',
    ]);
    expect(parsedPost.quoteSummary, '@typegpu: Try "use gpu" in 0.12!');

    // Automatic Motolii expression target classification
    expect(
      detectMotoliiTarget("import tgpu from 'typegpu'; () => { 'use gpu'; }"),
      'TypeGPU (.tgpu.js)',
    );
    expect(
      detectMotoliiTarget('@compute @workgroup_size(8, 8) fn main() {}'),
      'WGSL (.wgsl)',
    );
    expect(
      detectMotoliiTarget(
        'void mainImage(out vec4 fragColor, in vec2 fragCoord)',
      ),
      'ISF / Shadertoy (.fs)',
    );
    expect(
      detectMotoliiTarget("import { uv } from 'three/tsl';"),
      'Three.js TSL (.js)',
    );
    expect(
      detectMotoliiTarget('function setup() { createCanvas(1920, 1080); }'),
      'p5.js 2D Sketch (.js)',
    );
    expect(
      matchAuthorGitHubRepo(
        "I'm opensourcing holospot materials, go crazy, make things holo, free. Link in the thread:",
        const [
          {
            'name': 'holocloth',
            'html_url': 'https://github.com/dmitrykurash/holocloth',
          },
          {
            'name': 'holospot',
            'html_url': 'https://github.com/dmitrykurash/holospot',
          },
        ],
      ),
      'https://github.com/dmitrykurash/holospot',
    );
    expect(
      matchAuthorGitHubRepo('Unrelated casual tweet with no repo name', const [
        {
          'name': 'holospot',
          'html_url': 'https://github.com/dmitrykurash/holospot',
        },
      ]),
      isNull,
    );
    expect(
      extractProjectNameCandidates(
        'VFX-JS new effect: SwirlParticleEffect #WebGL #VFXJS',
      ),
      containsAllInOrder(['vfx-js', 'vfxjs']),
    );

    final urls = extractReferenceUrls(
      'Make it like https://www.pinterest.com/pin/987654321/ and https://example.com/a.webp.',
    );
    expect(urls, [
      'https://www.pinterest.com/pin/987654321/',
      'https://example.com/a.webp',
    ]);

    const pinHtml = '''
      <html><head>
        <meta property="og:image" content="https://i.pinimg.com/736x/11/22/33.jpg"/>
      </head><body>
        <img src="https://i.pinimg.com/originals/11/22/33.png"/>
      </body></html>
    ''';
    expect(
      extractImageUrlFromHtml(pinHtml),
      'https://i.pinimg.com/originals/11/22/33.png',
    );
    const ogOnlyHtml =
        '<meta content="https://cdn.example.com/hero.jpg" property="og:image">';
    expect(
      extractImageUrlFromHtml(ogOnlyHtml),
      'https://cdn.example.com/hero.jpg',
    );

    // 2. Deterministic RGBA palette, ground/ink contrast, margin & focal zone extraction
    const w = 64, h = 64;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        // Warm paper ground #f2ede4 across the whole canvas
        var r = 0xF2, g = 0xED, b = 0xE4;
        // Deep navy block in top-left quadrant (10..30, 10..26) -> ~10% margin + top-left focus
        if (x >= 10 && x < 30 && y >= 10 && y < 26) {
          r = 0x1B;
          g = 0x1F;
          b = 0x3B;
        } else if (x >= 10 && x < 24 && y >= 30 && y < 40) {
          // Mustard accent #efcb4e
          r = 0xEF;
          g = 0xCB;
          b = 0x4E;
        }
        rgba[o] = r;
        rgba[o + 1] = g;
        rgba[o + 2] = b;
        rgba[o + 3] = 255;
      }
    }
    final res = await analyzeReferenceRgba(
      rgba,
      sampleWidth: w,
      sampleHeight: h,
      naturalWidth: 1920,
      naturalHeight: 1080,
      path: '/tmp/poster.png',
    );
    expect(res, isNotNull);
    expect(res!.theme, 'light');
    expect(res.contrastRatio, greaterThan(8.0));
    expect(res.focusZone, 'top-left');
    expect(res.marginsPct.top, greaterThan(10.0));
    expect(res.marginsPct.left, greaterThan(10.0));
    expect(res.toPromptSummary(), contains('Exact palette'));

    // 3. pruneBundledAgentSkills cleans bundled prose skills without touching user skills
    final tmp = Directory.systemTemp.createTempSync('motolii_prune_skills_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final shelves = Directory('${tmp.path}/shelves');
    final own = Directory('${tmp.path}/own');
    File('${shelves.path}/skills/motolii-demo/SKILL.md')
      ..createSync(recursive: true)
      ..writeAsStringSync('# Demo');
    syncAgentSkills(shelves.path, own.path);
    File('${own.path}/.agents/skills/my-custom/SKILL.md')
      ..createSync(recursive: true)
      ..writeAsStringSync('# Custom');
    expect(
      File('${own.path}/.agents/skills/motolii-demo/SKILL.md').existsSync(),
      isTrue,
    );
    pruneBundledAgentSkills(own.path);
    expect(
      Directory('${own.path}/.agents/skills/motolii-demo').existsSync(),
      isFalse,
    );
    expect(
      File('${own.path}/.agents/skills/my-custom/SKILL.md').existsSync(),
      isTrue,
    );

    // 4. Malformed data-trim produces a clear warning instead of silent 0% motion
    final svgRes = compileSvgToPanelOps(
      '<svg viewBox="0 0 1920 1080"><rect x="40" y="40" width="200" height="100" fill="none" stroke="#111111" stroke-width="2" data-trim="0.0:1->0.9:0"/></svg>',
      stageWidth: 5.716,
      stageHeight: 3.215,
    );
    expect(svgRes.errors, isEmpty);
    expect(
      svgRes.warnings.join('\n'),
      contains('data-trim="0.0:1->0.9:0" ignored'),
    );

    // 5. ACP visual tracking: recordVisual attaches to the latest tool card and updates latestVisual
    final visSession = AcpChatSession(
      'Cursor',
      const AcpAgentConfig(command: 'echo'),
      tmp.path,
    );
    addTearDown(visSession.dispose);
    visSession.entries.add(Entry(Said.you, 'Check stage'));
    visSession.entries.add(
      Entry(Said.tool, '', const {
        'title': 'motolii: apply_ops',
        'status': 'completed',
      }),
    );
    visSession.recordVisual((
      path: '/tmp/strip_2x2.png',
      base64: null,
      label: '2x2 sheet',
      badge: '2×2 SHEET',
      swatches: const [0xFF111111, 0xFFF5E633],
    ));
    // Duplicate path is not added twice
    visSession.recordVisual((
      path: '/tmp/strip_2x2.png',
      base64: null,
      label: '2x2 sheet',
      badge: '2×2 SHEET',
      swatches: const [],
    ));
    expect(visSession.latestVisual?.path, '/tmp/strip_2x2.png');
    expect(visSession.entries.last.visuals, hasLength(1));

    // 6. ReferenceMode cycles STYLE -> DETAIL -> LAYOUT and protects existing scenes by default
    expect(ReferenceMode.style.badge, 'STYLE');
    expect(ReferenceMode.style.next, ReferenceMode.detail);
    expect(ReferenceMode.detail.next, ReferenceMode.layout);
    expect(ReferenceMode.layout.next, ReferenceMode.style);
    expect(
      ReferenceMode.style.promptDirective(hasExistingLayers: true),
      contains('PRESERVE EXISTING SCENE'),
    );
    final applySchema = MotoliiMcpBridge.toolSchemas().firstWhere(
      (s) => s['name'] == 'apply_ops',
    );
    final applyProps = (applySchema['inputSchema'] as Map)['properties'] as Map;
    expect(applyProps.containsKey('allowReplaceScene'), isTrue);

    // 7. Fast chatbot-first defaults: Talk mode (read-only) + no base64 bloat by default
    expect(visSession.turnMode, AgentTurnMode.talk);
    expect(visSession.sendImages, isFalse);
    var notifiedMode = AgentTurnMode.talk;
    visSession.onTurnModeChanged = (m) => notifiedMode = m;
    visSession.turnMode = AgentTurnMode.edit;
    expect(notifiedMode, AgentTurnMode.edit);

    // 8. Free local System-1 router: embedding scorer + heuristic fallback + SVG brute-force guard
    final p5Route = routeHeuristic(
      '文字の周りに手描き風の点線フレームと20個のパーティクルがうねる演出',
      shelfCatalog: const [
        ('Holospot Prism', 'Holographic diffraction foil'),
        ('Swirl Particles', 'Swirling glowing particles around text'),
      ],
    );
    expect(p5Route.visual.label, 'p5_2d');
    expect(p5Route.avoidSvgBruteForce, isTrue);
    expect(p5Route.toPromptBlock(), contains('[SYSTEM-1 ROUTE'));
    expect(p5Route.toPromptBlock(), contains('instead of spamming static SVG'));

    final iconRoute = routeHeuristic('ミニマルな幾何学ロゴ（静止アイコン）を1個だけ作って');
    expect(iconRoute.visual.label, 'svg');
    expect(iconRoute.motion.label, 'static');
    expect(iconRoute.avoidSvgBruteForce, isFalse);

    final embRoute = routeWithEmbeddings(
      Float32List.fromList([1.0, 0.0, 0.0]),
      {
        'visual': [
          ('p5_2d', Float32List.fromList([0.99, 0.1, 0.0])),
          ('svg', Float32List.fromList([0.0, 1.0, 0.0])),
        ],
        'motion': [
          ('audio', Float32List.fromList([0.98, 0.0, 0.1])),
          ('static', Float32List.fromList([0.0, 0.0, 1.0])),
        ],
        'ui': [
          ('vism_card', Float32List.fromList([0.95, 0.2, 0.0])),
          ('standard', Float32List.fromList([0.0, 1.0, 0.0])),
        ],
      },
      shelfBank: [
        ('Holospot Prism', Float32List.fromList([0.92, 0.2, 0.0])),
        ('ASCII Art', Float32List.fromList([0.1, 0.9, 0.0])),
      ],
      latencyMs: 9,
    );
    expect(embRoute.backend, 'onnx');
    expect(embRoute.visual.label, 'p5_2d');
    expect(embRoute.motion.label, 'audio');
    expect(embRoute.ui.label, 'vism_card');
    expect(embRoute.shelfMatches.map((m) => m.label), ['Holospot Prism']);

    // 9. Proactive font/effect curation: user-tag sync, similar fonts, similar effects, MCP schema
    final tagFile = '${tmp.path}/tags.json';
    ownTagsAt(tagFile);
    final updated = updateOwnTags(
      'Effects',
      'Holospot Prism',
      add: const ['#holo', 'favorite'],
    );
    expect(updated, ['favorite', 'holo']);
    expect(ShelfTags.shared.ownOf('Effects', 'Holospot Prism'), {
      'favorite',
      'holo',
    });
    final afterRemove = updateOwnTags(
      'Effects',
      'Holospot Prism',
      remove: const ['favorite'],
    );
    expect(afterRemove, ['holo']);
    expect(ShelfTags.shared.ownOf('Effects', 'Holospot Prism'), {'holo'});
    // File-path Effects shelf key and display-name Inspector/ACP key resolve identically.
    expect(
      canonicalShelfTagId('Effects', '/shelves/stylize/Holospot Prism.fs'),
      'Holospot Prism',
    );
    expect(
      ShelfTags.shared.ownOf('Effects', '/shelves/stylize/Holospot Prism.fs'),
      {'holo'},
    );
    var tagNotified = 0;
    void onTagChange() => tagNotified++;
    ShelfTags.shared.addListener(onTagChange);
    updateOwnTags(
      'Effects',
      '/shelves/stylize/Holospot Prism.fs',
      add: ['prism'],
    );
    ShelfTags.shared.removeListener(onTagChange);
    expect(tagNotified, greaterThan(0));
    expect(ShelfTags.shared.ownOf('Effects', 'Holospot Prism'), {
      'holo',
      'prism',
    });

    // Keymap '+' parsing & low-confidence chat routing suppression.
    expect(activatorOf('+'), isNotNull);
    expect(activatorOf('cmd++'), isNotNull);
    final casual = routeHeuristic('こんにちは、いい天気だね');
    expect(casual.visual.score, lessThan(0.5));
    expect(casual.motion.score, lessThan(0.5));

    final fonts = <AgentFontEntry>[
      (
        family: 'Hiragino Mincho',
        path: '/Fonts/HiraginoMincho.ttc',
        script: 'Jpan',
        coreTags: {'serif', 'light'},
        userTags: {'title'},
        coversSample: true,
      ),
      (
        family: 'Shippori Mincho',
        path: '/Fonts/ShipporiMincho.otf',
        script: 'Jpan',
        coreTags: {'serif', 'light'},
        userTags: {'editorial'},
        coversSample: true,
      ),
      (
        family: 'Impact Mono',
        path: '/Fonts/ImpactMono.ttf',
        script: null,
        coreTags: {'mono', 'bold'},
        userTags: const <String>{},
        coversSample: false,
      ),
    ];
    final simFonts = rankFonts(fonts, similarTo: 'Hiragino Mincho');
    expect(simFonts.first.family, 'Shippori Mincho');

    final fxList = <AgentEffectEntry>[
      (
        name: 'Holospot Prism',
        path: '/shelves/Holospot Prism.fs',
        about: 'holographic rainbow diffraction foil glow',
        tags: {'image', 'time'},
        userTags: {'holo'},
      ),
      (
        name: 'Swirl Particles',
        path: '/shelves/Swirl Particles.fs',
        about: 'swirling luminous glow particles foil',
        tags: {'image', 'time'},
        userTags: {'holo'},
      ),
      (
        name: 'ASCII Art',
        path: '/shelves/ASCII Art.fs',
        about: 'monochrome text ascii characters',
        tags: {'image'},
        userTags: const <String>{},
      ),
    ];
    final simFx = rankSimilarEffects(fxList, similarTo: 'Holospot Prism');
    expect(simFx.first.name, 'Swirl Particles');

    final schemaText = jsonEncode(MotoliiMcpBridge.toolSchemas());
    expect(schemaText, contains('"fonts"'));
    expect(schemaText, contains('"tag_shelf_item"'));
  });
}
