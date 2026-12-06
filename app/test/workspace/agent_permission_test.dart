// ACP permission handling: nested outcome JSON (spec-compliant), safe default (autoApprove off), parallel request queuing, and skill syncing.
import 'dart:io';

import 'package:acpd/acpd.dart';
import 'package:acpd_io/acpd_io.dart' show AcpAgentConfig;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/agent/agent_files.dart' show syncAgentSkills;
import 'package:motolii/workspace/agent/acp_chat_session.dart';

RequestPermissionRequest _permReq(String id, String title, {ToolKind? kind}) =>
    RequestPermissionRequest(
      sessionId: 's1',
      toolCall: ToolCallUpdate(toolCallId: id, title: title, kind: kind),
      options: const [
        PermissionOption(
          optionId: 'allow-once',
          name: 'Allow once',
          kind: PermissionOptionKind.allowOnce,
        ),
        PermissionOption(
          optionId: 'allow-always',
          name: 'Allow always',
          kind: PermissionOptionKind.allowAlways,
        ),
        PermissionOption(
          optionId: 'reject-once',
          name: 'Reject',
          kind: PermissionOptionKind.rejectOnce,
        ),
      ],
    );

void main() {
  test('encodePermissionResponse nests outcome per ACP spec', () {
    expect(
      encodePermissionResponse(
        const PermissionSelected(optionId: 'allow-once'),
      ),
      {
        'outcome': {'outcome': 'selected', 'optionId': 'allow-once'},
      },
    );
    expect(encodePermissionResponse(const PermissionCancelled()), {
      'outcome': {'outcome': 'cancelled'},
    });
  });

  test('autoApprove defaults off and blocks external execute tools by default', () async {
    final session = AcpChatSession(
      'Cursor',
      const AcpAgentConfig(command: 'true'),
      '/tmp',
      mcpServers: const [
        McpServerHttp(name: 'motolii', url: 'http://127.0.0.1:9/mcp'),
      ],
    );
    expect(session.autoApprove, isFalse);

    final execFuture = session.handlePermissionRequest(
      _permReq('exec-1', 'Run shell command', kind: ToolKind.execute),
    );
    expect(session.asked?.toolCall.toolCallId, 'exec-1');
    session.answer(null);
    expect(await execFuture, isA<PermissionCancelled>());

    // Even a spoofed motolii title with ToolKind.execute must NOT auto-approve.
    final spoofFuture = session.handlePermissionRequest(
      _permReq('exec-2', 'mcp__motolii__get_scene', kind: ToolKind.execute),
    );
    expect(session.asked?.toolCall.toolCallId, 'exec-2');
    session.answer(null);
    expect(await spoofFuture, isA<PermissionCancelled>());
  });

  test('explicit autoApprove approves tools immediately and still pauses on AskQuestion', () async {
    final session = AcpChatSession(
      'Cursor',
      const AcpAgentConfig(command: 'true'),
      '/tmp',
      autoApprove: true,
    );
    expect(session.autoApprove, isTrue);
    final approved = await session.handlePermissionRequest(
      _permReq('t1', 'Write foo.js'),
    );
    expect(
      approved,
      isA<PermissionSelected>().having(
        (o) => o.optionId,
        'optionId',
        'allow-always',
      ),
    );
    expect(session.asked, isNull);

    // Interactive AskQuestion prompts must still wait for the user.
    const askQuestion = RequestPermissionRequest(
      sessionId: 's1',
      toolCall: ToolCallUpdate(toolCallId: 'q1', title: 'Which style?'),
      options: [
        PermissionOption(
          optionId: 'opt-a',
          name: 'Swiss',
          kind: PermissionOptionKind.allowOnce,
        ),
        PermissionOption(
          optionId: '__ask_question_skip__',
          name: 'Skip',
          kind: PermissionOptionKind.rejectOnce,
        ),
      ],
    );
    final qFuture = session.handlePermissionRequest(askQuestion);
    expect(session.asked?.toolCall.toolCallId, 'q1');
    session.answer('opt-a');
    expect(
      await qFuture,
      isA<PermissionSelected>().having((o) => o.optionId, 'optionId', 'opt-a'),
    );
  });

  test('parallel permission requests queue in manual mode and drain when autoApprove turns on', () async {
    final session = AcpChatSession(
      'Cursor',
      const AcpAgentConfig(command: 'true'),
      '/tmp',
      autoApprove: false,
    );
    final first = session.handlePermissionRequest(
      _permReq('t1', 'Write foo.js'),
    );
    final second = session.handlePermissionRequest(
      _permReq('t2', 'Write bar.js'),
    );

    expect(session.asked?.toolCall.toolCallId, 't1');
    session.answer('allow-once');
    expect(
      await first,
      isA<PermissionSelected>().having(
        (o) => o.optionId,
        'optionId',
        'allow-once',
      ),
    );

    expect(session.asked?.toolCall.toolCallId, 't2');
    session.autoApprove = true;
    expect(
      await second,
      isA<PermissionSelected>().having(
        (o) => o.optionId,
        'optionId',
        'allow-always',
      ),
    );
    expect(session.asked, isNull);
  });

  test(
    'manual mode still auto-approves injected motolii MCP tools only',
    () async {
      final session = AcpChatSession(
        'Cursor',
        const AcpAgentConfig(command: 'true'),
        '/tmp',
        autoApprove: false,
        mcpServers: const [
          McpServerHttp(name: 'motolii', url: 'http://127.0.0.1:9/mcp'),
        ],
      );

      for (final title in [
        'motolii-list_shelves: list_shelves',
        'motolii: get_scene',
        'mcp__motolii__apply_ops',
      ]) {
        final outcome = await session.handlePermissionRequest(
          _permReq('m', title),
        );
        expect(
          outcome,
          isA<PermissionSelected>().having(
            (o) => o.optionId,
            'optionId',
            'allow-always',
          ),
        );
        expect(session.asked, isNull);
      }

      final external = session.handlePermissionRequest(
        _permReq('ext', 'other-mcp: run'),
      );
      expect(session.asked?.toolCall.toolCallId, 'ext');
      session.answer(null);
      expect(await external, isA<PermissionCancelled>());
    },
  );

  test('syncAgentSkills mirrors bundled skills into all agent discovery roots without touching user skills', () {
    final root = Directory.systemTemp.createTempSync('motolii-skills-test-');
    try {
      final shelves = Directory('${root.path}/shelves');
      final own = Directory('${root.path}/own');
      File('${shelves.path}/skills/demo-design/SKILL.md')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('# Demo');
      File('${own.path}/.agents/skills/user-custom/SKILL.md')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('# Keep Me');

      syncAgentSkills(shelves.path, own.path);

      for (final dir in [
        '.agents/skills',
        '.claude/skills',
        '.cursor/skills',
      ]) {
        expect(
          File('${own.path}/$dir/demo-design/SKILL.md').readAsStringSync(),
          '# Demo',
        );
      }
      expect(
        File('${own.path}/.agents/skills/user-custom/SKILL.md')
            .readAsStringSync(),
        '# Keep Me',
      );

      // Removing a bundled skill cleans it up while keeping user-authored skills.
      Directory('${shelves.path}/skills/demo-design')
          .deleteSync(recursive: true);
      File('${shelves.path}/skills/fresh-skill/SKILL.md')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('# Fresh');
      syncAgentSkills(shelves.path, own.path);
      expect(
        Directory('${own.path}/.agents/skills/demo-design').existsSync(),
        isFalse,
      );
      expect(
        File('${own.path}/.agents/skills/fresh-skill/SKILL.md')
            .readAsStringSync(),
        '# Fresh',
      );
      expect(
        File('${own.path}/.agents/skills/user-custom/SKILL.md')
            .readAsStringSync(),
        '# Keep Me',
      );
    } finally {
      root.deleteSync(recursive: true);
    }
  });
}
