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

        // Toggle open & closed via the header button itself.
        await tester.tap(signInBtn);
        await tester.pump();
        expect(find.text('Sign in to Claude Code'), findsOneWidget);
        await tester.tap(signInBtn);
        await tester.pump();
        expect(find.text('Sign in to Claude Code'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
