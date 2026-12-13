// Golden: modernized ACP Agent pane with attached reference thumbnails,
// STYLE/DETAIL/LAYOUT mode badges, extracted palette bars, inline 2x2 tool
// previews, agent reply images, and the Live View context strip.
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/agent_pane_golden_test.dart
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:motolii/storage/agent/acp_protocol_types.dart'
    show AcpAgentConfig;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/agent_registry_file.dart'
    show clearAgentIconCacheForTest;
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_pane.dart';
import 'package:motolii/workspace/agent/agent_registry.dart';
import 'package:motolii/workspace/agent/agent_sign_in.dart' show SignInWay;
import 'package:motolii/workspace/agent/layer_code.dart' show ReferenceMode;

import '../main_tests_only.dart';

const _cursorSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">'
    '<path d="M12 2.5L20.5 7.4V16.6L12 21.5L3.5 16.6V7.4L12 2.5Z" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round"/>'
    '<path d="M12 12L20.2 7.5M12 12V21.2M12 12L3.8 7.5" stroke="currentColor" stroke-width="1.5"/>'
    '</svg>';

const _claudeSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">'
    '<path d="M12 2.5V21.5M4.5 6.8L19.5 17.2M19.5 6.8L4.5 17.2M2.5 12H21.5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>'
    '</svg>';

const _codexSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">'
    '<circle cx="12" cy="12" r="8.2" stroke="currentColor" stroke-width="1.8"/>'
    '<path d="M9.2 9.4L6.8 12L9.2 14.6M14.8 9.4L17.2 12L14.8 14.6M12.9 8.6L11.1 15.4" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"/>'
    '</svg>';

const _geminiSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="currentColor">'
    '<path d="M12 2C12.7 7.6 16.4 11.3 22 12C16.4 12.7 12.7 16.4 12 22C11.3 16.4 7.6 12.7 2 12C7.6 11.3 11.3 7.6 12 2Z"/>'
    '</svg>';

const _gooseSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none">'
    '<path d="M5 17.5C6.5 13 9.5 11.5 13 11.5H17.5C18.8 11.5 19.5 10.6 19.5 9.5C19.5 8.1 18.4 7 17 7H14.5C13.1 7 12 5.9 12 4.5" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/>'
    '<circle cx="16.5" cy="9.2" r="1" fill="currentColor"/>'
    '<path d="M4.5 18.5H17.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>'
    '</svg>';

void _writeIconSvg(Directory ownDir, String id, String svg) {
  final file = File('${ownDir.path}/agents/icons/$id.svg')
    ..parent.createSync(recursive: true);
  file.writeAsStringSync(svg);
}

Future<String> _writePosterPng(Directory dir, String name) async {
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, const Rect.fromLTWH(0, 0, 320, 220));
  c.drawRect(
    const Rect.fromLTWH(0, 0, 320, 220),
    ui.Paint()..color = const Color(0xFF14181E),
  );
  c.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(16, 18, 128, 184),
      const Radius.circular(6),
    ),
    ui.Paint()..color = const Color(0xFFF3EFE6),
  );
  c.drawRect(
    const Rect.fromLTWH(28, 52, 102, 24),
    ui.Paint()..color = const Color(0xFFF5E633),
  );
  c.drawRect(
    const Rect.fromLTWH(28, 96, 80, 12),
    ui.Paint()..color = const Color(0xFF20252E),
  );
  c.drawRect(
    const Rect.fromLTWH(162, 26, 136, 98),
    ui.Paint()..color = const Color(0xFF283447),
  );
  c.drawCircle(
    const Offset(230, 75),
    30,
    ui.Paint()..color = const Color(0xFF69B0AC),
  );
  c.drawRect(
    const Rect.fromLTWH(162, 140, 136, 56),
    ui.Paint()..color = const Color(0xFFDC9FB4),
  );
  final img = await rec.endRecording().toImage(320, 220);
  final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer
      .asUint8List();
  img.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes);
  return file.path;
}

Future<String> _writeSheetPng(Directory dir, String name) async {
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, const Rect.fromLTWH(0, 0, 480, 270));
  c.drawRect(
    const Rect.fromLTWH(0, 0, 480, 270),
    ui.Paint()..color = const Color(0xFF0E0F12),
  );
  const cells = [
    (Rect.fromLTWH(6, 6, 231, 126), Color(0xFFF4F0E6), Color(0xFF4285F4)),
    (Rect.fromLTWH(243, 6, 231, 126), Color(0xFFF4F0E6), Color(0xFF69B0AC)),
    (Rect.fromLTWH(6, 138, 231, 126), Color(0xFFF4F0E6), Color(0xFFE8B64A)),
    (Rect.fromLTWH(243, 138, 231, 126), Color(0xFF1A1D24), Color(0xFFC6E854)),
  ];
  for (final (i, cell) in cells.indexed) {
    final (r, bg, fg) = cell;
    c.drawRect(r, ui.Paint()..color = bg);
    c.drawRect(
      Rect.fromLTWH(r.left + 18, r.top + 28, 72, 20),
      ui.Paint()..color = const Color(0xFF222733),
    );
    c.drawRect(
      Rect.fromLTWH(r.left + 18, r.top + 76, 64, 30),
      ui.Paint()..color = const Color(0xFFDC9FB4),
    );
    c.drawCircle(
      Offset(r.left + 150 + i * 8, r.top + 64),
      26,
      ui.Paint()..color = fg,
    );
    c.drawRect(
      Rect.fromLTWH(r.left + 6, r.top + 6, 48, 16),
      ui.Paint()..color = const Color(0xCC000000),
    );
  }
  final img = await rec.endRecording().toImage(480, 270);
  final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer
      .asUint8List();
  img.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes);
  return file.path;
}

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets(
    'agent pane — modern visual conversation, tool sheet, live view, and attachment tray',
    (tester) async {
      late Directory tmp;
      late String refPath;
      late String sheetPath;
      late String stagePath;
      await tester.runAsync(() async {
        tmp = await Directory.systemTemp.createTemp('motolii_agent_golden_');
        clearAgentIconCacheForTest();
        _writeIconSvg(tmp, 'cursor', _cursorSvg);
        refPath = await _writePosterPng(tmp, 'endfield_ref.png');
        sheetPath = await _writeSheetPng(tmp, 'apply_strip_2x2.png');
        stagePath = await _writePosterPng(tmp, 'stage_snapshot.png');
        // Decode FileImages in the real async zone BEFORE pumpWidget so Flutter's
        // imageCache already holds the decoded frames when AgentPane mounts.
        for (final p in [refPath, sheetPath, stagePath]) {
          final stream = FileImage(File(p)).resolve(ImageConfiguration.empty);
          final done = Completer<void>();
          late ImageStreamListener listener;
          listener = ImageStreamListener(
            (_, _) {
              if (!done.isCompleted) done.complete();
              stream.removeListener(listener);
            },
            onError: (_, _) {
              if (!done.isCompleted) done.complete();
              stream.removeListener(listener);
            },
          );
          stream.addListener(listener);
          await done.future.timeout(const Duration(seconds: 5));
        }
      });
      addTearDown(() => tmp.deleteSync(recursive: true));

      const swatches = [
        0xFFF3EFE6,
        0xFF14181E,
        0xFFF5E633,
        0xFF69B0AC,
        0xFFDC9FB4,
      ];
      final session =
          AcpChatSession(
              'Cursor',
              const AcpAgentConfig(command: 'echo'),
              tmp.path,
            )
            ..starting = false
            ..supportsImage = true
            ..sendImages = false
            ..turnMode = AgentTurnMode.edit;
      addTearDown(session.dispose);

      session.entries.addAll([
        Entry(
          Said.you,
          'このリファレンスの色と質感だけ今の構図に移植して（元の星と矩形は残して）',
          const {},
          'Scene (4 layers) · 1.43s',
          null,
          [
            (
              path: refPath,
              base64: null,
              label: 'endfield_ref.png',
              badge: 'STYLE',
              swatches: swatches,
            ),
          ],
          stagePath,
        ),
        Entry(
          Said.thought,
          'Preserve existing 4 layers (text, pink rect, yellow rect, blue star) and transfer palette + industrial hairline details only.',
        ),
        Entry(
          Said.tool,
          '',
          const {
            'title': 'motolii: apply_ops',
            'status': 'completed',
            'locations': [
              {'path': 'programs/fx/_mcp/apply_strip_2x2.png'},
            ],
          },
          '',
          null,
          [
            (
              path: sheetPath,
              base64: null,
              label: '2×2 Contact Sheet + Onion (0.00–2.40s)',
              badge: '2×2 + ONION',
              swatches: const [],
            ),
          ],
        ),
        Entry(Said.agent, '元の4レイヤーの構図を保ったまま、パレットと細線ディテールを反映しました。'),
      ]);
      session.latestVisual = (
        path: sheetPath,
        base64: null,
        label: '2×2 Contact Sheet + Onion (0.00–2.40s)',
        badge: '2×2 + ONION',
        swatches: const [],
      );

      tester.view.physicalSize = const Size(380, 880);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => ColoredBox(
                  color: DarkGrey.g07,
                  child: SizedBox(
                    width: 380,
                    height: 880,
                    child: AgentPane(
                      previewSession: session,
                      previewAttachments: [refPath],
                      previewSwatches: {refPath: swatches},
                      previewModes: {refPath: ReferenceMode.style},
                      previewSituation: '荷電性のポリマー · 1.43s · 120 BPM',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      // Magpie breathes on a repeating Timer, so pump discrete frames instead of pumpAndSettle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await expectLater(
        find.byType(AgentPane),
        matchesGoldenFile('goldens/agent_pane_modern.png'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'agent pane — picker with installed active, registry, official SVGs, and flush-right header',
    (tester) async {
      final tmp = Directory.systemTemp.createTempSync(
        'motolii_agent_picker_golden_',
      );
      clearAgentIconCacheForTest();
      addTearDown(() {
        clearAgentIconCacheForTest();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      _writeIconSvg(tmp, 'claude-acp', _claudeSvg);
      _writeIconSvg(tmp, 'cursor', _cursorSvg);
      _writeIconSvg(tmp, 'codex-acp', _codexSvg);
      _writeIconSvg(tmp, 'gemini-cli', _geminiSvg);
      _writeIconSvg(tmp, 'goose', _gooseSvg);

      final activeSession = AcpChatSession(
        'Claude Code',
        const AcpAgentConfig(command: 'claude'),
        tmp.path,
      )..starting = false;
      addTearDown(activeSession.dispose);

      const agents = [
        AgentEntry(
          'claude-acp',
          'Claude Code',
          ['claude'],
          {},
          description: 'Anthropic autonomous coding agent',
          method: 'binary',
          installed: true,
        ),
        AgentEntry(
          'cursor',
          'Cursor',
          ['cursor-agent'],
          {},
          description: 'Cursor ACP runtime with vision',
          method: 'binary',
          installed: true,
        ),
        AgentEntry(
          'local-motion',
          'Motion Studio Script',
          ['motion-acp'],
          {},
          description: 'Custom local ACP agent',
          method: 'custom',
          installed: true,
        ),
        AgentEntry(
          'codex-acp',
          'Codex CLI',
          ['npx', '-y', '@zed-industries/codex-acp'],
          {},
          description: 'OpenAI Codex agent over ACP',
          method: 'npx',
          installed: false,
        ),
        AgentEntry(
          'gemini-cli',
          'Gemini CLI',
          ['npx', '-y', '@google/gemini-cli', '--experimental-acp'],
          {},
          description: 'Google Gemini terminal agent',
          method: 'npx',
          installed: false,
        ),
        AgentEntry(
          'goose',
          'Goose',
          ['goose', 'acp'],
          {},
          description: 'Open-source developer agent by Block',
          method: 'binary',
          installed: false,
        ),
        AgentEntry(
          'opencode',
          'OpenCode',
          ['npx', '-y', 'opencode-acp'],
          {},
          description: 'Terminal coding agent (no official icon fallback)',
          method: 'npx',
          installed: false,
        ),
      ];

      const panelWidth = 380.0;
      const panelHeight = 560.0;
      tester.view.physicalSize = const Size(panelWidth, panelHeight);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => ColoredBox(
                  color: DarkGrey.g07,
                  child: SizedBox(
                    width: panelWidth,
                    height: panelHeight,
                    child: AgentPane(
                      previewSession: activeSession,
                      previewAgents: agents,
                      previewChoosing: true,
                      previewOwnFolder: tmp.path,
                      previewSituation: 'Scene · 0.00s',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final reloadRect = tester.getRect(
        find.byKey(const ValueKey('agent-refresh')),
      );
      expect(reloadRect.right, closeTo(panelWidth - WindowTokens.inset, 0.5));

      await expectLater(
        find.byType(AgentPane),
        matchesGoldenFile('goldens/agent_pane_picker.png'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  for (final light in [false, true]) {
    testWidgets('agent pane — sign-in gate (${light ? 'light' : 'dark'})', (
      tester,
    ) async {
      final prevShade = Grey.shade.value;
      Grey.shade.value = light ? Shade.light : Shade.dark;
      addTearDown(() => Grey.shade.value = prevShade);

      late Directory tmp;
      await tester.runAsync(() async {
        tmp = await Directory.systemTemp.createTemp(
          'motolii_agent_signin_golden_',
        );
        clearAgentIconCacheForTest();
        _writeIconSvg(tmp, 'codex', _codexSvg);
      });
      addTearDown(() {
        clearAgentIconCacheForTest();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final session =
          AcpChatSession(
              'Codex',
              const AcpAgentConfig(command: 'echo'),
              tmp.path,
              line: const ['npx', '-y', '@agentclientprotocol/codex-acp'],
            )
            ..starting = false
            ..needsSignIn = true
            ..signInWhy = 'Authentication required'
            ..ways = [
              SignInWay({
                'id': 'chatgpt',
                'name': 'Login with ChatGPT',
                'description': 'Use your ChatGPT login with Codex CLI',
              }),
              SignInWay({
                'id': 'claude-cli',
                'name': 'Log in via Terminal',
                'description': 'Run interactive login in Terminal',
                'type': 'terminal',
                '_meta': {
                  'terminal-auth': {
                    'command': '/usr/local/bin/node',
                    'args': ['/opt/codex/bin/codex-acp', '--login'],
                  },
                },
              }),
              SignInWay({
                'id': 'openai-api-key',
                'name': 'Use OPENAI_API_KEY',
                'type': 'env_var',
                'vars': [
                  {'name': 'OPENAI_API_KEY', 'label': 'OpenAI API Key'},
                ],
              }),
            ];
      addTearDown(session.dispose);

      const panelWidth = 320.0;
      const panelHeight = 520.0;
      tester.view.physicalSize = const Size(panelWidth, panelHeight);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => ColoredBox(
                  color: WindowTokens.body,
                  child: SizedBox(
                    width: panelWidth,
                    height: panelHeight,
                    child: AgentPane(
                      previewSession: session,
                      previewOwnFolder: tmp.path,
                      previewSituation: 'Scene · 0.00s',
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await expectLater(
        find.byType(AgentPane),
        matchesGoldenFile(
          'goldens/agent_pane_sign_in_${light ? 'light' : 'dark'}.png',
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }
}
