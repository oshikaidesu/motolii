// Unit and widget tests for PanelHeader flush-right alignment, AgentEntry.iconUrl parsing,
// SVG icon sanitization/caching/concurrency, and the redesigned AgentPane picker & headers.
import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PointerDeviceKind;

import 'package:acpd_io/acpd_io.dart' show AcpAgentConfig;
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart' show SvgPicture;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/agent/agent_registry_file.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/primitives/controls.dart' show IconPress;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/workspace/agent/acp_chat_session.dart';
import 'package:motolii/workspace/agent/agent_login_terminal.dart'
    show extractSignInUrl;
import 'package:motolii/workspace/agent/agent_pane.dart';
import 'package:motolii/workspace/agent/agent_registry.dart';
import 'package:motolii/workspace/agent/agent_sign_in.dart' show SignInWay;

const _validSvg =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<circle cx="12" cy="12" r="8" fill="currentColor"/>'
    '</svg>';

Widget _wrap(Widget child, {double width = 360, double height = 640}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Overlay(
        initialEntries: [
          OverlayEntry(
            builder: (_) => Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: width, height: height, child: child),
            ),
          ),
        ],
      ),
    );

void main() {
  group('PanelHeader flush-right trailing alignment', () {
    testWidgets('pushes trailing widget flush right when title is non-empty', (
      tester,
    ) async {
      const panelWidth = 360.0;
      await tester.pumpWidget(
        _wrap(
          PanelHeader(
            'Agent',
            trailing: [
              IconPress(
                (ink) => Glyph(AppGlyphs.reload, size: 11, color: ink),
                key: const ValueKey('hdr-reload'),
                onTap: () {},
              ),
            ],
          ),
          width: panelWidth,
          height: 40,
        ),
      );
      final reloadRect = tester.getRect(
        find.byKey(const ValueKey('hdr-reload')),
      );
      expect(reloadRect.right, closeTo(panelWidth - WindowTokens.inset, 0.5));
    });

    testWidgets(
      'pushes trailing flush right with non-Expanded leading and non-empty title',
      (tester) async {
        const panelWidth = 360.0;
        await tester.pumpWidget(
          _wrap(
            PanelHeader(
              'Switch Agent',
              leading: IconPress(
                (ink) => Glyph(AppGlyphs.back, size: 11, color: ink),
                key: const ValueKey('hdr-back'),
                onTap: () {},
              ),
              trailing: [
                IconPress(
                  (ink) => Glyph(AppGlyphs.reload, size: 11, color: ink),
                  key: const ValueKey('hdr-reload'),
                  onTap: () {},
                ),
              ],
            ),
            width: panelWidth,
            height: 40,
          ),
        );
        final backRect = tester.getRect(find.byKey(const ValueKey('hdr-back')));
        final reloadRect = tester.getRect(
          find.byKey(const ValueKey('hdr-reload')),
        );
        expect(backRect.left, closeTo(WindowTokens.inset, 0.5));
        expect(reloadRect.right, closeTo(panelWidth - WindowTokens.inset, 0.5));
      },
    );

    testWidgets('uses Spacer when title is empty and leading is not Expanded', (
      tester,
    ) async {
      const panelWidth = 360.0;
      await tester.pumpWidget(
        _wrap(
          PanelHeader(
            '',
            leading: const SizedBox(width: 24, height: 16),
            trailing: [
              SizedBox(key: const ValueKey('hdr-end'), width: 20, height: 20),
            ],
          ),
          width: panelWidth,
          height: 40,
        ),
      );
      final endRect = tester.getRect(find.byKey(const ValueKey('hdr-end')));
      expect(endRect.right, closeTo(panelWidth - WindowTokens.inset, 0.5));
    });

    testWidgets(
      'pushes trailing flush right when leading is Expanded and title is empty',
      (tester) async {
        const panelWidth = 360.0;
        await tester.pumpWidget(
          _wrap(
            PanelHeader(
              '',
              leading: const Expanded(child: Text('Left tabs')),
              trailing: [
                SizedBox(key: const ValueKey('hdr-end'), width: 20, height: 20),
              ],
            ),
            width: panelWidth,
            height: 40,
          ),
        );
        expect(tester.takeException(), isNull);
        final endRect = tester.getRect(find.byKey(const ValueKey('hdr-end')));
        expect(endRect.right, closeTo(panelWidth - WindowTokens.inset, 0.5));
      },
    );

    testWidgets(
      'handles Expanded leading with non-empty title without overflow',
      (tester) async {
        const panelWidth = 360.0;
        await tester.pumpWidget(
          _wrap(
            PanelHeader(
              'Extra',
              leading: const Expanded(child: Text('Left tabs')),
              trailing: [
                SizedBox(key: const ValueKey('hdr-end'), width: 20, height: 20),
              ],
            ),
            width: panelWidth,
            height: 40,
          ),
        );
        expect(tester.takeException(), isNull);
        expect(find.text('Extra'), findsOneWidget);
        expect(find.byKey(const ValueKey('hdr-end')), findsOneWidget);
      },
    );
  });

  group('AgentEntry.iconUrl parsing', () {
    test('parses icon from registry.json and defaults to empty string', () {
      final raw = jsonEncode({
        'agents': [
          {
            'id': 'claude-acp',
            'name': 'Claude Code',
            'description': 'Anthropic coding agent',
            'icon': '  https://cdn.agentclientprotocol.com/registry/v1/latest/claude.svg  ',
            'distribution': {
              'npx': {'package': '@zed-industries/claude-code-acp'},
            },
          },
          {
            'id': 'no-icon',
            'name': 'Plain Agent',
            'distribution': {
              'uvx': {'package': 'plain-acp'},
            },
          },
          {
            'id': 'excluded-id',
            'name': 'Excluded',
            'icon': 'https://example.com/a.svg',
            'distribution': {
              'npx': {'package': 'excluded-acp'},
            },
          },
        ],
      });

      final entries = parseAgentRegistryJson(
        raw,
        excludeIds: const {'excluded-id'},
      );
      expect(entries, hasLength(2));
      expect(entries[0].id, 'claude-acp');
      expect(
        entries[0].iconUrl,
        'https://cdn.agentclientprotocol.com/registry/v1/latest/claude.svg',
      );
      expect(entries[1].id, 'no-icon');
      expect(entries[1].iconUrl, '');
    });

    test('reads optional icon from custom.json', () {
      final tmp = Directory.systemTemp.createTempSync('motolii_custom_agent_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final customFile = File('${tmp.path}/agents/custom.json')
        ..parent.createSync(recursive: true);
      customFile.writeAsStringSync(
        jsonEncode([
          {
            'id': 'local-bot',
            'name': 'Local Bot',
            'command': 'my-agent',
            'icon': 'https://example.com/local-bot.svg',
          },
          {'id': 'minimal-bot', 'command': 'minimal-agent'},
        ]),
      );

      final custom = customAgents(tmp.path);
      expect(custom, hasLength(2));
      expect(custom[0].method, 'custom');
      expect(custom[0].installed, isTrue);
      expect(custom[0].iconUrl, 'https://example.com/local-bot.svg');
      expect(custom[1].iconUrl, '');
    });
  });

  group('Agent SVG icon sanitization and caching', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('motolii_agent_icons_');
      clearAgentIconCacheForTest();
      agentIconFetcherOverride = null;
    });

    tearDown(() {
      agentIconFetcherOverride = null;
      clearAgentIconCacheForTest();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test(
      'sanitizeAgentIconSvg accepts valid SVG and blocks unsafe payloads',
      () {
        expect(sanitizeAgentIconSvg(_validSvg), _validSvg);
        expect(
          sanitizeAgentIconSvg(
            '<svg viewBox="0 0 16 16"><defs><path id="a" d="M0 0h1v1z"/></defs>'
            '<use href="#a"/></svg>',
          ),
          isNotNull,
        );

        // Missing tags
        expect(sanitizeAgentIconSvg(''), isNull);
        expect(sanitizeAgentIconSvg('<div>not svg</div>'), isNull);
        expect(sanitizeAgentIconSvg('<svg><circle/></svg'), isNull);

        // Dangerous payloads
        expect(
          sanitizeAgentIconSvg('<svg><script>alert(1)</script></svg>'),
          isNull,
        );
        expect(
          sanitizeAgentIconSvg('<svg><SCRIPT>alert(1)</SCRIPT></svg>'),
          isNull,
        );
        expect(
          sanitizeAgentIconSvg(
            '<svg><foreignObject><body/></foreignObject></svg>',
          ),
          isNull,
        );
        expect(
          sanitizeAgentIconSvg('<svg><a href="javascript:alert(1)"/></svg>'),
          isNull,
        );
        expect(
          sanitizeAgentIconSvg(
            '<svg><image href="https://evil.example/x.png"/></svg>',
          ),
          isNull,
        );
        expect(
          sanitizeAgentIconSvg(
            '<svg><image xlink:href="http://evil.example/x.png"/></svg>',
          ),
          isNull,
        );
        expect(
          sanitizeAgentIconSvg('<svg onload="alert(1)"><circle/></svg>'),
          isNull,
        );

        // Oversized (> 64KB)
        final huge = '<svg>${'a' * (65 * 1024)}</svg>';
        expect(sanitizeAgentIconSvg(huge), isNull);
      },
    );

    test(
      'rejects unsafe agent IDs with path traversal or separators',
      () async {
        var calls = 0;
        agentIconFetcherOverride = (uri) async {
          calls++;
          return (
            bytes: Uint8List.fromList(utf8.encode(_validSvg)),
            contentType: 'image/svg+xml',
            finalUri: uri,
            statusCode: 200,
            error: null,
          );
        };

        for (final badId in ['', '   ', '.', '..', '../evil', 'a/b', r'a\b']) {
          expect(cachedAgentIconSvg(badId, tmp.path), isNull);
          expect(
            await fetchAgentIconSvg(
              badId,
              'https://example.com/a.svg',
              tmp.path,
            ),
            isNull,
          );
        }
        expect(calls, 0);
      },
    );

    test('caches fetched SVG to disk and memory, and reloads synchronously from disk', () async {
      var calls = 0;
      agentIconFetcherOverride = (uri) async {
        calls++;
        return (
          bytes: Uint8List.fromList(utf8.encode(_validSvg)),
          contentType: 'image/svg+xml',
          finalUri: uri,
          statusCode: 200,
          error: null,
        );
      };

      // Cache miss before fetch must NOT prevent subsequent fetch.
      expect(cachedAgentIconSvg('claude-acp', tmp.path), isNull);

      final fetched = await fetchAgentIconSvg(
        'claude-acp',
        'https://cdn.agentclientprotocol.com/registry/claude.svg',
        tmp.path,
      );
      expect(fetched, _validSvg);
      expect(calls, 1);

      final diskFile = File('${tmp.path}/agents/icons/claude-acp.svg');
      expect(diskFile.existsSync(), isTrue);
      expect(diskFile.readAsStringSync(), _validSvg);

      // Second fetch hits memory cache without network.
      expect(
        await fetchAgentIconSvg(
          'claude-acp',
          'https://cdn.agentclientprotocol.com/registry/claude.svg',
          tmp.path,
        ),
        _validSvg,
      );
      expect(calls, 1);

      // Clearing memory cache still reads synchronously from disk.
      clearAgentIconCacheForTest();
      expect(cachedAgentIconSvg('claude-acp', tmp.path), _validSvg);
    });

    test('rejects non-HTTPS URLs and negative-caches failed fetches', () async {
      var calls = 0;
      agentIconFetcherOverride = (uri) async {
        calls++;
        return (
          bytes: null,
          contentType: '',
          finalUri: uri,
          statusCode: 404,
          error: 'HTTP 404',
        );
      };

      // HTTP (non-HTTPS) rejected before fetcher.
      expect(
        await fetchAgentIconSvg(
          'http-agent',
          'http://example.com/icon.svg',
          tmp.path,
        ),
        isNull,
      );
      expect(calls, 0);

      // Failed HTTPS fetch is negative-cached for the session.
      expect(
        await fetchAgentIconSvg(
          'missing-agent',
          'https://example.com/404.svg',
          tmp.path,
        ),
        isNull,
      );
      expect(calls, 1);
      expect(
        await fetchAgentIconSvg(
          'missing-agent',
          'https://example.com/404.svg',
          tmp.path,
        ),
        isNull,
      );
      expect(calls, 1);

      // Clearing failed cache allows retry.
      clearFailedAgentIconCache();
      expect(
        await fetchAgentIconSvg(
          'missing-agent',
          'https://example.com/404.svg',
          tmp.path,
        ),
        isNull,
      );
      expect(calls, 2);
    });

    test(
      'deduplicates in-flight requests and caps concurrent downloads',
      () async {
        var dedupCalls = 0;
        final dedupGate = Completer<void>();
        agentIconFetcherOverride = (uri) async {
          dedupCalls++;
          await dedupGate.future;
          return (
            bytes: Uint8List.fromList(utf8.encode(_validSvg)),
            contentType: 'image/svg+xml',
            finalUri: uri,
            statusCode: 200,
            error: null,
          );
        };

        final futures = [
          fetchAgentIconSvg('dup', 'https://example.com/dup.svg', tmp.path),
          fetchAgentIconSvg('dup', 'https://example.com/dup.svg', tmp.path),
          fetchAgentIconSvg('dup', 'https://example.com/dup.svg', tmp.path),
        ];
        await Future<void>.delayed(Duration.zero);
        dedupGate.complete();
        final results = await Future.wait(futures);
        expect(results, everyElement(_validSvg));
        expect(dedupCalls, 1);

        // Concurrency cap: launch 10 distinct IDs and verify active count <= 5.
        var active = 0;
        var peak = 0;
        agentIconFetcherOverride = (uri) async {
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(const Duration(milliseconds: 15));
          active--;
          return (
            bytes: Uint8List.fromList(utf8.encode(_validSvg)),
            contentType: 'image/svg+xml',
            finalUri: uri,
            statusCode: 200,
            error: null,
          );
        };

        final batch = await Future.wait([
          for (var i = 0; i < 10; i++)
            fetchAgentIconSvg(
              'agent-$i',
              'https://example.com/$i.svg',
              tmp.path,
            ),
        ]);
        expect(batch, everyElement(_validSvg));
        expect(peak, lessThanOrEqualTo(5));
        expect(peak, greaterThan(1));
      },
    );
  });

  group('AgentPane picker and header UI', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('motolii_agent_pane_ui_');
      clearAgentIconCacheForTest();
      final iconFile = File('${tmp.path}/agents/icons/claude-acp.svg')
        ..parent.createSync(recursive: true);
      iconFile.writeAsStringSync(_validSvg);
    });

    tearDown(() {
      clearAgentIconCacheForTest();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    testWidgets(
      'picker shows Switch Agent header with flush-right reload, SVG icon, check mark, and hover hints',
      (tester) async {
        final session = AcpChatSession(
          'Claude Code',
          const AcpAgentConfig(command: 'echo'),
          tmp.path,
        )..starting = false;
        addTearDown(session.dispose);

        const agents = [
          AgentEntry(
            'claude-acp',
            'Claude Code',
            ['claude'],
            {},
            description: 'Anthropic coding agent',
            method: 'binary',
            installed: true,
          ),
          AgentEntry(
            'custom-local',
            'Local Helper',
            ['local-helper'],
            {},
            description: 'Custom ACP agent',
            method: 'custom',
            installed: true,
          ),
          AgentEntry(
            'codex-acp',
            'Codex CLI',
            ['npx', '-y', '@zed-industries/codex-acp'],
            {},
            description: 'OpenAI Codex via ACP',
            method: 'npx',
            installed: false,
          ),
        ];

        const panelWidth = 360.0;
        await tester.pumpWidget(
          _wrap(
            AgentPane(
              previewSession: session,
              previewAgents: agents,
              previewChoosing: true,
              previewOwnFolder: tmp.path,
              previewSituation: 'Scene · 0.00s',
            ),
            width: panelWidth,
            height: 600,
          ),
        );
        await tester.pump();

        // Header: back icon + Switch Agent + flush-right reload; no floating 'Back' text.
        expect(find.text('Switch Agent'), findsOneWidget);
        expect(find.text('Back'), findsNothing);
        expect(find.byKey(const ValueKey('agent-picker-back')), findsOneWidget);
        final reloadRect = tester.getRect(
          find.byKey(const ValueKey('agent-refresh')),
        );
        expect(reloadRect.right, closeTo(panelWidth - WindowTokens.inset, 0.5));

        // Sections use clean 'Installed · N' and 'Registry · N' with no ALL CAPS or method badges.
        expect(find.text('Installed · 2'), findsOneWidget);
        expect(find.text('Registry · 1'), findsOneWidget);
        expect(find.text('ready'), findsNothing);
        expect(find.text('npx'), findsNothing);
        expect(find.text('binary'), findsNothing);

        // Cached official SVG renders via SvgPicture; Connect is hidden when not hovered.
        expect(find.byType(SvgPicture), findsOneWidget);
        expect(find.text('Connect'), findsNothing);

        // Hovering a Registry row reveals subtle 'Connect'.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer();
        addTearDown(mouse.removePointer);
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('agent-row-codex-acp'))),
        );
        await tester.pump();
        expect(find.text('Connect'), findsOneWidget);

        // Tapping Back returns to conversation header with flush-right Switch trigger.
        await tester.tap(find.byKey(const ValueKey('agent-picker-back')));
        await tester.pump();
        expect(find.text('Switch Agent'), findsNothing);
        expect(find.byKey(const ValueKey('agent-new-thread')), findsOneWidget);
        final switchRect = tester.getRect(
          find.byKey(const ValueKey('agent-switch-trigger')),
        );
        expect(switchRect.right, closeTo(panelWidth - WindowTokens.inset, 0.5));

        // Tapping + opens New Thread picker header.
        await tester.tap(find.byKey(const ValueKey('agent-new-thread')));
        await tester.pump();
        expect(find.text('New Thread'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'header account button opens and closes existing ACP sign-in card on demand',
      (tester) async {
        final session =
            AcpChatSession(
                'Claude Code',
                const AcpAgentConfig(command: 'echo'),
                tmp.path,
                line: const ['claude'],
              )
              ..starting = false
              ..ways = [
                SignInWay({
                  'id': 'claude-login',
                  'name': 'Log in with Claude',
                  'description': 'Authenticate via browser',
                  'type': 'terminal',
                }),
              ];
        addTearDown(session.dispose);

        await tester.pumpWidget(
          _wrap(
            AgentPane(
              previewSession: session,
              previewOwnFolder: tmp.path,
              previewSituation: 'Scene · 0.00s',
            ),
            width: 240,
            height: 520,
          ),
        );
        await tester.pump();

        final signInBtn = find.byKey(const ValueKey('agent-sign-in'));
        expect(signInBtn, findsOneWidget);
        expect(find.text('Sign in to Claude Code'), findsNothing);

        // Open sign-in card on demand from header (even when not blocked by auth_required).
        await tester.tap(signInBtn);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Sign in to Claude Code'), findsOneWidget);
        expect(find.text('Log in with Claude'), findsOneWidget);
        expect(find.text('Close'), findsOneWidget);

        // Close via Close action button.
        await tester.tap(find.text('Close'));
        await tester.pump();
        expect(find.text('Sign in to Claude Code'), findsNothing);

        // Toggle open & closed via the header status pill itself.
        await tester.tap(signInBtn);
        await tester.pump();
        expect(find.text('Sign in to Claude Code'), findsOneWidget);
        expect(find.text('Disconnected'), findsAtLeastNWidgets(1));
        await tester.tap(signInBtn);
        await tester.pump();
        expect(find.text('Sign in to Claude Code'), findsNothing);

        // Error card exposes a direct Sign in action when disconnected.
        session.entries.add(Entry(Said.error, 'Agent exited unexpectedly'));
        session.notifyListeners();
        await tester.pump();
        expect(find.text('Agent exited unexpectedly'), findsOneWidget);
        final errorSignIn = find.descendant(
          of: find.byType(ListView),
          matching: find.text('Sign in'),
        );
        expect(errorSignIn, findsOneWidget);
        await tester.tap(errorSignIn);
        await tester.pump();
        expect(find.text('Sign in to Claude Code'), findsOneWidget);

        // Once sign-in succeeds, the notice banner appears, card auto-closes permanently,
        // and dismissing the banner does NOT reopen the sign-in card.
        session.entries.removeWhere((e) => e.who == Said.error);
        session.signInSuccessCount++;
        session.signInNotice = 'Signed in to Claude Code';
        session.notifyListeners();
        await tester.pump();
        expect(find.text('Sign in to Claude Code'), findsNothing);
        expect(
          find.byKey(const ValueKey('agent-sign-in-notice')),
          findsOneWidget,
        );
        expect(find.text('Signed in to Claude Code'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('agent-sign-in-notice-close')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('agent-sign-in-notice')),
          findsNothing,
        );
        expect(find.text('Sign in to Claude Code'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('ACP SignInWay parsing and end-to-end auth + prompt handshake', () {
    test(
      'SignInWay parses _meta["terminal-auth"] command, args, env, and label',
      () {
        final way = SignInWay({
          'id': 'claude-login',
          '_meta': {
            'terminal-auth': {
              'command': '/usr/local/bin/claude',
              'args': ['/login'],
              'env': {'CLAUDE_LOGIN': '1'},
              'label': 'Claude Login',
            },
          },
        });
        expect(way.terminal, isTrue);
        expect(way.name, 'Claude Login');
        expect(way.command, '/usr/local/bin/claude');
        expect(way.args, ['/login']);
        expect(way.env, {'CLAUDE_LOGIN': '1'});
      },
    );

    test('end-to-end stdio ACP auth_required -> authenticate -> session/new -> prompt clears errors and verifies live reply', () async {
      final tmp = Directory.systemTemp.createTempSync('motolii_acp_e2e_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final script = File('${tmp.path}/mock_acp.py')
        ..writeAsStringSync(r'''
import json, os, sys

authed = os.environ.get("MOCK_API_KEY") == "secret-ok"
caps_seen = {}

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    params = msg.get("params") or {}
    if method == "initialize":
        caps_seen = params.get("clientCapabilities") or {}
        has_legacy = bool((caps_seen.get("_meta") or {}).get("terminal-auth"))
        has_new = bool((caps_seen.get("auth") or {}).get("terminal"))
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "protocolVersion": 1,
                "agentInfo": {"name": "MockAgent", "version": "1.0"},
                "agentCapabilities": {"promptCapabilities": {"image": False}},
                "authMethods": [
                    {
                        "id": "oauth",
                        "name": "Sign in via ACP",
                        "description": f"caps:{has_legacy}:{has_new}",
                    },
                    {
                        "id": "api-key",
                        "name": "API Key",
                        "vars": [{"name": "MOCK_API_KEY", "label": "API Key"}],
                    },
                ],
            },
        })
    elif method == "authenticate":
        if params.get("methodId") == "oauth":
            authed = True
            send({"jsonrpc": "2.0", "id": mid, "result": {}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": "Unknown auth method"}})
    elif method == "session/new":
        if not authed:
            send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32000, "message": "Not logged in"}})
        else:
            send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-1"}})
    elif method == "session/prompt":
        send({
            "jsonrpc": "2.0",
            "method": "session/update",
            "params": {
                "sessionId": "sess-1",
                "update": {
                    "sessionUpdate": "agent_message_chunk",
                    "content": {"type": "text", "text": "pong"},
                },
            },
        })
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
''');

      final session = AcpChatSession(
        'MockAgent',
        AcpAgentConfig(
          command: Platform.isWindows ? 'python' : 'python3',
          args: [script.path],
          workingDirectory: tmp.path,
        ),
        tmp.path,
        line: [Platform.isWindows ? 'python' : 'python3', script.path],
      );
      addTearDown(session.dispose);

      await session.start();
      expect(session.needsSignIn, isTrue);
      expect(session.ready, isFalse);
      expect(session.signInWhy, 'Not logged in');
      expect(session.ways, hasLength(2));
      // Both legacy `_meta['terminal-auth']` and new `auth.terminal` capabilities were advertised.
      expect(session.ways.first.about, 'caps:True:True');

      // Stale error entry must disappear once sign-in succeeds.
      session.entries.add(Entry(Said.error, 'Previous auth failure'));
      await session.signIn(session.ways.first);
      expect(session.needsSignIn, isFalse);
      expect(session.ready, isTrue);
      expect(session.signInWhy, isEmpty);
      expect(session.entries.where((e) => e.who == Said.error), isEmpty);
      expect(session.signInNotice, 'Signed in to MockAgent');

      // Live prompt round-trip proves the authenticated session actually communicates.
      await session.send('ping');
      expect(session.signInNotice, isNull);
      expect(
        session.entries.any((e) => e.who == Said.agent && e.text == 'pong'),
        isTrue,
      );

      // env_var sign-in restarts the process with session-only env and reconnects cleanly.
      await session.signIn(
        session.ways[1],
        envValues: const {'MOCK_API_KEY': 'secret-ok'},
      );
      expect(session.needsSignIn, isFalse);
      expect(session.ready, isTrue);
      expect(session.signInNotice, 'Signed in to MockAgent');
    });

    test('SignInWay pairs _meta["terminal-auth"].command with its own args instead of mixing top-level args', () {
      final way = SignInWay({
        'id': 'claude-login',
        'name': 'Log in with Claude',
        'description': 'Run `claude /login` in the terminal',
        'type': 'terminal',
        'args': ['--cli'],
        '_meta': {
          'terminal-auth': {
            'command': '/usr/local/bin/node',
            'args': ['/opt/claude/bin/claude-agent-acp', '--cli'],
            'label': 'Claude Login',
          },
        },
      });
      expect(way.terminal, isTrue);
      expect(way.command, '/usr/local/bin/node');
      expect(way.args, ['/opt/claude/bin/claude-agent-acp', '--cli']);
      expect(
        way.resolvedTerminalWords(const [
          'npx',
          '-y',
          '@agentclientprotocol/claude-agent-acp',
        ]),
        ['/usr/local/bin/node', '/opt/claude/bin/claude-agent-acp', '--cli'],
      );
    });

    test('terminalFallbackWords strips acp flag and appends login for binary CLI agents', () {
      final cursor = AcpChatSession(
        'Cursor',
        const AcpAgentConfig(command: 'echo'),
        Directory.systemTemp.path,
        line: const ['cursor-agent', 'acp'],
      );
      addTearDown(cursor.dispose);
      expect(cursor.terminalFallbackWords, ['cursor-agent', 'login']);

      final gemini = AcpChatSession(
        'Gemini CLI',
        const AcpAgentConfig(command: 'echo'),
        Directory.systemTemp.path,
        line: const ['npx', '-y', '@google/gemini-cli', '--acp'],
      );
      addTearDown(gemini.dispose);
      expect(gemini.terminalFallbackWords, ['npx', '-y', '@google/gemini-cli']);
    });

    test('auth/status_update unauthenticated keeps needsSignIn true even when session/new succeeds, and RpcError.data.message is surfaced', () async {
      final tmp = Directory.systemTemp.createTempSync('motolii_acp_status_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final script = File('${tmp.path}/mock_status_acp.py')
        ..writeAsStringSync(r'''
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid = msg.get("id")
    method = msg.get("method")
    if method == "initialize":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "result": {
                "protocolVersion": 1,
                "agentInfo": {"name": "Claude Agent", "version": "0.112.0"},
                "agentCapabilities": {"auth": {"logout": {}, "status": {}}},
                "authMethods": [
                    {"id": "claude-login", "name": "Log in with Claude", "type": "terminal", "args": ["--cli"]},
                ],
            },
        })
        send({
            "jsonrpc": "2.0",
            "method": "_auth/status_update",
            "params": {"authStatus": {"kind": "none", "label": "Not logged in"}},
        })
    elif method == "session/new":
        send({
            "jsonrpc": "2.0",
            "method": "auth/status_update",
            "params": {"state": "unauthenticated"},
        })
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-unauthed"}})
    elif method == "authenticate":
        send({
            "jsonrpc": "2.0",
            "id": mid,
            "error": {
                "code": -32000,
                "message": "Authentication required",
                "data": {"message": "Please run 'agent login' first."},
            },
        })
''');

      final session = AcpChatSession(
        'Claude Agent',
        AcpAgentConfig(
          command: Platform.isWindows ? 'python' : 'python3',
          args: [script.path],
          workingDirectory: tmp.path,
        ),
        tmp.path,
        line: [Platform.isWindows ? 'python' : 'python3', script.path],
      );
      addTearDown(session.dispose);

      await session.start();
      expect(session.needsSignIn, isTrue);
      expect(session.ready, isFalse);
      expect(session.supportsLogout, isTrue);
      expect(session.authStatusLabel, 'Not logged in');

      // Verify RpcError.data['message'] surfaces verbatim instead of generic error.message.
      final authWay = SignInWay({'id': 'cursor_login', 'name': 'Cursor Login'});
      await session.signIn(authWay);
      expect(session.signInWhy, "Please run 'agent login' first.");
    });

    testWidgets(
      'full-focus sign-in gate hides empty composer, collapses secondary env_var form, and toggles secret reveal',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('motolii_sign_in_ui_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final session =
            AcpChatSession(
                'Codex',
                const AcpAgentConfig(command: 'echo'),
                tmp.path,
                line: const ['codex-acp'],
              )
              ..starting = false
              ..needsSignIn = true
              ..signInWhy = 'Authentication required'
              ..ways = [
                SignInWay({
                  'id': 'chatgpt',
                  'name': 'Login with ChatGPT',
                  'description': 'Use your ChatGPT subscription',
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

        await tester.pumpWidget(
          _wrap(
            AgentPane(
              previewSession: session,
              previewOwnFolder: tmp.path,
              previewSituation: 'Scene · 0.00s',
            ),
            width: 300,
            height: 540,
          ),
        );
        await tester.pump();

        expect(find.text('Sign in to Codex'), findsOneWidget);
        expect(find.text('Login with ChatGPT'), findsOneWidget);
        expect(find.text('Visual Motion Agent'), findsNothing);
        // Secondary env_var form starts collapsed until user opens it.
        expect(
          find.byKey(const ValueKey('agent-sign-in-field-OPENAI_API_KEY')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(const ValueKey('agent-sign-in-env-toggle-openai-api-key')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('agent-sign-in-field-OPENAI_API_KEY')),
          findsOneWidget,
        );
        expect(find.text('Show'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('agent-sign-in-reveal-OPENAI_API_KEY')),
        );
        await tester.pump();
        expect(find.text('Hide'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test('extractSignInUrl strips ANSI codes and extracts OAuth URLs from agent errors and PTY output', () {
      expect(
        extractSignInUrl(
          'Failed to open browser for login. Please visit: https://cursor.com/loginDeepControl?challenge=abc&mode=login.',
        ),
        'https://cursor.com/loginDeepControl?challenge=abc&mode=login',
      );
      expect(
        extractSignInUrl(
          '\x1B[36mOpen this link:\x1B[0m https://claude.ai/oauth/authorize?code=123\r\n',
        ),
        'https://claude.ai/oauth/authorize?code=123',
      );
      expect(extractSignInUrl('http://insecure.example.com/login'), isNull);
    });

    test('terminal auth method opens embedded PTY request instead of external terminal script, and stopSignIn clears it', () async {
      final session = AcpChatSession(
        'Claude Agent',
        const AcpAgentConfig(command: 'echo'),
        Directory.systemTemp.path,
        line: const ['npx', '-y', '@agentclientprotocol/claude-agent-acp'],
      )..starting = false;
      addTearDown(session.dispose);

      final way = SignInWay({
        'id': 'claude-login',
        'name': 'Log in with Claude',
        'type': 'terminal',
        'args': ['--cli'],
        '_meta': {
          'terminal-auth': {
            'command': '/usr/local/bin/node',
            'args': ['/opt/claude/bin/claude-agent-acp', '--cli'],
          },
        },
      });
      await session.signIn(way);
      expect(session.signingIn, isTrue);
      expect(session.activeTerminalAuth, isNotNull);
      expect(session.activeTerminalAuth!.words, [
        '/usr/local/bin/node',
        '/opt/claude/bin/claude-agent-acp',
        '--cli',
      ]);
      session.stopSignIn();
      expect(session.signingIn, isFalse);
      expect(session.activeTerminalAuth, isNull);
    });

    test('parseAgentRegistryJson preserves binary archive spec and detects cached binaries', () {
      final raw = '''
        {
          "agents": [
            {
              "id": "demo-bin",
              "name": "Demo Binary",
              "distribution": {
                "binary": {
                  "darwin-aarch64": {
                    "archive": "https://example.com/demo.tar.gz",
                    "cmd": "./demo-bin-unlikely-in-path",
                    "args": ["acp"],
                    "sha256": "deadbeef"
                  },
                  "darwin-x86_64": {
                    "archive": "https://example.com/demo.tar.gz",
                    "cmd": "./demo-bin-unlikely-in-path",
                    "args": ["acp"],
                    "sha256": "deadbeef"
                  },
                  "linux-x86_64": {
                    "archive": "https://example.com/demo.tar.gz",
                    "cmd": "./demo-bin-unlikely-in-path",
                    "args": ["acp"],
                    "sha256": "deadbeef"
                  },
                  "windows-x86_64": {
                    "archive": "https://example.com/demo.zip",
                    "cmd": "./demo-bin-unlikely-in-path.exe",
                    "args": ["acp"],
                    "sha256": "deadbeef"
                  }
                }
              }
            }
          ]
        }
        ''';
      final entries = parseAgentRegistryJson(raw);
      expect(entries, hasLength(1));
      expect(entries.first.binarySpec, isNotNull);
      expect(
        entries.first.binarySpec!.archiveUrl,
        startsWith('https://example.com/demo.'),
      );
      expect(entries.first.binarySpec!.sha256Hex, 'deadbeef');
    });
  });
}
